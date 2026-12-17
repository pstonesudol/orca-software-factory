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
  "api graphql"*) echo "${STUB_UNRESOLVED_THREADS:-0}"; exit 0;;
  "api repos/"*"/pulls/"*"/reviews"*)
    [ "$STUB_REVIEWS_FAIL" = 1 ] && { echo "stub reviews api failure" >&2; exit 1; }
    if [ -n "$STUB_REVIEWS_JSON" ]; then printf '%s' "$STUB_REVIEWS_JSON" | jq -c '.[]'; else echo '{"author":"chatgpt-codex-connector[bot]","authorIsBot":true,"state":"COMMENTED","commitId":"abc123","submittedAt":"2026-01-01T00:00:00Z"}'; fi
    exit 0;;
  "api repos/"*"/commits/"*)
    [ "$STUB_HEAD_PUSHED_FAIL" = 1 ] && { echo "stub commits api failure" >&2; exit 1; }
    echo "${STUB_HEAD_PUSHED:-$(date -u +%FT%TZ)}"; exit 0;;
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
case "$1 $2" in "linear issue") echo '{"result":{"issue":{"identifier":"ENG-1","labels":[]}}}';; esac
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
jq '.models["spec-validator"]=[]' "$T/scoring" > "$T/p" && mv "$T/p" "$T/scoring"
ok "scoring rejects an unlisted judge" "! score vendor/alpha-1 > '$T/out' 2>&1 && grep -q 'not in policy' '$T/out'"
jq 'del(.scoring) | .models["spec-validator"]=["claude-agent/claude-sonnet-5"]' "$T/scoring" > "$T/p" && mv "$T/p" "$T/scoring"
ok "legacy policy uses the default judge" "score deepseek-test | grep -q 'judge=claude-agent/claude-sonnet-5'"

echo "--- item 1 (round 9): a transient CI-check-read failure (a real gh outage, not a GitLab pipeline-with-no-jobs) must not stop the sweep at once"
echo "    on main, an unreadable check only waits for the next round; GitHub never took the round-8 'stop at once' path, and still must not"
jq '.merge.allowBotMerge=true | .merge.mode="onApproval"' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$SF/state/claims/test-app/ENG-1/state.json"
export STUB_CI_FAIL_COUNTER="$T/ci_fail_count"; rm -f "$STUB_CI_FAIL_COUNTER"
rc=$(GH_TRY_FAST=1 STUB_CI_FAIL_N=5 run)
ok "outage clears within the loop's own budget: merge.sh does not stop at once, and still parks as ready once CI reads clean" "[ $rc = 5 ] && grep -q 'awaiting approval' '$T/out' && ! grep -q 'NEEDS HUMAN' '$T/out'"
ok "at least 5 CI read attempts actually happened (the outage outlasted retry()'s own 4 tries, so wait_ci's own outer loop had to try again)" '[ "$(cat "$STUB_CI_FAIL_COUNTER")" -ge 5 ]'
unset STUB_CI_FAIL_N; rm -f "$STUB_CI_FAIL_COUNTER"

echo "--- DEV-255: merge.reviewWait waits for automated reviews before parking"
CH="$SF/state/claims/test-app/ENG-1/state.json"
RW_POL='.merge.allowBotMerge=true | .merge.mode="onApproval" | .merge.reviewWait={checks:["Claude review"],bots:["chatgpt-codex-connector[bot]"],maxMinutes:20}'
CLAUDE_CHECKS='[{"name":"build","state":"pass"},{"name":"test","state":"pass"},{"name":"Claude review","state":"pass"}]'
RW_CLAIM='{"issue":"ENG-1","stage":"ci-wait","reviewApproved":true}'
set_rw_policy() { jq "$1" "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"; }
set_rw_claim() { printf '%s\n' "$1" > "$CH"; }

# (a) every listed check completed and the listed bot reviewed the current head: parks at once.
set_rw_policy "$RW_POL"; set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" run)
ok "(a) all listed checks and the bot review on the head: parks at once, exit 5" "[ $rc = 5 ] && grep -q 'awaiting approval' '$T/out'"
ok "(a) awaiting-merge-approval label added and claim parked" "grep -q 'pr edit 5 -R acme/test-app --add-label awaiting-merge-approval' '$STUB_LOG' && jq -e '.stage==\"awaiting-approval\"' '$CH' >/dev/null"

# (b) Codex missing and under maxMinutes: does not park, exit 7, stage unchanged.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" run)
ok "(b) missing bot under the limit: does not park, exit 7" "[ $rc = 7 ] && ! grep -q 'awaiting approval' '$T/out'"
ok "(b) stage unchanged, no label, no awaiting-approval, no PR or Linear comment" "jq -e '.stage==\"ci-wait\"' '$CH' >/dev/null && ! grep -q 'awaiting-merge-approval' '$STUB_LOG' && ! grep -q 'pr comment' '$STUB_LOG' && ! grep -q 'linear comment add' '$STUB_LOG'"
ok "(b) reviewWaitUntil, prNumber and mergeSubject are recorded" "jq -e '.reviewWaitUntil != null and .prNumber==\"5\" and .mergeSubject==\"Test (#5)\"' '$CH' >/dev/null && [ \"\$(jq -r .reviewWaitUntil '$CH')\" -gt \"\$(date -u +%s)\" ]"
ok "(b) it is not marked NEEDS HUMAN" "! grep -q 'NEEDS HUMAN' '$T/out'"

