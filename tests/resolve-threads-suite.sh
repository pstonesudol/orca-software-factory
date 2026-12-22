#!/bin/bash
# tests/resolve-threads-suite.sh [REPO_DIR]
# Tests for bin/resolve-threads.sh: a matched thread resolved, a thread raised on the fix head or with an unknown
# original commit left open until named with --fixed, a thread raised against an ancestor resolved, a non-ASCII changed
# path matched, GitHub review-thread pagination (both pages read and a failed later page resolving nothing), an
# unmatched thread left open, an owner thread and a human thread left open, a --fixed match by thread id and by
# path:line, a failed resolve call reported, a GitHub resolve call exiting 4 (authentication required) failing
# instead of being reported as unsupported and skipped, a changed filename containing a newline leaving an untouched
# victim.txt thread open, a failed thread list read, a failed base read and a failed
# fix history read each resolving nothing, a cr_whoami failure resolving nothing, an idempotent rerun (already
# resolved), no comment when nothing was resolved, an unmatched --fixed entry reported without failing the run, a
# failed summary comment saved and posted on the next run, a base merge bringing a main-changed file into the branch
# without resolving its thread, GitLab resolve, its 405 skip, a 404 failure and a 405 after a partial resolve, GitLab
# bot classification from the Users API (an alice-bot human, a false bot field, a failed lookup and a newer
# discussion), a malformed GitLab discussions payload reported as the author read failure, and usage errors. Fake
# HOME, stub gh, glab and orca in a temp folder deleted at the end; never touches a real gh, glab, orca or the
# network.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

echo "=== GitHub ==="
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-resolve-threads.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co"

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
JQEXPR=""; prev=""
for a in "$@"; do [ "$prev" = "--jq" ] && JQEXPR="$a"; prev="$a"; done
case "$*" in
  "api user "*)
    [ "$STUB_WHOAMI_FAIL" = 1 ] && { echo "stub whoami failure" >&2; exit 1; }
    echo "${STUB_OWNER:-owner-bot}"; exit 0;;
  *"resolveReviewThread(input"*)
    [ "$STUB_RESOLVE_FAIL" = 1 ] && { echo "stub resolve failure" >&2; exit 1; }
    [ -n "$STUB_RESOLVE_EXIT" ] && { echo "stub resolve exit $STUB_RESOLVE_EXIT" >&2; exit "$STUB_RESOLVE_EXIT"; }
    id=""; prev2=""
    for a in "$@"; do [ "$prev2" = "-f" ] && case "$a" in id=*) id="${a#id=}";; esac; prev2="$a"; done
    echo "$id" >> "$STUB_LOG.resolved"
    echo '{"data":{"resolveReviewThread":{"thread":{"isResolved":true}}}}'; exit 0;;
  *"reviewThreads("*)
    [ "$STUB_THREADS_FAIL" = 1 ] && { echo "stub threads failure" >&2; exit 1; }
    QUERY=""; prev3=""
    for a in "$@"; do [ "$prev3" = "-f" ] && case "$a" in query=*) QUERY="${a#query=}";; esac; prev3="$a"; done
    if [ -n "$STUB_THREADS_PAGES_JSON" ]; then
      IDX=0
      case "$QUERY" in *'after:"CUR1"'*) IDX=1;; *'after:"CUR2"'*) IDX=2;; esac
      if [ "$IDX" = 1 ] && [ "$STUB_THREADS_PAGE2_FAIL" = 1 ]; then echo "stub page 2 failure" >&2; exit 1; fi
      PAGE=$(printf '%s' "$STUB_THREADS_PAGES_JSON" | jq -c ".[$IDX]")
      RAW='{"data":{"repository":{"pullRequest":{"reviewThreads":'"$PAGE"'}}}}'
    else
      RAW='{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":'"${STUB_THREADS_JSON:-[]}"'}}}}}'
    fi
    if [ -n "$JQEXPR" ]; then echo "$RAW" | jq -c "$JQEXPR"; else echo "$RAW"; fi
    exit 0;;
  "pr view "*)
    [ "$STUB_VIEW_FAIL" = 1 ] && { echo "stub view failure" >&2; exit 1; }
    RAW='{"headRefOid":"'"${STUB_HEAD:-cccccccccccccccccccccccccccccccccccccccc}"'"}'
    if [ -n "$JQEXPR" ]; then echo "$RAW" | jq -c "$JQEXPR"; else echo "$RAW"; fi
    exit 0;;
  "api repos/acme/test-app/branches/main --jq .commit.sha")
    [ "$STUB_BRANCH_TIP_FAIL" = 1 ] && { echo "stub branch tip failure" >&2; exit 1; }
    echo "${STUB_BASE_TIP:-dddddddddddddddddddddddddddddddddddddddd}"; exit 0;;
  "api repos/"*"/compare/"*)
    [ "$STUB_COMPARE_FAIL" = 1 ] && { echo "stub compare failure" >&2; exit 1; }
    for f in ${STUB_COMPARE_FILES:-}; do echo "$f"; done
    exit 0;;
  "pr comment "*)
    [ "$STUB_COMMENT_FAIL" = 1 ] && { echo "stub comment failure" >&2; exit 1; }
    echo "WRITE-CALLED" >> "$STUB_LOG.write"; exit 0;;
esac
echo "UNEXPECTED gh $*" >> "$STUB_LOG.bad"; exit 99
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$T/stub/"*
export STUB_LOG="$T/calls" GH_TRY_FAST=1
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
git init -q -b main "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null >/dev/null 2>&1
SF="$HOME/.orca/software-factory"
jq '.enabled=true' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
claim() { mkdir -p "$SF/state/claims/test-app/$1"; echo '{"issue":"'"$1"'","stage":"fix"}' > "$SF/state/claims/test-app/$1/state.json"; }

git -C "$T/co" config user.email test@example.com
git -C "$T/co" config user.name test
git -C "$T/co" config core.quotepath true
git -C "$T/co" commit -q --allow-empty -m base
BASE_SHA=$(git -C "$T/co" rev-parse HEAD)
git -C "$T/co" checkout -q -b work
git -C "$T/co" commit -q --allow-empty -m "initial pull request commit"
SINCE_SHA=$(git -C "$T/co" rev-parse HEAD)
git -C "$T/co" checkout -q main

