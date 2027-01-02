#!/bin/bash
# shellcheck disable=SC2034,SC2154
# tests/remediate-adopt-suite.sh [REPO_DIR]
# Recover then remediate and killed starts.
# Stubbed suite for bin/remediate.sh; uses the shared stubs and fixture in tests/remediate-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/remediate-lib.sh"

echo "--- DEV-658 (F2 b and d): recover.sh followed by remediate.sh starts exactly one worker"
# recover.sh's own PR list and Linear reads need a shape remediate.sh's stub gh/orca do not return
# (headSha and a bare ticket state object), so recover.sh runs with a second, minimal stub directory
# just for this one call; remediate.sh runs right after with this file's normal stubs.
mkdir -p "$T/recstub"
cat > "$T/recstub/gh" <<'EOS'
#!/bin/bash
echo "recgh $*" >> "$STUB_LOG"
case "$*" in
  "auth status") echo "Logged in"; exit 0;;
  "pr list "*) printf '[{"number":5,"state":"open","title":"fix: recover","headSha":"deadbeef"}]\n'; exit 0;;
esac
exit 0
EOS
cat > "$T/recstub/orca" <<'EOS'
#!/bin/bash
echo "recorca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear issue") echo '{"result":{"issue":{"identifier":"ENG-1","title":"Fix the thing that needs fixing","labels":[],"state":{"name":"In Progress"}}}}';;
  "orchestration worker-show")
    d=""; shift 2
    while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
    echo '{"ok":true,"result":{"stage":"settled"}}';;
  "orchestration worker-list")
    if [ -n "${STUB_WORKER_LIST:-}" ]; then printf '%s\n' "$STUB_WORKER_LIST"; exit 0; fi
    if [ "${STUB_WORKER_LIST_RAW+set}" = set ]; then printf '%s\n' "$STUB_WORKER_LIST_RAW"; exit 0; fi
    printf '{"ok":true,"result":{"workers":[],"scope":{"source":"all"},"nextCursor":null}}\n';;
esac
exit 0
EOS
chmod +x "$T/recstub/gh" "$T/recstub/orca"
run_recover_then_remediate() { # expects CHECKS_JSON set by the caller
  claim fix 0
  NOW=$(date -u +%FT%TZ)
  jq --arg n "$NOW" '.stageStartedAt=$n | .updatedAt=$n | .startedAt=$n' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  rm -f "$STUB_LINEAR_LABELS_FILE"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
  reset_env
  # shellcheck disable=SC2034 # REC_OUT is read by the eval'd ok() assertions below
  REC_OUT=$(PATH="$T/recstub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" GH_TRY_FAST=1 "$SFT/bin/recover.sh" 2>&1)
  rc=$(STUB_CHECKS_JSON="$CHECKS_JSON" run)
}
CHECKS_JSON='[{"name":"build","state":"fail"}]'
run_recover_then_remediate
ok "F2b via recover+remediate: recover.sh hands stage fix to bin/remediate.sh and starts no worker" "printf '%s\n' \"\$REC_OUT\" | grep -q 'PR 5 is owned by bin/remediate.sh' && ! printf '%s\n' \"\$REC_OUT\" | grep -q '^orca orchestration worker-start '"
ok "F2b via recover+remediate: remediate.sh then starts exactly one worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

CHECKS_JSON='[{"name":"build","state":"pass"}]'
run_recover_then_remediate
ok "F2d via recover+remediate: recover.sh hands stage fix to bin/remediate.sh and starts no worker" "printf '%s\n' \"\$REC_OUT\" | grep -q 'PR 5 is owned by bin/remediate.sh' && ! printf '%s\n' \"\$REC_OUT\" | grep -q '^orca orchestration worker-start '"
ok "F2d via recover+remediate: remediate.sh then starts exactly one worker (the review worker)" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"review\"' '$F' >/dev/null"

