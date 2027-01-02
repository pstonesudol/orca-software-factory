#!/bin/bash
# run.sh ISSUE STAGE MODEL [extra-file]   start one stage worker in the issue's existing worktree and record dispatch and stage start time
# A model id written as claude/<model> starts the worker in Claude Code (--agent claude --model <model>, prefix stripped);
# every other id starts it through OpenCode (--agent opencode --model <id>).
# When MODEL is the first entry of the policy list for this stage's role, a clear start error tries the remaining entries
# in order, logging one line per failed model. Any other explicit model is tried once.
# A clear start error is a failed Orca receipt or a parseable worker-start response on stdout with .ok == false and
# an error code or message, even when the CLI exits nonzero; stdout and stderr are kept separate and only stdout is
# parsed. A receipt's .result.state is read first: state failed is a clear error unless lastError reports a timeout;
# ready and starting are a live worker. If the result is unknown (outcome_unknown, a timeout, an ambiguous nonzero
# exit with no readable result, unreadable, empty, non-JSON, runtime_unavailable, or a signal), it is logged, any
# dispatch id it carries is recorded so liveness can see a possible live worker, and no other model is started; any
# recovery guidance or residual resources Orca reports are logged too.
# The per-ticket claim lock is held across worker-start on purpose: that is what makes two concurrent run.sh calls
# for one ticket start exactly one worker. This is safe because worker-start does not block until the worker exits:
# it returns exit 0 as soon as the worker is "ready" (the dispatch is observed) while the worker keeps running in
# the background. --timeout-ms 1800000 is only the maximum wait for that "ready" state, not the worker's task time,
# and the --for flag is a message-id link that does not change the return timing.
# Before writing its own startInProgress mark, run.sh probes for one this claim may already carry (left by a run.sh
# that was killed before it recorded a dispatch): a live worker found for it is adopted (recorded on the claim) and
# exit 5 is returned without starting anything, the same as an unreadable probe; only a mark-free claim goes on. A
# failed mark write also starts nothing and exits 1, so a start is never attempted with no mark to show for it.
# Exit 0 worker started; exit 5 the per-ticket claim lock is busy, a start-in-progress mark already names a
# live or unreadable worker, or a review PR's draft status could not be read (no worker was started, retry next sweep);
# exit 6 for stage fix or review when the claim's reviewRounds.stop is true (review round limit reached, no worker
# was started, owner question at tmp/<KEY>-review-rounds-question.md), or when a direct eligible extra review
# round has used up limits.autoExtraReviewRounds (the same stop is recorded and question written, no worker started);
# exit 7 the worker start result is unknown and a worker may be running (no other model was started; any recorded
# dispatch is kept at the stage so it counts as an active claim); an exit of 128 or higher (killed by a signal) is
# read by its callers as the same unknown start result, because run.sh died before it could report or record
# anything; exit 8 the root-cause step was started (no fix worker started, no fix round charged); exit 9 the root-cause
# step ended twice without a written note (no fix worker started; bin/remediate.sh asks the owner); exit 10 the plan size
# check handled the ticket and started no worker (the plan went back to the architect, the ticket was held with
# needs-human, or a split proposal was posted); other nonzero = clear failure (no worker was started, retry next sweep).
. "$(dirname "$0")/lib.sh"
K=$1; S=$2; M=$3; X=$4
# record_start_failure RC: when a scripted sweep sets FACTORY_START_FAILURES, append one line for a
# failed worker start. Busy, review-limit, unknown, root-cause, owner-ask, plan-size and signal exits are
# not failed starts; a write error must never change the exit code or the lock release.
record_start_failure() {
  local rc=${1:-0} line reason target
  [ -n "${FACTORY_START_FAILURES:-}" ] || return 0
  case "$rc" in ''|*[!0-9]*) return 0;; esac
  case "$rc" in 0|5|6|7|8|9|10) return 0;; esac
  [ "$rc" -lt 128 ] || return 0
  target="$FACTORY_START_FAILURES"
  line="${K} ${START_STAGE:-$S}: worker did not start (run.sh exit $rc)"
  reason="${REASON:-}"
  if [ -n "$reason" ]; then
    reason=$(printf '%s' "$reason" | tr '\n\r' '  ')
    line="$line: $reason"
  fi
  printf '%s\n' "$line" >> "$target" 2>/dev/null || true
  return 0
}
HANDOVER_OWNER="${RUN_SH_LOCK_OWNER:-}"
if [ -n "$HANDOVER_OWNER" ]; then
  LOCK_PATH=$(lock_dir "claim-$PROJECT_SLUG-$K")
  if [ ! -d "$LOCK_PATH" ] || [ "$(jq -r .owner "$LOCK_PATH/owner.json" 2>/dev/null)" != "$HANDOVER_OWNER" ]; then
    echo "claim busy: $K"; log "$K" "$S" "claim busy"; exit 5
  fi
