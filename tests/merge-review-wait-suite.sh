#!/bin/bash
# shellcheck disable=SC2034,SC2154
# tests/merge-review-wait-suite.sh [REPO_DIR]
# Waiting for automated reviews before parking.
# Stubbed suite for bin/merge.sh; uses the shared stubs and fixture in tests/merge-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/merge-lib.sh"

set_repo_pol '.merge.allowBotMerge=true | .merge.mode="onApproval"'
echo "--- DEV-255: merge.reviewWait waits for automated reviews before parking"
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
ok "(b) reviewWaitUntil, prNumber and mergeSubject are recorded" "jq -e '.reviewWaitUntil != null and .prNumber==5 and .mergeSubject==\"Test (#5)\"' '$CH' >/dev/null && [ \"\$(jq -r .reviewWaitUntil '$CH')\" -gt \"\$(date -u +%s)\" ]"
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

# (e) no reviewWait configured: no bot-review or head-push reads; the no-changes-requested check (DEV-263) still reads
# reviews on every merge attempt, reviewWait or not.
set_rw_policy 'del(.merge.reviewWait) | .merge.allowBotMerge=true | .merge.mode="onApproval"'; set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' run)
ok "(e) no reviewWait: missing reviews do not wait, parks as today" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\"' '$CH' >/dev/null && ! grep -q '/activity' '$STUB_LOG'"

# (f) an already approved PR whose base moved merges without waiting.
set_rw_policy "$RW_POL"
DSHA=$(echo 'diff --git a b' | shasum -a 256 | cut -c1-16)
set_rw_claim '{"issue":"ENG-1","stage":"awaiting-approval","reviewApproved":true,"awaitingSince":"2020-01-01T00:00:00Z","prNumber":5,"repo":"acme/test-app","mergeSubject":"Test (#5)","awaitingDiffSha":"'"$DSHA"'"}'
rc=$(DRY_MERGE=1 STUB_APPROVED=1 STUB_UPDATE_HEAD=def456 STUB_REVIEWS_JSON='[]' run)
ok "(f) approved PR whose base moved reaches DRY_MERGE without waiting" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out'"
ok "(f) base was updated and no head-push wait read was made" "grep -q 'pr update-branch' '$STUB_LOG' && ! grep -q '/activity' '$STUB_LOG'"
rm -f "$STUB_HEAD_FILE"

# (g) a gh read error on reviews is caught by the no-changes-requested check (DEV-263) before reviewWait ever reads
# reviews itself: an immediate exit 6, never a review-wait timeout.
set_rw_policy "$RW_POL"; set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_FAIL=1 STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" run)
ok "(g) reviews read error: caught by the no-changes-requested check, exit 6, no merge" "[ $rc = 6 ] && grep -q 'could not read the reviews of PR 5 from GitHub after 3 attempts' '$T/out' && jq -e '.stage==\"ci-wait\" and (.reviewWaitUntil==null)' '$CH' >/dev/null"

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
ok "(h) past the fallback window: parks timeout, exit 5, reason named" "[ $rc = 5 ] && grep -q 'could not read head push time for head abc123 within 20 minutes: stub activity api failure' '$STUB_LOG'"

# (i) a delayed push (old commit, recent push timestamp) gets the full window, and a sweep mid-window parks as soon as
# the review lands without waiting out the deadline or charging an attempt.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" run)
MID_UNTIL=$(jq -r .reviewWaitUntil "$CH")
ok "(i) missing review with a recent push timestamp under the limit: exits 7, not a timeout" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\"' '$CH' >/dev/null"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" run)
ok "(i) review lands mid-window: the recheck parks at once, exit 5, deadline still in the future" "[ $rc = 5 ] && [ '$MID_UNTIL' -gt \"\$(date -u +%s)\" ] && jq -e '.stage==\"awaiting-approval\" and (.reviewWaitUntil==null) and (.reviewWaitHead==null)' '$CH' >/dev/null"
ok "(i) parking mid-window posts the normal approval request with no timeout note" "grep -q 'linear comment add .*Waiting for merge approval' '$STUB_LOG' && ! grep -q 'Review wait timed out' '$STUB_LOG'"

