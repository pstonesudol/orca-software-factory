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
# Exit 0 worker started; exit 5 the per-ticket claim lock is busy, or a start-in-progress mark already names a
# live or unreadable worker (no worker was started, retry next sweep);
# exit 6 for stage fix or review when the claim's reviewRounds.stop is true (review round limit reached, no worker
# was started, owner question at tmp/<KEY>-review-rounds-question.md), or when a direct eligible extra review
# round has used up limits.autoExtraReviewRounds (the same stop is recorded and question written, no worker started);
# exit 7 the worker start result is unknown and a worker may be running (no other model was started; any recorded
# dispatch is kept at the stage so it counts as an active claim); an exit of 128 or higher (killed by a signal) is
# read by its callers as the same unknown start result, because run.sh died before it could report or record
# anything; other nonzero = clear failure (no worker was started, retry next sweep).
. "$(dirname "$0")/lib.sh"
K=$1; S=$2; M=$3; X=$4
HANDOVER_OWNER="${RUN_SH_LOCK_OWNER:-}"
if [ -n "$HANDOVER_OWNER" ]; then
  LOCK_PATH=$(lock_dir "claim-$PROJECT_SLUG-$K")
  if [ ! -d "$LOCK_PATH" ] || [ "$(jq -r .owner "$LOCK_PATH/owner.json" 2>/dev/null)" != "$HANDOVER_OWNER" ]; then
    echo "claim busy: $K"; log "$K" "$S" "claim busy"; exit 5
  fi
else
  "$SF/bin/claimctl.sh" lock "$K"; rc=$?
  if [ $rc -ne 0 ]; then
    [ $rc -eq 1 ] || exit $rc
    echo "claim busy: $K"; log "$K" "$S" "claim busy"; exit 5
  fi
fi
trap '"$SF/bin/claimctl.sh" unlock "$K"' EXIT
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
W=$(worktree_of "$K"); [ -n "$W" ] || { echo "no worktree for $K" >&2; exit 1; }
F=$("$SF/bin/stage.sh" "$K" "$S" "$X") || exit 1
RP_CLEARED=0
case $S in
  qa|fix)
    st=$("$SF/bin/docker-ok.sh" 2>/dev/null) || true
    case $st in
      hung|down|missing)
        printf '%s\n' "Docker is not usable on this machine right now (the daemon is missing, stopped or hung), so do not run any docker command: it can hang and burn the whole stage. Use the local shellcheck and actionlint binaries instead, and note the docker-based checks as not run in your report." >> "$F"
        log "$K" "$S" "docker not usable, spec says skip docker";;
      usable) ;;
      "")
        log "$K" "$S" "docker-ok probe failed or is missing, docker not checked";;
      *)
        log "$K" "$S" "docker-ok probe returned unexpected status: $st";;
    esac;;
esac
CANDIDATES=()
while IFS= read -r CAND; do
  [ -n "$CAND" ] && CANDIDATES[${#CANDIDATES[@]}]="$CAND"
done < <(model_candidates "$(stage_role "$S")" "$M")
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
    apply_fix_start_update "$K" "$SF_START_PROBE_STAGE" "$SF_START_PROBE_DISPATCH"
    "$SF/bin/claimctl.sh" set-stage "$K" "$SF_START_PROBE_STAGE" "$SF_START_PROBE_DISPATCH" >/dev/null 2>&1 || true
    exit 5;;
  unreadable)
    echo "claim busy: $K (a start is already in progress and Orca could not be read)"
    log "$K" "$S" "claim busy: a start is already in progress and Orca could not be read"
    exit 5;;
esac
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
      J_PR=$(claim_pr_number "$J_F")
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
if [ "$S" = fix ]; then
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
fi
if ! "$SF/bin/claimctl.sh" set-json "$K" startInProgress "$(jq -nc --arg s "$S" --arg w "$W" --arg at "$(date -u +%FT%TZ)" --arg by "run-${K}-$$" '{stage:$s,worktree:$w,at:$at,by:$by}')"; then
  restore_fix_proof
  echo "could not record a start mark for $K, starting no worker" >&2
  log "$K" "$S" "could not record a start mark, starting no worker"
  exit 1
fi
# For a counted direct round (an eligible extra review round, or a normal real-problem round
# whose review record is past its limit with another blocker) write the same pending fix start
# record bin/remediate.sh writes, before the worker starts: a confirmed start applies it once,
# an unknown start (with or without a dispatch id, or run.sh killed before it records one)
# leaves it for the later adoption to apply once, and a proven failed start clears it and
# charges nothing.
RUN_DIRECT_FIX_PENDING=0
if [ "$S" = fix ] && [ "$RUN_DIRECT_FIX_COUNT_ROUND" = 1 ]; then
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
STARTED=0
for CAND in "${CANDIDATES[@]}"; do
  AGENT_ARGS=()
  while IFS= read -r ARG; do
    AGENT_ARGS[${#AGENT_ARGS[@]}]="$ARG"
  done < <(worker_agent_args "$CAND")
  ERR=$(mktemp "$TMP/worker-start-err.XXXXXX") || { restore_fix_proof; clear_direct_fix_pending; [ "$RP_CLEARED" = 1 ] && { jq --argjson p "$PRIOR_RP" '. + $p' "$CS" > "$CS.tmp.$$" && mv "$CS.tmp.$$" "$CS"; }; exit 1; }
  OUT=$(orca orchestration worker-start --worktree "path:$W" "${AGENT_ARGS[@]}" --spec-file "$F" --for exit --timeout-ms 1800000 --json 2>"$ERR"); RC=$?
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
      "$SF/bin/claimctl.sh" set-stage "$K" "$S" "$D"
      if [ -n "$REL_REASON" ]; then "$SF/bin/claimctl.sh" set-field "$K" factoryReleaseReason "$REL_REASON"; fi
      EXTRA="dispatch $D recorded on the claim"
    fi
    [ -n "$NOTE" ] && EXTRA="${EXTRA:+$EXTRA; }$NOTE"
    log "$K" "$S" "worker start result unknown for model $CAND: $REASON${EXTRA:+; $EXTRA}; starting no other model"
    if [ "$RP_CLEARED" = 1 ]; then
      jq --argjson p "$PRIOR_RP" '. + $p' "$CS" > "$CS.tmp.$$" && mv "$CS.tmp.$$" "$CS"
    fi
    exit 7
  fi
  log "$K" "$S" "model $CAND failed to start: $REASON${NOTE:+; $NOTE}"
done
if [ "$STARTED" != 1 ]; then
  log "$K" "$S" "worker start FAILED"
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
"$SF/bin/claimctl.sh" set-stage "$K" "$S" "$D"
if [ "$RUN_DIRECT_FIX_PENDING" = 1 ]; then
  if apply_fix_start_update "$K" fix "$D"; then
    RUN_DIRECT_FIX_PENDING=0
    if [ "$RUN_DIRECT_FIX_KIND" = review ]; then
      log "$K" fix "started an eligible extra review round through bin/run.sh fix, charging extraReviewRounds and not attempts"
    else
      log "$K" fix "started a real-problem round through bin/run.sh fix, charging attempts and not extraReviewRounds"
    fi
  fi
fi
MF=$(stage_model_field "$S")
[ -z "$MF" ] || "$SF/bin/claimctl.sh" set-field "$K" "$MF" "$M"
C=$(echo "$OUT" | jq -r '(.result.cost // .result.usage.cost // empty) | tostring' 2>/dev/null)
log_worker "$K" "$S" "$M" "$D" "$C"
echo "{\"k\":\"$K\",\"s\":\"$S\",\"d\":\"$D\"}"
