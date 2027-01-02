#!/bin/bash
# shellcheck disable=SC2034
# tests/cleanup-lib.sh [not a suite; sourced by tests/cleanup-*-suite.sh]
# Shared stubs, fixture, assertions and helpers for the cleanup suite files. Each suite sets D to the repository root
# and sources this file, so every tests/cleanup-*-suite.sh file can run on its own.
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-cleanup-suite.XXXXXX") || exit 2
. "$(dirname "$0")/portable.sh" || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/ctrl/list" "$T/ctrl/view" "$T/ctrl/linear"
export HOME="$T/home" PATH="$T/stub:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export STUB_CTRL="$T/ctrl" STUB_LOG="$T/stub.log"
export FACTORY_REPORTS_SWEEP=0
unset FACTORY_CLEANUP_SCORE_MAX_AGE_HOURS SF_TARGET FACTORY_PROJECT FACTORY_POLICY FACTORY_REPO_GH FACTORY_FORGE
SF="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
if command -v shasum >/dev/null 2>&1; then SHA="shasum -a 256"; elif command -v sha256sum >/dev/null 2>&1; then SHA="sha256sum"; else echo "missing required command: shasum or sha256sum" >&2; exit 2; fi

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$1 $2" in
  "auth status") exit 0;;
  "pr list")
    shift 2; head=""
    while [ $# -gt 0 ]; do case "$1" in --head) head=$2; shift;; --state) shift;; esac; shift; done
    if [ -n "$head" ]; then
      f="$STUB_CTRL/list/$(printf '%s' "$head" | tr '/' '_').json"
      if [ -e "$STUB_CTRL/list_fail" ] || [ -e "$f.fail" ]; then echo "simulated gh list failure" >&2; exit 1; fi
      if [ -f "$f" ]; then cat "$f"; else echo '[]'; fi
    else
      if [ -e "$STUB_CTRL/open_list_fail" ]; then echo "simulated gh open list failure" >&2; exit 1; fi
      if [ -f "$STUB_CTRL/open.json" ]; then cat "$STUB_CTRL/open.json"; else echo '[]'; fi
    fi
    exit 0;;
  "pr view")
    shift 2; num=$1
    if [ -e "$STUB_CTRL/view/$num.fail" ]; then echo "simulated gh view failure" >&2; exit 1; fi
    case " $* " in
      *" isDraft "*)
        d=$(cat "$STUB_CTRL/view/$num.draft" 2>/dev/null || echo false)
        printf '{"isDraft":%s}\n' "$d"; exit 0;;
    esac
    state=$(cat "$STUB_CTRL/view/$num" 2>/dev/null || echo open)
    head=$(cat "$STUB_CTRL/view/$num.head" 2>/dev/null)
    printf '{"state":"%s","headSha":"%s"}\n' "$state" "$head"
    exit 0;;
