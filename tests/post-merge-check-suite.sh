#!/bin/bash
# shellcheck disable=SC2034
# tests/post-merge-check-suite.sh [REPO_DIR]
# Stub tests for bin/post-merge-check.sh (DEV-514): conflict listing, exit codes, --dry, watch
# selection, drafts, base tip from the branch, unchanged suppression, unknown merge state,
# held locks, fork comments and their marker, never pushing, and one repository per call.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-post-merge-check-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co" "$T/log"
REAL_GIT=$(command -v git)
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SFT="$HOME/.orca/software-factory"; B="$SFT/bin"; P="$SFT/intake-policy.json"; pass=0; fail=0
export GH_TRY_FAST=1 STUB_REAL_GIT="$REAL_GIT"
unset FACTORY_PROJECT
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
JQEXPR=""; prev=""
for a in "$@"; do [ "$prev" = "--jq" ] && JQEXPR="$a"; prev="$a"; done
case "$1 $2" in
  "auth status") echo "Logged in"; exit 0;;
esac
if [ "$1" = pr ] && [ "$2" = list ]; then
  [ "${STUB_LIST_FAIL:-0}" = 1 ] && { echo "stub list failure" >&2; exit 1; }
  RAW="${STUB_LIST_JSON:-[]}"
  if [ -n "$JQEXPR" ]; then printf '%s' "$RAW" | jq -c "$JQEXPR"; else printf '%s' "$RAW"; fi
  exit 0
fi
if [ "$1" = pr ] && [ "$2" = view ]; then
  case "$*" in
    *mergeStateStatus,mergeable*) [ "${STUB_VIEW_MERGEABLE_FAIL:-0}" = 1 ] && { echo "stub mergeable view failure" >&2; exit 1; };;
  esac
  [ "${STUB_VIEW_FAIL:-0}" = 1 ] && { echo "stub view failure" >&2; exit 1; }
  NUM=$3
  MODE="${STUB_VIEW_MERGEABLE:-conflict}"
  case "$MODE" in
    conflict) MSS=DIRTY; MRG=CONFLICT;;
    unknown) MSS=UNKNOWN; MRG=UNKNOWN;;
    clean) MSS=CLEAN; MRG=MERGEABLE;;
    behind) MSS=BEHIND; MRG=BEHIND;;
    *) MSS="$MODE"; MRG="$MODE";;
  esac
  RAW='{"number":'"$NUM"',"headRefName":"factory/ENG-1","headRefOid":"headsha5","baseRefName":"main","labels":[],"mergeStateStatus":"'"$MSS"'","mergeable":"'"$MRG"'","isCrossRepository":'"${STUB_VIEW_ISFORK:-false}"',"maintainerCanModify":'"${STUB_VIEW_CANPUSH:-false}"',"isDraft":'"${STUB_VIEW_ISDRAFT:-false}"'}'
  if [ -n "$JQEXPR" ]; then printf '%s' "$RAW" | jq -c "$JQEXPR"; else printf '%s' "$RAW"; fi
  exit 0
fi
if [ "$1" = pr ] && [ "$2" = comment ]; then
  [ "${STUB_COMMENT_FAIL:-0}" = 1 ] && { echo "stub comment failure" >&2; exit 1; }
  BODY=""; prev=""
  for a in "$@"; do [ "$prev" = "--body" ] && BODY="$a"; prev="$a"; done
  [ -n "${STUB_COMMENT_DELAY:-}" ] && sleep "$STUB_COMMENT_DELAY"
  [ -n "${STUB_COMMENT_BODY_LOG:-}" ] && printf '%s\n' "$BODY" >> "$STUB_COMMENT_BODY_LOG"
  echo "https://github.com/acme/test-app/pull/$3#issuecomment-1"
  exit 0
