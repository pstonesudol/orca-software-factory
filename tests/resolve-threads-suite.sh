#!/bin/bash
# tests/resolve-threads-suite.sh [REPO_DIR]
# Tests for bin/resolve-threads.sh: a line of the --fixed file without the FIXED-THREAD: prefix is ignored outright
# even when it is prose that equals a real id or names a path, a thread named by id is resolved, two open threads on
# the same path with only one named leaves the other open, an entry not shaped like a thread id (a bare path, or a
# path:line, dropped as a name because a line number drifts after a fix and could resolve the wrong thread once lines
# moved) is refused while the run's other named threads still resolve, the reviewer's own case of threads moving from
# lines 20/30 to 10/20, an unnamed thread stays open and is listed, an owner thread and a human-authored thread stay
# open even when named, a person's reply keeps a named thread open, a factory reply ending "Authored by AI" (with or
# without a trailing newline) does not block it, a thread whose replies could not all be read stays open even when
# named, GitHub review-thread pagination (both pages read and a failed later page resolving nothing), a reply well
# above 128 KiB read through a temp file end to end instead of as a command-line argument, a failed resolve call
# reported, a GitHub resolve call exiting 4 (authentication required) failing instead of being reported as
# unsupported and skipped, a failed thread list read and a cr_whoami failure each resolving nothing, an idempotent
# rerun (already resolved), no comment when nothing was resolved, a failed summary comment saved and posted on the
# next run, an em dash in a path rewritten in the summary, usage errors, GitLab resolve, a path:line refused there
# too (confirming the id-only shape on both forges), its 405 skip, a 404 failure and a 405 after a partial resolve,
# GitLab bot classification from the Users API (an alice-bot human, a false bot field and a failed lookup), a
# malformed GitLab discussions payload, and a GitLab person's reply and factory "Authored by AI" reply. The GitHub
# fixtures build the raw GraphQL comments.nodes shape (first comment plus replies, each {author:{login,__typename},
# body}) so the real forge-github.sh transform (authorIsBot, repliesOk, replies) is exercised, not bypassed; the
# large-reply fixture is built without the usual comment_node/gh_thread helpers (both use --arg/--argjson, which
# would reproduce the very bug under test inside the fixture itself) so the oversized body only ever reaches jq
# through --rawfile or a stdin pipe. Fake HOME, stub gh, glab and orca in a temp folder deleted at the end; never
# touches a real gh, glab, orca or the network.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

# json_array OBJ... -> a JSON array of the given single-object JSON arguments (empty args gives [])
json_array() { local j; { for j in "$@"; do printf '%s\n' "$j"; done; } | jq -s -c '.'; }
# fixed_file NAME... -> path to a temp file with one FIXED-THREAD line per name
fixed_file() { local f n; f=$(mktemp "$T/fixed.XXXXXX"); for n in "$@"; do printf 'FIXED-THREAD: %s\n' "$n" >> "$f"; done; printf '%s' "$f"; }
# comment_node LOGIN BOT_BOOL BODY -> one GraphQL review-thread comment node
comment_node() { jq -cn --arg login "$1" --argjson bot "$2" --arg body "$3" '{author:{login:$login, __typename:(if $bot then "Bot" else "User" end)}, body:$body}'; }
# gh_thread ID PATH_JSON LINE_JSON RESOLVED_BOOL HASNEXTPAGE_BOOL COMMENT_NODES_JSON -> one raw review-thread node
gh_thread() {
  jq -cn --arg id "$1" --argjson path "$2" --argjson line "$3" --argjson resolved "$4" --argjson hasNext "$5" --argjson nodes "$6" \
    '{id:$id, isResolved:$resolved, path:$path, line:$line, comments:{pageInfo:{hasNextPage:$hasNext}, nodes:$nodes}}'
}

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
    # A real gh graphql call parses the document before any network request, and a brace mismatch anywhere in the
    # query (first page or a later page with an after cursor) fails with an RCURLY parse error, never a response.
    OPENCOUNT=$(printf '%s' "$QUERY" | tr -cd '{' | wc -c); CLOSECOUNT=$(printf '%s' "$QUERY" | tr -cd '}' | wc -c)
    [ "$OPENCOUNT" -eq "$CLOSECOUNT" ] || { echo 'gh: Expected one of SCHEMA, SCALAR, TYPE, ENUM, INPUT, UNION, INTERFACE, actual: RCURLY ("}")' >&2; exit 1; }
    if [ -n "$STUB_THREADS_PAGES_JSON" ]; then
      IDX=0
      case "$QUERY" in *'after:"CUR1"'*) IDX=1;; esac
      if [ "$IDX" = 1 ] && [ "$STUB_THREADS_PAGE2_FAIL" = 1 ]; then echo "stub page 2 failure" >&2; exit 1; fi
      PAGE=$(printf '%s' "$STUB_THREADS_PAGES_JSON" | jq -c ".[$IDX]")
      RAW='{"data":{"repository":{"pullRequest":{"reviewThreads":'"$PAGE"'}}}}'
    else
      # STUB_THREADS_FILE (a path, read here, never exported as the content itself) lets a test feed nodes far
      # larger than this shell could safely hold as an exported environment variable for the whole run() command:
      # a value that size inherited into the environment of every child process a test harness line like
      # "VAR=... run ..." spawns, including a plain "rm", would itself hit the OS's own argument-list-too-long limit.
      if [ -n "$STUB_THREADS_FILE" ]; then NODES=$(cat "$STUB_THREADS_FILE"); else NODES="${STUB_THREADS_JSON:-[]}"; fi
      RAW='{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":'"$NODES"'}}}}}'
    fi
    if [ -n "$JQEXPR" ]; then echo "$RAW" | jq -c "$JQEXPR"; else echo "$RAW"; fi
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

