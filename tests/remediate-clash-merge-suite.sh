#!/bin/bash
# shellcheck disable=SC2034,SC2154
# tests/remediate-clash-merge-suite.sh [REPO_DIR]
# Clash records and direct merges.
# Stubbed suite for bin/remediate.sh; uses the shared stubs and fixture in tests/remediate-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/remediate-lib.sh"

jq '.limits.maxRemediationAttempts=3 | .limits.maxClashRounds=10 | .limits.autoExtraReviewRounds=6 | .limits.maxReviewRounds=3 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
cp "$SFT/intake-policy.json" "$T/pol.after-dev759"
jq 'del(.limits.autoExtraReviewRounds)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
echo "--- DEV-757 review fixes A2: a busy claim lock after a good review start journals the clash record and recovery folds it"
hand_clash_claim
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456 | jq -c '. + {state:"open"}')]"
cp "$SFT/bin/run.sh" "$T/run.sh.real-a2"
cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
"$HOME/.orca/software-factory/bin/run.sh.real-a2" "$@" || exit $?
"$HOME/.orca/software-factory/bin/claimctl.sh" lock ENG-1
exit 0
EOS
mv "$T/run.sh.real-a2" "$SFT/bin/run.sh.real-a2"
chmod +x "$SFT/bin/run.sh"
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
"$SFT/bin/lock.sh" release "claim-test-app-ENG-1" >/dev/null 2>&1 || true
mv "$SFT/bin/run.sh.real-a2" "$T/run.sh.real-a2"; cp "$T/run.sh.real-a2" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "A2 busy lock after a good review start journals the clash record, proof spend and review-start head" "[ $rc = 0 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && [ \$(grep -rl '\"lastFixRoundKind\":\"clash\"' '$SFT/state/claims/test-app/ENG-1/pending-updates' 2>/dev/null | wc -l | tr -d ' ') -ge 1 ] && jq -e '.stage==\"review\" and .attempts==3 and .clashRounds==1 and .clashCountedHead==\"oldhead\"' '$F' >/dev/null"
post_review_verdict worker
ok "A2 the real verdict approves the head while the journal still waits" "jq -e '.reviewApproved==true and .reviewPostedHead==\"def456\"' '$F' >/dev/null"
cp "$SFT/bin/merge.sh" "$T/merge.sh.real-a2"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
reset_env
STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/recover-a2" 2>&1; rrc=$?
for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
cp "$T/merge.sh.real-a2" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
ok "A2 recovery folds the journal and counts the rerun as a clash round instead of releasing at attempts 3" "[ $rrc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-a2' && ! grep -q 'released ENG-1' '$T/log/recover-a2' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==2 and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not) and (has(\"clashCountedHead\")|not)' '$F' >/dev/null"
ok "A2 the folded journal is cleared" "! find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' 2>/dev/null | grep -q ."

echo "--- DEV-757 review fix F14: a direct merge run folds a journaled clash record before spending it"
hand_clash_claim
jq '.attempts=2' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456 | jq -c '. + {state:"open"}')]"
cp "$SFT/bin/run.sh" "$T/run.sh.real-f14"
cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
"$HOME/.orca/software-factory/bin/run.sh.real-f14" "$@" || exit $?
"$HOME/.orca/software-factory/bin/claimctl.sh" lock ENG-1
exit 0
EOS
mv "$T/run.sh.real-f14" "$SFT/bin/run.sh.real-f14"
chmod +x "$SFT/bin/run.sh"
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
"$SFT/bin/lock.sh" release "claim-test-app-ENG-1" >/dev/null 2>&1 || true
mv "$SFT/bin/run.sh.real-f14" "$T/run.sh.real-f14"; cp "$T/run.sh.real-f14" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "F14 setup: busy claim lock after the clash review start journals the clash record" "[ $rc = 0 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && [ \$(grep -rl '\"lastFixRoundKind\":\"clash\"' '$SFT/state/claims/test-app/ENG-1/pending-updates' 2>/dev/null | wc -l | tr -d ' ') -ge 1 ] && jq -e '.stage==\"review\" and .attempts==2 and .clashRounds==1' '$F' >/dev/null"
post_review_verdict worker
ok "F14 setup: the real verdict approves the head while the journal still waits" "jq -e '.reviewApproved==true and .reviewPostedHead==\"def456\"' '$F' >/dev/null"
reset_env
STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 DRY_MERGE=1 "$SFT/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/log/direct-merge-f14" 2>&1 || true
ok "F14 direct merge folds the journal, spends the clash record without charging another clash round" "jq -e '.attempts==2 and .clashRounds==1 and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null && ! find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' 2>/dev/null | grep -q ."
cp "$SFT/bin/merge.sh" "$T/merge.sh.real-f14"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
reset_env
STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/recover-f14" 2>&1; rrc=$?
for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
cp "$T/merge.sh.real-f14" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
ok "F14 after the direct merge the next rerun counts in attempts and does not count clashRounds twice" "[ $rrc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-f14' && ! grep -q 'released ENG-1' '$T/log/recover-f14' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==1 and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null"