fi
if [ "$1" = api ]; then
  case "$2" in
    user)
      [ "${STUB_WHOAMI_FAIL:-0}" = 1 ] && { echo "stub whoami failure" >&2; exit 1; }
      RAW='{"login":"'"${STUB_WHOAMI:-factory-bot}"'"}'
      if [ -n "$JQEXPR" ]; then printf '%s' "$RAW" | jq -r "$JQEXPR"; else printf '%s' "$RAW"; fi
      exit 0;;
    repos/acme/test-app/branches/*)
      BR=${2#repos/acme/test-app/branches/}
      case ",${STUB_BRANCH_FAIL:-}," in *",$BR,"*) echo "stub branch tip failure for $BR" >&2; exit 1;; esac
      if [ "$BR" = main ]; then TIP="${STUB_BRANCH_TIP:-basetip000}"; else TIP="tip-$BR"; fi
      RAW='{"commit":{"sha":"'"$TIP"'"}}'
      if [ -n "$JQEXPR" ]; then printf '%s' "$RAW" | jq -r "$JQEXPR"; else printf '%s' "$RAW"; fi
      exit 0;;
    repos/acme/test-app/issues/*/comments)
      [ "${STUB_COMMENTS_FAIL:-0}" = 1 ] && { echo "stub comments failure" >&2; exit 1; }
      RAW="${STUB_COMMENTS_JSON:-[]}"
      if [ -n "$JQEXPR" ]; then printf '%s' "$RAW" | jq -c "$JQEXPR"; else printf '%s' "$RAW"; fi
      exit 0;;
  esac
fi
echo "UNEXPECTED gh $*" >> "$STUB_LOG.bad"
exit 0
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$*" in
  "linear issue "*"--relations --json") echo '{"result":{"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}';;
  "linear list-issues "*) echo '{"result":{"issues":[]}}';;
esac
exit 0
EOF
cat > "$T/stub/git" <<'EOF'
#!/bin/bash
echo "git $*" >> "$STUB_LOG"
exec "$STUB_REAL_GIT" "$@"
EOF
cat > "$T/stub/glab" <<'EOF'
#!/bin/bash
echo "glab $*" >> "$STUB_LOG"
exit 0
EOF
chmod +x "$T/stub/"*
export STUB_LOG="$T/log/calls" STUB_COMMENT_BODY_LOG="$T/comments.body"

git init -q -b main "$T/co"
git -C "$T/co" -c user.email=factory@example.com -c user.name="Software Factory" commit -q --allow-empty -m init
PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/log/init" 2>&1; rc=$?
if [ "$rc" -ne 0 ]; then echo "FAIL  initial install exits 0 (rc=$rc)"; cat "$T/log/init"; exit 1; fi
jq '.enabled=true | .models |= with_entries(.value=["stub/a","stub/b"])' "$P" > "$T/pol" && mv "$T/pol" "$P"
cp "$P" "$T/policy.base"
: > "$T/all_calls"

DEFAULT_LIST='[{"number":5,"headRefName":"factory/ENG-1","baseRefName":"main","headRefOid":"headsha5","labels":[],"mergeStateStatus":"DIRTY","mergeable":"CONFLICT","isCrossRepository":false,"maintainerCanModify":false,"isDraft":false}]'
update() { jq "$2" "$1" > "$T/edit" && mv "$T/edit" "$1"; }
clear_state() {
  rm -rf "$SFT/state/watch" "$SFT/state/locks"/pr-test-app-* 2>/dev/null || true
  rm -f "$SFT/logs/factory.jsonl" "$T/comments.body" "$STUB_LOG.bad"
  cp "$T/policy.base" "$P"
  unset STUB_LIST_JSON STUB_LIST_FAIL STUB_VIEW_MERGEABLE STUB_VIEW_ISFORK STUB_VIEW_CANPUSH STUB_VIEW_ISDRAFT STUB_VIEW_FAIL STUB_VIEW_MERGEABLE_FAIL
  unset STUB_BRANCH_TIP STUB_BRANCH_FAIL STUB_COMMENTS_JSON STUB_COMMENTS_FAIL STUB_COMMENT_FAIL STUB_COMMENT_DELAY STUB_WHOAMI STUB_WHOAMI_FAIL
  export STUB_LIST_JSON="$DEFAULT_LIST"
  : > "$STUB_LOG"
}
run_check() {
  : > "$STUB_LOG"
  "$B/post-merge-check.sh" "$@" > "$T/out" 2> "$T/err"; RC=$?
  OUT=$(cat "$T/out"); ERR=$(cat "$T/err")
  cat "$STUB_LOG" >> "$T/all_calls"
  return 0
}
labelled_list() {
  jq -c '.[0].headRefName="outer/topic" | .[0].labels=[{"name":"factory-watch"}]' <<< "$DEFAULT_LIST"
}
S5="$SFT/state/watch/test-app/pr-5.json"

