#!/bin/bash
# tests/cleanup-suite.sh [REPO_DIR]
# Runs bin/cleanup.sh and prechecks/precheck-health.sh against stub gh, glab and orca in a fake HOME,
# with a throwaway git checkout and install through setup/init.sh. Covers DEV-273 cleanup decisions,
# backups, holds, failures, scoring leftovers, dry run, pending gate, precheck wake-up, logging and dashes.
# Real tools and the real HOME untouched. Exit 0 only if every check passes.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-cleanup-suite.XXXXXX") || exit 2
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
    jq -nc --arg k "$key" --arg s "$st" '{result:{issue:{identifier:$k,state:{name:$s}}}}'
    exit 0;;
  "orchestration worker-show")
    shift 2; d=""
    while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
    if [ -e "$STUB_CTRL/worker-show/$d.fail" ]; then echo "simulated worker-show failure" >&2; exit 1; fi
    if [ -e "$STUB_CTRL/worker-show/$d.empty" ]; then exit 0; fi
    if [ -f "$STUB_CTRL/worker-show/$d.json" ]; then cat "$STUB_CTRL/worker-show/$d.json"; else
      echo '{"ok":true,"result":{"projection":{"stage":{"activity":"idle"}},"worker":{"updatedAt":"2026-01-01T00:00:00Z"}}}'
    fi
    exit 0;;
  "orchestration worker-stop")
    shift 2; d=""
    while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
    if [ -e "$STUB_CTRL/worker-stop/$d.fail" ]; then echo '{"ok":false,"error":"stub worker-stop failure"}'; exit 1; fi
    echo '{"ok":true}'
    exit 0;;
esac
exit 0
EOS
chmod +x "$T/stub/"*