echo "--- DEV-805: a direct merge killed after spending a journaled clash record does not count the round twice"
mkdir -p "$T/killstub"
cat > "$T/killstub/gh" <<EOS
#!/bin/bash
case "\$*" in
  *"--json statusCheckRollup"*)
    if [ -f "\$KILL_PID_FILE" ]; then
      _pid=\$(cat "\$KILL_PID_FILE" 2>/dev/null)
      rm -f "\$KILL_PID_FILE"
      if [ -n "\$_pid" ]; then kill -9 "\$_pid" 2>/dev/null; fi
      exit 1
    fi;;
esac
exec "$T/stub/gh" "\$@"
EOS
chmod +x "$T/killstub/gh"
for dev805_stage in review merging; do
  rm -rf "$SFT/state/claims/test-app/ENG-1/pending-updates"
  hand_clash_claim
  jq '.attempts=1' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean def456 | jq -c '. + {state:"open"}')]"
  cp "$SFT/bin/run.sh" "$T/run.sh.real-dev805"
  cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
"$HOME/.orca/software-factory/bin/run.sh.real-dev805" "$@" || exit $?
"$HOME/.orca/software-factory/bin/claimctl.sh" lock ENG-1
exit 0
EOS
  mv "$T/run.sh.real-dev805" "$SFT/bin/run.sh.real-dev805"
  chmod +x "$SFT/bin/run.sh"
  rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
  "$SFT/bin/lock.sh" release "claim-test-app-ENG-1" >/dev/null 2>&1 || true
  mv "$SFT/bin/run.sh.real-dev805" "$T/run.sh.real-dev805"; cp "$T/run.sh.real-dev805" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
  ok "DEV-805 $dev805_stage setup: busy claim lock after the clash review start journals the clash record" "[ $rc = 0 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && [ \$(grep -rl '\"lastFixRoundKind\":\"clash\"' '$SFT/state/claims/test-app/ENG-1/pending-updates' 2>/dev/null | wc -l | tr -d ' ') -ge 1 ] && jq -e '.stage==\"review\" and .attempts==1 and .clashRounds==1' '$F' >/dev/null"
  post_review_verdict worker
  if [ "$dev805_stage" = merging ]; then
    "$SFT/bin/claimctl.sh" set-stage ENG-1 merging
  fi
  ok "DEV-805 $dev805_stage setup: the clash record is in state.json and a journal file, attempts 1 and clashRounds 1" "jq -e '.lastFixRoundKind==\"clash\" and .attempts==1 and .clashRounds==1' '$F' >/dev/null && [ \$(grep -rl '\"lastFixRoundKind\":\"clash\"' '$SFT/state/claims/test-app/ENG-1/pending-updates' 2>/dev/null | wc -l | tr -d ' ') -ge 1 ]"
  if [ "$dev805_stage" = merging ]; then expected_clash_after_kill=2; else expected_clash_after_kill=1; fi
  reset_env
  rm -f "$T/merge-kill.pid"
  rc=$(KILL_PID_FILE="$T/merge-kill.pid" PATH="$T/killstub:$PATH" DRY_MERGE=1 STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 bash -c 'echo $$ > "$KILL_PID_FILE"; exec "$@"' _ "$SFT/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/log/merge-kill-dev805-$dev805_stage" 2>&1; echo $?)
  ok "DEV-805 $dev805_stage direct merge is killed at the first check read after spending the journaled record" "[ $rc = 137 ]"
  ok "DEV-805 $dev805_stage killed merge leaves the claim and PR locks held" "'$SFT/bin/lock.sh' show claim-test-app-ENG-1 >/dev/null 2>&1 && '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
  ok "DEV-805 $dev805_stage after the kill the record and journal are gone and only clashRounds moved as expected" "jq -e '.attempts==1 and .clashRounds==$expected_clash_after_kill and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null && ! find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' 2>/dev/null | grep -q ."
  for _ld in "$SFT/state/locks/claim-test-app-ENG-1" "$SFT/state/locks/pr-test-app-5"; do
    jq '.since="2020-01-01T00:00:00Z"' "$_ld/owner.json" > "$T/lock-owner.$$" && mv "$T/lock-owner.$$" "$_ld/owner.json"
  done
  cp "$SFT/bin/merge.sh" "$T/merge.sh.real-dev805"
  cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
  chmod +x "$SFT/bin/merge.sh"
  reset_env
  STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/recover-dev805-$dev805_stage" 2>&1; rrc=$?
  for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
  cp "$T/merge.sh.real-dev805" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
  ok "DEV-805 $dev805_stage recover exits 0, restarts the merge and does not release the claim" "[ $rrc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-dev805-$dev805_stage' && ! grep -q 'released ENG-1' '$T/log/recover-dev805-$dev805_stage' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG'"
  ok "DEV-805 $dev805_stage recover leaves the record and journal gone, counts the rerun in attempts and keeps clashRounds at $expected_clash_after_kill" "jq -e '.attempts==2 and .clashRounds==$expected_clash_after_kill and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null && ! find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' 2>/dev/null | grep -q ."
  "$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1 || true
  "$SFT/bin/lock.sh" release claim-test-app-ENG-1 >/dev/null 2>&1 || true