else
  "$SF/bin/claimctl.sh" lock "$K"; rc=$?
  if [ $rc -ne 0 ]; then
    if [ $rc -ne 1 ]; then record_start_failure "$rc"; exit $rc; fi
    echo "claim busy: $K"; log "$K" "$S" "claim busy"; exit 5
  fi
fi
trap 'record_start_failure "$?"; "$SF/bin/claimctl.sh" unlock "$K"' EXIT
START_LOCK_NAME="start-${PROJECT_SLUG}-${K}"
START_LOCK_OWNER="run-${K}-$$"
START_OK=0; START_TRIES=0
while [ "$START_TRIES" -lt 20 ]; do
  if "$SF/bin/lock.sh" acquire "$START_LOCK_NAME" "$START_LOCK_OWNER" 90; then START_OK=1; break; fi
  if "$SF/bin/lock.sh" show install >/dev/null 2>&1; then
    sleep 0.1 2>/dev/null || sleep 1
    START_TRIES=$((START_TRIES+1))
    continue
  fi
  break
done
if [ "$START_OK" != 1 ]; then
  echo "claim busy: $K"
  log "$K" "$S" "claim busy: install is running or another worker start is in progress"
  exit 5
fi
cleanup_start() {
  local rc=$?
  record_start_failure "$rc"
  "$SF/bin/lock.sh" release "$START_LOCK_NAME" "$START_LOCK_OWNER" >/dev/null 2>&1 || true
  "$SF/bin/claimctl.sh" unlock "$K"
}
trap cleanup_start EXIT
if { [ "$S" = fix ] || [ "$S" = review ]; } && jq -e '.reviewRounds.stop == true' "$(claim_dir "$K")/state.json" >/dev/null 2>&1; then
  # A stop is an owner decision: park the claim so watchdog and recover skip it until findings.sh resume.
  if ! jq -e '.onHold == true' "$(claim_dir "$K")/state.json" >/dev/null 2>&1; then
    "$SF/bin/claimctl.sh" set-field "$K" onHold true
  fi
  QF="$TMP/$K-review-rounds-question.md"
  RS_FILE="$(claim_dir "$K")/state.json"
  if early_owner_choice_stop "$RS_FILE"; then
    RS_LINE="STOP: $K stopped for an owner decision, no $S worker started (question: $QF)"
  else
    RS_LINE="STOP: $K is at the review round limit, no $S worker started (question: $QF)"
  fi
  echo "$RS_LINE"
  log "$K" "$S" "$RS_LINE"
  exit 6
fi
append_docker_note() { # SPEC_FILE STAGE_NAME
  local spec=$1 logstage=$2 st
  st=$("$SF/bin/docker-ok.sh" 2>/dev/null) || true
  case $st in
    hung|down|missing)
      printf '%s\n' "Docker is not usable on this machine right now (the daemon is missing, stopped or hung), so do not run any docker command: it can hang and burn the whole stage. Use the local shellcheck and actionlint binaries instead, and note the docker-based checks as not run in your report." >> "$spec"
      log "$K" "$logstage" "docker not usable, spec says skip docker";;
    usable) ;;
    "")
      log "$K" "$logstage" "docker-ok probe failed or is missing, docker not checked";;
    *)
      log "$K" "$logstage" "docker-ok probe returned unexpected status: $st";;
  esac
}
if [ "$S" = review ] && draft_during_qa; then
  REVIEW_PR=$(fix_pr_number "$K" "$(claim_dir "$K")/state.json" 2>/dev/null || true)
  if [[ "$REVIEW_PR" =~ ^[0-9]+$ ]]; then
    is_draft "$REPO_GH" "$REVIEW_PR"; DRAFT_RC=$?
    case "$DRAFT_RC" in
      0)
        echo "refusing to start a review worker for $K: PR $REVIEW_PR is still a draft; mark it ready first"
        log "$K" review "refused: PR $REVIEW_PR is still a draft"
        exit 2;;
      2)
        echo "cannot tell whether PR $REVIEW_PR is a draft for $K; not starting a review worker, retry next sweep"
        log "$K" review "could not read whether PR $REVIEW_PR is a draft; not starting a review worker"
        exit 5;;
    esac
  fi
fi
W=$(worktree_of "$K"); [ -n "$W" ] || { echo "no worktree for $K" >&2; exit 1; }
F=""
if [ "$S" != fix ]; then
  F=$("$SF/bin/stage.sh" "$K" "$S" "$X") || exit 1
fi
if [ "$S" = qa ]; then
  append_docker_note "$F" "$S"