echo "--- DEV-658 (review round 3): recover.sh's merge-stage branch clears a fix mark with no worker and reruns the merge queue; bin/remediate.sh still fixes the blocker afterwards"
claim ci-wait 0
NOW=$(date -u +%FT%TZ)
jq --arg n "$NOW" '.stageStartedAt=$n | .updatedAt=$n | .startedAt=$n' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
"$SFT/bin/claimctl.sh" set-json ENG-1 startInProgress "$(jq -nc --arg s fix --arg w "$HOME/orca/workspaces/test-app/eng-1-work" --arg at "$NOW" --arg by run-ENG-1-1 '{stage:$s,worktree:$w,at:$at,by:$by}')"
"$SFT/bin/claimctl.sh" set-json ENG-1 fixStartPending '{"attemptsDelta":1,"staleReviewPending":false}'
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
reset_env
# recover.sh backgrounds the real bin/merge.sh with nohup; against these minimal forge stubs it would
# otherwise retry real forge calls for a while, holding the claim and pr-5 locks. A trivial stub in
# its place keeps this test about what recover.sh itself does to the mark and the pending field.
cp "$SFT/bin/merge.sh" "$T/merge.sh.real"
printf '#!/bin/bash\nexit 0\n' > "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
# shellcheck disable=SC2034 # REC_OUT is read by the eval'd ok() assertions below
REC_OUT=$(PATH="$T/recstub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" STUB_WORKER_LIST='{"ok":true,"result":{"workers":[],"scope":{"source":"all"},"nextCursor":null}}' GH_TRY_FAST=1 "$SFT/bin/recover.sh" 2>&1)
for _i in $(seq 1 50); do "$SFT/bin/lock.sh" show pr-5 >/dev/null 2>&1 || break; sleep 0.02; done
cp "$T/merge.sh.real" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
ok "ci-wait none: recover.sh clears the mark and the pending field, then reruns the merge queue" "printf '%s\n' \"\$REC_OUT\" | grep -q 'restarted merge for ENG-1 PR 5' && jq -e '.stage==\"ci-wait\" and .attempts==1 and (has(\"startInProgress\")|not) and (has(\"fixStartPending\")|not)' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "ci-wait none: bin/remediate.sh still starts exactly one fix worker for the unresolved thread" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ]"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 (review round 3): a confirmed fix start whose bookkeeping was never applied is applied once remediate.sh next handles the claim, and only once"
claim fix 0
jq '.dispatchId="disp-confirmed-1" | .dispatchStage="fix"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/claimctl.sh" set-json ENG-1 fixStartPending '{"attemptsDelta":1,"staleReviewPending":false}'
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_WORKER_LIVE=1 run)
ok "sweep 1: applies the pending bookkeeping once, before the attempts and review fields are read, and starts no worker" "[ $rc = 0 ] && jq -e '.attempts==1 and .staleReviewPending==false and (has(\"fixStartPending\")|not) and .dispatchId==\"disp-confirmed-1\"' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
ok "sweep 1: the application is logged" "grep -q 'applied the pending fix start bookkeeping for PR 5' '$SFT/logs/factory.jsonl'"
rc=$(STUB_WORKER_LIVE=1 run)
ok "sweep 2: the field is already gone, so it is not applied a second time and attempts is unchanged" "[ $rc = 0 ] && jq -e '.attempts==1 and (has(\"fixStartPending\")|not)' '$F' >/dev/null && ! grep -q 'applied the pending fix start bookkeeping' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 (F7): the backfill applies only once the claim's dispatchId has moved on from fixStartPending.priorDispatchId"
claim fix 0
jq '.dispatchId="disp-new-1" | .dispatchStage="fix"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/claimctl.sh" set-json ENG-1 fixStartPending '{"attemptsDelta":1,"staleReviewPending":false,"priorDispatchId":"disp-old-1"}'
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_WORKER_LIVE=1 run)
ok "a moved-on dispatchId with dispatchStage fix applies the pending bookkeeping" "[ $rc = 0 ] && jq -e '.attempts==1 and .staleReviewPending==false and (has(\"fixStartPending\")|not) and .dispatchId==\"disp-new-1\"' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
ok "the application is logged" "grep -q 'applied the pending fix start bookkeeping for PR 5' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 (F7): the same dispatchId as priorDispatchId means the start never happened, so the field is dropped and nothing is charged"
claim fix 0
jq '.dispatchId="disp-old-1" | .dispatchStage="fix"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/claimctl.sh" set-json ENG-1 fixStartPending '{"attemptsDelta":1,"staleReviewPending":false,"priorDispatchId":"disp-old-1"}'
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_WORKER_LIVE=1 run)
ok "an unmoved dispatchId drops the pending bookkeeping and charges no attempt" "[ $rc = 0 ] && jq -e '.attempts==0 and (has(\"fixStartPending\")|not) and .dispatchId==\"disp-old-1\"' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
ok "the drop is logged, not the apply" "grep -q 'dropped a pending fix start bookkeeping for PR 5 left behind by an attempt that never started a worker' '$SFT/logs/factory.jsonl' && ! grep -q 'applied the pending fix start bookkeeping' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658: a killed fix start with a live worker is adopted on the next sweep"
WT="$HOME/orca/workspaces/test-app/eng-1-work"
rem_row() { # WORKSPACE LIVENESS DISPATCH
  jq -nc --arg w "$1" --arg l "$2" --arg d "$3" '{workspace:$w,liveness:$l,dispatchId:$d,terminalState:"active"}'
}
rem_list() { # ROWS_JSON [SCOPE] [NEXTCURSOR_JSON]
  jq -nc --argjson rows "$1" --arg scope "${2:-all}" --argjson next "${3:-null}" \
    '{ok:true,result:{workers:$rows,scope:{source:$scope},nextCursor:$next}}'
}
rem_sweep1_signal() { # SIGNAL [STAGE] [FACTORY_REASON]
  local sig=$1 stage=${2:-fix} reason=${3:-}
  claim "$stage" 0
  if [ -n "$reason" ]; then
    jq --arg r "$reason" '.factoryReleaseReason=$r' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  fi
  rm -f "$STUB_LINEAR_LABELS_FILE"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
  cp "$SFT/bin/run.sh" "$T/run.sh.real"
  cat > "$SFT/bin/run.sh" <<EOS
#!/bin/bash
. "\$(dirname "\$0")/lib.sh"
W=\$(worktree_of "\$1")
"\$SF/bin/claimctl.sh" set-json "\$1" startInProgress "\$(jq -nc --arg s "\$2" --arg w "\$W" --arg at "\$(date -u +%FT%TZ)" --arg by "run-\$1-\$\$" '{stage:\$s,worktree:\$w,at:\$at,by:\$by}')"
orca orchestration worker-start --worktree "path:\$W" --spec-file /dev/null --for exit --timeout-ms 1800000 --json >/dev/null
kill -$sig \$\$
EOS
  chmod +x "$SFT/bin/run.sh"
  STUB_UNRESOLVED_THREADS=1 run >/dev/null
  cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
}

