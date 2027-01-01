#!/bin/bash
# shellcheck disable=SC2034,SC2154
# tests/remediate-extra-review-suite.sh [REPO_DIR]
# Extra review rounds (DEV-759).
# Stubbed suite for bin/remediate.sh; uses the shared stubs and fixture in tests/remediate-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/remediate-lib.sh"

jq '.limits.maxRemediationAttempts=3 | .limits.maxClashRounds=10 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
echo "--- DEV-759: extra review rounds charge extraReviewRounds and not attempts, and keep their own limit"
dev759_claim_with_findings() { # STAGE ATTEMPTS [EXTRA_REVIEW]
  claim "$1" "$2"
  jq --argjson x "${3:-0}" '
    .extraReviewRounds=$x |
    .reviewApproved=false | .reviewPostedHead="def456" |
    .reviewRounds={
      pr:5, stop:false, stopReason:null, ownerQuestionAt:null, resumedAtRound:0,
      findings:[{id:"F1",blocking:true,text:"open finding",note:null,whyMissed:null,ownerChoice:null,firstRound:1,lastRound:4,status:"open",answer:null,rounds:[1,2,3,4]}],
      rounds:[
        {round:1,verdict:"CHANGES_REQUESTED",head:"h1",at:"2020-01-01T00:00:00Z",count:1,blocking:1,new:1,repeated:0,ids:["F1"]},
        {round:2,verdict:"CHANGES_REQUESTED",head:"h2",at:"2020-01-02T00:00:00Z",count:1,blocking:1,new:0,repeated:1,ids:["F1"]},
        {round:3,verdict:"CHANGES_REQUESTED",head:"h3",at:"2020-01-03T00:00:00Z",count:1,blocking:1,new:0,repeated:1,ids:["F1"]},
        {round:4,verdict:"CHANGES_REQUESTED",head:"h4",at:"2020-01-04T00:00:00Z",count:1,blocking:1,new:0,repeated:1,ids:["F1"]}
      ]}
  ' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  rm -f "$STUB_LINEAR_LABELS_FILE"
}
jq '.limits.maxRemediationAttempts=3 | .limits.maxClashRounds=10 | .limits.autoExtraReviewRounds=6 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
dev759_claim_with_findings review 3 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "DEV-759: at maxRemediationAttempts 3 an extra review round whose only blocker is unaddressed review findings starts a fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==3 and .extraReviewRounds==1 and .lastFixRoundKind==\"review\" and .lastFixRoundDispatch==\"disp-1\"' '$F' >/dev/null"
ok "DEV-759: the extra review round log names the extra review round kind and limits.autoExtraReviewRounds" "grep -q 'fix worker started for PR 5: blocker unaddressed factory review findings for the current head, round 1 of 6, extra review round, limit limits.autoExtraReviewRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

