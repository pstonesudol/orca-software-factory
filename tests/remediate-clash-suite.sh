#!/bin/bash
# shellcheck disable=SC2034,SC2154
# tests/remediate-clash-suite.sh [REPO_DIR]
# Clash rounds and limits.
# Stubbed suite for bin/remediate.sh; uses the shared stubs and fixture in tests/remediate-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/remediate-lib.sh"

echo "--- 52: DEV-741 clash-only rounds use limits.maxClashRounds and leave real-problem attempts unchanged"
cp "$SFT/intake-policy.json" "$T/pol.before-741"
jq '.limits.maxRemediationAttempts=3 | .limits.maxClashRounds=10' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"

# AC 1 and AC 2, and AC 6 on a claim without the new field.
claim released 3
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "three used attempts plus a conflict-only blocker starts one fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
ok "the conflict-only round asks no owner question" "! grep -q 'linear comment add' '$STUB_LOG' && ! grep -q 'linear label add' '$STUB_LOG'"
ok "the conflict-only round leaves attempts at 3 and writes clashRounds 1" "jq -e '.attempts==3 and .clashRounds==1 and .stage==\"fix\"' '$F' >/dev/null"
ok "the start log names the clash round kind and limits.maxClashRounds" "grep -q 'fix worker started for PR 5: blocker a conflict with the base branch, round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
ok "the conflict-only round does not add a journaled attempt" "! find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' 2>/dev/null | grep -q ."
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# Dry run also names the clash kind and limit.
claim released 3
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run_dry)
ok "the dry run names the clash round kind and limits.maxClashRounds" "[ $rc = 0 ] && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$T/log/out'"

# AC 3: three used attempts plus a real blocker still asks the owner once and starts no worker.
claim released 3
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "three used attempts plus an unresolved review thread asks the owner once and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ]"
claim released 3
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "three used attempts plus a changes-requested review asks the owner once and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && jq -e '.ownerAskedAt != null and .attempts==3' '$F' >/dev/null"

# AC 4: a mixed round is a real-problem round.
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a conflict together with an unresolved review thread starts one worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
ok "the mixed round increments attempts only and leaves clashRounds at 0" "jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# AC 5: the clash limit asks the owner once, names the limit and starts no worker.
claim released 1
jq '.clashRounds=10' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "reaching the clash limit starts no worker and asks once" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && jq -e '.ownerAskedAt != null' '$F' >/dev/null"
ok "the clash owner comment names limits.maxClashRounds and the used count" "grep -q 'limits.maxClashRounds (10 of 10 base branch repair rounds used)' '$STUB_LOG' && grep -q 'linear comment add ENG-1.*limits.maxClashRounds (10 of 10 base branch repair rounds used)' '$STUB_LOG'"
ok "the clash owner log line names limits.maxClashRounds and the used count" "grep -q 'left with the owner: limits.maxClashRounds (10 of 10 base branch repair rounds used)' '$SFT/logs/factory.jsonl'"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a second sweep at the clash limit asks no second question" "[ $rc = 0 ] && ! grep -q 'linear comment add ENG-1' '$STUB_LOG' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"
claim released 1
jq '.clashRounds=10' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run_dry)
ok "the dry run would ask the owner naming limits.maxClashRounds" "[ $rc = 0 ] && grep -q 'WOULD ask the owner for ENG-1: limits.maxClashRounds (10 of 10 base branch repair rounds used)' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

# Wording guard for the real-problem limit question.
claim released 3
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "the attempts limit question names limits.maxRemediationAttempts and the used count" "grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && grep -q 'linear comment add ENG-1.*limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && grep -q 'left with the owner: limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$SFT/logs/factory.jsonl'"