esac
exit 0
EOS
cat > "$T/stub/glab" <<'EOS'
#!/bin/bash
echo "glab $*" >> "$STUB_LOG"
exit 0
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "worktree create")
    shift 2; repo=""; name=""; base=""; branch=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --repo) repo=${2#name:}; shift;;
        --name) name=$2; shift;;
        --base-branch) base=$2; shift;;
        --branch) branch=$2; shift;;
      esac
      shift
    done
    p="$HOME/orca/workspaces/$repo/$name"
    co="$HOME/orca/workspaces/$repo/dev-99-main"
    if git -C "$co" show-ref --verify --quiet "refs/heads/$branch"; then
      git -C "$co" worktree add -q "$p" "$branch" || exit 1
    else
      git -C "$co" worktree add -q -b "$branch" "$p" "$base" || exit 1
    fi
    printf '{"ok":true,"result":{"path":"%s"}}\n' "$p"
    exit 0;;
  "worktree rm")
    shift 2; p=""
    while [ $# -gt 0 ]; do case "$1" in --worktree) p=${2#path:};; esac; shift; done
    if [ -e "$STUB_CTRL/rm_fail" ]; then exit 1; fi
    [ -n "$p" ] && rm -rf "$p"
    exit 0;;
  "linear issue")
    key=$3
    if [ -e "$STUB_CTRL/linear/$key.fail" ] || [ -e "$STUB_CTRL/linear_fail" ]; then echo "simulated linear read failure" >&2; exit 1; fi
    if [ -f "$STUB_CTRL/linear/$key.raw" ]; then cat "$STUB_CTRL/linear/$key.raw"; exit 0; fi
    st=$(cat "$STUB_CTRL/linear/$key" 2>/dev/null); [ -n "$st" ] || st="In Progress"
    printf '{"result":{"issue":{"identifier":"%s","state":{"name":"%s"}}}}\n' "$key" "$st"
    exit 0;;
  "orchestration worker-show")
    shift 2; d=""
    while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
    if [ -e "$STUB_CTRL/worker-show/$d.gone" ]; then printf '{"ok":false,"error":{"code":"dispatch_not_found","message":"dispatch not found"}}\n'; exit 1; fi
    if [ -e "$STUB_CTRL/worker-show/$d.error" ]; then printf '{"ok":false,"error":{"code":"internal_error","message":"simulated read error"}}\n'; exit 1; fi
    if [ -e "$STUB_CTRL/worker-show/$d.fail" ]; then echo "simulated worker-show failure" >&2; exit 1; fi
    if [ -e "$STUB_CTRL/worker-show/$d.empty" ]; then exit 0; fi
    if [ -f "$STUB_CTRL/worker-show/$d.flip" ]; then
      n=$(cat "$STUB_CTRL/worker-show/$d.flip")
      c=$(cat "$STUB_CTRL/worker-show/$d.count" 2>/dev/null || echo 0)
      c=$((c + 1))
      printf '%s\n' "$c" > "$STUB_CTRL/worker-show/$d.count"
      if [ "$c" -le "$n" ] && [ -f "$STUB_CTRL/worker-show/$d.json" ]; then
        cat "$STUB_CTRL/worker-show/$d.json"
      elif [ -e "$STUB_CTRL/worker-show/$d.after.fail" ]; then
        echo "simulated worker-show failure" >&2
        exit 1
      elif [ -f "$STUB_CTRL/worker-show/$d.after" ]; then
        cat "$STUB_CTRL/worker-show/$d.after"
      else
        cat "$STUB_CTRL/worker-show/$d.json"
      fi
      exit 0
    fi
    if [ -e "$STUB_CTRL/worker-stop/$d.raced" ] && [ -f "$STUB_CTRL/worker-show/$d.json" ]; then
      printf '{"ok":true,"result":{"dispatch":{"id":"%s","status":"completed","completedAt":"2026-01-01T00:00:00Z","progressUpdatedAt":null},"worker":{"dispatchId":"%s","state":"succeeded","stage":"settled","updatedAt":"2026-01-01T00:00:00Z"},"projection":{"stage":{"worker":"succeeded","dispatch":"completed","detail":"settled","activity":"unknown"},"liveness":{"verdict":"exited","source":"execution_host"},"resource":{"releaseState":"not_requested","terminalState":"reclaimable"},"nextAction":{"kind":"release","argv":["orchestration","worker-release","--dispatch","%s"]}},"terminalResource":{"releaseState":"not_requested"}}}' "$d" "$d" "$d"
    elif [ -f "$STUB_CTRL/worker-show/$d.json" ]; then cat "$STUB_CTRL/worker-show/$d.json"; else
      printf '{"ok":true,"result":{"dispatch":{"id":"%s","status":"completed","completedAt":"2026-01-01T00:00:00Z","progressUpdatedAt":null},"worker":{"dispatchId":"%s","state":"succeeded","stage":"settled","updatedAt":"2026-01-01T00:00:00Z"},"projection":{"stage":{"worker":"succeeded","dispatch":"completed","detail":"settled","activity":"unknown"},"liveness":{"verdict":"exited","source":"execution_host"},"resource":{"releaseState":"not_requested","terminalState":"reclaimable"},"nextAction":{"kind":"release","argv":["orchestration","worker-release","--dispatch","%s"]}},"terminalResource":{"releaseState":"not_requested"}}}' "$d" "$d" "$d"
    fi
    exit 0;;
  "orchestration worker-stop")
    shift 2; d=""
    while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
    if [ -e "$STUB_CTRL/worker-stop/$d.fail" ]; then echo '{"ok":false,"error":"stub worker-stop failure"}'; exit 1; fi
    if [ -e "$STUB_CTRL/worker-stop/$d.already" ]; then
      : > "$STUB_CTRL/worker-stop/$d.raced"
      printf '{"ok":true,"result":{"dispatchId":"%s","state":"succeeded","alreadySettled":true,"processAction":"none"}}' "$d"
      exit 0
    fi
    printf '{"ok":true,"result":{"dispatchId":"%s","state":"stopped","alreadySettled":false,"processAction":"closed_agent_terminal"}}' "$d"
    exit 0;;
  "orchestration worker-release")
    shift 2; d=""
    while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
    if [ -e "$STUB_CTRL/worker-release/$d.fail" ]; then echo '{"ok":false,"error":"stub worker-release failure"}'; exit 1; fi
    if [ -e "$STUB_CTRL/worker-release/$d.retained" ]; then
      printf '{"ok":true,"result":{"dispatchId":"%s","state":"retained","reason":"user_kept","processAction":"none"}}' "$d"
      exit 0
    fi
    printf '{"ok":true,"result":{"dispatchId":"%s","state":"released","processAction":"none"}}' "$d"
    exit 0;;