run() {
  : > "$STUB_LOG"; rm -f "$STUB_LOG.resolved" "$STUB_LOG.write" "$STUB_LOG.bad"
  "$SF/bin/resolve-threads.sh" "$@"
}
BOTFIRST=$(comment_node factory-bot true "")

echo "--- 1: a thread named by id is resolved (bot-authored, no replies)"
claim ENG-1
T1=$(gh_thread PRRT_1 '"bin/a.sh"' 5 false false "$(json_array "$BOTFIRST")")
STUB_THREADS_JSON=$(json_array "$T1")
F=$(fixed_file PRRT_1)
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" run ENG-1 1 --fixed "$F"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "resolveReviewThread mutation ran for PRRT_1" "grep -qx PRRT_1 '$STUB_LOG.resolved'"
ok "one gh pr comment with the body file" "[ \"\$(grep -c '^gh pr comment 1 -R acme/test-app --body-file' '$STUB_LOG')\" = 1 ]"
ok "the comment credits the maintenance worker" "grep -q 'bin/a.sh' '$SF/tmp/resolve-threads-ENG-1-1.md' && grep -q 'named as fixed by the maintenance worker' '$SF/tmp/resolve-threads-ENG-1-1.md' && grep -q 'Authored by AI' '$SF/tmp/resolve-threads-ENG-1-1.md'"
ok "the summary comment is not left pending" "[ ! -e '$SF/state/claims/test-app/ENG-1/resolve-threads-1.pending.md' ]"

echo "--- 2: a line of the --fixed file without the FIXED-THREAD: prefix is ignored outright, even prose that equals a real id or names a path"
claim ENG-2
T2=$(gh_thread PRRT_2 '"bin/named.sh"' 7 false false "$(json_array "$BOTFIRST")")
STUB_THREADS_JSON=$(json_array "$T2")
F=$(mktemp "$T/fixed.XXXXXX")
{
  echo "PRRT_2"
  echo "see bin/named.sh for the fix"
  echo "FIXED-THREAD: PRRT_2"
} > "$F"
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" run ENG-2 2 --fixed "$F"); RC=$?
ok "exit 0: the prose lines are never read as names, only the prefixed one resolves" "[ $RC = 0 ]"
ok "only the FIXED-THREAD: line resolved the thread" "grep -qx PRRT_2 '$STUB_LOG.resolved' && [ \"\$(wc -l < '$STUB_LOG.resolved')\" -eq 1 ]"
ok "the bare id line (no prefix) is not reported as refused or unmatched" "! echo \"\$OUT\" | grep -q 'refused' && ! echo \"\$OUT\" | grep -q 'matched no open thread'"

echo "--- 3: two open threads on the same path, only one named, leaves the other open"
claim ENG-3
T3A=$(gh_thread PRRT_3A '"bin/dup.sh"' 10 false false "$(json_array "$BOTFIRST")")
T3B=$(gh_thread PRRT_3B '"bin/dup.sh"' 20 false false "$(json_array "$BOTFIRST")")
STUB_THREADS_JSON=$(json_array "$T3A" "$T3B")
F=$(fixed_file PRRT_3A)
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" run ENG-3 3 --fixed "$F"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "the named thread on the shared path is resolved" "grep -qx PRRT_3A '$STUB_LOG.resolved'"
ok "the other thread on the same path stays open" "! grep -qx PRRT_3B '$STUB_LOG.resolved'"
ok "the unnamed thread is reported as not named" "echo \"\$OUT\" | grep -q 'not named as fixed, left open'"

echo "--- 4: a bare path named after FIXED-THREAD: is refused (not shaped like an id), while the run's other named thread still resolves"
claim ENG-4
T4=$(gh_thread PRRT_4 '"bin/b.sh"' 3 false false "$(json_array "$BOTFIRST")")
STUB_THREADS_JSON=$(json_array "$T4")
F=$(fixed_file "bin/b.sh" PRRT_4)
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" run ENG-4 4 --fixed "$F" 2>&1); RC=$?
ok "exit nonzero" "[ $RC -ne 0 ]"
ok "the bare path is refused as not id-shaped and reported" "echo \"\$OUT\" | grep -q 'refused (not shaped like a thread id, name the id only): bin/b.sh' && ! grep -qx bin/b.sh '$STUB_LOG.resolved'"
ok "the other named thread still resolves" "grep -qx PRRT_4 '$STUB_LOG.resolved'"