rem_sweep1_signal TERM fix
ok "adopt setup: sweep 1 keeps the claim at stage fix with mark kept, no dispatch and pr-5 lock released" "jq -e '.stage==\"fix\" and .attempts==0 and .startInProgress.stage==\"fix\" and .startInProgress.worktree==\"$WT\" and (has(\"dispatchId\")|not) and (has(\"releasedAt\")|not)' '$F' >/dev/null && ! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
rc=$(STUB_UNRESOLVED_THREADS=1 ORCA_AGENT_SESSION_ID=bound-chat STUB_WORKER_LIST="$(rem_list "[$(rem_row "repo-id::${WT}" live disp-adopt-1)]")" run)
ok "adopt sweep 2: exits 0, no second worker-start, pr-5 lock not held" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && ! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
ok "adopt sweep 2: records the dispatch at fix, clears the mark, applies the pending bookkeeping as one attempt and logs no worker_start event" "jq -e '.stage==\"fix\" and .dispatchId==\"disp-adopt-1\" and .attempts==1 and .staleReviewPending==false and (has(\"startInProgress\")|not) and (has(\"fixStartPending\")|not)' '$F' >/dev/null && ! grep -q '\"event\":\"worker_start\"' '$SFT/logs/factory.jsonl'"
ok "adopt sweep 2: the adopt line is printed and logged once" "[ \$(grep -c '^skip ENG-1 PR 5: adopted dispatch disp-adopt-1 for stage fix start in progress; no second worker started' '$T/log/out') = 1 ] && [ \$(grep -c 'adopted dispatch disp-adopt-1 for stage fix start in progress at PR 5; no second worker started' '$SFT/logs/factory.jsonl') = 1 ]"
ok "adopt sweep 2: worker-list did not see ORCA_AGENT_SESSION_ID" "grep -qx 'worker-list-env unset' '$STUB_LOG' && ! grep -q 'worker-list-env bound-chat' '$STUB_LOG'"