files_commit() { # commit the space-separated test file list on the work branch
  local f
  for f in $1; do
    mkdir -p "$T/co/$(dirname "$f")"
    printf 'change\n' >> "$T/co/$f"
  done
  git -C "$T/co" add -A
  git -C "$T/co" commit -q --allow-empty -m fix
}
reset_fix() {
  git -C "$T/co" checkout -q -B work "$SINCE_SHA"
  files_commit "${STUB_COMPARE_FILES:-}"
  STUB_HEAD=$(git -C "$T/co" rev-parse HEAD)
  STUB_BASE_TIP=$BASE_SHA
  export STUB_HEAD STUB_BASE_TIP
}
reset_fix_path() { # reset work to SINCE and commit exactly one path without word splitting
  local f=$1
  git -C "$T/co" checkout -q -B work "$SINCE_SHA"
  mkdir -p "$T/co/$(dirname "$f")"
  printf 'change\n' >> "$T/co/$f"
  git -C "$T/co" add -A
  git -C "$T/co" commit -q --allow-empty -m fix
  STUB_HEAD=$(git -C "$T/co" rev-parse HEAD)
  STUB_BASE_TIP=$BASE_SHA
  export STUB_HEAD STUB_BASE_TIP
}
run() {
  reset_fix
  : > "$STUB_LOG"; rm -f "$STUB_LOG.resolved" "$STUB_LOG.write" "$STUB_LOG.bad"
  "$SF/bin/resolve-threads.sh" "$@"
}
run_cur() {
  : > "$STUB_LOG"; rm -f "$STUB_LOG.resolved" "$STUB_LOG.write" "$STUB_LOG.bad"
  "$SF/bin/resolve-threads.sh" "$@"
}

echo "--- 1: a matched thread (bot author, path in the fix's changed files) is resolved"
claim ENG-1
STUB_THREADS_JSON='[{"id":"PRRT_1","isResolved":false,"path":"bin/a.sh","line":5,"originalLine":5,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$SINCE_SHA"'"}}]}}]'
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_COMPARE_FILES="bin/a.sh" run ENG-1 1 --since "$SINCE_SHA"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "resolveReviewThread mutation ran for PRRT_1" "grep -qx PRRT_1 '$STUB_LOG.resolved'"
ok "one gh pr comment with the body file" "[ \"\$(grep -c '^gh pr comment 1 -R acme/test-app --body-file' '$STUB_LOG')\" = 1 ]"
ok "the comment names the changed file as the reason" "grep -q 'bin/a.sh' '$SF/tmp/resolve-threads-ENG-1-1.md' && grep -q 'the fix changed' '$SF/tmp/resolve-threads-ENG-1-1.md' && grep -q 'Authored by AI' '$SF/tmp/resolve-threads-ENG-1-1.md'"
ok "the summary comment is not left pending" "[ ! -e '$SF/state/claims/test-app/ENG-1/resolve-threads-1.pending.md' ]"

echo "--- 1b: a thread raised on the fix head is not resolved by file, but resolves when named"
claim ENG-1B
STUB_COMPARE_FILES="bin/a.sh" reset_fix
FIX_HEAD=$(git -C "$T/co" rev-parse HEAD)
STUB_THREADS_JSON='[{"id":"PRRT_1B","isResolved":false,"path":"bin/a.sh","line":15,"originalLine":15,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$FIX_HEAD"'"}}]}}]'
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" run_cur ENG-1B 15 --since "$SINCE_SHA"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "a thread raised on the fix head stays open on a file match" "[ ! -s '$STUB_LOG.resolved' ]"
ok "the newer-thread reason is reported" "echo \"\$OUT\" | grep -q 'raised after the reviewed head'"
ok "no comment is posted" "! grep -q '^gh pr comment' '$STUB_LOG'"
printf 'FIXED-THREAD: PRRT_1B\n' > "$T/fixed1b.txt"
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" run_cur ENG-1B 15 --since "$SINCE_SHA" --fixed "$T/fixed1b.txt"); RC=$?
ok "a --fixed entry resolves the newer named thread" "[ $RC = 0 ] && grep -qx PRRT_1B '$STUB_LOG.resolved'"

echo "--- 1c: a thread raised against an ancestor of the reviewed head resolves by file"
claim ENG-1C
STUB_THREADS_JSON='[{"id":"PRRT_1C","isResolved":false,"path":"bin/a.sh","line":18,"originalLine":18,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$BASE_SHA"'"}}]}}]'
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_COMPARE_FILES="bin/a.sh" run ENG-1C 16 --since "$SINCE_SHA"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "an ancestor-raised thread is resolved" "grep -qx PRRT_1C '$STUB_LOG.resolved'"

echo "--- 1d: a thread whose original commit is unknown is not resolved by file, but resolves when named"
claim ENG-1D
STUB_THREADS_JSON='[{"id":"PRRT_1D","isResolved":false,"path":"bin/a.sh","line":19,"originalLine":19,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":null}]}}]'
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_COMPARE_FILES="bin/a.sh" run ENG-1D 17 --since "$SINCE_SHA"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "an unknown-commit thread stays open" "[ ! -s '$STUB_LOG.resolved' ]"
ok "the unknown-commit reason is reported" "echo \"\$OUT\" | grep -q 'has no original commit'"
printf 'PRRT_1D\n' > "$T/fixed1d.txt"
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" run ENG-1D 17 --since "$SINCE_SHA" --fixed "$T/fixed1d.txt"); RC=$?
ok "a --fixed entry resolves the unknown-commit thread" "[ $RC = 0 ] && grep -qx PRRT_1D '$STUB_LOG.resolved'"

echo "--- 1e: a non-ASCII path touched by the fix matches"
claim ENG-1E
STUB_THREADS_JSON='[{"id":"PRRT_1E","isResolved":false,"path":"café.txt","line":3,"originalLine":3,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$SINCE_SHA"'"}}]}}]'
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_COMPARE_FILES="café.txt" run ENG-1E 18 --since "$SINCE_SHA"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "a thread on a non-ASCII changed path is resolved" "grep -qx PRRT_1E '$STUB_LOG.resolved'"