WORKSPACES="$HOME/orca/workspaces/test-app"
CO="$WORKSPACES/dev-99-main"
mkdir -p "$CO"
git init -q -b main "$CO" || exit 2
git -C "$CO" config user.name Test
git -C "$CO" config user.email test@example.com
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
  rm -rf "$STUB_CTRL/worker-show" "$STUB_CTRL/worker-stop" 2>/dev/null
  rm -f "$STUB_CTRL/list_fail" "$STUB_CTRL/open_list_fail" "$STUB_CTRL/rm_fail" "$STUB_CTRL/linear_fail" "$STUB_CTRL/open.json" 2>/dev/null
  for d in "$SF/state/claims/test-app"/*; do [ -e "$d" ] && rm -rf "$d"; done
  for d in "$SF/state/locks"/pr-* "$SF/state/locks/merge-queue"; do [ -e "$d" ] && rm -rf "$d"; done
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
worker_show_json() { # ACTIVITY UPDATED_AT
  printf '{"ok":true,"result":{"projection":{"stage":{"activity":"%s"}},"worker":{"updatedAt":"%s"}}}' "$1" "$2"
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
snap() {
  ( cd "$HOME" && find . -print0 | sort -z | while IFS= read -r -d '' p; do
      if [ -f "$p" ]; then printf '%s %s\n' "$p" "$($SHA "$p" 2>/dev/null | cut -d' ' -f1)"
      else printf '%s\n' "$p"; fi
    done ) | $SHA | cut -d' ' -f1
}
snap_git() { # REPO_DIR -> fingerprint of its .git directory, including objects and FETCH_HEAD
  ( cd "$1/.git" && find . -print0 | sort -z | while IFS= read -r -d '' p; do
      if [ -f "$p" ]; then printf '%s %s\n' "$p" "$($SHA "$p" 2>/dev/null | cut -d' ' -f1)"
      else printf '%s\n' "$p"; fi
    done ) | $SHA | cut -d' ' -f1
}
make_remote_head() { # BRANCH REF -> bonus commit on top of branch, pushed only to origin, prints the sha
  local branch=$1 ref=$2 maker sha
  maker=$(mktemp -d "$T/remote.XXXXXX") || return 1
  git init -q "$maker" || { rm -rf "$maker"; return 1; }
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
ok "dry run changes no file under HOME" "[ '$S0' = '$S1' ]"
ok "dry run leaves the workspace, scoring folders and backup folder untouched" "[ -d '$WORKSPACES/dev-91-dry' ] && [ -f '$WORKSPACES/dev-91-dry/dry.txt' ] && [ -d '$WORKSPACES/score-test-app-91-9191' ] && [ -d '$SF/tmp/score-91.DryDir' ] && [ -z \"\$(ls -A '$SF/backups' 2>/dev/null)\" ] && [ ! -s '$SF/logs/factory.jsonl' ]"
DRY_DEC=$(printf '%s\n' "$DRY_OUT" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
run_cleanup
NORM_DEC=$(printf '%s\n' "$out" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
ok "dry run prints the same decisions as a real run" "[ '$DRY_DEC' = '$NORM_DEC' ] && printf '%s\n' '$NORM_DEC' | grep -q '^removed dev-91-dry (merged-done)$'"

echo "--- AC10: --pending is local only and exits 0, 1 or 2"
reset_fixtures
make_ws dev-101-done DEV-101 || exit 2
set_claim DEV-101 "done"
set_pr_merged DEV-101 101
S0=$(snap)
run_cleanup --pending
S1=$(snap)
ok "pending exits 0 for a merged-done workspace" "[ $rc = 0 ] && [ -z '$out' ]"
ok "pending only reads the forge and makes no write or removal call for a done claim" "[ -s '$STUB_LOG' ] && ! grep -qE '^(orca (worktree|linear (status|comment|label)|orchestration)|gh pr (comment|edit|merge|close))' '$STUB_LOG'"
ok "pending writes no file" "[ '$S0' = '$S1' ]"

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
ok "pending exits 1 when only an active claim exists" "[ $rc = 1 ] && [ ! -s '$STUB_LOG' ]"

reset_fixtures
make_detached_ws score-test-app-105-1050 || exit 2
run_cleanup --pending
ok "pending exits 1 when the scoring leftover is young" "[ $rc = 1 ] && [ ! -s '$STUB_LOG' ]"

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
ok "removal decision and summary are printed" "printf '%s\n' '$out' | grep -q '^removed dev-121-done (merged-done)$' && printf '%s\n' '$out' | tail -1 | grep -q '^cleanup: removed 1 workspace(s), 0 scoring folder(s), held 0, failed 0$'"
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
set_pr_list DEV-136 '[]'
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
git init -q -b main "$OTHER_CO" || exit 2
git -C "$OTHER_CO" config user.name Test
git -C "$OTHER_CO" config user.email test@example.com
printf 'other\n' > "$OTHER_CO/README.md"
printf 'original\n' > "$OTHER_CO/src/mod.txt"
git -C "$OTHER_CO" add -A
git -C "$OTHER_CO" commit -qm initial
git init -q --bare "$T/origin-other.git" || exit 2
git -C "$OTHER_CO" remote add origin "$T/origin-other.git"
git -C "$OTHER_CO" push -q -u origin main
env PROJECT_NAME="Other App" GITHUB_REPO=acme/other-app TEAM=ENG2 LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$OTHER_CO" CHECKS_RE='^(unit)' "$D/setup/init.sh" add-repo </dev/null >/dev/null 2>&1 || { echo "setup/init.sh add-repo failed" >&2; exit 2; }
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
TREE_176=$(git -C "$CO" rev-parse 'origin/main^{tree}')
EXTRA_176=$(printf 'branch extra\n' | git -C "$CO" commit-tree "$TREE_176" -p "$HEAD_176")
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
ok "dry run on a squash-merged workspace reports removal and changes nothing under HOME" "[ $DRY_RC = 0 ] && printf '%s\n' '$DRY_OUT' | grep -q '^removed dev-177-dry (merged-done)$' && [ '$S0' = '$S1' ]"
run_cleanup --pending
PENDING_OUT=$out; PENDING_RC=$rc
S2=$(snap)
ok "pending exits 0 with no output for a squash-merged workspace" "[ $PENDING_RC = 0 ] && [ -z '$PENDING_OUT' ] && [ '$S0' = '$S2' ]"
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
ok "dry run with a remote-only PR head changes nothing under HOME, in the checkout objects or fetch metadata" "[ '$S0' = '$S1' ] && [ '$G0' = '$G1' ] && [ ! -e '$CO/.git/FETCH_HEAD' ]"
run_cleanup --pending
PENDING_179_OUT=$out; PENDING_179_RC=$rc
S2=$(snap); G2=$(snap_git "$CO")
ok "pending with a remote-only PR head exits 0 and changes nothing under HOME, in the checkout objects or fetch metadata" "[ $PENDING_179_RC = 0 ] && [ -z '$PENDING_179_OUT' ] && [ '$S0' = '$S2' ] && [ '$G0' = '$G2' ] && [ ! -e '$CO/.git/FETCH_HEAD' ]"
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
ok "dry run with a checkout-local core.sshCommand changes nothing under HOME or in the checkout" "[ '$S0' = '$S1' ] && [ '$G0' = '$G1' ] && [ ! -e '$CO/.git/FETCH_HEAD' ]"
run_cleanup --pending
PENDING_180_OUT=$out; PENDING_180_RC=$rc
S2=$(snap); G2=$(snap_git "$CO")
ok "pending keeps a checkout-local core.sshCommand for a remote-only PR head and exits 0" "[ $PENDING_180_RC = 0 ] && [ -z '$PENDING_180_OUT' ] && [ '$S0' = '$S2' ] && [ '$G0' = '$G2' ] && [ ! -e '$CO/.git/FETCH_HEAD' ]"
run_cleanup
ok "a real run with a checkout-local core.sshCommand still removes the workspace" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-180-ssh (merged-done)$' && [ ! -e '$WORKSPACES/dev-180-ssh' ] && git -C '$CO' cat-file -e '$REMOTE_180^{commit}' 2>/dev/null && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-180"
git -C "$CO" config --unset core.sshCommand
git -C "$CO" remote set-url origin "$T/origin.git"

echo "--- AC14: no em dash or en dash in added script, test or documentation text"
DASH=$(LC_ALL=C grep -nE $'\xe2\x80\x94|\xe2\x80\x93' "$D/bin/cleanup.sh" "$D/bin/finish.sh" "$D/tests/cleanup-suite.sh" "$D/docs/PLAYBOOK.md" "$D/docs/GUIDE.md" "$D/automations/health-sweep.txt" "$D/prechecks/precheck-health.sh" "$D/bin/lib.sh" 2>/dev/null || true)
ok "no added script, test or documentation text contains an em dash or en dash" "[ -z '$DASH' ]"

echo "--- DEV-571 AC1: an idle worker on a released claim is stopped and recorded"
reset_fixtures
set_claim_worker DEV-201 released disp-1
set_worker_show disp-1 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
run_cleanup
ok "idle worker on a released claim is stopped" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-1 ' '$STUB_LOG' && printf '%s\n' '$out' | grep -q '^stopped worker disp-1 for DEV-201 (claim released, idle '"
ok "the stop records stoppedDispatchId on the claim" "jq -e '.stoppedDispatchId==\"disp-1\" and (.workerStoppedAt|type)==\"string\"' '$SF/state/claims/test-app/DEV-201/state.json' >/dev/null"
ok "an idle worker stop keeps the summary line unchanged" "printf '%s\n' '$out' | tail -1 | grep -q '^cleanup: removed 0 workspace(s), 0 scoring folder(s), held 0, failed 0$'"

echo "--- DEV-571 AC2: a live pull request or merge queue lock protects the worker"
reset_fixtures
set_claim_worker DEV-202 "done" disp-1 '.prNumber=202'
set_worker_show disp-1 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" acquire pr-202 suite-owner 90 || exit 2
run_cleanup
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" release pr-202 suite-owner
ok "idle worker under a live pr lock is not stopped" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && jq -e 'has(\"stoppedDispatchId\")|not' '$SF/state/claims/test-app/DEV-202/state.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-203 "done" disp-2
set_worker_show disp-2 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" acquire merge-queue merge-DEV-203-pr203 90 || exit 2
run_cleanup
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" release merge-queue merge-DEV-203-pr203
ok "idle worker under a merge queue lock for its pull request is not stopped" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && jq -e 'has(\"stoppedDispatchId\")|not' '$SF/state/claims/test-app/DEV-203/state.json' >/dev/null"

echo "--- DEV-571 AC3: a working worker is not stopped"
reset_fixtures
set_claim_worker DEV-204 released disp-1
set_worker_show disp-1 "$(worker_show_json working 2026-01-01T00:00:00Z)"
run_cleanup
ok "a working worker is not stopped" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && ! printf '%s\n' '$out' | grep -q 'stopped worker'"

echo "--- DEV-571 AC4: an idle worker younger than the threshold is kept"
reset_fixtures
set_claim_worker DEV-205 released disp-1
YOUNG_AT=$(date -u -v-1H +%FT%TZ)
set_worker_show disp-1 "$(worker_show_json idle "$YOUNG_AT")"
run_cleanup
ok "an idle worker younger than the 6 hour default is not stopped" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG'"
OLD_AT=$(date -u -v-7H +%FT%TZ)
set_worker_show disp-1 "$(worker_show_json idle "$OLD_AT")"
FACTORY_CLEANUP_WORKER_MAX_IDLE_HOURS=0 run_cleanup
ok "a zero threshold falls back to 6 hours and stops the older worker" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-1 ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-1\"' '$SF/state/claims/test-app/DEV-205/state.json' >/dev/null"
set_claim_worker DEV-213 released disp-3
set_worker_show disp-3 "$(worker_show_json idle "$OLD_AT")"
FACTORY_CLEANUP_WORKER_MAX_IDLE_HOURS=not-a-number run_cleanup
ok "a non-numeric threshold falls back to the 6 hour default" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-3 ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-3\"' '$SF/state/claims/test-app/DEV-213/state.json' >/dev/null"

echo "--- DEV-571 AC5: a stop is attempted and logged once across sweeps"
reset_fixtures
set_claim_worker DEV-206 "done" disp-1
set_worker_show disp-1 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
: > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"
out1=$("$CLEANUP" 2>&1); rc1=$?
out2=$("$CLEANUP" 2>&1); rc2=$?
ok "two cleanup runs make one worker-stop call" "[ $rc1 = 0 ] && [ $rc2 = 0 ] && [ \"\$(grep -c '^orca orchestration worker-stop --dispatch disp-1 ' '$STUB_LOG')\" = 1 ]"
ok "two cleanup runs log one stopped worker line" "[ \"\$(grep -c 'stopped worker disp-1' '$SF/logs/factory.jsonl')\" = 1 ] && printf '%s\n' '$out1' | grep -q '^stopped worker disp-1 ' && ! printf '%s\n' '$out2' | grep -q 'stopped worker'"

echo "--- DEV-571 AC6: active stages and onHold claims are never stopped"
reset_fixtures
set_claim_worker DEV-207 dev disp-1
set_worker_show disp-1 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
run_cleanup
ok "a worker on an active dev claim is not stopped" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG'"
reset_fixtures
set_claim_worker DEV-208 idea-design disp-1
set_worker_show disp-1 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
run_cleanup
ok "a worker on an active idea stage is not stopped" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG'"
reset_fixtures
set_claim_worker DEV-209 "done" disp-1 '.onHold=true'
set_worker_show disp-1 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
run_cleanup
ok "a worker on a claim parked on an owner question is not stopped" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG'"

echo "--- DEV-571 AC7: dry run reports the stop and calls nothing"
reset_fixtures
set_claim_worker DEV-210 released disp-1
set_worker_show disp-1 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
run_cleanup --dry
ok "dry run prints would stop worker" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^would stop worker disp-1 for DEV-210 (claim released, idle '"
ok "dry run calls no worker-stop and records nothing" "! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && jq -e 'has(\"stoppedDispatchId\")|not' '$SF/state/claims/test-app/DEV-210/state.json' >/dev/null && [ ! -s '$SF/logs/factory.jsonl' ]"

echo "--- DEV-571 AC8: unreadable worker-show stops nothing and leaves no hold line"
reset_fixtures
set_claim_worker DEV-211 released disp-1
mkdir -p "$STUB_CTRL/worker-show"
: > "$STUB_CTRL/worker-show/disp-1.fail"
run_cleanup
ok "a failed worker-show stops nothing, prints no hold line and keeps the summary" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && ! printf '%s\n' '$out' | grep -q '^hold ' && [ \"\$(printf '%s\n' \"\$out\" | tail -1)\" = 'cleanup: removed 0 workspace(s), 0 scoring folder(s), held 0, failed 0' ]"
rm -f "$STUB_CTRL/worker-show/disp-1.fail"
: > "$STUB_CTRL/worker-show/disp-1.empty"
run_cleanup
ok "an empty worker-show stops nothing and keeps the summary unchanged" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && ! printf '%s\n' '$out' | grep -q '^hold ' && printf '%s\n' '$out' | tail -1 | grep -q '^cleanup: removed 0 workspace(s), 0 scoring folder(s), held 0, failed 0$'"

echo "--- DEV-571: a failed worker stop warns without failing the sweep"
reset_fixtures
set_claim_worker DEV-212 released disp-1
set_worker_show disp-1 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
mkdir -p "$STUB_CTRL/worker-stop"
: > "$STUB_CTRL/worker-stop/disp-1.fail"
run_cleanup
ok "a failed stop logs a warning, exits 0 and keeps failed 0" "[ $rc = 0 ] && grep -q 'WARNING: worker stop failed for disp-1' '$SF/logs/factory.jsonl' && printf '%s\n' '$out' | tail -1 | grep -q '^cleanup: removed 0 workspace(s), 0 scoring folder(s), held 0, failed 0$'"
ok "a failed stop records nothing so a later sweep can retry" "jq -e 'has(\"stoppedDispatchId\")|not' '$SF/state/claims/test-app/DEV-212/state.json' >/dev/null"

echo "--- DEV-571 AC9: a missing or unrecognized worker activity is never treated as idle"
reset_fixtures
set_claim_worker DEV-214 released disp-1
mkdir -p "$STUB_CTRL/worker-show"
printf '%s\n' '{"ok":true,"result":{"projection":{"stage":{}},"worker":{"updatedAt":"2026-01-01T00:00:00Z"}}}' > "$STUB_CTRL/worker-show/disp-1.json"
run_cleanup
ok "a worker-show with no activity field is not stopped" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && ! printf '%s\n' '$out' | grep -q 'stopped worker'"
reset_fixtures
set_claim_worker DEV-215 released disp-1
set_worker_show disp-1 "$(worker_show_json paused 2026-01-01T00:00:00Z)"
run_cleanup
ok "a worker-show with an unrecognized activity value is not stopped" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && ! printf '%s\n' '$out' | grep -q 'stopped worker'"

echo "--- DEV-571 AC10: the pending gate wakes for an idle worker on a done or released claim"
reset_fixtures
set_claim_worker DEV-216 released disp-1
set_worker_show disp-1 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
run_cleanup --pending
ok "pending exits 0 for an idle worker on a released claim with nothing else pending" "[ $rc = 0 ] && [ -z '$out' ]"
ok "pending for the idle worker makes no worker-stop call and records no stop" "! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && jq -e 'has(\"stoppedDispatchId\")|not' '$SF/state/claims/test-app/DEV-216/state.json' >/dev/null"
: > "$STUB_LOG"
"$SF/precheck-health.sh" >"$T/pre216.out" 2>"$T/pre216.err"; rc=$?
ok "precheck-health wakes the sweep for the idle worker alone" "[ $rc = 0 ]"
reset_fixtures
set_claim_worker DEV-217 released disp-1
YOUNG_PENDING_AT=$(date -u -v-1H +%FT%TZ)
set_worker_show disp-1 "$(worker_show_json idle "$YOUNG_PENDING_AT")"
run_cleanup --pending
ok "pending exits 1 for an idle worker younger than the threshold" "[ $rc = 1 ] && [ -z '$out' ]"
reset_fixtures
set_claim_worker DEV-218 released disp-1
set_worker_show disp-1 "$(worker_show_json working 2026-01-01T00:00:00Z)"
run_cleanup --pending
ok "pending exits 1 for a working worker" "[ $rc = 1 ] && [ -z '$out' ]"

echo "--- DEV-571: a stranded worker from a failed stage-change stop is retried and cleared"
reset_fixtures
set_claim_worker DEV-219 dev disp-2 '.staleDispatchId="disp-stale"'
run_cleanup
ok "a stranded worker is stopped and its marker cleared" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-stale ' '$STUB_LOG' && printf '%s\n' '$out' | grep -q '^stopped stranded worker disp-stale for DEV-219$' && jq -e 'has(\"staleDispatchId\")|not' '$SF/state/claims/test-app/DEV-219/state.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-220 dev disp-3 '.staleDispatchId="disp-stale2"'
mkdir -p "$STUB_CTRL/worker-stop"
: > "$STUB_CTRL/worker-stop/disp-stale2.fail"
run_cleanup
ok "a failed stranded stop warns and keeps the marker for a later retry" "[ $rc = 0 ] && grep -q 'WARNING: stranded worker stop failed for disp-stale2' '$SF/logs/factory.jsonl' && jq -e '.staleDispatchId==\"disp-stale2\"' '$SF/state/claims/test-app/DEV-220/state.json' >/dev/null"

echo "--- DEV-571: the pending gate wakes for a stranded worker, whatever the claim stage is"
reset_fixtures
set_claim_worker DEV-221 dev disp-4 '.staleDispatchId="disp-stale3"'
run_cleanup --pending
ok "pending exits 0 for a stranded worker on an active dev claim" "[ $rc = 0 ] && [ -z '$out' ]"
ok "pending for the stranded worker makes no worker-stop call and clears no marker" "! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && jq -e '.staleDispatchId==\"disp-stale3\"' '$SF/state/claims/test-app/DEV-221/state.json' >/dev/null"

echo "--- DEV-571: the pending gate wakes for a stranded worker even when the current dispatch is already stopped"
reset_fixtures
set_claim_worker DEV-222 released disp-5 '.staleDispatchId="disp-stale4" | .stoppedDispatchId="disp-5"'
run_cleanup --pending
ok "pending exits 0 for a stranded worker when stoppedDispatchId equals dispatchId" "[ $rc = 0 ] && [ -z '$out' ]"
ok "pending for that stranded worker makes no worker-stop call and clears no marker" "! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && jq -e '.staleDispatchId==\"disp-stale4\"' '$SF/state/claims/test-app/DEV-222/state.json' >/dev/null"

echo "--- DEV-571: every stranded worker from consecutive failed stage-change stops is retried, not only the latest"
reset_fixtures
set_claim_worker DEV-223 dev disp-6 '.staleDispatchIds=["disp-stale-a","disp-stale-b"]'
mkdir -p "$STUB_CTRL/worker-stop"
: > "$STUB_CTRL/worker-stop/disp-stale-b.fail"
run_cleanup
ok "the sweep retries every stranded dispatch in the array" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-stale-a ' '$STUB_LOG' && grep -q '^orca orchestration worker-stop --dispatch disp-stale-b ' '$STUB_LOG' && printf '%s\n' '$out' | grep -q '^stopped stranded worker disp-stale-a for DEV-223$'"
ok "the one that fails to stop stays recorded while the other is cleared" "jq -e '.staleDispatchIds==[\"disp-stale-b\"]' '$SF/state/claims/test-app/DEV-223/state.json' >/dev/null"
rm -f "$STUB_CTRL/worker-stop/disp-stale-b.fail"
run_cleanup
ok "a later sweep clears the remaining stranded dispatch and drops the now-empty array" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-stale-b ' '$STUB_LOG' && jq -e 'has(\"staleDispatchIds\")|not' '$SF/state/claims/test-app/DEV-223/state.json' >/dev/null"

echo "--- DEV-571: the pending gate wakes for the array-form stranded worker field too"
reset_fixtures
set_claim_worker DEV-224 dev disp-7 '.staleDispatchIds=["disp-stale-c"]'
run_cleanup --pending
ok "pending exits 0 for an array-form stranded worker" "[ $rc = 0 ] && [ -z '$out' ]"

echo "--- DEV-571: a stranded worker confirmed gone is cleared even though the stop call itself fails"
reset_fixtures
set_claim_worker DEV-225 dev disp-8 '.staleDispatchIds=["disp-stale-d"]'
mkdir -p "$STUB_CTRL/worker-stop"
: > "$STUB_CTRL/worker-stop/disp-stale-d.fail"
set_worker_show disp-stale-d '{"ok":true,"result":{"stage":"settled"}}'
run_cleanup
ok "a confirmed-settled stranded worker is cleared without a warning" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-stale-d ' '$STUB_LOG' && printf '%s\n' '$out' | grep -q '^stopped stranded worker disp-stale-d for DEV-225$' && jq -e 'has(\"staleDispatchIds\")|not' '$SF/state/claims/test-app/DEV-225/state.json' >/dev/null && ! grep -q 'WARNING' '$SF/logs/factory.jsonl'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