rem_sweep1_signal TERM fix
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST="$(rem_list '[]')" run)
ok "none sweep 2: exits 0 and starts exactly one fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ]"
ok "none sweep 2: attempts is 1, dispatch is recorded, mark cleared and one worker_start event logged" "jq -e '.stage==\"fix\" and .attempts==1 and .dispatchId==\"disp-1\" and (has(\"startInProgress\")|not)' '$F' >/dev/null && [ \$(grep -c '\"event\":\"worker_start\"' '$SFT/logs/factory.jsonl') = 1 ]"
ok "none sweep 2: the real start holds the pr-5 lock" "[ \"\$('$SFT/bin/lock.sh' show pr-5)\" = fix-ENG-1 ]"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

rem_sweep1_signal KILL fix
cp "$F" "$T/rem-fix-unreadable.before"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST_RAW='not json' run)
ok "unreadable sweep 2: no worker-start, claim unchanged, mark kept, pr-5 lock released" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && cmp -s '$F' '$T/rem-fix-unreadable.before' && jq -e '.stage==\"fix\" and .attempts==0 and .startInProgress.worktree==\"$WT\" and (has(\"dispatchId\")|not)' '$F' >/dev/null && ! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
ok "unreadable sweep 2: no worker_start event and one skip line printed and logged" "! grep -q '\"event\":\"worker_start\"' '$SFT/logs/factory.jsonl' && [ \$(grep -c '^skip ENG-1 PR 5: start in progress and Orca could not be read; starting nothing$' '$T/log/out') = 1 ] && [ \$(grep -c 'start in progress for PR 5 and Orca could not be read; starting nothing' '$SFT/logs/factory.jsonl') = 1 ]"

echo "--- DEV-658 PR 153: the two-row gap through bin/remediate.sh itself"
rem_sweep1_signal TERM fix
jq '.dispatchId="disp-rem-known"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST="$(rem_list "[$(rem_row "repo-id::${WT}" live disp-rem-known), $(rem_row "repo-id::${WT}" live disp-rem-new)]")" run)
ok "remediate.sh: the recorded dispatchId is excluded from the mark's search even though it reads live, the other live row is adopted, no second worker started" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && grep -q 'adopted dispatch disp-rem-new for stage fix start in progress at PR 5; no second worker started' '$SFT/logs/factory.jsonl' && jq -e '.stage==\"fix\" and .dispatchId==\"disp-rem-new\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"

echo "--- DEV-658 (finding 2): a killed fix start with a changes-requested review ends with the same claim, adopted, as a normal start"
rem_sweep1_signal_cr() { # SIGNAL [STAGE]
  local sig=$1 stage=${2:-fix}
  claim "$stage" 0
  rm -f "$STUB_LINEAR_LABELS_FILE"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
  cp "$SFT/bin/run.sh" "$T/run.sh.real"
  cat > "$SFT/bin/run.sh" <<EOS
#!/bin/bash
. "\$(dirname "\$0")/lib.sh"
W=\$(worktree_of "\$1")
"\$SF/bin/claimctl.sh" set-json "\$1" startInProgress "\$(jq -nc --arg s "\$2" --arg w "\$W" --arg at "\$(date -u +%FT%TZ)" --arg by "run-\$1-\$\$" '{stage:\$s,worktree:\$w,at:\$at,by:\$by}')"
orca orchestration worker-start --worktree "path:\$W" --spec-file /dev/null --for exit --timeout-ms 1800000 --json >/dev/null
kill -$sig \$\$
EOS
  chmod +x "$SFT/bin/run.sh"
  STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run >/dev/null
  cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
}

