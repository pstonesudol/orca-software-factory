#!/bin/bash
# shellcheck disable=SC2034,SC2154
# tests/remediate-handover-suite.sh [REPO_DIR]
# Handed-on workers, root cause and drafts.
# Stubbed suite for bin/remediate.sh; uses the shared stubs and fixture in tests/remediate-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/remediate-lib.sh"

jq '.limits.maxRemediationAttempts=3 | .limits.maxClashRounds=10 | .limits.autoExtraReviewRounds=6 | .limits.maxReviewRounds=3 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
echo "--- DEV-756: follow handedOnTo before starting a fix worker"
ho_rem_claim() { # DISPATCH
  claim released 0
  jq --arg d "$1" '.dispatchId=$d | .dispatchStage="fix" | .attempts=2 |
    .stageStartedAt="2026-01-02T03:04:05Z" | .updatedAt="2026-01-02T03:04:06Z" |
    .staleDispatchIds=["disp-old-stale"]' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
}
rem_claim_snapshot() { jq -c '{stage,dispatchStage,attempts,stageStartedAt,updatedAt,staleDispatchIds}' "$F"; }

ho_rem_claim disp-1
jq --arg w "$HOME/orca/workspaces/test-app/eng-1-work" '.startInProgress={stage:"fix",worktree:$w,at:"2026-01-02T03:04:05Z",by:"run-ENG-1-1"}' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rem_claim_snapshot > "$T/rem-ho-live.before"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
: > "$SFT/logs/factory.jsonl"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_LIVE="disp-2" run)
rem_claim_snapshot > "$T/rem-ho-live.after"
ok "remediate live handover: no fix start, no start_mark_probe call, claim records disp-2" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'orca orchestration worker-list' '$STUB_LOG' && grep -q 'report ENG-1 PR 5: worker disp-1 is live or its status could not be confirmed' '$T/log/out' && grep -q 'followed handover from disp-1 to disp-2' '$SFT/logs/factory.jsonl' && [ \"\$(jq -r .dispatchId '$F')\" = disp-2 ] && cmp -s '$T/rem-ho-live.before' '$T/rem-ho-live.after' && jq -e '(.startInProgress.stage // \"\") == \"fix\"' '$F' >/dev/null"

ho_rem_claim disp-1
cp "$F" "$T/rem-ho-dry.before"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_LIVE="disp-2" run_dry)
ok "remediate live handover --dry prints a WOULD line and writes nothing" "[ $rc = 0 ] && grep -q 'WOULD record dispatch disp-2 on ENG-1' '$T/log/out' && cmp -s '$F' '$T/rem-ho-dry.before' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

ho_rem_claim disp-1
jq '.attempts=0' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HANDOVER_MAP="disp-1=disp-2" run)
ok "remediate settled last worker: starts one fix worker as today" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1' '$F' >/dev/null && ! grep -q 'chain could not be read\|followed handover' '$T/log/out' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

ho_rem_claim disp-1
cp "$F" "$T/rem-ho-unread.before"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HANDOVER_MAP="disp-1=disp-2" STUB_WORKER_SHOW_FAIL_IDS="disp-2" run)
ok "remediate unreadable chain: keeps the skip, claim unchanged, starts nothing" "[ $rc = 0 ] && cmp -s '$F' '$T/rem-ho-unread.before' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'report ENG-1 PR 5: worker disp-1 is live or its status could not be confirmed (chain could not be read)' '$T/log/out'"
ok "remediate unreadable chain: one logged line says so" "grep -q 'worker disp-1 chain could not be read' '$SFT/logs/factory.jsonl'"

ho_rem_claim disp-1
cp "$F" "$T/rem-ho-two.before"
rem_claim_snapshot > "$T/rem-ho-two.snap.before"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HANDOVER_MAP="disp-1=disp-2 disp-2=disp-3" STUB_HANDOVER_LIVE="disp-3" run)
rem_claim_snapshot > "$T/rem-ho-two.snap.after"
ok "F6 remediate two handovers in a row: no fix start, claim records disp-3, snapshot fields unchanged" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'report ENG-1 PR 5: worker disp-1 is live or its status could not be confirmed' '$T/log/out' && grep -q 'followed handover from disp-1 to disp-3' '$SFT/logs/factory.jsonl' && [ \"\$(jq -r .dispatchId '$F')\" = disp-3 ] && cmp -s '$T/rem-ho-two.snap.before' '$T/rem-ho-two.snap.after'"

ho_rem_claim disp-1
cp "$F" "$T/rem-ho-loop.before"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HANDOVER_MAP="disp-1=disp-2 disp-2=disp-1" run)
ok "F6 remediate handover loop: starts nothing, leaves the claim byte for byte unchanged" "[ $rc = 0 ] && cmp -s '$F' '$T/rem-ho-loop.before' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'report ENG-1 PR 5: worker disp-1 is live or its status could not be confirmed (chain could not be read)' '$T/log/out'"
ok "F6 remediate handover loop: one logged line says the chain could not be read" "grep -q 'worker disp-1 chain could not be read' '$SFT/logs/factory.jsonl'"

