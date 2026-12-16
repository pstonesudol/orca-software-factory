#!/bin/bash
# tests/merge-suite.sh [REPO_DIR]
# Runs bin/merge.sh against stub gh and orca in a fake HOME (deleted at the end). Checks the onApproval stop when bot merging is
# off (it must park the PR as green, reviewed and ready, never merge), and that a missing review still fails. Real tools untouched.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-merge-suite.XXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co"; export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SF="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$*" in
  "pr merge"*) echo MERGE-CALLED >> "$STUB_LOG.merge"; exit 0;;
  *"--json labels "*) [ "$STUB_APPROVED" = 1 ] && echo '{"labels":["merge-approved"]}' || echo '{"labels":[]}'; exit 0;;
  *"--json state "*) echo '{"state":"open"}'; exit 0;;
  *"--json number,title,"*) echo '{"headBranch":"factory/ENG-1","headSha":"abc123","files":[]}'; exit 0;;
  *"--json statusCheckRollup"*)
    # item 1 (round 9): STUB_CI_FAIL_N simulates a transient outage that clears on its own: the call fails outright
    # (no JSON at all, a real gh network/API error) for the first N calls (counted in a file, since each call is its
    # own process), then succeeds from call N+1 onward. 0 or unset is the original, always-succeeds behaviour.
    if [ -n "$STUB_CI_FAIL_N" ]; then
      CNT=$(cat "$STUB_CI_FAIL_COUNTER" 2>/dev/null || echo 0); CNT=$((CNT+1)); echo "$CNT" > "$STUB_CI_FAIL_COUNTER"
      if [ "$CNT" -le "$STUB_CI_FAIL_N" ]; then echo "gh: transient API error (simulated outage, call $CNT)" >&2; exit 1; fi
    fi
    CJSON="$STUB_CHECKS_JSON"; [ -n "$CJSON" ] || CJSON='[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'; echo "$CJSON"; exit 0;;
  *"--json mergeStateStatus,mergeable"*) echo '{"mergeable":"clean"}'; exit 0;;
  *"--json baseRefName"*) echo '{"baseBranch":"main"}'; exit 0;;
  *"--json headRefOid"*) echo '{"headSha":"abc123"}'; exit 0;;
  "pr diff"*) echo "diff --git a b"; exit 0;;
  "api graphql"*) echo 0; exit 0;;
  "api repos/"*"/comments"*)
    [ "$STUB_COMMENTS_FAIL" = 1 ] && { echo "stub comments api failure" >&2; exit 1; }
    [ "$STUB_NOREVIEW" = 1 ] && exit 0
    echo '{"id":1,"author":"owner","authorIsBot":false,"body":"<!-- factory-review:v1 head=abc123 diff='"$(echo 'diff --git a b' | shasum | cut -c1-40)"' verdict=APPROVED -->","createdAt":"2026-01-01T00:00:00Z"}'
    exit 0;;
  "pr edit"*|"pr comment"*|"label create"*|"api"*) exit 0;;
esac
exit 0
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear issue") echo '{"result":{"issue":{"identifier":"ENG-1","title":"Test","state":{"name":"Done"},"labels":[],"description":"Test ticket"},"comments":[]}}';;
  "orchestration worker-start") echo '{"result":{"dispatchId":"stub-dispatch-1"}}';;
  "orchestration worker-read") echo '{"result":{"transcript":{"messages":[{"role":"assistant","blocks":[{"type":"text","text":"SCORE_JSON: {\"label\":\"good\",\"evidence\":\"diff --git a b shows a small change.\"}\nReasoning line."}]}]}}}';;
  "orchestration worker-show") echo '{"result":{"state":"succeeded"}}';;