# Baseline: a normal (not killed) fix start for the same review, to compare the adopted paths against.
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "baseline: a normal fix start charges one attempt and records the pending review and head" "[ $rc = 0 ] && jq -e --arg t \"$CR_TOKEN\" '.attempts==1 and .staleReviewPending==false and .pendingChangesRequested==\$t and .pendingChangesRequestedHead==\"aaa111\" and .pendingChangesRequestedPr==\"5\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# Adopted by bin/remediate.sh's own next sweep.
rem_sweep1_signal_cr TERM fix
ok "cr adopt setup: sweep 1 keeps the claim at fix with a fix mark, no dispatch, attempts unchanged" "jq -e '.stage==\"fix\" and .attempts==0 and .startInProgress.stage==\"fix\" and (has(\"dispatchId\")|not)' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot STUB_WORKER_LIST="$(rem_list "[$(rem_row "repo-id::${WT}" live disp-cr-remediate)]")" run)
ok "cr adopted by bin/remediate.sh: ends with the same claim as the normal start, no second worker" "[ $rc = 0 ] && jq -e --arg t \"$CR_TOKEN\" '.stage==\"fix\" and .dispatchId==\"disp-cr-remediate\" and .attempts==1 and .staleReviewPending==false and .pendingChangesRequested==\$t and .pendingChangesRequestedHead==\"aaa111\" and .pendingChangesRequestedPr==\"5\" and (has(\"startInProgress\")|not) and (has(\"fixStartPending\")|not)' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=bbb222 STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "once the pull request head moves the next sweep reconciles the review as handled and starts no second fix worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && jq -e --arg t \"$CR_TOKEN\" '(.handledChangesRequested // \"\") == \$t and (.pendingChangesRequested // null) == null and (.pendingChangesRequestedHead // null) == null and .stage==\"fix\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# The same killed start, this time adopted by the real bin/recover.sh (claim already at stage fix,
# so recover.sh's own merge-stage probe is the one that finds it, not bin/remediate.sh).
rem_sweep1_signal_cr TERM fix
NOW=$(date -u +%FT%TZ)
jq --arg n "$NOW" '.stageStartedAt=$n | .updatedAt=$n | .startedAt=$n' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
# shellcheck disable=SC2034 # REC_OUT is read by the eval'd ok() assertions below
REC_OUT=$(PATH="$T/recstub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" STUB_WORKER_LIST="$(rem_list "[$(rem_row "repo-id::${WT}" live disp-cr-recover)]")" GH_TRY_FAST=1 "$SFT/bin/recover.sh" 2>&1)
ok "cr adopted by bin/recover.sh: adopts under fix and starts no worker" "printf '%s\n' \"\$REC_OUT\" | grep -q 'adopted dispatch disp-cr-recover for stage fix' && ! printf '%s\n' \"\$REC_OUT\" | grep -q '^orca orchestration worker-start '"
ok "cr adopted by bin/recover.sh: ends with the same claim as the normal start" "jq -e --arg t \"$CR_TOKEN\" '.stage==\"fix\" and .dispatchId==\"disp-cr-recover\" and .attempts==1 and .staleReviewPending==false and .pendingChangesRequested==\$t and .pendingChangesRequestedHead==\"aaa111\" and .pendingChangesRequestedPr==\"5\" and (has(\"startInProgress\")|not) and (has(\"fixStartPending\")|not)' '$F' >/dev/null"

echo "--- DEV-658: a mark stage that differs from the claim stage is adopted under the mark's stage"
for mstage in review ci-wait; do
  rem_sweep1_signal TERM "$mstage"
  ok "$mstage mismatch setup: sweep 1 keeps the claim at $mstage with a fix mark, no dispatch" "jq -e --arg s \"$mstage\" '.stage==\$s and .attempts==0 and .startInProgress.stage==\"fix\" and .startInProgress.worktree==\"$WT\" and (has(\"dispatchId\")|not)' '$F' >/dev/null"
  rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST="$(rem_list "[$(rem_row "repo-id::${WT}" live "disp-mismatch-$mstage")]")" run)
  ok "$mstage mismatch live sweep 2: adopts under stage fix, not $mstage, applies the pending bookkeeping as one attempt and starts nothing" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and .dispatchId==\"disp-mismatch-$mstage\" and .attempts==1 and (has(\"startInProgress\")|not) and (has(\"fixStartPending\")|not)' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
  ok "$mstage mismatch live sweep 2: the adopt line names stage fix" "grep -q \"adopted dispatch disp-mismatch-$mstage for stage fix start in progress\" '$T/log/out'"
  "$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

  rem_sweep1_signal TERM "$mstage"
  rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST="$(rem_list '[]')" run)
  ok "$mstage mismatch none sweep 2: starts exactly one fix worker and clears the mark" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1 and .dispatchId==\"disp-1\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"
  "$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
