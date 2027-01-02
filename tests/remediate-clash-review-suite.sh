#!/bin/bash
# shellcheck disable=SC2034,SC2154
# tests/remediate-clash-review-suite.sh [REPO_DIR]
# Stale and hand-started clash reviews.
# Stubbed suite for bin/remediate.sh; uses the shared stubs and fixture in tests/remediate-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/remediate-lib.sh"

jq '.limits.maxRemediationAttempts=3 | .limits.maxClashRounds=10 | del(.limits.autoExtraReviewRounds) | .limits.maxReviewRounds=3 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
echo "--- DEV-757: a stale review after a finished clash round starts a new review on the clash counter"
cp "$SFT/bin/clear-approval.sh" "$SFT/bin/clear-approval.sh.real"
cat > "$SFT/bin/clear-approval.sh" <<'EOS'
#!/bin/bash
if [ "$1" != "--dry" ]; then
  printf 'clear-approval lock %s args %s\n' "$("$HOME/.orca/software-factory/bin/lock.sh" show pr-5 2>/dev/null || true)" "$*" >> "$STUB_LOG"
fi
exec bash "$HOME/.orca/software-factory/bin/clear-approval.sh.real" "$@"
EOS
chmod +x "$SFT/bin/clear-approval.sh"


stale_clash_claim
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "a stale review after a finished clash round starts a review worker, asks no owner question and leaves attempts at 3" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && ! grep -q 'orca linear comment add' '$STUB_LOG' && ! grep -q 'orca linear label add ENG-1 --label needs-human' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==1 and .staleReviewPending==true' '$F' >/dev/null"
ok "the real clear-approval.sh ran once under the pr-5 lock and released it" "[ \$(grep -c '^clear-approval lock fix-ENG-1 args ENG-1 5$' '$STUB_LOG') = 1 ] && ! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1 && ! grep -qx merge-approved '$STUB_LABELS_FILE'"

stale_clash_claim '.lastFixRoundKind="real"'
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "the same stale review after a recorded real round still asks the owner under limits.maxRemediationAttempts" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashRounds==1' '$F' >/dev/null"

stale_clash_claim '.reviewRounds={pr:5,stop:false,ownerQuestionAt:null,findings:[{"id":"F1","blocking":true,"status":"open"}],rounds:[{"round":1,"verdict":"CHANGES_REQUESTED"}]}'
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "the same stale review with an open blocking finding is still a real-problem round and asks the owner" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashRounds==1' '$F' >/dev/null"

stale_clash_claim
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=1 run)
ok "a stale review together with an unresolved review thread is still a real-problem round and asks the owner" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashRounds==1' '$F' >/dev/null"

stale_clash_claim
cp "$F" "$T/stale-clash-dry-before"
cp "$STUB_LABELS_FILE" "$T/stale-clash-dry-labels-before"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run_dry)
ok "the dry run on a stale clash review prints the WOULD review line and changes nothing" "[ $rc = 0 ] && grep -q 'WOULD move ENG-1 to stage review' '$T/log/out' && ! grep -q '^clear-approval lock' '$STUB_LOG' && cmp -s '$F' '$T/stale-clash-dry-before' && cmp -s '$STUB_LABELS_FILE' '$T/stale-clash-dry-labels-before' && [ ! -s '$SFT/logs/factory.jsonl' ]"
cp "$SFT/bin/clear-approval.sh.real" "$SFT/bin/clear-approval.sh"; chmod +x "$SFT/bin/clear-approval.sh"; rm -f "$SFT/bin/clear-approval.sh.real"

echo "--- DEV-757: a hand-started fix after a proven clash is a clash round when it finishes"

hand_clash_claim
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "a hand-started fix for a head recorded in clashCountedHead starts a review, asks nothing and keeps attempts at 3" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && ! grep -q 'orca linear comment add' '$STUB_LOG' && ! grep -q 'orca linear label add ENG-1 --label needs-human' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==1 and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-hand\" and (has(\"clashCountedHead\")|not)' '$F' >/dev/null"
ok "the hand-started clash round is logged for the audit trail" "grep -q 'hand-started clash round for PR 5' '$SFT/logs/factory.jsonl'"