# Clash journal rescued after a busy claim lock.
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
. "$(dirname "$0")/lib.sh"
"$SF/bin/claimctl.sh" lock "$1" || exit $?
orca orchestration worker-start --worktree test --agent opencode --model test --spec-file /dev/null --for exit --timeout-ms 1 --json >/dev/null 2>&1
exit 0
EOS
chmod +x "$SFT/bin/run.sh"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
"$SFT/bin/lock.sh" release "claim-test-app-ENG-1"
ok "a busy claim lock journals clashRoundsDelta without touching attempts" "[ $rc = 0 ] && grep -rq '\"clashRoundsDelta\":1' '$SFT/state/claims/test-app/ENG-1/pending-updates' && jq -e '(.attempts // 0)==0 and (.clashRounds // 0)==0' '$F' >/dev/null"
ok "a busy claim lock journal also carries lastFixRoundKind for the clash round" "grep -rq '\"lastFixRoundKind\":\"clash\"' '$SFT/state/claims/test-app/ENG-1/pending-updates'"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "the next sweep folds the journaled clash round into clashRounds" "[ $rc = 0 ] && jq -e '.clashRounds==1 and (.attempts // 0)==0' '$F' >/dev/null"
ok "the reconciled clash journal is cleared" "! find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' 2>/dev/null | grep -q ."
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# Hand back resets both counters.
claim released 3
jq '.clashRounds=4 | .clashCountedHead="oldhead" | .lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-old" | .ownerAskedAt="2020-01-01T00:00:00Z" | .ownerAskBlocker="a conflict with the base branch" | .ownerAskLabelPending=false | .ownerAskCommentPending=false | .factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "an owner hand back resets both attempts and clashRounds to 0 and clears clashCountedHead" "[ $rc = 0 ] && jq -e '.attempts==0 and .clashRounds==0 and (has(\"clashCountedHead\")|not) and (has(\"ownerAskedAt\")|not)' '$F' >/dev/null"
ok "an owner hand back clears the last fix round record" "jq -e '(has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null"

# Custom policy value and fallback for a bad value.
jq '.limits.maxClashRounds=5' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
claim released 0
jq '.clashRounds=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a custom limits.maxClashRounds=5 is honoured at its limit" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'limits.maxClashRounds (5 of 5 base branch repair rounds used)' '$STUB_LOG'"
jq '.limits.maxClashRounds="many"' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
claim released 0
jq '.clashRounds=9' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a bad limits.maxClashRounds value falls back to 10 and still allows round 10" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.clashRounds==10 and (.attempts // 0)==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
jq '.clashRounds=10' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a bad limits.maxClashRounds value reaches the default clash limit at 10" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'limits.maxClashRounds (10 of 10 base branch repair rounds used)' '$STUB_LOG'"
# A conflict as the only blocker reads the required checks for classification only.
claim released 3
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_JSON='[{"name":"build","state":"fail"},{"name":"test","state":"pass"}]' run)
ok "a conflict plus a failed required check with attempts 3 asks the owner and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && jq -e '.ownerAskedAt != null and .attempts==3 and (.clashRounds // 0)==0' '$F' >/dev/null"
ok "the failed check is classified as real without becoming a blocker" "grep -q 'left with the owner: limits.maxRemediationAttempts (3 of 3 fix rounds used), blocker: a conflict with the base branch' '$SFT/logs/factory.jsonl' && ! grep -q 'failed check' '$SFT/logs/factory.jsonl'"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_FAIL=1 run)
ok "a conflict plus an unreadable checks read counts as a real-problem round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null && grep -q 'round 1 of 3, real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]' run)
ok "a conflict with green required checks counts as a clash round" "[ $rc = 0 ] && jq -e '.attempts==0 and .clashRounds==1' '$F' >/dev/null && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_JSON='[{"name":"build","state":"pending"},{"name":"test","state":"pass"}]' run)
ok "a conflict with pending required checks counts as a clash round" "[ $rc = 0 ] && jq -e '.attempts==0 and .clashRounds==1' '$F' >/dev/null && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# Conflict plus review findings: findings affect classification only and never trigger a round alone.
set_review_rounds() { # PR FINDINGS_JSON [ROUNDS_JSON]
  local r=$3
  [ -n "$r" ] || r='[{"round":1,"verdict":"CHANGES_REQUESTED"}]'
  jq --argjson pr "$1" --argjson f "$2" --argjson r "$r" \
    '.reviewRounds={pr:$pr,stop:false,ownerQuestionAt:null,findings:$f,rounds:$r}' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
}
claim released 3
set_review_rounds 5 '[{"id":"F1","blocking":true,"status":"open"}]'
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a conflict plus an open blocking finding at attempts 3 asks the owner and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && jq -e '.ownerAskedAt != null and .attempts==3 and (.clashRounds // 0)==0' '$F' >/dev/null"
ok "the open finding stays out of the owner question and names limits.maxRemediationAttempts" "grep -q 'blocked by a conflict with the base branch and limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && grep -q 'left with the owner: limits.maxRemediationAttempts (3 of 3 fix rounds used), blocker: a conflict with the base branch' '$SFT/logs/factory.jsonl' && ! grep -q 'review finding' '$STUB_LOG' '$T/log/out' '$SFT/logs/factory.jsonl'"
claim released 0
set_review_rounds 5 '[{"id":"F1","blocking":true,"status":"open"}]'
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a conflict plus an open blocking finding below attempts 3 starts a worker and raises attempts only" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null && grep -q 'round 1 of 3, real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
set_review_rounds 5 '[{"id":"F1","blocking":true,"status":"closed"}]'
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a conflict plus only closed findings counts as a clash round" "[ $rc = 0 ] && jq -e '.attempts==0 and .clashRounds==1' '$F' >/dev/null && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
set_review_rounds 5 '[{"id":"F1","blocking":false,"status":"open"}]'
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a conflict plus only open non-blocking findings counts as a clash round" "[ $rc = 0 ] && jq -e '.attempts==0 and .clashRounds==1' '$F' >/dev/null && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
set_review_rounds 6 '[{"id":"F1","blocking":true,"status":"open"}]'
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "open blocking findings of another pull request are ignored and the round counts as clash" "[ $rc = 0 ] && jq -e '.attempts==0 and .clashRounds==1' '$F' >/dev/null && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
jq '.reviewRounds="not an object"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "malformed reviewRounds counts as a real-problem round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null && grep -q 'round 1 of 3, real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
set_review_rounds 5 '[]' '"bad rounds"'
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "reviewRounds with a malformed rounds list counts as a real-problem round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
set_review_rounds 5 '[]' '[{"round":1,"verdict":"CHANGES_REQUESTED"}]'
jq 'del(.reviewRounds.findings) | .reviewApproved=false | .reviewPostedHead="oldhead"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict oldhead)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a changes-requested last round whose findings cannot be read counts as a real-problem round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
jq '.reviewApproved=false | .reviewPostedHead="oldhead"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict oldhead)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "an older claim without reviewRounds counts a factory CHANGES_REQUESTED verdict on the current head as real" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null && grep -q 'round 1 of 3, real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
jq '.reviewApproved=false | .reviewPostedHead="oldhead"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict otherhead)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "an older claim factory verdict for another head still counts as a clash round" "[ $rc = 0 ] && jq -e '.attempts==0 and .clashRounds==1' '$F' >/dev/null && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
set_review_rounds 5 '[{"id":"F1","blocking":true,"status":"open"}]'
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "an open blocking finding alone starts no worker and asks no owner question" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear comment add' '$STUB_LOG' && jq -e '.attempts==0 and (.clashRounds // 0)==0' '$F' >/dev/null && grep -q 'report ENG-1 PR 5: no fixable blocker' '$T/log/out'"
claim review 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a stage review claim with a conflict and no worker starts a fix worker as a clash round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==0 and .clashRounds==1 and .stage==\"fix\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# Review round history built with the real findings.sh record and check commands, so the fixture has the real shape.
printf 'FINDING 1 [blocking]: Keep the public API stable\n' > "$T/f-family.md"
printf 'F1: not fixed - left for a follow-up\n' > "$T/f-family-report.md"
: > "$T/f-approved.md"

claim released 3
rc=0; "$SFT/bin/findings.sh" record ENG-1 5 CHANGES_REQUESTED "$T/f-family.md" oldhead >/dev/null 2>&1 || rc=$?
ok "findings fixture: all three review commands record changes requested, answer not fixed and approve" "[ $rc = 0 ] && jq -e '.reviewRounds.rounds[0].verdict==\"CHANGES_REQUESTED\" and .reviewRounds.findings[0].status==\"open\" and .reviewRounds.findings[0].blocking==true' '$F' >/dev/null"
rc=0; "$SFT/bin/findings.sh" check ENG-1 "$T/f-family-report.md" >/dev/null 2>&1 || rc=$?
ok "findings fixture: not fixed keeps the blocking finding open" "[ $rc = 0 ] && jq -e '.reviewRounds.findings[0].status==\"open\" and (.reviewRounds.findings[0].answer|startswith(\"not fixed -\"))' '$F' >/dev/null"
rc=0; "$SFT/bin/findings.sh" record ENG-1 5 APPROVED "$T/f-approved.md" newhead >/dev/null 2>&1 || rc=$?
ok "findings fixture: APPROVED appends a latest approved round without closing the open finding" "[ $rc = 0 ] && jq -e '.reviewRounds.rounds[-1].verdict==\"APPROVED\" and .reviewRounds.findings[0].status==\"open\"' '$F' >/dev/null"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a conflict after changes requested, not fixed and APPROVED at attempts 3 starts a fix worker and raises clashRounds only" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==3 and .clashRounds==1' '$F' >/dev/null"
ok "the approved-round conflict asks no owner question" "! grep -q 'linear comment add ENG-1' '$STUB_LOG' && ! grep -q 'linear label add ENG-1 --label needs-human' '$STUB_LOG'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

claim released 3
"$SFT/bin/findings.sh" record ENG-1 5 CHANGES_REQUESTED "$T/f-family.md" oldhead >/dev/null 2>&1
"$SFT/bin/findings.sh" check ENG-1 "$T/f-family-report.md" >/dev/null 2>&1
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "without the APPROVED round the same conflict at attempts 3 asks the owner and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && jq -e '.ownerAskedAt != null and .attempts==3 and (.clashRounds // 0)==0' '$F' >/dev/null"
ok "the outstanding finding conflict asks under limits.maxRemediationAttempts" "grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG'"

claim released 0
set_review_rounds 5 '[{"id":"F1","blocking":true,"status":"open"}]' '[{"round":1,"verdict":"APPROVED"}]'
jq '.reviewRounds.findings="unreadable"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a malformed review record whose last round is APPROVED counts as a real-problem round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null && grep -q 'round 1 of 3, real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

matrix_bad=0; matrix_cases=0
for verdict in APPROVED CHANGES_REQUESTED none; do
  for status in open closed; do
    for blocking in true false; do
      case "$verdict" in
        APPROVED) rounds='[{"round":1,"verdict":"CHANGES_REQUESTED"},{"round":2,"verdict":"APPROVED"}]';;
        CHANGES_REQUESTED) rounds='[{"round":1,"verdict":"CHANGES_REQUESTED"}]';;
        none) rounds='[]';;
      esac
      jq -n --argjson rounds "$rounds" --arg status "$status" --argjson blocking "$blocking" \
        '{reviewRounds:{pr:5,stop:false,ownerQuestionAt:null,findings:[{id:"F1",blocking:$blocking,status:$status}],rounds:$rounds}}' > "$T/matrix.json"
      expect=clash
      [ "$verdict" = APPROVED ] || { [ "$status" = open ] && [ "$blocking" = true ] && expect=real; }
      got=clash
      ( export FACTORY_DEFER_PROJECT=1; . "$SFT/bin/lib.sh"; review_rounds_real "$T/matrix.json" 5 ) && got=real
      matrix_cases=$((matrix_cases+1))
      if [ "$got" != "$expect" ]; then
        matrix_bad=$((matrix_bad+1))
        echo "  matrix mismatch: verdict=$verdict status=$status blocking=$blocking expected=$expect got=$got"
      fi
    done
  done