echo "--- 5: path:line was dropped as a name; naming one is refused as not shaped like an id, even though it matches an open thread exactly"
claim ENG-5
T5=$(gh_thread PRRT_5 '"bin/c.sh"' 1 false false "$(json_array "$BOTFIRST")")
STUB_THREADS_JSON=$(json_array "$T5")
F=$(fixed_file "bin/c.sh:1")
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" run ENG-5 5 --fixed "$F" 2>&1); RC=$?
ok "exit nonzero" "[ $RC -ne 0 ]"
ok "reported as refused, not resolved" "echo \"\$OUT\" | grep -q 'refused (not shaped like a thread id, name the id only): bin/c.sh:1'"
ok "resolves nothing" "[ ! -s '$STUB_LOG.resolved' ]"

echo "--- 6: the reviewer's case: a fix moved thread lines from 20/30 to 10/20; a stale path:line is refused outright instead of silently resolving the thread now sitting at the old line number"
claim ENG-6
TM1=$(gh_thread PRRT_M1 '"bin/x.sh"' 10 false false "$(json_array "$BOTFIRST")")
TM2=$(gh_thread PRRT_M2 '"bin/x.sh"' 20 false false "$(json_array "$BOTFIRST")")
STUB_THREADS_JSON=$(json_array "$TM1" "$TM2")
F=$(fixed_file "bin/x.sh:20")
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" run ENG-6 6 --fixed "$F" 2>&1); RC=$?
ok "exit nonzero" "[ $RC -ne 0 ]"
ok "the stale path:line is refused instead of matching the thread that moved onto that line" "echo \"\$OUT\" | grep -q 'refused (not shaped like a thread id, name the id only): bin/x.sh:20'"
ok "neither thread is touched" "! grep -qx PRRT_M1 '$STUB_LOG.resolved' && ! grep -qx PRRT_M2 '$STUB_LOG.resolved'"

echo "--- 7: a thread not named at all stays open and is listed"
claim ENG-7
T7=$(gh_thread PRRT_7 '"bin/d.sh"' 2 false false "$(json_array "$BOTFIRST")")
STUB_THREADS_JSON=$(json_array "$T7")
F=$(fixed_file)
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" run ENG-7 7 --fixed "$F"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "no mutation for the unnamed thread" "[ ! -s '$STUB_LOG.resolved' ]"
ok "it is listed left open" "echo \"\$OUT\" | grep -q 'left open (not named as fixed, left open): bin/d.sh'"
ok "no comment is posted" "! grep -q '^gh pr comment' '$STUB_LOG'"

echo "--- 8: an owner thread and a human-authored thread stay open even when named"
claim ENG-8
T8A=$(gh_thread PRRT_8A '"bin/a.sh"' 20 false false "$(json_array "$(comment_node owner-bot true "")")")
T8B=$(gh_thread PRRT_8B '"bin/a.sh"' 30 false false "$(json_array "$(comment_node alice false "")")")
STUB_THREADS_JSON=$(json_array "$T8A" "$T8B")
F=$(fixed_file PRRT_8A PRRT_8B)
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_OWNER=owner-bot run ENG-8 8 --fixed "$F"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "no mutation for the owner thread" "! grep -qx PRRT_8A '$STUB_LOG.resolved'"
ok "no mutation for the human thread" "! grep -qx PRRT_8B '$STUB_LOG.resolved'"
ok "the owner thread's reason is reported" "echo \"\$OUT\" | grep -q 'the signed-in account own thread'"
ok "the human thread's reason is reported" "echo \"\$OUT\" | grep -q 'human-authored thread'"
ok "no comment is posted" "! grep -q '^gh pr comment' '$STUB_LOG'"

echo "--- 9: a person's reply keeps a named thread open"
claim ENG-9
NODES9=$(json_array "$BOTFIRST" "$(comment_node alice false "this still looks wrong")")
T9=$(gh_thread PRRT_9 '"bin/a.sh"' 40 false false "$NODES9")
STUB_THREADS_JSON=$(json_array "$T9")
F=$(fixed_file PRRT_9)
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" run ENG-9 9 --fixed "$F"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "no mutation when a person replied" "! grep -qx PRRT_9 '$STUB_LOG.resolved'"
ok "the person-reply reason is reported" "echo \"\$OUT\" | grep -q 'a person replied to this thread'"

echo "--- 10: a factory reply ending 'Authored by AI' does not block resolution"
claim ENG-10
NODES10=$(json_array "$BOTFIRST" "$(comment_node owner-bot false "fixed in a later commit. Authored by AI")")
T10=$(gh_thread PRRT_10 '"bin/a.sh"' 41 false false "$NODES10")
STUB_THREADS_JSON=$(json_array "$T10")
F=$(fixed_file PRRT_10)
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" run ENG-10 10 --fixed "$F"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "resolved despite the non-bot reply, since it ends Authored by AI" "grep -qx PRRT_10 '$STUB_LOG.resolved'"