fi
RP_CLEARED=0
# Probe for a mark this same claim may already carry, before writing a fresh one: a manual or
# Factory Lead retry run right after a killed run.sh, before the next sweep resolves it, must not
# start a second worker. A live worker is adopted (recorded on the claim) and nothing is started;
# an unreadable probe starts nothing either. Both return exit 5, which every caller already treats
# as "nothing started, claim stays, retry next sweep". Only a mark-free claim goes on to start one.
start_mark_probe "$K"
case "$SF_START_PROBE" in
  live)
    echo "claim busy: $K (dispatch $SF_START_PROBE_DISPATCH already running for stage $SF_START_PROBE_STAGE)"
    log "$K" "$S" "claim busy: dispatch $SF_START_PROBE_DISPATCH already running for stage $SF_START_PROBE_STAGE start in progress, recorded on the claim"
    ADOPT_RELEASE_REASON=$(jq -r '.factoryReleaseReason // empty' "$(claim_dir "$K")/state.json" 2>/dev/null) || ADOPT_RELEASE_REASON=""
    apply_fix_start_update "$K" "$SF_START_PROBE_STAGE" "$SF_START_PROBE_DISPATCH"
    "$SF/bin/claimctl.sh" set-stage "$K" "$SF_START_PROBE_STAGE" "$SF_START_PROBE_DISPATCH" >/dev/null 2>&1 || true
    if [ "$SF_START_PROBE_STAGE" = root-cause ] && [ -n "$ADOPT_RELEASE_REASON" ]; then
      "$SF/bin/claimctl.sh" set-field "$K" factoryReleaseReason "$ADOPT_RELEASE_REASON" >/dev/null 2>&1 || true
    fi
    exit 5;;
  unreadable)
    echo "claim busy: $K (a start is already in progress and Orca could not be read)"
    log "$K" "$S" "claim busy: a start is already in progress and Orca could not be read"
    exit 5;;
esac
# Plan size gate for spec and dev. A claim whose developer already ran is not checked again. On a valid
# split at dev the proposal is posted and no worker starts. A malformed or missing Size section goes back
# to the architect once, then holds with needs-human.
if [ "$S" = spec ] || [ "$S" = dev ]; then
  PLAN_CLAIM_F="$(claim_dir "$K")/state.json"
  if ! plan_dev_started "$PLAN_CLAIM_F"; then
    PLAN_OUT=$("$SF/bin/plan-size.sh" "$K"); PLAN_RC=$?
    if [ "$PLAN_RC" = 4 ]; then
      PLAN_PROBLEMS=$(printf '%s' "$PLAN_OUT" | jq -r '(.problems // []) | join("; ")' 2>/dev/null) || PLAN_PROBLEMS=""
      [ -n "$PLAN_PROBLEMS" ] || PLAN_PROBLEMS="plan Size section is missing or malformed"
      if jq -e 'has("planSentBack") and .planSentBack != null' "$PLAN_CLAIM_F" >/dev/null 2>&1; then
        PLAN_BODY="$TMP/$K-plan-hold.md"
        {
          echo "The plan Size check failed again after one send-back to the architect: $PLAN_PROBLEMS"
          echo
          echo "Add a valid ## Size section with Estimated changed lines, Decision and Reason, plus a ### Proposed split list when the decision is split, then remove needs-human."
          echo
          echo "Authored by AI"
        } > "$PLAN_BODY" || { echo "$K: could not write the plan hold comment" >&2; exit 1; }
        if ! plan_hold "$K" "$PLAN_BODY" "plan Size section failed again after one send-back: $PLAN_PROBLEMS"; then exit 1; fi
        echo "plan size check: $K held with needs-human ($PLAN_PROBLEMS)"
        exit 10
      else
        PLAN_SENT=$(jq -nc --arg r "$PLAN_PROBLEMS" --arg at "$(date -u +%FT%TZ)" '{by:"plan-size",reason:$r,at:$at}')
        if ! "$SF/bin/claimctl.sh" set-json "$K" planSentBack "$PLAN_SENT"; then exit 1; fi
        if ! "$SF/bin/claimctl.sh" set-stage "$K" architect; then exit 1; fi
        log "$K" "$S" "plan size check sent the plan back to the architect: $PLAN_PROBLEMS"
        echo "plan size check: $K sent back to the architect ($PLAN_PROBLEMS)"
        exit 10
      fi
    fi
    if [ "$PLAN_RC" != 0 ] && [ "$PLAN_RC" != 3 ]; then
      echo "$K: plan-size.sh exited $PLAN_RC" >&2
      log "$K" "$S" "plan size check failed: plan-size.sh exited $PLAN_RC"
      exit 1
    fi
    if [ "$PLAN_RC" = 3 ] && [ "$S" = spec ]; then
      : # The spec-validator judges the proposed split.
    elif [ "$PLAN_RC" = 3 ] && [ "$S" = dev ]; then
      PLAN_SIZE_JSON=$(printf '%s' "$PLAN_OUT" | jq -c '{estimate,limit,decision,reason}' 2>/dev/null) || PLAN_SIZE_JSON=""
      [ -n "$PLAN_SIZE_JSON" ] || { echo "$K: plan-size.sh returned unreadable JSON" >&2; exit 1; }
      if ! "$SF/bin/claimctl.sh" set-json "$K" planSize "$PLAN_SIZE_JSON"; then exit 1; fi
      log "$K" "$S" "plan size: estimate $(printf '%s' "$PLAN_SIZE_JSON" | jq -r '.estimate') limit $(printf '%s' "$PLAN_SIZE_JSON" | jq -r '.limit') decision split" "$(jq -nc --argjson ps "$PLAN_SIZE_JSON" '{event:"plan_size"} + $ps')"
      if ! PLAN_SPLIT_CLAIM_LOCK_HELD=1 "$SF/bin/plan-split-post.sh" "$K"; then exit 1; fi
      echo "plan size check: split proposed for $K, no developer started"
      exit 10
    elif [ "$S" = dev ]; then
      PLAN_SIZE_JSON=$(printf '%s' "$PLAN_OUT" | jq -c '{estimate,limit,decision,reason}' 2>/dev/null) || PLAN_SIZE_JSON=""
      [ -n "$PLAN_SIZE_JSON" ] || { echo "$K: plan-size.sh returned unreadable JSON" >&2; exit 1; }
      if ! "$SF/bin/claimctl.sh" set-json "$K" planSize "$PLAN_SIZE_JSON"; then exit 1; fi
      log "$K" "$S" "plan size: estimate $(printf '%s' "$PLAN_SIZE_JSON" | jq -r '.estimate') limit $(printf '%s' "$PLAN_SIZE_JSON" | jq -r '.limit') decision $(printf '%s' "$PLAN_SIZE_JSON" | jq -r '.decision')" "$(jq -nc --argjson ps "$PLAN_SIZE_JSON" '{event:"plan_size"} + $ps')"
    fi
  fi