echo "--- 1: a conflicted factory branch is listed and recorded"
clear_state
run_check
ok "prints exactly conflict test-app 5 headsha5 basetip000 and exits 0" "[ $RC = 0 ] && [ \"\$OUT\" = 'conflict test-app 5 headsha5 basetip000' ]"
ok "records the listing in the DEV-512 state file" "jq -e '.pr==5 and .lastConflict.head==\"headsha5\" and .lastConflict.baseTip==\"basetip000\" and (.lastConflict.at|type)==\"string\"' '$S5' >/dev/null"
ok "logs one watch listing line" "grep -q '\"stage\":\"watch\"' '$SFT/logs/factory.jsonl'"

echo "--- 2: nothing to do exits 1"
clear_state
export STUB_LIST_JSON='[]'
run_check
ok "an empty list exits 1 and prints no conflict line" "[ $RC = 1 ] && ! printf '%s' \"\$OUT\" | grep -q '^conflict '"
clear_state
STUB_LIST_JSON="$(jq -c '.[0].mergeStateStatus="CLEAN" | .[0].mergeable="MERGEABLE"' <<< "$DEFAULT_LIST")"; export STUB_LIST_JSON
run_check
ok "a non-conflicted factory branch exits 1 and prints no conflict line" "[ $RC = 1 ] && ! printf '%s' \"\$OUT\" | grep -q '^conflict ' && printf '%s' \"\$OUT\" | grep -q '^skip:'"

echo "--- 3: read failures exit 2 and still print what was found"
clear_state
export STUB_LIST_FAIL=1
run_check
ok "a failed list read exits 2 and lists nothing" "[ $RC = 2 ] && ! printf '%s' \"\$OUT\" | grep -q '^conflict ' && printf '%s' \"\$ERR\" | grep -q 'could not list'"
clear_state
STUB_LIST_JSON="$(jq -c '. + [.[0] | .number=6 | .headRefName="factory/ENG-2" | .headRefOid="headsha6" | .baseRefName="release"]' <<< "$DEFAULT_LIST")"; export STUB_LIST_JSON
export STUB_BRANCH_FAIL=release
run_check
ok "a failed base tip read on the second pull request still prints the first conflict line and exits 2" "[ $RC = 2 ] && printf '%s\n' \"\$OUT\" | grep -qx 'conflict test-app 5 headsha5 basetip000' && ! printf '%s' \"\$OUT\" | grep -q 'conflict test-app 6'"
ok "the pull request whose base tip failed is left unrecorded" "[ ! -e '$SFT/state/watch/test-app/pr-6.json' ] && [ -e '$S5' ]"