esac
exit 0
EOS
chmod +x "$T/stub/"*; export STUB_LOG="$T/calls"
git init -q -b main "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=w CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null >/dev/null 2>&1
jq '.enabled=true' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
# the stub diff hash must match what bin/lib.sh or merge.sh computes; the review comment line is rebuilt from the real hash below
mkdir -p "$SF/state/claims/test-app/ENG-1"; echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$SF/state/claims/test-app/ENG-1/state.json"
run() { : > "$STUB_LOG"; rm -f "$STUB_LOG.merge"; "$SF/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/out" 2>&1 </dev/null; echo $?; }
rc=$(STUB_NOREVIEW=1 run)
ok "no factory review comment: still fails (needs human)" "[ $rc = 2 ] && grep -q 'no factory review comment' '$T/out'"
ok "bot merging off, no review: the failure is the review, not the policy" "! grep -q 'policy forbids merge' '$T/out'"
ok "no merge call was made" "[ ! -e '$STUB_LOG.merge' ]"
rc=$(GH_TRY_FAST=1 STUB_COMMENTS_FAIL=1 run)
ok "comments API failure: exit 6 (retry next sweep), not NEEDS HUMAN" "[ $rc = 6 ] && grep -q 'api error, will retry on next sweep' '$T/out' && ! grep -q 'NEEDS HUMAN' '$T/out'"
ok "no merge call was made on an api error" "[ ! -e '$STUB_LOG.merge' ]"
ok "the claim stage is kept (not released) so the next sweep retries" "[ \"\$(jq -r .stage '$SF/state/claims/test-app/ENG-1/state.json')\" = review ]"
rc=$(run)
ok "bot merging off, green and reviewed: parks as ready, exit 5, no merge" "[ $rc = 5 ] && grep -q 'awaiting approval' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
ok "it tells the owner to merge it by hand (not to approve a bot merge)" "grep -q 'ready for the owner to merge' '$STUB_LOG' && ! grep -q 'policy forbids' '$T/out'"
ok "the claim is parked at awaiting-approval" "[ \"\$(jq -r .stage '$SF/state/claims/test-app/ENG-1/state.json')\" = awaiting-approval ]"
ok "Linear asks for manual merge only" "grep -q 'linear comment add .*ready for manual merge' '$STUB_LOG' && ! grep -E 'linear comment add .*merge-approved|linear comment add .*/merge' '$STUB_LOG'"
export STUB_APPROVED=1
ok "approval signal exists" "'$SF/bin/approval.sh' ENG-1 5 | grep -q merge-approved"
rc=$(run)
ok "approval cannot unpark a manual PR" "[ $rc = 5 ] && ! grep -q 'pr update-branch' '$STUB_LOG' && jq -e '.stage==\"awaiting-approval\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"
ok "sweep ignores approval for manual PR" "'$SF/bin/approvals.sh' --dry | grep -q 'waiting for manual merge ENG-1'"
jq '.merge.mode="auto"' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
rc=$(run)
ok "auto mode cannot override manual policy" "[ $rc = 5 ] && ! grep -q 'pr update-branch' '$STUB_LOG'"
unset STUB_APPROVED
jq '.merge.allowBotMerge=true | .merge.mode="onApproval"' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$SF/state/claims/test-app/ENG-1/state.json"
rc=$(run)
ok "bot merging on: same stop, but asks for the owner's merge approval" "[ $rc = 5 ] && grep -q 'waiting for the owner' '$STUB_LOG' && ! grep -q 'ready for the owner to merge' '$STUB_LOG'"
score() { FACTORY_POLICY="$T/scoring" "$SF/bin/score-pr.sh" 5 --dry --only scope-adherence --builder-model "$1"; }
jq '.scoring={families:{alpha:["alpha-"], beta:["beta-"]}, judgeFor:{alpha:"vendor/beta-2"}} |
    .models["spec-validator"]=["vendor/beta-2"]' "$SF/intake-policy.json" > "$T/scoring"
ok "scoring selects the configured cross-family judge" "score vendor/alpha-1 | grep -q 'judge=vendor/beta-2'"
ok "the dry plan starts no worker" "score vendor/alpha-1 | grep -q 'no worker started'"
jq '.models["spec-validator"]=[]' "$T/scoring" > "$T/p" && mv "$T/p" "$T/scoring"
ok "scoring rejects an unlisted judge" "! score vendor/alpha-1 > '$T/out' 2>&1 && grep -q 'not in policy' '$T/out'"
jq 'del(.scoring) | .models["spec-validator"]=["claude-agent/claude-sonnet-5"]' "$T/scoring" > "$T/p" && mv "$T/p" "$T/scoring"
ok "legacy policy uses the default judge" "score deepseek-test | grep -q 'judge=claude-agent/claude-sonnet-5'"

echo "--- real scoring: repository name, duplicate skip and lock"
jq '.scoring={families:{alpha:["alpha-"], beta:["beta-"]}, judgeFor:{alpha:"vendor/beta-2"}} |
    .models["spec-validator"]=["vendor/beta-2"]' "$SF/intake-policy.json" > "$T/scoring"