fi
# Record that a worker start is under way before any candidate can start a worker. Both the
# per-ticket claim lock and the start-<slug>-<KEY> lock are held, and one mark covers every
# candidate because they all use the same worktree. An unknown result with no dispatch id
# keeps this mark for a later sweep to resolve against Orca; set-stage and release drop it.
# A new fix start clears the record of an earlier fix round's kind before this start, so a
# finished fix never reads a kind left from an earlier start and a fix started by hand without
# bin/remediate.sh's pending bookkeeping counts as a real-problem round; the confirmed or adopted
# start writes this start's own record through apply_fix_start_update or the journal file.
# Fold journaled post-start updates under the claim lock before judging an extra review round or
# reading the fix round record, so a journaled fixStartPending null is seen here instead of making
# this start skip its charge, and a clash record journaled while another process held the lock
# cannot be restored by a later fold after this fix start has already cleared it.
if [ "$S" = fix ]; then
  FOLD_F="$(claim_dir "$K")/state.json"
  if [ -f "$FOLD_F" ]; then
    if ! fold_pending_updates "$(dirname "$FOLD_F")/pending-updates" "$FOLD_F"; then
      echo "could not reconcile journaled claim updates for $K, starting no worker" >&2
      log "$K" fix "could not reconcile journaled claim updates, starting no worker"
      exit 1
    fi
  fi
fi
# Judge whether a direct bin/run.sh fix start is an eligible extra review round before touching
# the claim, using the same shared eligibility test as bin/remediate.sh; a claim already carrying
# bin/remediate.sh's pending bookkeeping is charged by that pending record instead.
RUN_DIRECT_FIX_KIND=real
RUN_DIRECT_FIX_COUNT_ROUND=0
RUN_DIRECT_FIX_PRIOR=""
if [ "$S" = fix ]; then
  J_F="$(claim_dir "$K")/state.json"
  if [ -f "$J_F" ] && ! jq -e '(.fixStartPending | type) == "object"' "$J_F" >/dev/null 2>&1; then
    J_AUTO=$(max_auto_extra_review_rounds 2>/dev/null) || J_AUTO=0
    [[ "$J_AUTO" =~ ^[0-9]+$ ]] || J_AUTO=0
    if [ "$J_AUTO" -gt 0 ]; then
      J_PR=$(fix_pr_number "$K" "$J_F")
      if [[ "$J_PR" =~ ^[0-9]+$ ]]; then
        if review_extra_round_eligible "$J_F" "$J_PR"; then
          if ! round_budget_ok "$J_F" review 0; then
            # limits.autoExtraReviewRounds is used up: record the same stop and owner question as
            # the other review round stops before any claim write or worker start, then exit 6.
            if ! "$SF/bin/findings.sh" stop "$K" "$J_PR" budget "$ROUND_USED"; then
              echo "could not record the review stop for $K, starting no worker" >&2
              log "$K" fix "could not record the review stop, starting no worker"
              exit 1
            fi
            exit 6
          fi
          RUN_DIRECT_FIX_KIND=review
          RUN_DIRECT_FIX_COUNT_ROUND=1
          RUN_DIRECT_FIX_PRIOR=$(jq -r '.dispatchId // empty' "$J_F" 2>/dev/null) || RUN_DIRECT_FIX_PRIOR=""
        elif review_extra_round_record_ok "$J_F" "$J_PR"; then
          # The review record is past its limit, but another blocker (a failing or unreadable
          # check, a conflict, a stale review or approval, an open thread) makes this a normal
          # real-problem round, matching bin/remediate.sh.
          RUN_DIRECT_FIX_COUNT_ROUND=1
          RUN_DIRECT_FIX_PRIOR=$(jq -r '.dispatchId // empty' "$J_F" 2>/dev/null) || RUN_DIRECT_FIX_PRIOR=""
        fi
      fi
    fi
  fi