echo "--- 4: --dry writes and posts nothing"
clear_state
update "$P" '.watch.enabled=true'
STUB_LIST_JSON="$(labelled_list)"; export STUB_LIST_JSON
export STUB_VIEW_ISFORK=false STUB_VIEW_CANPUSH=false
run_check --dry
ok "--dry on a conflicted watched pull request lists it and exits 0" "[ $RC = 0 ] && printf '%s\n' \"\$OUT\" | grep -qx 'conflict test-app 5 headsha5 basetip000'"
ok "--dry writes no state file, no factory log and posts no comment" "[ ! -e '$S5' ] && [ ! -d '$SFT/state/watch' ] && [ ! -e '$SFT/logs/factory.jsonl' ] && ! grep -q '^gh pr comment' '$STUB_LOG'"

echo "--- 4b: --dry on a read failure still reports to stderr, exits 2 and writes no factory log"
clear_state
export STUB_LIST_FAIL=1
run_check --dry
ok "--dry with a failed list read exits 2 and prints the error to stderr" "[ $RC = 2 ] && ! printf '%s' \"\$OUT\" | grep -q '^conflict ' && printf '%s' \"\$ERR\" | grep -q 'could not list'"
ok "--dry with a failed list read leaves no factory log" "[ ! -e '$SFT/logs/factory.jsonl' ]"

echo "--- 5: watch.enabled controls labelled pull requests, factory branches always covered"
clear_state
STUB_LIST_JSON="$(jq -c '.[0] as $a | [$a, ($a | .number=7 | .headRefName="feature/work" | .labels=[{"name":"factory-watch"}] | .headRefOid="headsha7")]' <<< "$DEFAULT_LIST")"; export STUB_LIST_JSON
run_check
ok "watching off ignores a labelled non-factory pull request and still lists the factory branch" "[ $RC = 0 ] && printf '%s\n' \"\$OUT\" | grep -qx 'conflict test-app 5 headsha5 basetip000' && ! printf '%s' \"\$OUT\" | grep -q 'conflict test-app 7'"
clear_state
update "$P" '.watch.enabled=true'
STUB_LIST_JSON="$(jq -c '.[0] as $a | [$a, ($a | .number=7 | .headRefName="feature/work" | .labels=[{"name":"factory-watch"}] | .headRefOid="headsha7")]' <<< "$DEFAULT_LIST")"; export STUB_LIST_JSON
run_check
ok "watching on lists both the factory branch and the labelled pull request" "[ $RC = 0 ] && printf '%s\n' \"\$OUT\" | grep -qx 'conflict test-app 5 headsha5 basetip000' && printf '%s\n' \"\$OUT\" | grep -qx 'conflict test-app 7 headsha7 basetip000'"
clear_state
STUB_LIST_JSON="$(jq -c '.[0].headRefName="factory/OTHER-9" | .[0].headRefOid="headsha9"' <<< "$DEFAULT_LIST")"; export STUB_LIST_JSON
run_check
ok "a factory branch for another team is not listed" "[ $RC = 1 ] && ! printf '%s' \"\$OUT\" | grep -q '^conflict '"

echo "--- 6: drafts are skipped even when they report conflict"
clear_state
STUB_LIST_JSON="$(jq -c '.[0].isDraft=true' <<< "$DEFAULT_LIST")"; export STUB_LIST_JSON
run_check
ok "a draft reporting conflict is skipped, exits 1 and writes no state file" "[ $RC = 1 ] && ! printf '%s' \"\$OUT\" | grep -q '^conflict ' && printf '%s' \"\$OUT\" | grep -q '^skip:' && [ ! -e '$S5' ]"

echo "--- 7: the base tip is read from the branch, not the pull request"
clear_state
STUB_LIST_JSON="$(jq -c '.[0].baseRefOid="wrongprtip"' <<< "$DEFAULT_LIST")"; export STUB_LIST_JSON
export STUB_BRANCH_TIP=realbranchtip999
run_check
ok "the conflict line uses the branch tip read from branches/main" "[ $RC = 0 ] && [ \"\$OUT\" = 'conflict test-app 5 headsha5 realbranchtip999' ] && ! printf '%s' \"\$OUT\" | grep -q wrongprtip"
ok "the stub log shows a branches/main read" "grep -q '^gh api repos/acme/test-app/branches/main' '$STUB_LOG'"