echo "--- 10b: a factory reply ending 'Authored by AI' followed by a trailing newline still does not block resolution"
claim ENG-10B
NODES10B=$(json_array "$BOTFIRST" "$(comment_node owner-bot false $'fixed in a later commit. Authored by AI\n')")
T10B=$(gh_thread PRRT_10B '"bin/a.sh"' 41 false false "$NODES10B")
STUB_THREADS_JSON=$(json_array "$T10B")
F=$(fixed_file PRRT_10B)
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" run ENG-10B 10 --fixed "$F"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "resolved despite the trailing newline after Authored by AI" "grep -qx PRRT_10B '$STUB_LOG.resolved'"

echo "--- 11: a thread whose replies could not all be read (more pages than were fetched) stays open even when named"
claim ENG-11
T11=$(gh_thread PRRT_11 '"bin/a.sh"' 42 false true "$(json_array "$BOTFIRST")")
STUB_THREADS_JSON=$(json_array "$T11")
F=$(fixed_file PRRT_11)
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" run ENG-11 11 --fixed "$F"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "no mutation when replies are not fully readable" "! grep -qx PRRT_11 '$STUB_LOG.resolved'"
ok "the unreadable-replies reason is reported" "echo \"\$OUT\" | grep -q 'could not read every reply'"

echo "--- 12: review threads beyond the first page are read and matched"
claim ENG-12
TP1=$(gh_thread PRRT_P1 '"bin/a.sh"' 1 false false "$(json_array "$BOTFIRST")")
TP2=$(gh_thread PRRT_P2 '"bin/b.sh"' 2 false false "$(json_array "$BOTFIRST")")
STUB_THREADS_PAGES_JSON=$(jq -cn --argjson p1 "$TP1" --argjson p2 "$TP2" '[{pageInfo:{hasNextPage:true,endCursor:"CUR1"},nodes:[$p1]},{pageInfo:{hasNextPage:false,endCursor:null},nodes:[$p2]}]')
F=$(fixed_file PRRT_P1 PRRT_P2)
OUT=$(STUB_THREADS_PAGES_JSON="$STUB_THREADS_PAGES_JSON" run ENG-12 12 --fixed "$F"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "a first-page thread is resolved" "grep -qx PRRT_P1 '$STUB_LOG.resolved'"
ok "a second-page thread is resolved" "grep -qx PRRT_P2 '$STUB_LOG.resolved'"
ok "the second page was fetched with the cursor" "grep -q 'after:\"CUR1\"' '$STUB_LOG'"

echo "--- 13: a failed later review-thread page exits nonzero and resolves nothing"
claim ENG-13
F=$(fixed_file PRRT_P1 PRRT_P2)
OUT=$(STUB_THREADS_PAGES_JSON="$STUB_THREADS_PAGES_JSON" STUB_THREADS_PAGE2_FAIL=1 run ENG-13 13 --fixed "$F" 2>&1); RC=$?
ok "exit nonzero" "[ $RC -ne 0 ]"
ok "resolves nothing when a later page fails" "[ ! -s '$STUB_LOG.resolved' ]"
ok "clear message names the review threads read" "echo \"\$OUT\" | grep -q 'cannot read the review threads'"

echo "--- 14: a failed resolve call is reported and leaves the thread open"
claim ENG-14
T14=$(gh_thread PRRT_14 '"bin/a.sh"' 50 false false "$(json_array "$BOTFIRST")")
STUB_THREADS_JSON=$(json_array "$T14")
F=$(fixed_file PRRT_14)
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_RESOLVE_FAIL=1 run ENG-14 14 --fixed "$F"); RC=$?
ok "exit nonzero" "[ $RC -ne 0 ]"
ok "the message names the failed thread" "echo \"\$OUT\" | grep -q 'failed to resolve bin/a.sh'"
ok "no comment claims it resolved" "[ ! -e '$SF/tmp/resolve-threads-ENG-14-14.md' ]"

echo "--- 15: a gh resolve call exiting 4 (authentication required) is a real failure, never a clean unsupported skip"
claim ENG-15
T15=$(gh_thread PRRT_15 '"bin/a.sh"' 51 false false "$(json_array "$BOTFIRST")")
STUB_THREADS_JSON=$(json_array "$T15")
F=$(fixed_file PRRT_15)
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_RESOLVE_EXIT=4 run ENG-15 15 --fixed "$F" 2>&1); RC=$?
ok "exit nonzero" "[ $RC -ne 0 ]"
ok "does not log the unsupported skip line" "! echo \"\$OUT\" | grep -q 'has no route to resolve review threads'"
ok "reports the failed thread" "echo \"\$OUT\" | grep -q 'failed to resolve bin/a.sh'"
ok "posts no summary comment" "! grep -q '^gh pr comment' '$STUB_LOG'"