done

echo "--- DEV-658 (F1): a claim at review with a fix mark is probed by the real recover.sh before bin/remediate.sh"
rem_sweep1_signal TERM review
NOW=$(date -u +%FT%TZ)
jq --arg n "$NOW" '.stageStartedAt=$n | .updatedAt=$n | .startedAt=$n' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
reset_env
# shellcheck disable=SC2034 # REC_OUT is read by the eval'd ok() assertions below
REC_OUT=$(PATH="$T/recstub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" STUB_WORKER_LIST="$(rem_list '[]')" GH_TRY_FAST=1 "$SFT/bin/recover.sh" 2>&1)
ok "F1 none: recover.sh starts no worker and hands the claim to bin/remediate.sh at stage fix" "printf '%s\n' \"\$REC_OUT\" | grep -q 'bin/remediate.sh decides the next step' && ! printf '%s\n' \"\$REC_OUT\" | grep -q '^orca orchestration worker-start '"
ok "F1 none: recover.sh moves the claim to stage fix, clears the mark, charges no attempt" "jq -e '.stage==\"fix\" and .attempts==0 and (has(\"startInProgress\")|not)' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST="$(rem_list '[]')" run)
ok "F1 none: bin/remediate.sh then starts exactly one fix worker with the blocker file" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && [ -f '$SFT/tmp/ENG-1-fix.md' ] && grep -q 'blocked by' '$SFT/tmp/ENG-1-fix.md'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

rem_sweep1_signal TERM review
NOW=$(date -u +%FT%TZ)
jq --arg n "$NOW" '.stageStartedAt=$n | .updatedAt=$n | .startedAt=$n' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
reset_env
# shellcheck disable=SC2034 # REC_OUT is read by the eval'd ok() assertions below
REC_OUT=$(PATH="$T/recstub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" STUB_WORKER_LIST="$(rem_list "[$(rem_row "repo-id::${WT}" live disp-f1-live)]")" GH_TRY_FAST=1 "$SFT/bin/recover.sh" 2>&1)
ok "F1 live: recover.sh adopts the dispatch under stage fix and starts no worker" "printf '%s\n' \"\$REC_OUT\" | grep -q 'adopted dispatch disp-f1-live for stage fix' && ! printf '%s\n' \"\$REC_OUT\" | grep -q '^orca orchestration worker-start '"
ok "F1 live: the claim ends at stage fix with the adopted dispatch" "jq -e '.stage==\"fix\" and .dispatchId==\"disp-f1-live\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIVE=1 run)
ok "F1 live: bin/remediate.sh then starts nothing (the worker is already live)" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"

echo "--- DEV-658: a previously released claim is not restored on the adopt and unreadable paths"
rem_sweep1_signal TERM released "stage review made no progress"
ok "released setup: sweep 1 keeps the claim at fix with its release reason and mark, no dispatch" "jq -e '.stage==\"fix\" and .attempts==0 and .factoryReleaseReason==\"stage review made no progress\" and .startInProgress.worktree==\"$WT\" and (has(\"dispatchId\")|not) and (has(\"releasedAt\")|not)' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST="$(rem_list "[$(rem_row "repo-id::${WT}" live disp-adopt-rel)]")" run)
ok "released previous adopt: stays at fix with the adopted dispatch, mark cleared, applies the pending bookkeeping as one attempt, not restored to released, no worker_start" "jq -e '.stage==\"fix\" and .dispatchId==\"disp-adopt-rel\" and .attempts==1 and (has(\"releasedAt\")|not) and (has(\"startInProgress\")|not) and (has(\"fixStartPending\")|not) and (has(\"factoryReleaseReason\")|not)' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && ! grep -q '\"event\":\"worker_start\"' '$SFT/logs/factory.jsonl' && ! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"