echo "--- 1e2: a filename containing an em dash is sanitized in the summary instead of aborting after resolve"
claim ENG-1E2
EMDASH_PATH="bin/a"$'\xe2\x80\x94'"b.sh"
STUB_THREADS_JSON='[{"id":"PRRT_1E2","isResolved":false,"path":"'"$EMDASH_PATH"'","line":4,"originalLine":4,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$SINCE_SHA"'"}}]}}]'
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_COMPARE_FILES="$EMDASH_PATH" run ENG-1E2 14 --since "$SINCE_SHA"); RC=$?
ok "exit 0 for an em dash filename" "[ $RC = 0 ]"
ok "the thread on the em dash path is resolved" "grep -qx PRRT_1E2 '$STUB_LOG.resolved'"
ok "the summary comment is posted with the dash rewritten to a hyphen" "[ \"\$(grep -c '^gh pr comment 14 -R acme/test-app --body-file' '$STUB_LOG')\" = 1 ] && grep -q 'bin/a-b.sh' '$SF/tmp/resolve-threads-ENG-1E2-14.md' && ! grep -q -e \$'\\xe2\\x80\\x94' -e \$'\\xe2\\x80\\x93' '$SF/tmp/resolve-threads-ENG-1E2-14.md'"
ok "the em dash summary is not left pending" "[ ! -e '$SF/state/claims/test-app/ENG-1E2/resolve-threads-14.pending.md' ]"

echo "--- 1e3: a changed filename containing a newline does not split into an untouched victim.txt path"
claim ENG-1E3
NL_PATH=$'prefix\nvictim.txt'
STUB_THREADS_JSON='[{"id":"PRRT_1E3V","isResolved":false,"path":"victim.txt","line":1,"originalLine":1,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$SINCE_SHA"'"}}]}},{"id":"PRRT_1E3N","isResolved":false,"path":"prefix\nvictim.txt","line":1,"originalLine":1,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$SINCE_SHA"'"}}]}}]'
: > "$STUB_LOG"; rm -f "$STUB_LOG.resolved" "$STUB_LOG.write" "$STUB_LOG.bad"
reset_fix_path "$NL_PATH"
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" "$SF/bin/resolve-threads.sh" ENG-1E3 15 --since "$SINCE_SHA"); RC=$?
ok "exit 0 for a newline filename" "[ $RC = 0 ]"
ok "the untouched victim.txt thread stays open" "! grep -qx PRRT_1E3V '$STUB_LOG.resolved'"
ok "the thread on the exact newline path is resolved" "grep -qx PRRT_1E3N '$STUB_LOG.resolved'"
ok "victim.txt is reported unmatched" "echo \"\$OUT\" | grep -q 'left open (unmatched: not in the changed files and not named): victim.txt'"
ok "the summary never claims the fix changed victim.txt" "! grep -q 'the fix changed \`victim.txt\`' '$SF/tmp/resolve-threads-ENG-1E3-15.md' && grep -q 'the fix changed' '$SF/tmp/resolve-threads-ENG-1E3-15.md'"

echo "--- 1f: review threads beyond the first page are read and matched"
claim ENG-1F
STUB_THREADS_PAGES_JSON='[{"pageInfo":{"hasNextPage":true,"endCursor":"CUR1"},"nodes":[{"id":"PRRT_P1","isResolved":false,"path":"bin/a.sh","line":1,"originalLine":1,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$SINCE_SHA"'"}}]}}]},{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[{"id":"PRRT_P2","isResolved":false,"path":"bin/b.sh","line":2,"originalLine":2,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$SINCE_SHA"'"}}]}}]}]'
OUT=$(STUB_THREADS_PAGES_JSON="$STUB_THREADS_PAGES_JSON" STUB_COMPARE_FILES="bin/a.sh bin/b.sh" run ENG-1F 19 --since "$SINCE_SHA"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "a first-page thread is resolved" "grep -qx PRRT_P1 '$STUB_LOG.resolved'"
ok "a second-page thread is resolved" "grep -qx PRRT_P2 '$STUB_LOG.resolved'"
ok "the second page was fetched with the cursor" "grep -q 'after:\"CUR1\"' '$STUB_LOG'"

echo "--- 1g: a failed later review-thread page exits nonzero and resolves nothing"
claim ENG-1G
OUT=$(STUB_THREADS_PAGES_JSON="$STUB_THREADS_PAGES_JSON" STUB_THREADS_PAGE2_FAIL=1 STUB_COMPARE_FILES="bin/a.sh bin/b.sh" run ENG-1G 20 --since "$SINCE_SHA" 2>&1); RC=$?
ok "exit nonzero" "[ $RC -ne 0 ]"
ok "resolves nothing when a later page fails" "[ ! -s '$STUB_LOG.resolved' ]"
ok "clear message names the review threads read" "echo \"\$OUT\" | grep -q 'cannot read the review threads'"

echo "--- 2: an unmatched thread (bot author, path the fix did not touch, not named) stays open"
claim ENG-2
STUB_THREADS_JSON='[{"id":"PRRT_2","isResolved":false,"path":"bin/other.sh","line":9,"originalLine":9,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$SINCE_SHA"'"}}]}}]'
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_COMPARE_FILES="bin/a.sh" run ENG-2 2 --since "$SINCE_SHA"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "no mutation for the unmatched thread" "[ ! -s '$STUB_LOG.resolved' ]"
ok "the summary lists it as unmatched" "echo \"\$OUT\" | grep -q unmatched"
ok "no comment is posted" "! grep -q '^gh pr comment' '$STUB_LOG'"
ok "no comment file is written" "[ ! -e '$SF/tmp/resolve-threads-ENG-2-2.md' ]"

echo "--- 3: an owner thread and a human-authored thread stay open even though their path was touched"
claim ENG-3
STUB_THREADS_JSON='[{"id":"PRRT_3","isResolved":false,"path":"bin/a.sh","line":20,"originalLine":20,"comments":{"nodes":[{"author":{"login":"owner-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$SINCE_SHA"'"}}]}},{"id":"PRRT_4","isResolved":false,"path":"bin/a.sh","line":30,"originalLine":30,"comments":{"nodes":[{"author":{"login":"alice","__typename":"User"},"originalCommit":{"oid":"'"$SINCE_SHA"'"}}]}}]'
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_COMPARE_FILES="bin/a.sh" STUB_OWNER=owner-bot run ENG-3 3 --since "$SINCE_SHA"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "no mutation for the owner thread" "! grep -qx PRRT_3 '$STUB_LOG.resolved'"
ok "no mutation for the human thread" "! grep -qx PRRT_4 '$STUB_LOG.resolved'"
ok "the owner thread's reason is reported" "echo \"\$OUT\" | grep -q 'the signed-in account own thread'"
ok "the human thread's reason is reported" "echo \"\$OUT\" | grep -q 'human-authored thread'"
ok "no comment is posted" "! grep -q '^gh pr comment' '$STUB_LOG'"

echo "--- 4: a --fixed entry matches by thread id, path:line or id for a thread with no path, with or without the FIXED-THREAD prefix"
claim ENG-4
STUB_THREADS_JSON='[{"id":"PRRT_5","isResolved":false,"path":"bin/named.sh","line":7,"originalLine":7,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$SINCE_SHA"'"}}]}},{"id":"PRRT_6","isResolved":false,"path":"bin/named2.sh","line":12,"originalLine":12,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$SINCE_SHA"'"}}]}},{"id":"PRRT_8","isResolved":false,"path":null,"line":null,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$SINCE_SHA"'"}}]}}]'
printf 'PRRT_5\nFIXED-THREAD: bin/named2.sh:12\nFIXED-THREAD: PRRT_8\n' > "$T/fixed4.txt"
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_COMPARE_FILES="bin/unrelated.sh" run ENG-4 4 --since "$SINCE_SHA" --fixed "$T/fixed4.txt"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "resolved by thread id" "grep -qx PRRT_5 '$STUB_LOG.resolved'"
ok "resolved by path:line" "grep -qx PRRT_6 '$STUB_LOG.resolved'"
ok "resolved a named thread with no path" "grep -qx PRRT_8 '$STUB_LOG.resolved'"
ok "the comment credits the maintenance worker, not the changed files" "grep -q 'named as fixed by the maintenance worker' '$SF/tmp/resolve-threads-ENG-4-4.md'"

echo "--- 5: a failed resolve call is reported and leaves the thread open"
claim ENG-5
STUB_THREADS_JSON='[{"id":"PRRT_7","isResolved":false,"path":"bin/a.sh","line":40,"originalLine":40,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$SINCE_SHA"'"}}]}}]'
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_COMPARE_FILES="bin/a.sh" STUB_RESOLVE_FAIL=1 run ENG-5 5 --since "$SINCE_SHA"); RC=$?
ok "exit nonzero" "[ $RC -ne 0 ]"
ok "the message names the failed thread" "echo \"\$OUT\" | grep -q 'failed to resolve bin/a.sh'"
ok "no comment claims it resolved" "[ ! -e '$SF/tmp/resolve-threads-ENG-5-5.md' ]"