echo "--- 16: a failed thread list read and a cr_whoami failure each exit nonzero and resolve nothing"
claim ENG-16
F=$(fixed_file PRRT_X)
ERR=$(STUB_THREADS_FAIL=1 run ENG-16 16 --fixed "$F" 2>&1 >/dev/null); RC=$?
ok "failed list read: exit nonzero" "[ $RC -ne 0 ]"
ok "failed list read: clear message" "echo \"\$ERR\" | grep -q 'cannot read the review threads'"
ok "failed list read: resolves nothing" "[ ! -s '$STUB_LOG.resolved' ]"
claim ENG-16B
T16B=$(gh_thread PRRT_X '"bin/a.sh"' 1 false false "$(json_array "$BOTFIRST")")
STUB_THREADS_JSON=$(json_array "$T16B")
# shellcheck disable=SC2034 # referenced by the ok/eval assertion below
ERR=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_WHOAMI_FAIL=1 run ENG-16B 60 --fixed "$F" 2>&1 >/dev/null); RC=$?
ok "failed whoami: exit nonzero" "[ $RC -ne 0 ]"
ok "failed whoami: clear message" "echo \"\$ERR\" | grep -q 'cannot read the signed-in account'"
ok "failed whoami: resolves nothing" "! grep -qx PRRT_X '$STUB_LOG.resolved'"

echo "--- 17: every thread already resolved is a no-op (idempotent rerun)"
claim ENG-17
T17=$(gh_thread PRRT_17 '"bin/a.sh"' 1 true false "$(json_array "$BOTFIRST")")
STUB_THREADS_JSON=$(json_array "$T17")
F=$(fixed_file PRRT_17)
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" run ENG-17 17 --fixed "$F"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "no mutation" "[ ! -s '$STUB_LOG.resolved' ]"
ok "no comment" "! grep -q '^gh pr comment' '$STUB_LOG'"
ok "reports zero resolved" "echo \"\$OUT\" | grep -q 'resolved 0 thread'"

echo "--- 18: nothing resolved posts no comment (same evidence as 7, 8 and 17 above)"
ok "test 7 posted no comment file" "[ ! -e '$SF/tmp/resolve-threads-ENG-7-7.md' ]"
ok "test 8 posted no comment file" "[ ! -e '$SF/tmp/resolve-threads-ENG-8-8.md' ]"
ok "test 17 posted no comment file" "[ ! -e '$SF/tmp/resolve-threads-ENG-17-17.md' ]"

echo "--- 19: a failed summary comment exits nonzero, is saved as pending and is posted on the next run"
claim ENG-19
T19=$(gh_thread PRRT_19 '"bin/a.sh"' 45 false false "$(json_array "$BOTFIRST")")
STUB_THREADS_JSON=$(json_array "$T19")
F=$(fixed_file PRRT_19)
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_COMMENT_FAIL=1 run ENG-19 55 --fixed "$F" 2>&1); RC=$?
ok "exit nonzero" "[ $RC -ne 0 ]"
ok "the message names the failed comment" "echo \"\$OUT\" | grep -q 'could not post the summary comment'"
ok "the summary is saved as pending under the claim" "[ -s '$SF/state/claims/test-app/ENG-19/resolve-threads-55.pending.md' ]"
T19R=$(gh_thread PRRT_19 '"bin/a.sh"' 45 true false "$(json_array "$BOTFIRST")")
STUB_THREADS_JSON=$(json_array "$T19R")
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" run ENG-19 55 --fixed "$F" 2>&1); RC=$?
ok "rerun with no open thread posts the pending comment and exits 0" "[ $RC = 0 ] && [ \"\$(grep -c '^gh pr comment 55 -R acme/test-app --body-file' '$STUB_LOG')\" = 1 ]"
ok "rerun resolves nothing again" "[ ! -s '$STUB_LOG.resolved' ]"
ok "rerun names the pending comment in its output" "echo \"\$OUT\" | grep -q 'posted the pending summary comment'"
ok "rerun removes the pending file" "[ ! -e '$SF/state/claims/test-app/ENG-19/resolve-threads-55.pending.md' ]"

echo "--- 20: a filename containing an em dash is sanitized in the summary instead of aborting after resolve"
claim ENG-20
EMDASH_PATH="bin/a"$'\xe2\x80\x94'"b.sh"
T20=$(gh_thread PRRT_20 "$(jq -cn --arg p "$EMDASH_PATH" '$p')" 4 false false "$(json_array "$BOTFIRST")")
STUB_THREADS_JSON=$(json_array "$T20")
F=$(fixed_file PRRT_20)
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" run ENG-20 14 --fixed "$F"); RC=$?
ok "exit 0 for an em dash filename" "[ $RC = 0 ]"
ok "the thread on the em dash path is resolved" "grep -qx PRRT_20 '$STUB_LOG.resolved'"
ok "the summary comment is posted with the dash rewritten to a hyphen" "[ \"\$(grep -c '^gh pr comment 14 -R acme/test-app --body-file' '$STUB_LOG')\" = 1 ] && grep -q 'bin/a-b.sh' '$SF/tmp/resolve-threads-ENG-20-14.md' && ! grep -q -e \$'\\xe2\\x80\\x94' -e \$'\\xe2\\x80\\x93' '$SF/tmp/resolve-threads-ENG-20-14.md'"