ho_rem_claim disp-gone
cp "$F" "$T/rem-ho-gone.before"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_GONE_IDS="disp-gone" run)
ok "F3 dispatch_not_found with no handover: remediate keeps the old skip, starts nothing and changes nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'report ENG-1 PR 5: worker disp-gone is live or its status could not be confirmed' '$T/log/out' && cmp -s '$F' '$T/rem-ho-gone.before'"

ho_rem_claim disp-1
jq '.lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-1"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rem_claim_snapshot > "$T/rem-f2.snap.before"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_LIVE="disp-2" run)
rem_claim_snapshot > "$T/rem-f2.snap.after"
ok "F2 handover moves lastFixRoundDispatch from disp-1 to disp-2 in the same write" "[ $rc = 0 ] && [ \"\$(jq -r .dispatchId '$F')\" = disp-2 ] && [ \"\$(jq -r .lastFixRoundDispatch '$F')\" = disp-2 ] && [ \"\$(jq -r .lastFixRoundKind '$F')\" = clash ] && cmp -s '$T/rem-f2.snap.before' '$T/rem-f2.snap.after'"

ho_rem_claim disp-1
jq '.lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-other"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_LIVE="disp-2" run)
ok "F2 handover leaves lastFixRoundDispatch alone when it names a different dispatch" "[ $rc = 0 ] && [ \"\$(jq -r .dispatchId '$F')\" = disp-2 ] && [ \"\$(jq -r .lastFixRoundDispatch '$F')\" = disp-other ]"

ho_rem_claim disp-1
jq '.stage="fix" | .attempts=0 | .fixStartPending={roundKind:"real",attemptsDelta:1,priorDispatchId:"disp-1"}' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
GH_TRY_FAST=1 STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_LIVE="disp-2" "$SFT/bin/recover.sh" > "$T/log/rem-f2-recover" 2>&1; rc=$?
ok "F2 recover follows the handover and moves fixStartPending.priorDispatchId in the same write" "[ $rc = 0 ] && [ \"\$(jq -r .dispatchId '$F')\" = disp-2 ] && [ \"\$(jq -r .fixStartPending.priorDispatchId '$F')\" = disp-2 ] && [ \"\$(jq -r .attempts '$F')\" = 0 ]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HANDOVER_LIVE="disp-2" run)
ok "F2 the next remediate drops the pending fix start without charging an attempt" "[ $rc = 0 ] && jq -e '.dispatchId==\"disp-2\" and .attempts==0 and .stage==\"fix\" and (has(\"fixStartPending\")|not)' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

ho_rem_claim disp-1
jq '.stage="fix" | .fixStartPending={roundKind:"real",attemptsDelta:1,priorDispatchId:"disp-other"}' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
GH_TRY_FAST=1 STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_LIVE="disp-2" "$SFT/bin/recover.sh" > "$T/log/rem-f2-recover-other" 2>&1; rc=$?
ok "F2 handover leaves fixStartPending.priorDispatchId alone when it names a different dispatch" "[ $rc = 0 ] && [ \"\$(jq -r .dispatchId '$F')\" = disp-2 ] && [ \"\$(jq -r .fixStartPending.priorDispatchId '$F')\" = disp-other ]"

ho_rem_claim disp-1
jq '.stage="fix"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
mkdir -p "$(dirname "$F")/pending-updates"
printf '{"attemptsDelta":1,"set":{"lastFixRoundDispatch":"disp-1","staleReviewPending":false}}\n' > "$(dirname "$F")/pending-updates/update-f2.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
GH_TRY_FAST=1 STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_LIVE="disp-2" "$SFT/bin/recover.sh" > "$T/log/rem-f2-recover-journal" 2>&1; rc=$?
ok "F2 handover moves a journaled lastFixRoundDispatch from disp-1 to disp-2" "[ $rc = 0 ] && [ \"\$(jq -r .dispatchId '$F')\" = disp-2 ] && [ \"\$(jq -r '.set.lastFixRoundDispatch' '$(dirname "$F")/pending-updates/update-f2.json')\" = disp-2 ]"
rm -rf "$(dirname "$F")/pending-updates"

ho_rem_claim disp-1
jq '.attempts=0' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "F4 remediate no handover: four worker-show calls, the same count as before the change" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-show ' '$STUB_LOG') = 4 ] && [ \$(grep -c '^orca orchestration worker-show --dispatch disp-1 ' '$STUB_LOG') = 4 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"

claim fix 0
jq --argjson rr "$(f17_rounds "[$F17_UNANSWERED]" "[$F17_ROUND_1]")" \
  '.dispatchId="disp-1" | .dispatchStage="fix" | .reviewApproved=false | .reviewPostedHead="def456" | .reviewPostedAt="2020-02-01T00:00:00Z" | .reviewRounds=$rr' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_COMPLETED="disp-1=2020-01-15T00:00:00Z" STUB_WORKER_SHOW_STATE=succeeded STUB_WORKER_SHOW_COMPLETED="2020-02-02T00:00:00Z" run)