# (j) a non-wait failure after exiting 7 clears the wait fields so recovery and stale-claim handling resume.
set_rw_claim '{"issue":"ENG-1","stage":"ci-wait","reviewApproved":true,"prNumber":5,"repo":"acme/test-app","mergeSubject":"Test (#5)","reviewWaitHead":"abc123","reviewWaitUntil":"9999999999"}'
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_UNRESOLVED_THREADS=1 run)
ok "(j) unresolved thread during a recheck: exits 2 needs human and clears the wait fields" "[ $rc = 2 ] && grep -q 'unresolved review threads: 1' '$T/out' && jq -e '.stage==\"ci-wait\" and (.reviewWaitUntil==null) and (.reviewWaitHead==null)' '$CH' >/dev/null"
set_rw_claim '{"issue":"ENG-1","stage":"ci-wait","reviewApproved":true,"prNumber":5,"repo":"acme/test-app","mergeSubject":"Test (#5)","reviewWaitHead":"abc123","reviewWaitUntil":"9999999999"}'
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"fail"},{"name":"test","state":"pass"}]' run)
ok "(j) CI failure during a recheck: exits 2 and clears the wait fields too" "[ $rc = 2 ] && grep -q 'CI not green' '$T/out' && jq -e '.stage==\"ci-wait\" and (.reviewWaitUntil==null) and (.reviewWaitHead==null)' '$CH' >/dev/null"

# (k) a newer pending run of a configured check keeps the wait open even when an older completed run is still listed.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"pass"},{"name":"Claude review","state":"pass"},{"name":"Claude review","state":"pending"}]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" run)
ok "(k) older completed run plus pending replacement: not settled, exit 7, not parked" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\" and .reviewWaitUntil != null' '$CH' >/dev/null && ! grep -q 'awaiting-merge-approval' '$STUB_LOG'"
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"pass"},{"name":"Claude review","state":"pass"},{"name":"Claude review","state":"pass"}]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" run)
ok "(k) only completed runs for the check: settles and parks, exit 5" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\"' '$CH' >/dev/null"

# (l) owner approval arrives during a live review wait (the watchdog rerun path). The approved merge succeeds, retires the
# wait ownership fields, and normal recovery finishes the claim instead of leaving it in stage merging with stale wait fields.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" run)
ok "(l) review wait starts with stale wait fields recorded" "[ $rc = 7 ] && jq -e '.reviewWaitUntil != null and .reviewWaitHead==\"abc123\" and .stage==\"ci-wait\"' '$CH' >/dev/null"
rc=$(STUB_APPROVED=1 run)
ok "(l) owner approves during the wait: the rerun merges through the approved path, exit 0" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ]"
ok "(l) a successful merge clears reviewWaitHead and reviewWaitUntil" "jq -e '(.reviewWaitUntil==null) and (.reviewWaitHead==null)' '$CH' >/dev/null"
"$SF/bin/recover.sh" > "$T/recover-l.out" 2>&1; rrc=$?
ok "(l) next recovery sweep finishes the merged claim instead of leaving it in merging" "[ $rrc = 0 ] && grep -q 'ENG-1 done' '$T/recover-l.out' && jq -e '.stage==\"done\" and (.reviewWaitUntil==null) and (.reviewWaitHead==null)' '$CH' >/dev/null"