echo "--- 5b: a failed summary comment exits nonzero, is saved as pending and is posted on the next run"
claim ENG-5B
STUB_THREADS_JSON='[{"id":"PRRT_5B","isResolved":false,"path":"bin/a.sh","line":45,"originalLine":45,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$SINCE_SHA"'"}}]}}]'
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_COMPARE_FILES="bin/a.sh" STUB_COMMENT_FAIL=1 run ENG-5B 55 --since "$SINCE_SHA" 2>&1); RC=$?
ok "exit nonzero" "[ $RC -ne 0 ]"
ok "the message names the failed comment" "echo \"\$OUT\" | grep -q 'could not post the summary comment'"
ok "the summary is saved as pending under the claim" "[ -s '$SF/state/claims/test-app/ENG-5B/resolve-threads-55.pending.md' ]"
STUB_THREADS_JSON='[{"id":"PRRT_5B","isResolved":true,"path":"bin/a.sh","line":45,"originalLine":45,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$SINCE_SHA"'"}}]}}]'
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_COMPARE_FILES="" run ENG-5B 55 --since "$SINCE_SHA" 2>&1); RC=$?
ok "rerun with no open thread posts the pending comment and exits 0" "[ $RC = 0 ] && [ \"\$(grep -c '^gh pr comment 55 -R acme/test-app --body-file' '$STUB_LOG')\" = 1 ]"
ok "rerun resolves nothing again" "[ ! -s '$STUB_LOG.resolved' ]"
ok "rerun names the pending comment in its output" "echo \"\$OUT\" | grep -q 'posted the pending summary comment'"
ok "rerun removes the pending file" "[ ! -e '$SF/state/claims/test-app/ENG-5B/resolve-threads-55.pending.md' ]"

echo "--- 5c: a gh resolve call exiting 4 (authentication required) is a real failure, never a clean unsupported skip"
claim ENG-5C
STUB_THREADS_JSON='[{"id":"PRRT_5C","isResolved":false,"path":"bin/a.sh","line":46,"originalLine":46,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$SINCE_SHA"'"}}]}}]'
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_COMPARE_FILES="bin/a.sh" STUB_RESOLVE_EXIT=4 run ENG-5C 56 --since "$SINCE_SHA" 2>&1); RC=$?
ok "exit nonzero" "[ $RC -ne 0 ]"
ok "does not log the unsupported skip line" "! echo \"\$OUT\" | grep -q 'has no route to resolve review threads'"
ok "reports the failed thread" "echo \"\$OUT\" | grep -q 'failed to resolve bin/a.sh'"
ok "the gh failure detail is reported" "echo \"\$OUT\" | grep -q 'could not resolve review thread PRRT_5C'"
ok "posts no summary comment" "! grep -q '^gh pr comment' '$STUB_LOG'"