jq 'del(.limits.autoExtraReviewRounds)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
dev759_claim_with_findings review 0 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "DEV-759: with the key absent the same claim keeps today's real-problem round and charges attempts" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1 and (.extraReviewRounds // 0)==0 and .lastFixRoundKind==\"real\"' '$F' >/dev/null && grep -q 'round 1 of 3, real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

jq '.limits.autoExtraReviewRounds=6' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
dev759_claim_with_findings fix 0 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' run)
ok "DEV-759: a failing required check next to the findings keeps the round real and charges attempts" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1 and (.extraReviewRounds // 0)==0 and .lastFixRoundKind==\"real\"' '$F' >/dev/null && grep -q 'real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

dev759_claim_with_findings review 0 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "DEV-759: a base conflict next to the findings keeps the round real and charges attempts" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1 and (.extraReviewRounds // 0)==0 and .lastFixRoundKind==\"real\"' '$F' >/dev/null && grep -q 'real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

dev759_claim_with_findings review 0 6
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "DEV-759: an exhausted extraReviewRounds asks the owner naming limits.autoExtraReviewRounds and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && jq -e '.ownerAskedAt != null and .attempts==0 and .extraReviewRounds==6' '$F' >/dev/null && grep -q 'limits.autoExtraReviewRounds (6 of 6 extra review rounds used)' '$STUB_LOG' && grep -q 'left with the owner: limits.autoExtraReviewRounds (6 of 6 extra review rounds used)' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-759 F16: a person's change request next to open findings stays a real-problem round"
jq '.limits.maxRemediationAttempts=3 | .limits.maxClashRounds=10 | .limits.autoExtraReviewRounds=6 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
dev759_claim_with_findings review 3 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "DEV-759 F16: a person's change request next to open findings asks the owner under limits.maxRemediationAttempts at attempts 3 and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and (.extraReviewRounds // 0)==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

dev759_claim_with_findings review 0 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "DEV-759 F16: a person's change request next to open findings charges attempts and not extraReviewRounds" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1 and (.extraReviewRounds // 0)==0 and .lastFixRoundKind==\"real\"' '$F' >/dev/null && grep -q 'real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-759 F1: a failing or unreadable check at stage review is never an extra review round"
jq '.limits.maxRemediationAttempts=3 | .limits.autoExtraReviewRounds=6 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
dev759_claim_with_findings review 3 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' run)
ok "DEV-759 F1: a failing check at stage review with attempts 3 keeps the round real and asks the owner under limits.maxRemediationAttempts" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and (.extraReviewRounds // 0)==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
dev759_claim_with_findings review 0 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_FAIL=1 run)
ok "DEV-759 F1: an unreadable check read at stage review keeps the round real and charges attempts, not extraReviewRounds" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1 and (.extraReviewRounds // 0)==0 and .lastFixRoundKind==\"real\"' '$F' >/dev/null && grep -q 'round 1 of 3, real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-759 F2: a finished extra review round always goes on to its review, also the last one of the budget"
jq '.limits.maxRemediationAttempts=3 | .limits.autoExtraReviewRounds=6 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
claim fix 3
jq '.extraReviewRounds=6 | .dispatchId="disp-review-done" | .dispatchStage="fix" | .lastFixRoundKind="review" | .lastFixRoundDispatch="disp-review-done" | .reviewApproved=false | del(.reviewPostedHead, .reviewPostedAt)' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 run)
ok "DEV-759 F2: at extraReviewRounds 6 of 6 a finished extra round moves on to review with no owner ask" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && ! grep -q 'linear comment add ENG-1' '$STUB_LOG' && ! grep -q 'linear label add ENG-1 --label needs-human' '$STUB_LOG' && grep -q 'moved ENG-1 to stage review' '$T/log/out' && jq -e '.stage==\"review\" and .attempts==3 and .extraReviewRounds==6 and (.ownerAskedAt // null)==null' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

claim fix 3
jq '.extraReviewRounds=6 | .extraReviewRetries=3 | .dispatchId="disp-review-done" | .dispatchStage="fix" | .lastFixRoundKind="review" | .lastFixRoundDispatch="disp-review-done" | .reviewApproved=false | del(.reviewPostedHead, .reviewPostedAt)' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 run)
ok "DEV-759 F3: at extraReviewRetries 3 of 3 a finished extra round asks the owner naming retries and limits.maxRemediationAttempts, not used up review rounds" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 extra review round retries used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .extraReviewRounds==6 and .extraReviewRetries==3' '$F' >/dev/null && ! grep -q 'extra review rounds used' '$STUB_LOG'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-759 F2: a failed first owner ask keeps its round kind and text on retry"
claim fix 3
jq '.extraReviewRounds=6 | .extraReviewRetries=3 | .dispatchId="disp-review-done" | .dispatchStage="fix" | .lastFixRoundKind="review" | .lastFixRoundDispatch="disp-review-done" | .reviewApproved=false | del(.reviewPostedHead, .reviewPostedAt)' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_LINEAR_COMMENT_FAIL=1 run)
ok "DEV-759 F2: a failed first delivery records ownerAskKind review-retry with the comment still pending and no ownerAskedAt" "[ $rc = 0 ] && jq -e '.ownerAskKind==\"review-retry\" and .ownerAskCommentPending==true and .ownerAskLabelPending==false and (.ownerAskedAt // null)==null' '$F' >/dev/null"
# shellcheck disable=SC2034 # read by the ok eval string below
FIRST_RETRY_TEXT=$(grep '^orca linear comment add ENG-1' "$STUB_LOG" | head -1)
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 run)
ok "DEV-759 F2: the retry sends the same extra review round retries text as the first try, not 0 of 3 fix rounds" "[ $rc = 0 ] && jq -e '.ownerAskedAt != null and .ownerAskKind==\"review-retry\"' '$F' >/dev/null && [ -n \"\$FIRST_RETRY_TEXT\" ] && [ \"\$(grep '^orca linear comment add ENG-1' '$STUB_LOG' | head -1)\" = \"\$FIRST_RETRY_TEXT\" ] && grep -q 'limits.maxRemediationAttempts (3 of 3 extra review round retries used)' '$STUB_LOG' && ! grep -q '0 of 3 fix rounds used' '$STUB_LOG'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-759 F1/F3: an open thread is a non-review blocker and a proven failed review start charges nothing"
dev759_claim_with_findings review 0 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "DEV-759 F1: an unresolved review thread next to the findings keeps the round real and charges attempts" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1 and (.extraReviewRounds // 0)==0 and .lastFixRoundKind==\"real\"' '$F' >/dev/null && grep -q 'real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
dev759_claim_with_findings review 3 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_WORKER_START_RAW='{"ok":false,"error":{"message":"clear start failure"}}' STUB_WORKER_START_RC=1 run)
ok "DEV-759 F3: a proven failed review start clears pending and charges no counter" "[ $rc = 0 ] && jq -e '.attempts==3 and (.extraReviewRounds // 0)==0 and (has(\"fixStartPending\")|not) and (has(\"lastFixRoundKind\")|not)' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
dev759_claim_with_findings review 0 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_WORKER_START_RAW='{"ok":false,"result":{"dispatchId":"disp-review-unknown","state":"outcome_unknown","failedStage":"turn_start","lastError":"start outcome not observed"}}' STUB_WORKER_START_RC=1 run)
ok "DEV-759 F3: an unknown review start leaves the review fixStartPending with no charge yet" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and .dispatchId==\"disp-review-unknown\" and .fixStartPending.roundKind==\"review\" and (.extraReviewRounds // 0)==0 and .attempts==0' '$F' >/dev/null"
bash -c '. "$1/bin/lib.sh"; apply_fix_start_update ENG-1 fix disp-review-unknown; apply_fix_start_update ENG-1 fix disp-review-unknown' _ "$SFT" >/dev/null 2>&1
ok "DEV-759 F3: adoption of the unknown review start charges extraReviewRounds once and removes the pending record" "jq -e '.lastFixRoundKind==\"review\" and .lastFixRoundDispatch==\"disp-review-unknown\" and .extraReviewRounds==1 and .attempts==0 and (has(\"fixStartPending\")|not)' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-759 F6: a review round needs an open factory finding from the latest changes-requested review"
make_review_record_after_approved() {
  jq '
    .reviewApproved=false | .reviewPostedHead="def456" |
    .reviewRounds={
      pr:5, stop:false, stopReason:null, ownerQuestionAt:null, resumedAtRound:0,
      findings:[{id:"F1",blocking:true,text:"open finding",note:null,whyMissed:null,ownerChoice:null,firstRound:1,lastRound:3,status:"open",answer:null,rounds:[1,2,3]}],
      rounds:[
        {round:1,verdict:"CHANGES_REQUESTED",head:"h1",at:"2020-01-01T00:00:00Z",count:1,blocking:1,new:1,repeated:0,ids:["F1"]},
        {round:2,verdict:"CHANGES_REQUESTED",head:"h2",at:"2020-01-02T00:00:00Z",count:1,blocking:1,new:0,repeated:1,ids:["F1"]},
        {round:3,verdict:"CHANGES_REQUESTED",head:"h3",at:"2020-01-03T00:00:00Z",count:1,blocking:1,new:0,repeated:1,ids:["F1"]},
        {round:4,verdict:"APPROVED",head:"h4",at:"2020-01-04T00:00:00Z",count:0,blocking:0,new:0,repeated:0,ids:[]}
      ]}
  ' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  rm -f "$STUB_LINEAR_LABELS_FILE"
}
claim review 0
make_review_record_after_approved
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HEAD_SHA=def456 run)
ok "DEV-759 F6: a bot thread after an APPROVED review is a real round charging attempts, not extraReviewRounds" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1 and (.extraReviewRounds // 0)==0 and .lastFixRoundKind==\"real\"' '$F' >/dev/null && grep -q 'real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim review 0
make_review_record_after_approved
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=def456 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "DEV-759 F6: a person's change request after an APPROVED review is a real round charging attempts, not extraReviewRounds" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1 and (.extraReviewRounds // 0)==0 and .lastFixRoundKind==\"real\"' '$F' >/dev/null && grep -q 'real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim review 0
jq '
  .reviewApproved=false | .reviewPostedHead="def456" |
  .reviewRounds={
    pr:5, stop:false, stopReason:null, ownerQuestionAt:null, resumedAtRound:0,
    findings:[{id:"F1",blocking:true,text:"closed finding",note:null,whyMissed:null,ownerChoice:null,firstRound:1,lastRound:3,status:"closed",answer:"fixed - done",rounds:[1,2,3]}],
    rounds:[
      {round:1,verdict:"CHANGES_REQUESTED",head:"h1",at:"2020-01-01T00:00:00Z",count:1,blocking:1,new:1,repeated:0,ids:["F1"]},
      {round:2,verdict:"CHANGES_REQUESTED",head:"h2",at:"2020-01-02T00:00:00Z",count:1,blocking:1,new:0,repeated:1,ids:["F1"]},
      {round:3,verdict:"CHANGES_REQUESTED",head:"h3",at:"2020-01-03T00:00:00Z",count:1,blocking:1,new:0,repeated:1,ids:["F1"]}
    ]}
' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HEAD_SHA=def456 run)
ok "DEV-759 F6: a latest changes-requested review with no open factory finding does not qualify as an extra review round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1 and (.extraReviewRounds // 0)==0 and .lastFixRoundKind==\"real\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-759 F3: one lost review worker does not spend the six extra review fix rounds"
jq '.limits.maxRemediationAttempts=3 | .limits.maxClashRounds=10 | .limits.autoExtraReviewRounds=6 | .limits.maxReviewRounds=3 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
dev759_claim_with_findings review 3 1
NOW_F3=$(date -u +%FT%TZ)
jq --arg n "$NOW_F3" '.lastFixRoundKind="review" | .lastFixRoundDispatch="disp-review-done" | .dispatchId="disp-dead-review" | .dispatchStage="review" | .stageStartedAt=$n | .updatedAt=$n' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
reset_env
rc=0; GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/recover-f3-six" 2>&1 || rc=$?
ok "DEV-759 F3: recover relaunches the lost review worker on extraReviewRetries and leaves extraReviewRounds at 1" "[ $rc = 0 ] && grep -q 'resumed ENG-1 at review' '$T/log/recover-f3-six' && jq -e '.stage==\"review\" and .extraReviewRounds==1 and .extraReviewRetries==1 and .attempts==3' '$F' >/dev/null"
f3_ok=1; f3_starts=0
for _i in 2 3 4 5 6; do
  jq '.stage="review" | del(.dispatchId, .dispatchStage, .lastFixRoundKind, .lastFixRoundDispatch, .ownerAskedAt, .ownerAskBlocker, .ownerAskLabelPending, .ownerAskCommentPending, .ownerAskLimitKey, .factoryReleaseReason) | .reviewApproved=false | .reviewPostedHead="def456"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  "$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
  rm -f "$STUB_LINEAR_LABELS_FILE"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
  rc=$(STUB_UNRESOLVED_THREADS=0 run)
  if [ "$rc" = 0 ] && [ "$(grep -c '^orca orchestration worker-start' "$STUB_LOG")" = 1 ] && jq -e '.stage=="fix" and .extraReviewRetries==0' "$F" >/dev/null; then
    f3_starts=$((f3_starts+1))
  else
    f3_ok=0
  fi
done
ok "DEV-759 F3: with the key at 6 and one lost review worker, all six extra review fix rounds start and none asks the owner" "[ $f3_ok = 1 ] && [ $f3_starts = 5 ] && jq -e '.extraReviewRounds==6 and .extraReviewRetries==0 and (.ownerAskedAt // null)==null' '$F' >/dev/null && ! grep -q 'linear comment add ENG-1' '$STUB_LOG'"

echo "--- DEV-759 F3: real scripts through a fourth review, extra fix, lost review and lost merge keep every counter right"
cp "$SFT/bin/merge.sh" "$T/merge.real759"
printf 'QA: PASS\n' > "$T/wf759-qa.md"
printf 'No findings.\n' > "$T/wf759-approved.md"
workflow_state_ok() { # LABEL ATTEMPTS EXTRA_REVIEW REREVIEW_RETRIES
  ok "DEV-759 workflow $1" "jq -e --argjson a '$2' --argjson x '$3' --argjson r '$4' '.attempts==\$a and (.extraReviewRounds // 0)==\$x and (.extraReviewRetries // 0)==\$r' '$F' >/dev/null"
}
jq '.limits.maxRemediationAttempts=3 | .limits.maxClashRounds=10 | .limits.autoExtraReviewRounds=6 | .limits.maxReviewRounds=3 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
for A in 3 1; do
  rm -rf "$SFT/state/claims/test-app/ENG-1"
  claim review "$A"
  "$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1 || true
  setup_ok=1
  for i in 1 2 3; do
    printf 'FINDING 1 [blocking]: Workflow finding %s\n' "$i" > "$T/wf759-$i.md"
    reset_env
    rc=0; "$SFT/bin/review-comment.sh" ENG-1 5 CHANGES_REQUESTED "$T/wf759-$i.md" "$T/wf759-qa.md" reviewer-model qa-model > "$T/log/wf$A-setup$i" 2>&1 || rc=$?
    [ "$rc" = 0 ] || setup_ok=0
  done
  ok "DEV-759 workflow attempts $A setup: three changes-requested reviews are recorded with no stop" "[ $setup_ok = 1 ] && jq -e '.reviewRounds.stop==false and ([.reviewRounds.rounds[] | select(.verdict==\"CHANGES_REQUESTED\")] | length)==3' '$F' >/dev/null"
  workflow_state_ok "attempts $A setup counts: attempts $A extraReviewRounds 0 extraReviewRetries 0" "$A" 0 0

  printf 'FINDING 1 [blocking]: Workflow finding 4\n' > "$T/wf759-4.md"
  reset_env
  rc=0; "$SFT/bin/review-comment.sh" ENG-1 5 CHANGES_REQUESTED "$T/wf759-4.md" "$T/wf759-qa.md" reviewer-model qa-model > "$T/log/wf$A-step1" 2>&1 || rc=$?
  ok "DEV-759 workflow attempts $A step 1: fourth changes-requested review starts an extra round without stopping" "[ $rc = 0 ] && grep -q 'changesRequested=4' '$T/log/wf$A-step1' && jq -e '.reviewRounds.stop==false and ([.reviewRounds.rounds[] | select(.verdict==\"CHANGES_REQUESTED\")] | length)==4' '$F' >/dev/null"
  workflow_state_ok "attempts $A step 1 counts: attempts $A extraReviewRounds 0 extraReviewRetries 0" "$A" 0 0

  prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
  rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' run)
  ok "DEV-759 workflow attempts $A step 2: remediate starts an extra fix worker charging extraReviewRounds only" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .lastFixRoundKind==\"review\" and .lastFixRoundDispatch==\"disp-1\"' '$F' >/dev/null && grep -q 'extra review round, limit limits.autoExtraReviewRounds' '$SFT/logs/factory.jsonl'"
  workflow_state_ok "attempts $A step 2 counts: attempts $A extraReviewRounds 1 extraReviewRetries 0" "$A" 1 0
  "$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1 || true

  reset_env
  rc=0; "$SFT/bin/run.sh" ENG-1 review stub/a > "$T/log/wf$A-step3" 2>&1 || rc=$?
  ok "DEV-759 workflow attempts $A step 3: a review worker starts at stage review with no prNumber on the claim" "[ $rc = 0 ] && jq -e '.stage==\"review\" and .dispatchId==\"disp-1\" and (has(\"prNumber\")|not) and .reviewApproved==false' '$F' >/dev/null && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
  workflow_state_ok "attempts $A step 3 counts: attempts $A extraReviewRounds 1 extraReviewRetries 0" "$A" 1 0

  reset_env
  prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
  rc=0; GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/wf$A-step4" 2>&1 || rc=$?
  ok "DEV-759 workflow attempts $A step 4: recover relaunches the lost review worker on extraReviewRetries" "[ $rc = 0 ] && grep -q 'resumed ENG-1 at review' '$T/log/wf$A-step4' && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
  workflow_state_ok "attempts $A step 4 counts: attempts $A extraReviewRounds 1 extraReviewRetries 1" "$A" 1 1

  reset_env
  rc=0; "$SFT/bin/review-comment.sh" ENG-1 5 APPROVED "$T/wf759-approved.md" "$T/wf759-qa.md" reviewer-model qa-model > "$T/log/wf$A-step5" 2>&1 || rc=$?
  ok "DEV-759 workflow attempts $A step 5: the re-review approves the pull request" "[ $rc = 0 ] && jq -e '.reviewApproved==true and .reviewPostedHead==\"def456\" and .reviewRounds.rounds[-1].verdict==\"APPROVED\"' '$F' >/dev/null"
  workflow_state_ok "attempts $A step 5 counts: attempts $A extraReviewRounds 1 extraReviewRetries 1" "$A" 1 1

  cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
echo "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
  chmod +x "$SFT/bin/merge.sh"
  reset_env
  prlist '[{"number":5,"state":"open","title":"t","headSha":"def456","mergeable":"clean"}]'
  rc=0; GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/wf$A-step6" 2>&1 || rc=$?
  cp "$T/merge.real759" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
  ok "DEV-759 workflow attempts $A step 6: recover continues the approved extra round by restarting merge on extraReviewRetries" "[ $rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/wf$A-step6'"
  workflow_state_ok "attempts $A step 6 counts: attempts $A extraReviewRounds 1 extraReviewRetries 2" "$A" 1 2
done

# restore the policy expected by the DEV-757 suite (no extra review rounds configured)

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