done
ok "all 12 last verdict, finding status and blocking combinations follow the review round rule" "[ $matrix_cases = 12 ] && [ $matrix_bad = 0 ]"

cp "$T/pol.before-741" "$SFT/intake-policy.json"

echo "--- 53: DEV-741 F12 forge review blockers keep a conflict round real and read failures skip"
# A conflict plus an unresolved thread at one used attempt (limit 2) starts a worker and charges attempts only.
claim released 1
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a conflict plus an unresolved thread at one used attempt starts a worker and charges attempts only" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==2 and (.clashRounds // 0)==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# The same at the attempts limit asks the owner once and leaves clashRounds unchanged.
claim released 2
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a conflict plus an unresolved thread at the attempts limit asks the owner once and leaves clashRounds unchanged" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && jq -e '(.clashRounds // 0)==0 and .attempts==2 and .ownerAskedAt != null' '$F' >/dev/null"

# A conflict plus a changes-requested review at one used attempt starts a worker and charges attempts only.
claim released 1
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "a conflict plus a changes-requested review at one used attempt starts a worker and charges attempts only" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==2 and (.clashRounds // 0)==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 2
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "a conflict plus a changes-requested review at the attempts limit asks the owner once and leaves clashRounds unchanged" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && jq -e '(.clashRounds // 0)==0 and .attempts==2 and .ownerAskedAt != null' '$F' >/dev/null"

# A failed read of either forge blocker skips the claim and changes nothing.
claim released 1
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
cp "$F" "$T/reviews-fail-before"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_REVIEWS_FAIL=1 run)
ok "a failed latest reviews read skips the claim and changes nothing" "[ $rc = 0 ] && grep -q 'could not read the changes-requested reviews' '$T/log/out' && grep -q 'could not read the changes-requested reviews of PR 5, skipping' '$SFT/logs/factory.jsonl' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear comment add' '$STUB_LOG' && cmp -s '$F' '$T/reviews-fail-before'"
claim released 1
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
cp "$F" "$T/threads-fail-before"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_THREADS_FAIL=1 run)
ok "a failed unresolved threads read skips the claim and changes nothing" "[ $rc = 0 ] && grep -q 'could not read the unresolved review threads' '$T/log/out' && grep -q 'could not read the unresolved review threads of PR 5, skipping' '$SFT/logs/factory.jsonl' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear comment add' '$STUB_LOG' && cmp -s '$F' '$T/threads-fail-before'"