ok "F5 handed-on fix: reads latest dispatch disp-2 finish time after the review, moves to review not another fix" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"review\" and .attempts==0' '$F' >/dev/null && ! grep -q 'unaddressed factory review findings' '$T/log/out'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

claim fix 0
jq --argjson rr "$(f17_rounds "[$F17_UNANSWERED]" "[$F17_ROUND_1]")" \
  '.dispatchId="disp-1" | .dispatchStage="fix" | .reviewApproved=false | .reviewPostedHead="def456" | .reviewPostedAt="2020-02-01T00:00:00Z" | .reviewRounds=$rr' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_COMPLETED="disp-1=2020-02-02T00:00:00Z" STUB_WORKER_SHOW_STATE=succeeded STUB_WORKER_SHOW_COMPLETED="2020-01-15T00:00:00Z" run)
ok "F5 handed-on fix: latest dispatch disp-2 finished before the review, so it restarts the fix" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1' '$F' >/dev/null && grep -q 'unaddressed factory review findings' '$T/log/out'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-816: a script-started worker waiting for a session handoff gets no fix round"
claim fix 1
jq '.dispatchId="disp-lead" | .leadPending="disp-lead"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
cp "$F" "$T/lead.before"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "handoff waiting: remediate exits 0, prints the skip and starts no fix worker" "[ $rc = 0 ] && grep -q 'skip ENG-1 PR 5: script-started worker disp-lead is waiting for a session handoff' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "handoff waiting: no round is charged, no label or comment is written and the claim is unchanged" "cmp -s '$F' '$T/lead.before' && grep -q 'no round charged' '$SFT/logs/factory.jsonl' && ! grep -q 'linear comment add\|linear label add\|pr comment\|add-label' '$STUB_LOG'"
ok "handoff waiting: the claim lock is released" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-1' ]"
rc=$(STUB_UNRESOLVED_THREADS=0 run_dry)
ok "handoff waiting: a dry run prints the same skip and writes nothing" "[ $rc = 0 ] && grep -q 'skip ENG-1 PR 5: script-started worker disp-lead is waiting for a session handoff' '$T/log/out' && cmp -s '$F' '$T/lead.before'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-816: a held pr-<N> lock still blocks the fix worker when bin/sweep.sh runs the health sweep"
# The real precheck-health.sh gate and the real health scripts run under bin/sweep.sh against the stubs above.
SWR="$SFT/state/sweeps/health/report.json"
SWEEP_HEALTH_RC=0
sweep_health() { reset_env; rm -rf "$SFT/state/sweeps"; env GH_TRY_FAST=1 "$@" "$SFT/bin/sweep.sh" health > "$T/log/sweep.out" 2> "$T/log/sweep.err" </dev/null; SWEEP_HEALTH_RC=$?; }
claim released 0
cp "$F" "$T/sweep-lock.before"
"$SFT/bin/lock.sh" acquire pr-5 "fix-OTHER" 90
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
sweep_health STUB_UNRESOLVED_THREADS=1
ok "sweep with pr-5 held: remediate.sh ran and reported the held lock" "jq -e '[.outputs[]|select(.script==\"remediate.sh\")|.lines[]|select(test(\"report ENG-1 PR 5: the pr-5 lock is held\"))]|length==1' '$SWR' >/dev/null"
ok "sweep with pr-5 held: no worker is started, no label is written and the claim is unchanged" "! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear label add\|--add-label' '$STUB_LOG' && cmp -s '$F' '$T/sweep-lock.before' && [ \"\$('$SFT/bin/lock.sh' show pr-5)\" = fix-OTHER ]"
"$SFT/bin/lock.sh" release pr-5
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
sweep_health STUB_UNRESOLVED_THREADS=1
ok "sweep with pr-5 free: the same blocker gets its one fix worker by script, as before" "[ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and .stage==\"fix\"' '$F' >/dev/null"
ok "sweep with pr-5 free: the script-started fix worker waits for one session handoff" "jq -e '.leadPending==\"disp-1\" and .dispatchId==\"disp-1\"' '$F' >/dev/null && grep -q -- '--from term_r' '$STUB_LOG'"
ok "sweep with pr-5 free: no session starts after remediate.sh starts the worker" "[ $SWEEP_HEALTH_RC = 1 ] && [ ! -s '$T/log/sweep.out' ] && jq -e '.outcome==\"quiet\" and (.decisions|length)==0 and (.failures|length)==0' '$SWR' >/dev/null && ! jq -e '.decisions|tostring|test(\"pr-threads\")' '$SWR' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
rm -rf "$SFT/state/sweeps"
echo "--- DEV-818: root-cause step, exit 8 and exit 9 behaviour"
jq '.limits.maxRemediationAttempts=2 | .limits.maxClashRounds=10 | .limits.autoExtraReviewRounds=0 | .limits.maxReviewRounds=3 | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
rm -f "$STUB_LINEAR_LABELS_FILE" "$SFT/state/claims/test-app/ENG-1/root-cause.md" "$SFT/tmp/ENG-1-root-cause.md"
claim released 0
jq '.attempts=1 | .clashRounds=2 | .extraReviewRounds=1 | .factoryReleaseReason="stage fix made no progress" | .fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"review_finding",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}]' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rm -f "$SFT/tmp/ENG-1-root-cause.md" "$SFT/state/claims/test-app/ENG-1/root-cause.md"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_SHOW_STATE=succeeded run)
ok "DEV-818 exit 8: remediate exits 0, starts the root-cause step on models.escalation and no fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -se 'map(select(.event==\"worker_start\" and .stage==\"root-cause\" and .model==\"stub/a\")) | length==1' '$SFT/logs/factory.jsonl' >/dev/null && ! jq -se 'any(.[]; .event==\"worker_start\" and .stage==\"fix\")' '$SFT/logs/factory.jsonl' >/dev/null"
ok "DEV-818 exit 8: attempts, clashRounds and extraReviewRounds are unchanged and no fix round is recorded" "jq -e '.attempts==1 and .clashRounds==2 and .extraReviewRounds==1 and (.fixRounds|length)==2 and .rootCause.pr==5 and .rootCause.tries==1 and .rootCause.dispatch==\"disp-1\" and .stage==\"fix\" and .dispatchStage==\"root-cause\"' '$F' >/dev/null"
ok "DEV-818 exit 8: the pr-5 lock is freed and the claim is ready for the next sweep" "! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
ok "DEV-818 exit 8: a released claim keeps its factory release marker and its Linear status returns to claim state" "jq -e '.factoryReleaseReason==\"stage fix made no progress\"' '$F' >/dev/null && grep -q '^orca linear status set ENG-1 --to In Progress' '$STUB_LOG'"