echo "--- 8: unchanged suppression"
clear_state
export STUB_BRANCH_TIP=tipone
run_check
ok "first run lists the conflict" "[ $RC = 0 ] && [ \"\$OUT\" = 'conflict test-app 5 headsha5 tipone' ]"
cp "$S5" "$T/state.before"
run_check
ok "a second run with the same head and base tip prints no conflict line and exits 1" "[ $RC = 1 ] && ! printf '%s' \"\$OUT\" | grep -q '^conflict '"
ok "the unchanged run records nothing" "cmp -s '$S5' '$T/state.before'"
STUB_LIST_JSON="$(jq -c '.[0].headRefOid="headsha6"' <<< "$DEFAULT_LIST")"; export STUB_LIST_JSON
run_check
ok "changing the head lists it again" "[ $RC = 0 ] && [ \"\$OUT\" = 'conflict test-app 5 headsha6 tipone' ]"
export STUB_BRANCH_TIP=tiptwo
run_check
ok "changing only the base tip lists it again" "[ $RC = 0 ] && [ \"\$OUT\" = 'conflict test-app 5 headsha6 tiptwo' ]"

echo "--- 9: unknown mergeable is retried briefly, records nothing and is not a read failure"
clear_state
STUB_LIST_JSON="$(jq -c '.[0].mergeStateStatus="UNKNOWN" | .[0].mergeable="UNKNOWN"' <<< "$DEFAULT_LIST")"; export STUB_LIST_JSON
export STUB_VIEW_MERGEABLE=unknown
run_check
ok "unknown retries then lists nothing, writes no state file and exits 1" "[ $RC = 1 ] && ! printf '%s' \"\$OUT\" | grep -q '^conflict ' && [ ! -e '$S5' ] && [ ! -d '$SFT/state/watch' ]"
ok "the three extra cr_view mergeable reads are visible in the stub log" "[ \$(grep -c '^gh pr view 5 .*mergeStateStatus,mergeable' '$STUB_LOG') = 3 ]"
clear_state
export STUB_VIEW_MERGEABLE=conflict
run_check
ok "the next run, now reporting conflict, lists and records it" "[ $RC = 0 ] && [ \"\$OUT\" = 'conflict test-app 5 headsha5 basetip000' ] && [ -e '$S5' ]"

echo "--- 9b: a failed unknown merge-state re-read is a read failure"
clear_state
STUB_LIST_JSON="$(jq -c '.[0].mergeStateStatus="UNKNOWN" | .[0].mergeable="UNKNOWN"' <<< "$DEFAULT_LIST")"; export STUB_LIST_JSON
export STUB_VIEW_MERGEABLE=unknown STUB_VIEW_MERGEABLE_FAIL=1
run_check
ok "a failed merge state re-read exits 2, logs the read failure and records nothing" "[ $RC = 2 ] && ! printf '%s' \"\$OUT\" | grep -q '^conflict ' && [ ! -e '$S5' ] && [ ! -d '$SFT/state/watch' ] && printf '%s' \"\$ERR\" | grep -q 'could not read the merge state' && grep -q 'could not read the merge state for PR 5' '$SFT/logs/factory.jsonl'"

echo "--- 9c: a clean pull request does not read fork fields"
clear_state
STUB_LIST_JSON="$(jq -c '.[0].mergeStateStatus="CLEAN" | .[0].mergeable="MERGEABLE"' <<< "$DEFAULT_LIST")"; export STUB_LIST_JSON
export STUB_VIEW_FAIL=1
run_check
ok "a clean pull request exits 1 without a failed fork-field read" "[ $RC = 1 ] && ! printf '%s' \"\$OUT\" | grep -q '^conflict ' && [ \$(grep -c '^gh pr view 5 .*isCrossRepository,maintainerCanModify' '$STUB_LOG') = 0 ]"