# No thread and no review stays a clash round.
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a conflict with no thread and no review stays clash-only" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==0 and .clashRounds==1' '$F' >/dev/null && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# Dry runs for each blocker kind report the same owner question and start nothing.
claim released 2
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run_dry)
ok "the dry run with a conflict and an unresolved thread at the attempts limit asks under limits.maxRemediationAttempts" "[ $rc = 0 ] && grep -q 'WOULD ask the owner for ENG-1: limits.maxRemediationAttempts (2 of 2 fix rounds used), blocker: 1 unresolved review thread(s);a conflict with the base branch' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
claim released 2
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run_dry)
ok "the dry run with a conflict and a changes-requested review at the attempts limit asks under limits.maxRemediationAttempts" "[ $rc = 0 ] && grep -q 'WOULD ask the owner for ENG-1: limits.maxRemediationAttempts (2 of 2 fix rounds used), blocker: a conflict with the base branch;changes requested by alice' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"


echo "--- DEV-741 F14: a clash fix that finished with attempts 3 and clashRounds 1 moves on to review or merge without the real-problem limit"
jq '.limits.maxRemediationAttempts=3 | .limits.maxClashRounds=10 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
run_recover_then_remediate_finished_clash() { # REVIEW_APPROVED [HEAD]
  finish_clash_claim "$1" "${2:-}"
  NOW=$(date -u +%FT%TZ)
  jq --arg n "$NOW" '.stageStartedAt=$n | .updatedAt=$n | .startedAt=$n' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
  reset_env
  # shellcheck disable=SC2034 # REC_OUT is read by the eval'd ok() assertions below
  REC_OUT=$(PATH="$T/recstub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" GH_TRY_FAST=1 "$SFT/bin/recover.sh" 2>&1)
  rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 run)
}