rm -f "$STUB_LINEAR_LABELS_FILE"
printf '## Root cause\n\nThe thread stayed open because the retry flag was wrong.\n\n## Changed approach\n\nFix the retry flag first.\n' > "$SFT/tmp/ENG-1-root-cause.md"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_SHOW_STATE=succeeded STUB_WORKER_DISPATCH_ID=disp-fix-2 run)
ok "DEV-818 next sweep: with a valid note it starts one fix worker and charges one round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -se 'map(select(.event==\"worker_start\" and .stage==\"fix\")) | length==1' '$SFT/logs/factory.jsonl' >/dev/null && jq -e '.stage==\"fix\" and .dispatchStage==\"fix\" and .dispatchId==\"disp-fix-2\" and .attempts==2 and .clashRounds==2 and .extraReviewRounds==1 and (.fixRounds|length)==3 and .fixRounds[2].dispatch==\"disp-fix-2\" and (has(\"fixStartPending\")|not)' '$F' >/dev/null"
ok "DEV-818 next sweep: the accepted note is copied to the claim and the fix spec carries it" "[ -f '$SFT/state/claims/test-app/ENG-1/root-cause.md' ] && grep -q 'Fix the retry flag first.' '$SFT/tmp/ENG-1-fix.md' && grep -q 'Follow the changed approach in this note or say why not.' '$SFT/tmp/ENG-1-fix.md' && grep -q 'fix worker started for PR 5: blocker 1 unresolved review thread(s), round 2 of 2' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-818 F1: a finished root-cause worker with no blocker left moves on to review without charging a round"
claim fix 2
jq '.dispatchId="disp-rc-done" | .dispatchStage="root-cause" | .fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}] | .rootCause={pr:5,tries:1,dispatch:"disp-rc-done",startedAt:"2026-01-01T00:00:00Z"} | .reviewApproved=false | del(.reviewPostedHead)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_WORKER_SHOW_STATE=succeeded STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' run)
ok "a finished root-cause worker with no fixable blocker starts a review worker and charges no round at the attempts cap" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && jq -e '.stage==\"review\" and .attempts==2 and (.fixRounds|length)==2 and (.ownerAskedAt // null)==null' '$F' >/dev/null && ! grep -q 'linear comment add ENG-1' '$STUB_LOG'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-818 F1: a finished root-cause worker with nothing left and a current approval continues the merge queue without charging a round"
claim fix 2
jq '.dispatchId="disp-rc-done" | .dispatchStage="root-cause" | .fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}] | .rootCause={pr:5,tries:1,dispatch:"disp-rc-done",startedAt:"2026-01-01T00:00:00Z"} | .reviewApproved=true | .reviewPostedHead="def456"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
cp "$SFT/bin/merge.sh" "$T/merge.real818"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_WORKER_SHOW_STATE=succeeded STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' run)
for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
cp "$T/merge.real818" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
ok "a finished root-cause worker with nothing left and a current approval continues the merge queue with no round charge" "[ $rc = 0 ] && grep -q 'continued merge queue for ENG-1 PR 5' '$T/log/out' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==2 and (.clashRounds // 0)==0 and (.extraReviewRounds // 0)==0 and (.extraReviewRetries // 0)==0 and (.fixRounds|length)==2' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-818: an exhausted limit asks the owner without a root-cause step"
rm -f "$STUB_LINEAR_LABELS_FILE" "$SFT/state/claims/test-app/ENG-1/root-cause.md" "$SFT/tmp/ENG-1-root-cause.md"
claim fix 2
jq '.fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}]' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "DEV-818 limit: a used-up real-round limit asks the owner and starts no root-cause step" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'root-cause step' '$SFT/logs/factory.jsonl' && jq -e '.ownerAskedAt != null and .attempts==2 and (has(\"rootCause\")|not) and (.fixRounds|length)==2' '$F' >/dev/null && grep -q 'limits.maxRemediationAttempts (2 of 2 fix rounds used)' '$STUB_LOG'"