rem_sweep1_signal KILL released "stage review made no progress"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST_RAW='not json' run)
ok "released previous unreadable: stays at fix with its release reason and mark, not restored, no worker_start" "jq -e '.stage==\"fix\" and .attempts==0 and .factoryReleaseReason==\"stage review made no progress\" and .startInProgress.worktree==\"$WT\" and (has(\"dispatchId\")|not) and (has(\"releasedAt\")|not)' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && ! grep -q '\"event\":\"worker_start\"' '$SFT/logs/factory.jsonl' && ! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"

echo "--- DEV-658: --dry prints WOULD for live, unreadable and none and writes nothing"
for outcome in live unreadable none; do
  rem_sweep1_signal TERM fix
  cp "$F" "$T/rem-dry-$outcome.before"
  case "$outcome" in
    live)
      STUB_WORKER_LIST="$(rem_list "[$(rem_row "repo-id::${WT}" live disp-rdry)]")"
      expected='WOULD adopt ENG-1 PR 5 at fix: live dispatch disp-rdry found for a start in progress';;
    unreadable)
      STUB_WORKER_LIST_RAW='not json'
      expected='WOULD keep ENG-1 PR 5: start in progress and Orca could not be read';;
    none)
      STUB_WORKER_LIST="$(rem_list '[]')"
      expected='WOULD start a fix worker for ENG-1: PR 5';;
  esac
  if [ "$outcome" = live ]; then
    rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST="$STUB_WORKER_LIST" run_dry)
  elif [ "$outcome" = unreadable ]; then
    rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST_RAW="$STUB_WORKER_LIST_RAW" run_dry)
  else
    rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST="$STUB_WORKER_LIST" run_dry)
  fi
  ok "$outcome --dry: prints the WOULD line, leaves the claim byte-for-byte unchanged and starts nothing" "[ $rc = 0 ] && grep -qF '$expected' '$T/log/out' && cmp -s '$F' '$T/rem-dry-$outcome.before' && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && ! grep -q '\"event\":\"worker_start\"' '$SFT/logs/factory.jsonl'"
done

echo "--- DEV-658 PR 153 (B1): bin/approvals.sh probes the mark before set-stage merge-queue; a live worker survives both sweeps with no second worker started"
claim awaiting-approval 0
jq '.prNumber=5 | .mergeSubject="fix: thing (#5)" | .repo="acme/test-app"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/claimctl.sh" set-json ENG-1 startInProgress "$(jq -nc --arg s fix --arg w "$WT" --arg at "2026-12-25T17:00:00Z" --arg by run-ENG-1-1 '{stage:$s,worktree:$w,at:$at,by:$by}')"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
jq '.merge.allowBotMerge=true' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
reset_env
STUB_PR_STATE=open STUB_WORKER_LIST="$(rem_list "[$(rem_row "repo-id::${WT}" live disp-b1-live)]")" GH_TRY_FAST=1 "$SFT/bin/approvals.sh" > "$T/log/approvals-out" 2>&1; ARC2=$?
ok "B1: approvals.sh probes the mark and leaves the claim untouched while it is live, no worker-start" "[ $ARC2 = 0 ] && grep -q 'start in progress for ENG-1 (live dispatch disp-b1-live for stage fix); not touching the claim' '$T/log/approvals-out' && jq -e '.stage==\"awaiting-approval\" and .startInProgress.stage==\"fix\" and (has(\"dispatchId\")|not)' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_WORKER_LIST="$(rem_list "[$(rem_row "repo-id::${WT}" live disp-b1-live)]")" run)
ok "B1: remediate.sh then adopts the same live worker under stage fix instead of starting a second one, no worker-start" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and .dispatchId==\"disp-b1-live\" and (has(\"startInProgress\")|not)' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
jq '.merge.allowBotMerge=false' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1


echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