echo "--- 20b: a stale --fixed id that matches no open thread (already resolved earlier) is reported but does not fail the run"
claim ENG-20B
T20B=$(gh_thread PRRT_20B '"bin/e.sh"' 6 false false "$(json_array "$BOTFIRST")")
STUB_THREADS_JSON=$(json_array "$T20B")
F=$(fixed_file PRRT_DOES_NOT_EXIST PRRT_20B)
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" run ENG-20B 70 --fixed "$F"); RC=$?
ok "exit 0: a stray id --fixed entry is not a failure" "[ $RC = 0 ]"
ok "the stray entry is reported as unmatched" "echo \"\$OUT\" | grep -q 'matched no open thread: PRRT_DOES_NOT_EXIST'"
ok "the real named thread still resolves" "grep -qx PRRT_20B '$STUB_LOG.resolved'"

echo "--- 20c: a reply well above 128 KiB (comfortably over 1 MiB, large enough to hit argument list too long on this macOS host too, confirmed empirically against the old --argjson code) is handled through a temp file end to end"
claim ENG-20C
BIGBODY_FILE=$(mktemp "$T/bigbody.XXXXXX")
head -c 2000000 /dev/zero | tr '\0' 'x' > "$BIGBODY_FILE"
# Built without comment_node/gh_thread (both use --arg/--argjson, which would reproduce the very bug being tested
# inside the test fixture itself): the big body only ever reaches jq through --rawfile or a stdin pipe, exactly the
# discipline bin/forge-github.sh and bin/resolve-threads.sh now follow.
BIGREPLY=$(jq -cn --rawfile body "$BIGBODY_FILE" --arg login owner-bot '{author:{login:$login,__typename:"User"},body:$body}')
BIGNODES=$(json_array "$BOTFIRST" "$BIGREPLY")
TBIG=$(printf '%s' "$BIGNODES" | jq -c --arg id PRRT_BIG --arg path "bin/big.sh" --argjson line 9 '{id:$id, isResolved:false, path:$path, line:$line, comments:{pageInfo:{hasNextPage:false}, nodes: .}}')
# Fed to the stub through a file path (STUB_THREADS_FILE), never as the STUB_THREADS_JSON content itself: exporting
# ~2MB as an environment variable for the whole run() command would make every child process it spawns, including a
# plain "rm", inherit that environment and hit argument-list-too-long on its own, which is a limit of this test
# harness, not of the fixed production code the rest of this case means to exercise.
STUB_THREADS_FILE=$(mktemp "$T/bigthreads.XXXXXX")
json_array "$TBIG" > "$STUB_THREADS_FILE"
F=$(fixed_file PRRT_BIG)
OUT=$(STUB_THREADS_FILE="$STUB_THREADS_FILE" run ENG-20C 80 --fixed "$F" 2>&1); RC=$?
ok "exit 0: the oversized reply never hits argument list too long" "[ $RC = 0 ]"
ok "the human-authored reason is reported, proving the big reply body was actually read" "echo \"\$OUT\" | grep -q 'a person replied to this thread'"
ok "no mutation, since the big non-bot reply keeps the thread open" "! grep -qx PRRT_BIG '$STUB_LOG.resolved'"

echo "--- 20d: a GitHub thread node without url or body still resolves and maps both new fields to null"
claim ENG-20D
T20D_NODES=$(printf '%s' "$BOTFIRST" | jq -c '[del(.body)]')
T20D=$(gh_thread PRRT_20D '"bin/g.sh"' 8 false false "$T20D_NODES")
STUB_THREADS_JSON=$(json_array "$T20D")
THREADS_SHAPE=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" bash -c "FORGE=github; . '$D/bin/forge.sh'; cr_list_review_threads acme/test-app 72" 2>/dev/null)
ok "the thread shape keeps url and body null when the stub node omits them" "printf '%s' '$THREADS_SHAPE' | jq -e '.[0].id==\"PRRT_20D\" and .[0].url==null and .[0].body==null and .[0].createdAt==null' >/dev/null"
F=$(fixed_file PRRT_20D)
OUT=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" run ENG-20D 72 --fixed "$F"); RC=$?
ok "exit 0 with the omitted fields" "[ $RC = 0 ]"
ok "the thread still resolves normally" "grep -qx PRRT_20D '$STUB_LOG.resolved'"

echo "--- 21: usage errors exit 2"
rc=0; "$SF/bin/resolve-threads.sh" ENG-21 >/dev/null 2>&1 || rc=$?
ok "missing PR: exit 2" "[ $rc = 2 ]"
rc=0; "$SF/bin/resolve-threads.sh" ENG-21 abc >/dev/null 2>&1 || rc=$?
ok "non-numeric PR: exit 2" "[ $rc = 2 ]"
rc=0; "$SF/bin/resolve-threads.sh" ENG-21 21 >/dev/null 2>&1 || rc=$?
ok "missing --fixed: exit 2" "[ $rc = 2 ]"
rc=0; "$SF/bin/resolve-threads.sh" ENG-21 21 --fixed "$T/does-not-exist.txt" >/dev/null 2>&1 || rc=$?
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
  "api projects/acme%2Fwidgets/merge_requests/20/discussions?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    [ -n "$STUB_DISC_NDJSON" ] && { printf '%s\n' "$STUB_DISC_NDJSON"; exit 0; }
    printf '%s' "${STUB_DISC_JSON:-[]}" | jq -c '.[]'; exit 0;;
  "api users/"*)
    [ "$STUB_USER_FAIL" = 1 ] && { echo "stub user lookup failure" >&2; exit 1; }
    uid="${2##*/}"
    case "$uid" in
      201) echo '{"id":201,"username":"factory-bot","bot":true}';;
      202) echo '{"id":202,"username":"alice-bot","bot":false}';;
      203) echo '{"id":203,"username":"factory-bot","bot":false}';;
      *) echo '{"id":'"$uid"',"username":"someone","bot":false}';;
    esac; exit 0;;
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