done

echo "--- DEV-757 review fix: hand-started clash start dry run and failed kind write"
hand_clash_claim
cp "$F" "$T/hand-clash-dry-before"
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run_dry)
ok "the dry run on a finished hand-started clash fix prints the WOULD review line, writes no record and keeps the proof" "[ $rc = 0 ] && grep -q 'WOULD move ENG-1 to stage review' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && cmp -s '$F' '$T/hand-clash-dry-before' && jq -e '.stage==\"fix\" and .attempts==3 and .clashRounds==1 and .clashCountedHead==\"oldhead\" and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null"

JQ_REAL=$(command -v jq)
cat > "$T/stub/jq" <<EOS
#!/bin/bash
if [ "\${STUB_JQ_FAIL_HAND_CLASH_RECORD:-0}" = 1 ]; then
  for _a in "\$@"; do
    case "\$_a" in
      *'.lastFixRoundKind="clash"'*)
        case "\$_a" in *'del(.clashCountedHead)'*) ;; *) exit 1;; esac;;
    esac
  done
fi
exec "$JQ_REAL" "\$@"
EOS
chmod +x "$T/stub/jq"
hand_clash_claim
cp "$F" "$T/hand-writefail-before"
rc=$(STUB_JQ_FAIL_HAND_CLASH_RECORD=1 STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "a failed kind write before the worker review start starts no review, leaves the claim unchanged and retries next sweep" "[ $rc = 0 ] && grep -q 'could not record the hand-started clash round before starting a review worker' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && cmp -s '$F' '$T/hand-writefail-before' && jq -e '.stage==\"fix\" and .clashCountedHead==\"oldhead\" and (has(\"lastFixRoundKind\")|not)' '$F' >/dev/null"
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "the next sweep retries the review start and spends the proof once the start succeeds" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && jq -e '.stage==\"review\" and .attempts==3 and .clashRounds==1 and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-hand\" and (has(\"clashCountedHead\")|not)' '$F' >/dev/null"
jq '.stageRouting.codeReviewer="bot"' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
hand_clash_claim
cp "$F" "$T/hand-writefail-bot-before"
rc=$(STUB_JQ_FAIL_HAND_CLASH_RECORD=1 STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "a failed kind write before the bot review request starts no review, leaves the claim unchanged and retries next sweep" "[ $rc = 0 ] && grep -q 'could not record the hand-started clash round before requesting a bot review' '$T/log/out' && ! grep -q '^orca orchestration send ' '$STUB_LOG' && cmp -s '$F' '$T/hand-writefail-bot-before' && jq -e '.stage==\"fix\" and .clashCountedHead==\"oldhead\" and (has(\"lastFixRoundKind\")|not)' '$F' >/dev/null"
jq 'del(.stageRouting.codeReviewer)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
rm -f "$T/stub/jq"

claim fix 0
jq '.clashCountedHead="oldhead"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LABELS_FILE"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 run)
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
ok "F6: a real-problem fix round starting removes clashCountedHead" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and .lastFixRoundKind==\"real\" and (has(\"clashCountedHead\")|not)' '$F' >/dev/null"

echo "--- DEV-757 round 3: counter table over the recorded clash round and follow-up"
# The recorded clash round begins with attempts 1 and clashRounds 1 so each follow-up shows
# which counter moves and by how much; every counted sweep must move exactly one counter by one.
matrix_reset_claim() {
  "$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1 || true
  : > "$STUB_LABELS_FILE"
  rm -f "$STUB_LINEAR_LABELS_FILE"
  claim fix 1
  jq '.clashRounds=1 | .dispatchId="disp-clash-done" | .dispatchStage="fix" |
      .lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-clash-done" |
      .reviewApproved=false' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean def456 | jq -c '. + {state:"open"}')]"
}
matrix_wait_merge() {
  for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
}

cp "$SFT/bin/merge.sh" "$T/merge.sh.real-matrix"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
cp "$SFT/bin/run.sh" "$T/run.sh.real-matrix"
cp "$SFT/bin/review-stage.sh" "$T/review-stage.sh.real-matrix"

jq 'del(.stageRouting.codeReviewer)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
tag="worker/remediate-clash"
matrix_reset_claim
cp "$F" "$T/matrix-busy-before"
printf '#!/bin/bash\nexit 5\n' > "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
rc=$(run)
cp "$T/run.sh.real-matrix" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "$tag / review start busy: no counter moves (total 0), no record, proof or proof spend changes" "[ $rc = 0 ] && grep -q 'stage review busy' '$T/log/out' && ! grep -q 'orca linear comment add\|orca linear label add' '$STUB_LOG' && cmp -s '$F' '$T/matrix-busy-before'"

rc=$(run)
ok "$tag / review started: no counter moves (total 0), one review worker, no owner question" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && ! grep -q 'orca linear comment add' '$STUB_LOG' && jq -e '.stage==\"review\" and .attempts==1 and .clashRounds==1' '$F' >/dev/null"
ok "$tag / review started: keeps the recorded clash round and spends clashCountedHead" "jq -e '.lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-clash-done\" and (has(\"clashCountedHead\")|not)' '$F' >/dev/null"
post_review_verdict worker
ok "$tag / approved: no counter moves (total 0) before the merge rerun" "jq -e '.reviewApproved==true and .reviewPostedHead==\"def456\" and .attempts==1 and .clashRounds==1' '$F' >/dev/null"
reset_env
STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/matrix-recover" 2>&1
ok "$tag / recover runs before merge.sh: clashRounds +1 (total 1), attempts unchanged, record spent" "grep -q 'restarted merge for ENG-1 PR 5' '$T/log/matrix-recover' && ! grep -q 'released ENG-1' '$T/log/matrix-recover' && jq -e '.attempts==1 and .clashRounds==2 and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null"
matrix_wait_merge
ok "$tag / recover runs before merge.sh: merge.sh started" "grep -q 'merge-stub ENG-1 5' '$STUB_LOG'"
reset_env
STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/matrix-recover-2" 2>&1
rc2=$?
matrix_wait_merge
ok "$tag / merge.sh killed and rerun: attempts +1 (total 1), clashRounds unchanged" "[ $rc2 = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/matrix-recover-2' && ! grep -q 'released ENG-1' '$T/log/matrix-recover-2' && jq -e '.attempts==2 and .clashRounds==2' '$F' >/dev/null && grep -q 'merge-stub ENG-1 5' '$STUB_LOG'"
jq 'del(.stageRouting.codeReviewer)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
cp "$T/merge.sh.real-matrix" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
cp "$T/review-stage.sh.real-matrix" "$SFT/bin/review-stage.sh"; chmod +x "$SFT/bin/review-stage.sh"

echo "--- DEV-757 review fixes A1: a direct merge run spends the clash record so the later rerun counts in attempts"
claim fix 0
jq '.clashRounds=1 | .prNumber=5 | .dispatchId="disp-clash-done" | .dispatchStage="fix" |
    .lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-clash-done" |
    .reviewApproved=false | .clashCountedHead="oldhead" |
    .awaitingDiffSha="oldsha0000000000"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456 | jq -c '. + {state:"open"}')]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "A1 setup: the clash repair starts a review and keeps the clash record" "[ $rc = 0 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && jq -e '.stage==\"review\" and .attempts==0 and .clashRounds==1 and .lastFixRoundKind==\"clash\"' '$F' >/dev/null"