fi
# For a fix started by hand, the same write keeps clashCountedHead only when the pull request's
# current head is exactly that recorded head; when the head differs or cannot be read it removes
# the proof so the round is real. A start by bin/remediate.sh keeps its own rule (its pending
# bookkeeping removes the proof for a real round and keeps it for a clash round). A proven failed
# start restores the proof to what it was before the write; an unknown start result keeps the
# removed proof removed because a worker may be running.
FIX_PROOF_CHANGED=0; FIX_PROOF_HAD=0; FIX_PROOF_JSON=null; CLR_F=""
restore_fix_proof() {
  [ "${FIX_PROOF_CHANGED:-0}" = 1 ] || return 0
  [ -n "${CLR_F:-}" ] && [ -f "$CLR_F" ] || return 0
  if [ "$FIX_PROOF_HAD" = 1 ]; then
    jq --argjson v "$FIX_PROOF_JSON" '.clashCountedHead=$v' "$CLR_F" > "$CLR_F.tmp.$$" && mv "$CLR_F.tmp.$$" "$CLR_F" || true
  else
    jq 'del(.clashCountedHead)' "$CLR_F" > "$CLR_F.tmp.$$" && mv "$CLR_F.tmp.$$" "$CLR_F" || true
  fi
  FIX_PROOF_CHANGED=0
}
START_STAGE=$S
START_MODEL=$M
START_CAUSE=""
START_PR=""
START_HEAD=""
if [ "$S" = fix ]; then
  F_STATE="$(claim_dir "$K")/state.json"
  FIX_PR=$(fix_pr_number "$K" "$F_STATE" 2>/dev/null || true)
  START_PR=$FIX_PR
  SNAP_FILE="$TMP/$K-start-snapshot.$$.json"
  if [ -n "$START_PR" ]; then
    ( fix_open_snapshot "$K" "$START_PR" ) > "$SNAP_FILE" 2>/dev/null || true
  fi
  if [ ! -s "$SNAP_FILE" ]; then
    jq -n '{pr:null, findings:[], threads:null, change_requests:null, change_requests_blocked_by:null, mergeable:null, conflict:null, failed_checks:null, running_checks:null, head:null, unreadable:["pull_request"]}' > "$SNAP_FILE" 2>/dev/null || true
  fi
  START_CAUSE=$(fix_round_cause "$F_STATE" "$START_PR" "$SNAP_FILE")
  START_HEAD=$(jq -r 'if (.head|type)=="string" then .head else empty end' "$SNAP_FILE" 2>/dev/null || true)
  rm -f "$SNAP_FILE"
  ROOT_STATE=$(root_cause_state "$F_STATE" "$START_PR" "$START_CAUSE")
  case "$ROOT_STATE" in
    busy)
      echo "claim busy: $K (the root-cause step is still running or its status could not be read)"
      log "$K" fix "claim busy: the root-cause step for PR ${START_PR:-none} is still running or could not be read"
      exit 5;;
    failed)
      echo "root-cause step failed for $K: it ended twice without a written note; no fix worker started"
      log "$K" fix "root-cause step failed for PR ${START_PR:-none}: it ended twice without a written note; no fix worker started"
      exit 9;;
    due)
      START_STAGE=root-cause
      clear_fix_start_update "$K"
      rm -f "$TMP/$K-root-cause.md" "$(claim_dir "$K")/root-cause.md"
      START_MODEL=$(policy '.models.escalation[0] // empty' 2>/dev/null) || START_MODEL=""
      if [ -z "$START_MODEL" ]; then
        echo "no models.escalation entry to start the root-cause step for $K" >&2
        log "$K" fix "no models.escalation entry to start the root-cause step; starting no worker"
        exit 1
      fi
      F=$("$SF/bin/stage.sh" "$K" root-cause "$X") || exit 1
      ;;
    ready)
      START_STAGE=fix
      ACC_NOTE="$(claim_dir "$K")/root-cause.md"
      CAND_NOTE="$TMP/$K-root-cause.md"
      if root_cause_note_valid "$CAND_NOTE"; then
        if ! { cp "$CAND_NOTE" "$ACC_NOTE.tmp.$$" && mv "$ACC_NOTE.tmp.$$" "$ACC_NOTE"; }; then
          rm -f "$ACC_NOTE.tmp.$$"
          echo "could not accept the root-cause note for $K" >&2
          log "$K" fix "could not copy the root-cause note into the claim directory, starting no worker"
          exit 1
        fi
      fi
      F=$("$SF/bin/stage.sh" "$K" fix "$X") || exit 1
      append_docker_note "$F" fix
      ;;
    *)
      START_STAGE=fix
      F=$("$SF/bin/stage.sh" "$K" fix "$X") || exit 1
      append_docker_note "$F" fix
      ;;
  esac