hand_clash_claim
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=othersha STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "a hand-started fix with a mismatching merge base stays real and asks the owner under limits.maxRemediationAttempts" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashCountedHead==\"oldhead\"' '$F' >/dev/null"

hand_clash_claim
rc=$(STUB_COMPARE_OK=0 STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "a hand-started fix whose merge base read fails stays real and asks the owner" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashCountedHead==\"oldhead\"' '$F' >/dev/null"

hand_clash_claim '.lastFixRoundKind="real" | .lastFixRoundDispatch="disp-real" | .dispatchId="disp-real"'
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "a hand-started looking fix with a recorded real round stays real and asks the owner" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashRounds==1' '$F' >/dev/null"

hand_clash_claim '.dispatchId="disp-rc-hand" | .dispatchStage="root-cause" | .attempts=2 | .clashCountedHead="def456" | .fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}] | .rootCause={pr:5,tries:1,dispatch:"disp-rc-hand",startedAt:"2026-01-01T00:00:00Z"}'
rc=$(STUB_WORKER_SHOW_STATE=succeeded STUB_COMPARE_OK=1 STUB_MERGE_BASE=def456 STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "a finished root-cause hand-on with clashCountedHead set is not a hand-started clash round and writes no clash kind" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && ! grep -q 'hand-started clash round for PR 5' '$SFT/logs/factory.jsonl' && jq -e '.stage==\"review\" and .attempts==2 and .clashRounds==1 and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null"

hand_clash_claim '.reviewApproved=true | .reviewPostedHead="def456"'
cp "$SFT/bin/merge.sh" "$T/merge.sh.real4"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
cp "$T/merge.sh.real4" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
ok "an approved-for-the-current-head hand-started clash variant continues the merge queue and clears clashCountedHead with the clash round" "[ $rc = 0 ] && grep -q 'continued merge queue for ENG-1 PR 5' '$T/log/out' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==2 and (has(\"clashCountedHead\")|not)' '$F' >/dev/null"

echo "--- DEV-757 review fixes: round record spending, stale clash edge cases and proof clearing"
finish_clash_claim true def456
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
cp "$SFT/bin/merge.sh" "$T/merge.sh.real-f1"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
cp "$T/merge.sh.real-f1" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
ok "F1: a finished clash round counted on merge continuation spends lastFixRoundKind and lastFixRoundDispatch in the same write" "[ $rc = 0 ] && grep -q 'continued merge queue for ENG-1 PR 5' '$T/log/out' && jq -e '.attempts==3 and .clashRounds==2 and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null"

hand_clash_stale_claim() {
  hand_clash_claim
  jq '.awaitingDiffSha="oldsha0000000000" | .reviewApproved=false' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  printf 'merge-approved\n' > "$STUB_LABELS_FILE"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
}
hand_clash_stale_claim
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F3: a proven hand-started clash fix whose push left the owner approval stale starts a review on the clash counter and clears the stale label" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && ! grep -q 'orca linear comment add' '$STUB_LOG' && ! grep -qx merge-approved '$STUB_LABELS_FILE' && grep -qx awaiting-merge-approval '$STUB_LABELS_FILE' && jq -e '.attempts==3 and .clashRounds==1 and (has(\"clashCountedHead\")|not) and .staleReviewPending==true' '$F' >/dev/null"

stale_clash_claim
prlist "[$(entry 5 factory/ENG-1 '[]' conflict def456)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F4: a stale review next to a new conflict after a finished clash round stays a real-problem round and asks the owner under limits.maxRemediationAttempts" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashRounds==1' '$F' >/dev/null"

stale_clash_claim
rc=$(STUB_PR_LABEL_REMOVE_FAIL=1 STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F5: a stale clash approval clear that cannot be confirmed by re-reading the claim and label skips the review and logs one line" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'moved ENG-1 to stage review' '$T/log/out' && [ \$(grep -c 'could not confirm the stale review or approval state' '$SFT/logs/factory.jsonl') = 1 ] && grep -qx merge-approved '$STUB_LABELS_FILE' && jq -e '.attempts==3 and .clashRounds==1 and (.staleReviewPending // false)==false and (has(\"clashCountedHead\")|not)' '$F' >/dev/null"

stale_clash_claim '.clashRounds=10'
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F7: a stale clash approval at limits.maxClashRounds is cleared before the owner question on the finished-fix path" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxClashRounds (10 of 10 base branch repair rounds used)' '$STUB_LOG' && ! grep -qx merge-approved '$STUB_LABELS_FILE' && grep -qx awaiting-merge-approval '$STUB_LABELS_FILE' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashRounds==10 and .staleReviewPending==true' '$F' >/dev/null"

cp "$SFT/bin/run.sh" "$T/run.sh.real-f2"
cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
exit "${STUB_RUN_RC:-5}"
EOS
chmod +x "$SFT/bin/run.sh"
hand_clash_claim
rc=$(STUB_RUN_RC=5 STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F2: a busy stage review start (exit 5) keeps the clashCountedHead proof and the clash kind for the fix dispatch" "[ $rc = 0 ] && grep -q 'stage review busy' '$T/log/out' && ! grep -q 'orca linear comment add' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==1 and .clashCountedHead==\"oldhead\" and .stage==\"fix\" and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-hand\" and .dispatchId==\"disp-hand\" and .dispatchStage==\"fix\"' '$F' >/dev/null"
hand_clash_claim
rc=$(STUB_RUN_RC=143 STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F2: a signal-killed review start keeps the claim at stage fix with the clash kind and proof" "[ $rc = 0 ] && grep -q 'stage review start result unknown (killed by signal, exit 143' '$T/log/out' && jq -e '.attempts==3 and .clashRounds==1 and .clashCountedHead==\"oldhead\" and .stage==\"fix\" and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-hand\" and .dispatchId==\"disp-hand\" and .dispatchStage==\"fix\"' '$F' >/dev/null"
hand_clash_claim
rc=$(STUB_RUN_RC=1 STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F2: a failed stage review start charges clashRounds once and keeps the clashCountedHead proof and the clash kind for the fix dispatch" "[ $rc = 0 ] && grep -q 'failed to start a review worker' '$T/log/out' && jq -e '.attempts==3 and .clashRounds==2 and .clashCountedHead==\"oldhead\" and .stage==\"fix\" and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-hand\" and .dispatchId==\"disp-hand\" and .dispatchStage==\"fix\"' '$F' >/dev/null"
cp "$T/run.sh.real-f2" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"

cp "$SFT/bin/review-stage.sh" "$T/review-stage.sh.real-f2"
cat > "$SFT/bin/review-stage.sh" <<'EOS'
#!/bin/bash
exit "${STUB_REVIEW_RC:-5}"
EOS
chmod +x "$SFT/bin/review-stage.sh"
jq '.stageRouting.codeReviewer="bot"' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
for _bot_case in 5 1; do
  hand_clash_claim
  rc=$(STUB_REVIEW_RC="$_bot_case" STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
  case "$_bot_case" in
    5) ok "F2: a busy bot review request without starting a review keeps the claim at stage fix with the clash kind and proof" "[ $rc = 0 ] && grep -q 'bot review busy' '$T/log/out' && jq -e '.attempts==3 and .clashRounds==1 and .clashCountedHead==\"oldhead\" and .stage==\"fix\" and ((.onHold // false)==false) and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-hand\" and .dispatchId==\"disp-hand\" and .dispatchStage==\"fix\"' '$F' >/dev/null";;
    1) ok "F2: a failed bot review request charges clashRounds once and keeps the clashCountedHead proof and the clash kind for the fix dispatch" "[ $rc = 0 ] && grep -q 'failed to request a bot review' '$T/log/out' && jq -e '.attempts==3 and .clashRounds==2 and .clashCountedHead==\"oldhead\" and .stage==\"fix\" and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-hand\" and .dispatchId==\"disp-hand\" and .dispatchStage==\"fix\"' '$F' >/dev/null";;
  esac
done
cp "$T/review-stage.sh.real-f2" "$SFT/bin/review-stage.sh"; chmod +x "$SFT/bin/review-stage.sh"
jq 'del(.stageRouting.codeReviewer)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"

echo "--- DEV-757 review fix: a later hand-started fix does not inherit the clash kind left by an unconfirmed review start"
cp "$SFT/bin/run.sh" "$T/run.sh.real-after-clash"
printf '#!/bin/bash\nexit 1\n' > "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
hand_clash_claim
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "setup: the failed review start leaves the clash kind from the hand-started clash round" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-hand\" and .clashCountedHead==\"oldhead\"' '$F' >/dev/null"
cp "$T/run.sh.real-after-clash" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
prlist "[$(entry 5 factory/ENG-1 '[]' clean newhead)]"
rm -f "$STUB_LINEAR_LABELS_FILE"
STUB_HEAD_SHA=newhead STUB_DIFF_TEXT='diff --git a b' STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 "$SFT/bin/run.sh" ENG-1 fix stub/a > "$T/log/after-clash-hand-fix" 2>&1; rc=$?
ok "a later hand-started fix on another head clears the old clash kind and the mismatching clash proof" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and .dispatchStage==\"fix\" and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not) and (has(\"clashCountedHead\")|not)' '$F' >/dev/null"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=newhead STUB_UNRESOLVED_THREADS=0 run)
ok "the later hand-started fix finishes as a real-problem round and asks the owner under attempts, not the clash kind" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashRounds==2' '$F' >/dev/null"

echo "--- DEV-757 round 3 F1: a proven hand-started clash review keeps counting as a clash round after approval"
hand_clash_claim
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456 | jq -c '. + {state:"open"}')]"
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F1 hand: a proven hand start writes the clash round record with the fix dispatch in the write that spends clashCountedHead" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && ! grep -q 'orca linear comment add' '$STUB_LOG' && jq -e '.stage==\"review\" and .attempts==3 and .clashRounds==1 and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-hand\" and (has(\"clashCountedHead\")|not)' '$F' >/dev/null"
post_review_verdict worker
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1 || true
cp "$SFT/bin/merge.sh" "$T/merge.sh.real-f1-hand"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
reset_env
STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/recover-f1-hand" 2>&1; rrc=$?
for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
cp "$T/merge.sh.real-f1-hand" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
ok "F1 hand: recover before merge.sh counts clashRounds and runs merge.sh without releasing at attempts 3" "[ $rrc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-f1-hand' && ! grep -q 'released ENG-1' '$T/log/recover-f1-hand' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==2 and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null"

cp "$SFT/bin/review-stage.sh" "$T/review-stage.sh.real-f1-bot"
printf '#!/bin/bash\nexit 0\n' > "$SFT/bin/review-stage.sh"; chmod +x "$SFT/bin/review-stage.sh"
jq '.stageRouting.codeReviewer="bot"' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
hand_clash_claim
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F1 hand: a started bot review writes the same clash round record for the fix dispatch and spends the proof" "[ $rc = 0 ] && grep -q 'requested bot review for ENG-1 PR 5' '$T/log/out' && jq -e '.attempts==3 and .clashRounds==1 and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-hand\" and (has(\"clashCountedHead\")|not)' '$F' >/dev/null"
cp "$T/review-stage.sh.real-f1-bot" "$SFT/bin/review-stage.sh"; chmod +x "$SFT/bin/review-stage.sh"
jq 'del(.stageRouting.codeReviewer)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"

echo "--- DEV-757 review round 2 F11: a started clash review waits for its verdict on both routes"
f11_route_sweeps() { # ROUTE
  local route=$1 tag="$1" rc
  if [ "$route" = bot ]; then
    jq '.stageRouting.codeReviewer="bot"' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
  else
    jq 'del(.stageRouting.codeReviewer)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
  fi
  stale_clash_claim
  prlist "[$(entry 5 factory/ENG-1 '[]' clean def456 | jq -c '. + {state:"open"}')]"
  rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
  if [ "$route" = bot ]; then
    ok "$tag sweep 1: starts one bot review for the new head with no owner question" "[ $rc = 0 ] && grep -q 'requested bot review for ENG-1 PR 5' '$T/log/out' && grep -q '^orca orchestration send ' '$STUB_LOG' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'orca linear comment add\|orca linear label add' '$STUB_LOG'"
  else
    ok "$tag sweep 1: starts one review worker for the new head with no owner question" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && ! grep -q 'orca linear comment add\|orca linear label add' '$STUB_LOG'"
  fi
  ok "$tag sweep 1: leaves attempts and clashRounds alone and records the review-start head" "jq -e '.stage==\"review\" and .attempts==3 and .clashRounds==1 and .staleReviewPending==true and .staleReviewStartedHead==\"def456\"' '$F' >/dev/null"
  rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
  ok "$tag sweep 2: nothing is asked, started or counted" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q '^orca orchestration send ' '$STUB_LOG' && ! grep -q 'orca linear comment add' '$STUB_LOG' && ! grep -q 'orca linear label add' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==1 and .stage==\"review\"' '$F' >/dev/null"
  ok "$tag sweep 2: prints exactly one skip line" "[ \$(grep -c '^skip ENG-1 PR 5: ' '$T/log/out') = 1 ]"
  if [ "$route" = bot ]; then
    jq 'del(.stageRouting.codeReviewer)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
  fi
}
for route in worker bot; do f11_route_sweeps "$route"; done

echo "--- DEV-757 review round 2 F11: a new head after the started review and a stale approval with no running review stay real blockers"
stale_clash_claim
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456 | jq -c '. + {state:"open"}')]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
prlist "[$(entry 5 factory/ENG-1 '[]' clean ccc333 | jq -c '. + {state:"open"}')]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=ccc333 STUB_UNRESOLVED_THREADS=0 run)
ok "F11 new head after the review started: still a real blocker and the owner is asked at attempts 3" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==1 and .ownerAskedAt != null and .stage==\"review\"' '$F' >/dev/null"