# (c) Codex missing past maxMinutes: parks on timeout and names the missing review in both messages.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="2020-01-01T00:00:00Z" run)
ok "(c) missing bot past the limit: parks on timeout, exit 5" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\" and (.reviewWaitUntil==null)' '$CH' >/dev/null"
ok "(c) the PR comment names the missing bot, head and limit" "grep -q 'chatgpt-codex-connector\\[bot\\] did not review head abc123 within 20 minutes' '$STUB_LOG'"
ok "(c) the Linear message names the missing bot too" "grep -q 'linear comment add .*chatgpt-codex-connector\\[bot\\] did not review head abc123 within 20 minutes' '$STUB_LOG'"
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"pass"},{"name":"Claude review","state":"pending"}]' STUB_HEAD_PUSHED="2020-01-01T00:00:00Z" run)
ok "(c2) a missing check past the limit names the check" "[ $rc = 5 ] && grep -q 'check Claude review did not complete on head abc123 within 20 minutes' '$STUB_LOG'"

# (d) an unresolved thread during the wait still takes the existing needs-human path (exit 2).
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" STUB_UNRESOLVED_THREADS=1 run)
ok "(d) a new unresolved thread during the wait: still exit 2 needs human" "[ $rc = 2 ] && grep -q 'unresolved review threads: 1' '$T/out' && grep -q 'NEEDS HUMAN: unresolved review threads: 1' '$SF/logs/factory.jsonl'"
ok "(d) it is not parked and no wait deadline is recorded" "jq -e '.stage==\"ci-wait\" and (.reviewWaitUntil==null)' '$CH' >/dev/null && ! grep -q 'awaiting-merge-approval' '$STUB_LOG'"

# (e) no reviewWait configured: behaves as today, no review or commit reads.
set_rw_policy 'del(.merge.reviewWait) | .merge.allowBotMerge=true | .merge.mode="onApproval"'; set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' run)
ok "(e) no reviewWait: missing reviews do not wait, parks as today" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\"' '$CH' >/dev/null && ! grep -q '/reviews' '$STUB_LOG' && ! grep -q '/commits/' '$STUB_LOG'"

# (f) an already approved PR whose base moved merges without waiting.
printf '#!/bin/bash\nexit 0\n' > "$T/stub/sleep"; chmod +x "$T/stub/sleep"
set_rw_policy "$RW_POL"
DSHA=$(echo 'diff --git a b' | shasum -a 256 | cut -c1-16)
set_rw_claim '{"issue":"ENG-1","stage":"awaiting-approval","reviewApproved":true,"awaitingSince":"2020-01-01T00:00:00Z","prNumber":5,"repo":"acme/test-app","mergeSubject":"Test (#5)","awaitingDiffSha":"'"$DSHA"'"}'
rc=$(DRY_MERGE=1 STUB_APPROVED=1 run)
ok "(f) approved PR whose base moved reaches DRY_MERGE without waiting" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out'"
ok "(f) base was updated and no review or head-push wait read was made" "grep -q 'pr update-branch' '$STUB_LOG' && ! grep -q '/reviews' '$STUB_LOG' && ! grep -q '/commits/' '$STUB_LOG'"

# (g) a gh read error on reviews is not settled, then a timeout with the reason.
set_rw_policy "$RW_POL"; set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_FAIL=1 STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" run)
ok "(g) reviews read error: not settled now, exit 7, never an immediate timeout" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\" and .reviewWaitUntil != null' '$CH' >/dev/null"
jq --argjson t "$(( $(date -u +%s) - 10 ))" '.reviewWaitUntil=($t|tostring)' "$CH" > "$T/claim" && mv "$T/claim" "$CH"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_FAIL=1 STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" run)
ok "(g) past maxMinutes with the read error: parks timeout, exit 5, reason named" "[ $rc = 5 ] && grep -q 'could not read reviews for head abc123 within 20 minutes: stub reviews api failure' '$STUB_LOG' && jq -e '.reviewWaitUntil==null and .reviewWaitHead==null' '$CH' >/dev/null"

# (h) a gh read error on the head push time falls back to first-observed time plus maxMinutes, then times out.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_HEAD_PUSHED_FAIL=1 run)
UNTIL1=$(jq -r .reviewWaitUntil "$CH")
ok "(h) head push time read error: not settled now, exit 7" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\"' '$CH' >/dev/null && [ -n '$UNTIL1' ] && [ '$UNTIL1' -gt \"\$(date -u +%s)\" ]"
ok "(h) fallback deadline is first-observed time plus maxMinutes" "[ '$UNTIL1' -le $(( $(date -u +%s) + 1205 )) ]"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_HEAD_PUSHED_FAIL=1 run)
UNTIL2=$(jq -r .reviewWaitUntil "$CH")
ok "(h) repeated sweep keeps the recorded deadline, never extends it" "[ $rc = 7 ] && [ '$UNTIL2' = '$UNTIL1' ]"
jq --argjson t "$(( $(date -u +%s) - 10 ))" '.reviewWaitUntil=($t|tostring)' "$CH" > "$T/claim" && mv "$T/claim" "$CH"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_HEAD_PUSHED_FAIL=1 run)
ok "(h) past the fallback window: parks timeout, exit 5, reason named" "[ $rc = 5 ] && grep -q 'could not read head push time for head abc123 within 20 minutes: stub commits api failure' '$STUB_LOG'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