echo "--- 10: a held pr-<N> lock is skipped and not recorded"
clear_state
"$B/lock.sh" acquire pr-5 test-holder >/dev/null 2>&1
run_check
ok "a held pr-5 lock skips the pull request and writes no state file" "[ $RC = 1 ] && ! printf '%s' \"\$OUT\" | grep -q '^conflict ' && [ ! -e '$S5' ]"

echo "--- 10b: a held lock on a labelled conflicted unpushable fork skips it before any comment or state write"
clear_state
update "$P" '.watch.enabled=true'
STUB_LIST_JSON="$(labelled_list)"; export STUB_LIST_JSON
export STUB_VIEW_ISFORK=true STUB_VIEW_CANPUSH=false
"$B/lock.sh" acquire pr-5 test-holder >/dev/null 2>&1
run_check
ok "a held pr-5 lock on a labelled conflicted fork posts no comment and writes no state file" "[ $RC = 1 ] && ! printf '%s' \"\$OUT\" | grep -q '^conflict ' && printf '%s' \"\$OUT\" | grep -q 'pr-5 is held' && [ \$(grep -c '^gh pr comment' '$STUB_LOG') = 0 ] && [ ! -e '$S5' ] && [ ! -d '$SFT/state/watch' ]"

echo "--- 11: fork comments"
clear_state
update "$P" '.watch.enabled=true'
STUB_LIST_JSON="$(labelled_list)"; export STUB_LIST_JSON
export STUB_VIEW_ISFORK=true STUB_VIEW_CANPUSH=false
run_check
ok "a labelled conflicted fork the factory cannot push to is skipped, prints no conflict line and is commented once" "[ $RC = 1 ] && ! printf '%s' \"\$OUT\" | grep -q '^conflict ' && printf '%s' \"\$OUT\" | grep -q '^skip:' && [ \$(grep -c '^gh pr comment' '$STUB_LOG') = 1 ]"
ok "the fork comment carries the hidden marker, names the base branch and ends with Authored by AI" "grep -q 'factory-post-merge-check: fork-conflict' '$T/comments.body' && grep -q 'main' '$T/comments.body' && [ \"\$(tail -n 1 '$T/comments.body')\" = 'Authored by AI' ]"
ok "the fork comment is recorded with its head and no conflict listing is recorded" "jq -e '(.lastConflict // null) == null and .forkCommentAt != null and .forkCommentHead==\"headsha5\"' '$S5' >/dev/null"
run_check
ok "a second run posts nothing and lists nothing" "[ $RC = 1 ] && ! printf '%s' \"\$OUT\" | grep -q '^conflict ' && [ \$(grep -c '^gh pr comment' '$STUB_LOG') = 0 ]"
rm -f "$S5"
: > "$T/comments.body"
export STUB_COMMENTS_JSON='[{"id":1,"body":"old note\n<!-- factory-post-merge-check: fork-conflict -->\nAuthored by AI","created_at":"2026-01-01T00:00:00Z","user":{"login":"factory-bot","type":"Bot"}}]'
run_check
ok "with the state file deleted, the hidden marker in existing factory comments prevents a second comment" "[ $RC = 1 ] && ! printf '%s' \"\$OUT\" | grep -q '^conflict ' && [ \$(grep -c '^gh pr comment' '$STUB_LOG') = 0 ] && grep -q '^gh api repos/acme/test-app/issues/5/comments' '$STUB_LOG'"
ok "the marker case records forkCommentAt and posts nothing" "jq -e '.forkCommentAt != null and (.lastConflict // null) == null' '$S5' >/dev/null && [ ! -s '$T/comments.body' ]"
clear_state
update "$P" '.watch.enabled=true'
STUB_LIST_JSON="$(labelled_list)"; export STUB_LIST_JSON
export STUB_VIEW_ISFORK=true STUB_VIEW_CANPUSH=false
export STUB_COMMENTS_JSON='[{"id":2,"body":"<!-- factory-post-merge-check: fork-conflict -->","created_at":"2026-01-01T00:00:00Z","user":{"login":"stranger","type":"User"}}]'
run_check
ok "a hidden marker from another account does not suppress the fork comment" "[ $RC = 1 ] && [ \$(grep -c '^gh pr comment' '$STUB_LOG') = 1 ] && jq -e '.forkCommentAt != null' '$S5' >/dev/null"
clear_state
update "$P" '.watch.enabled=true'
STUB_LIST_JSON="$(labelled_list)"; export STUB_LIST_JSON
export STUB_VIEW_ISFORK=true STUB_VIEW_CANPUSH=false STUB_WHOAMI_FAIL=1
run_check
ok "a failed factory login read exits 2 and posts no comment" "[ $RC = 2 ] && [ \$(grep -c '^gh pr comment' '$STUB_LOG') = 0 ] && printf '%s' \"\$ERR\" | grep -q 'could not read the factory account login'"
clear_state
update "$P" '.watch.enabled=true'
STUB_LIST_JSON="$(labelled_list)"; export STUB_LIST_JSON
export STUB_VIEW_ISFORK=true STUB_VIEW_CANPUSH=true
run_check
ok "a conflicted fork the factory can push to is listed and never commented on" "[ $RC = 0 ] && printf '%s\n' \"\$OUT\" | grep -qx 'conflict test-app 5 headsha5 basetip000' && [ \$(grep -c '^gh pr comment' '$STUB_LOG') = 0 ] && jq -e '(.forkCommentAt // null) == null' '$S5' >/dev/null"
clear_state
export STUB_VIEW_ISFORK=false STUB_VIEW_CANPUSH=false
run_check
ok "a non-labelled factory-branch conflict is listed, reads fork fields and is never commented on" "[ $RC = 0 ] && printf '%s\n' \"\$OUT\" | grep -qx 'conflict test-app 5 headsha5 basetip000' && [ \$(grep -c '^gh pr comment' '$STUB_LOG') = 0 ] && grep -q '^gh pr view 5 .*isCrossRepository,maintainerCanModify' '$STUB_LOG'"
clear_state
export STUB_VIEW_ISFORK=true STUB_VIEW_CANPUSH=false
run_check
ok "a fork with a factory branch name is not treated as a factory pull request when watching is off" "[ $RC = 1 ] && ! printf '%s' \"\$OUT\" | grep -q '^conflict ' && [ \$(grep -c '^gh pr comment' '$STUB_LOG') = 0 ]"
clear_state
update "$P" '.watch.enabled=true'
STUB_LIST_JSON="$(labelled_list)"; export STUB_LIST_JSON
export STUB_VIEW_ISFORK=true STUB_VIEW_CANPUSH=false
run_check --dry
ok "--dry on an unpushable fork lists nothing, posts nothing, writes no state and takes no lock" "[ $RC = 1 ] && ! printf '%s' \"\$OUT\" | grep -q '^conflict ' && [ \$(grep -c '^gh pr comment' '$STUB_LOG') = 0 ] && [ ! -d '$SFT/state/watch' ] && [ ! -d '$SFT/state/locks/pr-test-app-5' ]"
clear_state
update "$P" '.watch.enabled=true'
STUB_LIST_JSON="$(labelled_list)"; export STUB_LIST_JSON
export STUB_VIEW_ISFORK=true STUB_VIEW_CANPUSH=false STUB_COMMENT_FAIL=1
run_check
ok "a failed fork comment is logged and leaves forkCommentAt unset" "[ $RC = 1 ] && ! printf '%s' \"\$OUT\" | grep -q '^conflict ' && [ \$(grep -c '^gh pr comment' '$STUB_LOG') = 1 ] && [ ! -e '$S5' ] && grep -q 'failed to comment on fork PR 5' '$SFT/logs/factory.jsonl'"
unset STUB_COMMENT_FAIL
run_check
ok "a later run retries the failed fork comment even when the pull request is still skipped" "[ $RC = 1 ] && ! printf '%s' \"\$OUT\" | grep -q '^conflict ' && [ \$(grep -c '^gh pr comment' '$STUB_LOG') = 1 ] && jq -e '.forkCommentAt != null' '$S5' >/dev/null"