rm -f "$SF/logs/scores.jsonl"
real_score() { FACTORY_POLICY="$T/scoring" "$SF/bin/score-pr.sh" 5 --only scope-adherence --builder-model vendor/alpha-1; }
real_score > "$T/score-out" 2>&1; rc=$?
ok "real scoring appends one score line naming the repository" "[ $rc = 0 ] && [ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 1 ] && jq -e '.repo==\"acme/test-app\" and .pr==5' '$SF/logs/scores.jsonl' >/dev/null"
ok "the lock is released after a successful run" "[ ! -d '$SF/state/locks/score-test-app-5' ]"
real_score > "$T/score-out" 2>&1; rc=$?
ok "a second run after one completes skips without a duplicate score" "[ $rc = 0 ] && grep -q 'already scored' '$T/score-out' && [ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 1 ]"
real_score_tm() { FACTORY_POLICY="$T/scoring" "$SF/bin/score-pr.sh" 5 --only test-and-migration-quality --builder-model vendor/alpha-1; }
real_score_tm > "$T/score-out" 2>&1; rc=$?
ok "a missing rubric is still scored when another rubric is already on file" "[ $rc = 0 ] && [ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 2 ] && jq -es 'map(.scorer)|sort==[\"scope-adherence\",\"test-and-migration-quality\"]' '$SF/logs/scores.jsonl' >/dev/null"
real_score_tm > "$T/score-out" 2>&1; rc=$?
ok "a rerun skips only the already scored rubric and adds no duplicate line for it" "[ $rc = 0 ] && grep -q 'already scored' '$T/score-out' && [ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 2 ] && [ \"\$(jq -rs '[.[]|select(.scorer==\"test-and-migration-quality\")]|length' '$SF/logs/scores.jsonl' | tr -d ' ')\" = 1 ]"
rm -f "$SF/logs/scores.jsonl"
printf '%s\n' '{"ts":"2026-01-01T00:00:00Z","repo":"acme/test-app","pr":5,"ticket":"ENG-1","scorer":"scope-adherence","score":null,"scale3":null,"label":"invalid","evidence":"judge output missing a valid SCORE_JSON line"}' > "$SF/logs/scores.jsonl"
real_score > "$T/score-out" 2>&1; rc=$?
ok "an invalid rubric line is not a completed score and the rubric is retried" "[ $rc = 0 ] && ! grep -q 'already scored' '$T/score-out' && [ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 2 ] && [ \"\$(jq -rs '[.[]|select(.scorer==\"scope-adherence\" and .label!=\"invalid\")]|length' '$SF/logs/scores.jsonl' | tr -d ' ')\" = 1 ]"
rm -f "$SF/logs/scores.jsonl"
mkdir -p "$SF/state/locks/score-test-app-5"
echo "{\"owner\":\"other\",\"since\":\"$(date -u +%FT%TZ)\"}" > "$SF/state/locks/score-test-app-5/owner.json"
real_score > "$T/score-out" 2>&1; rc=$?
ok "a pre-created lock makes a concurrent run skip without writing" "[ $rc = 0 ] && grep -q 'holds the lock' '$T/score-out' && [ ! -s '$SF/logs/scores.jsonl' ]"
ok "a skipped run leaves the other scorer's lock in place" "[ -d '$SF/state/locks/score-test-app-5' ]"
rm -rf "$SF/state/locks/score-test-app-5"

echo "--- item 1 (round 9): a transient CI-check-read failure (a real gh outage, not a GitLab pipeline-with-no-jobs) must not stop the sweep at once"
echo "    on main, an unreadable check only waits for the next round; GitHub never took the round-8 'stop at once' path, and still must not"
jq '.merge.allowBotMerge=true | .merge.mode="onApproval"' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$SF/state/claims/test-app/ENG-1/state.json"
export STUB_CI_FAIL_COUNTER="$T/ci_fail_count"; rm -f "$STUB_CI_FAIL_COUNTER"
rc=$(GH_TRY_FAST=1 STUB_CI_FAIL_N=5 run)
ok "outage clears within the loop's own budget: merge.sh does not stop at once, and still parks as ready once CI reads clean" "[ $rc = 5 ] && grep -q 'awaiting approval' '$T/out' && ! grep -q 'NEEDS HUMAN' '$T/out'"
ok "at least 5 CI read attempts actually happened (the outage outlasted retry()'s own 4 tries, so wait_ci's own outer loop had to try again)" "[ \"\$(cat \"$STUB_CI_FAIL_COUNTER\")\" -ge 5 ]"
unset STUB_CI_FAIL_N; rm -f "$STUB_CI_FAIL_COUNTER"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