cp "$SFT/bin/merge.sh" "$T/merge.sh.real2"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
run_recover_then_remediate_finished_clash true def456
for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
cp "$T/merge.sh.real2" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
ok "F14 recover then remediate, review approved: recover hands the stage fix claim to remediate without releasing it or asking the owner" "printf '%s\n' \"\$REC_OUT\" | grep -q 'stage fix, PR 5 is owned by bin/remediate.sh' && ! printf '%s\n' \"\$REC_OUT\" | grep -q 'released ENG-1' && ! printf '%s\n' \"\$REC_OUT\" | grep -q 'WOULD release'"
ok "F14 recover then remediate, review approved: continues the merge queue with no needs-human and attempts still 3" "[ $rc = 0 ] && grep -q 'continued merge queue for ENG-1 PR 5' '$T/log/out' && ! grep -q 'linear comment add ENG-1' '$STUB_LOG' && ! grep -q 'linear label add ENG-1 --label needs-human' '$STUB_LOG' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==2 and .stage==\"fix\"' '$F' >/dev/null"

run_recover_then_remediate_finished_clash false
ok "F14 recover then remediate, no approval: recover hands the stage fix claim to remediate without releasing it or asking the owner" "printf '%s\n' \"\$REC_OUT\" | grep -q 'stage fix, PR 5 is owned by bin/remediate.sh' && ! printf '%s\n' \"\$REC_OUT\" | grep -q 'released ENG-1' && ! printf '%s\n' \"\$REC_OUT\" | grep -q 'WOULD release'"
ok "F14 recover then remediate, no approval: starts the review worker with no needs-human and attempts still 3" "[ $rc = 0 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && ! grep -q 'linear comment add ENG-1' '$STUB_LOG' && ! grep -q 'linear label add ENG-1 --label needs-human' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==1 and .stage==\"review\"' '$F' >/dev/null"