echo "--- DEV-818: state failed asks the owner once without starting a worker"
rm -f "$STUB_LINEAR_LABELS_FILE" "$SFT/state/claims/test-app/ENG-1/root-cause.md"
claim fix 0
jq '.fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}] | .rootCause={pr:5,tries:2,dispatch:"disp-rc-failed",startedAt:"2026-01-01T00:00:00Z"}' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rm -f "$STUB_LINEAR_LABELS_FILE" "$SFT/tmp/ENG-1-root-cause.md"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_SHOW_STATE=succeeded run)
ok "DEV-818 state failed: asks the owner with the root-cause blocker and existing real-round limit values, once" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c '^orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c '^orca linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && grep -q 'the root-cause step ended twice without a written note' '$STUB_LOG' && grep -q 'limits.maxRemediationAttempts (0 of 2 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .ownerAskBlocker==\"the root-cause step ended twice without a written note\" and .ownerAskLimitKey==\"limits.maxRemediationAttempts\" and .rootCause.tries==2 and (.fixRounds|length)==2' '$F' >/dev/null"
printf '[{"name":"needs-human"}]\n' > "$STUB_LINEAR_LABELS_FILE"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_SHOW_STATE=succeeded run)
ok "DEV-818 state failed: a later sweep asks no second time and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q '^orca linear comment add ENG-1' '$STUB_LOG' && ! grep -q '^orca linear label add ENG-1' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- DEV-818: --dry with state due writes nothing"
rm -f "$STUB_LINEAR_LABELS_FILE" "$SFT/state/claims/test-app/ENG-1/root-cause.md" "$SFT/tmp/ENG-1-root-cause.md"
claim fix 0
jq '.fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}]' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$F" "$T/dry818.before"
rc=$(STUB_UNRESOLVED_THREADS=1 run_dry)
ok "DEV-818 dry due: prints WOULD start the root-cause step for the key, starts nothing and writes nothing" "[ $rc = 0 ] && grep -qx 'WOULD start the root-cause step for ENG-1' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && cmp -s '$F' '$T/dry818.before' && ! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"

echo "--- DEV-818 F2: a read that fails only on the second call leaves the unhandled change request and its tokens intact"
rm -f "$STUB_LINEAR_LABELS_FILE" "$SFT/state/claims/test-app/ENG-1/root-cause.md" "$SFT/tmp/ENG-1-root-cause.md"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_THREADS_FAIL_NTH=2 STUB_HEAD_SHA=aaa111 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "DEV-818 F2: the fix starts and records the unhandled change request tokens despite the snapshot read failure" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q '^gh api graphql' '$STUB_LOG' && jq -e --arg t \"$CR_TOKEN\" '.attempts==1 and .pendingChangesRequested==\$t and .pendingChangesRequestedHead==\"aaa111\" and .pendingChangesRequestedPr==\"5\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
jq '.stage="released" | .dispatchId=null' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=bbb222 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "DEV-818 F2: after the head moves the same change request is handled with no second worker and no second round" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && jq -e --arg t \"$CR_TOKEN\" '.attempts==1 and (.handledChangesRequested // \"\") == \$t and (.pendingChangesRequested // null)==null' '$F' >/dev/null"