# (m) gh hint text on stderr with exit 0 must not count as a failed read.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_GH_STDERR_NOISE=1 STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" run)
ok "(m) stderr noise with valid answers settles the wait and parks, exit 5" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\"' '$CH' >/dev/null"
ok "(m) no read error is named in the output, PR comment, Linear comment or log" "! grep -q 'could not read' '$T/out' && ! grep -q 'could not read' '$STUB_LOG' && ! tail -n1 '$SF/logs/factory.jsonl' | grep -q 'could not read'"
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_GH_STDERR_NOISE=1 STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" run)
ok "(m) stderr noise with a missing bot review still exits 7 for the missing review only" "[ $rc = 7 ] && grep -q 'chatgpt-codex-connector\\[bot\\] did not review head abc123 within 20 minutes' '$T/out' && ! grep -q 'could not read' '$T/out'"
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_CHECKS_FAIL_AFTER=1 STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" run)
ok "(m) a failing checks read still waits, exit 7, and names the stderr error" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\" and .reviewWaitUntil != null' '$CH' >/dev/null && grep -q 'could not read checks for head abc123 within 20 minutes: stub checks api failure' '$T/out'"
jq --argjson t "$(( $(date -u +%s) - 10 ))" '.reviewWaitUntil=($t|tostring)' "$CH" > "$T/claim" && mv "$T/claim" "$CH"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_CHECKS_FAIL_AFTER=1 STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" run)
ok "(m) past the deadline a failing checks read times out and names the stderr error" "[ $rc = 5 ] && grep -q 'Review wait timed out: could not read checks for head abc123 within 20 minutes: stub checks api failure' '$STUB_LOG'"
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_HEAD_PUSHED_FAIL=1 run)
ok "(m) a failing head push read still waits, exit 7, and names the stderr error" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\" and .reviewWaitUntil != null' '$CH' >/dev/null && grep -q 'could not read head push time for head abc123 within 20 minutes: stub activity api failure' '$T/out'"
jq --argjson t "$(( $(date -u +%s) - 10 ))" '.reviewWaitUntil=($t|tostring)' "$CH" > "$T/claim" && mv "$T/claim" "$CH"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_HEAD_PUSHED_FAIL=1 run)
ok "(m) past the deadline a failing head push read times out and names the stderr error" "[ $rc = 5 ] && grep -q 'Review wait timed out: could not read head push time for head abc123 within 20 minutes: stub activity api failure' '$STUB_LOG'"

set_rw_policy 'del(.merge.reviewWait) | .merge.allowBotMerge=true | .merge.mode="onApproval"'

echo "--- DEV-619: a listed bot counts as done when its comment reports a completed review for the head or a usage limit"
codex_comment() { # SHA STATUS HAS_FINDINGS AUTHOR [CREATED_AT]
  local sha="$1" st="$2" findings="$3" author="$4" created="${5:-$(date -u +%FT%TZ)}" body
  body=$(jq -rn --arg sha "$sha" --arg st "$st" --argjson f "$findings" \
    '"<!-- codex-pull-request-review-summary -->\n<!-- codex-review-state:v1 " + ({code_review:{commit_sha:$sha,has_any_findings:$f,has_unresolved_findings:$f,status:$st}} | tojson) + " -->"')
  jq -cn --arg a "$author" --arg b "$body" --arg c "$created" '{id:2,author:$a,authorIsBot:true,body:$b,createdAt:$c}'
}
set_rw_policy "$RW_POL"; : > "$SF/logs/factory.jsonl"

# 1. completed state line for the current head: parks at once, exit 5.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" STUB_PR_COMMENTS_JSON="[$(codex_comment abc123 completed false 'chatgpt-codex-connector[bot]')]" run)
ok "DEV-619 (1) completed for the current head: parks at once, exit 5" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\"' '$CH' >/dev/null && grep -q 'awaiting approval' '$T/out'"
ok "DEV-619 (1) PR comment carries no did not review head text" "! grep -q 'did not review head' '$STUB_LOG'"
ok "DEV-619 (1) log names the completed comment" "grep -q 'chatgpt-codex-connector\\[bot\\] reported its review complete on head abc123 with no review submitted' '$SF/logs/factory.jsonl'"

# 2. completed state line for an older head: still waits, exit 7.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" STUB_PR_COMMENTS_JSON="[$(codex_comment old456 completed false 'chatgpt-codex-connector[bot]')]" run)
ok "DEV-619 (2) completed for an older head: still waits, exit 7" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\" and (.reviewWaitUntil != null)' '$CH' >/dev/null"

# 3. running for the current head: still waits, exit 7.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" STUB_PR_COMMENTS_JSON="[$(codex_comment abc123 running false 'chatgpt-codex-connector[bot]')]" run)
ok "DEV-619 (3) status running for the current head: still waits, exit 7" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\"' '$CH' >/dev/null"

# 4. a byte for byte copy of a completed comment by another account: still waits, exit 7.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" STUB_PR_COMMENTS_JSON="[$(codex_comment abc123 completed false 'someone-else')]" run)
ok "DEV-619 (4) same comment authored by another account: still waits, exit 7" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\"' '$CH' >/dev/null"