echo "--- 6: a failed thread list read and a failed fix history read each exit nonzero and resolve nothing"
claim ENG-6
ERR=$(STUB_THREADS_FAIL=1 run ENG-6 6 --since "$SINCE_SHA" 2>&1 >/dev/null); RC=$?
ok "failed list read: exit nonzero" "[ $RC -ne 0 ]"
ok "failed list read: clear message" "echo \"\$ERR\" | grep -q 'cannot read the review threads'"
ok "failed list read: resolves nothing" "[ ! -s '$STUB_LOG.resolved' ]"
claim ENG-6B
STUB_THREADS_JSON='[{"id":"PRRT_X","isResolved":false,"path":"bin/a.sh","line":1,"originalLine":1,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$SINCE_SHA"'"}}]}}]'
ERR=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_COMPARE_FILES="bin/a.sh" run ENG-6B 60 --since 0000000000000000000000000000000000000000 2>&1 >/dev/null); RC=$?
ok "failed fix history read: exit nonzero" "[ $RC -ne 0 ]"
ok "failed fix history read: clear message" "echo \"\$ERR\" | grep -q 'cannot read the reviewed head commit'"
ok "failed fix history read: resolves nothing" "! grep -qx PRRT_X '$STUB_LOG.resolved'"
claim ENG-6C
ERR=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_COMPARE_FILES="bin/a.sh" STUB_BRANCH_TIP_FAIL=1 run ENG-6C 61 --since "$SINCE_SHA" 2>&1 >/dev/null); RC=$?
ok "failed base branch read: exit nonzero" "[ $RC -ne 0 ]"
ok "failed base branch read: clear message" "echo \"\$ERR\" | grep -q 'cannot read the head of base branch'"
ok "failed base branch read: resolves nothing" "! grep -qx PRRT_X '$STUB_LOG.resolved'"

echo "--- 7: a cr_whoami failure exits nonzero and resolves nothing"
claim ENG-7
# shellcheck disable=SC2034 # referenced by the ok/eval assertion below
ERR=$(STUB_WHOAMI_FAIL=1 run ENG-7 7 --since "$SINCE_SHA" 2>&1 >/dev/null); RC=$?
ok "exit nonzero" "[ $RC -ne 0 ]"
ok "clear message" "echo \"\$ERR\" | grep -q 'cannot read the signed-in account'"
ok "resolves nothing" "[ ! -s '$STUB_LOG.resolved' ]"

echo "--- 8: every thread already resolved is a no-op (idempotent rerun)"
claim ENG-8
STUB_THREADS_JSON='[{"id":"PRRT_9","isResolved":true,"path":"bin/a.sh","line":1,"originalLine":1,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$SINCE_SHA"'"}}]}}]'
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_COMPARE_FILES="bin/a.sh" run ENG-8 8 --since "$SINCE_SHA"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "no mutation" "[ ! -s '$STUB_LOG.resolved' ]"
ok "no comment" "! grep -q '^gh pr comment' '$STUB_LOG'"
ok "reports zero resolved" "echo \"\$OUT\" | grep -q 'resolved 0 thread'"

echo "--- 9: nothing resolved posts no comment (same evidence as 2, 3 and 8 above)"
ok "test 2 posted no comment file" "[ ! -e '$SF/tmp/resolve-threads-ENG-2-2.md' ]"
ok "test 3 posted no comment file" "[ ! -e '$SF/tmp/resolve-threads-ENG-3-3.md' ]"
ok "test 8 posted no comment file" "[ ! -e '$SF/tmp/resolve-threads-ENG-8-8.md' ]"

echo "--- 10: a --fixed entry matching no open thread is reported as unmatched and does not fail the run"
claim ENG-10
STUB_THREADS_JSON='[{"id":"PRRT_10","isResolved":false,"path":"bin/a.sh","line":5,"originalLine":5,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$SINCE_SHA"'"}}]}}]'
printf 'bin/doesnotexist.sh:99\n' > "$T/fixed10.txt"
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_COMPARE_FILES="bin/a.sh" run ENG-10 10 --since "$SINCE_SHA" --fixed "$T/fixed10.txt"); RC=$?
ok "exit 0: a stray --fixed entry is not a failure" "[ $RC = 0 ]"
ok "the stray entry is reported" "echo \"\$OUT\" | grep -q 'matched no open thread: bin/doesnotexist.sh:99'"
ok "the real matched thread still resolved" "grep -qx PRRT_10 '$STUB_LOG.resolved'"

echo "--- 13: a merged base does not count its main-changed file as changed by the fix"
claim ENG-13
git -C "$T/co" checkout -q main
mkdir -p "$T/co/bin"
printf 'base update\n' > "$T/co/bin/main-only.sh"
git -C "$T/co" add -A
git -C "$T/co" commit -q -m "base moves ahead"
BASE2_SHA=$(git -C "$T/co" rev-parse HEAD)
git -C "$T/co" checkout -q -B work "$SINCE_SHA"
git -C "$T/co" merge -q --no-ff -m "merge base into branch" main
MERGED_SHA=$(git -C "$T/co" rev-parse HEAD)
STUB_BASE_TIP=$BASE2_SHA
STUB_HEAD=$MERGED_SHA
export STUB_BASE_TIP STUB_HEAD
STUB_THREADS_JSON='[{"id":"PRRT_13A","isResolved":false,"path":"bin/main-only.sh","line":3,"originalLine":3,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$SINCE_SHA"'"}}]}}]'
: > "$STUB_LOG"; rm -f "$STUB_LOG.resolved" "$STUB_LOG.write" "$STUB_LOG.bad"
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_COMPARE_FILES="bin/main-only.sh" "$SF/bin/resolve-threads.sh" ENG-13 13 --since "$SINCE_SHA"); RC=$?
ok "base merge alone: exit 0" "[ $RC = 0 ]"
ok "base merge alone: thread on the main-changed file stays open" "[ ! -s '$STUB_LOG.resolved' ]"
ok "base merge alone: reported unmatched" "echo \"\$OUT\" | grep -q unmatched"
ok "base merge alone: posts no comment" "! grep -q '^gh pr comment' '$STUB_LOG'"
printf 'fix\n' > "$T/co/bin/fix-only.sh"
git -C "$T/co" add -A
git -C "$T/co" commit -q -m "fix after base merge"
STUB_HEAD=$(git -C "$T/co" rev-parse HEAD)
export STUB_HEAD
STUB_THREADS_JSON='[{"id":"PRRT_13A","isResolved":false,"path":"bin/main-only.sh","line":3,"originalLine":3,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$SINCE_SHA"'"}}]}},{"id":"PRRT_13B","isResolved":false,"path":"bin/fix-only.sh","line":1,"originalLine":1,"comments":{"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"originalCommit":{"oid":"'"$SINCE_SHA"'"}}]}}]'
: > "$STUB_LOG"; rm -f "$STUB_LOG.resolved" "$STUB_LOG.write" "$STUB_LOG.bad"
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_COMPARE_FILES="bin/main-only.sh" "$SF/bin/resolve-threads.sh" ENG-13 13 --since "$SINCE_SHA"); RC=$?
ok "fix after base merge: exit 0" "[ $RC = 0 ]"
ok "fix after base merge: thread on the fix file is resolved" "grep -qx PRRT_13B '$STUB_LOG.resolved'"
ok "fix after base merge: thread on the main-changed file stays open" "! grep -qx PRRT_13A '$STUB_LOG.resolved'"
ok "fix after base merge: summary lists PRRT_13A unmatched" "echo \"\$OUT\" | grep -q 'unmatched' && echo \"\$OUT\" | grep -q 'bin/main-only.sh'"
git -C "$T/co" checkout -q main
git -C "$T/co" reset -q --hard "$BASE_SHA"
git -C "$T/co" checkout -q work