echo "--- DEV-818 F6: a released claim handed on to review after root-cause removes its factory needs-human labels"
jq '.limits.maxRemediationAttempts=2 | .limits.maxClashRounds=10 | .limits.autoExtraReviewRounds=0 | .limits.maxReviewRounds=3 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
rm -f "$SFT/state/claims/test-app/ENG-1/root-cause.md" "$SFT/tmp/ENG-1-root-cause.md"
printf 'needs-human\n' > "$STUB_LABELS_FILE"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
claim released 0
jq '.attempts=1 | .factoryReleaseReason="stage fix made no progress" | .fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"review_finding",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}]' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_SHOW_STATE=succeeded STUB_WORKER_DISPATCH_ID=disp-rc-f6 run)
ok "DEV-818 F6 exit 8: root-cause starts and the factory labels stay for the later fix start" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and .dispatchStage==\"root-cause\" and .factoryReleaseReason==\"stage fix made no progress\"' '$F' >/dev/null && grep -qx needs-human '$STUB_LABELS_FILE' && ! grep -q 'linear label remove ENG-1' '$STUB_LOG'"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded STUB_WORKER_DISPATCH_ID=disp-review-f6 run)
ok "DEV-818 F6 hand-on: the root-cause hand-on to review removes both factory labels before set-stage" "[ $rc = 0 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && grep -q '^orca linear label remove ENG-1 --label needs-human' '$STUB_LOG' && grep -q '^gh pr edit 5 -R acme/test-app --remove-label needs-human' '$STUB_LOG' && ! grep -qx needs-human '$STUB_LABELS_FILE' && jq -e '.stage==\"review\" and (.factoryReleaseReason // \"\") == \"\" and (.factoryLabelRemovalTicketPending // false) == false and (.factoryLabelRemovalPrPending // false) == false' '$F' >/dev/null"
rm -f "$STUB_LINEAR_LABELS_FILE"
printf 'clean\n' > "$STUB_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
ok "DEV-818 F6 next sweep: no owner-only hold remains for the removed ticket label" "[ $rc = 0 ] && ! grep -q 'owner-only hold' '$T/log/out'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-818 F6: a root-cause hand-on to the merge queue removes factory labels before launching merge"
rm -f "$SFT/state/claims/test-app/ENG-1/root-cause.md" "$SFT/tmp/ENG-1-root-cause.md"
printf 'needs-human\n' > "$STUB_LABELS_FILE"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
claim fix 2
jq '.dispatchId="disp-rc-merge" | .dispatchStage="root-cause" | .factoryReleaseReason="stage fix made no progress" | .fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}] | .rootCause={pr:5,tries:1,dispatch:"disp-rc-merge",startedAt:"2026-01-01T00:00:00Z"} | .reviewApproved=true | .reviewPostedHead="def456"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
cp "$SFT/bin/merge.sh" "$T/merge.real-f6"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
cp "$T/merge.real-f6" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
ok "DEV-818 F6 merge hand-on: both factory labels are removed before merge.sh starts" "[ $rc = 0 ] && grep -q 'continued merge queue for ENG-1 PR 5' '$T/log/out' && grep -q '^orca linear label remove ENG-1 --label needs-human' '$STUB_LOG' && grep -q '^gh pr edit 5 -R acme/test-app --remove-label needs-human' '$STUB_LOG' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && ! grep -qx needs-human '$STUB_LABELS_FILE'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-818 F10: the root-cause hand-on to the merge queue records the first try free and bounds a second sweep"
jq '.limits.maxRemediationAttempts=1 | .limits.maxClashRounds=10 | .limits.autoExtraReviewRounds=0 | .limits.maxReviewRounds=3 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
rm -f "$STUB_LINEAR_LABELS_FILE" "$SFT/state/claims/test-app/ENG-1/root-cause.md" "$SFT/tmp/ENG-1-root-cause.md"
printf 'clean\n' > "$STUB_LABELS_FILE"
claim fix 0
jq '.dispatchId="disp-rc-handoff" | .dispatchStage="root-cause" | .fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}] | .rootCause={pr:5,tries:1,dispatch:"disp-rc-handoff",startedAt:"2026-01-01T00:00:00Z"} | .reviewApproved=true | .reviewPostedHead="def456"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/merge.sh" "$T/merge.real-f10"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
ok "DEV-818 F10 first hand-on: launches merge without charging a round and records the hand-on" "[ $rc = 0 ] && grep -q 'continued merge queue for ENG-1 PR 5' '$T/log/out' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==0 and .rootCause.handoffRetry==true and (.ownerAskedAt // null)==null' '$F' >/dev/null"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
ok "DEV-818 F10 second sweep: charges one attempt and retries the merge queue within budget" "[ $rc = 0 ] && grep -q 'continued merge queue for ENG-1 PR 5' '$T/log/out' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==1 and .rootCause.handoffRetry==true and (.ownerAskedAt // null)==null' '$F' >/dev/null"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
ok "DEV-818 F10 third sweep: the budget is used up, asks the owner and launches no merge" "[ $rc = 0 ] && ! grep -q 'merge-stub' '$STUB_LOG' && jq -e '.attempts==1 and .ownerAskedAt != null and .ownerAskBlocker==\"a finished fix that could not be moved on to review or merge\"' '$F' >/dev/null && grep -q 'limits.maxRemediationAttempts (1 of 1 fix rounds used)' '$STUB_LOG'"
cp "$T/merge.real-f10" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
rm -f "$STUB_LINEAR_LABELS_FILE"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-818 F11: adopting a live root-cause start keeps the factory release marker"
WT="$HOME/orca/workspaces/test-app/eng-1-work"
printf 'needs-human\n' > "$STUB_LABELS_FILE"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
claim released 0
jq '.factoryReleaseReason="stage fix made no progress" | .fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}]' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/claimctl.sh" set-json ENG-1 startInProgress "$(jq -nc --arg w "$WT" '{stage:"root-cause",worktree:$w,at:"2026-12-25T17:00:00Z",by:"run-ENG-1-1",pr:5,cause:"failed_check",head:"def456"}')"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST="$(rem_list "[$(rem_row "repo-id::${WT}" live disp-rc-adopt-f11)]")" run)
ok "DEV-818 F11 adoption: records the root-cause dispatch and keeps factoryReleaseReason for the needs-human labels" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and .dispatchStage==\"root-cause\" and .dispatchId==\"disp-rc-adopt-f11\" and .factoryReleaseReason==\"stage fix made no progress\" and (has(\"startInProgress\")|not)' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"
printf 'clean\n' > "$STUB_LABELS_FILE"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-818 F6: a root-cause hand-on to bot review removes factory labels before requesting it"
printf 'needs-human\n' > "$STUB_LABELS_FILE"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
jq '.stageRouting.codeReviewer="bot"' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
claim fix 2
jq '.dispatchId="disp-rc-bot" | .dispatchStage="root-cause" | .factoryReleaseReason="stage fix made no progress" | .fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}] | .rootCause={pr:5,tries:1,dispatch:"disp-rc-bot",startedAt:"2026-01-01T00:00:00Z"} | .reviewApproved=false | del(.reviewPostedHead)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
cp "$SFT/bin/review-stage.sh" "$T/review-stage.real-f6"
cat > "$SFT/bin/review-stage.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "review-stage.sh args: $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/review-stage.sh"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
cp "$T/review-stage.real-f6" "$SFT/bin/review-stage.sh"; chmod +x "$SFT/bin/review-stage.sh"
jq 'del(.stageRouting.codeReviewer)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
ok "DEV-818 F6 bot hand-on: both factory labels are removed before the bot review request" "[ $rc = 0 ] && grep -qF 'review-stage.sh args: start ENG-1 5' '$STUB_LOG' && grep -q '^orca linear label remove ENG-1 --label needs-human' '$STUB_LOG' && grep -q '^gh pr edit 5 -R acme/test-app --remove-label needs-human' '$STUB_LOG' && ! grep -qx needs-human '$STUB_LABELS_FILE'"
rm -f "$STUB_LINEAR_LABELS_FILE"
printf 'clean\n' > "$STUB_LABELS_FILE"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-818 thread: failed review starts after the root-cause hand-on are counted and capped"
jq '.limits.maxRemediationAttempts=2 | .limits.maxClashRounds=10 | .limits.autoExtraReviewRounds=0 | .limits.maxReviewRounds=3 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
claim fix 0
jq '.dispatchId="disp-rc-retry" | .dispatchStage="root-cause" | .fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}] | .rootCause={pr:5,tries:1,dispatch:"disp-rc-retry",startedAt:"2026-01-01T00:00:00Z"} | .reviewApproved=false | del(.reviewPostedHead)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/run.sh" "$T/run.real-retry"
cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "run.sh-stub $*" >> "$STUB_LOG"
exit 1
EOS
chmod +x "$SFT/bin/run.sh"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
ok "first failed review start after root-cause: the initial hand-on ran once and the failure charges one attempt and marks the retry" "[ $rc = 0 ] && grep -q 'run.sh-stub ENG-1 review' '$STUB_LOG' && jq -e '.attempts==1 and .rootCause.handoffRetry==true and (.ownerAskedAt // null)==null' '$F' >/dev/null"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
ok "second failed review start after root-cause: still within the limit, it retries and charges the second attempt" "[ $rc = 0 ] && grep -q 'run.sh-stub ENG-1 review' '$STUB_LOG' && jq -e '.attempts==2 and .rootCause.handoffRetry==true and (.ownerAskedAt // null)==null' '$F' >/dev/null"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
ok "third sweep after the failed hand-offs: the budget is used up, the owner is asked and no review start is retried" "[ $rc = 0 ] && ! grep -q 'run.sh-stub' '$STUB_LOG' && jq -e '.attempts==2 and .ownerAskedAt != null and .ownerAskBlocker==\"a finished fix that could not be moved on to review or merge\"' '$F' >/dev/null && grep -q 'limits.maxRemediationAttempts (2 of 2 fix rounds used)' '$STUB_LOG'"
cp "$T/run.real-retry" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
rm -f "$STUB_LINEAR_LABELS_FILE"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-818 thread: a failed bot review request after the root-cause hand-on is counted and capped"
jq '.stageRouting.codeReviewer="bot" | .limits.maxRemediationAttempts=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
claim fix 0
jq '.dispatchId="disp-rc-bot-retry" | .dispatchStage="root-cause" | .fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}] | .rootCause={pr:5,tries:1,dispatch:"disp-rc-bot-retry",startedAt:"2026-01-01T00:00:00Z"} | .reviewApproved=false | del(.reviewPostedHead)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/review-stage.sh" "$T/review-stage.real-retry"
cat > "$SFT/bin/review-stage.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "review-stage.sh args: $*" >> "$STUB_LOG"
exit 1
EOS
chmod +x "$SFT/bin/review-stage.sh"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
ok "first failed bot review request after root-cause: the failure charges one attempt and marks the retry" "[ $rc = 0 ] && grep -qF 'review-stage.sh args: start ENG-1 5' '$STUB_LOG' && jq -e '.attempts==1 and .rootCause.handoffRetry==true and (.ownerAskedAt // null)==null' '$F' >/dev/null"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
ok "second sweep after the failed bot review requests: the budget is used up and the owner is asked before another request" "[ $rc = 0 ] && ! grep -q 'review-stage.sh args' '$STUB_LOG' && jq -e '.attempts==1 and .ownerAskedAt != null and .ownerAskBlocker==\"a finished fix that could not be moved on to review or merge\"' '$F' >/dev/null && grep -q 'limits.maxRemediationAttempts (1 of 1 fix rounds used)' '$STUB_LOG'"
cp "$T/review-stage.real-retry" "$SFT/bin/review-stage.sh"; chmod +x "$SFT/bin/review-stage.sh"
jq '.limits.maxRemediationAttempts=2 | del(.stageRouting.codeReviewer)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
rm -f "$STUB_LINEAR_LABELS_FILE"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-864: no fix worker past the reply limit while the bot chat is running"
jq '.stageRouting.codeReviewer="worker" | .stageRouting.botReplyTimeoutMinutes=10 | .limits.workerHardCapMinutes=180' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
claim review 0
jq --arg t "$(utc_ago 11 M)" '.reviewRoute="bot" | .botSentAt=$t | .botChatId="chat-1" | del(.botReplyAt)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_BOT_CHATS_JSON='{"ok":true,"result":{"chats":[{"id":"chat-1","closed":false,"lastActivityAt":1767139200000,"lastTurn":{"state":"open","at":1767139200000}}]}}' run)
ok "DEV-864 no fix worker while the chat is still working" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'bot review chat still working' '$T/log/out' && jq -e '.stage==\"review\" and .attempts==0' '$F' >/dev/null"
claim review 0
jq --arg t "$(utc_ago 11 M)" '.reviewRoute="bot" | .botSentAt=$t | .botChatId="chat-1" | del(.botReplyAt)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_BOT_CHATS_JSON='{"ok":true,"result":{"chats":[{"id":"chat-1","closed":false,"lastActivityAt":1767139200000,"lastTurn":{"state":"settled","at":1767139200000,"outcome":"success"}}]}}' run)
ok "DEV-864 a settled chat starts the fix worker" "[ $rc = 0 ] && grep -q '^orca orchestration worker-start' '$STUB_LOG' && jq -e '.attempts==1' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
echo "--- draft during QA is skipped by remediate only when draftDuringQa is on"
jq '.repositories["Test App"].draftDuringQa=false' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_IS_DRAFT=true STUB_UNRESOLVED_THREADS=1 run)
ok "draft off: a draft PR still gets the normal fix worker as before" "[ $rc = 0 ] && [ \"\$(grep -c '^orca orchestration worker-start' '$STUB_LOG')\" = 1 ] && jq -e '.attempts==1 and .stage==\"fix\"' '$F' >/dev/null"
jq '.repositories["Test App"].draftDuringQa=true' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
claim qa 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_IS_DRAFT=true STUB_UNRESOLVED_THREADS=1 run)
ok "draft on: a claim at stage qa with a draft PR is skipped with no worker, attempt or blocker scan" "[ $rc = 0 ] && grep -q 'skip ENG-1 PR 5: draft pull request is still in QA' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q '^gh api graphql' '$STUB_LOG' && jq -e '.attempts==0 and .stage==\"qa\"' '$F' >/dev/null"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_IS_DRAFT=true STUB_UNRESOLVED_THREADS=1 run)
ok "draft on: any draft pull request is skipped entirely without a repair or an attempt count" "[ $rc = 0 ] && grep -q 'skip ENG-1 PR 5: draft pull request is still in QA' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q '^gh api graphql' '$STUB_LOG' && jq -e '.attempts==0 and .stage==\"released\"' '$F' >/dev/null"
claim qa 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_IS_DRAFT_FAIL=1 STUB_UNRESOLVED_THREADS=1 run)
ok "unreadable draft status: remediate skips the claim with no worker, attempt or blocker scan" "[ $rc = 0 ] && grep -q 'skip ENG-1 PR 5: could not read whether the pull request is a draft' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q '^gh api graphql' '$STUB_LOG' && jq -e '.attempts==0 and .stage==\"qa\"' '$F' >/dev/null"
jq 'del(.repositories["Test App"].draftDuringQa)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
