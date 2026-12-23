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
# Exit 0 worker started; exit 5 the per-ticket claim lock is busy (no worker was started, retry next sweep);
# exit 7 the worker start result is unknown and a worker may be running (no other model was started; any recorded
# dispatch is kept at the stage so it counts as an active claim); other nonzero = clear failure (no worker was
# started, retry next sweep).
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
W=$(worktree_of "$K"); [ -n "$W" ] || { echo "no worktree for $K" >&2; exit 1; }
F=$("$SF/bin/stage.sh" "$K" "$S" "$X") || exit 1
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
STARTED=0
for CAND in "${CANDIDATES[@]}"; do
  AGENT_ARGS=()
  while IFS= read -r ARG; do
    AGENT_ARGS[${#AGENT_ARGS[@]}]="$ARG"
  done < <(worker_agent_args "$CAND")
  ERR=$(mktemp "$TMP/worker-start-err.XXXXXX") || exit 1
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
    exit 7
  fi
  log "$K" "$S" "model $CAND failed to start: $REASON${NOTE:+; $NOTE}"
done
if [ "$STARTED" != 1 ]; then log "$K" "$S" "worker start FAILED"; exit 1; fi
# A new review request on the worker route clears any earlier approval until this review records its own verdict.
[ "$S" = "review" ] && "$SF/bin/claimctl.sh" set-field "$K" reviewApproved false
"$SF/bin/claimctl.sh" set-stage "$K" "$S" "$D"
C=$(echo "$OUT" | jq -r '(.result.cost // .result.usage.cost // empty) | tostring' 2>/dev/null)
log_worker "$K" "$S" "$M" "$D" "$C"
echo "{\"k\":\"$K\",\"s\":\"$S\",\"d\":\"$D\"}"