echo "--- 12: usage errors exit 2"
rc=0; "$SF/bin/resolve-threads.sh" ENG-12 >/dev/null 2>&1 || rc=$?
ok "missing PR: exit 2" "[ $rc = 2 ]"
rc=0; "$SF/bin/resolve-threads.sh" ENG-12 abc >/dev/null 2>&1 || rc=$?
ok "non-numeric PR: exit 2" "[ $rc = 2 ]"
rc=0; "$SF/bin/resolve-threads.sh" ENG-12 12 --fixed "$T/does-not-exist.txt" >/dev/null 2>&1 || rc=$?
ok "unreadable --fixed file: exit 2" "[ $rc = 2 ]"

echo "=== GitLab ==="
T2=$(mktemp -d "${TMPDIR:-/tmp}/ofs-resolve-threads-gl.XXXXXX") || exit 2
T2=$(cd "$T2" && pwd); trap 'rm -rf "$T" "$T2"' EXIT
mkdir -p "$T2/home" "$T2/stub" "$T2/co"

cat > "$T2/stub/glab" <<'EOS'
#!/bin/bash
echo "glab $*" >> "$STUB_LOG"
echo "A new release of glab is available: 1.135.0" >&2
case " $* " in *" --jq "*) echo "unknown flag: --jq." >&2; exit 1;; esac
case " $* " in *" --paginate "*)
  case " $* " in *" --output ndjson "*) ;; *) echo "stub glab: --paginate without --output ndjson is unsafe" >&2; exit 1;; esac ;;
esac
METHOD=""; INPUTFILE=""; prevarg=""
for a in "$@"; do
  case "$prevarg" in -X) METHOD="$a";; --input) INPUTFILE="$a";; esac
  prevarg="$a"
done
if [ -n "$INPUTFILE" ] && [ -f "$INPUTFILE" ]; then cat "$INPUTFILE" >> "$STUB_LOG.body"; echo >> "$STUB_LOG.body"; fi
if [ "$1" = api ] && [ -n "$METHOD" ]; then
  case "$2 $METHOD" in
    "projects/acme%2Fwidgets/merge_requests/20/discussions/"*" PUT")
      id="${2##*/}"
      [ "$STUB_RESOLVE_404" = 1 ] && { echo "404 Not Found" >&2; exit 1; }
      [ "$STUB_RESOLVE_405" = 1 ] && { echo "405 Method Not Allowed" >&2; exit 1; }
      [ -n "$STUB_UNSUPPORTED_ID" ] && [ "$id" = "$STUB_UNSUPPORTED_ID" ] && { echo "405 Method Not Allowed" >&2; exit 1; }
      [ -n "$STUB_NOTFOUND_ID" ] && [ "$id" = "$STUB_NOTFOUND_ID" ] && { echo "404 Not Found" >&2; exit 1; }
      [ "$STUB_RESOLVE_FAIL" = 1 ] && { echo "stub resolve failure" >&2; exit 1; }
      echo "$id" >> "$STUB_LOG.resolved"
      echo '{"notes":[{"resolved":true}]}'; exit 0;;
    "projects/acme%2Fwidgets/merge_requests/20/notes POST")
      echo "WRITE-CALLED" >> "$STUB_LOG.write"; echo '{"id":1}'; exit 0;;
  esac
fi
case "$*" in
  "api user --hostname gitlab.example.com")
    echo '{"username":"'"${STUB_OWNER:-owner}"'"}'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/20 --hostname gitlab.example.com")
    echo '{"iid":20,"sha":"'"${STUB_HEAD:-abc123abc123abc123abc123abc123abc123abc1}"'"}'; exit 0;;
  "api projects/acme%2Fwidgets/repository/branches/main --hostname gitlab.example.com")
    [ "$STUB_BRANCH_TIP_FAIL" = 1 ] && { echo "stub branch tip failure" >&2; exit 1; }
    echo '{"name":"main","commit":{"id":"'"${STUB_BASE_TIP:-def456def456def456def456def456def456def4}"'"}}'; exit 0;;
  "api projects/acme%2Fwidgets/merge_requests/20/discussions?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    [ -n "$STUB_DISC_NDJSON" ] && { printf '%s\n' "$STUB_DISC_NDJSON"; exit 0; }
    printf '%s' "${STUB_DISC_JSON:-[]}" | sed "s/@HEAD@/${STUB_HEAD:-}/g" | jq -c '.[]'; exit 0;;
  "api users/"*)
    [ "$STUB_USER_FAIL" = 1 ] && { echo "stub user lookup failure" >&2; exit 1; }
    uid="${2##*/}"
    case "$uid" in
      201) echo '{"id":201,"username":"factory-bot","bot":true}';;
      202) echo '{"id":202,"username":"alice-bot","bot":false}';;
      203) echo '{"id":203,"username":"factory-bot","bot":false}';;
      *) echo '{"id":'"$uid"',"username":"someone","bot":false}';;
    esac; exit 0;;
  "api projects/acme%2Fwidgets/repository/compare?from=deadbeef&to=${STUB_HEAD:-abc123abc123abc123abc123abc123abc123abc1} --hostname gitlab.example.com")
    echo '{"diffs":'"${STUB_COMPARE_DIFFS_JSON:-[]}"',"compare_timeout":false}'; exit 0;;
