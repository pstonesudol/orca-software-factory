#!/bin/bash
# tests/cleanup-suite.sh [REPO_DIR]
# Runs bin/cleanup.sh and prechecks/precheck-health.sh against stub gh, glab and orca in a fake HOME,
# with a throwaway git checkout and install through setup/init.sh. Covers DEV-273 cleanup decisions,
# backups, holds, failures, scoring leftovers, dry run, pending gate, precheck wake-up, logging and dashes.
# Real tools and the real HOME untouched. Exit 0 only if every check passes.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-cleanup-suite.XXXXXX") || exit 2
. "$(dirname "$0")/portable.sh" || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/ctrl/list" "$T/ctrl/view" "$T/ctrl/linear"
export HOME="$T/home" PATH="$T/stub:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export STUB_CTRL="$T/ctrl" STUB_LOG="$T/stub.log"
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

echo "--- AC13: setup/init.sh installs bin/cleanup.sh executable"
ok "setup/init.sh installs bin/cleanup.sh executable at SF" "[ -x '$SF/bin/cleanup.sh' ]"
ok "bash -n passes on installed and repository cleanup.sh" "bash -n '$SF/bin/cleanup.sh' && bash -n '$D/bin/cleanup.sh'"

echo "--- DEV-844: lock-free status reads and no background git maintenance"
ok "test-app checkout sets maintenance.auto false and gc.auto 0" "[ \"\$(git -C '$CO' config --get maintenance.auto)\" = false ] && [ \"\$(git -C '$CO' config --get gc.auto)\" = 0 ]"
# shellcheck disable=SC2034 # referenced by the ok/eval assertion below
sd_out=$(snap_diff "unit" "./same 1111" "./same 1111
./newdir" 2>&1); sd_rc=$?
ok "snap_diff prints the differing path when two listings differ" "[ $sd_rc = 1 ] && printf '%s\n' \"\$sd_out\" | grep -q '^  \\./newdir$'"
reset_fixtures
make_ws dev-844-locks DEV-844 || exit 2
set_claim DEV-844 released
set_pr_list DEV-844 '[]'
set_ticket DEV-844 "In Progress"
REAL_GIT=$(command -v git)
mkdir -p "$T/gitstub-optional-locks"
cat > "$T/gitstub-optional-locks/git" <<EOS
#!/bin/bash
for arg in "\$@"; do
  if [ "\$arg" = "status" ]; then
    printf '%s\n' "\${GIT_OPTIONAL_LOCKS-unset}" >> "$T/optional-locks.log"
  fi
done
exec "$REAL_GIT" "\$@"
EOS
chmod +x "$T/gitstub-optional-locks/git"
: > "$T/optional-locks.log"
out=$(PATH="$T/gitstub-optional-locks:$PATH" "$CLEANUP" --dry 2>&1); rc=$?
rm -rf "$T/gitstub-optional-locks"
ok "cleanup runs git status with GIT_OPTIONAL_LOCKS=0" "[ -s '$T/optional-locks.log' ] && ! grep -qvx '0' '$T/optional-locks.log'"

echo "--- AC1: merged-done workspace is backed up and removed"
reset_fixtures
make_ws dev-11-merged DEV-11 || exit 2
set_claim DEV-11 "done"
set_pr_merged DEV-11 11
printf 'uncommitted note\n' > "$WORKSPACES/dev-11-merged/notes.txt"
mkdir -p "$WORKSPACES/dev-11-merged/docs/nested"
printf 'nested untracked\n' > "$WORKSPACES/dev-11-merged/docs/nested/new.txt"
printf 'modified\n' > "$WORKSPACES/dev-11-merged/src/mod.txt"
run_cleanup
BK=$(ls -d "$SF"/backups/workspace-* 2>/dev/null | head -1)
ok "merged-done workspace is reported removed" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-11-merged (merged-done)$'"
ok "merged-done workspace directory is gone" "[ ! -e '$WORKSPACES/dev-11-merged' ]"
ok "uncommitted files appear under backups/workspace-* with relative paths before removal" "[ -n '$BK' ] && [ -f '$BK/notes.txt' ] && grep -qx 'uncommitted note' '$BK/notes.txt' && [ -f '$BK/docs/nested/new.txt' ] && grep -qx 'nested untracked' '$BK/docs/nested/new.txt' && [ -f '$BK/src/mod.txt' ] && grep -qx 'modified' '$BK/src/mod.txt'"

echo "--- AC2: canceled-clean workspace is backed up and removed"
reset_fixtures
make_ws dev-12-canceled DEV-12 || exit 2
set_claim DEV-12 released
set_pr_list DEV-12 '[]'
set_ticket DEV-12 Canceled
printf 'canceled work\n' > "$WORKSPACES/dev-12-canceled/note.txt"
run_cleanup
BK=$(ls -d "$SF"/backups/workspace-* 2>/dev/null | head -1)
ok "canceled-clean workspace is reported removed" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-12-canceled (canceled-clean)$'"
ok "canceled-clean workspace is gone and its uncommitted file is backed up" "[ ! -e '$WORKSPACES/dev-12-canceled' ] && [ -n '$BK' ] && [ -f '$BK/note.txt' ] && grep -qx 'canceled work' '$BK/note.txt'"
reset_fixtures
make_detached_ws dev-13-canceled || exit 2
printf '{"result":{"issue":{"state":{"name":"Done","type":"canceled"}}}}\n' > "$STUB_CTRL/linear/DEV-13.raw"
run_cleanup
ok "canceled state type and a missing branch qualify as canceled-clean" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-13-canceled (canceled-clean)$' && [ ! -e '$WORKSPACES/dev-13-canceled' ]"

echo "--- AC3: workspaces with unmerged commits are never removed"
reset_fixtures
make_ws dev-31-unmerged DEV-31 1 || exit 2
set_claim DEV-31 released
set_pr_list DEV-31 '[]'
set_ticket DEV-31 "In Progress"
run_cleanup
ok "released claim with unmerged commits is held with that reason" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-31-unmerged: .*unmerged commit' && [ -d '$WORKSPACES/dev-31-unmerged' ] && ! printf '%s\n' '$out' | grep -q '^removed '"
reset_fixtures
make_ws dev-32-unmerged DEV-32 1 || exit 2
set_claim DEV-32 released
set_pr_list DEV-32 '[]'
set_ticket DEV-32 Canceled
run_cleanup
ok "canceled ticket with unmerged commits is held with that reason" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-32-unmerged: .*unmerged commit' && [ -d '$WORKSPACES/dev-32-unmerged' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

echo "--- AC4: workspaces with an active claim are never removed"
reset_fixtures
i=0
for stage in claimed dev review merging awaiting-approval; do
  key="DEV-$((40 + i))"
  make_ws "dev-$((40 + i))-active" "$key" || exit 2
  set_claim "$key" "$stage"
  i=$((i + 1))
done
run_cleanup
ALL_HELD=1
i=0
for stage in claimed dev review merging awaiting-approval; do
  if ! printf '%s\n' "$out" | grep -q "^hold dev-$((40 + i))-active: active claim (stage $stage)\$" || [ ! -d "$WORKSPACES/dev-$((40 + i))-active" ]; then ALL_HELD=0; fi
  i=$((i + 1))
done
ok "active claims in several stages are held with their stage and left in place" "[ $rc = 0 ] && [ $ALL_HELD = 1 ] && ! printf '%s\n' '$out' | grep -q '^removed '"

echo "--- AC5: unrecognized name, main checkout and outside root are never removed"
reset_fixtures
mkdir -p "$WORKSPACES/not-a-ticket"
printf 'keep\n' > "$WORKSPACES/not-a-ticket/keep.txt"
mkdir -p "$HOME/orca/workspaces/other-repo/dev-99-other"
run_cleanup
ok "unrecognized workspace name is held and not removed" "printf '%s\n' '$out' | grep -q '^hold not-a-ticket: unrecognized workspace name$' && [ -f '$WORKSPACES/not-a-ticket/keep.txt' ]"
ok "main checkout itself is never removed or reported" "[ -d '$CO' ] && [ -f '$CO/README.md' ] && ! printf '%s\n' '$out' | grep -q 'dev-99-main'"
ok "directory outside this repository workspace root is untouched" "[ -d '$HOME/orca/workspaces/other-repo/dev-99-other' ]"

echo "--- AC6: backup failure keeps the workspace, reports and logs it"
reset_fixtures
make_ws dev-61-backupfail DEV-61 || exit 2
set_claim DEV-61 "done"
set_pr_merged DEV-61 61
printf 'precious\n' > "$WORKSPACES/dev-61-backupfail/precious.txt"
cp "$SF/bin/backup-worktree.sh" "$T/backup.real"
printf '#!/bin/bash\necho "backup-worktree: simulated failure" >&2\nexit 1\n' > "$SF/bin/backup-worktree.sh"
chmod +x "$SF/bin/backup-worktree.sh"
run_cleanup
mv "$T/backup.real" "$SF/bin/backup-worktree.sh"
ok "backup failure exits 1 and keeps the workspace" "[ $rc = 1 ] && [ -d '$WORKSPACES/dev-61-backupfail' ] && grep -qx precious '$WORKSPACES/dev-61-backupfail/precious.txt'"
ok "backup failure is printed as a failed decision" "printf '%s\n' '$out' | grep -q '^failed dev-61-backupfail: backup failed'"
ok "backup failure writes valid JSONL including a cleanup failure line" "jq -s -e 'length >= 2 and any(.[]; .stage==\"cleanup\" and .issue==\"DEV-61\" and (.result|contains(\"REMOVAL FAILED\")) and (.result|contains(\"backup failed\")))' '$SF/logs/factory.jsonl' >/dev/null"
ok "summary counts the backup failure and reports zero removals" "printf '%s\n' '$out' | tail -1 | grep -q '^cleanup: removed 0 workspace(s), 0 scoring folder(s), held 0, failed 1$'"

echo "--- AC7: failed forge or Linear reads hold the workspace"
reset_fixtures
make_ws dev-71-forgefail DEV-71 || exit 2
set_claim DEV-71 "done"
set_pr_list DEV-71 '[{"number":71,"state":"merged"}]'
set_pr_view 71 merged
printf 'stale\n' > "$STUB_CTRL/list/factory_DEV-71.json.fail"
run_cleanup
ok "forge list read failure holds the workspace with no removal" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-71-forgefail: failed to read change requests' && [ -d '$WORKSPACES/dev-71-forgefail' ] && ! printf '%s\n' '$out' | grep -q '^removed '"
reset_fixtures
make_ws dev-72-linearfail DEV-72 || exit 2
set_claim DEV-72 released
set_pr_list DEV-72 '[]'
printf 'fail\n' > "$STUB_CTRL/linear/DEV-72.fail"
run_cleanup
ok "Linear read failure holds the workspace with no removal" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-72-linearfail: failed to read Linear ticket' && [ -d '$WORKSPACES/dev-72-linearfail' ] && ! printf '%s\n' '$out' | grep -q '^removed '"
reset_fixtures
make_ws dev-73-viewfail DEV-73 || exit 2
set_claim DEV-73 "done"
set_pr_list DEV-73 '[{"number":73,"state":"merged"}]'
printf 'fail\n' > "$STUB_CTRL/view/73.fail"
run_cleanup
ok "change request confirmation read failure holds the workspace with no removal" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-73-viewfail: failed to read change request' && [ -d '$WORKSPACES/dev-73-viewfail' ]"

echo "--- AC8: scoring leftovers respect lock and age threshold"
reset_fixtures
make_detached_ws score-test-app-21-12345 || exit 2
mkdir -p "$SF/tmp/score-21.AbCdEf"
printf 'evidence\n' > "$SF/tmp/score-21.AbCdEf/evidence.md"
old_path "$WORKSPACES/score-test-app-21-12345"
old_path "$SF/tmp/score-21.AbCdEf"
run_cleanup
ok "old unlocked judge workspace is removed as scoring" "printf '%s\n' '$out' | grep -q '^removed score-test-app-21-12345 (scoring)$' && [ ! -e '$WORKSPACES/score-test-app-21-12345' ]"
ok "old unlocked evidence folder is removed as scoring" "printf '%s\n' '$out' | grep -q '^removed score-21.AbCdEf (scoring)$' && [ ! -e '$SF/tmp/score-21.AbCdEf' ]"
ok "scoring leftovers are not backed up" "[ -z \"\$(ls -A '$SF/backups' 2>/dev/null)\" ]"
ok "summary counts both scoring folder removals" "printf '%s\n' '$out' | tail -1 | grep -q '^cleanup: removed 0 workspace(s), 2 scoring folder(s), held 0, failed 0$'"

reset_fixtures
make_detached_ws score-test-app-22-22222 || exit 2
mkdir -p "$SF/tmp/score-22.XyZ"
old_path "$WORKSPACES/score-test-app-22-22222"
old_path "$SF/tmp/score-22.XyZ"
"$SF/bin/lock.sh" acquire score-test-app-22 suite-owner 90 || exit 2
run_cleanup
"$SF/bin/lock.sh" release score-test-app-22 suite-owner
ok "old leftovers with a held scorer lock are both kept and reported held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold score-test-app-22-22222: scorer lock score-test-app-22 held' && printf '%s\n' '$out' | grep -q '^hold score-22.XyZ: scorer lock score-test-app-22 held' && [ -d '$WORKSPACES/score-test-app-22-22222' ] && [ -d '$SF/tmp/score-22.XyZ' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

reset_fixtures
make_detached_ws score-test-app-23-33333 || exit 2
mkdir -p "$SF/tmp/score-23.Young"
run_cleanup
ok "young unlocked scoring leftovers are both kept and reported held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold score-test-app-23-33333: younger than 24h age threshold' && printf '%s\n' '$out' | grep -q '^hold score-23.Young: younger than 24h age threshold' && [ -d '$WORKSPACES/score-test-app-23-33333' ] && [ -d '$SF/tmp/score-23.Young' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

reset_fixtures
make_detached_ws score-test-app-24-44444 || exit 2
mkdir -p "$SF/tmp/score-24.Young"
FACTORY_CLEANUP_SCORE_MAX_AGE_HOURS=0 run_cleanup
ok "threshold value 0 falls back to the 24h default" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold score-test-app-24-44444: younger than 24h age threshold' && [ -d '$WORKSPACES/score-test-app-24-44444' ]"
FACTORY_CLEANUP_SCORE_MAX_AGE_HOURS=not-a-number run_cleanup
ok "non-numeric threshold falls back to the 24h default" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold score-24.Young: younger than 24h age threshold' && [ -d '$SF/tmp/score-24.Young' ]"

echo "--- AC9: --dry prints the same decisions and changes nothing"
reset_fixtures
make_ws dev-91-dry DEV-91 || exit 2
set_claim DEV-91 "done"
set_pr_merged DEV-91 91
printf 'dry file\n' > "$WORKSPACES/dev-91-dry/dry.txt"
make_detached_ws score-test-app-91-9191 || exit 2
mkdir -p "$SF/tmp/score-91.DryDir"
old_path "$WORKSPACES/score-test-app-91-9191"
old_path "$SF/tmp/score-91.DryDir"
S0=$(snap)
run_cleanup --dry
S1=$(snap)
DRY_OUT=$out; DRY_RC=$rc
ok "dry run exits 0 and prints removed decisions for workspace and scoring leftovers" "[ $DRY_RC = 0 ] && printf '%s\n' '$DRY_OUT' | grep -q '^removed dev-91-dry (merged-done)$' && printf '%s\n' '$DRY_OUT' | grep -q '^removed score-test-app-91-9191 (scoring)$' && printf '%s\n' '$DRY_OUT' | grep -q '^removed score-91.DryDir (scoring)$'"
ok "dry run changes no file under HOME" "snap_diff \"home\" \"\$S0\" \"\$S1\""
ok "dry run leaves the workspace, scoring folders and backup folder untouched" "[ -d '$WORKSPACES/dev-91-dry' ] && [ -f '$WORKSPACES/dev-91-dry/dry.txt' ] && [ -d '$WORKSPACES/score-test-app-91-9191' ] && [ -d '$SF/tmp/score-91.DryDir' ] && [ -z \"\$(ls -A '$SF/backups' 2>/dev/null)\" ] && [ ! -s '$SF/logs/factory.jsonl' ]"
DRY_DEC=$(printf '%s\n' "$DRY_OUT" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
run_cleanup
NORM_DEC=$(printf '%s\n' "$out" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
ok "dry run prints the same decisions as a real run" "[ '$DRY_DEC' = '$NORM_DEC' ] && printf '%s\n' '$NORM_DEC' | grep -q '^removed dev-91-dry (merged-done)$'"

echo "--- AC10: --pending is read-only and exits 0, 1 or 2"
reset_fixtures
make_ws dev-101-done DEV-101 || exit 2
set_claim DEV-101 "done"
set_pr_merged DEV-101 101
S0=$(snap)
run_cleanup --pending
S1=$(snap)
ok "pending exits 0 for a merged-done workspace" "[ $rc = 0 ] && [ -z '$out' ]"
ok "pending only reads the forge and makes no write or removal call for a done claim" "[ -s '$STUB_LOG' ] && ! grep -qE '^(orca (worktree|linear (status|comment|label)|orchestration)|gh pr (comment|edit|merge|close))' '$STUB_LOG'"
ok "pending writes no file" "snap_diff \"home\" \"\$S0\" \"\$S1\""

reset_fixtures
make_detached_ws score-test-app-102-1020 || exit 2
old_path "$WORKSPACES/score-test-app-102-1020"
run_cleanup --pending
ok "pending exits 0 for an aged unlocked scoring workspace with no tool call" "[ $rc = 0 ] && [ ! -s '$STUB_LOG' ]"

reset_fixtures
mkdir -p "$SF/tmp/score-103.Old"
old_path "$SF/tmp/score-103.Old"
run_cleanup --pending
ok "pending exits 0 for an aged unlocked evidence folder with no tool call" "[ $rc = 0 ] && [ ! -s '$STUB_LOG' ]"

reset_fixtures
make_ws dev-104-active DEV-104 || exit 2
set_claim DEV-104 dev
run_cleanup --pending
ok "pending exits 1 when only an active claim exists, after one read and no write" "[ $rc = 1 ] && [ \"\$(grep -c '^orca linear issue DEV-104 --json$' '$STUB_LOG')\" = 1 ] && [ \"\$(wc -l < '$STUB_LOG' | tr -d ' ')\" = 1 ] && ! grep -qE '^(orca (worktree|linear (status|comment|label)|orchestration)|gh pr (comment|edit|merge|close))' '$STUB_LOG'"

reset_fixtures
make_detached_ws score-test-app-105-1050 || exit 2
run_cleanup --pending
ok "pending exits 1 when the scoring leftover is young" "[ $rc = 1 ] && [ ! -s '$STUB_LOG' ]"

echo "--- F7: cleanup --dry and --pending check the replacement marker and leave no record behind"
for arg in --dry --pending; do
  reset_fixtures
  jq -nc --arg owner "orca-factory-update:999" --arg setAt "$(date -u +%FT%TZ)" --arg target "$SF" \
    '{owner:$owner,setAt:$setAt,target:$target}' > "$SF/state/replacing.json"
  rm -f "$SF/state/running"/*.json
  out=$(FACTORY_RESTART_COUNT=2 "$CLEANUP" "$arg" 2>&1); rc=$?
  ok "cleanup $arg is stopped with exit 75 while the replacement marker is live" "[ $rc = 75 ] && printf '%s\n' '$out' | grep -q 'files at .* are still being replaced'"
  ok "cleanup $arg removes its running record before exiting 75 on the live marker" "[ -z \"\$(find '$SF/state/running' -maxdepth 1 -type f -name '*.json' -print 2>/dev/null)\" ]"
  ok "cleanup $arg leaves the replacement marker alone" "[ -f '$SF/state/replacing.json' ]"
  rm -f "$SF/state/replacing.json"
done
reset_fixtures
jq -nc --arg owner "orca-factory-update:999" --arg setAt "$(date -u +%FT%TZ)" --arg target "$SF" \
  '{owner:$owner,setAt:$setAt,target:$target}' > "$SF/state/replacing.json"
( sleep 0.5; rm -f "$SF/state/replacing.json" ) &
remover=$!
"$CLEANUP" --dry >"$T/cleanup-marker-wait.out" 2>&1 &
pid=$!
sleep 0.2
ok "cleanup --dry waits for the marker and restarts after it clears" "kill -0 '$pid' 2>/dev/null && [ ! -s '$T/cleanup-marker-wait.out' ]"
wait "$pid"; rc=$?
wait "$remover" 2>/dev/null || true
ok "cleanup --dry finishes with exit 0 after the marker clears and leaves no running record" "[ $rc = 0 ] && [ -z \"\$(find '$SF/state/running' -maxdepth 1 -type f -name '*.json' -print 2>/dev/null)\" ]"

echo "--- F7b: cleanup --dry and --pending write a running record like every other script"
REAL_JQ=$(command -v jq)
mkdir -p "$T/hookjq"
cat > "$T/hookjq/jq" <<EOF
#!/bin/bash
n=0
[ -f "$T/jqcount" ] && n=\$(cat "$T/jqcount")
n=\$((n+1))
printf '%s\n' "\$n" > "$T/jqcount"
if [ "\$n" = 2 ]; then
  : > "$T/jqhooked"
  i=0
  while [ ! -f "$T/jqrelease" ] && [ "\$i" -lt 200 ]; do sleep 0.05; i=\$((i+1)); done
fi
exec "$REAL_JQ" "\$@"
EOF
chmod +x "$T/hookjq/jq"
for arg in --dry --pending; do
  reset_fixtures
  rm -f "$SF/state/running"/*.json "$T/jqcount" "$T/jqhooked" "$T/jqrelease"
  PATH="$T/hookjq:$PATH" "$CLEANUP" "$arg" >"$T/cleanup-record-$arg.out" 2>&1 &
  rpid=$!
  i=0; while [ ! -f "$T/jqhooked" ] && [ "$i" -lt 200 ]; do sleep 0.05; i=$((i+1)); done
  rec="$SF/state/running/$rpid.json"
  ok "cleanup $arg writes its running record while it runs" "[ -f '$rec' ] && jq -e --argjson pid '$rpid' '.pid==\$pid and .script==\"cleanup.sh\" and (.startedAt|length)>0' '$rec' >/dev/null"
  : > "$T/jqrelease"
  wait "$rpid"; rc=$?
  ok "cleanup $arg finishes and removes its running record" "[ $rc != 2 ] && [ ! -e '$rec' ] && [ -z \"\$(find '$SF/state/running' -maxdepth 1 -type f -name '*.json' -print 2>/dev/null)\" ]"
done

echo "--- AC11: precheck-health wakes on pending cleanup"
reset_fixtures
jq '.enabled=true' "$SF/intake-policy.json" > "$SF/intake-policy.json.tmp" && mv "$SF/intake-policy.json.tmp" "$SF/intake-policy.json"
make_ws dev-111-pending DEV-111 || exit 2
set_claim DEV-111 "done"
set_pr_merged DEV-111 111
: > "$STUB_LOG"
"$SF/precheck-health.sh" >"$T/pre.out" 2>"$T/pre.err"; rc=$?
ok "precheck exits 0 with no active claim or open PR when cleanup is pending" "[ $rc = 0 ]"
reset_fixtures
: > "$STUB_LOG"
"$SF/precheck-health.sh" >"$T/pre.out" 2>"$T/pre.err"; rc=$?
ok "precheck exits 1 when no claim, no open PR and no cleanup is pending" "[ $rc = 1 ]"
cp "$SF/bin/cleanup.sh" "$T/cleanup.real"
printf '#!/bin/bash\necho "simulated cleanup failure" >&2\nexit 2\n' > "$SF/bin/cleanup.sh"
chmod +x "$SF/bin/cleanup.sh"
: > "$STUB_LOG"
"$SF/precheck-health.sh" >"$T/pre.out" 2>"$T/pre.err"; rc=$?
mv "$T/cleanup.real" "$SF/bin/cleanup.sh"
ok "precheck exits 2 when cleanup --pending fails" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh).*cleanup.sh --pending failed' '$T/pre.err'"
mv "$SF/bin/cleanup.sh" "$T/cleanup.away"
: > "$STUB_LOG"
"$SF/precheck-health.sh" >"$T/pre.out" 2>"$T/pre.err"; rc=$?
mv "$T/cleanup.away" "$SF/bin/cleanup.sh"
ok "precheck still exits 1 on an older install without cleanup.sh" "[ $rc = 1 ]"

echo "--- AC12: decisions, summary and JSONL logging"
reset_fixtures
make_ws dev-121-done DEV-121 || exit 2
set_claim DEV-121 "done"
set_pr_merged DEV-121 121
run_cleanup
ok "removal decision and summary are printed" "printf '%s\n' '$out' | grep -q '^removed dev-121-done (merged-done)$' && printf '%s\n' '$out' | grep -q '^cleanup: removed 1 workspace(s), 0 scoring folder(s), held 0, failed 0$'"
ok "every factory.jsonl line is valid JSON and includes the removal and summary lines" "jq -s -e 'length >= 3 and any(.[]; .stage==\"cleanup\" and .issue==\"DEV-121\" and (.result|contains(\"removed workspace dev-121-done\"))) and any(.[]; .stage==\"cleanup\" and (.result|startswith(\"cleanup: removed 1 workspace\")))' '$SF/logs/factory.jsonl' >/dev/null"
reset_fixtures
mkdir -p "$WORKSPACES/not-a-ticket"
run_cleanup
ok "hold decision and counts are printed and summarized" "printf '%s\n' '$out' | grep -q '^hold not-a-ticket: unrecognized workspace name$' && printf '%s\n' '$out' | tail -1 | grep -q '^cleanup: removed 0 workspace(s), 0 scoring folder(s), held 1, failed 0$'"

echo "--- AC15: workspace HEAD, claim lock and pending decisions"
reset_fixtures
make_ws_on_branch dev-131-side side/DEV-131 1 || exit 2
set_claim DEV-131 released
set_pr_list DEV-131 '[]'
set_ticket DEV-131 Canceled
run_cleanup
ok "canceled workspace on its own branch with an unpushed commit is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-131-side: workspace HEAD has 1 unmerged commit' && [ -d '$WORKSPACES/dev-131-side' ] && ! printf '%s\n' '$out' | grep -q '^removed '"
ok "holding the workspace leaves the backup folder empty" "[ -z \"\$(ls -A '$SF/backups' 2>/dev/null)\" ]"
reset_fixtures
mkdir -p "$WORKSPACES/dev-132-nogit"
set_pr_list DEV-132 '[]'
set_ticket DEV-132 Canceled
run_cleanup
ok "workspace whose HEAD count cannot be read is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-132-nogit: failed to read unmerged commits of workspace HEAD' && [ -d '$WORKSPACES/dev-132-nogit' ] && ! printf '%s\n' '$out' | grep -q '^removed '"
reset_fixtures
make_detached_ws dev-133-canceled || exit 2
commit_work "$WORKSPACES/dev-133-canceled" 1 || exit 2
set_pr_list DEV-133 '[]'
set_ticket DEV-133 Canceled
run_cleanup
ok "detached canceled workspace with a commit at HEAD is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-133-canceled: workspace HEAD has 1 unmerged commit' && [ -d '$WORKSPACES/dev-133-canceled' ] && ! printf '%s\n' '$out' | grep -q '^removed '"
reset_fixtures
make_ws dev-134-merged DEV-134 1 || exit 2
set_claim DEV-134 "done"
set_pr_merged DEV-134 134
run_cleanup
ok "merged-done workspace with a commit at HEAD is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-134-merged: workspace HEAD has 1 commit(s) not in merged change request #134' && [ -d '$WORKSPACES/dev-134-merged' ] && ! printf '%s\n' '$out' | grep -q '^removed '"
reset_fixtures
make_ws dev-135-locked DEV-135 || exit 2
set_claim DEV-135 "done"
set_pr_merged DEV-135 135
"$SF/bin/claimctl.sh" lock DEV-135 || exit 2
run_cleanup
ok "workspace is held while its per-ticket claim lock is busy" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-135-locked: claim lock busy for DEV-135' && [ -d '$WORKSPACES/dev-135-locked' ] && ! printf '%s\n' '$out' | grep -q '^removed '"
"$SF/bin/claimctl.sh" unlock DEV-135
run_cleanup
ok "workspace is removed after its claim lock is released" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-135-locked (merged-done)$' && [ ! -e '$WORKSPACES/dev-135-locked' ]"
reset_fixtures
make_ws dev-136-notmerged DEV-136 || exit 2
set_claim DEV-136 "done"
set_pr_list DEV-136 '[{"number":136,"state":"closed"}]'
run_cleanup --pending
ok "pending exits 1 for a done claim workspace cleanup would only hold" "[ $rc = 1 ] && [ -z '$out' ]"
reset_fixtures
make_ws dev-137-unmergedhead DEV-137 1 || exit 2
set_claim DEV-137 "done"
set_pr_merged DEV-137 137
run_cleanup --pending
ok "pending exits 1 for a merged-done workspace with unmerged commits at HEAD" "[ $rc = 1 ] && [ -z '$out' ]"
reset_fixtures
make_ws dev-138-canceled DEV-138 || exit 2
set_claim DEV-138 released
set_pr_list DEV-138 '[]'
set_ticket DEV-138 Canceled
run_cleanup --pending
ok "pending exits 0 for a canceled-clean workspace cleanup would remove" "[ $rc = 0 ] && [ -z '$out' ]"
reset_fixtures
make_ws dev-139-lockedpending DEV-139 || exit 2
set_claim DEV-139 "done"
set_pr_merged DEV-139 139
"$SF/bin/claimctl.sh" lock DEV-139 || exit 2
run_cleanup --pending
LOCKED_PENDING_RC=$rc
"$SF/bin/claimctl.sh" unlock DEV-139
ok "pending exits 1 when the workspace would only be held for a busy claim lock" "[ $LOCKED_PENDING_RC = 1 ] && [ -z '$out' ]"

echo "--- AC16: two-project pending aggregation, evidence ownership and health precheck"
OTHER_WORKSPACES="$HOME/orca/workspaces/other-app"
OTHER_CO="$OTHER_WORKSPACES/dev-199-main"
mkdir -p "$OTHER_CO/src"
git_init_fast "$OTHER_CO" || exit 2
git -C "$OTHER_CO" config user.name Test
git -C "$OTHER_CO" config user.email test@example.com
git -C "$OTHER_CO" config maintenance.auto false
git -C "$OTHER_CO" config gc.auto 0
printf 'other\n' > "$OTHER_CO/README.md"
printf 'original\n' > "$OTHER_CO/src/mod.txt"
git -C "$OTHER_CO" add -A
git -C "$OTHER_CO" commit -qm initial
git init -q --bare "$T/origin-other.git" || exit 2
git -C "$OTHER_CO" remote add origin "$T/origin-other.git"
git -C "$OTHER_CO" push -q -u origin main
env PROJECT_NAME="Other App" GITHUB_REPO=acme/other-app TEAM=ENG2 LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$OTHER_CO" CHECKS_RE='^(unit)' "$D/setup/init.sh" add-repo </dev/null >/dev/null 2>&1 || { echo "setup/init.sh add-repo failed" >&2; exit 2; }
ok "other-app checkout sets maintenance.auto false and gc.auto 0" "[ \"\$(git -C '$OTHER_CO' config --get maintenance.auto)\" = false ] && [ \"\$(git -C '$OTHER_CO' config --get gc.auto)\" = 0 ]"
reset_two() {
  local d b
  reset_fixtures
  for d in "$OTHER_WORKSPACES"/*; do
    [ -e "$d" ] || continue
    [ "$d" = "$OTHER_CO" ] && continue
    git -C "$OTHER_CO" worktree remove --force "$d" >/dev/null 2>&1 || rm -rf "$d"
  done
  git -C "$OTHER_CO" worktree prune >/dev/null 2>&1
  for b in $(git -C "$OTHER_CO" for-each-ref --format='%(refname:short)' 'refs/heads/factory/*'); do
    git -C "$OTHER_CO" branch -D "$b" >/dev/null 2>&1
  done
  for d in "$SF/state/claims/other-app"/*; do [ -e "$d" ] && rm -rf "$d"; done
}
make_other_ws() { # NAME KEY
  git -C "$OTHER_CO" worktree add -q -b "factory/$2" "$OTHER_WORKSPACES/$1" origin/main
}
set_other_claim() { # KEY STAGE
  local d="$SF/state/claims/other-app/$1"
  mkdir -p "$d"
  printf '{"issue":"%s","repo":"acme/other-app","stage":"%s","stageStartedAt":"2026-01-01T00:00:00Z"}\n' "$1" "$2" > "$d/state.json"
}
run_cleanup_project() { # PROJECT [ARGS...]
  local p=$1; shift
  : > "$STUB_LOG"
  out=$(FACTORY_PROJECT="$p" "$CLEANUP" "$@" 2>&1); rc=$?
}
reset_two
make_ws dev-151-done DEV-151 || exit 2
set_claim DEV-151 "done"
set_pr_merged DEV-151 151
run_cleanup --pending
ok "pending exits 0 when the first project is pending and the second is empty" "[ $rc = 0 ]"
: > "$STUB_LOG"
"$SF/precheck-health.sh" >"$T/pre.out" 2>"$T/pre.err"; rc=$?
ok "precheck exits 0 when cleanup is pending only in the first project" "[ $rc = 0 ]"
reset_two
make_other_ws ops-151-done OPS-151 || exit 2
set_other_claim OPS-151 "done"
set_pr_merged OPS-151 151
run_cleanup --pending
ok "pending exits 0 when the first project is empty and the second is pending" "[ $rc = 0 ]"
reset_two
make_ws dev-153-unreadable DEV-153 || exit 2
mkdir -p "$SF/state/claims/test-app/DEV-153"
printf '{broken\n' > "$SF/state/claims/test-app/DEV-153/state.json"
run_cleanup --pending
ok "unreadable claim.json makes pending exit 2 even when the last project is empty" "[ $rc = 2 ] && printf '%s\n' '$out' | grep -q 'cannot read claim'"
reset_two
make_ws dev-154-unreadable DEV-154 || exit 2
mkdir -p "$SF/state/claims/test-app/DEV-154"
printf '{broken\n' > "$SF/state/claims/test-app/DEV-154/state.json"
make_other_ws ops-154-done OPS-154 || exit 2
set_other_claim OPS-154 "done"
set_pr_merged OPS-154 154
run_cleanup --pending
ok "unreadable claim.json makes pending exit 2 even when another project is pending" "[ $rc = 2 ] && printf '%s\n' '$out' | grep -q 'cannot read claim'"
: > "$STUB_LOG"
"$SF/precheck-health.sh" >"$T/pre.out" 2>"$T/pre.err"; rc=$?
ok "precheck exits 2 when one project has an unreadable claim and another is pending" "[ $rc = 2 ] && grep -q 'cleanup.sh --pending failed' '$T/pre.err'"
reset_two
mkdir -p "$SF/tmp/score-221.Old"
printf 'evidence\n' > "$SF/tmp/score-221.Old/evidence.md"
printf 'other-app\n' > "$SF/tmp/score-221.Old/.owner"
old_path "$SF/tmp/score-221.Old"
"$SF/bin/lock.sh" acquire score-other-app-221 suite-owner 90 || exit 2
run_cleanup_project "Test App"
ok "another project's evidence folder is not removed by this project's sweep" "[ -d '$SF/tmp/score-221.Old' ] && ! printf '%s\n' '$out' | grep -q 'removed score-221.Old'"
run_cleanup_project "Other App"
ok "the owning project's sweep holds its evidence while the owner's scorer lock is held" "printf '%s\n' '$out' | grep -q '^hold score-221.Old: scorer lock score-other-app-221 held$' && [ -d '$SF/tmp/score-221.Old' ]"
"$SF/bin/lock.sh" release score-other-app-221 suite-owner
run_cleanup_project "Other App"
ok "the owning project's sweep removes the evidence after the lock is released" "printf '%s\n' '$out' | grep -q '^removed score-221.Old (scoring)$' && [ ! -e '$SF/tmp/score-221.Old' ]"
reset_two
mkdir -p "$SF/tmp/score-222.OldNoOwner"
old_path "$SF/tmp/score-222.OldNoOwner"
run_cleanup_project "Test App"
ok "multi-project sweep holds an evidence folder with no ownership marker" "printf '%s\n' '$out' | grep -q '^hold score-222.OldNoOwner: cannot determine evidence owner$' && [ -d '$SF/tmp/score-222.OldNoOwner' ]"

echo "--- AC17: squash-merged workspaces are recognised"
reset_fixtures
make_ws dev-171-equal DEV-171 2 || exit 2
set_claim DEV-171 "done"
HEAD_171=$(git -C "$WORKSPACES/dev-171-equal" rev-parse HEAD)
set_pr_merged DEV-171 171 "$HEAD_171"
printf 'uncommitted note\n' > "$WORKSPACES/dev-171-equal/notes.txt"
run_cleanup
BK=$(ls -d "$SF"/backups/workspace-* 2>/dev/null | head -1)
ok "squash-merged workspace whose HEAD equals the pull request head is removed" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-171-equal (merged-done)$' && [ ! -e '$WORKSPACES/dev-171-equal' ]"
ok "squash-merged removal backs up the uncommitted file" "[ -n '$BK' ] && [ -f '$BK/notes.txt' ] && grep -qx 'uncommitted note' '$BK/notes.txt'"
ok "branch factory/DEV-171 is deleted after the squash-merged removal" "! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-171"

reset_fixtures
make_ws dev-172-ancestor DEV-172 2 || exit 2
set_claim DEV-172 "done"
HEAD_172=$(git -C "$WORKSPACES/dev-172-ancestor" rev-parse HEAD)
TREE_172=$(git -C "$WORKSPACES/dev-172-ancestor" rev-parse 'HEAD^{tree}')
NEXT_172=$(printf 'extra\n' | git -C "$CO" commit-tree "$TREE_172" -p "$HEAD_172")
set_pr_merged DEV-172 172 "$NEXT_172"
run_cleanup
ok "workspace HEAD that is an ancestor of the merged pull request head is removed" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-172-ancestor (merged-done)$' && [ ! -e '$WORKSPACES/dev-172-ancestor' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-172"

reset_fixtures
make_ws dev-173-extra DEV-173 1 || exit 2
set_claim DEV-173 "done"
PREV_173=$(git -C "$WORKSPACES/dev-173-extra" rev-parse HEAD~1)
set_pr_merged DEV-173 173 "$PREV_173"
run_cleanup
ok "workspace with one commit not in the merged pull request head is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-173-extra: workspace HEAD has 1 commit(s) not in merged change request #173$' && [ -d '$WORKSPACES/dev-173-extra' ] && ! printf '%s\n' '$out' | grep -q '^removed ' && [ -z \"\$(ls -A '$SF/backups' 2>/dev/null)\" ]"

reset_fixtures
make_ws dev-174-nohead DEV-174 1 || exit 2
set_claim DEV-174 "done"
set_pr_list DEV-174 '[{"number":174,"state":"merged"}]'
set_pr_view 174 merged
run_cleanup
ok "workspace whose pull request head is unreadable is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-174-nohead: failed to read change request #174 head' && [ -d '$WORKSPACES/dev-174-nohead' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

reset_fixtures
make_ws dev-175-canceled DEV-175 || exit 2
set_claim DEV-175 released
set_pr_list DEV-175 '[]'
set_ticket DEV-175 Canceled
run_cleanup
ok "canceled-clean removal leaves no branch factory/DEV-175" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-175-canceled (canceled-clean)$' && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-175"

reset_fixtures
make_ws dev-176-keepbr DEV-176 || exit 2
git -C "$WORKSPACES/dev-176-keepbr" checkout -q --detach origin/main || exit 2
HEAD_176=$(git -C "$CO" rev-parse origin/main)
git -C "$CO" worktree add -q --detach "$T/branch-extra-176" origin/main || exit 2
printf 'branch extra\n' >> "$T/branch-extra-176/README.md"
git -C "$T/branch-extra-176" add README.md
git -C "$T/branch-extra-176" commit -qm "branch extra"
EXTRA_176=$(git -C "$T/branch-extra-176" rev-parse HEAD)
git -C "$CO" worktree remove --force "$T/branch-extra-176"
git -C "$CO" update-ref refs/heads/factory/DEV-176 "$EXTRA_176"
set_claim DEV-176 "done"
set_pr_merged DEV-176 176 "$HEAD_176"
run_cleanup
ok "branch with an extra commit is kept after removal and reported" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-176-keepbr (merged-done)$' && printf '%s\n' '$out' | grep -q '^kept branch factory/DEV-176' && printf '%s\n' '$out' | grep -q '^cleanup: removed 1 workspace(s), 0 scoring folder(s), held 0, failed 0$' && git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-176 && [ ! -e '$WORKSPACES/dev-176-keepbr' ]"

reset_fixtures
make_ws dev-177-dry DEV-177 2 || exit 2
set_claim DEV-177 "done"
HEAD_177=$(git -C "$WORKSPACES/dev-177-dry" rev-parse HEAD)
set_pr_merged DEV-177 177 "$HEAD_177"
printf 'dry uncommitted\n' > "$WORKSPACES/dev-177-dry/dry.txt"
S0=$(snap)
run_cleanup --dry
S1=$(snap)
DRY_OUT=$out; DRY_RC=$rc
ok "dry run on a squash-merged workspace reports removal and changes nothing under HOME" "[ $DRY_RC = 0 ] && printf '%s\n' '$DRY_OUT' | grep -q '^removed dev-177-dry (merged-done)$' && snap_diff \"home\" \"\$S0\" \"\$S1\""
run_cleanup --pending
PENDING_OUT=$out; PENDING_RC=$rc
S2=$(snap)
ok "pending exits 0 with no output for a squash-merged workspace" "[ $PENDING_RC = 0 ] && [ -z '$PENDING_OUT' ] && snap_diff \"home\" \"\$S0\" \"\$S2\""
DRY_DEC=$(printf '%s\n' "$DRY_OUT" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
run_cleanup
NORM_DEC=$(printf '%s\n' "$out" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
ok "squash-merged dry decisions equal a real run and the branch is deleted" "[ $rc = 0 ] && [ '$DRY_DEC' = '$NORM_DEC' ] && printf '%s\n' '$NORM_DEC' | grep -q '^removed dev-177-dry (merged-done)$' && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-177"

reset_fixtures
make_ws dev-178-extra DEV-178 2 || exit 2
set_claim DEV-178 "done"
PREV_178=$(git -C "$WORKSPACES/dev-178-extra" rev-parse HEAD~1)
set_pr_merged DEV-178 178 "$PREV_178"
run_cleanup --pending
ok "pending exits 1 for a squash-merged workspace with an extra local commit" "[ $rc = 1 ] && [ -z '$out' ] && [ -d '$WORKSPACES/dev-178-extra' ]"

reset_fixtures
make_ws dev-179-remote DEV-179 2 || exit 2
set_claim DEV-179 "done"
REMOTE_179=$(make_remote_head factory/DEV-179 refs/heads/remote-pr-179) || exit 2
set_pr_merged DEV-179 179 "$REMOTE_179"
if git -C "$CO" cat-file -e "$REMOTE_179^{commit}" 2>/dev/null; then
  echo "test setup failed: remote-only PR head exists in the local checkout" >&2
  exit 2
fi
rm -f "$CO/.git/FETCH_HEAD"
S0=$(snap)
G0=$(snap_git "$CO")
run_cleanup --dry
DRY_179_OUT=$out; DRY_179_RC=$rc
S1=$(snap); G1=$(snap_git "$CO")
ok "dry run with an ancestor workspace HEAD and a remote-only PR head reports removal" "[ $DRY_179_RC = 0 ] && printf '%s\n' '$DRY_179_OUT' | grep -q '^removed dev-179-remote (merged-done)$' && [ -d '$WORKSPACES/dev-179-remote' ]"
ok "dry run with a remote-only PR head changes nothing under HOME, in the checkout objects or fetch metadata" "snap_diff \"home\" \"\$S0\" \"\$S1\" && snap_diff \"checkout .git\" \"\$G0\" \"\$G1\" && [ ! -e '$CO/.git/FETCH_HEAD' ]"
run_cleanup --pending
PENDING_179_OUT=$out; PENDING_179_RC=$rc
S2=$(snap); G2=$(snap_git "$CO")
ok "pending with a remote-only PR head exits 0 and changes nothing under HOME, in the checkout objects or fetch metadata" "[ $PENDING_179_RC = 0 ] && [ -z '$PENDING_179_OUT' ] && snap_diff \"home\" \"\$S0\" \"\$S2\" && snap_diff \"checkout .git\" \"\$G0\" \"\$G2\" && [ ! -e '$CO/.git/FETCH_HEAD' ]"
DRY_179_DEC=$(printf '%s\n' "$DRY_179_OUT" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
run_cleanup
NORM_179_DEC=$(printf '%s\n' "$out" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
ok "remote-only head dry decisions equal a real run and the real run still fetches the missing head" "[ $rc = 0 ] && [ '$DRY_179_DEC' = '$NORM_179_DEC' ] && printf '%s\n' '$NORM_179_DEC' | grep -q '^removed dev-179-remote (merged-done)$' && [ ! -e '$WORKSPACES/dev-179-remote' ] && git -C '$CO' cat-file -e '$REMOTE_179^{commit}' 2>/dev/null && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-179"

reset_fixtures
make_ws dev-180-ssh DEV-180 2 || exit 2
set_claim DEV-180 "done"
REMOTE_180=$(make_remote_head factory/DEV-180 refs/heads/remote-pr-180) || exit 2
set_pr_merged DEV-180 180 "$REMOTE_180"
cat > "$T/fake-ssh" <<'EOS'
#!/bin/bash
for last; do :; done
exec bash -c "$last"
EOS
chmod +x "$T/fake-ssh"
git -C "$CO" config core.sshCommand "$T/fake-ssh"
git -C "$CO" remote set-url origin "ssh://factory-test$T/origin.git"
if git -C "$CO" cat-file -e "$REMOTE_180^{commit}" 2>/dev/null; then
  echo "test setup failed: remote-only PR head exists in the local checkout" >&2
  exit 2
fi
rm -f "$CO/.git/FETCH_HEAD"
S0=$(snap)
G0=$(snap_git "$CO")
run_cleanup --dry
DRY_180_OUT=$out; DRY_180_RC=$rc
S1=$(snap); G1=$(snap_git "$CO")
ok "dry run keeps a checkout-local core.sshCommand for a remote-only PR head and reports removal" "[ $DRY_180_RC = 0 ] && printf '%s\n' '$DRY_180_OUT' | grep -q '^removed dev-180-ssh (merged-done)$' && [ -d '$WORKSPACES/dev-180-ssh' ]"
ok "dry run with a checkout-local core.sshCommand changes nothing under HOME or in the checkout" "snap_diff \"home\" \"\$S0\" \"\$S1\" && snap_diff \"checkout .git\" \"\$G0\" \"\$G1\" && [ ! -e '$CO/.git/FETCH_HEAD' ]"
run_cleanup --pending
PENDING_180_OUT=$out; PENDING_180_RC=$rc
S2=$(snap); G2=$(snap_git "$CO")
ok "pending keeps a checkout-local core.sshCommand for a remote-only PR head and exits 0" "[ $PENDING_180_RC = 0 ] && [ -z '$PENDING_180_OUT' ] && snap_diff \"home\" \"\$S0\" \"\$S2\" && snap_diff \"checkout .git\" \"\$G0\" \"\$G2\" && [ ! -e '$CO/.git/FETCH_HEAD' ]"
run_cleanup
ok "a real run with a checkout-local core.sshCommand still removes the workspace" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-180-ssh (merged-done)$' && [ ! -e '$WORKSPACES/dev-180-ssh' ] && git -C '$CO' cat-file -e '$REMOTE_180^{commit}' 2>/dev/null && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-180"
git -C "$CO" config --unset core.sshCommand
git -C "$CO" remote set-url origin "$T/origin.git"

echo "--- DEV-646: released, no-code and re-merged workspaces"
reset_fixtures
make_ws dev-301-released DEV-301 || exit 2
set_claim DEV-301 released
set_pr_list DEV-301 '[]'
set_ticket DEV-301 "In Progress"
run_cleanup
ok "released claim with clean branch and no worker is removed as released-clean" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-301-released (released-clean)$' && [ ! -e '$WORKSPACES/dev-301-released' ] && printf '%s\n' '$out' | grep -q '^cleanup: removed 1 workspace(s), 0 scoring folder(s), held 0, failed 0$'"
ok "released-clean removal deletes branch factory/DEV-301" "! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-301"
ok "released-clean removal logs the removal line" "jq -es 'map(select(.stage==\"cleanup\" and .issue==\"DEV-301\" and (.result|contains(\"removed workspace dev-301-released (released-clean)\"))))|length==1' '$SF/logs/factory.jsonl' >/dev/null"

reset_fixtures
make_ws dev-302-nocode DEV-302 || exit 2
set_claim DEV-302 "done"
set_pr_list DEV-302 '[]'
set_ticket DEV-302 Done
run_cleanup
ok "done claim with Done ticket and no change request is removed as done-no-change-request" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-302-nocode (done-no-change-request)$' && [ ! -e '$WORKSPACES/dev-302-nocode' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-302"

reset_fixtures
make_ws dev-303-noclaim DEV-303 || exit 2
set_pr_list DEV-303 '[]'
set_ticket DEV-303 Done
[ ! -d "$SF/state/claims/test-app/DEV-303" ] || exit 2
run_cleanup
ok "Done ticket with no claim directory and no change request is removed as done-no-change-request" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-303-noclaim (done-no-change-request)$' && [ ! -e '$WORKSPACES/dev-303-noclaim' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-303"

reset_fixtures
make_ws dev-304-remerged DEV-304 || exit 2
BASE_304=$(git -C "$WORKSPACES/dev-304-remerged" rev-parse HEAD)
printf 'temporary\n' > "$WORKSPACES/dev-304-remerged/temp.txt"
git -C "$WORKSPACES/dev-304-remerged" add temp.txt
git -C "$WORKSPACES/dev-304-remerged" commit -qm "add temporary file"
rm "$WORKSPACES/dev-304-remerged/temp.txt"
git -C "$WORKSPACES/dev-304-remerged" add -A
git -C "$WORKSPACES/dev-304-remerged" commit -qm "remove temporary file"
set_claim DEV-304 "done"
set_pr_merged DEV-304 304 "$BASE_304"
run_cleanup
ok "re-merged workspace with an identical tree is removed as merged-identical" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-304-remerged (merged-identical)$' && [ ! -e '$WORKSPACES/dev-304-remerged' ]"
ok "merged-identical removal deletes branch factory/DEV-304 and counts 1" "! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-304 && printf '%s\n' '$out' | grep -q '^cleanup: removed 1 workspace(s), 0 scoring folder(s), held 0, failed 0$'"

reset_fixtures
make_ws dev-305-changed DEV-305 1 || exit 2
set_claim DEV-305 "done"
BASE_305=$(git -C "$WORKSPACES/dev-305-changed" rev-parse HEAD~1)
set_pr_merged DEV-305 305 "$BASE_305"
run_cleanup
ok "merged change request with a later commit that changes content is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-305-changed: workspace HEAD has 1 commit(s) not in merged change request #305$' && [ -d '$WORKSPACES/dev-305-changed' ] && [ -z \"\$(ls -A '$SF/backups' 2>/dev/null)\" ]"

reset_fixtures
make_ws dev-306-closed DEV-306 || exit 2
set_claim DEV-306 "done"
set_pr_list DEV-306 '[{"number":306,"state":"closed"}]'
set_ticket DEV-306 Done
run_cleanup
ok "done workspace with only a closed change request is held as no merged change request" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-306-closed: claim stage done but no merged change request for factory/DEV-306$' && [ -d '$WORKSPACES/dev-306-closed' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

reset_fixtures
make_ws dev-307-prnum DEV-307 || exit 2
set_claim DEV-307 "done"
jq '.prNumber=307' "$SF/state/claims/test-app/DEV-307/state.json" > "$T/claim307" && mv "$T/claim307" "$SF/state/claims/test-app/DEV-307/state.json"
set_pr_list DEV-307 '[]'
set_ticket DEV-307 Done
run_cleanup
ok "done workspace whose claim records a prNumber is held as no merged change request" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-307-prnum: claim stage done but no merged change request for factory/DEV-307$' && [ -d '$WORKSPACES/dev-307-prnum' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

dev646_remerged() { # NAME KEY
  local name=$1 key=$2 base
  reset_fixtures
  make_ws "$name" "$key" || return 1
  base=$(git -C "$WORKSPACES/$name" rev-parse HEAD) || return 1
  printf 'temporary\n' > "$WORKSPACES/$name/temp.txt" || return 1
  git -C "$WORKSPACES/$name" add temp.txt || return 1
  git -C "$WORKSPACES/$name" commit -qm "add temporary file" || return 1
  rm "$WORKSPACES/$name/temp.txt" || return 1
  git -C "$WORKSPACES/$name" add -A || return 1
  git -C "$WORKSPACES/$name" commit -qm "remove temporary file" || return 1
  set_claim "$key" "done"
  set_pr_merged "$key" "${key#DEV-}" "$base"
}

reset_fixtures
make_ws dev-401-planrel DEV-401 || exit 2
set_claim DEV-401 released
set_pr_list DEV-401 '[]'
set_ticket DEV-401 "In Progress"
printf 'DEV-401 plan\n' > "$WORKSPACES/dev-401-planrel/FACTORY_PLAN.md"
run_cleanup
BK_401=$(ls -d "$SF"/backups/workspace-* 2>/dev/null | head -1)
ok "released-clean removal ignores only an untracked root FACTORY_PLAN.md and backs it up" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-401-planrel (released-clean)$' && [ ! -e '$WORKSPACES/dev-401-planrel' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-401 && [ -n '$BK_401' ] && grep -qx 'DEV-401 plan' '$BK_401/FACTORY_PLAN.md'"

reset_fixtures
make_ws dev-402-plandone DEV-402 || exit 2
set_claim DEV-402 "done"
set_pr_list DEV-402 '[]'
set_ticket DEV-402 Done
printf 'DEV-402 plan\n' > "$WORKSPACES/dev-402-plandone/FACTORY_PLAN.md"
run_cleanup
BK_402=$(ls -d "$SF"/backups/workspace-* 2>/dev/null | head -1)
ok "done-no-change-request removal ignores the root plan file and backs it up" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-402-plandone (done-no-change-request)$' && [ ! -e '$WORKSPACES/dev-402-plandone' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-402 && [ -n '$BK_402' ] && grep -qx 'DEV-402 plan' '$BK_402/FACTORY_PLAN.md'"

reset_fixtures
make_ws dev-403-planplus DEV-403 || exit 2
set_claim DEV-403 released
set_pr_list DEV-403 '[]'
set_ticket DEV-403 "In Progress"
printf 'DEV-403 plan\n' > "$WORKSPACES/dev-403-planplus/FACTORY_PLAN.md"
printf 'other untracked\n' > "$WORKSPACES/dev-403-planplus/other.txt"
run_cleanup
ok "workspace with FACTORY_PLAN.md plus another untracked file is still held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-403-planplus: workspace has uncommitted or untracked files$' && [ -d '$WORKSPACES/dev-403-planplus' ] && [ -f '$WORKSPACES/dev-403-planplus/FACTORY_PLAN.md' ] && [ -z \"\$(ls -A '$SF/backups' 2>/dev/null)\" ] && ! printf '%s\n' '$out' | grep -q '^removed '"

dev646_remerged dev-404-idworker DEV-404 || exit 2
set_claim_worker DEV-404 "done" disp-404
set_worker_show disp-404 "$(worker_show_json working 2026-01-01T00:00:00Z)"
run_cleanup
ok "merged-identical with a running worker is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-404-idworker: worker is still running for DEV-404$' && [ -d '$WORKSPACES/dev-404-idworker' ] && git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-404 && ! printf '%s\n' '$out' | grep -q '^removed '"

dev646_remerged dev-405-idopen DEV-405 || exit 2
set_pr_list DEV-405 '[{"number":405,"state":"merged"},{"number":406,"state":"open"}]'
run_cleanup
ok "merged-identical with an open change request is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-405-idopen: open pull request on factory/DEV-405$' && [ -d '$WORKSPACES/dev-405-idopen' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

dev646_remerged dev-406-idbackupfail DEV-406 || exit 2
cp "$SF/bin/backup-worktree.sh" "$T/backup-dev646-id.real"
printf '#!/bin/bash\necho "backup-worktree: simulated failure" >&2\nexit 1\n' > "$SF/bin/backup-worktree.sh"
chmod +x "$SF/bin/backup-worktree.sh"
run_cleanup
cp "$T/backup-dev646-id.real" "$SF/bin/backup-worktree.sh"
chmod +x "$SF/bin/backup-worktree.sh"
ok "merged-identical is kept with a failed backup" "[ $rc = 1 ] && printf '%s\n' '$out' | grep -q '^failed dev-406-idbackupfail: backup failed' && [ -d '$WORKSPACES/dev-406-idbackupfail' ] && git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-406 && grep -q 'REMOVAL FAILED: backup failed' '$SF/logs/factory.jsonl'"

dev646_remerged dev-407-idworkerfail DEV-407 || exit 2
set_claim_worker DEV-407 "done" disp-407
mkdir -p "$STUB_CTRL/worker-show"
: > "$STUB_CTRL/worker-show/disp-407.fail"
run_cleanup
ok "merged-identical with unreadable worker status is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-407-idworkerfail: failed to read worker status for DEV-407$' && [ -d '$WORKSPACES/dev-407-idworkerfail' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

dev646_remerged dev-408-idviewfail DEV-408 || exit 2
printf 'fail\n' > "$STUB_CTRL/view/408.fail"
run_cleanup
ok "merged-identical with unreadable change request state is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-408-idviewfail: failed to read change request #408 state for factory/DEV-408$' && [ -d '$WORKSPACES/dev-408-idviewfail' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

dev646_remerged dev-409-idlistfail DEV-409 || exit 2
printf 'fail\n' > "$STUB_CTRL/list/factory_DEV-409.json.fail"
run_cleanup
ok "merged-identical with unreadable change request list is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-409-idlistfail: failed to read change requests for factory/DEV-409$' && [ -d '$WORKSPACES/dev-409-idlistfail' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

reset_fixtures
make_ws dev-410-mdoneworker DEV-410 || exit 2
HEAD_410=$(git -C "$WORKSPACES/dev-410-mdoneworker" rev-parse HEAD)
set_claim_worker DEV-410 "done" disp-410
set_pr_merged DEV-410 410 "$HEAD_410"
set_worker_show disp-410 "$(worker_show_json working 2026-01-01T00:00:00Z)"
run_cleanup
ok "merged-done still removes with a running worker" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-410-mdoneworker (merged-done)$' && [ ! -e '$WORKSPACES/dev-410-mdoneworker' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-410"

reset_fixtures
make_ws dev-411-mdoneworkerfail DEV-411 || exit 2
HEAD_411=$(git -C "$WORKSPACES/dev-411-mdoneworkerfail" rev-parse HEAD)
set_claim_worker DEV-411 "done" disp-411
set_pr_merged DEV-411 411 "$HEAD_411"
mkdir -p "$STUB_CTRL/worker-show"
: > "$STUB_CTRL/worker-show/disp-411.fail"
run_cleanup
ok "merged-done still removes with unreadable worker status" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-411-mdoneworkerfail (merged-done)$' && [ ! -e '$WORKSPACES/dev-411-mdoneworkerfail' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-411"

reset_fixtures
make_ws dev-412-stalearray DEV-412 || exit 2
set_claim DEV-412 released
set_pr_list DEV-412 '[]'
set_ticket DEV-412 "In Progress"
set_claim_worker DEV-412 released disp-412cur
jq '.staleDispatchIds=["disp-412stale"]' "$SF/state/claims/test-app/DEV-412/state.json" > "$T/state-dev646.json" && mv "$T/state-dev646.json" "$SF/state/claims/test-app/DEV-412/state.json"
set_worker_show disp-412stale "$(worker_show_json working 2026-01-01T00:00:00Z)"
run_cleanup
ok "released-clean with a live worker in staleDispatchIds is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-412-stalearray: worker is still running for DEV-412$' && [ -d '$WORKSPACES/dev-412-stalearray' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

reset_fixtures
make_ws dev-413-stalelegacy DEV-413 || exit 2
set_claim DEV-413 released
set_pr_list DEV-413 '[]'
set_ticket DEV-413 "In Progress"
set_claim_worker DEV-413 released disp-413cur
jq '.staleDispatchId="disp-413old"' "$SF/state/claims/test-app/DEV-413/state.json" > "$T/state-dev646.json" && mv "$T/state-dev646.json" "$SF/state/claims/test-app/DEV-413/state.json"
set_worker_show disp-413old "$(worker_show_json working 2026-01-01T00:00:00Z)"
run_cleanup
ok "released-clean with a live legacy staleDispatchId worker is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-413-stalelegacy: worker is still running for DEV-413$' && [ -d '$WORKSPACES/dev-413-stalelegacy' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

reset_fixtures
make_ws dev-414-stalefail DEV-414 || exit 2
set_claim DEV-414 released
set_pr_list DEV-414 '[]'
set_ticket DEV-414 "In Progress"
set_claim_worker DEV-414 released disp-414cur
jq '.staleDispatchIds=["disp-414stale"]' "$SF/state/claims/test-app/DEV-414/state.json" > "$T/state-dev646.json" && mv "$T/state-dev646.json" "$SF/state/claims/test-app/DEV-414/state.json"
mkdir -p "$STUB_CTRL/worker-show"
: > "$STUB_CTRL/worker-show/disp-414stale.fail"
run_cleanup
ok "released-clean with unreadable stale worker status is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-414-stalefail: failed to read worker status for DEV-414$' && [ -d '$WORKSPACES/dev-414-stalefail' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

reset_fixtures
make_ws dev-415-stalelegacyfail DEV-415 || exit 2
set_claim DEV-415 released
set_pr_list DEV-415 '[]'
set_ticket DEV-415 "In Progress"
set_claim_worker DEV-415 released disp-415cur
jq '.staleDispatchId="disp-415old"' "$SF/state/claims/test-app/DEV-415/state.json" > "$T/state-dev646.json" && mv "$T/state-dev646.json" "$SF/state/claims/test-app/DEV-415/state.json"
mkdir -p "$STUB_CTRL/worker-show"
: > "$STUB_CTRL/worker-show/disp-415old.fail"
run_cleanup
ok "released-clean with unreadable legacy stale worker status is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-415-stalelegacyfail: failed to read worker status for DEV-415$' && [ -d '$WORKSPACES/dev-415-stalelegacyfail' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

reset_fixtures
make_ws dev-416-stalesettled DEV-416 || exit 2
set_claim DEV-416 released
set_pr_list DEV-416 '[]'
set_ticket DEV-416 "In Progress"
set_claim_worker DEV-416 released disp-416cur
jq '.staleDispatchIds=["disp-416stale"]' "$SF/state/claims/test-app/DEV-416/state.json" > "$T/state-dev646.json" && mv "$T/state-dev646.json" "$SF/state/claims/test-app/DEV-416/state.json"
run_cleanup
ok "released-clean removes when recorded stale dispatch workers are settled" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-416-stalesettled (released-clean)$' && [ ! -e '$WORKSPACES/dev-416-stalesettled' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-416 && grep -q 'worker-show --dispatch disp-416stale' '$STUB_LOG'"

dev646_remerged dev-417-relid DEV-417 || exit 2
set_claim DEV-417 released
set_ticket DEV-417 "In Progress"
run_cleanup
ok "released claim with merged change request and identical tree is removed as merged-identical" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-417-relid (merged-identical)$' && [ ! -e '$WORKSPACES/dev-417-relid' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-417"

dev646_remerged dev-418-noclaimid DEV-418 || exit 2
rm -rf "$SF/state/claims/test-app/DEV-418"
run_cleanup
ok "claimless workspace with merged change request and identical tree is removed as merged-identical" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-418-noclaimid (merged-identical)$' && [ ! -e '$WORKSPACES/dev-418-noclaimid' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-418"

dev646_remerged dev-419-relidworker DEV-419 || exit 2
set_claim DEV-419 released
set_ticket DEV-419 "In Progress"
set_claim_worker DEV-419 released disp-419
set_worker_show disp-419 "$(worker_show_json working 2026-01-01T00:00:00Z)"
run_cleanup
ok "released merged-identical with a running worker is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-419-relidworker: worker is still running for DEV-419$' && [ -d '$WORKSPACES/dev-419-relidworker' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

dev646_remerged dev-420-noclaimviewfail DEV-420 || exit 2
rm -rf "$SF/state/claims/test-app/DEV-420"
printf 'fail\n' > "$STUB_CTRL/view/420.fail"
run_cleanup
ok "claimless merged-identical with unreadable change request state is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-420-noclaimviewfail: failed to read change request #420 state for factory/DEV-420$' && [ -d '$WORKSPACES/dev-420-noclaimviewfail' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

dev646_remerged dev-421-activeclaim DEV-421 || exit 2
set_claim DEV-421 review
run_cleanup
ok "active claim on any other stage always holds a merged-identical workspace" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-421-activeclaim: active claim (stage review)$' && [ -d '$WORKSPACES/dev-421-activeclaim' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

reset_fixtures
make_ws dev-422-noclaimchanged DEV-422 1 || exit 2
BASE_422=$(git -C "$WORKSPACES/dev-422-noclaimchanged" rev-parse HEAD~1)
set_pr_merged DEV-422 422 "$BASE_422"
run_cleanup
ok "claimless workspace whose later merged commit changes content is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-422-noclaimchanged: .*unmerged commit' && [ -d '$WORKSPACES/dev-422-noclaimchanged' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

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

for kind in released "done"; do
  if [ "$kind" = released ]; then KN=321; else KN=341; fi

  num=$KN; key="DEV-$num"; name="dev-$num-unmerged"
  dev646_make "$kind" "$name" "$key" 1 || exit 2
  run_cleanup
  ok "$kind workspace with an extra commit and real changes is held with unmerged commits" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: .*unmerged commit' && [ -d '$WORKSPACES/$name' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 1)); key="DEV-$num"; name="dev-$num-modified"
  dev646_make "$kind" "$name" "$key" || exit 2
  printf 'modified\n' > "$WORKSPACES/$name/src/mod.txt"
  run_cleanup
  ok "$kind workspace with an uncommitted tracked file is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: workspace has uncommitted or untracked files$' && [ -d '$WORKSPACES/$name' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 2)); key="DEV-$num"; name="dev-$num-untracked"
  dev646_make "$kind" "$name" "$key" || exit 2
  printf 'untracked\n' > "$WORKSPACES/$name/untracked.txt"
  run_cleanup
  ok "$kind workspace with an untracked file is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: workspace has uncommitted or untracked files$' && [ -d '$WORKSPACES/$name' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 3)); key="DEV-$num"; name="dev-$num-openpr"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_pr_list "$key" "[{\"number\":$num,\"state\":\"open\"}]"
  run_cleanup
  ok "$kind workspace with an open change request is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: open pull request on factory/$key$' && [ -d '$WORKSPACES/$name' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 4)); key="DEV-$num"; name="dev-$num-worker"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_claim_worker "$key" "$kind" "disp-$num"
  set_worker_show "disp-$num" "$(worker_show_json working 2026-01-01T00:00:00Z)"
  run_cleanup
  ok "$kind workspace with a running worker is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: worker is still running for $key$' && [ -d '$WORKSPACES/$name' ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"

  num=$((KN + 5)); key="DEV-$num"; name="dev-$num-backupfail"
  dev646_make "$kind" "$name" "$key" || exit 2
  cp "$SF/bin/backup-worktree.sh" "$T/backup-dev646.real"
  printf '#!/bin/bash\necho "backup-worktree: simulated failure" >&2\nexit 1\n' > "$SF/bin/backup-worktree.sh"
  chmod +x "$SF/bin/backup-worktree.sh"
  run_cleanup
  cp "$T/backup-dev646.real" "$SF/bin/backup-worktree.sh"
  chmod +x "$SF/bin/backup-worktree.sh"
  ok "$kind workspace kept with a failed backup exits 1 and logs REMOVAL FAILED" "[ $rc = 1 ] && printf '%s\n' '$out' | grep -q '^failed $name: backup failed' && [ -d '$WORKSPACES/$name' ] && git -C '$CO' show-ref --verify --quiet refs/heads/factory/$key && grep -q 'REMOVAL FAILED: backup failed' '$SF/logs/factory.jsonl' && printf '%s\n' '$out' | grep -q '^cleanup: removed 0 workspace(s), 0 scoring folder(s), held 0, failed 1$'"

  num=$((KN + 6)); key="DEV-$num"; name="dev-$num-linearfail"
  dev646_make "$kind" "$name" "$key" || exit 2
  printf 'fail\n' > "$STUB_CTRL/linear/$key.fail"
  run_cleanup
  ok "$kind workspace with an unreadable ticket read is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: failed to read Linear ticket $key$' && [ -d '$WORKSPACES/$name' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 7)); key="DEV-$num"; name="dev-$num-workerfail"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_claim_worker "$key" "$kind" "disp-$num"
  mkdir -p "$STUB_CTRL/worker-show"
  : > "$STUB_CTRL/worker-show/disp-$num.fail"
  run_cleanup
  ok "$kind workspace with unreadable worker-show status is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: failed to read worker status for $key$' && [ -d '$WORKSPACES/$name' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 8)); key="DEV-$num"; name="dev-$num-nogit"
  reset_fixtures
  mkdir -p "$WORKSPACES/$name"
  if [ "$kind" = released ]; then
    set_claim "$key" released
    set_ticket "$key" "In Progress"
  else
    set_claim "$key" "done"
    set_ticket "$key" Done
  fi
  set_pr_list "$key" '[]'
  run_cleanup
  ok "$kind workspace that is not a git directory is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: failed to read unmerged commits of workspace HEAD$' && [ -d '$WORKSPACES/$name' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 9)); key="DEV-$num"; name="dev-$num-statusfail"
  dev646_make "$kind" "$name" "$key" || exit 2
  REAL_GIT=$(command -v git)
  mkdir -p "$T/gitstub-dev646"
  cat > "$T/gitstub-dev646/git" <<EOS
#!/bin/bash
if [ "\$1" = "-C" ] && [ "\$2" = "$WORKSPACES/$name" ] && [ "\$3" = "status" ]; then exit 1; fi
exec "$REAL_GIT" "\$@"
EOS
  chmod +x "$T/gitstub-dev646/git"
  : > "$STUB_LOG"
  out=$(PATH="$T/gitstub-dev646:$PATH" "$CLEANUP" 2>&1); rc=$?
  rm -rf "$T/gitstub-dev646"
  ok "$kind workspace with unreadable git status is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: failed to read workspace status$' && [ -d '$WORKSPACES/$name' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 10)); key="DEV-$num"; name="dev-$num-claimfail"
  reset_fixtures
  make_ws "$name" "$key" || exit 2
  mkdir -p "$SF/state/claims/test-app/$key"
  printf '{broken\n' > "$SF/state/claims/test-app/$key/state.json"
  run_cleanup
  ok "$kind workspace with an unreadable claim is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: failed to read claim $key$' && [ -d '$WORKSPACES/$name' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 11)); key="DEV-$num"; name="dev-$num-forgefail"
  dev646_make "$kind" "$name" "$key" || exit 2
  printf 'fail\n' > "$STUB_CTRL/list/factory_${key}.json.fail"
  run_cleanup
  ok "$kind workspace with an unreadable change request list is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: failed to read change requests for factory/$key$' && [ -d '$WORKSPACES/$name' ] && ! printf '%s\n' '$out' | grep -q '^removed '"
done

echo "--- DEV-791: cleanup follows a worker whose dispatch handed on to a later one"
for kind in released "done"; do
  if [ "$kind" = released ]; then KN=791; else KN=811; fi

  num=$KN; key="DEV-$num"; name="dev-$num-livechain"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_claim_worker "$key" "$kind" disp-A
  set_worker_show disp-A "$(worker_show_json_handed_on disp-B)"
  set_worker_show disp-B "$(worker_show_json working 2026-01-01T00:01:00Z)"
  run_cleanup
  ok "$kind workspace with a live handed-on worker is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: worker is still running for $key$' && [ -d '$WORKSPACES/$name' ] && git -C '$CO' show-ref --verify --quiet refs/heads/factory/$key && ! printf '%s\n' '$out' | grep -q '^removed ' && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"

  num=$((KN + 1)); key="DEV-$num"; name="dev-$num-livechain2"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_claim_worker "$key" "$kind" disp-A
  set_worker_show disp-A "$(worker_show_json_handed_on disp-B)"
  set_worker_show disp-B "$(worker_show_json_handed_on disp-C)"
  set_worker_show disp-C "$(worker_show_json working 2026-01-01T00:01:00Z)"
  run_cleanup
  ok "$kind workspace with a live worker two hops into the chain is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: worker is still running for $key$' && [ -d '$WORKSPACES/$name' ] && git -C '$CO' show-ref --verify --quiet refs/heads/factory/$key && ! printf '%s\n' '$out' | grep -q '^removed ' && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"

  num=$((KN + 2)); key="DEV-$num"; name="dev-$num-settledchain"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_claim_worker "$key" "$kind" disp-A
  set_worker_show disp-A "$(worker_show_json_handed_on disp-B)"
  set_worker_show disp-B "$(worker_show_json settled 2026-01-01T00:01:00Z)"
  run_cleanup
  ok "$kind workspace with a settled handed-on chain is removed with its branch" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed $name ' && [ ! -e '$WORKSPACES/$name' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/$key"

  num=$((KN + 3)); key="DEV-$num"; name="dev-$num-chainfail"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_claim_worker "$key" "$kind" disp-A
  set_worker_show disp-A "$(worker_show_json_handed_on disp-B)"
  mkdir -p "$STUB_CTRL/worker-show"
  : > "$STUB_CTRL/worker-show/disp-B.fail"
  run_cleanup
  ok "$kind workspace with an unreadable handed-on chain is held and names the chain" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -qF 'hold $name: failed to read worker status for $key (worker disp-A chain could not be read)' && [ -d '$WORKSPACES/$name' ] && git -C '$CO' show-ref --verify --quiet refs/heads/factory/$key && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 4)); key="DEV-$num"; name="dev-$num-chainloop"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_claim_worker "$key" "$kind" disp-A
  set_worker_show disp-A "$(worker_show_json_handed_on disp-B)"
  set_worker_show disp-B "$(worker_show_json_handed_on disp-A)"
  run_cleanup
  ok "$kind workspace with a looping handed-on chain is held and names the chain" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -qF 'hold $name: failed to read worker status for $key (worker disp-A chain could not be read)' && [ -d '$WORKSPACES/$name' ] && git -C '$CO' show-ref --verify --quiet refs/heads/factory/$key && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 5)); key="DEV-$num"; name="dev-$num-chaincap"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_claim_worker "$key" "$kind" disp-A
  for hop in A B C D E F; do
    case "$hop" in
      A) nxt=B;; B) nxt=C;; C) nxt=D;; D) nxt=E;; E) nxt=F;; F) nxt=G;;
    esac
    set_worker_show "disp-$hop" "$(worker_show_json_handed_on "disp-$nxt")"
  done
  run_cleanup
  ok "$kind workspace with a handed-on chain past the hop cap is held and names the chain" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -qF 'hold $name: failed to read worker status for $key (worker disp-A chain could not be read)' && [ -d '$WORKSPACES/$name' ] && git -C '$CO' show-ref --verify --quiet refs/heads/factory/$key && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 6)); key="DEV-$num"; name="dev-$num-chaingone"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_claim_worker "$key" "$kind" disp-A
  set_worker_show disp-A "$(worker_show_json_handed_on disp-B)"
  mkdir -p "$STUB_CTRL/worker-show"
  : > "$STUB_CTRL/worker-show/disp-B.gone"
  run_cleanup
  ok "$kind workspace with a gone latest dispatch in the chain is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -qF 'hold $name: failed to read worker status for $key (worker disp-A chain could not be read)' && [ -d '$WORKSPACES/$name' ] && git -C '$CO' show-ref --verify --quiet refs/heads/factory/$key && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 7)); key="DEV-$num"; name="dev-$num-stalechain"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_claim_worker "$key" "$kind" "" 'del(.dispatchId) | .staleDispatchIds=["disp-S"]'
  set_worker_show disp-S "$(worker_show_json_handed_on disp-S2)"
  set_worker_show disp-S2 "$(worker_show_json working 2026-01-01T00:01:00Z)"
  run_cleanup
  ok "$kind stranded dispatch id chain to a live worker is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: worker is still running for $key$' && [ -d '$WORKSPACES/$name' ] && git -C '$CO' show-ref --verify --quiet refs/heads/factory/$key && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 8)); key="DEV-$num"; name="dev-$num-nohandover"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_claim_worker "$key" "$kind" disp-X
  set_worker_show disp-X "$(worker_show_json settled 2999-01-01T00:01:00Z)"
  run_cleanup
  ok "$kind single dispatch with no handover is read once by each gate and adds no chain hop" "[ $rc = 0 ] && [ \"\$(grep -c '^orca orchestration worker-show --dispatch disp-X' '$STUB_LOG')\" = 2 ] && ! grep -q '^orca orchestration worker-release ' '$STUB_LOG'"
done

echo "--- DEV-791: claim_worker_running stoppedDispatchId and gone-chain checks stay fail-closed"

reset_fixtures
make_ws dev-795-f2gone DEV-795 || exit 2
set_claim_worker DEV-795 released "" 'del(.dispatchId) | .staleDispatchIds=["disp-f2-a"]'
set_pr_list DEV-795 '[]'
set_ticket DEV-795 "In Progress"
set_worker_show disp-f2-a "$(worker_show_json_handed_on disp-f2-b)"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-f2-b.gone"
run_cleanup
ok "a gone latest dispatch in a stale chain keeps the recorded id and the workspace with a chain reason" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -qF 'hold dev-795-f2gone: failed to read worker status for DEV-795 (worker disp-f2-a chain could not be read)' && jq -e '.staleDispatchIds==[\"disp-f2-a\"]' '$SF/state/claims/test-app/DEV-795/state.json' >/dev/null && [ -d '$WORKSPACES/dev-795-f2gone' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

reset_fixtures
make_ws dev-796-f3stopped DEV-796 || exit 2
set_claim_worker DEV-796 released disp-f3-a '.stoppedDispatchId="disp-f3-a"'
set_pr_list DEV-796 '[]'
set_ticket DEV-796 "In Progress"
set_worker_show disp-f3-a "$(worker_show_json_handed_on disp-f3-b)"
set_worker_show disp-f3-b "$(worker_show_json working "$(date -u +%FT%TZ)")"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-f3-a.fail"
run_cleanup
ok "a failed read of a stoppedDispatchId is unreadable and keeps the workspace" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-796-f3stopped: failed to read worker status for DEV-796$' && [ -d '$WORKSPACES/dev-796-f3stopped' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

reset_fixtures
make_ws dev-797-f3chain DEV-797 || exit 2
set_claim_worker DEV-797 released disp-f3c-a '.stoppedDispatchId="disp-f3c-a"'
set_pr_list DEV-797 '[]'
set_ticket DEV-797 "In Progress"
set_worker_show disp-f3c-a "$(worker_show_json_handed_on disp-f3c-b)"
set_worker_show disp-f3c-b "$(worker_show_json working "$(date -u +%FT%TZ)")"
run_cleanup
ok "a stoppedDispatchId that handed on to a live dispatch keeps the workspace" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-797-f3chain: worker is still running for DEV-797$' && [ -d '$WORKSPACES/dev-797-f3chain' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

echo "--- DEV-791: the idle pass leaves a handed-on chain alone unless the latest dispatch is settled"

reset_fixtures
make_ws dev-900-curlive DEV-900 || exit 2
set_claim_worker DEV-900 released disp-900-a
set_pr_list DEV-900 '[]'
set_ticket DEV-900 "In Progress"
set_worker_show disp-900-a "$(worker_show_json_handed_on disp-900-b)"
set_worker_show disp-900-b "$(worker_show_json working "$(date -u +%FT%TZ)")"
run_cleanup
run_cleanup
ok "a current dispatch handed on to a live latest dispatch is left alone" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.dispatchId==\"disp-900-a\" and (has(\"stoppedDispatchId\")|not)' '$SF/state/claims/test-app/DEV-900/state.json' >/dev/null && [ ! -e '$SF/state/claims/test-app/DEV-900/idle-worker-disp-900-a.json' ] && [ ! -e '$SF/state/claims/test-app/DEV-900/idle-worker-disp-900-b.json' ]"

reset_fixtures
make_ws dev-901-curidlelive DEV-901 || exit 2
set_claim_worker DEV-901 released disp-901-a
set_pr_list DEV-901 '[]'
set_ticket DEV-901 "In Progress"
set_worker_show disp-901-a "$(worker_show_json_handed_on disp-901-b)"
set_worker_show disp-901-b "$(worker_show_json idle "$(date -u +%FT%TZ)")"
run_cleanup
run_cleanup
ok "a current dispatch handed on to a live, idle latest dispatch is still left alone" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && jq -e '.dispatchId==\"disp-901-a\" and (has(\"stoppedDispatchId\")|not)' '$SF/state/claims/test-app/DEV-901/state.json' >/dev/null && [ ! -e '$SF/state/claims/test-app/DEV-901/idle-worker-disp-901-a.json' ] && [ ! -e '$SF/state/claims/test-app/DEV-901/idle-worker-disp-901-b.json' ]"

reset_fixtures
make_ws dev-902-curgone DEV-902 || exit 2
set_claim_worker DEV-902 released disp-902-a
set_pr_list DEV-902 '[]'
set_ticket DEV-902 "In Progress"
set_worker_show disp-902-a "$(worker_show_json_handed_on disp-902-b)"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-902-b.gone"
run_cleanup
run_cleanup
ok "a current dispatch handed on to a gone latest dispatch is left alone" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.dispatchId==\"disp-902-a\" and (has(\"stoppedDispatchId\")|not)' '$SF/state/claims/test-app/DEV-902/state.json' >/dev/null"

reset_fixtures
make_ws dev-903-curunreadable DEV-903 || exit 2
set_claim_worker DEV-903 released disp-903-a
set_pr_list DEV-903 '[]'
set_ticket DEV-903 "In Progress"
set_worker_show disp-903-a "$(worker_show_json_handed_on disp-903-b)"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-903-b.fail"
run_cleanup
run_cleanup
ok "a current dispatch handed on to an unreadable latest dispatch is left alone" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && jq -e '.dispatchId==\"disp-903-a\" and (has(\"stoppedDispatchId\")|not)' '$SF/state/claims/test-app/DEV-903/state.json' >/dev/null"

reset_fixtures
make_ws dev-904-staleleave DEV-904 || exit 2
set_claim_worker DEV-904 released "" 'del(.dispatchId) | .staleDispatchIds=["disp-904-a"]'
set_pr_list DEV-904 '[]'
set_ticket DEV-904 "In Progress"
set_worker_show disp-904-a "$(worker_show_json_handed_on disp-904-b)"
set_worker_show disp-904-b "$(worker_show_json working "$(date -u +%FT%TZ)")"
run_cleanup
run_cleanup
ok "a stale dispatch handed on to a live latest dispatch is left alone" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && jq -e '.staleDispatchIds==[\"disp-904-a\"]' '$SF/state/claims/test-app/DEV-904/state.json' >/dev/null && [ ! -e '$SF/state/claims/test-app/DEV-904/idle-worker-disp-904-a.json' ] && [ ! -e '$SF/state/claims/test-app/DEV-904/idle-worker-disp-904-b.json' ]"

reset_fixtures
make_ws dev-905-stalegone DEV-905 || exit 2
set_claim_worker DEV-905 released "" 'del(.dispatchId) | .staleDispatchIds=["disp-905-a"]'
set_pr_list DEV-905 '[]'
set_ticket DEV-905 "In Progress"
set_worker_show disp-905-a "$(worker_show_json_handed_on disp-905-b)"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-905-b.gone"
run_cleanup
run_cleanup
ok "a stale dispatch handed on to a gone latest dispatch keeps the stale id" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && jq -e '.staleDispatchIds==[\"disp-905-a\"]' '$SF/state/claims/test-app/DEV-905/state.json' >/dev/null"

reset_fixtures
make_ws dev-906-staleunreadable DEV-906 || exit 2
set_claim_worker DEV-906 released "" 'del(.dispatchId) | .staleDispatchIds=["disp-906-a"]'
set_pr_list DEV-906 '[]'
set_ticket DEV-906 "In Progress"
set_worker_show disp-906-a "$(worker_show_json_handed_on disp-906-b)"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-906-b.fail"
run_cleanup
run_cleanup
ok "a stale dispatch handed on to an unreadable latest dispatch keeps the stale id" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && jq -e '.staleDispatchIds==[\"disp-906-a\"]' '$SF/state/claims/test-app/DEV-906/state.json' >/dev/null"

echo "--- DEV-791: a handed-on chain that fully settles is closed as on origin/main"

DEV791_SETTLE_OLD=$(utc_ago 7 H)
reset_fixtures
make_ws dev-907-cursettled DEV-907 || exit 2
set_claim_worker DEV-907 released disp-907-a
set_pr_list DEV-907 '[]'
set_ticket DEV-907 "In Progress"
set_worker_show disp-907-a "$(worker_show_json_handed_on disp-907-b "$DEV791_SETTLE_OLD")"
set_worker_show disp-907-b "$(worker_show_json settled "$(date -u +%FT%TZ)")"
run_cleanup
ok "a current dispatch whose whole handed-on chain is settled is released and recorded as stopped" "[ $rc = 0 ] && grep -q '^orca orchestration worker-release --dispatch disp-907-a ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-907-a\"' '$SF/state/claims/test-app/DEV-907/state.json' >/dev/null"

echo "--- DEV-791 (F10): a recorded dispatch without its own hand-over still ages under its own marker, even when a stale id hands on to it"

DEV791_F10_OLD=$(( $(date -u +%s) - 7 * 3600 ))
reset_fixtures
make_ws dev-910-f10 DEV-910 || exit 2
set_claim_worker DEV-910 released disp-910-b '.staleDispatchIds=["disp-910-a"]'
set_pr_list DEV-910 '[]'
set_ticket DEV-910 Done
set_worker_show disp-910-a "$(worker_show_json_handed_on disp-910-b)"
set_worker_show disp-910-b "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-910 disp-910-b "$DEV791_F10_OLD"
run_cleanup
ok "F10: a live idle dispatch that is also the target of a stale id's hand-over still ages and stops under its own marker" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-910-b ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-910-b\"' '$SF/state/claims/test-app/DEV-910/state.json' >/dev/null && printf '%s\n' '$out' | grep -q '^stopped worker disp-910-b for DEV-910 ' && jq -e '.staleDispatchIds==[\"disp-910-a\"]' '$SF/state/claims/test-app/DEV-910/state.json' >/dev/null"

reset_fixtures
set_claim_worker DEV-891 released "" 'del(.dispatchId) | .stoppedDispatchId="disp-iso-1" | .staleDispatchIds=["disp-iso-1","disp-iso-2"]'
set_ticket DEV-891 "In Progress"
set_pr_list DEV-891 '[]'
set_worker_show disp-iso-2 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-891 disp-iso-1 "$(( $(date -u +%s) - 7 * 3600 ))"
set_idle_marker DEV-891 disp-iso-2 "$(date -u +%s)"
run_cleanup
ok "clearing one stopped stale dispatch's marker leaves another stale id's marker untouched" "[ $rc = 0 ] && [ ! -e '$SF/state/claims/test-app/DEV-891/idle-worker-disp-iso-1.json' ] && [ -f '$SF/state/claims/test-app/DEV-891/idle-worker-disp-iso-2.json' ] && jq -e '.staleDispatchIds==[\"disp-iso-2\"]' '$SF/state/claims/test-app/DEV-891/state.json' >/dev/null"

reset_fixtures
make_ws dev-361-dryrel DEV-361 || exit 2
set_claim DEV-361 released
set_pr_list DEV-361 '[]'
set_ticket DEV-361 "In Progress"
S0=$(snap); G0=$(snap_git "$CO")
run_cleanup --dry
S1=$(snap); G1=$(snap_git "$CO")
DRY_361_OUT=$out; DRY_361_RC=$rc
ok "dry run reports released-clean and changes nothing" "[ $DRY_361_RC = 0 ] && printf '%s\n' '$DRY_361_OUT' | grep -q '^removed dev-361-dryrel (released-clean)$' && [ -d '$WORKSPACES/dev-361-dryrel' ] && snap_diff \"home\" \"\$S0\" \"\$S1\" && snap_diff \"checkout .git\" \"\$G0\" \"\$G1\""
run_cleanup --pending
PENDING_361_OUT=$out; PENDING_361_RC=$rc; S2=$(snap); G2=$(snap_git "$CO")
ok "pending exits 0 for released-clean and changes nothing" "[ $PENDING_361_RC = 0 ] && [ -z '$PENDING_361_OUT' ] && snap_diff \"home\" \"\$S0\" \"\$S2\" && snap_diff \"checkout .git\" \"\$G0\" \"\$G2\""
DRY_361_DEC=$(printf '%s\n' "$DRY_361_OUT" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
run_cleanup
NORM_361_DEC=$(printf '%s\n' "$out" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
ok "released-clean dry and pending decisions match a real removal" "[ $rc = 0 ] && [ '$DRY_361_DEC' = '$NORM_361_DEC' ] && printf '%s\n' '$NORM_361_DEC' | grep -q '^removed dev-361-dryrel (released-clean)$' && [ ! -e '$WORKSPACES/dev-361-dryrel' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-361"

reset_fixtures
make_ws dev-362-dryid DEV-362 || exit 2
BASE_362=$(git -C "$WORKSPACES/dev-362-dryid" rev-parse HEAD)
printf 'temporary\n' > "$WORKSPACES/dev-362-dryid/temp.txt"
git -C "$WORKSPACES/dev-362-dryid" add temp.txt
git -C "$WORKSPACES/dev-362-dryid" commit -qm "add temporary file"
rm "$WORKSPACES/dev-362-dryid/temp.txt"
git -C "$WORKSPACES/dev-362-dryid" add -A
git -C "$WORKSPACES/dev-362-dryid" commit -qm "remove temporary file"
set_claim DEV-362 "done"
set_pr_merged DEV-362 362 "$BASE_362"
S0=$(snap); G0=$(snap_git "$CO")
run_cleanup --dry
S1=$(snap); G1=$(snap_git "$CO")
DRY_362_OUT=$out; DRY_362_RC=$rc
ok "dry run reports merged-identical and changes nothing" "[ $DRY_362_RC = 0 ] && printf '%s\n' '$DRY_362_OUT' | grep -q '^removed dev-362-dryid (merged-identical)$' && [ -d '$WORKSPACES/dev-362-dryid' ] && snap_diff \"home\" \"\$S0\" \"\$S1\" && snap_diff \"checkout .git\" \"\$G0\" \"\$G1\""
run_cleanup --pending
PENDING_362_OUT=$out; PENDING_362_RC=$rc
# shellcheck disable=SC2034 # S2 is referenced by the ok/eval assertion below
S2=$(snap)
# shellcheck disable=SC2034 # G2 is referenced by the ok/eval assertion below
G2=$(snap_git "$CO")
ok "pending exits 0 for merged-identical and changes nothing" "[ $PENDING_362_RC = 0 ] && [ -z '$PENDING_362_OUT' ] && snap_diff \"home\" \"\$S0\" \"\$S2\" && snap_diff \"checkout .git\" \"\$G0\" \"\$G2\""
DRY_362_DEC=$(printf '%s\n' "$DRY_362_OUT" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
run_cleanup
NORM_362_DEC=$(printf '%s\n' "$out" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
ok "merged-identical dry and pending decisions match a real removal" "[ $rc = 0 ] && [ '$DRY_362_DEC' = '$NORM_362_DEC' ] && printf '%s\n' '$NORM_362_DEC' | grep -q '^removed dev-362-dryid (merged-identical)$' && [ ! -e '$WORKSPACES/dev-362-dryid' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-362"

reset_fixtures
make_ws dev-363-heldrel DEV-363 || exit 2
set_claim DEV-363 released
set_pr_list DEV-363 '[]'
set_ticket DEV-363 "In Progress"
printf 'dirty\n' > "$WORKSPACES/dev-363-heldrel/dirty.txt"
S0=$(snap); G0=$(snap_git "$CO")
run_cleanup --pending
S1=$(snap); G1=$(snap_git "$CO")
ok "pending exits 1 for a held released-clean variant and writes nothing" "[ $rc = 1 ] && [ -z '$out' ] && [ -d '$WORKSPACES/dev-363-heldrel' ] && snap_diff \"home\" \"\$S0\" \"\$S1\" && snap_diff \"checkout .git\" \"\$G0\" \"\$G1\""

reset_fixtures
make_ws dev-364-helddone DEV-364 || exit 2
set_claim DEV-364 "done"
set_pr_list DEV-364 '[{"number":364,"state":"closed"}]'
set_ticket DEV-364 Done
run_cleanup --pending
ok "pending exits 1 for a held done-no-change-request variant and writes nothing" "[ $rc = 1 ] && [ -z '$out' ] && [ -d '$WORKSPACES/dev-364-helddone' ]"

reset_fixtures
make_ws dev-365-heldid DEV-365 1 || exit 2
set_claim DEV-365 "done"
BASE_365=$(git -C "$WORKSPACES/dev-365-heldid" rev-parse HEAD~1)
set_pr_merged DEV-365 365 "$BASE_365"
S0=$(snap)
# shellcheck disable=SC2034 # G0 is referenced by the ok/eval assertion below
G0=$(snap_git "$CO")
run_cleanup --pending
S1=$(snap)
# shellcheck disable=SC2034 # G1 is referenced by the ok/eval assertion below
G1=$(snap_git "$CO")
ok "pending exits 1 for a held merged-identical variant and writes nothing" "[ $rc = 1 ] && [ -z '$out' ] && [ -d '$WORKSPACES/dev-365-heldid' ] && snap_diff \"home\" \"\$S0\" \"\$S1\" && snap_diff \"checkout .git\" \"\$G0\" \"\$G1\""

reset_fixtures
make_ws dev-381-reclaim DEV-381 || exit 2
set_claim DEV-381 released
set_pr_list DEV-381 '[]'
set_ticket DEV-381 "In Progress"
run_cleanup
ok "released-clean workspace removed before re-claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-381-reclaim (released-clean)$' && [ ! -e '$WORKSPACES/dev-381-reclaim' ]"
ok "removed workspace leaves no worktree entry" "! git -C '$CO' worktree list --porcelain | grep -qF '$WORKSPACES/dev-381-reclaim'"
printf '%s\n' '{"result":{"issue":{"identifier":"DEV-381","state":{"name":"In Progress"}},"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}' > "$STUB_CTRL/linear/DEV-381.raw"
FACTORY_PROJECT="Test App" "$SF/bin/claimctl.sh" claim DEV-381 > "$T/claim381.out" 2>&1; claim_rc=$?
ok "released ticket can be claimed again after removal" "[ $claim_rc = 0 ] && jq -e '.stage==\"claimed\"' '$SF/state/claims/test-app/DEV-381/state.json' >/dev/null"
: > "$STUB_LOG"
orca worktree create --repo name:test-app --name dev-381-fresh --base-branch origin/main --branch factory/DEV-381 --setup skip --json >/dev/null 2>&1; wrc=$?
ok "fresh worktree for factory/DEV-381 is created through orca worktree create after branch deletion" "[ $wrc = 0 ] && [ -d '$WORKSPACES/dev-381-fresh' ] && git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-381 && grep -q '^orca worktree create .*--branch factory/DEV-381' '$STUB_LOG' && [ \"\$(git -C '$WORKSPACES/dev-381-fresh' rev-parse --abbrev-ref HEAD)\" = 'factory/DEV-381' ]"

reset_fixtures
make_ws dev-382-reclaim DEV-382 || exit 2
set_claim DEV-382 released
set_pr_list DEV-382 '[]'
set_ticket DEV-382 "In Progress"
run_cleanup
ok "released-clean workspace removed before re-claim with old branch present" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-382-reclaim (released-clean)$' && [ ! -e '$WORKSPACES/dev-382-reclaim' ]"
git -C "$CO" branch factory/DEV-382 origin/main || exit 2
ok "old local branch recreated after a simulated failed branch delete" "git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-382"
printf '%s\n' '{"result":{"issue":{"identifier":"DEV-382","state":{"name":"In Progress"}},"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}' > "$STUB_CTRL/linear/DEV-382.raw"
FACTORY_PROJECT="Test App" "$SF/bin/claimctl.sh" claim DEV-382 > "$T/claim382.out" 2>&1; claim_rc=$?
ok "released ticket can be claimed again when its old local branch still exists" "[ $claim_rc = 0 ] && jq -e '.stage==\"claimed\"' '$SF/state/claims/test-app/DEV-382/state.json' >/dev/null"
: > "$STUB_LOG"
orca worktree create --repo name:test-app --name dev-382-fresh --base-branch origin/main --branch factory/DEV-382 --setup skip --json >/dev/null 2>&1; wrc=$?
ok "fresh worktree on the existing factory/DEV-382 branch is created through orca worktree create" "[ $wrc = 0 ] && [ -d '$WORKSPACES/dev-382-fresh' ] && grep -q '^orca worktree create .*--branch factory/DEV-382' '$STUB_LOG' && [ \"\$(git -C '$WORKSPACES/dev-382-fresh' rev-parse --abbrev-ref HEAD)\" = 'factory/DEV-382' ] && [ \"\$(git -C '$WORKSPACES/dev-382-fresh' rev-parse HEAD)\" = \"\$(git -C '$CO' rev-parse origin/main)\" ]"

echo "--- AC14: no em dash or en dash in added script, test or documentation text"
DASH_FILES=("$D/bin/cleanup.sh" "$D/bin/finish.sh" "$D/tests/cleanup-suite.sh" "$D/docs/PLAYBOOK.md" "$D/docs/GUIDE.md" "$D/automations/health-sweep.txt" "$D/prechecks/precheck-health.sh" "$D/bin/lib.sh")
for f in "$D"/docs/playbook/*.md "$D"/docs/guide/*.md; do if [ -e "$f" ]; then DASH_FILES+=("$f"); fi; done
DASH=$(LC_ALL=C grep -nE $'\xe2\x80\x94|\xe2\x80\x93' "${DASH_FILES[@]}" 2>/dev/null || true)
ok "no added script, test or documentation text contains an em dash or en dash" "[ -z '$DASH' ]"

OLD_IDLE_EPOCH=$(( $(date -u +%s) - 7 * 3600 ))
YOUNG_IDLE_EPOCH=$(( $(date -u +%s) - 1 * 3600 ))

echo "--- DEV-571 AC1: a settled worker with a reclaimable terminal on a released claim is released"
reset_fixtures
set_claim_worker DEV-201 released disp-1
set_worker_show disp-1 "$(worker_show_json settled 2026-01-01T00:00:00Z)"
run_cleanup
ok "settled worker with a reclaimable terminal on a released claim is released" "[ $rc = 0 ] && grep -q '^orca orchestration worker-release --dispatch disp-1 ' '$STUB_LOG' && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && printf '%s\n' '$out' | grep -q '^stopped worker disp-1 for DEV-201 (claim released, idle '"
ok "the release records stoppedDispatchId on the claim" "jq -e '.stoppedDispatchId==\"disp-1\" and (.workerStoppedAt|type)==\"string\"' '$SF/state/claims/test-app/DEV-201/state.json' >/dev/null"
ok "a worker release keeps the summary line unchanged" "printf '%s\n' '$out' | tail -1 | grep -q '^cleanup: removed 0 workspace(s), 0 scoring folder(s), held 0, failed 0$'"
ok "a worker release logs one stopped worker JSONL line" "jq -s -e 'any(.[]; .stage==\"worker\" and .issue==\"DEV-201\" and (.result|contains(\"stopped worker disp-1\")))' '$SF/logs/factory.jsonl' >/dev/null"
reset_fixtures
set_claim_worker DEV-202 released disp-2
set_worker_show disp-2 "$(worker_show_json stopped 2026-01-01T00:00:00Z)"
run_cleanup
ok "a stopped worker whose terminal is already released is recorded without an Orca worker call" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-2\"' '$SF/state/claims/test-app/DEV-202/state.json' >/dev/null && printf '%s\n' '$out' | grep -q '^stopped worker disp-2 for DEV-202 (claim released, idle '"

echo "--- DEV-571 AC1b: a live unreported idle worker whose turn is done is stopped"
reset_fixtures
set_claim_worker DEV-203 released disp-3
set_worker_show disp-3 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-203 disp-3 "$OLD_IDLE_EPOCH"
run_cleanup
ok "live unreported idle worker is stopped with worker-stop" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-3 ' '$STUB_LOG' && ! grep -q '^orca orchestration worker-release ' '$STUB_LOG' && printf '%s\n' '$out' | grep -q '^stopped worker disp-3 for DEV-203 (claim released, idle '"
ok "the idle stop records stoppedDispatchId on the claim" "jq -e '.stoppedDispatchId==\"disp-3\" and (.workerStoppedAt|type)==\"string\"' '$SF/state/claims/test-app/DEV-203/state.json' >/dev/null"

echo "--- DEV-571 AC2: a live pull request or merge queue lock protects the worker"
reset_fixtures
set_claim_worker DEV-204 "done" disp-4 '.prNumber=204'
set_worker_show disp-4 "$(worker_show_json settled 2026-01-01T00:00:00Z)"
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" acquire pr-204 suite-owner 90 || exit 2
run_cleanup
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" release pr-204 suite-owner
ok "settled worker under a live pr lock is not released" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e 'has(\"stoppedDispatchId\")|not' '$SF/state/claims/test-app/DEV-204/state.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-205 "done" disp-5
set_worker_show disp-5 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-205 disp-5 "$OLD_IDLE_EPOCH"
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" acquire merge-queue merge-DEV-205-pr205 90 || exit 2
run_cleanup
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" release merge-queue merge-DEV-205-pr205
ok "idle worker under a merge queue lock for its pull request is not stopped" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e 'has(\"stoppedDispatchId\")|not' '$SF/state/claims/test-app/DEV-205/state.json' >/dev/null"

echo "--- F2 (DEV-596 fix round 1): a lock.sh exit other than 0 or 1 counts as held, idle worker left alone"
reset_fixtures
set_claim_worker DEV-238 "done" disp-238
set_worker_show disp-238 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-238 disp-238 "$OLD_IDLE_EPOCH"
cp "$SF/bin/lock.sh" "$SF/bin/lock.sh.real"
cat > "$SF/bin/lock.sh" <<'EOS'
#!/bin/bash
if [ "$1" = show ] && [ "$2" = merge-queue ]; then
  echo "simulated lock.sh failure" >&2
  exit 3
fi
exec "$(dirname "$0")/lock.sh.real" "$@"
EOS
chmod +x "$SF/bin/lock.sh"
run_cleanup
mv "$SF/bin/lock.sh.real" "$SF/bin/lock.sh"
ok "a lock.sh exit other than 0 or 1 for merge-queue counts as held and leaves the idle worker alone" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e 'has(\"stoppedDispatchId\")|not' '$SF/state/claims/test-app/DEV-238/state.json' >/dev/null"

echo "--- DEV-571 AC3: a working worker is not stopped"
reset_fixtures
set_claim_worker DEV-206 released disp-6
set_worker_show disp-6 "$(worker_show_json working 2026-01-01T00:00:00Z)"
run_cleanup
ok "a working worker is not stopped" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && ! printf '%s\n' '$out' | grep -q 'stopped worker'"

echo "--- DEV-571 AC4: the idle threshold keeps younger workers and falls back to 6 hours"
reset_fixtures
set_claim_worker DEV-207 released disp-7
YOUNG_AT=$(utc_ago 1 H)
set_worker_show disp-7 "$(worker_show_json idle "$YOUNG_AT")"
set_idle_marker DEV-207 disp-7 "$YOUNG_IDLE_EPOCH"
run_cleanup
ok "a live idle worker younger than the 6 hour default is not stopped" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"
reset_fixtures
set_claim_worker DEV-208 released disp-8
set_worker_show disp-8 "$(worker_show_json settled "$YOUNG_AT")"
run_cleanup
ok "a settled worker with a reclaimable terminal younger than the 6 hour default is not released" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"
OLD_AT=$(utc_ago 7 H)
set_claim_worker DEV-209 released disp-9
set_worker_show disp-9 "$(worker_show_json idle "$OLD_AT")"
set_idle_marker DEV-209 disp-9 "$OLD_IDLE_EPOCH"
FACTORY_CLEANUP_WORKER_MAX_IDLE_HOURS=0 run_cleanup
ok "a zero threshold falls back to 6 hours and stops the older live idle worker" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-9 ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-9\"' '$SF/state/claims/test-app/DEV-209/state.json' >/dev/null"
set_claim_worker DEV-210 released disp-10
set_worker_show disp-10 "$(worker_show_json settled "$OLD_AT")"
FACTORY_CLEANUP_WORKER_MAX_IDLE_HOURS=not-a-number run_cleanup
ok "a non-numeric threshold falls back to the 6 hour default and releases the older settled worker" "[ $rc = 0 ] && grep -q '^orca orchestration worker-release --dispatch disp-10 ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-10\"' '$SF/state/claims/test-app/DEV-210/state.json' >/dev/null"

echo "--- DEV-571 AC5: a stop is attempted and logged once across sweeps"
reset_fixtures
set_claim_worker DEV-211 "done" disp-11
set_worker_show disp-11 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-211 disp-11 "$OLD_IDLE_EPOCH"
: > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"
out1=$("$CLEANUP" 2>&1); rc1=$?
out2=$("$CLEANUP" 2>&1); rc2=$?
ok "two cleanup runs make one worker-stop call" "[ $rc1 = 0 ] && [ $rc2 = 0 ] && [ \"\$(grep -c '^orca orchestration worker-stop --dispatch disp-11 ' '$STUB_LOG')\" = 1 ]"
ok "two cleanup runs log one stopped worker line" "[ \"\$(grep -c 'stopped worker disp-11' '$SF/logs/factory.jsonl')\" = 1 ] && printf '%s\n' '$out1' | grep -q '^stopped worker disp-11 ' && ! printf '%s\n' '$out2' | grep -q 'stopped worker'"

echo "--- DEV-571 AC6: active stages, onHold holds and claims at the worker stage are never stopped"
reset_fixtures
set_claim_worker DEV-212 dev disp-12
set_worker_show disp-12 "$(worker_show_json settled 2026-01-01T00:00:00Z)"
run_cleanup
ok "a settled worker on an active dev claim still at its stage is not stopped" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"
reset_fixtures
set_claim_worker DEV-213 idea-design disp-13
set_worker_show disp-13 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-213 disp-13 "$OLD_IDLE_EPOCH"
run_cleanup
ok "a worker on an active idea stage is not stopped" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"
reset_fixtures
set_claim_worker DEV-214 "done" disp-14 '.onHold=true'
set_worker_show disp-14 "$(worker_show_json settled 2026-01-01T00:00:00Z)"
run_cleanup
ok "a worker on a claim parked on an owner question is not stopped" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"

echo "--- DEV-571 AC6b: an active claim moved past the worker's stage still closes that idle worker"
reset_fixtures
set_claim_worker DEV-215 dev disp-15 '.dispatchStage="review"'
set_worker_show disp-15 "$(worker_show_json settled 2026-01-01T00:00:00Z)"
run_cleanup
ok "a settled worker whose claim moved to another stage is released" "[ $rc = 0 ] && grep -q '^orca orchestration worker-release --dispatch disp-15 ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-15\"' '$SF/state/claims/test-app/DEV-215/state.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-216 dev disp-16 '.dispatchStage="review"'
set_worker_show disp-16 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-216 disp-16 "$OLD_IDLE_EPOCH"
run_cleanup
ok "a live idle worker whose claim moved to another stage is stopped" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-16 ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-16\"' '$SF/state/claims/test-app/DEV-216/state.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-217 dev disp-17 '.dispatchStage="dev"'
set_worker_show disp-17 "$(worker_show_json settled 2026-01-01T00:00:00Z)"
run_cleanup
ok "a worker whose dispatch stage matches the current claim stage is left alone" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"

echo "--- DEV-571 AC7: dry run reports the stop and calls nothing"
reset_fixtures
set_claim_worker DEV-218 released disp-18
set_worker_show disp-18 "$(worker_show_json settled 2026-01-01T00:00:00Z)"
run_cleanup --dry
ok "dry run prints would stop worker" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^would stop worker disp-18 for DEV-218 (claim released, idle '"
ok "dry run calls no worker command and records nothing" "! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e 'has(\"stoppedDispatchId\")|not' '$SF/state/claims/test-app/DEV-218/state.json' >/dev/null && [ ! -s '$SF/logs/factory.jsonl' ]"

echo "--- DEV-571: dry run leaves a stopped stale-dispatch reconciliation read-only"
reset_fixtures
set_claim_worker DEV-249 dev disp-249 '.stoppedDispatchId="disp-stale-stopped" | .staleDispatchIds=["disp-stale-stopped"]'
set_idle_marker DEV-249 disp-stale-stopped "$OLD_IDLE_EPOCH"
state_249="$SF/state/claims/test-app/DEV-249/state.json"
marker_249="$SF/state/claims/test-app/DEV-249/idle-worker-disp-stale-stopped.json"
state_before=$(cat "$state_249")
marker_before=$(cat "$marker_249")
S0=$(snap)
run_cleanup --dry
S1=$(snap)
ok "dry run reports would clear stale dispatch and leaves a sane exit and summary" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^would clear stale dispatch disp-stale-stopped for DEV-249$' && printf '%s\n' '$out' | tail -1 | grep -q '^cleanup: removed 0 workspace(s), 0 scoring folder(s), held 0, failed 0$'"
ok "dry run does not rewrite claim state or delete the idle marker" "[ \"\$(cat '$state_249')\" = '$state_before' ] && [ -f '$marker_249' ] && [ \"\$(cat '$marker_249')\" = '$marker_before' ] && jq -e '.stoppedDispatchId==\"disp-stale-stopped\" and .staleDispatchIds==[\"disp-stale-stopped\"]' '$state_249' >/dev/null"
ok "dry run changes nothing under HOME during stale-dispatch reconciliation" "snap_diff \"home\" \"\$S0\" \"\$S1\""

echo "--- DEV-571 AC8: unreadable worker-show stops nothing and leaves no hold line"
reset_fixtures
set_claim_worker DEV-219 released disp-19
mkdir -p "$STUB_CTRL/worker-show"
: > "$STUB_CTRL/worker-show/disp-19.fail"
run_cleanup
ok "a failed worker-show stops nothing, prints no hold line and keeps the summary" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && ! printf '%s\n' '$out' | grep -q '^hold ' && [ \"\$(printf '%s\n' \"\$out\" | tail -1)\" = 'cleanup: removed 0 workspace(s), 0 scoring folder(s), held 0, failed 0' ]"
rm -f "$STUB_CTRL/worker-show/disp-19.fail"
: > "$STUB_CTRL/worker-show/disp-19.empty"
run_cleanup
ok "an empty worker-show stops nothing and keeps the summary unchanged" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && ! printf '%s\n' '$out' | grep -q '^hold ' && printf '%s\n' '$out' | tail -1 | grep -q '^cleanup: removed 0 workspace(s), 0 scoring folder(s), held 0, failed 0$'"

echo "--- DEV-571 AC9: a live worker with a missing or unrecognized activity is never treated as idle"
reset_fixtures
set_claim_worker DEV-220 released disp-20
set_worker_show disp-20 "$(worker_show_json no-activity 2026-01-01T00:00:00Z)"
run_cleanup
ok "a worker-show with no activity field on a live worker is not stopped" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && ! printf '%s\n' '$out' | grep -q 'stopped worker'"
reset_fixtures
set_claim_worker DEV-221 released disp-21
set_worker_show disp-21 "$(worker_show_json paused 2026-01-01T00:00:00Z)"
run_cleanup
ok "a worker-show with an unrecognized activity value is not stopped" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && ! printf '%s\n' '$out' | grep -q 'stopped worker'"

echo "--- DEV-571: a failed release on a settled reclaimable worker is not recorded as stopped"
reset_fixtures
set_claim_worker DEV-222 released disp-22
set_worker_show disp-22 "$(worker_show_json settled 2026-01-01T00:00:00Z)"
mkdir -p "$STUB_CTRL/worker-release"
: > "$STUB_CTRL/worker-release/disp-22.fail"
run_cleanup
ok "a failed settled worker release warns, exits 0 and keeps failed 0" "[ $rc = 0 ] && grep -q 'WARNING: worker stop failed for disp-22' '$SF/logs/factory.jsonl' && printf '%s\n' '$out' | tail -1 | grep -q '^cleanup: removed 0 workspace(s), 0 scoring folder(s), held 0, failed 0$' && ! printf '%s\n' '$out' | grep -q '^stopped worker '"
ok "a failed settled worker release records nothing despite the worker status being settled" "jq -e 'has(\"stoppedDispatchId\")|not' '$SF/state/claims/test-app/DEV-222/state.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-223 released disp-23
set_worker_show disp-23 "$(worker_show_json settled 2026-01-01T00:00:00Z)"
mkdir -p "$STUB_CTRL/worker-release"
: > "$STUB_CTRL/worker-release/disp-23.retained"
run_cleanup
ok "a release retained by the user is recorded without a warning" "[ $rc = 0 ] && ! grep -q 'WARNING' '$SF/logs/factory.jsonl' && jq -e '.stoppedDispatchId==\"disp-23\"' '$SF/state/claims/test-app/DEV-223/state.json' >/dev/null && printf '%s\n' '$out' | grep -q '^stopped worker disp-23 for DEV-223 '"
: > "$STUB_LOG"
run_cleanup
ok "a retained worker is not warned about again on a later sweep" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-release ' '$STUB_LOG' && ! grep -q 'WARNING' '$SF/logs/factory.jsonl'"
reset_fixtures
set_claim_worker DEV-224 released disp-24
set_worker_show disp-24 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-224 disp-24 "$OLD_IDLE_EPOCH"
mkdir -p "$STUB_CTRL/worker-stop"
: > "$STUB_CTRL/worker-stop/disp-24.fail"
run_cleanup
ok "a failed live worker stop warns without failing the sweep and records nothing" "[ $rc = 0 ] && grep -q 'WARNING: worker stop failed for disp-24' '$SF/logs/factory.jsonl' && jq -e 'has(\"stoppedDispatchId\")|not' '$SF/state/claims/test-app/DEV-224/state.json' >/dev/null"

echo "--- DEV-571: worker-stop on a worker that settled during the stop falls through to release"
reset_fixtures
set_claim_worker DEV-225 released disp-25
set_worker_show disp-25 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-225 disp-25 "$OLD_IDLE_EPOCH"
mkdir -p "$STUB_CTRL/worker-stop"
: > "$STUB_CTRL/worker-stop/disp-25.already"
run_cleanup
ok "a stop that raced a report calls worker-release instead of trusting alreadySettled" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-25 ' '$STUB_LOG' && grep -q '^orca orchestration worker-release --dispatch disp-25 ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-25\"' '$SF/state/claims/test-app/DEV-225/state.json' >/dev/null && ! grep -q 'WARNING' '$SF/logs/factory.jsonl'"

echo "--- DEV-571: pending behavior is unchanged for worker-only work"
reset_fixtures
set_claim_worker DEV-226 released disp-26
set_worker_show disp-26 "$(worker_show_json settled 2026-01-01T00:00:00Z)"
run_cleanup --pending
ok "pending exits 1 for an idle worker on a released claim with nothing else pending" "[ $rc = 1 ] && [ -z '$out' ]"
ok "pending for the idle worker makes no worker call and records no stop" "! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e 'has(\"stoppedDispatchId\")|not' '$SF/state/claims/test-app/DEV-226/state.json' >/dev/null"
: > "$STUB_LOG"
"$SF/precheck-health.sh" >"$T/pre226.out" 2>"$T/pre226.err"; rc=$?
ok "precheck-health does not wake for an idle worker alone" "[ $rc = 1 ]"
reset_fixtures
set_claim_worker DEV-227 dev disp-27 '.staleDispatchIds=["disp-stale-pending"]'
set_worker_show disp-stale-pending "$(worker_show_json settled 2026-01-01T00:00:00Z)"
run_cleanup --pending
ok "pending exits 1 for a stranded worker alone and clears no marker" "[ $rc = 1 ] && [ -z '$out' ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.staleDispatchIds==[\"disp-stale-pending\"]' '$SF/state/claims/test-app/DEV-227/state.json' >/dev/null"

echo "--- DEV-571: a stranded worker from a failed stage-change stop is retried and cleared"
reset_fixtures
set_claim_worker DEV-228 dev disp-28 '.staleDispatchId="disp-stale"'
set_worker_show disp-stale "$(worker_show_json settled 2026-01-01T00:00:00Z)"
run_cleanup
ok "a stranded settled worker is released and its marker cleared" "[ $rc = 0 ] && grep -q '^orca orchestration worker-release --dispatch disp-stale ' '$STUB_LOG' && printf '%s\n' '$out' | grep -q '^stopped stranded worker disp-stale for DEV-228$' && jq -e 'has(\"staleDispatchId\")|not' '$SF/state/claims/test-app/DEV-228/state.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-229 dev disp-29 '.staleDispatchIds=["disp-stale-idle"]'
set_worker_show disp-stale-idle "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-229 disp-stale-idle "$OLD_IDLE_EPOCH"
run_cleanup
ok "a stranded live idle worker is stopped and its marker cleared" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-stale-idle ' '$STUB_LOG' && printf '%s\n' '$out' | grep -q '^stopped stranded worker disp-stale-idle for DEV-229$' && jq -e 'has(\"staleDispatchIds\")|not' '$SF/state/claims/test-app/DEV-229/state.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-230 dev disp-30 '.staleDispatchIds=["disp-stale-working"]'
set_worker_show disp-stale-working "$(worker_show_json working 2026-01-01T00:00:00Z)"
set_idle_marker DEV-230 disp-stale-working "$OLD_IDLE_EPOCH"
run_cleanup
ok "a stranded working worker is left alone and keeps its marker" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.staleDispatchIds==[\"disp-stale-working\"]' '$SF/state/claims/test-app/DEV-230/state.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-231 dev disp-31 '.staleDispatchIds=["disp-stale-young"]'
set_worker_show disp-stale-young "$(worker_show_json idle "$YOUNG_AT")"
set_idle_marker DEV-231 disp-stale-young "$YOUNG_IDLE_EPOCH"
run_cleanup
ok "a stranded idle worker younger than the threshold is left alone" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.staleDispatchIds==[\"disp-stale-young\"]' '$SF/state/claims/test-app/DEV-231/state.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-232 dev disp-32 '.staleDispatchIds=["disp-stale-fail"]'
set_worker_show disp-stale-fail "$(worker_show_json settled 2026-01-01T00:00:00Z)"
mkdir -p "$STUB_CTRL/worker-release"
: > "$STUB_CTRL/worker-release/disp-stale-fail.fail"
run_cleanup
ok "a failed stranded release warns and keeps the marker for a later retry" "[ $rc = 0 ] && grep -q 'WARNING: stranded worker stop failed for disp-stale-fail' '$SF/logs/factory.jsonl' && jq -e '.staleDispatchIds==[\"disp-stale-fail\"]' '$SF/state/claims/test-app/DEV-232/state.json' >/dev/null"
ok "repeated failing stranded stops still leave pending unchanged and the sweep at failed 0" "run_cleanup --pending; [ $rc = 1 ] && run_cleanup; [ $rc = 0 ] && printf '%s\n' '$out' | tail -1 | grep -q 'failed 0$'"

echo "--- DEV-571: every stranded worker from consecutive failed stops is retried, not only the latest"
reset_fixtures
set_claim_worker DEV-233 dev disp-33 '.staleDispatchIds=["disp-stale-a","disp-stale-b"]'
set_worker_show disp-stale-a "$(worker_show_json settled 2026-01-01T00:00:00Z)"
set_worker_show disp-stale-b "$(worker_show_json settled 2026-01-01T00:00:00Z)"
mkdir -p "$STUB_CTRL/worker-release"
: > "$STUB_CTRL/worker-release/disp-stale-b.fail"
run_cleanup
ok "the sweep retries every stranded dispatch in the array" "[ $rc = 0 ] && grep -q '^orca orchestration worker-release --dispatch disp-stale-a ' '$STUB_LOG' && grep -q '^orca orchestration worker-release --dispatch disp-stale-b ' '$STUB_LOG' && printf '%s\n' '$out' | grep -q '^stopped stranded worker disp-stale-a for DEV-233$'"
ok "the one that fails to stop stays recorded while the other is cleared" "jq -e '.staleDispatchIds==[\"disp-stale-b\"]' '$SF/state/claims/test-app/DEV-233/state.json' >/dev/null"
rm -f "$STUB_CTRL/worker-release/disp-stale-b.fail"
run_cleanup
ok "a later sweep clears the remaining stranded dispatch and drops the now-empty array" "[ $rc = 0 ] && grep -q '^orca orchestration worker-release --dispatch disp-stale-b ' '$STUB_LOG' && jq -e 'has(\"staleDispatchIds\")|not' '$SF/state/claims/test-app/DEV-233/state.json' >/dev/null"

echo "--- DEV-571: a stranded worker whose terminal is already released is cleared without a warning"
reset_fixtures
set_claim_worker DEV-234 dev disp-34 '.staleDispatchIds=["disp-stale-d"]'
set_worker_show disp-stale-d "$(worker_show_json stopped 2026-01-01T00:00:00Z)"
mkdir -p "$STUB_CTRL/worker-release"
: > "$STUB_CTRL/worker-release/disp-stale-d.fail"
run_cleanup
ok "a stranded worker with a released terminal is cleared without a worker call or warning" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && printf '%s\n' '$out' | grep -q '^stopped stranded worker disp-stale-d for DEV-234$' && jq -e 'has(\"staleDispatchIds\")|not' '$SF/state/claims/test-app/DEV-234/state.json' >/dev/null && ! grep -q 'WARNING' '$SF/logs/factory.jsonl'"
reset_fixtures
set_claim_worker DEV-235 dev disp-35 '.staleDispatchIds=["disp-stale-onhold"] | .onHold=true'
set_worker_show disp-stale-onhold "$(worker_show_json settled 2026-01-01T00:00:00Z)"
run_cleanup
ok "a stranded worker on an onHold claim is left alone" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.staleDispatchIds==[\"disp-stale-onhold\"]' '$SF/state/claims/test-app/DEV-235/state.json' >/dev/null"

echo "--- DEV-571: live idle workers are aged from first observation, not start timestamps"
reset_fixtures
set_claim_worker DEV-236 released disp-36
set_worker_show disp-36 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
run_cleanup
ok "an old start timestamp alone does not stop a live idle worker on first sight" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.dispatchId==\"disp-36\" and (.firstIdleAt|type)==\"number\"' '$SF/state/claims/test-app/DEV-236/idle-worker-disp-36.json' >/dev/null"
jq --argjson t "$OLD_IDLE_EPOCH" '.firstIdleAt=$t' "$SF/state/claims/test-app/DEV-236/idle-worker-disp-36.json" > "$T/idle36.tmp" && mv "$T/idle36.tmp" "$SF/state/claims/test-app/DEV-236/idle-worker-disp-36.json"
run_cleanup
ok "once observed idle past the threshold the live worker is stopped and its marker cleared" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-36 ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-36\"' '$SF/state/claims/test-app/DEV-236/state.json' >/dev/null && [ ! -e '$SF/state/claims/test-app/DEV-236/idle-worker-disp-36.json' ]"
reset_fixtures
set_claim_worker DEV-237 released disp-37
set_idle_marker DEV-237 disp-37 "$OLD_IDLE_EPOCH"
set_worker_show disp-37 "$(worker_show_json working 2026-01-01T00:00:00Z)"
run_cleanup
ok "a live working sweep clears an old idle observation marker" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && [ ! -e '$SF/state/claims/test-app/DEV-237/idle-worker-disp-37.json' ]"

echo "--- DEV-571: progress newer than an old idle marker resets the observation"
RECENT_AT=$(utc_ago 1 H)
RECENT_EPOCH=$(iso_epoch "$RECENT_AT")
reset_fixtures
set_claim_worker DEV-250 released disp-250
set_worker_show disp-250 "$(worker_show_json idle 2026-01-01T00:00:00Z | jq --arg p "$RECENT_AT" '.result.dispatch.progressUpdatedAt=$p')"
set_idle_marker DEV-250 disp-250 "$OLD_IDLE_EPOCH"
run_cleanup
ok "an old marker with recent progress keeps the live worker and resets its marker" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e --argjson t '$RECENT_EPOCH' '.dispatchId==\"disp-250\" and .firstIdleAt == \$t' '$SF/state/claims/test-app/DEV-250/idle-worker-disp-250.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-251 released disp-251
set_worker_show disp-251 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-251 disp-251 "$OLD_IDLE_EPOCH"
set_worker_flip disp-251 1 "$(worker_show_json idle 2026-01-01T00:00:00Z | jq --arg p "$RECENT_AT" '.result.dispatch.progressUpdatedAt=$p')"
run_cleanup
ok "progress newer than the marker reported just before close aborts the idle stop and resets the marker" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e --argjson t '$RECENT_EPOCH' '.dispatchId==\"disp-251\" and .firstIdleAt == \$t' '$SF/state/claims/test-app/DEV-251/idle-worker-disp-251.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-252 released disp-252
set_worker_show disp-252 "$(worker_show_json idle 2026-01-01T00:00:00Z | jq '.result.dispatch.progressUpdatedAt="2025-12-31T00:00:00Z"')"
set_idle_marker DEV-252 disp-252 "$OLD_IDLE_EPOCH"
run_cleanup
ok "an old marker with no newer progress is still stopped" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-252 ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-252\"' '$SF/state/claims/test-app/DEV-252/state.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-253 released disp-253
set_worker_show disp-253 "$(worker_show_json idle 2026-01-01T00:00:00Z | jq '.result.dispatch.progressUpdatedAt="not-a-time"')"
set_idle_marker DEV-253 disp-253 "$OLD_IDLE_EPOCH"
run_cleanup
ok "an old marker with unreadable progress is still stopped" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-253 ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-253\"' '$SF/state/claims/test-app/DEV-253/state.json' >/dev/null"

echo "--- DEV-571: a dispatch replaced before the claim lock is taken is not stopped"
reset_fixtures
set_claim_worker DEV-254 released disp-old
set_worker_show disp-old "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_worker_show disp-new "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-254 disp-old "$OLD_IDLE_EPOCH"
set_idle_marker DEV-254 disp-new "$OLD_IDLE_EPOCH"
state_254="$SF/state/claims/test-app/DEV-254/state.json"
REAL_JQ=$(command -v jq)
mkdir -p "$T/jqhook"
cat > "$T/jqhook/jq" <<EOS
#!/bin/bash
if [ -n "\${JQ_HOOK_STATE:-}" ] && [ ! -e "\$JQ_HOOK_STATE.hookdone" ] \\
   && [ "\$1" = "-r" ] && [ "\$2" = ".dispatchId // empty" ] && [ "\$3" = "\$JQ_HOOK_STATE" ]; then
  out=\$("$REAL_JQ" "\$@") || exit \$?
  : > "\$JQ_HOOK_STATE.hookdone"
  "$REAL_JQ" --arg d "\$JQ_HOOK_TO" '.dispatchId=\$d' "\$JQ_HOOK_STATE" > "\$JQ_HOOK_STATE.tmp" && mv "\$JQ_HOOK_STATE.tmp" "\$JQ_HOOK_STATE"
  printf '%s\n' "\$out"
  exit 0
fi
exec "$REAL_JQ" "\$@"
EOS
chmod +x "$T/jqhook/jq"
: > "$STUB_LOG"
out=$(JQ_HOOK_STATE="$state_254" JQ_HOOK_TO=disp-new PATH="$T/jqhook:$PATH" "$CLEANUP" 2>&1); rc=$?
ok "a dispatch replaced before the lock is not stopped and the skip is logged once" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.dispatchId==\"disp-new\" and (has(\"stoppedDispatchId\")|not)' '$state_254' >/dev/null && printf '%s\n' '$out' | grep -q '^skipped idle stop for DEV-254: dispatch changed from disp-old to disp-new$' && [ \"\$(grep -c 'skipped idle stop' '$SF/logs/factory.jsonl')\" = 1 ]"

echo "--- DEV-571: refreshed working activity aborts an idle-only stop"
for flip in 1 2 3; do
  reset_fixtures
  key="DEV-24$flip"
  disp="disp-race-$flip"
  set_claim_worker "$key" released "$disp"
  set_worker_show "$disp" "$(worker_show_json idle 2026-01-01T00:00:00Z)"
  set_idle_marker "$key" "$disp" "$OLD_IDLE_EPOCH"
  set_worker_flip "$disp" "$flip" "$(worker_show_json working 2026-01-01T00:00:00Z)"
  run_cleanup
  ok "idle-only stop aborts when worker-show turns working at check $flip" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && ! printf '%s\n' '$out' | grep -q 'stopped worker' && jq -e 'has(\"stoppedDispatchId\")|not' '$SF/state/claims/test-app/$key/state.json' >/dev/null && [ ! -e '$SF/state/claims/test-app/$key/idle-worker-$disp.json' ]"
done
reset_fixtures
set_claim_worker DEV-248 dev disp-48 '.staleDispatchIds=["disp-stale-race"]'
set_worker_show disp-stale-race "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-248 disp-stale-race "$OLD_IDLE_EPOCH"
set_worker_flip disp-stale-race 1 "$(worker_show_json working 2026-01-01T00:00:00Z)"
run_cleanup
ok "stranded idle stop aborts when refreshed worker-show turns working" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.staleDispatchIds==[\"disp-stale-race\"]' '$SF/state/claims/test-app/DEV-248/state.json' >/dev/null && [ ! -e '$SF/state/claims/test-app/DEV-248/idle-worker-disp-stale-race.json' ] && ! grep -q 'WARNING' '$SF/logs/factory.jsonl'"

echo "--- DEV-571: an unreadable refreshed status keeps an idle-only stop fail-closed"
for okcalls in 2 3; do
  reset_fixtures
  key="DEV-26$okcalls"
  disp="disp-unreadable-$okcalls"
  set_claim_worker "$key" released "$disp"
  set_worker_show "$disp" "$(worker_show_json idle 2026-01-01T00:00:00Z)"
  set_idle_marker "$key" "$disp" "$OLD_IDLE_EPOCH"
  set_worker_flip_fail "$disp" "$okcalls"
  run_cleanup
  ok "idle-only cleanup attempts no stop when worker-show becomes unreadable after $okcalls reads" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e 'has(\"stoppedDispatchId\")|not' '$SF/state/claims/test-app/$key/state.json' >/dev/null && ! printf '%s\n' '$out' | grep -q 'stopped worker'"
done

echo "--- DEV-585: cleanup.sh removes orphan factory/batch refs when the repository merge queue lock is free"
reset_fixtures
MAIN_SHA=$(git -C "$CO" rev-parse origin/main)
git -C "$T/origin.git" update-ref refs/heads/factory/batch/test-app-1 "$MAIN_SHA"
git -C "$T/origin.git" update-ref refs/heads/factory/batch-build/test-app-1 "$MAIN_SHA"
git -C "$CO" branch factory/batch/test-app-local "$MAIN_SHA"
run_cleanup
ok "cleanup deletes orphan batch and build branches on origin and locally and logs each deletion" "[ $rc = 0 ] && ! git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-1 && ! git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch-build/test-app-1 && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/batch/test-app-local && printf '%s\n' '$out' | grep -q '^deleted orphan branch factory/batch/test-app-1\$' && printf '%s\n' '$out' | grep -q '^deleted orphan branch factory/batch-build/test-app-1\$' && grep -q 'deleted orphan branch factory/batch/test-app-local' '$SF/logs/factory.jsonl'"
reset_fixtures
git -C "$T/origin.git" update-ref refs/heads/factory/batch/test-app-2 "$MAIN_SHA"
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" acquire merge-queue merge-batch-DEV-585 90 >/dev/null 2>&1
FACTORY_PROJECT="Test App" run_cleanup
ok "cleanup keeps an orphan batch branch while the per repository merge-queue-test-app lock is held by a batch" "[ $rc = 0 ] && [ -d '$SF/state/locks/merge-queue-test-app' ] && jq -e '.owner==\"merge-batch-DEV-585\"' '$SF/state/locks/merge-queue-test-app/owner.json' >/dev/null && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-2 && ! printf '%s\n' '$out' | grep -q 'test-app-2'"
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" release merge-queue merge-batch-DEV-585 >/dev/null 2>&1
FACTORY_PROJECT="Test App" run_cleanup
ok "cleanup deletes the orphan once the merge queue lock is free" "[ $rc = 0 ] && ! git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-2 && printf '%s\n' '$out' | grep -q '^deleted orphan branch factory/batch/test-app-2\$'"
git -C "$T/origin.git" update-ref refs/heads/factory/batch/test-app-3 "$MAIN_SHA"
FACTORY_PROJECT="Test App" run_cleanup --dry
ok "cleanup --dry reports an orphan branch without deleting it" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^WOULD delete orphan branch factory/batch/test-app-3\$' && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-3"
git -C "$T/origin.git" update-ref -d refs/heads/factory/batch/test-app-3
reset_fixtures
git -C "$T/origin.git" update-ref refs/heads/factory/batch/test-app-4 "$MAIN_SHA"
cp "$SF/bin/lock.sh" "$SF/bin/lock.sh.real"
cat > "$SF/bin/lock.sh" <<'EOS'
#!/bin/bash
if [ "$1" = acquire ] && [ "$2" = merge-queue ]; then
  echo "lock-call $*" >> "$HOME/lock-calls"
  echo "simulated unreadable lock state" >&2
  exit 2
fi
exec "$(dirname "$0")/lock.sh.real" "$@"
EOS
chmod +x "$SF/bin/lock.sh"
: > "$HOME/lock-calls"
run_cleanup
ok "an unreadable merge-queue lock state (exit 2) deletes and lists no orphan batch branch" "[ $rc = 0 ] && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-4 && ! printf '%s\n' '$out' | grep -q 'test-app-4' && ! grep -q 'test-app-4' '$SF/logs/factory.jsonl' && grep -q '^lock-call acquire merge-queue' '$HOME/lock-calls'"
: > "$HOME/lock-calls"
run_cleanup --dry
ok "a dry run takes no merge-queue lock and still lists the orphan branch without deleting it" "[ $rc = 0 ] && [ ! -s '$HOME/lock-calls' ] && printf '%s\n' '$out' | grep -q '^WOULD delete orphan branch factory/batch/test-app-4\$' && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-4 && ! grep -q 'test-app-4' '$SF/logs/factory.jsonl'"
mv "$SF/bin/lock.sh.real" "$SF/bin/lock.sh"
git -C "$T/origin.git" update-ref -d refs/heads/factory/batch/test-app-4
reset_fixtures
rm -rf "$SF/state/locks/merge-queue"
mkdir -p "$SF/state/locks/merge-queue"
printf '{"owner":"legacy-merge-holder","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SF/state/locks/merge-queue/owner.json"
git -C "$T/origin.git" update-ref refs/heads/factory/batch/test-app-5 "$MAIN_SHA"
run_cleanup
ok "cleanup keeps an orphan batch branch while the legacy shared merge-queue lock is held" "[ $rc = 0 ] && [ -d '$SF/state/locks/merge-queue' ] && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-5 && ! printf '%s\n' '$out' | grep -q 'test-app-5'"
rm -rf "$SF/state/locks/merge-queue"
run_cleanup
ok "cleanup deletes the orphan once the legacy merge-queue lock is gone" "[ $rc = 0 ] && ! git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-5 && printf '%s\n' '$out' | grep -q '^deleted orphan branch factory/batch/test-app-5\$'"

echo "--- DEV-907: cleanup spares a live early trial branch and deletes it once voided, dry run agrees"
reset_fixtures
rm -rf "$SF/state/early-batch"
git -C "$T/origin.git" update-ref refs/heads/factory/batch/early-test-app-live "$MAIN_SHA"
LIVE_SHA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
mkdir -p "$SF/state/early-batch"
jq -nc --arg sha "$LIVE_SHA" '{repo:"acme/test-app",base:"main",baseTip:"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",state:"testing",branch:"factory/batch/early-test-app-live",sha:$sha,startedAt:"2026-01-01T00:00:00Z",considered:[{key:"ENG-1",pr:1,head:"cccccccccccccccccccccccccccccccccccccccc"}],members:[{key:"ENG-1",pr:1,head:"cccccccccccccccccccccccccccccccccccccccc"}]}' > "$SF/state/early-batch/test-app.json"
run_cleanup
ok "cleanup keeps a live early trial branch" "[ $rc = 0 ] && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/early-test-app-live && ! printf '%s\n' '$out' | grep -q 'early-test-app-live'"
run_cleanup --dry
ok "cleanup --dry agrees a live early trial branch is spared" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -q 'early-test-app-live'"
mkdir -p "$SF/state/early-batch/cancel"
jq -nc --arg sha "$LIVE_SHA" '{repo:"acme/test-app",sha:$sha,branch:"factory/batch/early-test-app-live",at:"2026-01-01T00:00:00Z"}' > "$SF/state/early-batch/cancel/$LIVE_SHA.json"
run_cleanup --dry
ok "cleanup --dry reports a voided early trial branch without deleting it" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^WOULD delete orphan branch factory/batch/early-test-app-live\$' && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/early-test-app-live"
run_cleanup
ok "cleanup deletes a voided early trial branch" "[ $rc = 0 ] && ! git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/early-test-app-live && printf '%s\n' '$out' | grep -q '^deleted orphan branch factory/batch/early-test-app-live\$'"
rm -rf "$SF/state/early-batch"

reset_fixtures
cp "$SF/bin/lock.sh" "$SF/bin/lock.sh.real"
cat > "$SF/bin/lock.sh" <<'EOS'
#!/bin/bash
if [ "$1" = acquire ] && [ "$2" = merge-queue ]; then
  echo "lock-call $*" >> "$HOME/lock-calls"
fi
exec "$(dirname "$0")/lock.sh.real" "$@"
EOS
chmod +x "$SF/bin/lock.sh"
: > "$HOME/lock-calls"
run_cleanup
ok "cleanup takes no merge-queue lock when no orphan batch branch exists and still finishes its other work" "[ $rc = 0 ] && [ ! -s '$HOME/lock-calls' ] && ! printf '%s\n' '$out' | grep -q 'leftover batch branches' && printf '%s\n' '$out' | grep -q '^cleanup: removed ' && [ ! -d '$SF/state/locks/merge-queue-test-app' ]"
mv "$SF/bin/lock.sh.real" "$SF/bin/lock.sh"

echo "--- F8/F9: orphan cleanup holds the merge-queue lock, releases it, and reports a failed branch listing"
reset_fixtures
git -C "$T/origin.git" update-ref refs/heads/factory/batch/test-app-8 "$MAIN_SHA"
git -C "$CO" branch factory/batch/test-app-8-local "$MAIN_SHA"
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" acquire merge-queue batch-holder-8 90 >/dev/null 2>&1
FACTORY_PROJECT="Test App" run_cleanup
ok "F8 a lock taken by a batch before cleanup prevents both local and remote deletion" "[ $rc = 0 ] && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-8 && git -C '$CO' show-ref --verify --quiet refs/heads/factory/batch/test-app-8-local && jq -e '.owner==\"batch-holder-8\"' '$SF/state/locks/merge-queue-test-app/owner.json' >/dev/null"
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" release merge-queue batch-holder-8 >/dev/null 2>&1
FACTORY_PROJECT="Test App" run_cleanup
ok "F8 after the batch releases the lock cleanup deletes the orphans and leaves the lock free" "[ $rc = 0 ] && ! git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-8 && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/batch/test-app-8-local && [ ! -d '$SF/state/locks/merge-queue-test-app' ] && ! FACTORY_PROJECT='Test App' '$SF/bin/lock.sh' show merge-queue >/dev/null 2>&1"
REAL_GIT=$(command -v git)
mkdir -p "$T/gitstub"
cat > "$T/gitstub/git" <<EOS
#!/bin/bash
if printf '%s\n' "\$*" | grep -q 'ls-remote --heads origin refs/heads/factory/batch'; then
  if [ "\${STUB_GIT_FAIL_LS_REMOTE:-0}" = 1 ]; then
    echo "simulated ls-remote failure" >&2
    exit 128
  fi
  if [ -n "\${STUB_GIT_FAIL_LS_REMOTE_ON:-}" ] && [ -n "\${STUB_GIT_LS_REMOTE_COUNT:-}" ]; then
    n=\$(cat "\$STUB_GIT_LS_REMOTE_COUNT" 2>/dev/null || echo 0)
    n=\$((n + 1))
    printf '%s\n' "\$n" > "\$STUB_GIT_LS_REMOTE_COUNT"
    if [ "\$n" = "\$STUB_GIT_FAIL_LS_REMOTE_ON" ]; then
      echo "simulated ls-remote failure" >&2
      exit 128
    fi
  fi
fi
if [ "\${STUB_GIT_FAIL_FOR_EACH_REF:-0}" = 1 ] && printf '%s\n' "\$*" | grep -q 'for-each-ref --format=%(refname:short) refs/heads/factory/batch'; then
  echo "simulated for-each-ref failure" >&2
  exit 128
fi
exec "$REAL_GIT" "\$@"
EOS
chmod +x "$T/gitstub/git"
reset_fixtures
git -C "$T/origin.git" update-ref refs/heads/factory/batch/test-app-9 "$MAIN_SHA"
git -C "$CO" branch factory/batch/test-app-9-local "$MAIN_SHA"
: > "$SF/logs/factory.jsonl"
out=$(PATH="$T/gitstub:$PATH" STUB_GIT_FAIL_LS_REMOTE=1 FACTORY_PROJECT="Test App" "$CLEANUP" 2>&1); rc=$?
ok "F9 a failed ls-remote deletes nothing, prints and logs that the leftover batch branches could not be listed, and cleanup goes on" "[ $rc = 0 ] && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-9 && git -C '$CO' show-ref --verify --quiet refs/heads/factory/batch/test-app-9-local && printf '%s\n' '$out' | grep -q 'leftover batch branches could not be listed' && grep -q 'leftover batch branches could not be listed' '$SF/logs/factory.jsonl' && printf '%s\n' '$out' | grep -q '^cleanup: removed '"
out=$(PATH="$T/gitstub:$PATH" STUB_GIT_FAIL_FOR_EACH_REF=1 FACTORY_PROJECT="Test App" "$CLEANUP" 2>&1); rc=$?
ok "F9 a failed for-each-ref deletes nothing, prints and logs the listing failure, and cleanup goes on" "[ $rc = 0 ] && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-9 && git -C '$CO' show-ref --verify --quiet refs/heads/factory/batch/test-app-9-local && printf '%s\n' '$out' | grep -q 'leftover batch branches could not be listed' && grep -q 'leftover batch branches could not be listed' '$SF/logs/factory.jsonl' && printf '%s\n' '$out' | grep -q '^cleanup: removed ' && [ ! -d '$SF/state/locks/merge-queue-test-app' ]"
reset_fixtures
cp "$SF/bin/lock.sh" "$SF/bin/lock.sh.real"
cat > "$SF/bin/lock.sh" <<'EOS'
#!/bin/bash
if [ "$1" = acquire ] && [ "$2" = merge-queue ]; then echo "lock-call $*" >> "$HOME/lock-calls"; fi
if [ "$1" = release ] && [ "$2" = merge-queue ]; then echo "lock-call $*" >> "$HOME/lock-calls"; fi
exec "$(dirname "$0")/lock.sh.real" "$@"
EOS
chmod +x "$SF/bin/lock.sh"
: > "$HOME/lock-calls"
git -C "$T/origin.git" update-ref refs/heads/factory/batch/test-app-10 "$MAIN_SHA"
git -C "$CO" branch factory/batch/test-app-10-local "$MAIN_SHA"
LS_REMOTE_COUNT="$T/ls-remote-count"
: > "$LS_REMOTE_COUNT"
: > "$SF/logs/factory.jsonl"
out=$(PATH="$T/gitstub:$PATH" STUB_GIT_LS_REMOTE_COUNT="$LS_REMOTE_COUNT" STUB_GIT_FAIL_LS_REMOTE_ON=2 FACTORY_PROJECT="Test App" "$CLEANUP" 2>&1); rc=$?
mv "$SF/bin/lock.sh.real" "$SF/bin/lock.sh"
ok "F9 a failed ls-remote under the merge-queue lock after a successful gate listing deletes nothing, releases the lock and reports the failure as before" "[ $rc = 0 ] && [ \"\$(cat '$LS_REMOTE_COUNT')\" = 2 ] && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-10 && git -C '$CO' show-ref --verify --quiet refs/heads/factory/batch/test-app-10-local && grep -q '^lock-call acquire merge-queue cleanup-orphan-' '$HOME/lock-calls' && grep -q '^lock-call release merge-queue cleanup-orphan-' '$HOME/lock-calls' && [ ! -d '$SF/state/locks/merge-queue-test-app' ] && ! FACTORY_PROJECT='Test App' '$SF/bin/lock.sh' show merge-queue >/dev/null 2>&1 && printf '%s\n' '$out' | grep -q 'leftover batch branches could not be listed: git ls-remote failed' && grep -q 'leftover batch branches could not be listed: git ls-remote failed' '$SF/logs/factory.jsonl' && ! printf '%s\n' '$out' | grep -q 'deleted orphan branch' && ! grep -q 'deleted orphan branch' '$SF/logs/factory.jsonl' && printf '%s\n' '$out' | grep -q '^cleanup: removed '"
git -C "$T/origin.git" update-ref -d refs/heads/factory/batch/test-app-10
git -C "$CO" branch -D factory/batch/test-app-10-local >/dev/null 2>&1
echo "--- DEV-659: cleanup closes a finished ticket's claim"
export GH_TRY_FAST=1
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

reset_fixtures
make_ws dev-701-canceled DEV-701 || exit 2
set_claim DEV-701 dev
set_ticket DEV-701 Canceled
run_cleanup_659
ok "Canceled ticket: claim released and clean workspace removed in the same sweep" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-701 (ticket Canceled)$' && printf '%s\n' '$out' | grep -q '^removed dev-701-canceled (canceled-clean)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-701/state.json' >/dev/null && [ ! -e '$WORKSPACES/dev-701-canceled' ]"
ok "Canceled ticket: no Linear label, comment or status write" "! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG'"
ok "Canceled ticket: release logged one line and summary unchanged" "grep -q 'released claim: ticket Canceled (no label, comment or status change)' '$SF/logs/factory.jsonl' && printf '%s\n' '$out' | grep -q '^cleanup: removed 1 workspace(s), 0 scoring folder(s), held 0, failed 0$'"

reset_fixtures
make_ws dev-702-done DEV-702 || exit 2
set_claim DEV-702 dev
set_ticket DEV-702 Done
set_pr_list DEV-702 '[]'
run_cleanup_659
ok "Done ticket without a merged change request releases its claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-702 (ticket Done)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-702/state.json' >/dev/null"
ok "Done ticket's clean workspace is removed as released-clean after the claim release" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-702-done (released-clean)$' && [ ! -e '$WORKSPACES/dev-702-done' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-702"

reset_fixtures
set_claim DEV-703 dev
set_pr_number DEV-703 703
set_ticket DEV-703 Done
set_pr_view 703 merged
set_pr_list DEV-703 '[{"number":703,"state":"merged"}]'
run_cleanup_659
ok "Done plus merged at dev releases its claim without bin/finish.sh" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-703 (ticket Done)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-703/state.json' >/dev/null && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG' && ! jq -s -e 'any(.[]; .stage==\"finish\")' '$SF/logs/factory.jsonl' >/dev/null"

for pair in claimed:730 triage:731 architect:732 spec:733 dev:734 qa:735 review:737; do
  st=${pair%%:*}; n=${pair##*:}; key="DEV-$n"
  reset_fixtures
  set_claim "$key" "$st"
  set_ticket "$key" Done
  set_pr_merged "$key" "$n"
  set_pr_number "$key" "$n"
  run_cleanup_659
  ok "Done plus merged at $st releases its claim without bin/finish.sh" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim $key (ticket Done)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/$key/state.json' >/dev/null && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG' && ! jq -s -e 'any(.[]; .stage==\"finish\")' '$SF/logs/factory.jsonl' >/dev/null"
done

reset_fixtures
set_claim DEV-738 review
set_ticket DEV-738 Done
set_pr_number DEV-738 738
set_pr_list DEV-738 '[{"number":738,"state":"merged","headSha":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}]'
set_pr_view 738 merged
jq '.reviewApproved=true | .reviewPostedHead="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"' "$SF/state/claims/test-app/DEV-738/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-738/state.json"
run_cleanup_659
ok "Done plus merged at review with a stale approval releases its claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-738 (ticket Done)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-738/state.json' >/dev/null && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG'"

reset_fixtures
set_claim DEV-704 awaiting-approval
set_pr_number DEV-704 704
set_ticket DEV-704 Done
: > "$STUB_CTRL/view/704.fail"
claim_before DEV-704
run_cleanup_659
ok "Done ticket whose change request read fails is kept fail-closed" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim DEV-704: cannot read change request #704 state$' && claim_same DEV-704"

for pair in ci-wait:750 pr-maintenance:751 merge-queue:752 merging:753 fix:759; do
  st=${pair%%:*}; n=${pair##*:}; key="DEV-$n"
  reset_fixtures
  set_claim_fresh "$key" "$st"
  set_ticket "$key" Done
  set_pr_merged "$key" "$n"
  claim_before "$key"
  run_cleanup_659
  ok "Done plus merged at $st within the stage limit is left to bin/recover.sh" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim $key: change request #$n is merged, leaving it to bin/recover.sh$' && claim_same '$key'"
done

reset_fixtures
set_claim DEV-762 ci-wait
set_ticket DEV-762 Done
set_pr_merged DEV-762 762
run_cleanup_659 --pending
ok "pending exits 0 for Done plus merged at ci-wait older than the stage limit" "[ $rc = 0 ] && [ -z '$out' ] && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG'"
run_cleanup_659
ok "Done plus merged at ci-wait older than the stage limit is released" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-762 (ticket Done)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-762/state.json' >/dev/null && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG'"

reset_fixtures
set_claim_fresh DEV-765 ci-wait
set_ticket DEV-765 Done
set_pr_merged DEV-765 765
RWU_PAST=$(( $(date -u +%s) - 600 ))
jq --argjson u "$RWU_PAST" '.reviewWaitUntil=$u' "$SF/state/claims/test-app/DEV-765/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-765/state.json"
run_cleanup_659
ok "Done plus merged at ci-wait with a past reviewWaitUntil is released" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-765 (ticket Done)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-765/state.json' >/dev/null && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG'"

reset_fixtures
set_claim_fresh DEV-767 ci-wait
set_ticket DEV-767 Done
set_pr_merged DEV-767 767
jq '.onHold=true' "$SF/state/claims/test-app/DEV-767/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-767/state.json"
run_cleanup_659
ok "Done plus merged at ci-wait on hold is released" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-767 (ticket Done)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-767/state.json' >/dev/null"

reset_fixtures
set_claim DEV-754 merging
set_ticket DEV-754 Done
: > "$STUB_CTRL/list/factory_DEV-754.json.fail"
claim_before DEV-754
run_cleanup_659
ok "merge stage whose change request list fails is kept fail-closed" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim DEV-754: cannot read change requests for factory/DEV-754$' && claim_same DEV-754"

reset_fixtures
set_claim DEV-760 awaiting-approval
set_ticket DEV-760 Done
set_pr_number DEV-760 760
set_pr_view 760 merged
claim_before DEV-760
run_cleanup_659
ok "Done plus merged at awaiting-approval is left to bin/approvals.sh" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim DEV-760: change request #760 is merged, leaving it to bin/approvals.sh$' && claim_same DEV-760"

reset_fixtures
set_claim_fresh DEV-761 review
set_ticket DEV-761 Done
HEAD761=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
jq --arg h "$HEAD761" '.reviewApproved=true | .reviewPostedHead=$h | .prNumber=761' "$SF/state/claims/test-app/DEV-761/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-761/state.json"
set_pr_list DEV-761 "[{\"number\":761,\"state\":\"merged\",\"headSha\":\"$HEAD761\"}]"
set_pr_view 761 merged
claim_before DEV-761
run_cleanup_659
ok "Done plus merged with a review approved for the current head within the stage limit is left to bin/recover.sh" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim DEV-761: change request #761 is merged, leaving it to bin/recover.sh$' && claim_same DEV-761"

reset_fixtures
set_claim DEV-764 review
set_ticket DEV-764 Done
HEAD764=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
jq --arg h "$HEAD764" '.reviewApproved=true | .reviewPostedHead=$h | .prNumber=764' "$SF/state/claims/test-app/DEV-764/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-764/state.json"
set_pr_list DEV-764 "[{\"number\":764,\"state\":\"merged\",\"headSha\":\"$HEAD764\"}]"
set_pr_view 764 merged
run_cleanup_659 --pending
ok "pending exits 0 for Done plus merged with an approved review older than the stage limit" "[ $rc = 0 ] && [ -z '$out' ] && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG'"
run_cleanup_659
ok "Done plus merged with an approved review older than the stage limit is released" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-764 (ticket Done)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-764/state.json' >/dev/null && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG'"

reset_fixtures
set_claim_fresh DEV-766 review
set_ticket DEV-766 Done
HEAD766=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
jq --arg h "$HEAD766" '.reviewApproved=true | .reviewPostedHead=$h | .prNumber=766' "$SF/state/claims/test-app/DEV-766/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-766/state.json"
set_pr_list DEV-766 "[{\"number\":766,\"state\":\"merged\",\"headSha\":\"$HEAD766\"}]"
set_pr_view 766 merged
RWU_PAST=$(( $(date -u +%s) - 600 ))
jq --argjson u "$RWU_PAST" '.reviewWaitUntil=$u' "$SF/state/claims/test-app/DEV-766/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-766/state.json"
run_cleanup_659
ok "Done plus merged with an approved review and a past reviewWaitUntil is released" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-766 (ticket Done)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-766/state.json' >/dev/null && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-763 dev disp-63
set_ticket DEV-763 Done
set_pr_merged DEV-763 763
set_worker_show disp-63 "$(worker_show_json working "$(date -u +%FT%TZ)")"
claim_before DEV-763
run_cleanup_659
ok "live worker on Done plus merged at dev keeps the claim silently before any Linear read" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-763 && ! printf '%s\n' '$out' | grep -q 'DEV-763' && ! grep -q '^orca linear issue' '$STUB_LOG' && ! grep -q '^orca orchestration worker-stop' '$STUB_LOG'"

for shape in fail null; do
  if [ "$shape" = fail ]; then key=DEV-705; else key=DEV-706; fi
  reset_fixtures
  set_claim "$key" dev
  if [ "$shape" = fail ]; then
    : > "$STUB_CTRL/linear/$key.fail"
  else
    printf '{"result":{"issue":{"state":null}}}\n' > "$STUB_CTRL/linear/$key.raw"
  fi
  claim_before "$key"
  run_cleanup_659
  ok "unreadable ticket state ($shape): kept fail-closed, unchanged, one logged kept line, exit 0" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim $key: cannot read Linear issue $key$' && claim_same '$key' && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG' && [ \$(grep -c 'kept claim: cannot read Linear issue $key' '$SF/logs/factory.jsonl') = 1 ]"
done

reset_fixtures
set_claim_worker DEV-707 dev disp-7
set_ticket DEV-707 Done
set_pr_list DEV-707 '[]'
set_worker_show disp-7 "$(worker_show_json working "$(date -u +%FT%TZ)")"
claim_before DEV-707
run_cleanup_659
ok "live working worker on a Done ticket keeps the claim silently with no stop call" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-707 && ! printf '%s\n' '$out' | grep -q 'DEV-707' && ! grep -q '^orca orchestration worker-stop --dispatch disp-7 ' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-708 dev disp-8
set_ticket DEV-708 Canceled
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-8.fail"
claim_before DEV-708
run_cleanup_659
ok "unreadable worker status on a Canceled ticket keeps the claim silently with no logged kept line" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-708 && ! printf '%s\n' '$out' | grep -q 'DEV-708' && ! grep -q '^orca orchestration worker-stop' '$STUB_LOG' && ! grep -q 'kept claim' '$SF/logs/factory.jsonl'"

reset_fixtures
set_claim_worker DEV-709 dev disp-9
set_ticket DEV-709 Canceled
set_worker_show disp-9 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
run_cleanup_659
ok "settled worker on a Canceled ticket: claim released and terminal closed by claimctl release" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-709 (ticket Canceled)$' && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-9\"' '$SF/state/claims/test-app/DEV-709/state.json' >/dev/null && grep -q '^orca orchestration worker-release --dispatch disp-9 ' '$STUB_LOG' && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-710 dev disp-10
set_ticket DEV-710 Canceled
set_worker_show disp-10 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-710 disp-10 "$OLD_IDLE_EPOCH"
run_cleanup_659
OUT1=$out
ok "live idle worker past threshold on a Canceled ticket is stopped and claim kept on first sweep" "[ $rc = 0 ] && printf '%s\n' '$OUT1' | grep -q '^stopped worker disp-10 for DEV-710 ' && jq -e '.stage==\"dev\" and .stoppedDispatchId==\"disp-10\"' '$SF/state/claims/test-app/DEV-710/state.json' >/dev/null && grep -q '^orca orchestration worker-stop --dispatch disp-10 ' '$STUB_LOG'"
run_cleanup_659
ok "the next sweep releases the stopped worker's Canceled claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-710 (ticket Canceled)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-710/state.json' >/dev/null && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-711 dev disp-11
set_ticket DEV-711 Canceled
set_worker_show disp-11 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-711 disp-11 "$YOUNG_IDLE_EPOCH"
claim_before DEV-711
run_cleanup_659
ok "live idle worker inside the threshold is not stopped and keeps the claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim DEV-711: worker disp-11 is live$' && claim_same DEV-711 && ! grep -q '^orca orchestration worker-stop' '$STUB_LOG'"

reset_fixtures
set_claim DEV-712 dev
set_pr_number DEV-712 712
set_ticket DEV-712 Done
set_pr_view 712 open
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" acquire pr-712 suite-owner 90 || exit 2
claim_before DEV-712
run_cleanup_659
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" release pr-712 suite-owner
ok "live pr-<N> lock keeps a finished ticket's claim silently" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-712 && ! grep -q '^orca linear issue' '$STUB_LOG'"

reset_fixtures
set_claim DEV-713 dev
set_ticket DEV-713 Canceled
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" acquire merge-queue merge-DEV-713-pr5 90 || exit 2
claim_before DEV-713
run_cleanup_659
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" release merge-queue merge-DEV-713-pr5
ok "merge queue lock owned by the ticket keeps its claim silently" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-713 && ! grep -q '^orca linear issue' '$STUB_LOG'"

reset_fixtures
set_claim DEV-714 dev
set_ticket DEV-714 Canceled
RWU_FUT=$(( $(date -u +%s) + 600 ))
jq --argjson u "$RWU_FUT" '.reviewWaitUntil=$u' "$SF/state/claims/test-app/DEV-714/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-714/state.json"
claim_before DEV-714
run_cleanup_659
ok "future review wait keeps a finished ticket's claim silently" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-714 && ! grep -q '^orca linear issue' '$STUB_LOG'"

reset_fixtures
set_claim DEV-715 dev
set_ticket DEV-715 Canceled
claim_before DEV-715
: > "$SF/logs/factory.jsonl"
run_cleanup_659 --dry
ok "dry run reports the claim release and changes nothing" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^would release claim DEV-715 (ticket Canceled)$' && claim_same DEV-715 && ! grep -q '^orca worktree rm' '$STUB_LOG' && [ ! -s '$SF/logs/factory.jsonl' ]"

reset_fixtures
set_claim DEV-716 dev
set_ticket DEV-716 Canceled
FACTORY_PROJECT="Test App" "$SF/bin/claimctl.sh" lock DEV-716 || exit 2
claim_before DEV-716
run_cleanup_659
FACTORY_PROJECT="Test App" "$SF/bin/claimctl.sh" unlock DEV-716
ok "busy claim lock keeps the claim with one line and no changes" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim DEV-716: claim lock busy$' && claim_same DEV-716"

reset_fixtures
set_claim DEV-718 released
FACTORY_PROJECT="Test App" "$SF/bin/claimctl.sh" lock DEV-718 || exit 2
claim_before DEV-718
run_cleanup_659
FACTORY_PROJECT="Test App" "$SF/bin/claimctl.sh" unlock DEV-718
ok "busy claim lock on a released claim stays silent and changes nothing" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -q '^kept claim ' && printf '%s\n' '$out' | grep -q '^cleanup: removed 0 workspace(s), 0 scoring folder(s), held 0, failed 0$' && claim_same DEV-718"

reset_fixtures
set_claim DEV-717 dev
set_ticket DEV-717 Canceled
run_cleanup_659 --pending
ok "pending exits 0 for a due finished-claim release with no write call" "[ $rc = 0 ] && [ -z '$out' ] && ! grep -qE '^orca (worktree rm|linear (label|comment|status set)|orchestration worker-(stop|release))' '$STUB_LOG'"

reset_fixtures
set_claim DEV-773 dev
set_ticket DEV-773 Done
set_pr_merged DEV-773 773
set_pr_number DEV-773 773
run_cleanup_659 --pending
ok "pending exits 0 for Done plus merged at dev (release case)" "[ $rc = 0 ] && [ -z '$out' ] && ! grep -qE '^orca (worktree rm|linear (label|comment|status set)|orchestration worker-(stop|release))' '$STUB_LOG'"

reset_fixtures
set_claim DEV-774 review
set_ticket DEV-774 Done
set_pr_merged DEV-774 774
set_pr_number DEV-774 774
run_cleanup_659 --pending
ok "pending exits 0 for Done plus merged at an unapproved review (release case)" "[ $rc = 0 ] && [ -z '$out' ] && ! grep -qE '^orca (worktree rm|linear (label|comment|status set)|orchestration worker-(stop|release))' '$STUB_LOG'"

reset_fixtures
set_claim_fresh DEV-718 merging
set_ticket DEV-718 Done
set_pr_merged DEV-718 718
run_cleanup_659 --pending
ok "pending exits 1 for a Done ticket left to bin/recover.sh" "[ $rc = 1 ] && [ -z '$out' ]"

reset_fixtures
set_claim_worker DEV-719 dev disp-19
set_ticket DEV-719 Canceled
set_worker_show disp-19 "$(worker_show_json working "$(date -u +%FT%TZ)")"
run_cleanup_659 --pending
ok "pending exits 1 for a live worker on a finished ticket before any Linear read" "[ $rc = 1 ] && [ -z '$out' ] && ! grep -q '^orca linear issue' '$STUB_LOG' && ! grep -q '^orca orchestration worker-stop' '$STUB_LOG'"

reset_fixtures
set_claim DEV-720 dev
: > "$STUB_CTRL/linear/DEV-720.fail"
run_cleanup_659 --pending
ok "pending exits 1 (not 2) for an unreadable ticket state" "[ $rc = 1 ] && [ -z '$out' ]"

reset_fixtures
set_claim DEV-770 dev
: > "$STUB_CTRL/linear/DEV-770.fail"
: > "$STUB_LOG"
T0=$(date -u +%s)
out=$(env -u GH_TRY_FAST "$CLEANUP" --pending 2>&1); rc=$?
ELAPSED=$(( $(date -u +%s) - T0 ))
cat "$STUB_LOG" >> "$DEV659_LOG"
ok "pending failed Linear read is tried once without retry sleeps and counts as nothing due" "[ $rc = 1 ] && [ -z '$out' ] && [ $ELAPSED -lt 5 ] && [ \"\$(grep -c '^orca linear issue DEV-770 --json$' '$STUB_LOG')\" = 1 ]"

reset_fixtures
set_claim DEV-771 dev
set_ticket DEV-771 Done
RWU_FUT=$(( $(date -u +%s) + 600 ))
jq --argjson u "$RWU_FUT" '.reviewWaitUntil=$u' "$SF/state/claims/test-app/DEV-771/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-771/state.json"
: > "$STUB_CTRL/linear/DEV-771.fail"
claim_before DEV-771
run_cleanup_659
ok "local review-wait guard keeps a Done claim silently without any Linear read even when Linear fails" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-771 && ! grep -q '^orca linear issue DEV-771' '$STUB_LOG'"

reset_fixtures
set_claim DEV-772 dev
set_ticket DEV-772 Done
RWU_FUT=$(( $(date -u +%s) + 600 ))
jq --argjson u "$RWU_FUT" '.reviewWaitUntil=$u' "$SF/state/claims/test-app/DEV-772/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-772/state.json"
: > "$STUB_CTRL/linear/DEV-772.fail"
: > "$STUB_LOG"
out=$(env -u GH_TRY_FAST "$CLEANUP" --pending 2>&1); rc=$?
ok "pending local review-wait guard exits 1 without any Linear read" "[ $rc = 1 ] && [ -z '$out' ] && [ ! -s '$STUB_LOG' ]"

reset_fixtures
set_claim DEV-721 dev
set_ticket DEV-721 "In Progress"
claim_before DEV-721
run_cleanup_659
ok "an In Progress active claim prints no kept or released line and is unchanged" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-721 && ! printf '%s\n' '$out' | grep -q 'DEV-721'"

reset_fixtures
set_claim_worker DEV-723 dev disp-723
set_ticket DEV-723 "In Progress"
set_worker_show disp-723 "$(worker_show_json working "$(date -u +%FT%TZ)")"
claim_before DEV-723
run_cleanup_659
ok "an In Progress claim with a working worker prints no kept or released line and is unchanged" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-723 && ! printf '%s\n' '$out' | grep -q 'DEV-723' && ! grep -q '^orca linear issue DEV-723' '$STUB_LOG' && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-724 dev disp-724
set_ticket DEV-724 "In Progress"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-724.fail"
claim_before DEV-724
run_cleanup_659
ok "an In Progress claim with an unreadable worker prints no kept line, logs nothing and is unchanged" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-724 && ! printf '%s\n' '$out' | grep -q 'DEV-724' && ! grep -q 'kept claim' '$SF/logs/factory.jsonl' && ! grep -q '^orca linear issue DEV-724' '$STUB_LOG' && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"

reset_fixtures
set_claim DEV-725 dev
set_ticket DEV-725 "In Progress"
RWU_FUT=$(( $(date -u +%s) + 600 ))
jq --argjson u "$RWU_FUT" '.reviewWaitUntil=$u' "$SF/state/claims/test-app/DEV-725/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-725/state.json"
claim_before DEV-725
run_cleanup_659
ok "an In Progress claim with a future review wait prints no kept line and is unchanged" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-725 && ! printf '%s\n' '$out' | grep -q 'DEV-725' && ! grep -q '^orca linear issue DEV-725' '$STUB_LOG'"

reset_fixtures
set_claim DEV-722 dev
jq '.kind="idea"' "$SF/state/claims/test-app/DEV-722/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-722/state.json"
set_ticket DEV-722 Canceled
run_cleanup_659
ok "idea claim with a Canceled ticket is released with no status change" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-722 (ticket Canceled)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-722/state.json' >/dev/null && ! grep -q '^orca linear status set' '$STUB_LOG'"

reset_fixtures
set_claim DEV-780 dev
set_ticket DEV-780 Canceled
set_claim DEV-781 dev
set_ticket DEV-781 Canceled
cp "$SF/bin/claimctl.sh" "$SF/bin/claimctl.real"
cat > "$SF/bin/claimctl.sh" <<'EOS'
#!/bin/bash
if [ "$1" = release ] && [ "$2" = DEV-780 ]; then echo "simulated release failure" >&2; exit 1; fi
exec "$(dirname "$0")/claimctl.real" "$@"
EOS
chmod +x "$SF/bin/claimctl.sh"
run_cleanup_659
mv "$SF/bin/claimctl.real" "$SF/bin/claimctl.sh"
ok "failed claim release is printed and logged as failed, never as released" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^failed to release claim DEV-780 (ticket Canceled)$' && ! printf '%s\n' '$out' | grep -q 'released claim DEV-780' && jq -s -e 'any(.[]; .issue==\"DEV-780\" and (.result|contains(\"release failed\"))) and all(.[]; (.issue!=\"DEV-780\") or (.result|contains(\"released claim\")|not))' '$SF/logs/factory.jsonl' >/dev/null"
ok "failed claim release leaves that claim active and the sweep still releases the next claim" "jq -e '.stage==\"dev\"' '$SF/state/claims/test-app/DEV-780/state.json' >/dev/null && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-781/state.json' >/dev/null && printf '%s\n' '$out' | grep -q '^released claim DEV-781 (ticket Canceled)$'"

echo "--- DEV-659 round 2: cleanup checks stranded dispatches before releasing a finished claim"
reset_fixtures
make_ws dev-801-canceled DEV-801 || exit 2
set_claim_worker DEV-801 dev disp-801 '.staleDispatchIds=["disp-stale-801"]'
set_ticket DEV-801 Canceled
set_worker_show disp-801 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
set_worker_show disp-stale-801 "$(worker_show_json working "$(date -u +%FT%TZ)")"
claim_before DEV-801
run_cleanup_659
ok "a still-working staleDispatchIds worker keeps a Canceled ticket's claim and workspace silently before any Linear read" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-801 && [ -d '$WORKSPACES/dev-801-canceled' ] && ! grep -q '^orca linear issue DEV-801' '$STUB_LOG' && ! grep -qE '^orca orchestration worker-(stop|release) --dispatch disp-stale-801 ' '$STUB_LOG'"

reset_fixtures
make_ws dev-802-canceled DEV-802 || exit 2
set_claim_worker DEV-802 dev disp-802 '.staleDispatchId="disp-legacy-802"'
set_ticket DEV-802 Canceled
set_worker_show disp-802 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-legacy-802.fail"
claim_before DEV-802
run_cleanup_659
ok "an unreadable older staleDispatchId worker keeps a Canceled ticket's claim and workspace silently before any Linear read" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-802 && [ -d '$WORKSPACES/dev-802-canceled' ] && ! grep -q '^orca linear issue DEV-802' '$STUB_LOG' && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && ! grep -q 'kept claim' '$SF/logs/factory.jsonl'"

reset_fixtures
make_ws dev-803-canceled DEV-803 || exit 2
set_claim_worker DEV-803 dev disp-803 '.staleDispatchIds=["disp-stale-803"]'
set_ticket DEV-803 Canceled
set_worker_show disp-803 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
set_worker_show disp-stale-803 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
run_cleanup_659
ok "once the stranded worker has settled the Canceled ticket's claim is released and its workspace removed" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-803 (ticket Canceled)$' && printf '%s\n' '$out' | grep -q '^removed dev-803-canceled (canceled-clean)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-803/state.json' >/dev/null && [ ! -e '$WORKSPACES/dev-803-canceled' ]"

echo "--- DEV-659 round 2: pending wakes for a finished ticket's live idle worker idle path"
reset_fixtures
set_claim_worker DEV-810 dev disp-810
set_ticket DEV-810 Canceled
set_worker_show disp-810 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-810 disp-810 "$OLD_IDLE_EPOCH"
run_cleanup_659 --pending
ok "pending exits 0 for a finished ticket's live idle worker past the threshold with one Linear read and no write" "[ $rc = 0 ] && [ -z '$out' ] && [ \"\$(grep -c '^orca linear issue DEV-810 --json$' '$STUB_LOG')\" = 1 ] && ! grep -qE '^orca (worktree rm|linear (label|comment|status set)|orchestration worker-(stop|release))' '$STUB_LOG'"
: > "$STUB_LOG"
"$SF/precheck-health.sh" >"$T/pre810.out" 2>"$T/pre810.err"; rc=$?
ok "precheck-health wakes for a finished ticket's live idle worker past the threshold" "[ $rc = 0 ] && [ ! -s '$T/pre810.err' ]"

reset_fixtures
set_claim_worker DEV-811 dev disp-811
set_ticket DEV-811 Canceled
set_worker_show disp-811 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
run_cleanup_659 --pending
ok "pending exits 0 for a finished ticket's live idle worker needing its first idle observation, and writes no marker" "[ $rc = 0 ] && [ -z '$out' ] && [ ! -e '$SF/state/claims/test-app/DEV-811/idle-worker-disp-811.json' ] && ! grep -qE '^orca (worktree rm|linear (label|comment|status set)|orchestration worker-(stop|release))' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-812 dev disp-812
set_ticket DEV-812 Canceled
set_worker_show disp-812 "$(worker_show_json working "$(date -u +%FT%TZ)")"
set_idle_marker DEV-812 disp-812 "$OLD_IDLE_EPOCH"
run_cleanup_659 --pending
ok "pending exits 1 for a working worker on a finished ticket with no Linear read and no write" "[ $rc = 1 ] && [ -z '$out' ] && ! grep -q '^orca linear issue' '$STUB_LOG' && ! grep -qE '^orca (worktree rm|linear (label|comment|status set)|orchestration worker-(stop|release))' '$STUB_LOG'"
: > "$STUB_LOG"
"$SF/precheck-health.sh" >"$T/pre812.out" 2>"$T/pre812.err"; rc=$?
ok "precheck-health stays quiet for a working worker on a finished ticket" "[ $rc = 1 ] && [ ! -s '$T/pre812.err' ]"

reset_fixtures
set_claim_worker DEV-813 dev disp-813
set_ticket DEV-813 Canceled
set_worker_show disp-813 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-813 disp-813 "$YOUNG_IDLE_EPOCH"
run_cleanup_659 --pending
ok "pending exits 1 for a live idle worker inside the threshold" "[ $rc = 1 ] && [ -z '$out' ] && [ \"\$(grep -c '^orca linear issue DEV-813 --json$' '$STUB_LOG')\" = 1 ]"

reset_fixtures
set_claim_worker DEV-814 dev disp-814 '.dispatchStage="dev"'
set_ticket DEV-814 Canceled
set_worker_show disp-814 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
claim_before DEV-814
run_cleanup_659
ok "a real sweep records the first idle observation for a live idle worker on a Canceled ticket and keeps the claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim DEV-814: worker disp-814 is live$' && jq -e '.dispatchId==\"disp-814\" and (.firstIdleAt|type)==\"number\"' '$SF/state/claims/test-app/DEV-814/idle-worker-disp-814.json' >/dev/null && claim_same DEV-814 && jq -e '.stage==\"dev\" and (has(\"stoppedDispatchId\")|not)' '$SF/state/claims/test-app/DEV-814/state.json' >/dev/null && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"
set_idle_marker DEV-814 disp-814 "$OLD_IDLE_EPOCH"
run_cleanup_659
ok "with the idle marker aged past the threshold the next sweep stops the worker and keeps the claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^stopped worker disp-814 for DEV-814 ' && jq -e '.stage==\"dev\" and .stoppedDispatchId==\"disp-814\"' '$SF/state/claims/test-app/DEV-814/state.json' >/dev/null && grep -q '^orca orchestration worker-stop --dispatch disp-814 ' '$STUB_LOG'"
run_cleanup_659
ok "the sweep after the stop releases the Canceled ticket's claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-814 (ticket Canceled)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-814/state.json' >/dev/null && ! grep -q '^orca orchestration worker-stop' '$STUB_LOG'"

echo "--- DEV-659: a working finished ticket's old idle marker is cleared before the next idle period"
reset_fixtures
set_claim_worker DEV-815 dev disp-815
set_ticket DEV-815 Canceled
set_worker_show disp-815 "$(worker_show_json working "$(date -u +%FT%TZ)")"
set_idle_marker DEV-815 disp-815 "$OLD_IDLE_EPOCH"
marker815="$SF/state/claims/test-app/DEV-815/idle-worker-disp-815.json"
claim_before DEV-815
run_cleanup_659
ok "a real sweep sees a working worker on a Canceled ticket, clears its old idle marker silently and makes no Linear read" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-815 && [ ! -e '$marker815' ] && ! grep -q '^orca linear issue DEV-815' '$STUB_LOG' && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"
set_worker_show disp-815 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
run_cleanup_659
ok "the next sweep sees the worker idle and records a new first observation instead of stopping it" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim DEV-815: worker disp-815 is live$' && jq -e --argjson old '$OLD_IDLE_EPOCH' '.dispatchId==\"disp-815\" and (.firstIdleAt|type)==\"number\" and .firstIdleAt > \$old' '$marker815' >/dev/null && jq -e '.stage==\"dev\" and (has(\"stoppedDispatchId\")|not)' '$SF/state/claims/test-app/DEV-815/state.json' >/dev/null && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-816 dev disp-816
set_ticket DEV-816 Canceled
set_worker_show disp-816 "$(worker_show_json working "$(date -u +%FT%TZ)")"
set_idle_marker DEV-816 disp-816 "$OLD_IDLE_EPOCH"
marker816="$SF/state/claims/test-app/DEV-816/idle-worker-disp-816.json"
claim_before DEV-816
run_cleanup_659 --dry
ok "a dry sweep leaves a working finished ticket's old idle marker unchanged" "[ $rc = 0 ] && claim_same DEV-816 && [ -f '$marker816' ] && jq -e --argjson old '$OLD_IDLE_EPOCH' '.dispatchId==\"disp-816\" and .firstIdleAt == \$old' '$marker816' >/dev/null && ! grep -q '^orca linear issue DEV-816' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-817 dev disp-817
set_ticket DEV-817 Canceled
set_worker_show disp-817 "$(worker_show_json working "$(date -u +%FT%TZ)")"
set_idle_marker DEV-817 disp-817 "$OLD_IDLE_EPOCH"
marker817="$SF/state/claims/test-app/DEV-817/idle-worker-disp-817.json"
run_cleanup_659 --pending
ok "a pending sweep leaves a working finished ticket's old idle marker unchanged" "[ $rc = 1 ] && [ -z '$out' ] && [ -f '$marker817' ] && jq -e --argjson old '$OLD_IDLE_EPOCH' '.dispatchId==\"disp-817\" and .firstIdleAt == \$old' '$marker817' >/dev/null && ! grep -q '^orca linear issue DEV-817' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-818 dev disp-818
set_ticket DEV-818 Canceled
set_worker_show disp-818 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
set_idle_marker DEV-818 disp-818 "$OLD_IDLE_EPOCH"
marker818="$SF/state/claims/test-app/DEV-818/idle-worker-disp-818.json"
run_cleanup_659
ok "releasing a finished ticket's claim removes the current dispatch's leftover idle marker" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-818 (ticket Canceled)$' && [ ! -e '$marker818' ] && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-818\"' '$SF/state/claims/test-app/DEV-818/state.json' >/dev/null"

echo "--- DEV-659 round 2: dry run remembers planned claim releases for workspace decisions"
reset_fixtures
make_ws dev-820-canceled DEV-820 || exit 2
set_claim DEV-820 dev
set_ticket DEV-820 Canceled
# shellcheck disable=SC2034 # S0 is referenced by the ok/eval assertion below
S0=$(snap)
run_cleanup_659 --dry
DRY820_OUT=$out; DRY820_RC=$rc
# shellcheck disable=SC2034 # S1 is referenced by the ok/eval assertion below
S1=$(snap)
ok "dry run prints the planned claim release and the same canceled-clean removal" "[ $DRY820_RC = 0 ] && printf '%s\n' '$DRY820_OUT' | grep -q '^would release claim DEV-820 (ticket Canceled)$' && printf '%s\n' '$DRY820_OUT' | grep -q '^removed dev-820-canceled (canceled-clean)$'"
ok "dry run with a planned release writes no file, keeps the claim at dev and leaves the workspace" "snap_diff \"home\" \"\$S0\" \"\$S1\" && jq -e '.stage==\"dev\"' '$SF/state/claims/test-app/DEV-820/state.json' >/dev/null && [ -d '$WORKSPACES/dev-820-canceled' ]"
DRY820_DEC=$(printf '%s\n' "$DRY820_OUT" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
run_cleanup_659
REAL820_DEC=$(printf '%s\n' "$out" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
ok "dry run and a real run make the same workspace decision for the planned release" "[ '$DRY820_DEC' = '$REAL820_DEC' ] && printf '%s\n' '$REAL820_DEC' | grep -q '^removed dev-820-canceled (canceled-clean)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-820/state.json' >/dev/null && [ ! -e '$WORKSPACES/dev-820-canceled' ]"

reset_fixtures
make_ws dev-821-held DEV-821 1 || exit 2
set_claim DEV-821 dev
set_ticket DEV-821 Done
set_pr_merged DEV-821 821
set_pr_number DEV-821 821
run_cleanup_659 --dry
DRY821_OUT=$out
ok "dry run of a planned release whose workspace stays held prints the released-stage hold" "printf '%s\n' '$DRY821_OUT' | grep -q '^would release claim DEV-821 (ticket Done)$' && printf '%s\n' '$DRY821_OUT' | grep -q '^hold dev-821-held: branch factory/DEV-821 has 1 unmerged commit(s)$' && jq -e '.stage==\"dev\"' '$SF/state/claims/test-app/DEV-821/state.json' >/dev/null && [ -d '$WORKSPACES/dev-821-held' ]"
DRY821_DEC=$(printf '%s\n' "$DRY821_OUT" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
run_cleanup_659
REAL821_DEC=$(printf '%s\n' "$out" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
ok "dry run and a real run make the same held decision after the planned release" "[ '$DRY821_DEC' = '$REAL821_DEC' ] && printf '%s\n' '$REAL821_DEC' | grep -q '^hold dev-821-held: branch factory/DEV-821 has 1 unmerged commit(s)$' && [ -d '$WORKSPACES/dev-821-held' ]"

echo "--- DEV-659 round 2: stranded idle workers wake --pending and precheck-health"
reset_fixtures
set_claim_worker DEV-830 dev disp-830 '.staleDispatchIds=["disp-stale-830"]'
set_ticket DEV-830 Canceled
set_worker_show disp-830 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
set_worker_show disp-stale-830 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
run_cleanup_659 --pending
ok "pending exits 0 for a stranded idle worker with no first observation yet and writes no marker" "[ $rc = 0 ] && [ -z '$out' ] && [ ! -e '$SF/state/claims/test-app/DEV-830/idle-worker-disp-stale-830.json' ] && ! grep -qE '^orca (worktree rm|linear (label|comment|status set)|orchestration worker-(stop|release))' '$STUB_LOG'"
: > "$STUB_LOG"
"$SF/precheck-health.sh" >"$T/pre830.out" 2>"$T/pre830.err"; rc=$?
ok "precheck-health wakes for a finished ticket's stranded idle worker with no first observation yet" "[ $rc = 0 ] && [ ! -s '$T/pre830.err' ] && ! grep -q '^orca orchestration worker-stop' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-831 dev disp-831 '.staleDispatchIds=["disp-stale-831"]'
set_ticket DEV-831 Canceled
set_worker_show disp-831 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
set_worker_show disp-stale-831 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-831 disp-stale-831 "$YOUNG_IDLE_EPOCH"
run_cleanup_659 --pending
ok "pending exits 1 for a stranded idle worker inside the threshold with a current marker" "[ $rc = 1 ] && [ -z '$out' ] && [ \"\$(grep -c '^orca linear issue DEV-831 --json$' '$STUB_LOG')\" = 1 ]"
: > "$STUB_LOG"
"$SF/precheck-health.sh" >"$T/pre831.out" 2>"$T/pre831.err"; rc=$?
ok "precheck-health stays quiet for a finished ticket's young stranded idle worker with a current marker" "[ $rc = 1 ] && [ ! -s '$T/pre831.err' ]"

reset_fixtures
set_claim_worker DEV-832 dev disp-832 '.staleDispatchIds=["disp-stale-832"]'
set_ticket DEV-832 Canceled
set_worker_show disp-832 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
set_worker_show disp-stale-832 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-832 disp-stale-832 "$OLD_IDLE_EPOCH"
run_cleanup_659 --pending
ok "pending exits 0 for a stranded idle worker past the threshold with a due stop and no write" "[ $rc = 0 ] && [ -z '$out' ] && ! grep -qE '^orca (worktree rm|linear (label|comment|status set)|orchestration worker-(stop|release))' '$STUB_LOG'"
: > "$STUB_LOG"
"$SF/precheck-health.sh" >"$T/pre832.out" 2>"$T/pre832.err"; rc=$?
ok "precheck-health wakes for a finished ticket's stranded idle worker whose stop is due" "[ $rc = 0 ] && [ ! -s '$T/pre832.err' ]"

reset_fixtures
set_claim_worker DEV-833 dev disp-833 '.staleDispatchIds=["disp-stale-833"]'
set_ticket DEV-833 Canceled
set_worker_show disp-833 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
set_worker_show disp-stale-833 "$(worker_show_json working "$(date -u +%FT%TZ)")"
set_idle_marker DEV-833 disp-stale-833 "$OLD_IDLE_EPOCH"
run_cleanup_659 --pending
ok "pending exits 1 for a working stranded worker on a finished ticket with no write" "[ $rc = 1 ] && [ -z '$out' ] && ! grep -qE '^orca (worktree rm|linear (label|comment|status set)|orchestration worker-(stop|release))' '$STUB_LOG'"
: > "$STUB_LOG"
"$SF/precheck-health.sh" >"$T/pre833.out" 2>"$T/pre833.err"; rc=$?
ok "precheck-health stays quiet for a working stranded worker on a finished ticket" "[ $rc = 1 ] && [ ! -s '$T/pre833.err' ]"

reset_fixtures
set_claim_worker DEV-834 dev disp-834 '.staleDispatchIds=["disp-stale-834"]'
set_ticket DEV-834 Canceled
set_worker_show disp-834 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
RECENT_AT=$(utc_ago 1 H)
set_worker_show disp-stale-834 "$(worker_show_json idle "$(date -u +%FT%TZ)" | jq --arg p "$RECENT_AT" '.result.dispatch.progressUpdatedAt=$p')"
set_idle_marker DEV-834 disp-stale-834 "$OLD_IDLE_EPOCH"
run_cleanup_659 --pending
ok "pending exits 0 for a stranded idle worker whose recorded observation must reset to newer progress" "[ $rc = 0 ] && [ -z '$out' ]"

reset_fixtures
set_claim_worker DEV-836 dev disp-836 '.staleDispatchIds=["disp-wait-836","disp-due-836"]'
set_ticket DEV-836 Canceled
set_worker_show disp-836 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
set_worker_show disp-wait-836 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-836 disp-wait-836 "$YOUNG_IDLE_EPOCH"
set_worker_show disp-due-836 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-836 disp-due-836 "$OLD_IDLE_EPOCH"
run_cleanup_659 --pending
ok "pending sees a due stranded idle worker after a younger waiting one" "[ $rc = 0 ] && [ -z '$out' ]"

reset_fixtures
set_claim_worker DEV-837 dev disp-837 '.staleDispatchIds=["disp-work-837","disp-due-837"]'
set_ticket DEV-837 Canceled
set_worker_show disp-837 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
set_worker_show disp-work-837 "$(worker_show_json working "$(date -u +%FT%TZ)")"
set_worker_show disp-due-837 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-837 disp-due-837 "$OLD_IDLE_EPOCH"
run_cleanup_659 --pending
ok "pending sees a due stranded idle worker after a working stranded one" "[ $rc = 0 ] && [ -z '$out' ]"

reset_fixtures
set_claim_worker DEV-835 dev disp-835 '.staleDispatchIds=["disp-stale-835"]'
set_ticket DEV-835 Canceled
set_worker_show disp-835 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
set_worker_show disp-stale-835 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
run_cleanup_659
ok "stranded idle sweep 1 observes and records the first idle marker while keeping the claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim DEV-835: worker disp-stale-835 is live$' && jq -e '.dispatchId==\"disp-stale-835\" and (.firstIdleAt|type)==\"number\"' '$SF/state/claims/test-app/DEV-835/idle-worker-disp-stale-835.json' >/dev/null && jq -e '.stage==\"dev\" and .staleDispatchIds==[\"disp-stale-835\"]' '$SF/state/claims/test-app/DEV-835/state.json' >/dev/null && ! grep -q '^orca orchestration worker-stop' '$STUB_LOG'"
set_idle_marker DEV-835 disp-stale-835 "$OLD_IDLE_EPOCH"
run_cleanup_659
ok "stranded idle sweep 2 stops the due worker and drops its stale id while keeping the claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^stopped stranded worker disp-stale-835 for DEV-835$' && jq -e '.stage==\"dev\" and (has(\"staleDispatchIds\")|not)' '$SF/state/claims/test-app/DEV-835/state.json' >/dev/null && grep -q '^orca orchestration worker-stop --dispatch disp-stale-835 ' '$STUB_LOG'"
run_cleanup_659
ok "stranded idle sweep 3 releases the finished ticket claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-835 (ticket Canceled)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-835/state.json' >/dev/null"

echo "--- DEV-659 round 2: gone workers do not keep a finished claim and unreadable ones block only release"
reset_fixtures
set_claim_worker DEV-840 dev disp-840
set_ticket DEV-840 Canceled
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-840.gone"
run_cleanup_659 --pending
ok "pending exits 0 for a finished ticket whose current worker is gone" "[ $rc = 0 ] && [ -z '$out' ] && ! grep -qE '^orca orchestration worker-(stop|release)' '$STUB_LOG'"
run_cleanup_659
ok "gone current worker: the real sweep releases the finished claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-840 (ticket Canceled)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-840/state.json' >/dev/null && ! grep -qE '^orca orchestration worker-(stop|release)' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-841 dev disp-841
set_ticket DEV-841 Canceled
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-841.gone"
: > "$STUB_LOG"
FACTORY_PROJECT="Test App" "$SF/bin/claimctl.sh" release DEV-841 released > "$T/rel841.out" 2>&1; rc=$?
ok "claimctl release works when the current worker is gone" "[ $rc = 0 ] && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-841/state.json' >/dev/null && ! grep -qE '^orca orchestration worker-(stop|release)' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-842 dev disp-842 '.staleDispatchIds=["disp-stale-842"]'
set_ticket DEV-842 Canceled
set_worker_show disp-842 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-stale-842.gone"
run_cleanup_659 --pending
ok "pending exits 0 for a finished ticket whose stranded worker is gone" "[ $rc = 0 ] && [ -z '$out' ] && ! grep -qE '^orca orchestration worker-(stop|release)' '$STUB_LOG'"
run_cleanup_659
ok "gone stranded worker: the real sweep drops its id and releases the finished claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-842 (ticket Canceled)$' && jq -e '.stage==\"released\" and (has(\"staleDispatchIds\")|not)' '$SF/state/claims/test-app/DEV-842/state.json' >/dev/null"

reset_fixtures
set_claim_fresh DEV-843 ci-wait
set_ticket DEV-843 Done
set_pr_merged DEV-843 843
jq '.staleDispatchIds=["disp-stale-843"]' "$SF/state/claims/test-app/DEV-843/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-843/state.json"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-stale-843.gone"
run_cleanup_659
ok "gone stranded id is dropped even when Done plus merged is kept for bin/recover.sh" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim DEV-843: change request #843 is merged, leaving it to bin/recover.sh$' && jq -e '.stage==\"ci-wait\" and (has(\"staleDispatchIds\")|not)' '$SF/state/claims/test-app/DEV-843/state.json' >/dev/null"

reset_fixtures
set_claim_worker DEV-844 dev disp-844 '.staleDispatchIds=["disp-stale-844"]'
set_ticket DEV-844 Canceled
set_worker_show disp-844 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-844 disp-844 "$YOUNG_IDLE_EPOCH"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-stale-844.fail"
run_cleanup_659 --pending
ok "pending exits 1 for an unreadable stranded worker with a young idle current worker" "[ $rc = 1 ] && [ -z '$out' ]"
set_idle_marker DEV-844 disp-844 "$OLD_IDLE_EPOCH"
run_cleanup_659 --pending
ok "pending exits 0 for an unreadable stranded worker when the current idle worker needs its due stop" "[ $rc = 0 ] && [ -z '$out' ]"
run_cleanup_659
ok "unreadable stranded keeps the release blocked naming the worker and slot while the current idle worker is stopped" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim DEV-844: worker disp-stale-844 status could not be read; slot stays taken until it can be read$' && printf '%s\n' '$out' | grep -q '^stopped worker disp-844 for DEV-844 ' && jq -e '.stage==\"dev\" and .stoppedDispatchId==\"disp-844\" and .staleDispatchIds==[\"disp-stale-844\"]' '$SF/state/claims/test-app/DEV-844/state.json' >/dev/null && [ \$(grep -c 'kept claim: worker disp-stale-844 status could not be read; slot stays taken until it can be read' '$SF/logs/factory.jsonl') = 1 ]"

reset_fixtures
set_claim_worker DEV-846 dev disp-846
set_ticket DEV-846 Canceled
set_worker_show disp-846 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
jq '.staleDispatchIds=["disp-stale-846"]' "$SF/state/claims/test-app/DEV-846/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-846/state.json"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-stale-846.fail"
run_cleanup_659 --pending
ok "pending exits 1 for an unreadable stranded worker alone and wakes nothing" "[ $rc = 1 ] && [ -z '$out' ]"
claim_before DEV-846
run_cleanup_659
ok "unreadable stranded worker alone keeps the claim silently and unchanged with no logged line" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-846 && ! grep -q 'kept claim' '$SF/logs/factory.jsonl' && ! grep -q '^orca linear issue DEV-846' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-845 dev disp-845
set_ticket DEV-845 Canceled
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-845.error"
claim_before DEV-845
run_cleanup_659 --pending
ok "pending exits 1 for a worker-show error other than dispatch_not_found" "[ $rc = 1 ] && [ -z '$out' ]"
run_cleanup_659
ok "any other worker-show error code still keeps the claim silently with no logged line" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-845 && ! grep -q 'kept claim' '$SF/logs/factory.jsonl' && ! grep -q '^orca linear issue DEV-845' '$STUB_LOG'"

echo "--- DEV-659 round 3: idle_dispatch_due resets WORKER_GONE before every early return"
reset_fixtures
set_claim DEV-860 dev
jq '.staleDispatchIds=["disp-stale-860"]' "$SF/state/claims/test-app/DEV-860/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-860/state.json"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-stale-860.gone"
set_ticket DEV-860 Canceled
set_claim DEV-861 dev
set_pr_number DEV-861 861
jq '.staleDispatchIds=["disp-stale-861"]' "$SF/state/claims/test-app/DEV-861/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-861/state.json"
set_worker_show disp-stale-861 "$(worker_show_json working "$(date -u +%FT%TZ)")"
set_ticket DEV-861 "In Progress"
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" acquire pr-861 suite-owner 90 || exit 2
run_cleanup
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" release pr-861 suite-owner
ok "a confirmed gone stranded worker on one ticket leaves no WORKER_GONE leftover for the next ticket's held pr lock" "[ $rc = 0 ] && jq -e 'has(\"staleDispatchIds\")|not' '$SF/state/claims/test-app/DEV-860/state.json' >/dev/null && jq -e '.staleDispatchIds==[\"disp-stale-861\"]' '$SF/state/claims/test-app/DEV-861/state.json' >/dev/null && ! grep -qE '^orca orchestration worker-(stop|release) --dispatch disp-stale-861 ' '$STUB_LOG'"

reset_fixtures
set_claim DEV-862 dev
jq '.onHold=true | .staleDispatchIds=["disp-862-a-live","disp-862-b-gone"]' "$SF/state/claims/test-app/DEV-862/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-862/state.json"
set_worker_show disp-862-a-live "$(worker_show_json working "$(date -u +%FT%TZ)")"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-862-b-gone.gone"
run_cleanup
ok "an onHold claim with one live and one gone stranded id drops only the gone one" "[ $rc = 0 ] && jq -e '.staleDispatchIds==[\"disp-862-a-live\"]' '$SF/state/claims/test-app/DEV-862/state.json' >/dev/null && ! grep -qE '^orca orchestration worker-(stop|release) --dispatch disp-862-a-live ' '$STUB_LOG'"

echo "--- DEV-659 round 2: finished-claim worker combination table"
for cur in none settled working idle gone unreadable; do
  for stale in none settled working idle gone unreadable; do
    key=DEV-850
    reset_fixtures
    if [ "$cur" = none ]; then set_claim "$key" dev; else set_claim_worker "$key" dev disp-cur; fi
    if [ "$stale" != none ]; then
      jq '.staleDispatchIds=["disp-stale"]' "$SF/state/claims/test-app/$key/state.json" > "$T/dev659.tmp" \
        && mv "$T/dev659.tmp" "$SF/state/claims/test-app/$key/state.json"
    fi
    set_ticket "$key" Canceled
    for role in cur stale; do
      if [ "$role" = cur ]; then state=$cur; else state=$stale; fi
      disp="disp-$role"
      case "$state" in
        none) ;;
        settled) set_worker_show "$disp" "$(worker_show_json settled "$(date -u +%FT%TZ)")";;
        working) set_worker_show "$disp" "$(worker_show_json working "$(date -u +%FT%TZ)")";;
        idle) set_worker_show "$disp" "$(worker_show_json idle "$(date -u +%FT%TZ)")"; set_idle_marker "$key" "$disp" "$OLD_IDLE_EPOCH";;
        gone)
          mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/$disp.gone";;
        unreadable)
          mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/$disp.fail";;
      esac
    done
    blocker=0
    case "$cur" in working|idle|unreadable) blocker=1;; esac
    case "$stale" in working|idle|unreadable) blocker=1;; esac
    pend=1
    [ "$blocker" = 0 ] && pend=0
    [ "$cur" = idle ] && pend=0
    [ "$stale" = idle ] && pend=0
    run_cleanup_659 --pending
    ok "table $cur/$stale: --pending exits $pend" "[ $rc = $pend ] && [ -z '$out' ]"
    run_cleanup_659
    if [ "$blocker" = 0 ]; then
      ok "table $cur/$stale: the real sweep releases the finished claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim $key (ticket Canceled)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/$key/state.json' >/dev/null"
    elif [ "$cur" = idle ] || [ "$stale" = idle ]; then
      if [ "$cur" = unreadable ] || [ "$stale" = unreadable ]; then
        if [ "$cur" = unreadable ]; then unreadable_id="disp-cur"; else unreadable_id="disp-stale"; fi
        ok "table $cur/$stale: the real sweep keeps the claim naming $unreadable_id and the slot" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim $key: worker $unreadable_id status could not be read; slot stays taken until it can be read$' && jq -e '.stage==\"dev\"' '$SF/state/claims/test-app/$key/state.json' >/dev/null"
      else
        ok "table $cur/$stale: the real sweep keeps the claim while a worker is live" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim $key: worker .* is live$' && jq -e '.stage==\"dev\"' '$SF/state/claims/test-app/$key/state.json' >/dev/null"
      fi
      if [ "$cur" = idle ] || [ "$stale" = idle ]; then
        stopped=1
        if [ "$cur" = idle ] && ! printf '%s\n' "$out" | grep -q "^stopped worker disp-cur for $key "; then stopped=0; fi
        if [ "$stale" = idle ] && ! printf '%s\n' "$out" | grep -Fqx "stopped stranded worker disp-stale for $key"; then stopped=0; fi
        ok "table $cur/$stale: the due idle worker is stopped" "[ $stopped = 1 ]"
      fi
    else
      ok "table $cur/$stale: the real sweep keeps the claim silently with no Linear read" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && jq -e '.stage==\"dev\"' '$SF/state/claims/test-app/$key/state.json' >/dev/null && ! grep -q '^orca linear issue' '$STUB_LOG'"
    fi
    if [ "$stale" = gone ]; then
      ok "table $cur/$stale: the confirmed gone stranded id is dropped" "jq -e 'has(\"staleDispatchIds\")|not' '$SF/state/claims/test-app/$key/state.json' >/dev/null"
    fi
  done
done

ok "no cleanup sweep in the new section writes a Linear label, comment or status" "! grep -qE '^orca linear (label|comment|status set)' '$DEV659_LOG'"

echo "--- DEV-818: an idle root-cause worker at stage fix is not stopped as left over"
reset_fixtures
make_ws dev-820-rootcause DEV-820 || exit 2
set_claim_worker DEV-820 fix disp-820 '.dispatchStage="root-cause" | .prNumber=820'
set_ticket DEV-820 "In Progress"
set_worker_show disp-820 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-820 disp-820 "$OLD_IDLE_EPOCH"
run_cleanup_659
ok "cleanup treats dispatchStage root-cause with stage fix as at its stage and stops nothing" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -q 'stopped worker disp-820' && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.stage==\"fix\" and .dispatchStage==\"root-cause\" and .dispatchId==\"disp-820\" and (has(\"stoppedDispatchId\")|not)' '$SF/state/claims/test-app/DEV-820/state.json' >/dev/null"

echo "--- DEV-858: a finished ticket with a draft PR is released without bin/finish.sh"
jq '.repositories["Test App"].draftDuringQa=true' "$SF/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SF/intake-policy.json"
for pair in "DEV-870:Done" "DEV-871:Canceled"; do
  key=${pair%%:*}; st=${pair##*:}
  reset_fixtures
  set_claim "$key" qa
  set_pr_number "$key" 870
  jq '.draftOpen=true' "$SF/state/claims/test-app/$key/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/$key/state.json"
  set_ticket "$key" "$st"
  set_pr_list "$key" '[{"number":870,"state":"open"}]'
  set_pr_view 870 open
  printf 'true' > "$STUB_CTRL/view/870.draft"
  run_cleanup_659
  ok "$st ticket with a draft PR in QA: claim released as draft in QA and no finish.sh run" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim $key (ticket $st, draft pull request in QA)\$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/$key/state.json' >/dev/null && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG' && ! jq -s -e 'any(.[]; .stage==\"finish\")' '$SF/logs/factory.jsonl' >/dev/null"
  ok "$st ticket with a draft PR in QA: the cleanup log records the draft-in-QA release" "grep -q 'released claim: ticket $st with a draft pull request in QA' '$SF/logs/factory.jsonl'"
done
reset_fixtures
set_claim DEV-872 qa
set_pr_number DEV-872 872
set_ticket DEV-872 Done
set_pr_list DEV-872 '[{"number":872,"state":"open"}]'
set_pr_view 872 open
: > "$STUB_CTRL/view/872.fail"
run_cleanup_659
ok "unreadable draft status: cleanup keeps the claim instead of releasing or finishing it" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q 'kept claim DEV-872: cannot read whether pull request #872 is a draft' && jq -e '.stage==\"qa\"' '$SF/state/claims/test-app/DEV-872/state.json' >/dev/null && ! jq -s -e 'any(.[]; .stage==\"finish\")' '$SF/logs/factory.jsonl' >/dev/null"
jq 'del(.repositories["Test App"].draftDuringQa)' "$SF/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SF/intake-policy.json"
reset_fixtures
set_claim DEV-873 qa
set_pr_number DEV-873 873
set_ticket DEV-873 Done
set_pr_list DEV-873 '[{"number":873,"state":"open"}]'
set_pr_view 873 open
: > "$STUB_CTRL/view/873.fail"
run_cleanup_659
ok "draftDuringQa off: an unreadable draft status does not keep a finished QA claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-873 (ticket Done)\$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-873/state.json' >/dev/null && ! grep -q 'gh pr view 873' '$STUB_LOG'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