fi
if [ "$START_STAGE" = fix ]; then
  CLR_F="$(claim_dir "$K")/state.json"
  if [ -f "$CLR_F" ]; then
    if jq -e 'has("clashCountedHead")' "$CLR_F" >/dev/null 2>&1; then
      FIX_PROOF_HAD=1
      FIX_PROOF_JSON=$(jq -c '.clashCountedHead' "$CLR_F" 2>/dev/null) || FIX_PROOF_JSON=null
    fi
    HAND_FIX=1
    if jq -e '(.fixStartPending | type) == "object"' "$CLR_F" >/dev/null 2>&1; then HAND_FIX=0; fi
    NEED_CLEAR=0
    if jq -e 'has("lastFixRoundKind") or has("lastFixRoundDispatch")' "$CLR_F" >/dev/null 2>&1; then NEED_CLEAR=1; fi
    REMOVE_PROOF=0
    if [ "$HAND_FIX" = 1 ] && [ "$FIX_PROOF_HAD" = 1 ]; then
      COUNTED_HEAD=$(jq -r 'if (.clashCountedHead | type) == "string" then .clashCountedHead else "" end' "$CLR_F" 2>/dev/null) || COUNTED_HEAD=""
      PR_NUM=$(jq -r '.prNumber // empty' "$CLR_F" 2>/dev/null) || PR_NUM=""
      if ! [[ "$PR_NUM" =~ ^[0-9]+$ ]]; then
        PR_NUM=$(jq -r '.reviewRounds.pr // empty' "$CLR_F" 2>/dev/null) || PR_NUM=""
      fi
      if ! [[ "$PR_NUM" =~ ^[0-9]+$ ]]; then
        PR_LIST=$(retry cr_list "$REPO_GH" number,state --head "factory/$K" --state open 2>/dev/null) || PR_LIST=""
        PR_NUM=$(printf '%s' "$PR_LIST" | jq -r 'if type=="array" then (.[0].number // empty) else empty end' 2>/dev/null) || PR_NUM=""
      fi
      CUR_PR_HEAD=""
      if [[ "$PR_NUM" =~ ^[0-9]+$ ]]; then
        CUR_PR_HEAD=$(retry cr_view "$REPO_GH" "$PR_NUM" headSha 2>/dev/null | jq -r '.headSha // empty' 2>/dev/null) || CUR_PR_HEAD=""
      fi
      if [ -z "$COUNTED_HEAD" ] || [ -z "$CUR_PR_HEAD" ] || [ "$CUR_PR_HEAD" != "$COUNTED_HEAD" ]; then REMOVE_PROOF=1; fi
    fi
    if [ "$NEED_CLEAR" = 1 ] || [ "$REMOVE_PROOF" = 1 ]; then
      if [ "$REMOVE_PROOF" = 1 ]; then
        jq 'del(.lastFixRoundKind, .lastFixRoundDispatch, .clashCountedHead)' "$CLR_F" > "$CLR_F.tmp.$$" && mv "$CLR_F.tmp.$$" "$CLR_F"
        FIX_PROOF_CHANGED=1
      else
        jq 'del(.lastFixRoundKind, .lastFixRoundDispatch)' "$CLR_F" > "$CLR_F.tmp.$$" && mv "$CLR_F.tmp.$$" "$CLR_F"
      fi
    fi
  fi
elif [ "$START_STAGE" = root-cause ]; then
  # A root-cause start is a new start after the earlier fix round and charges no round of its
  # own, so clear that earlier round's kind record the same way a fix start does: a leftover
  # clash or review record must never stand for this step in a later merge or remediation.
  CLR_F="$(claim_dir "$K")/state.json"
  if [ -f "$CLR_F" ] && jq -e 'has("lastFixRoundKind") or has("lastFixRoundDispatch")' "$CLR_F" >/dev/null 2>&1; then
    jq 'del(.lastFixRoundKind, .lastFixRoundDispatch)' "$CLR_F" > "$CLR_F.tmp.$$" && mv "$CLR_F.tmp.$$" "$CLR_F"
  fi