run2() {
  : > "$STUB_LOG"; rm -f "$STUB_LOG.resolved" "$STUB_LOG.write" "$STUB_LOG.bad"
  "$SF2/bin/resolve-threads.sh" "$@"
}
# gl_disc ID PATH LINE AUTHOR_ID AUTHOR_LOGIN [EXTRA_NOTES_JSON] -> one GitLab discussion object with resolvable notes
gl_disc() {
  local extra=${6:-[]}
  jq -cn --arg id "$1" --arg path "$2" --argjson line "$3" --argjson aid "$4" --arg login "$5" --argjson extra "$extra" '
    {id:$id, notes: ([{resolvable:true, resolved:false, author:{id:$aid,username:$login}, position:{new_path:$path, new_line:$line}}] + $extra)}'
}
gl_note() { jq -cn --argjson aid "$1" --arg login "$2" --arg body "$3" '{resolvable:true, resolved:false, author:{id:$aid,username:$login}, body:$body}'; }

echo "--- 22: GitLab, a thread named by id is resolved through the discussions resolve route"
claim2 ENG-30
STUB_DISC_JSON=$(json_array "$(gl_disc d1 bin/a.sh 5 201 factory-bot)")
F=$(fixed_file d1)
OUT=$(STUB_DISC_JSON="$STUB_DISC_JSON" run2 ENG-30 20 --fixed "$F"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "resolved through PUT .../discussions/d1" "grep -qx d1 '$STUB_LOG.resolved'"
ok "one note posted" "grep -q 'merge_requests/20/notes -X POST' '$STUB_LOG'"

echo "--- 23: GitLab, a path:line is refused as not id-shaped (confirms the id-only shape on GitLab too), while a valid id still resolves"
claim2 ENG-31
STUB_DISC_JSON=$(json_array "$(gl_disc d1 bin/named.sh 7 201 factory-bot)" "$(gl_disc d2 bin/other.sh 3 201 factory-bot)")
F=$(fixed_file "bin/named.sh:7" d2)
OUT=$(STUB_DISC_JSON="$STUB_DISC_JSON" run2 ENG-31 20 --fixed "$F"); RC=$?
ok "exit nonzero (a refusal failed the run)" "[ $RC -ne 0 ]"
ok "the path:line is refused as not shaped like a thread id" "echo \"\$OUT\" | grep -q 'refused (not shaped like a thread id, name the id only): bin/named.sh:7' && ! grep -qx d1 '$STUB_LOG.resolved'"
ok "the id-named thread still resolves" "grep -qx d2 '$STUB_LOG.resolved'"

echo "--- 24: GitLab, an instance answering 405 Method Not Allowed on the resolve route logs the skip line, resolves nothing and exits 0"
claim2 ENG-32
STUB_DISC_JSON=$(json_array "$(gl_disc d1 bin/a.sh 5 201 factory-bot)")
F=$(fixed_file d1)
OUT=$(STUB_DISC_JSON="$STUB_DISC_JSON" STUB_RESOLVE_405=1 run2 ENG-32 20 --fixed "$F"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "resolves nothing" "[ ! -s '$STUB_LOG.resolved' ]"
ok "logs the skip line naming the forge" "echo \"\$OUT\" | grep -q 'gitlab has no route to resolve review threads'"
ok "posts no comment" "! grep -q '/notes -X POST' '$STUB_LOG'"

echo "--- 25: GitLab, a 404 Not Found on the resolve route is a real failure and never a clean skip"
claim2 ENG-33
OUT=$(STUB_DISC_JSON="$STUB_DISC_JSON" STUB_RESOLVE_404=1 run2 ENG-33 20 --fixed "$F" 2>&1); RC=$?
ok "exit nonzero" "[ $RC -ne 0 ]"
ok "resolves nothing" "[ ! -s '$STUB_LOG.resolved' ]"
ok "does not log the unsupported skip line" "! echo \"\$OUT\" | grep -q 'has no route to resolve review threads'"
ok "reports the failed thread" "echo \"\$OUT\" | grep -q 'failed to resolve bin/a.sh'"

echo "--- 26: GitLab, a 405 after some threads were resolved still posts the summary comment for what it resolved"
claim2 ENG-34
STUB_DISC_JSON=$(json_array "$(gl_disc d1 bin/a.sh 5 201 factory-bot)" "$(gl_disc d2 bin/b.sh 9 201 factory-bot)")
F=$(fixed_file d1 d2)
OUT=$(STUB_DISC_JSON="$STUB_DISC_JSON" STUB_UNSUPPORTED_ID=d2 run2 ENG-34 20 --fixed "$F"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "the first discussion is resolved, the second is not" "grep -qx d1 '$STUB_LOG.resolved' && ! grep -qx d2 '$STUB_LOG.resolved'"
ok "one summary comment is posted" "[ \"\$(grep -c 'merge_requests/20/notes -X POST' '$STUB_LOG')\" = 1 ]"
ok "the comment lists the resolved and left-open files" "grep -q 'bin/a.sh' '$SF2/tmp/resolve-threads-ENG-34-20.md' && grep -q 'bin/b.sh' '$SF2/tmp/resolve-threads-ENG-34-20.md'"

echo "--- 27: GitLab, a 404 after some threads were resolved still posts the summary for the resolved thread and exits nonzero"
claim2 ENG-35
OUT=$(STUB_DISC_JSON="$STUB_DISC_JSON" STUB_NOTFOUND_ID=d2 run2 ENG-35 20 --fixed "$F" 2>&1); RC=$?
ok "exit nonzero" "[ $RC -ne 0 ]"
ok "the first discussion is resolved, the second is not" "grep -qx d1 '$STUB_LOG.resolved' && ! grep -qx d2 '$STUB_LOG.resolved'"
ok "the comment lists the resolved and failed files" "grep -q 'bin/a.sh' '$SF2/tmp/resolve-threads-ENG-35-20.md' && grep -q 'bin/b.sh' '$SF2/tmp/resolve-threads-ENG-35-20.md'"

echo "--- 28: GitLab, a human named like alice-bot is not a bot and their thread stays open even when named"
claim2 ENG-36
STUB_DISC_JSON=$(json_array "$(gl_disc d1 bin/a.sh 5 202 alice-bot)")
F=$(fixed_file d1)
OUT=$(STUB_DISC_JSON="$STUB_DISC_JSON" run2 ENG-36 20 --fixed "$F"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "resolves nothing for alice-bot" "[ ! -s '$STUB_LOG.resolved' ]"
ok "reports the human-authored reason" "echo \"\$OUT\" | grep -q 'human-authored thread'"

echo "--- 29: GitLab, a username suffix does not override a false bot field"
claim2 ENG-37
STUB_DISC_JSON=$(json_array "$(gl_disc d1 bin/a.sh 5 203 factory-bot)")
F=$(fixed_file d1)
OUT=$(STUB_DISC_JSON="$STUB_DISC_JSON" run2 ENG-37 20 --fixed "$F"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "resolves nothing when the Users API says bot is false" "[ ! -s '$STUB_LOG.resolved' ]"
ok "the thread is reported as not a bot" "echo \"\$OUT\" | grep -q 'human-authored thread'"

echo "--- 30: GitLab, an unconfirmed bot identity leaves the thread open"
claim2 ENG-38
STUB_DISC_JSON=$(json_array "$(gl_disc d1 bin/a.sh 5 201 factory-bot)")
F=$(fixed_file d1)
OUT=$(STUB_DISC_JSON="$STUB_DISC_JSON" STUB_USER_FAIL=1 run2 ENG-38 20 --fixed "$F"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "resolves nothing when the user lookup fails" "[ ! -s '$STUB_LOG.resolved' ]"
ok "the unconfirmed thread is reported as not a bot" "echo \"\$OUT\" | grep -q 'human-authored thread'"

echo "--- 31: GitLab, a malformed discussions payload reports the author read failure, not a later parse error"
claim2 ENG-39
OUT=$(STUB_DISC_NDJSON='5' run2 ENG-39 20 --fixed "$F" 2>&1); RC=$?
ok "a non-array discussions payload fails instead of hiding the jq error behind tr" "[ $RC -ne 0 ]"
ok "the failure names the discussion author read" "echo \"\$OUT\" | grep -q 'could not read the discussion authors'"

echo "--- 32: GitLab, a person's reply keeps a named thread open"
claim2 ENG-40
STUB_DISC_JSON=$(json_array "$(gl_disc d1 bin/a.sh 5 201 factory-bot "$(json_array "$(gl_note 202 alice "this is still broken")")")")
F=$(fixed_file d1)
# shellcheck disable=SC2034 # referenced by the ok/eval assertion below
OUT=$(STUB_DISC_JSON="$STUB_DISC_JSON" run2 ENG-40 20 --fixed "$F"); RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "no mutation when a person replied" "[ ! -s '$STUB_LOG.resolved' ]"
ok "the person-reply reason is reported" "echo \"\$OUT\" | grep -q 'a person replied to this thread'"

echo "--- 33: GitLab, a factory reply ending 'Authored by AI' does not block resolution"
claim2 ENG-41
STUB_DISC_JSON=$(json_array "$(gl_disc d1 bin/a.sh 5 201 factory-bot "$(json_array "$(gl_note 203 factory-bot "fixed already. Authored by AI")")")")
F=$(fixed_file d1)
STUB_DISC_JSON="$STUB_DISC_JSON" run2 ENG-41 20 --fixed "$F" >/dev/null; RC=$?
ok "exit 0" "[ $RC = 0 ]"
ok "resolved despite the non-bot reply, since it ends Authored by AI" "grep -qx d1 '$STUB_LOG.resolved'"

echo "passed: $pass, failed: $fail"
[ "$fail" = 0 ]