# 5. a state line whose JSON is broken: still waits, exit 7.
set_rw_claim "$RW_CLAIM"
BROKEN_BODY=$(printf '%s\n%s' '<!-- codex-pull-request-review-summary -->' '<!-- codex-review-state:v1 {"code_review":{"status":"completed","commit_sha":"abc123" -->')
BROKEN_COMMENT=$(jq -cn --arg b "$BROKEN_BODY" '{id:2,author:"chatgpt-codex-connector[bot]",authorIsBot:true,body:$b,createdAt:"2026-01-01T00:00:00Z"}')
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" STUB_PR_COMMENTS_JSON="[$BROKEN_COMMENT]" run)
ok "DEV-619 (5) broken JSON in the state line: still waits, exit 7" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\"' '$CH' >/dev/null"

# 6. a usage limit answer created after a recent head push: stops the wait early, exit 5, parks, log names the usage limit.
PUSH_RECENT=$(jq -rn 'now - 120 | strftime("%Y-%m-%dT%H:%M:%SZ")')
COMMENT_LATER=$(jq -rn 'now - 60 | strftime("%Y-%m-%dT%H:%M:%SZ")')
set_rw_claim "$RW_CLAIM"
USAGE_AFTER=$(jq -cn --arg a 'chatgpt-codex-connector[bot]' --arg b 'You have reached your Codex usage limits for code reviews. Please try again later.' --arg c "$COMMENT_LATER" '{id:3,author:$a,authorIsBot:true,body:$b,createdAt:$c}')
: > "$SF/logs/factory.jsonl"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$PUSH_RECENT" STUB_PR_COMMENTS_JSON="[$USAGE_AFTER]" run)
ok "DEV-619 (6) usage limit answer after a recent head push: stops waiting early, parks, exit 5" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\"' '$CH' >/dev/null && ! grep -q 'did not review head' '$STUB_LOG' && ! grep -q 'Review wait timed out' '$STUB_LOG'"
ok "DEV-619 (6) the log names the usage limit and the bot" "grep -q 'stopped waiting for chatgpt-codex-connector\\[bot\\]: it reported its usage limit reached after head abc123 was pushed' '$SF/logs/factory.jsonl'"

# 7. the same usage limit answer created before the head push time: still waits, exit 7.
set_rw_claim "$RW_CLAIM"
USAGE_BEFORE=$(jq -cn --arg a 'chatgpt-codex-connector[bot]' --arg b 'You have reached your Codex usage limits for code reviews. Please try again later.' --arg c '2020-01-01T00:00:00Z' '{id:4,author:$a,authorIsBot:true,body:$b,createdAt:$c}')
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" STUB_PR_COMMENTS_JSON="[$USAGE_BEFORE]" run)
ok "DEV-619 (7) usage limit answer before the head push: still waits, exit 7" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\"' '$CH' >/dev/null"

# 8. a completed review with findings plus an open thread: exit 2 needs human, not parked, wait fields cleared.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" STUB_UNRESOLVED_THREADS=1 STUB_PR_COMMENTS_JSON="[$(codex_comment abc123 completed true 'chatgpt-codex-connector[bot]')]" run)
ok "DEV-619 (8) completed with findings and an open thread: exit 2 needs human, not parked, wait fields cleared" "[ $rc = 2 ] && grep -q 'unresolved review threads: 1' '$T/out' && jq -e '.stage==\"ci-wait\" and (.reviewWaitUntil==null)' '$CH' >/dev/null && ! grep -q 'awaiting-merge-approval' '$STUB_LOG'"

# 9. a non qualifying comment (older head) past the deadline: parks on timeout and names the bot as today.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="2020-01-01T00:00:00Z" STUB_PR_COMMENTS_JSON="[$(codex_comment old456 completed false 'chatgpt-codex-connector[bot]')]" run)
ok "DEV-619 (9) non qualifying comment past the deadline: parks on timeout, exit 5" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\" and (.reviewWaitUntil==null)' '$CH' >/dev/null"
ok "DEV-619 (9) timeout PR comment names the bot, head and limit" "grep -q 'chatgpt-codex-connector\\[bot\\] did not review head abc123 within 20 minutes' '$STUB_LOG'"