fi
START_MARK_JSON=$(jq -nc --arg s "$START_STAGE" --arg w "$W" --arg at "$(date -u +%FT%TZ)" --arg by "run-${K}-$$" --arg pr "$START_PR" --arg cause "$START_CAUSE" --arg head "$START_HEAD" '
  {stage:$s,worktree:$w,at:$at,by:$by}
  + (if $s == "fix" or $s == "root-cause" then
       {cause:$cause, head:$head} + (if ($pr|test("^[0-9]+$")) then {pr:($pr|tonumber)} else {pr:null} end)
     else {} end)')
if ! "$SF/bin/claimctl.sh" set-json "$K" startInProgress "$START_MARK_JSON"; then
  restore_fix_proof
  echo "could not record a start mark for $K, starting no worker" >&2
  log "$K" "$START_STAGE" "could not record a start mark, starting no worker"
  exit 1
fi
# For a counted direct round (an eligible extra review round, or a normal real-problem round
# whose review record is past its limit with another blocker) write the same pending fix start
# record bin/remediate.sh writes, before the worker starts: a confirmed start applies it once,
# an unknown start (with or without a dispatch id, or run.sh killed before it records one)
# leaves it for the later adoption to apply once, and a proven failed start clears it and
# charges nothing.
RUN_DIRECT_FIX_PENDING=0
if [ "$START_STAGE" = fix ] && [ "$RUN_DIRECT_FIX_COUNT_ROUND" = 1 ]; then
  RUN_DIRECT_FIX_PENDING_JSON=$(jq -nc --arg k "$RUN_DIRECT_FIX_KIND" --arg pd "$RUN_DIRECT_FIX_PRIOR" '{roundKind:$k, attemptsDelta:1, priorDispatchId:$pd, staleReviewPending:false}')
  if ! "$SF/bin/claimctl.sh" set-json "$K" fixStartPending "$RUN_DIRECT_FIX_PENDING_JSON"; then
    restore_fix_proof
    echo "could not record the fix start bookkeeping for $K, starting no worker" >&2
    log "$K" fix "could not record the fix start bookkeeping, starting no worker"
    "$SF/bin/claimctl.sh" set-field "$K" startInProgress null
    exit 1
  fi
  RUN_DIRECT_FIX_PENDING=1
fi
clear_direct_fix_pending() {
  [ "$RUN_DIRECT_FIX_PENDING" = 1 ] || return 0
  clear_fix_start_update "$K"
  RUN_DIRECT_FIX_PENDING=0
}
# A new review worker is a fresh review of the current head even when that head was already
# reviewed (for example after a fix round that changed no code), so clear the posted-review
# marker the bot start route also clears. Cleared only here, after the mark probe and the mark
# write have both gone through: every earlier exit above (a live or unreadable mark, or a failed
# mark write) starts no worker and must leave these two fields exactly as it found them, which
# moving the clear past them guarantees instead of relying on each one to restore it. Restore it
# if the worker fails to start, on every exit between here and a confirmed start.
CS="$(claim_dir "$K")/state.json"
if [ "$S" = review ] && [ -f "$CS" ] && [ -n "$(jq -r '.reviewPostedHead // empty' "$CS" 2>/dev/null)" ]; then
  PRIOR_RP=$(jq -c '{reviewPostedHead, reviewPostedAt} | with_entries(select(.value != null))' "$CS")
  jq 'del(.reviewPostedHead, .reviewPostedAt)' "$CS" > "$CS.tmp.$$" && mv "$CS.tmp.$$" "$CS" && RP_CLEARED=1
  log "$K" review "new review worker started: cleared reviewPostedHead so the head is reviewed again"
fi
CANDIDATES=()
while IFS= read -r CAND; do
  [ -n "$CAND" ] && CANDIDATES[${#CANDIDATES[@]}]="$CAND"
done < <(model_candidates "$(stage_role "$START_STAGE")" "$START_MODEL")
STARTED=0
for CAND in "${CANDIDATES[@]}"; do
  AGENT_ARGS=()
  while IFS= read -r ARG; do
    AGENT_ARGS[${#AGENT_ARGS[@]}]="$ARG"
  done < <(worker_agent_args "$CAND")
  ERR=$(mktemp "$TMP/worker-start-err.XXXXXX") || { restore_fix_proof; clear_direct_fix_pending; [ "$RP_CLEARED" = 1 ] && { jq --argjson p "$PRIOR_RP" '. + $p' "$CS" > "$CS.tmp.$$" && mv "$CS.tmp.$$" "$CS"; }; exit 1; }
  FROM_ARGS=()
  START_CMD=(orca)
  if [ "${FACTORY_SCRIPT_START:-}" = 1 ] && [ -n "${ORCA_TERMINAL_HANDLE:-}" ]; then
    FROM_ARGS=(--from "$ORCA_TERMINAL_HANDLE")
    START_CMD=(env -u ORCA_AGENT_SESSION_ID orca)
  fi
  OUT=$("${START_CMD[@]}" orchestration worker-start --worktree "path:$W" "${AGENT_ARGS[@]}" "${FROM_ARGS[@]}" --spec-file "$F" --for exit --timeout-ms 1800000 --json 2>"$ERR"); RC=$?
  STDERR=$(cat "$ERR" 2>/dev/null); rm -f "$ERR"
  D=$(start_dispatch_id "$OUT")
  KIND=$(worker_start_kind "$OUT" "$RC")
  if [ "$KIND" = started ]; then M=$CAND; STARTED=1; break; fi
  if [ -n "$OUT" ]; then printf '%s\n' "$OUT" | jq -r '.error.message // .result.lastError // .' 2>/dev/null | head -3; fi
  if [ -n "$STDERR" ]; then printf '%s\n' "$STDERR" | head -3 >&2; fi
  REASON=$(start_error_reason "$OUT" "$STDERR")
  NOTE=$(start_outcome_note "$OUT")
  if [ "$KIND" = unknown ]; then
    # A new review whose start outcome is unknown may already have a reviewer running: clear any earlier
    # approval here too, before exit 7, so recovery never trusts it as finished. A definite failure to
    # start leaves the earlier approval intact because no new reviewer is running.
    [ "$S" = "review" ] && "$SF/bin/claimctl.sh" set-field "$K" reviewApproved false
    EXTRA=""
    if [ -n "$D" ]; then
      REL_REASON=$(jq -r '.factoryReleaseReason // empty' "$(claim_dir "$K")/state.json" 2>/dev/null) || REL_REASON=""
      if [ "$START_STAGE" = fix ] || [ "$START_STAGE" = root-cause ]; then
        record_round_start "$K" "$START_STAGE" "$D" || true
      fi
      "$SF/bin/claimctl.sh" set-stage "$K" "$START_STAGE" "$D"
      if [ -n "$REL_REASON" ]; then "$SF/bin/claimctl.sh" set-field "$K" factoryReleaseReason "$REL_REASON"; fi
      EXTRA="dispatch $D recorded on the claim"
    fi
    [ -n "$NOTE" ] && EXTRA="${EXTRA:+$EXTRA; }$NOTE"
    log "$K" "$START_STAGE" "worker start result unknown for model $CAND: $REASON${EXTRA:+; $EXTRA}; starting no other model"
    if [ "$RP_CLEARED" = 1 ]; then
      jq --argjson p "$PRIOR_RP" '. + $p' "$CS" > "$CS.tmp.$$" && mv "$CS.tmp.$$" "$CS"
    fi
    exit 7
  fi
  log "$K" "$START_STAGE" "model $CAND failed to start: $REASON${NOTE:+; $NOTE}"
done
if [ "$STARTED" != 1 ]; then
  log "$K" "$START_STAGE" "worker start FAILED"
  clear_direct_fix_pending
  "$SF/bin/claimctl.sh" set-field "$K" startInProgress null
  restore_fix_proof
  if [ "$RP_CLEARED" = 1 ]; then
    jq --argjson p "$PRIOR_RP" '. + $p' "$CS" > "$CS.tmp.$$" && mv "$CS.tmp.$$" "$CS"
  fi
  exit 1
fi
# A new review request on the worker route clears any earlier approval until this review records its own verdict.
[ "$S" = "review" ] && "$SF/bin/claimctl.sh" set-field "$K" reviewApproved false
START_REL=$(jq -r '.factoryReleaseReason // empty' "$(claim_dir "$K")/state.json" 2>/dev/null) || START_REL=""
if [ "$START_STAGE" = fix ] || [ "$START_STAGE" = root-cause ]; then
  record_round_start "$K" "$START_STAGE" "$D" || true
fi
"$SF/bin/claimctl.sh" set-stage "$K" "$START_STAGE" "$D"
if [ "$START_STAGE" = root-cause ] && [ -n "$START_REL" ]; then
  "$SF/bin/claimctl.sh" set-field "$K" factoryReleaseReason "$START_REL"
fi
if [ "$RUN_DIRECT_FIX_PENDING" = 1 ] && [ "$START_STAGE" = fix ]; then
  if apply_fix_start_update "$K" fix "$D"; then
    RUN_DIRECT_FIX_PENDING=0
    if [ "$RUN_DIRECT_FIX_KIND" = review ]; then
      log "$K" fix "started an eligible extra review round through bin/run.sh fix, charging extraReviewRounds and not attempts"
    else
      log "$K" fix "started a real-problem round through bin/run.sh fix, charging attempts and not extraReviewRounds"
    fi
  fi
fi
MF=$(stage_model_field "$START_STAGE")
[ -z "$MF" ] || "$SF/bin/claimctl.sh" set-field "$K" "$MF" "$M"
C=$(echo "$OUT" | jq -r '(.result.cost // .result.usage.cost // empty) | tostring' 2>/dev/null)
log_worker "$K" "$START_STAGE" "$M" "$D" "$C"
echo "{\"k\":\"$K\",\"s\":\"$START_STAGE\",\"d\":\"$D\"}"
[ "$START_STAGE" = root-cause ] && exit 8
exit 0
