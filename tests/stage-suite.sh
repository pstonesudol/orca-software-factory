#!/bin/bash
# tests/stage-suite.sh [REPO_DIR]
# Stub test for the QA, developer and fix stage prompts in bin/stage.sh: the QA spec must require, per
# acceptance criterion, the exact command run, its result, and PASS or FAIL, and say why when no
# command was run; the developer spec must list the named pre-handoff checks, commit before long test
# runs and use shard-suites where present, and the fix spec must commit in small steps, run only
# affected suites plus lint and shellcheck, push and wait for CI to fix every failure.
# Uses a fake HOME and stub orca returning a fixed issue; never touches a real orca or the network.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-stage.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
case "$*" in
  "pr list "*)
    [ "$STUB_PR_LIST_FAIL" = 1 ] && { echo "stub pr list failure" >&2; exit 1; }
    echo "${STUB_PR_LIST_JSON:-[]}"; exit 0;;
  *"reviewThreads("*)
    [ "$STUB_THREADS_FAIL" = 1 ] && { echo "stub threads failure" >&2; exit 1; }
    if [ -n "$STUB_EXPECT_PR_NUMBER" ]; then
      case "$*" in *"number:$STUB_EXPECT_PR_NUMBER)"*) ;; *) echo "stub threads: wrong PR number" >&2; exit 1;; esac
    fi
    JQEXPR=""; prev=""
    for a in "$@"; do [ "$prev" = "--jq" ] && JQEXPR="$a"; prev="$a"; done
    RAW='{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":'"${STUB_THREADS_JSON:-[]}"'}}}}}'
    if [ -n "$JQEXPR" ]; then echo "$RAW" | jq -c "$JQEXPR"; else echo "$RAW"; fi
    exit 0;;
esac
exit 0
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
case "$*" in
  "linear issue "*) echo '{"result":{"issue":{"identifier":"ENG-1","title":"QA names the command and result","description":"QA Validator instructions require the command and result per acceptance criterion in the stage spec."}}}'; exit 0;;
esac
exit 0
EOS
chmod +x "$T/stub/"*
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" GH_TRY_FAST=1
git init -q -b main "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null >/dev/null 2>&1
SF="$HOME/.orca/software-factory"
jq '.enabled=true' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
claim() { mkdir -p "$SF/state/claims/test-app/$1"; echo '{"issue":"'"$1"'","stage":"fix","prNumber":'"$2"'}' > "$SF/state/claims/test-app/$1/state.json"; }
claim_nopr() { mkdir -p "$SF/state/claims/test-app/$1"; echo '{"issue":"'"$1"'","stage":"fix","prNumber":null}' > "$SF/state/claims/test-app/$1/state.json"; }

echo "--- the QA stage spec requires command, result and verdict per criterion"
SPEC=$("$SF/bin/stage.sh" ENG-1 qa 2>"$T/err"); rc=$?
ok "stage.sh qa: exit 0" "[ $rc = 0 ]"
ok "stage.sh qa: prints a spec file" "[ -n '$SPEC' ] && [ -s '$SPEC' ]"
ok "qa spec: is the QA stage prompt" "grep -q '^Stage 5 QA-VALIDATOR' '$SPEC'"
ok "qa spec: requires per-criterion evidence" "grep -q 'For EACH acceptance criterion' '$SPEC'"
ok "qa spec: requires the exact command run" "grep -q 'exact command run' '$SPEC'"
ok "qa spec: requires the result" "grep -q 'its result' '$SPEC'"
ok "qa spec: requires PASS or FAIL" "grep -q 'PASS or FAIL' '$SPEC'"
ok "qa spec: says why when no command was run" "grep -q 'no command was run' '$SPEC' && grep -q 'say why' '$SPEC'"
ok "qa spec: keeps the QA verdict and evidence line rule" "grep -q \"Reply 'QA: PASS' or 'QA: FAIL' with one evidence line per criterion\" '$SPEC'"
ok "qa spec: keeps the e2e lock text" "grep -q 'with-lock.sh e2e' '$SPEC'"
ok "qa spec: keeps the read-only and no-commit rules" "grep -q 'do not change source files, no commits' '$SPEC'"
ok "qa spec: keeps the orchestrator PR note" "grep -q 'not a QA criterion' '$SPEC'"