# 10. a failed comments read during the review wait leaves the bot missing: still waits, exit 7, names the read error.
set_rw_claim "$RW_CLAIM"
: > "$SF/logs/factory.jsonl"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$PUSH_RECENT" STUB_COMMENTS_FAIL_ON=2 STUB_PR_COMMENTS_JSON="[$(codex_comment abc123 completed false 'chatgpt-codex-connector[bot]')]" run)
ok "DEV-619 (10) failed comments read during the wait: still waits, exit 7, reviewWaitUntil recorded" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\" and (.reviewWaitUntil != null)' '$CH' >/dev/null"
ok "DEV-619 (10) the comments read error is named and the completed comment is not used" "grep -q 'could not read comments for head abc123 within 20 minutes: stub comments api failure' '$SF/logs/factory.jsonl' && ! grep -q 'reported its review complete' '$SF/logs/factory.jsonl' && ! grep -q 'awaiting-merge-approval' '$STUB_LOG'"

# 11. an unreadable head push time disables the usage-limit rule even with a recent bot usage-limit answer: still waits, exit 7.
set_rw_claim "$RW_CLAIM"
: > "$SF/logs/factory.jsonl"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED_FAIL=1 STUB_PR_COMMENTS_JSON="[$USAGE_AFTER]" run)
ok "DEV-619 (11) unreadable head push time with a usage limit answer: still waits, exit 7" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\" and (.reviewWaitUntil != null)' '$CH' >/dev/null"
ok "DEV-619 (11) the push time read error is named and the usage limit rule did not apply" "grep -q 'could not read head push time for head abc123 within 20 minutes: stub activity api failure' '$SF/logs/factory.jsonl' && ! grep -q 'stopped waiting for' '$SF/logs/factory.jsonl' && ! grep -q 'awaiting-merge-approval' '$STUB_LOG'"

# 12. a later comment with a state line for another commit does not hide an earlier completed comment for the head.
CODEX_BOT='chatgpt-codex-connector[bot]'
LATER_OTHER=$(codex_comment old456 completed false "$CODEX_BOT" "$COMMENT_LATER")
COMPLETED_HEAD=$(codex_comment abc123 completed false "$CODEX_BOT" "$COMMENT_LATER")
set_rw_claim "$RW_CLAIM"
: > "$SF/logs/factory.jsonl"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$PUSH_RECENT" STUB_PR_COMMENTS_JSON="[$COMPLETED_HEAD,$LATER_OTHER]" run)
ok "DEV-619 (12) a later state line for another commit does not hide a completed comment: parks, exit 5" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\"' '$CH' >/dev/null && grep -q 'reported its review complete' '$SF/logs/factory.jsonl'"

# 13. within one comment the last state line wins: a completed line followed by running still waits, exit 7.
MULTI_BODY=$(printf '%s\n%s\n%s' '<!-- codex-pull-request-review-summary -->' '<!-- codex-review-state:v1 {"code_review":{"commit_sha":"abc123","status":"completed"}} -->' '<!-- codex-review-state:v1 {"code_review":{"commit_sha":"abc123","status":"running"}} -->')
MULTI_COMMENT=$(jq -cn --arg a "$CODEX_BOT" --arg b "$MULTI_BODY" --arg c "$COMMENT_LATER" '{id:5,author:$a,authorIsBot:true,body:$b,createdAt:$c}')
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$PUSH_RECENT" STUB_PR_COMMENTS_JSON="[$MULTI_COMMENT]" run)
ok "DEV-619 (13) last state line wins within one comment: completed then running still waits, exit 7" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\"' '$CH' >/dev/null"

# 14. a bot comment that only discusses usage limits in the code is not the usage-limit answer: still waits, exit 7.
USAGE_DISCUSSION=$(jq -cn --arg a "$CODEX_BOT" --arg b 'This change handles usage limit responses and adds tests for usage limits in the code.' --arg c "$COMMENT_LATER" '{id:6,author:$a,authorIsBot:true,body:$b,createdAt:$c}')
set_rw_claim "$RW_CLAIM"
: > "$SF/logs/factory.jsonl"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$PUSH_RECENT" STUB_PR_COMMENTS_JSON="[$USAGE_DISCUSSION]" run)
ok "DEV-619 (14) a comment only mentioning usage limits in the code does not stop the wait: exit 7" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\"' '$CH' >/dev/null && ! grep -q 'stopped waiting for' '$SF/logs/factory.jsonl'"

set_rw_policy 'del(.merge.reviewWait) | .merge.allowBotMerge=true | .merge.mode="onApproval"'; set_rw_claim "$RW_CLAIM"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