echo "--- 11b: two simultaneous runs post the fork comment once and release the lock"
clear_state
update "$P" '.watch.enabled=true'
STUB_LIST_JSON="$(labelled_list)"; export STUB_LIST_JSON
export STUB_VIEW_ISFORK=true STUB_VIEW_CANPUSH=false STUB_COMMENT_DELAY=2
"$B/post-merge-check.sh" > "$T/out.a" 2> "$T/err.a" & PID_A=$!
"$B/post-merge-check.sh" > "$T/out.b" 2> "$T/err.b" & PID_B=$!
wait "$PID_A"; RC_A=$?
wait "$PID_B"; RC_B=$?
ok "two simultaneous runs post exactly one fork comment with a delayed comment stub" "[ \$(grep -c '^gh pr comment' '$STUB_LOG') = 1 ] && [ \$(grep -c '^gh api repos/acme/test-app/issues/5/comments' '$STUB_LOG') = 1 ]"
ok "both simultaneous runs skip the fork without a conflict line and exit 1" "[ $RC_A = 1 ] && [ $RC_B = 1 ] && ! grep -q '^conflict ' '$T/out.a' '$T/out.b'"
ok "the single fork comment is recorded with its head and no conflict listing" "jq -e '.forkCommentAt != null and .forkCommentHead==\"headsha5\" and (.lastConflict // null) == null' '$S5' >/dev/null"
unset STUB_COMMENT_DELAY