echo "--- the developer stage spec lists the named pre-handoff checks"
DEV=$("$SF/bin/stage.sh" ENG-1 dev 2>"$T/err"); rc=$?
ok "stage.sh dev: exit 0" "[ $rc = 0 ]"
ok "stage.sh dev: prints a spec file" "[ -n '$DEV' ] && [ -s '$DEV' ]"
ok "dev spec: starts with Stage 4 DEVELOPER" "[ \"\$(head -n1 '$DEV')\" = 'Stage 4 DEVELOPER. Follow FACTORY_PLAN.md.' ] || head -n1 '$DEV' | grep -q '^Stage 4 DEVELOPER'"
ok "dev spec: names the pre-handoff checks" "grep -q 'named pre-handoff checks' '$DEV'"
ok "dev spec: lists lint, typecheck, unit tests and e2e" "grep -q 'lint' '$DEV' && grep -q 'typecheck' '$DEV' && grep -q 'unit tests' '$DEV' && grep -q 'e2e' '$DEV'"
ok "dev spec: requires shellcheck only for a shell repository" "grep -q 'shellcheck, only when this is a shell repository' '$DEV' && grep -q 'never invent shellcheck for a repository that has no shell scripts' '$DEV'"
ok "dev spec: allows a stated skip of an absent check" "grep -q 'skip shellcheck with that reason' '$DEV' && grep -q 'Skip a check the repository does not have with a stated reason' '$DEV'"
ok "dev spec: requires one line per check with exact command and PASS, FAIL or SKIPPED" "grep -q 'one line per pre-handoff check' '$DEV' && grep -q 'exact command' '$DEV' && grep -q 'PASS, FAIL or SKIPPED' '$DEV'"
ok "dev spec: keeps branch factory/ENG-1" "grep -q 'branch factory/ENG-1' '$DEV'"
ok "dev spec: keeps Conventional Commit types" "grep -q 'Conventional Commits type (feat, fix, docs, chore, refactor, test)' '$DEV'"
ok "dev spec: keeps never commit FACTORY_PLAN.md" "grep -q 'Never stage or commit FACTORY_PLAN.md' '$DEV'"
ok "dev spec: names changelog.d entries and forbids editing CHANGELOG.md directly" "grep -q 'When the repository has a changelog.d directory' '$DEV' && grep -q 'changelog.d/ENG-1.md' '$DEV' && grep -q 'never edit CHANGELOG.md directly' '$DEV'"
ok "dev spec: keeps do not push" "grep -q 'Do not push' '$DEV'"
ok "dev spec: keeps the e2e lock text" "grep -q 'with-lock.sh e2e' '$DEV'"
ok "dev spec: keeps the DEV: DONE verdict" "grep -q \"Reply 'DEV: DONE'\" '$DEV'"
ok "dev spec: requires commit before long test runs" "grep -q 'Commit before any long test run so finished work is never stranded unpushed' '$DEV'"
ok "dev spec: names scripts/shard-suites.sh for parallel shards" "grep -q 'scripts/shard-suites.sh' '$DEV' && grep -q 'parallel shards' '$DEV'"
ok "dev spec: states the fallback without the shard script" "grep -q 'when it does not, run the suite command its docs name' '$DEV'"
ok "dev spec: states the fallback with no test suites" "grep -q 'when the repository has no test suites, say so instead of inventing one' '$DEV'"

echo "--- the fix stage spec commits, checks affected suites and waits for CI"
printf 'Extra fix instructions for ENG-1.\n' > "$T/fix-extra.md"
FIX=$("$SF/bin/stage.sh" ENG-1 fix "$T/fix-extra.md" 2>"$T/err"); rc=$?
ok "stage.sh fix: exit 0" "[ $rc = 0 ]"
ok "stage.sh fix: prints a spec file" "[ -n '$FIX' ] && [ -s '$FIX' ]"
ok "fix spec: is the PR-MAINTENANCE stage prompt" "grep -q '^Stage 9 PR-MAINTENANCE' '$FIX'"
ok "fix spec: includes the extra instructions" "grep -q 'Extra fix instructions for ENG-1.' '$FIX'"
ok "fix spec: requires commit in small steps" "grep -q 'commit in small steps' '$FIX'"
ok "fix spec: runs the affected suites plus lint" "grep -q 'run the affected suites plus lint' '$FIX'"
ok "fix spec: requires shellcheck only for a shell repository" "grep -q 'shellcheck only when this is a shell repository' '$FIX' && grep -q 'never invent it for a repository with no shell scripts' '$FIX'"
ok "fix spec: does not run the full suite set locally before the push" "grep -q 'Do not run the full suite set locally before the push' '$FIX' && grep -q 'CI runs every suite in its parallel jobs' '$FIX'"
ok "fix spec: states the fallback with no test suites" "grep -q 'When the repository has no test suites, say so instead of inventing one' '$FIX'"
ok "fix spec: runs the documented suite command before pushing when CI does not run the suites" "grep -q 'when CI does not run the suites' '$FIX' && grep -q \"run the suite command the repository's docs name before pushing\" '$FIX'"
ok "fix spec: pushes without force pushing" "grep -q 'push the branch (never force push)' '$FIX'"
ok "fix spec: waits for CI in the foreground until every check settles and fixes failures" "grep -q 'wait for CI in the foreground until every check settles' '$FIX' && grep -q 'do not return until then' '$FIX' && grep -q 'fix any failure CI reports' '$FIX'"
ok "fix spec: reports the new head sha" "grep -q 'report the new head sha' '$FIX'"
ok "fix spec: keeps the clear-approval text" "grep -q 'clear-approval.sh' '$FIX'"
ok "fix spec: keeps the no-app-review text" "grep -q 'Never request a review from an app' '$FIX'"
ok "fix spec: keeps the e2e lock text" "grep -q 'with-lock.sh e2e' '$FIX'"
ok "fix spec: says the open review threads could not be listed when no PR number or open pull request is found" "grep -q 'no open pull request was found' '$FIX'"