finish_clash_claim false
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
printf '#!/bin/bash\nexit 1\n' > "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "F14 a failed review start after a finished clash round raises clashRounds and leaves attempts at 3" "[ $rc = 0 ] && grep -q 'failed to start a review worker for ENG-1 PR 5 after a finished fix' '$T/log/out' && jq -e '.attempts==3 and .clashRounds==2 and .stage==\"fix\"' '$F' >/dev/null"

jq '.clashRounds=10' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 run)
ok "F14 at limits.maxClashRounds a finished clash round asks the owner once and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && jq -e '.ownerAskedAt != null and .attempts==3 and .clashRounds==10' '$F' >/dev/null"
ok "F14 the finished clash round owner question names limits.maxClashRounds and the used count" "grep -q 'limits.maxClashRounds (10 of 10 base branch repair rounds used)' '$STUB_LOG' && grep -q 'left with the owner: limits.maxClashRounds (10 of 10 base branch repair rounds used)' '$SFT/logs/factory.jsonl'"

claim fix 3
jq '.clashRounds=1 | .dispatchId="disp-real" | .dispatchStage="fix" | .lastFixRoundKind="real" | .lastFixRoundDispatch="disp-real"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 run)
ok "F14 the same finished state after a real round still asks the owner under limits.maxRemediationAttempts" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashRounds==1' '$F' >/dev/null"

claim fix 3
jq '.clashRounds=1 | .dispatchId="disp-manual" | .dispatchStage="fix" | .lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-old-clash"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 run)
ok "F14 a clash record from an earlier start followed by a fix without a record counts as real and asks the owner" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashRounds==1' '$F' >/dev/null"

claim fix 3
jq '.clashRounds=1 | .dispatchId="disp-manual-2" | .dispatchStage="fix"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 run)
ok "F14 an older claim without the round record counts as real" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashRounds==1' '$F' >/dev/null"

echo "--- DEV-741 F15: failing required checks alone at stage fix count as a clash round only with base_clash_proof and a clash-allowing review record"
failing_checks_claim() { # ATTEMPTS CLASH [PROOF_BASE]
  claim fix "$1"
  jq --argjson c "${2:-0}" --argjson p "${3:-0}" '
    .clashRounds=$c | .dispatchId="disp-old" | .dispatchStage="fix" |
    (if $p == 1 then .awaitingSince="2026-01-01T00:00:00Z" | .awaitingHead="greenhead" | .checksGreenHead="greenhead" | .checksGreenAt="2026-01-01T00:00:00Z" else . end)
  ' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  rm -f "$STUB_LINEAR_LABELS_FILE"
  printf 'merge-approved\n' > "$STUB_LABELS_FILE"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
}

failing_checks_claim 3 0 1
rc=$(STUB_COMPARE_OK=1 STUB_GREEN_HEAD=greenhead STUB_NEW_HEAD=def456 STUB_OLD_DIFF='diff --git a b' STUB_NEW_DIFF='diff --git a b' STUB_HEAD_SHA=def456 STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' STUB_UNRESOLVED_THREADS=0 run)
ok "F15 proven failing checks with attempts 3 start a fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && ! grep -q 'linear comment add ENG-1' '$STUB_LOG'"
ok "F15 proven failing checks raise clashRounds only and record the clash round kind" "jq -e '.attempts==3 and .clashRounds==1 and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-1\"' '$F' >/dev/null && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

failing_checks_claim 3 0 0
rc=$(STUB_COMPARE_OK=1 STUB_GREEN_HEAD=greenhead STUB_NEW_HEAD=def456 STUB_OLD_DIFF='diff --git a b' STUB_NEW_DIFF='diff --git a b' STUB_HEAD_SHA=def456 STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' STUB_UNRESOLVED_THREADS=0 run)
ok "F15 unproven failing checks with attempts 3 ask the owner under limits.maxRemediationAttempts and start no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and (.clashRounds // 0)==0' '$F' >/dev/null"

failing_checks_claim 2 0 1
rc=$(STUB_COMPARE_OK=1 STUB_GREEN_HEAD=greenhead STUB_NEW_HEAD=def456 STUB_OLD_DIFF='diff --git a b' STUB_NEW_DIFF='diff --git a b' STUB_HEAD_SHA=def456 STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' STUB_UNRESOLVED_THREADS=1 run)
ok "F15 proven failing checks plus an open review thread are a real-problem round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==3 and (.clashRounds // 0)==0 and .lastFixRoundKind==\"real\"' '$F' >/dev/null && grep -q 'unresolved review thread' '$SFT/tmp/ENG-1-fix.md'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1


echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