post_review_verdict worker
reset_env
STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 DRY_MERGE=1 "$SFT/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/log/direct-merge-a1" 2>&1 || true
ok "A1 a direct first merge run after review approval spends the clash record without charging another clash round" "jq -e '.attempts==0 and .clashRounds==1 and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null"
cp "$SFT/bin/merge.sh" "$T/merge.sh.real-a1"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
reset_env
STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/recover-a1" 2>&1; rrc=$?
for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
cp "$T/merge.sh.real-a1" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
ok "A1 the later rerun after the direct merge counts in attempts and does not count clashRounds twice" "[ $rrc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-a1' && ! grep -q 'released ENG-1' '$T/log/recover-a1' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==1 and .clashRounds==1' '$F' >/dev/null"

echo "--- DEV-757 F17: a direct merge rerun at a merge stage still charges one clash round and spends the record"
claim merging 0
jq '.clashRounds=1 | .prNumber=5 | .reviewApproved=true | .reviewPostedHead="def456" | .dispatchId="disp-clash-done" | .dispatchStage="fix" | .lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-clash-done"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LABELS_FILE"
reset_env
STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 DRY_MERGE=1 "$SFT/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/log/direct-merge-rerun" 2>&1 || true
ok "F17 a direct merge rerun at stage merging charges one clash round and spends the clash record" "jq -e '.attempts==0 and .clashRounds==2 and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null"