echo "--- the fix stage spec lists the open review threads by id, path and line so the worker can name them"
claim ENG-2 42
STUB_THREADS_JSON='[{"id":"PRRT_1","isResolved":false,"path":"bin/a.sh","line":5,"comments":{"pageInfo":{"hasNextPage":false},"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"body":"orig"}]}},{"id":"PRRT_2","isResolved":true,"path":"bin/b.sh","line":9,"comments":{"pageInfo":{"hasNextPage":false},"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"body":"orig"}]}}]'
FIX2=$(STUB_THREADS_JSON="$STUB_THREADS_JSON" "$SF/bin/stage.sh" ENG-2 fix "$T/fix-extra.md" 2>"$T/err"); rc=$?
ok "stage.sh fix (ENG-2): exit 0" "[ $rc = 0 ]"
ok "fix spec lists the open thread's id, path, line and author" "grep -q 'PRRT_1 bin/a.sh:5 (factory-bot)' '$FIX2'"
ok "fix spec never lists an already-resolved thread" "! grep -q PRRT_2 '$FIX2'"
ok "fix spec tells the worker to report the id only" "grep -q \"name a 'FIXED-THREAD: <thread id>' line\" '$FIX2' && grep -q 'reporting the id only' '$FIX2'"

echo "--- a failed open-thread read is reported in the fix spec instead of silently leaving the list out"
claim ENG-3 43
FIX3=$(STUB_THREADS_FAIL=1 "$SF/bin/stage.sh" ENG-3 fix "$T/fix-extra.md" 2>"$T/err"); rc=$?
ok "stage.sh fix (ENG-3): exit 0" "[ $rc = 0 ]"
ok "fix spec reports the read failure" "grep -q 'could not read the open review threads of PR 43' '$FIX3'"

echo "--- a null prNumber with exactly one open pull request for factory/<KEY> is looked up and used"
claim_nopr ENG-4
STUB_PR_LIST_JSON='[{"number":44}]'
STUB_THREADS_JSON='[{"id":"PRRT_4","isResolved":false,"path":"bin/f.sh","line":3,"comments":{"pageInfo":{"hasNextPage":false},"nodes":[{"author":{"login":"factory-bot","__typename":"Bot"},"body":"orig"}]}}]'
FIX4=$(STUB_PR_LIST_JSON="$STUB_PR_LIST_JSON" STUB_THREADS_JSON="$STUB_THREADS_JSON" STUB_EXPECT_PR_NUMBER=44 "$SF/bin/stage.sh" ENG-4 fix "$T/fix-extra.md" 2>"$T/err"); rc=$?
ok "stage.sh fix (ENG-4): exit 0" "[ $rc = 0 ]"
ok "fix spec lists the thread read under the looked-up PR number 44" "grep -q 'PRRT_4 bin/f.sh:3 (factory-bot)' '$FIX4'"

echo "--- a null prNumber with a failed pull request lookup is reported instead of leaving the list out"
claim_nopr ENG-5
FIX5=$(STUB_PR_LIST_FAIL=1 "$SF/bin/stage.sh" ENG-5 fix "$T/fix-extra.md" 2>"$T/err"); rc=$?
ok "stage.sh fix (ENG-5): exit 0" "[ $rc = 0 ]"
ok "fix spec reports the failed pull request lookup" "grep -q 'could not be looked up' '$FIX5'"

echo "--- the review stage spec requires the worker-finish reply shape"
REVIEW=$("$SF/bin/stage.sh" ENG-1 review 2>"$T/err"); rc=$?
ok "stage.sh review: exit 0" "[ $rc = 0 ]"
ok "stage.sh review: prints a spec file" "[ -n '$REVIEW' ] && [ -s '$REVIEW' ]"
ok "review spec: starts with Stage 6 CODE-REVIEWER" "grep -q '^Stage 6 CODE-REVIEWER' '$REVIEW'"
ok "review spec: requires the REVIEW verdict line" "grep -q 'REVIEW: APPROVED' '$REVIEW' && grep -q 'REVIEW: CHANGES REQUESTED' '$REVIEW'"
ok "review spec: requires the HEAD line with the head commit reviewed" "grep -q 'HEAD: <the head commit you reviewed>' '$REVIEW' && grep -q 'full head sha' '$REVIEW'"
ok "review spec: requires the MODEL line" "grep -q 'MODEL: <your model id>' '$REVIEW'"
ok "review spec: keeps the marked finding shapes and why-missed" "grep -q 'FINDING <n> \[blocking\]: <finding text>' '$REVIEW' && grep -q 'FINDING <n> \[non-blocking\]: <finding text>' '$REVIEW' && grep -q 'why-missed' '$REVIEW'"

echo "passed: $pass, failed: $fail"
[ "$fail" = 0 ]