esac
echo "UNEXPECTED glab $*" >> "$STUB_LOG.bad"; exit 99
EOS
cat > "$T2/stub/gh" <<'EOS'
#!/bin/bash
echo "UNEXPECTED gh $*" >> "$STUB_LOG.bad"; exit 99
EOS
cat > "$T2/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$T2/stub/"*
export STUB_LOG="$T2/calls" GH_TRY_FAST=1
export HOME="$T2/home" PATH="$T2/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
git init -q -b main "$T2/co"
env PROJECT_NAME="Widgets" GITHUB_REPO=acme/widgets TEAM=ENG LINEAR_WORKSPACE=w CHECKOUT_PATH="$T2/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null >/dev/null 2>&1
SF2="$HOME/.orca/software-factory"
jq '.enabled=true | .repositories["Widgets"] |= (del(.github) + {forge:"gitlab",host:"gitlab.example.com",project:"acme/widgets"})' "$SF2/intake-policy.json" > "$T2/p" && mv "$T2/p" "$SF2/intake-policy.json"
claim2() { mkdir -p "$SF2/state/claims/widgets/$1"; echo '{"issue":"'"$1"'","stage":"fix"}' > "$SF2/state/claims/widgets/$1/state.json"; }

git -C "$T2/co" config user.email test@example.com
git -C "$T2/co" config user.name test
git -C "$T2/co" commit -q --allow-empty -m base
BASE2_REPO_SHA=$(git -C "$T2/co" rev-parse HEAD)
git -C "$T2/co" checkout -q -b work
git -C "$T2/co" commit -q --allow-empty -m "initial merge request commit"
SINCE2_SHA=$(git -C "$T2/co" rev-parse HEAD)
git -C "$T2/co" checkout -q main
files_commit2() {
  local f
  for f in $1; do
    mkdir -p "$T2/co/$(dirname "$f")"
    printf 'change\n' >> "$T2/co/$f"
  done
  git -C "$T2/co" add -A
  git -C "$T2/co" commit -q --allow-empty -m fix
}
run2() {
  git -C "$T2/co" checkout -q -B work "$SINCE2_SHA"
  files_commit2 "${STUB_FIX_FILES:-bin/a.sh}"
  STUB_HEAD=$(git -C "$T2/co" rev-parse HEAD)
  STUB_BASE_TIP=$BASE2_REPO_SHA
  export STUB_HEAD STUB_BASE_TIP
  : > "$STUB_LOG"; rm -f "$STUB_LOG.resolved" "$STUB_LOG.write" "$STUB_LOG.bad"
  "$SF2/bin/resolve-threads.sh" "$@"
}

