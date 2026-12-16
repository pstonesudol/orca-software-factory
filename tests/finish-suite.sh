#!/bin/bash
# tests/finish-suite.sh [REPO_DIR]
# Runs bin/finish.sh against stub gh, orca and score-pr.sh in a fake HOME (deleted at the end).
# Checks the scoring switch, the background trigger, failure logging and that no merge or approval
# script reads scores.jsonl. Real tools and the real HOME untouched.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-finish-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co"; export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SF="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$*" in
  *"--json state "*) echo '{"state":"merged"}'; exit 0;;
esac
exit 0
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear status") echo "Set ENG-1 to Done";;
  "linear issue") echo '{"result":{"issue":{"state":{"name":"Done"}}}}';;
esac
exit 0
EOS
chmod +x "$T/stub/"*
export STUB_LOG="$T/calls" SCORE_STUB_LOG="$T/score-calls" SCORE_STUB_STARTED="$T/score-started"

git init -q -b main "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=w CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null >/dev/null 2>&1
mkdir -p "$SF/state/claims/test-app/ENG-1"
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$SF/state/claims/test-app/ENG-1/state.json"

# Replace the installed scorer with a stub that records its arguments and simulates success, failure or SIGKILL.
cat > "$SF/bin/score-pr.sh" <<'EOS'
#!/bin/bash
echo "score-pr $*" >> "$SCORE_STUB_LOG"
echo "$$" >> "$SCORE_STUB_STARTED"
if [ "${SCORE_STUB_KILL:-0}" = 1 ]; then kill -9 $$; fi
exit "${SCORE_STUB_RC:-0}"
EOS
chmod +x "$SF/bin/score-pr.sh"

set_policy() { jq "$1" "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"; }
wait_for() { local i=0; while [ "$i" -lt 50 ]; do eval "$1" && return 0; i=$((i+1)); sleep 0.2; done; return 1; }
run_finish() {
  : > "$STUB_LOG"; : > "$SCORE_STUB_LOG"; rm -f "$SCORE_STUB_STARTED"; : > "$SF/logs/factory.jsonl"
  env "$@" "$SF/bin/finish.sh" ENG-1 5 > "$T/out" 2>&1
}

echo "--- switch off: a merge starts no judge"
set_policy '.scoring.enabled=false | .scoring.repositories=["Test App"]'
run_finish; rc=$?; sleep 1
ok "enabled false, repo listed: finish succeeds and never invokes the scorer" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && ! grep -q 'scorer started' '$SF/logs/factory.jsonl' && [ ! -s '$SCORE_STUB_LOG' ]"
set_policy '.scoring.enabled=true | .scoring.repositories=[]'
run_finish; rc=$?; sleep 1
ok "enabled true, repositories empty: finish succeeds and never invokes the scorer" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && ! grep -q 'scorer started' '$SF/logs/factory.jsonl' && [ ! -s '$SCORE_STUB_LOG' ]"
set_policy '.scoring.enabled=true | .scoring.repositories=["Other App"]'
run_finish; rc=$?; sleep 1
ok "enabled true, repository not listed: finish succeeds and never invokes the scorer" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && ! grep -q 'scorer started' '$SF/logs/factory.jsonl' && [ ! -s '$SCORE_STUB_LOG' ]"
ok "no scorer log file is created while the switch is off" "[ ! -e '$SF/logs/score-pr.log' ]"

echo "--- switch on: background scorer once with the PR number"
set_policy '.scoring.enabled=true | .scoring.repositories=["Test App"]'
run_finish; rc=$?
wait_for "grep -q '^score-pr 5\$' '$SCORE_STUB_LOG'"; w=$?
ok "enabled and listed: finish starts the scorer once with PR 5" "[ $rc = 0 ] && [ $w = 0 ] && grep -q 'ENG-1 done' '$T/out' && [ \"\$(cat '$SCORE_STUB_LOG')\" = 'score-pr 5' ]"
ok "finish logs that the scorer started in the background" "grep -q 'scorer started in background for PR 5' '$SF/logs/factory.jsonl'"

echo "--- running finish twice"
: > "$STUB_LOG"; : > "$SCORE_STUB_LOG"; rm -f "$SCORE_STUB_STARTED"; : > "$SF/logs/factory.jsonl"; rm -f "$SF/logs/scores.jsonl"
"$SF/bin/finish.sh" ENG-1 5 > "$T/out1" 2>&1; rc1=$?
wait_for "[ \"\$(wc -l < '$SCORE_STUB_LOG' | tr -d ' ')\" -ge 1 ]"
"$SF/bin/finish.sh" ENG-1 5 > "$T/out2" 2>&1; rc2=$?
wait_for "[ \"\$(wc -l < '$SCORE_STUB_LOG' | tr -d ' ')\" -ge 2 ]"
ok "finish twice stays idempotent (both done) and only launches; it writes no score" "[ $rc1 = 0 ] && [ $rc2 = 0 ] && grep -q 'ENG-1 done' '$T/out1' && grep -q 'ENG-1 done' '$T/out2' && [ \"\$(wc -l < '$SCORE_STUB_LOG' | tr -d ' ')\" = 2 ] && [ ! -s '$SF/logs/scores.jsonl' ]"
ok "finish makes no label or pull request write call" "! grep -qE '^gh (pr (edit|comment|create|merge)|label )' '$STUB_LOG' && ! grep -qE '^orca (orchestration|linear label)' '$STUB_LOG'"

echo "--- score failure and kill are logged without changing finish"
set_policy '.scoring.enabled=true | .scoring.repositories=["Test App"]'
run_finish SCORE_STUB_RC=3; rc=$?
wait_for "grep -q 'FAILED: scorer exited 3 for PR 5' '$SF/logs/factory.jsonl'"; w=$?
ok "nonzero scorer logs a FAILED line with the exit code" "[ $rc = 0 ] && [ $w = 0 ] && grep -q 'ENG-1 done' '$T/out' && jq -es 'any(.[]; .stage==\"score\" and (.result|contains(\"FAILED: scorer exited 3 for PR 5\")))' '$SF/logs/factory.jsonl' >/dev/null"
ok "failed scorer changes no label or pull request and finish still succeeds" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && ! grep -qE '^gh (pr (edit|comment|create|merge)|label )' '$STUB_LOG'"
run_finish SCORE_STUB_KILL=1; rc=$?
wait_for "grep -q 'FAILED: scorer exited 137 for PR 5' '$SF/logs/factory.jsonl'"; w=$?
ok "a killed scorer logs FAILED with exit code 137 and finish still succeeds" "[ $rc = 0 ] && [ $w = 0 ] && grep -q 'ENG-1 done' '$T/out' && ! grep -qE '^gh (pr (edit|comment|create|merge)|label )' '$STUB_LOG'"

echo "--- no merge rule or approval step reads a score"
for f in bin/merge.sh bin/approval.sh bin/approvals.sh; do
  ok "$f does not read scores.jsonl" "! grep -q 'scores\\.jsonl' '$D/$f'"
done

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