echo "--- DEV-757: real scripts on one claim in auto mode, never parked, count only clashRounds once per round"
jq '.enabled=true | .merge.mode="auto" | .merge.allowBotMerge=false |
    .models |= with_entries(.value=["stub/a","stub/b"]) |
    .limits.maxRemediationAttempts=3 | .limits.maxClashRounds=10 |
    .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' \
  "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
it_reset() { : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"; rm -f "$STUB_WORKER_STARTED_FILE"; }
it_wait_merge() {
  local i=0
  while [ "$i" -lt 1200 ]; do
    if grep -q 'NEEDS HUMAN: CI not green' "$SFT/logs/factory.jsonl" 2>/dev/null \
      && "$SFT/bin/claimctl.sh" lock ENG-1 >/dev/null 2>&1; then
      "$SFT/bin/claimctl.sh" unlock ENG-1 >/dev/null 2>&1
      ! "$SFT/bin/lock.sh" show pr-5 >/dev/null 2>&1 && break
    fi
    /bin/sleep 0.05; i=$((i+1))
  done
  /bin/sleep 0.05
}
claim review 3
jq '.awaitingSince="2020-01-01T00:00:00Z" | .awaitingHead="greenhead" | .checksGreenHead="greenhead"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LABELS_FILE"; printf 'merge-approved\n' > "$STUB_LABELS_FILE"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456 | jq -c '. + {state:"open"}')]"
printf 'No findings.\n' > "$T/it-review.md"
printf 'QA: PASS\nAC1: verified\n' > "$T/it-qa.md"
it_reset
STUB_HEAD_SHA=def456 STUB_DIFF_TEXT='diff --git a b' "$SFT/bin/review-comment.sh" ENG-1 5 APPROVED "$T/it-review.md" "$T/it-qa.md" stub/a qa-model > "$T/log/it-approve1" 2>&1
ok "real scripts setup: the real review comment approves the pull request at the current head" "jq -e '.attempts==3 and .reviewApproved==true and .reviewPostedHead==\"def456\" and (.reviewRounds.pr==5)' '$F' >/dev/null"
it_reset
IT_ENV=(STUB_COMPARE_OK=1 STUB_GREEN_HEAD=greenhead STUB_NEW_HEAD=def456
  STUB_OLD_DIFF='diff --git a b' STUB_NEW_DIFF='diff --git a b' STUB_MERGE_BASE=def456
  STUB_HEAD_SHA=def456 STUB_DIFF_TEXT='diff --git a b' STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1
  'STUB_CHECKS_JSON=[{"name":"build","state":"fail"}]')
it_rc=0
env "${IT_ENV[@]}" "$SFT/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/log/it-merge1" 2>&1 || it_rc=$?
ok "real scripts: merge.sh stops on a red required check without parking or writing prNumber" "[ $it_rc = 2 ] && grep -q 'CI failed' '$T/log/it-merge1' && jq -e '(.stage!=\"awaiting-approval\") and (has(\"prNumber\")|not) and (.onHold // false)==false' '$F' >/dev/null"
it_reset
env "${IT_ENV[@]}" "$SFT/bin/recover.sh" > "$T/log/it-recover1" 2>&1; it_rc=$?
it_wait_merge
ok "real scripts: recover proves the base-only failure, records the head and counts one clash round with no owner question" "[ $it_rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/it-recover1' && ! grep -q 'released ENG-1\|linear comment add\|linear label add ENG-1 --label needs-human' '$T/log/it-recover1' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==1 and .clashCountedHead==\"def456\" and (has(\"lastFixRoundKind\")|not) and (.ownerAskedAt // null)==null and (has(\"prNumber\")|not)' '$F' >/dev/null"
it_reset
STUB_HEAD_SHA=def456 STUB_DIFF_TEXT='diff --git a b' STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 "$SFT/bin/run.sh" ENG-1 fix stub/a > "$T/log/it-handfix" 2>&1; it_rc=$?
ok "real scripts: the hand-started fix keeps the recorded clash proof without a prNumber field" "[ $it_rc = 0 ] && jq -e '.stage==\"fix\" and .dispatchId==\"disp-1\" and .dispatchStage==\"fix\" and .clashCountedHead==\"def456\" and (has(\"prNumber\")|not)' '$F' >/dev/null"
prlist "[$(entry 5 factory/ENG-1 '[]' clean fix456 | jq -c '. + {state:"open"}')]"
IT_ENV2=(STUB_COMPARE_OK=1 STUB_GREEN_HEAD=greenhead STUB_NEW_HEAD=fix456
  STUB_OLD_DIFF='diff --git a b' STUB_NEW_DIFF='diff --git a c' STUB_MERGE_BASE=def456
  STUB_HEAD_SHA=fix456 STUB_DIFF_TEXT='diff --git a c' STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1
  STUB_WORKER_SHOW_STATE=succeeded
  'STUB_CHECKS_JSON=[{"name":"build","state":"pass"}]')
it_reset
env "${IT_ENV2[@]}" "$SFT/bin/remediate.sh" > "$T/log/it-sweep" 2>&1; it_rc=$?
ok "real scripts: the finished hand fix leaves a stale review and the sweep starts a new review on the clash counter with no owner question" "[ $it_rc = 0 ] && grep -q 'moved ENG-1 to stage review' '$T/log/it-sweep' && ! grep -q 'linear comment add\|linear label add ENG-1 --label needs-human' '$STUB_LOG' && jq -e '.stage==\"review\" and .attempts==3 and .clashRounds==1 and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-1\" and (has(\"clashCountedHead\")|not) and (.ownerAskedAt // null)==null' '$F' >/dev/null && grep -q 'review void' '$SFT/logs/factory.jsonl'"
it_reset
STUB_HEAD_SHA=fix456 STUB_DIFF_TEXT='diff --git a c' "$SFT/bin/review-comment.sh" ENG-1 5 APPROVED "$T/it-review.md" "$T/it-qa.md" stub/a qa-model > "$T/log/it-approve2" 2>&1
ok "real scripts: the fresh review comment approves the new head" "jq -e '.reviewApproved==true and .reviewPostedHead==\"fix456\" and .attempts==3 and .clashRounds==1 and (.staleReviewPending // false)==false' '$F' >/dev/null"
IT_ENV3=(STUB_COMPARE_OK=1 STUB_GREEN_HEAD=greenhead STUB_NEW_HEAD=fix456
  STUB_OLD_DIFF='diff --git a b' STUB_NEW_DIFF='diff --git a b' STUB_MERGE_BASE=def456
  STUB_HEAD_SHA=fix456 STUB_DIFF_TEXT='diff --git a c' STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1
  'STUB_CHECKS_JSON=[{"name":"build","state":"fail"}]')
it_reset
env "${IT_ENV3[@]}" "$SFT/bin/recover.sh" > "$T/log/it-recover2" 2>&1; it_rc=$?
it_wait_merge
ok "real scripts: the final recover counts one more clash round, asks nothing and leaves attempts at 3" "[ $it_rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/it-recover2' && ! grep -q 'released ENG-1\|linear comment add\|linear label add ENG-1 --label needs-human' '$T/log/it-recover2' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==2 and .clashCountedHead==\"fix456\" and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not) and (.ownerAskedAt // null)==null' '$F' >/dev/null"

cp "$T/pol.after-dev759" "$SFT/intake-policy.json"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