echo "--- 11c: the fork lock is gone afterwards"
clear_state
update "$P" '.watch.enabled=true'
STUB_LIST_JSON="$(labelled_list)"; export STUB_LIST_JSON
export STUB_VIEW_ISFORK=true STUB_VIEW_CANPUSH=false
run_check
ok "a completed fork comment run leaves no pr-5 lock behind" "[ $RC = 1 ] && [ \$(grep -c '^gh pr comment' '$STUB_LOG') = 1 ] && [ ! -d '$SFT/state/locks/pr-test-app-5' ] && ! '$B/lock.sh' show pr-5 >/dev/null 2>&1"
ok "the released pr-5 lock can be acquired and released by the next owner" "'$B/lock.sh' acquire pr-5 test-next >/dev/null 2>&1 && '$B/lock.sh' show pr-5 >/dev/null 2>&1 && '$B/lock.sh' release pr-5 test-next"

echo "--- 13: one repository per call"
clear_state
jq '.repositories["Other App"] = .repositories["Test App"]' "$P" > "$T/pol" && mv "$T/pol" "$P"
run_check
ok "two repositories without FACTORY_PROJECT exits 2 and lists nothing" "[ $RC = 2 ] && ! printf '%s' \"\$OUT\" | grep -q '^conflict ' && ! grep -q '^gh pr list' '$STUB_LOG' && printf '%s' \"\$ERR\" | grep -q 'FACTORY_PROJECT'"

echo "--- 12: no case pushes or updates a branch"
ok "no case ran git push, gh pr update-branch, or glab api rebase" "! grep -qE '^git push|^gh pr update-branch|^glab api .*rebase' '$T/all_calls'"
ok "the only write call across every case was gh pr comment" "! grep -qE '^gh pr (edit|merge|update-branch|close)|^gh label|^glab ' '$T/all_calls'"
ok "no case called an unexpected gh command" "[ ! -e '$STUB_LOG.bad' ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