echo "--- 11a: GitLab, a matched thread is resolved through the discussions resolve route"
claim2 ENG-20
STUB_DISC_JSON='[{"id":"d1","notes":[{"resolvable":true,"resolved":false,"author":{"id":201,"username":"factory-bot"},"position":{"new_path":"bin/a.sh","new_line":5,"head_sha":"'"$SINCE2_SHA"'"}}]}]'
OUT=$(STUB_DISC_JSON="$STUB_DISC_JSON" run2 ENG-20 20 --since "$SINCE2_SHA"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "resolved through PUT .../discussions/d1" "grep -qx d1 '$STUB_LOG.resolved'"
ok "one note posted" "grep -q 'merge_requests/20/notes -X POST' '$STUB_LOG'"

echo "--- 11b: GitLab, an instance answering 405 Method Not Allowed on the resolve route logs the skip line, resolves nothing and exits 0"
claim2 ENG-21
OUT=$(STUB_DISC_JSON="$STUB_DISC_JSON" STUB_RESOLVE_405=1 run2 ENG-21 20 --since "$SINCE2_SHA"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "resolves nothing" "[ ! -s '$STUB_LOG.resolved' ]"
ok "logs the skip line naming the forge" "echo \"\$OUT\" | grep -q 'gitlab has no route to resolve review threads'"
ok "logs the matched thread left open" "echo \"\$OUT\" | grep -q 'bin/a.sh'"
ok "posts no comment" "! grep -q '/notes -X POST' '$STUB_LOG'"

echo "--- 11c: GitLab, a 404 Not Found on the resolve route is a real failure and never a clean skip"
claim2 ENG-22
OUT=$(STUB_DISC_JSON="$STUB_DISC_JSON" STUB_RESOLVE_404=1 run2 ENG-22 20 --since "$SINCE2_SHA" 2>&1); RC=$?
ok "exit nonzero" "[ $RC -ne 0 ]"
ok "resolves nothing" "[ ! -s '$STUB_LOG.resolved' ]"
ok "does not log the unsupported skip line" "! echo \"\$OUT\" | grep -q 'has no route to resolve review threads'"
ok "reports the failed thread" "echo \"\$OUT\" | grep -q 'failed to resolve bin/a.sh'"
ok "posts no comment" "! grep -q '/notes -X POST' '$STUB_LOG'"

echo "--- 11d: GitLab, a 405 after some threads were resolved still posts the summary comment for what it resolved"
claim2 ENG-23
STUB_DISC_JSON='[{"id":"d1","notes":[{"resolvable":true,"resolved":false,"author":{"id":201,"username":"factory-bot"},"position":{"new_path":"bin/a.sh","new_line":5,"head_sha":"'"$SINCE2_SHA"'"}}]},{"id":"d2","notes":[{"resolvable":true,"resolved":false,"author":{"id":201,"username":"factory-bot"},"position":{"new_path":"bin/b.sh","new_line":9,"head_sha":"'"$SINCE2_SHA"'"}}]}]'
# shellcheck disable=SC2034 # referenced by the ok/eval assertion below
OUT=$(STUB_DISC_JSON="$STUB_DISC_JSON" STUB_FIX_FILES="bin/a.sh bin/b.sh" STUB_UNSUPPORTED_ID=d2 run2 ENG-23 20 --since "$SINCE2_SHA"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "the first discussion is resolved, the second is not" "grep -qx d1 '$STUB_LOG.resolved' && ! grep -qx d2 '$STUB_LOG.resolved'"
ok "one summary comment is posted" "[ \"\$(grep -c 'merge_requests/20/notes -X POST' '$STUB_LOG')\" = 1 ]"
ok "the comment lists the resolved and left-open files" "grep -q 'bin/a.sh' '$SF2/tmp/resolve-threads-ENG-23-20.md' && grep -q 'bin/b.sh' '$SF2/tmp/resolve-threads-ENG-23-20.md'"
ok "logs the skip line" "echo \"\$OUT\" | grep -q 'gitlab has no route to resolve review threads'"

echo "--- 11e: GitLab, a 404 after some threads were resolved still posts the summary for the resolved thread and exits nonzero"
claim2 ENG-24
# shellcheck disable=SC2034 # referenced by the ok/eval assertion below
OUT=$(STUB_DISC_JSON="$STUB_DISC_JSON" STUB_FIX_FILES="bin/a.sh bin/b.sh" STUB_NOTFOUND_ID=d2 run2 ENG-24 20 --since "$SINCE2_SHA" 2>&1); RC=$?
ok "exit nonzero" "[ $RC -ne 0 ]"
ok "the first discussion is resolved, the second is not" "grep -qx d1 '$STUB_LOG.resolved' && ! grep -qx d2 '$STUB_LOG.resolved'"
ok "one summary comment is posted" "[ \"\$(grep -c 'merge_requests/20/notes -X POST' '$STUB_LOG')\" = 1 ]"
ok "the comment lists the resolved and failed files" "grep -q 'bin/a.sh' '$SF2/tmp/resolve-threads-ENG-24-20.md' && grep -q 'bin/b.sh' '$SF2/tmp/resolve-threads-ENG-24-20.md'"
ok "does not log the unsupported skip line" "! echo \"\$OUT\" | grep -q 'has no route to resolve review threads'"

echo "--- 11f: GitLab, a human named like alice-bot is not a bot and their thread stays open"
claim2 ENG-25
STUB_DISC_JSON='[{"id":"d1","notes":[{"resolvable":true,"resolved":false,"author":{"id":202,"username":"alice-bot"},"position":{"new_path":"bin/a.sh","new_line":5,"head_sha":"'"$SINCE2_SHA"'"}}]}]'
OUT=$(STUB_DISC_JSON="$STUB_DISC_JSON" run2 ENG-25 20 --since "$SINCE2_SHA"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "resolves nothing for alice-bot" "[ ! -s '$STUB_LOG.resolved' ]"
ok "reports the human-authored reason" "echo \"\$OUT\" | grep -q 'human-authored thread'"

echo "--- 11g: GitLab, a username suffix does not override a false bot field"
claim2 ENG-26
STUB_DISC_JSON='[{"id":"d1","notes":[{"resolvable":true,"resolved":false,"author":{"id":203,"username":"factory-bot"},"position":{"new_path":"bin/a.sh","new_line":5,"head_sha":"'"$SINCE2_SHA"'"}}]}]'
OUT=$(STUB_DISC_JSON="$STUB_DISC_JSON" run2 ENG-26 20 --since "$SINCE2_SHA"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "resolves nothing when the Users API says bot is false" "[ ! -s '$STUB_LOG.resolved' ]"
ok "the thread is reported as not a bot" "echo \"\$OUT\" | grep -q 'human-authored thread'"

echo "--- 11h: GitLab, an unconfirmed bot identity leaves the thread open"
claim2 ENG-27
STUB_DISC_JSON='[{"id":"d1","notes":[{"resolvable":true,"resolved":false,"author":{"id":201,"username":"factory-bot"},"position":{"new_path":"bin/a.sh","new_line":5,"head_sha":"'"$SINCE2_SHA"'"}}]}]'
OUT=$(STUB_DISC_JSON="$STUB_DISC_JSON" STUB_USER_FAIL=1 run2 ENG-27 20 --since "$SINCE2_SHA"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "resolves nothing when the user lookup fails" "[ ! -s '$STUB_LOG.resolved' ]"
ok "the unconfirmed thread is reported as not a bot" "echo \"\$OUT\" | grep -q 'human-authored thread'"

echo "--- 11i: GitLab, a discussion raised on the fix head is not resolved by file, but resolves when named"
claim2 ENG-28
STUB_DISC_JSON='[{"id":"d1","notes":[{"resolvable":true,"resolved":false,"author":{"id":201,"username":"factory-bot"},"position":{"new_path":"bin/a.sh","new_line":5,"head_sha":"@HEAD@"}}]}]'
OUT=$(STUB_DISC_JSON="$STUB_DISC_JSON" run2 ENG-28 20 --since "$SINCE2_SHA"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "resolves nothing for the newer discussion" "[ ! -s '$STUB_LOG.resolved' ]"
ok "reports the raised-after-reviewed-head reason" "echo \"\$OUT\" | grep -q 'raised after the reviewed head'"
printf 'FIXED-THREAD: d1\n' > "$T2/fixed-28.txt"
# shellcheck disable=SC2034 # referenced by the ok/eval assertion below
OUT=$(STUB_DISC_JSON="$STUB_DISC_JSON" run2 ENG-28 20 --since "$SINCE2_SHA" --fixed "$T2/fixed-28.txt"); RC=$?
ok "a --fixed entry resolves the newer GitLab discussion" "[ $RC = 0 ] && grep -qx d1 '$STUB_LOG.resolved'"

echo "--- 11j: GitLab, a malformed discussions payload reports the author read failure, not a later parse error"
claim2 ENG-29
# shellcheck disable=SC2034 # referenced by the ok/eval assertion below
OUT=$(STUB_DISC_NDJSON='5' run2 ENG-29 20 --since "$SINCE2_SHA" 2>&1); RC=$?
ok "a non-array discussions payload fails instead of hiding the jq error behind tr" "[ $RC -ne 0 ]"
ok "the failure names the discussion author read" "echo \"\$OUT\" | grep -q 'could not read the discussion authors'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