claim review 3
jq '.prNumber=5 | .clashRounds=1 | .reviewApproved=false | .staleReviewPending=true |
    .awaitingDiffSha="oldsha0000000000" | .dispatchId="disp-old" | .dispatchStage="fix" |
    .lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-old"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456 | jq -c '. + {state:"open"}')]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F11 a stale approval with no running review stays a real blocker and asks the owner at attempts 3" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==1 and .ownerAskedAt != null' '$F' >/dev/null"

echo "--- DEV-757 round 3 F10: a new owner approval after a busy start is accepted"
cp "$SFT/bin/run.sh" "$T/run.sh.real-f10"
printf '#!/bin/bash\nexit 5\n' > "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
stale_clash_claim
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F10 recorded clash busy sweep clears the old approval and leaves the clash counts at 3 and 1" "[ $rc = 0 ] && grep -q 'stage review busy' '$T/log/out' && ! grep -q 'could not confirm the stale review or approval state' '$SFT/logs/factory.jsonl' && jq -e '.attempts==3 and .clashRounds==1 and .staleReviewPending==true and .stage==\"fix\"' '$F' >/dev/null && ! grep -qx merge-approved '$STUB_LABELS_FILE'"
cp "$T/run.sh.real-f10" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F10 recorded clash: a real new owner approval while waiting is accepted and starts the review without a counter move" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && ! grep -q 'orca linear comment add' '$STUB_LOG' && ! grep -q 'could not confirm the stale review or approval state' '$SFT/logs/factory.jsonl' && grep -qx merge-approved '$STUB_LABELS_FILE' && jq -e '.attempts==3 and .clashRounds==1 and .stage==\"review\"' '$F' >/dev/null"


echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