esac
exit 0
EOS
chmod +x "$T/stub/"*

WORKSPACES="$HOME/orca/workspaces/test-app"
CO="$WORKSPACES/dev-99-main"
mkdir -p "$CO"
git_init_fast "$CO" || exit 2
git -C "$CO" config user.name Test
git -C "$CO" config user.email test@example.com
git -C "$CO" config maintenance.auto false
git -C "$CO" config gc.auto 0
mkdir -p "$CO/src"
printf 'base\n' > "$CO/README.md"
printf 'original\n' > "$CO/src/mod.txt"
git -C "$CO" add -A
git -C "$CO" commit -qm initial
git init -q --bare "$T/origin.git" || exit 2
git -C "$CO" remote add origin "$T/origin.git"
git -C "$CO" push -q -u origin main
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$CO" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null >/dev/null 2>&1 || { echo "setup/init.sh failed" >&2; exit 2; }
CLEANUP="$SF/bin/cleanup.sh"
[ -x "$CLEANUP" ] || { echo "missing installed $CLEANUP" >&2; exit 2; }

reset_fixtures() {
  local d b
  for d in "$WORKSPACES"/*; do
    [ -e "$d" ] || continue
    [ "$d" = "$CO" ] && continue
    git -C "$CO" worktree remove --force "$d" >/dev/null 2>&1 || rm -rf "$d"
  done
  git -C "$CO" worktree prune >/dev/null 2>&1
  for b in $(git -C "$CO" for-each-ref --format='%(refname:short)' 'refs/heads/factory/*'); do
    git -C "$CO" branch -D "$b" >/dev/null 2>&1
  done
  rm -rf "$SF/tmp"/score-* "$SF/backups"/* "$SF/state/locks"/score-* 2>/dev/null
  rm -rf "$STUB_CTRL/list"/* "$STUB_CTRL/view"/* "$STUB_CTRL/linear"/* 2>/dev/null
  rm -rf "$STUB_CTRL/worker-show" "$STUB_CTRL/worker-stop" "$STUB_CTRL/worker-release" 2>/dev/null
  rm -f "$STUB_CTRL/list_fail" "$STUB_CTRL/open_list_fail" "$STUB_CTRL/rm_fail" "$STUB_CTRL/linear_fail" "$STUB_CTRL/open.json" 2>/dev/null
  for d in "$SF/state/claims/test-app"/*; do [ -e "$d" ] && rm -rf "$d"; done
  for d in "$SF/state/locks"/pr-* "$SF/state/locks/merge-queue-test-app"; do [ -e "$d" ] && rm -rf "$d"; done
  : > "$STUB_LOG"
  : > "$SF/logs/factory.jsonl"
}

make_ws() { # NAME KEY [AHEAD]
  local name=$1 key=$2 ahead=${3:-0} W i
  W="$WORKSPACES/$name"
  git -C "$CO" worktree add -q -b "factory/$key" "$W" origin/main || return 1
  if [ "$ahead" -gt 0 ]; then
    for i in $(seq 1 "$ahead"); do
      printf 'change %s\n' "$i" >> "$W/src/mod.txt"
      git -C "$W" add src/mod.txt
      git -C "$W" commit -qm "work $i" || return 1
    done
  fi
}
make_detached_ws() { # NAME
  git -C "$CO" worktree add -q --detach "$WORKSPACES/$1" origin/main
}
commit_work() { # WORKTREE [COUNT]
  local W=$1 count=${2:-1} i
  for i in $(seq 1 "$count"); do
    printf 'change %s\n' "$i" >> "$W/src/mod.txt"
    git -C "$W" add src/mod.txt
    git -C "$W" commit -qm "work $i" || return 1
  done
}
make_ws_on_branch() { # NAME BRANCH [AHEAD]
  local name=$1 branch=$2 ahead=${3:-0} W
  W="$WORKSPACES/$name"
  git -C "$CO" worktree add -q -b "$branch" "$W" origin/main || return 1
  if [ "$ahead" -gt 0 ]; then commit_work "$W" "$ahead" || return 1; fi
}
set_claim() { # KEY STAGE
  local d="$SF/state/claims/test-app/$1"
  mkdir -p "$d"
  printf '{"issue":"%s","repo":"acme/test-app","stage":"%s","stageStartedAt":"2026-01-01T00:00:00Z"}\n' "$1" "$2" > "$d/state.json"
}
set_claim_worker() { # KEY STAGE DISPATCH [EXTRA_JQ]
  local d="$SF/state/claims/test-app/$1"
  mkdir -p "$d"
  jq -n --arg k "$1" --arg s "$2" --arg disp "$3" \
    '{issue:$k,repo:"acme/test-app",stage:$s,stageStartedAt:"2026-01-01T00:00:00Z",dispatchId:$disp}' \
    | jq "${4:-.}" > "$d/state.json"
}
set_worker_show() { # DISPATCH JSON
  mkdir -p "$STUB_CTRL/worker-show"
  printf '%s\n' "$2" > "$STUB_CTRL/worker-show/$1.json"
}
set_worker_flip() { # DISPATCH IDLE_CALLS THEN_JSON
  printf '%s\n' "$2" > "$STUB_CTRL/worker-show/$1.flip"
  printf '%s\n' "$3" > "$STUB_CTRL/worker-show/$1.after"
}
set_worker_flip_fail() { # DISPATCH OK_CALLS
  printf '%s\n' "$2" > "$STUB_CTRL/worker-show/$1.flip"
  : > "$STUB_CTRL/worker-show/$1.after.fail"
}
set_idle_marker() { # KEY DISPATCH EPOCH
  local d="$SF/state/claims/test-app/$1"
  mkdir -p "$d"
  printf '{"dispatchId":"%s","firstIdleAt":%s}\n' "$2" "$3" > "$d/idle-worker-$2.json"
}
# Fixtures copied from real `orca orchestration worker-show --json --full` output shapes: a settled
# succeeded worker with a reclaimable terminal, an already released settled/stopped worker, a live
# working worker, and a live unreported worker whose turn finished (activity done).
worker_show_json() { # KIND TIMESTAMP
  local k=$1 at=$2 d=disp-fixture
  case "$k" in
    settled)
      printf '{"ok":true,"result":{"dispatch":{"id":"%s","status":"completed","completedAt":"%s","progressUpdatedAt":null},"worker":{"dispatchId":"%s","state":"succeeded","stage":"settled","updatedAt":"%s"},"projection":{"stage":{"worker":"succeeded","dispatch":"completed","detail":"settled","activity":"unknown"},"liveness":{"verdict":"exited","source":"execution_host"},"resource":{"releaseState":"not_requested","terminalState":"reclaimable"},"nextAction":{"kind":"release","argv":["orchestration","worker-release","--dispatch","%s"]}},"terminalResource":{"releaseState":"not_requested"}},"_meta":{"runtimeId":"stub"}}' "$d" "$at" "$d" "$at" "$d";;
    settled-released)
      printf '{"ok":true,"result":{"dispatch":{"id":"%s","status":"completed","completedAt":"%s","progressUpdatedAt":null},"worker":{"dispatchId":"%s","state":"succeeded","stage":"settled","updatedAt":"%s"},"projection":{"stage":{"worker":"succeeded","dispatch":"completed","detail":"settled","activity":"unknown"},"liveness":{"verdict":"exited","source":"resource_release"},"resource":{"releaseState":"released","terminalState":"released"},"nextAction":{"kind":"none","argv":[]}},"terminalResource":{"releaseState":"released"}}}' "$d" "$at" "$d" "$at";;
    stopped)
      printf '{"ok":true,"result":{"dispatch":{"id":"%s","status":"failed","completedAt":"%s","progressUpdatedAt":null},"worker":{"dispatchId":"%s","state":"stopped","stage":"process_stopped","updatedAt":"%s"},"projection":{"stage":{"worker":"stopped","dispatch":"failed","detail":"process_stopped","activity":"unknown"},"liveness":{"verdict":"exited","source":"resource_release"},"resource":{"releaseState":"released","terminalState":"released"},"nextAction":{"kind":"none","argv":[]}},"terminalResource":{"releaseState":"released"}}}' "$d" "$at" "$d" "$at";;
    working)
      printf '{"ok":true,"result":{"dispatch":{"id":"%s","status":"dispatched","completedAt":null,"progressUpdatedAt":null},"worker":{"dispatchId":"%s","state":"ready","stage":"input_accepted","updatedAt":"%s"},"projection":{"stage":{"worker":"ready","dispatch":"dispatched","detail":"input_accepted","activity":"working"},"liveness":{"verdict":"live","source":"execution_host"},"resource":{"releaseState":"not_requested","terminalState":"active"},"nextAction":{"kind":"none","argv":[]}}}}' "$d" "$d" "$at";;
    idle)
      printf '{"ok":true,"result":{"dispatch":{"id":"%s","status":"dispatched","completedAt":null,"progressUpdatedAt":null},"worker":{"dispatchId":"%s","state":"ready","stage":"input_accepted","updatedAt":"%s"},"projection":{"stage":{"worker":"ready","dispatch":"dispatched","detail":"input_accepted","activity":"done"},"liveness":{"verdict":"live","source":"execution_host"},"resource":{"releaseState":"not_requested","terminalState":"active"},"nextAction":{"kind":"none","argv":[]}}}}' "$d" "$d" "$at";;
    no-activity)
      printf '{"ok":true,"result":{"worker":{"updatedAt":"%s"},"projection":{"stage":{}}}}' "$at";;
    paused)
      printf '{"ok":true,"result":{"dispatch":{"id":"%s","status":"dispatched","completedAt":null,"progressUpdatedAt":null},"worker":{"dispatchId":"%s","state":"ready","stage":"input_accepted","updatedAt":"%s"},"projection":{"stage":{"worker":"ready","dispatch":"dispatched","detail":"input_accepted","activity":"paused"},"liveness":{"verdict":"live","source":"execution_host"},"resource":{"releaseState":"not_requested","terminalState":"active"},"nextAction":{"kind":"none","argv":[]}}}}' "$d" "$d" "$at";;
  esac
}
worker_show_json_handed_on() { # NEXT [TIMESTAMP]
  local next=$1 at=${2:-2026-01-01T00:00:00Z} d=disp-fixture
  printf '{"ok":true,"result":{"dispatch":{"id":"%s","status":"completed","completedAt":"%s","progressUpdatedAt":null},"worker":{"dispatchId":"%s","state":"succeeded","stage":"settled","updatedAt":"%s"},"projection":{"stage":{"worker":"succeeded","dispatch":"completed","detail":"settled","activity":"unknown"},"liveness":{"verdict":"exited","source":"execution_host"},"resource":{"releaseState":"not_requested","terminalState":"reclaimable"},"nextAction":{"kind":"release","argv":["orchestration","worker-release","--dispatch","%s"]}},"handedOnTo":"%s","terminalResource":{"releaseState":"not_requested"}},"_meta":{"runtimeId":"stub"}}' "$d" "$at" "$d" "$at" "$d" "$next"
}
set_pr_list() { # KEY JSON
  local f
  f="$STUB_CTRL/list/$(printf '%s' "factory/$1" | tr '/' '_').json"
  printf '%s\n' "$2" > "$f"
}
set_pr_view() { # NUMBER STATE
  printf '%s' "$2" > "$STUB_CTRL/view/$1"
}
set_pr_head() { # NUMBER SHA
  if [ -n "${2:-}" ]; then printf '%s' "$2" > "$STUB_CTRL/view/$1.head"
  else rm -f "$STUB_CTRL/view/$1.head"; fi
}
set_pr_merged() { # KEY NUMBER [HEAD]
  set_pr_list "$1" '[{"number":'"$2"',"state":"merged"}]'
  set_pr_view "$2" merged
  set_pr_head "$2" "${3:-$(git -C "$CO" rev-parse origin/main)}"
}
set_ticket() { # KEY STATE
  printf '%s' "$2" > "$STUB_CTRL/linear/$1"
}
old_path() { touch -t 202001010000 "$1"; }

run_cleanup() { # [ARGS...]
  : > "$STUB_LOG"
  out=$("$CLEANUP" "$@" 2>&1); rc=$?
}
snap_listing() { # ROOT
  ( cd "$1" && find . -print0 | sort -z | while IFS= read -r -d '' p; do
      if [ -f "$p" ]; then printf '%s %s\n' "$p" "$($SHA "$p" 2>/dev/null | cut -d' ' -f1)"
      else printf '%s\n' "$p"; fi
    done )
}
snap() { snap_listing "$HOME"; }
snap_git() { snap_listing "$1/.git"; } # REPO_DIR -> listing of its .git directory, including objects and FETCH_HEAD

# snap_diff DESC BEFORE AFTER: exit 0 when identical, else print the differing paths and return 1.
snap_diff() {
  local desc=$1
  if [ "$2" = "$3" ]; then return 0; fi
  echo "snapshot differs: $desc"
  diff <(printf '%s\n' "$2") <(printf '%s\n' "$3") \
    | grep -E '^[<>] ' \
    | sed -E 's/^[<>] //; s/ [0-9a-f]{64}$//' \
    | LC_ALL=C sort -u \
    | sed 's/^/  /'
  return 1
}
make_remote_head() { # BRANCH REF -> bonus commit on top of branch, pushed only to origin, prints the sha
  local branch=$1 ref=$2 maker sha
  maker=$(mktemp -d "$T/remote.XXXXXX") || return 1
  git_init_fast "$maker" || { rm -rf "$maker"; return 1; }
  git -C "$maker" config user.name Test
  git -C "$maker" config user.email test@example.com
  git -C "$maker" fetch -q "$CO" "refs/heads/$branch" || { rm -rf "$maker"; return 1; }
  git -C "$maker" checkout -q FETCH_HEAD || { rm -rf "$maker"; return 1; }
  printf 'remote-only change\n' >> "$maker/src/mod.txt" || { rm -rf "$maker"; return 1; }
  git -C "$maker" add src/mod.txt || { rm -rf "$maker"; return 1; }
  git -C "$maker" commit -qm "remote-only head" || { rm -rf "$maker"; return 1; }
  sha=$(git -C "$maker" rev-parse HEAD) || { rm -rf "$maker"; return 1; }
  git -C "$maker" push -q "$T/origin.git" "HEAD:$ref" || { rm -rf "$maker"; return 1; }
  rm -rf "$maker"
  printf '%s\n' "$sha"
}

dev646_make() { # KIND NAME KEY [AHEAD]
  local kind=$1 name=$2 key=$3 ahead=${4:-0}
  reset_fixtures
  make_ws "$name" "$key" "$ahead" || return 1
  if [ "$kind" = released ]; then
    set_claim "$key" released
    set_pr_list "$key" '[]'
    set_ticket "$key" "In Progress"
  else
    set_claim "$key" "done"
    set_pr_list "$key" '[]'
    set_ticket "$key" Done
  fi
}

OLD_IDLE_EPOCH=$(( $(date -u +%s) - 7 * 3600 ))
YOUNG_IDLE_EPOCH=$(( $(date -u +%s) - 1 * 3600 ))


DEV659_LOG="$T/dev659-calls.log"; : > "$DEV659_LOG"
run_cleanup_659() {
  : > "$STUB_LOG"
  out=$("$CLEANUP" "$@" 2>&1); rc=$?
  cat "$STUB_LOG" >> "$DEV659_LOG"
}
claim_before() { cp "$SF/state/claims/test-app/$1/state.json" "$T/dev659-before.json"; }
claim_same() { cmp -s "$SF/state/claims/test-app/$1/state.json" "$T/dev659-before.json"; }
set_pr_number() { # KEY NUMBER
  local f="$SF/state/claims/test-app/$1/state.json"
  jq --argjson n "$2" '.prNumber=$n' "$f" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$f"
}
set_claim_fresh() { # KEY STAGE
  set_claim "$1" "$2"
  local f="$SF/state/claims/test-app/$1/state.json"
  jq --arg t "$(date -u +%FT%TZ)" '.stageStartedAt=$t' "$f" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$f"
}
