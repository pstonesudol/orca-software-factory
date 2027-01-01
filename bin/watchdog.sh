#!/bin/bash
# watchdog.sh [--dry]   any active claim with no progress in one stage for longer than limits.stageTimeoutMinutes
# (default 45) gets: live worker stopped, needs-human label, Linear comment, issue back to $RESET_STATE (default Todo), claim released.
# The stage awaiting-approval never times out: the factory is waiting for the owner, not stuck.
# A claim with onHold true is also exempt: an overlap or blocker hold waits for its blocker (release-holds.sh releases it
# when the blocker settles), and only a hold with none of those fields is an owner decision raised through an item.
# A claim with reviewWaitUntil is never released: on each sweep watchdog.sh reruns merge.sh in the background so it can
# park the PR as soon as the listed reviews settle, or on timeout with the missing reviews named. The deadline is already
# pinned per head on the claim, so these rechecks cannot extend it. Never release such a claim as needs-human.
# Progress means a stage change or a heartbeat (the merge queue heartbeats while it waits on CI).
# Pending checks keep the claim alive only up to limits.ciWaitMaxMinutes (default 60) from the PR head push time
# (or from a fallback timer scoped to the current head when the push time cannot be read). The CI deadline is
# enforced independently of the stage heartbeat, a permanent CI failure still reaches stalled-claim handling, and
# an active CI wait exemption is recorded on the claim so recover.sh preserves it through the following sweep.
# Before a stage timeout releases an ordinary claim, the claim's worker is probed: a live worker with recent activity
# is kept (limits.workerSilenceMinutes, default 30) up to a hard cap (limits.workerHardCapMinutes, default 180), while
# an exited, missing or silent worker is stopped and released. A live worker with activity "working" and a non-empty
# projection.stage.backgroundWait is treated as active even when its last observation is old, so a long background
# command is not mistaken for silence; the hard cap still releases it. Activity "done" counts as finished only when the
# dispatch is also completed or failed; otherwise the silence limit applies. A readable worker status whose liveness
# is unknown keeps the claim for one sweep and releases on the next, while a worker chain that cannot be read keeps
# the claim unchanged until the hard cap releases it, and a sweep that skips the probe clears the stale retry counter
# except the finished-ticket gate below, which releases only the claim lock and leaves the counter as it was. The hard cap is
# checked before the fresh push and pending-CI exemptions, so a worker that keeps pushing or waiting on CI cannot
# hold a slot forever.
# awaiting-approval, onHold and reviewWaitUntil claims return before this gate, and CI wait limits and permanent CI
# failures release regardless of the worker, so the DEV-547 guarantees stay intact.
# A Done or Canceled ticket is left alone: the watchdog prints and logs one skip line and changes nothing, and an
# unreadable, null or missing state fails closed the same way. The gate runs before the review-wait rerun and the
# stage timeout, so a finished ticket costs one Linear read and no forge read, worker probe, stop, heartbeat or claim
# change; a healthy claim inside the stage limit makes no Linear read unless it carries reviewWaitUntil, because a
# claim with reviewWaitUntil is read on every sweep even when its stage is fresh. The claim is left for cleanup/finish:
# bin/cleanup.sh releases a finished ticket's claim when no other sweep finishes it, while bin/approvals.sh at
# awaiting-approval and bin/recover.sh at the merge-queue stages, fix, or an accepted review approval finish a Done
# ticket with a merged change request; a live worker on a finished ticket is left alone here rather than probed or stopped.
# For every other claim, a startInProgress mark is still probed first on every release path in this file, including
# the CI wait limit and permanent check failure paths, the one place they all go through, since a mark left by a
# killed start is just as real there and must not be dropped blind. The mark is probed whatever the recorded
# dispatch's own state (empty, settled, live, or unreadable): Orca's liveness verdict tracks the terminal, not the
# task, so a recorded worker whose turn ended can still read "live" while a second, genuinely new worker the mark is
# actually waiting for runs beside it; start_mark_probe leaves every dispatch the claim already names out of its own
# search, so the recorded dispatch is never mistaken for the mark's worker and never stands in the way of finding
# the real one.
. "$(dirname "$0")/lib.sh"
DRY=0; [ "$1" = "--dry" ] && DRY=1
LIMIT=$(policy '.limits.stageTimeoutMinutes // 45')
# shellcheck disable=SC2034 # read by ci_wait_info in lib.sh
CI_WAIT_MAX=$(policy '.limits.ciWaitMaxMinutes // 60')
WORKER_SILENCE=$(policy '.limits.workerSilenceMinutes // 30')
WORKER_HARD_CAP=$(policy '.limits.workerHardCapMinutes // 180')
release_needs_human() { # KEY REASON
  local K=$1 REASON=$2
  stop_stage_worker "$K" "watchdog released the claim" 1
  retry orca linear label add "$K" --label needs-human >/dev/null 2>&1
  retry orca linear comment add "$K" --body "Factory watchdog: $REASON. The claim is released and the issue is back in $RESET_STATE with needs-human for a person to look at. Authored by AI" >/dev/null 2>&1
  [ "$(jq -r '.kind // "impl"' "$(claim_dir "$K")/state.json")" = idea ] || retry orca linear status set "$K" --to "$RESET_STATE" >/dev/null 2>&1   # idea tickets keep their state
  "$SF/bin/claimctl.sh" release "$K" released "$REASON"
  log "$K" watchdog "released with needs-human: $REASON"
}
# Resolve a claim's startInProgress mark before any release decision in this file, the one place every release
# path goes through (the ordinary stage timeout through worker_gate below, and the CI wait limit and permanent
# check failure paths, which skip worker_gate's activity checks on purpose but must not skip this): with no
# recorded dispatch, a live mark is adopted (its dispatch and stage written onto the claim with claimctl.sh
# set-stage, so whichever release follows stops the real worker instead of stranding it) and an unreadable probe
# (including a mark with no usable stage, which start_mark_probe treats the same way) keeps the claim instead of
# releasing it blind, the same release-without-a-probe gap bin/recover.sh had for its own attempt cap. The hard
# cap still has to stay the way out of that keep, or a mark that never becomes readable would hold a work slot
# forever, and it applies here whether or not a mark was ever involved, since it releases any claim however live
# its worker. Whenever a mark is there, it is probed whatever the recorded dispatch's own state (empty, settled,
# live, or unreadable): start_mark_probe already leaves the recorded dispatch out of its own search (see its own
# comment), so probing it here can neither mistake that dispatch for the mark's worker nor miss a second, genuinely
# new one sitting beside it; Orca's liveness verdict tracks the terminal, not the task, so a recorded worker whose
# turn ended can still read "live" while its mark-born successor is the one actually in question. Sets GATE_REASON
# when it already decided the release reason itself (the hard cap).
# Also follows result.handedOnTo to the latest dispatch on every path, including --dry: a latest dispatch that is
# not confirmed exited is recorded on the claim and becomes RESOLVED_D for the rest of the decision, while an
# unreadable chain keeps the claim unchanged until the hard cap releases it.
# Returns 0 to let the caller decide what happens next (RESOLVED_D names the dispatch to use for the rest of the
# decision, adopted or already on the claim, empty when there is none), 1 to keep the claim (already printed and
# logged), 2 to release it now (GATE_REASON already set).
resolve_start_mark() { # K F STAGE IDLE_AGE DRY
  local K=$1 F=$2 S=$3 N=$4 DRY=$5 REASON MARK_STAGE MARK_RELEASE_REASON MARK_UNREADABLE=0 HAS_MARK=0 MARK_REPLACED=0 CHAIN_UNREADABLE=0 CRC=0 RECORDED_D
  GATE_REASON=
  RESOLVED_PROBED=0
  RESOLVED_PROBED_D=""
  worker_show_reuse_clear
  RESOLVED_D=$(jq -r '.dispatchId // empty' "$F" 2>/dev/null)
  RECORDED_D=$RESOLVED_D
  jq -e '(.startInProgress | type) == "object"' "$F" >/dev/null 2>&1 && HAS_MARK=1
  if [ "$HAS_MARK" = 1 ]; then
    start_mark_probe "$K"
    if [ "$SF_START_PROBE" = live ]; then
      if [ -n "$RECORDED_D" ] && [ "$RECORDED_D" != "$SF_START_PROBE_DISPATCH" ] \
        && worker_chain_has_later "$RECORDED_D" "$SF_START_PROBE_DISPATCH"; then
        # The probe found a later step of the recorded dispatch's handover chain, not a new
        # start for the mark: the chain block below records that dispatch only, charging no
        # attempt and leaving the stage time untouched.
        :
      else
        RESOLVED_D=$SF_START_PROBE_DISPATCH
        MARK_STAGE=$SF_START_PROBE_STAGE
        MARK_REPLACED=1
        if [ "$DRY" = 1 ]; then
          echo "WOULD adopt $K: live dispatch $RESOLVED_D for stage $MARK_STAGE start in progress"
        else
          MARK_RELEASE_REASON=$(jq -r '.factoryReleaseReason // empty' "$F" 2>/dev/null) || MARK_RELEASE_REASON=""
          apply_fix_start_update "$K" "$MARK_STAGE" "$RESOLVED_D"
          "$SF/bin/claimctl.sh" set-stage "$K" "$MARK_STAGE" "$RESOLVED_D" >/dev/null 2>&1 || true
          if [ "$MARK_STAGE" = root-cause ] && [ -n "$MARK_RELEASE_REASON" ]; then
            "$SF/bin/claimctl.sh" set-field "$K" factoryReleaseReason "$MARK_RELEASE_REASON" >/dev/null 2>&1 || true
          fi
          log "$K" watchdog "adopted live dispatch $RESOLVED_D for stage $MARK_STAGE start in progress"
          echo "adopted $K: live dispatch $RESOLVED_D for stage $MARK_STAGE start in progress"
        fi
        PROBED=1
      fi
    elif [ "$SF_START_PROBE" = unreadable ]; then
      MARK_UNREADABLE=1
      PROBED=1
    fi
  fi
  # Follow result.handedOnTo from the recorded dispatch to the latest one before the hard cap or
  # gate decides anything, on every path including --dry and the CI release path, so a dry sweep
  # prints exactly what the real sweep would do. When the latest dispatch is not confirmed exited
  # (live or readable with unknown liveness) it is recorded on the claim and becomes the release
  # and stop target, so a dispatch that may still run is never left unnamed.
  if [ -n "$RESOLVED_D" ] && [ "$MARK_REPLACED" = 0 ]; then
    worker_probe_chain "$RESOLVED_D"; CRC=$?
    if [ "$CRC" != 0 ]; then
      # A failed read (even of the recorded dispatch itself), a loop or the hop cap all count as
      # an unreadable chain: keep the claim until the hard cap instead of releasing blind.
      CHAIN_UNREADABLE=1
      PROBED=1
    else
      if [ "$WORKER_STATUS" != exited ] && [ -n "$SF_CHAIN_DISPATCH" ]; then
        if [ "$SF_CHAIN_DISPATCH" != "$RESOLVED_D" ]; then
          claim_follow_dispatch "$K" "$RESOLVED_D" "$SF_CHAIN_DISPATCH" "$DRY"
        fi
        RESOLVED_D=$SF_CHAIN_DISPATCH
      fi
      RESOLVED_PROBED=1
      RESOLVED_PROBED_D=$RESOLVED_D
      PROBED=1
    fi
  fi
  if [ "$AGE_NOHB" -gt "$WORKER_HARD_CAP" ]; then
    if [ "$CHAIN_UNREADABLE" = 1 ]; then
      if [ -n "${SF_CHAIN_DISPATCH:-}" ] && [ "$SF_CHAIN_DISPATCH" != "$RESOLVED_D" ]; then
        REASON="stage $S worker chain for $RESOLVED_D (last known dispatch $SF_CHAIN_DISPATCH) could not be read, ran ${AGE_NOHB}m, past the ${WORKER_HARD_CAP}m hard cap; check for a running worker"
      else
        REASON="stage $S worker chain for $RESOLVED_D could not be read, ran ${AGE_NOHB}m, past the ${WORKER_HARD_CAP}m hard cap; check for a running worker"
      fi
    elif [ "$MARK_UNREADABLE" = 1 ]; then
      # Past the hard cap, release with needs-human as today: the mark alone cannot prove a worker
      # is still running, and the reason names the mark so a person checks for one themselves.
      REASON="stage $S start in progress and Orca could not be read, ran ${AGE_NOHB}m past the ${WORKER_HARD_CAP}m hard cap; check for a running worker"
    else
      REASON="stage $S ran ${AGE_NOHB}m, past the ${WORKER_HARD_CAP}m hard cap"
    fi
    log "$K" watchdog "$REASON"
    GATE_REASON="$REASON"
    return 2
  fi
  if [ "$CHAIN_UNREADABLE" = 1 ]; then
    REASON="stage $S idle ${N}m but the worker chain for $RESOLVED_D could not be read, not released"
    echo "ok $K: $REASON"
    log "$K" watchdog "$REASON"
    return 1
  fi
  if [ "$MARK_UNREADABLE" = 1 ]; then
    REASON="stage $S idle ${N}m but a start is in progress and Orca could not be read, not released"
    echo "ok $K: $REASON"
    log "$K" watchdog "$REASON"
    return 1
  fi
  return 0
}
# Decide whether an ordinary stage timeout may release. Returns 0 to release, 1 to keep the claim.
# Prints and logs its own reason; GATE_REASON carries a release reason that should be named by the caller.
worker_gate() { # K F STAGE IDLE_AGE DRY
  local K=$1 F=$2 S=$3 N=$4 DRY=$5 D FAILS REASON MRC
  resolve_start_mark "$K" "$F" "$S" "$N" "$DRY"; MRC=$?
  [ "$MRC" = 1 ] && return 1
  [ "$MRC" = 2 ] && return 0
  D=$RESOLVED_D
  [ -n "$D" ] || return 0
  PROBED=1
  if [ "$RESOLVED_PROBED" = 1 ] && [ "${RESOLVED_PROBED_D:-}" = "$D" ]; then
    # The chain probe already answered for this dispatch; a release that follows still reads
    # worker-show on its own path exactly as before, so no reply is reused twice.
    worker_show_reuse_clear
  else
    worker_probe "$D"
  fi
  if [ "$WORKER_STATUS" = exited ]; then
    log "$K" watchdog "worker $D has exited"
    return 0
  fi
  if [ "$WORKER_STATUS" = live ] && [ "$WORKER_ACTIVITY" = "done" ]; then
    case "$WORKER_DISPATCH_STATUS" in
      completed|failed)
        log "$K" watchdog "worker $D has finished (activity done)"
        return 0;;
    esac
  fi
  if [ "$WORKER_STATUS" = live ] && [ "$WORKER_ACTIVITY" = "working" ] && [ "${WORKER_BG_WAIT:-0}" = 1 ]; then
    # A long background command freezes evidence.lastObservedAt while the worker is still working.
    FAILS=$(jq -r '.workerProbeFails // 0' "$F" 2>/dev/null)
    case "$FAILS" in ''|*[!0-9]*) FAILS=0;; esac
    if [ "$FAILS" != 0 ]; then
      if [ "$DRY" = 1 ]; then
        echo "WOULD clear stale worker probe failure for $K: worker $D is live and active on backgroundWait"
      else
        "$SF/bin/claimctl.sh" set-field "$K" workerProbeFails 0 >/dev/null 2>&1
      fi
    fi
    REASON="stage $S idle ${N}m but worker $D is live and active on backgroundWait, not released"
    echo "ok $K: $REASON"
    log "$K" watchdog "$REASON"
    return 1
  fi
  if [ "$WORKER_STATUS" = live ] && [ -n "$WORKER_SILENT_MIN" ]; then
    if [ "$WORKER_SILENT_MIN" -le "$WORKER_SILENCE" ]; then
      FAILS=$(jq -r '.workerProbeFails // 0' "$F" 2>/dev/null)
      case "$FAILS" in ''|*[!0-9]*) FAILS=0;; esac
      if [ "$FAILS" != 0 ]; then
        if [ "$DRY" = 1 ]; then
          # A quiet dry run must still wake the health sweep so a real sweep clears the stale failure count.
          echo "WOULD clear stale worker probe failure for $K: worker $D is live and active ${WORKER_SILENT_MIN}m ago"
        else
          "$SF/bin/claimctl.sh" set-field "$K" workerProbeFails 0 >/dev/null 2>&1
        fi
      fi
      REASON="stage $S idle ${N}m but worker $D is live and active ${WORKER_SILENT_MIN}m ago, not released"
      echo "ok $K: $REASON"
      log "$K" watchdog "$REASON"
      return 1
    fi
    REASON="worker $D is live but silent for ${WORKER_SILENT_MIN}m (silence limit ${WORKER_SILENCE}m)"
    log "$K" watchdog "$REASON"
    GATE_REASON="$REASON"
    return 0
  fi
  # Failed or unreadable probe, including a live worker whose activity time cannot be read.
  FAILS=$(jq -r '.workerProbeFails // 0' "$F" 2>/dev/null)
  case "$FAILS" in ''|*[!0-9]*) FAILS=0;; esac
  REASON="stage $S idle ${N}m but worker $D status could not be read, not released"
  if [ "$FAILS" -ge 1 ]; then
    log "$K" watchdog "worker $D status could not be read"
    GATE_REASON="worker $D status could not be read"
    return 0
  fi
  if [ "$DRY" != 1 ]; then
    "$SF/bin/claimctl.sh" set-field "$K" workerProbeFails 1 >/dev/null 2>&1
    echo "skip $K: $REASON"
  else
    # The dry run has to wake the health sweep so a real sweep records the attempt; otherwise
    # every precheck sees the same first failure and the claim keeps its slot until the hard cap.
    echo "WOULD keep $K: $REASON (retrying next sweep)"
  fi
  log "$K" watchdog "$REASON"
  return 1
}
LOCK_HELD=0
READ_FAILED=0
PROBED=0
unlock_claim_lock_only() { # release the per-ticket lock without probe-counter maintenance
  [ "$LOCK_HELD" = 1 ] || return 0
  "$SF/bin/claimctl.sh" unlock "$K"
  LOCK_HELD=0
}
unlock_claim() { # release the per-ticket lock held for the current claim, once
  [ "$LOCK_HELD" = 1 ] || return 0
  # A sweep that never probed the worker breaks the chain of unreadable probes, so the next
  # unreadable probe is a first try instead of releasing on a stale earlier failure.
  if [ "$PROBED" = 0 ] && [ -n "${F:-}" ] && [ -f "$F" ] \
    && [ "$(jq -r '.stage // ""' "$F" 2>/dev/null)" != released ]; then
    local fails
    fails=$(jq -r '.workerProbeFails // 0' "$F" 2>/dev/null)
    case "$fails" in ''|*[!0-9]*) fails=0;; esac
    if [ "$fails" != 0 ]; then
      if [ "$DRY" = 1 ]; then
        # A quiet dry run must still wake the health sweep so a real sweep clears the stale failure count.
        echo "WOULD clear stale worker probe failure for $K: worker probe skipped by this sweep"
      else
        "$SF/bin/claimctl.sh" set-field "$K" workerProbeFails 0 >/dev/null 2>&1
      fi
    fi
  fi
  unlock_claim_lock_only
}
ERRF=$(mktemp "${TMPDIR:-/tmp}/watchdog-err.XXXXXX" 2>/dev/null) || ERRF="$TMP/watchdog-err.$$"
trap 'rm -f "$ERRF"' EXIT
for K in $("$SF/bin/claimctl.sh" active all); do
  "$SF/bin/claimctl.sh" lock "$K"; rc=$?
  if [ $rc -ne 0 ]; then
    [ $rc -eq 1 ] && echo "skip $K: claim busy (lock held)"
    continue
  fi
  LOCK_HELD=1
  PROBED=0
  F="$(claim_dir "$K")/state.json"
  SINCE=$(progress_since "$F")
  AGE=$(( ( $(now_epoch) - $(iso_to_epoch "$SINCE") ) / 60 ))
  SINCE_NOHB=$(progress_since_no_heartbeat "$F"); SINCE_NOHB=${SINCE_NOHB:-$SINCE}
  AGE_NOHB=$(( ( $(now_epoch) - $(iso_to_epoch "$SINCE_NOHB") ) / 60 ))
  STAGE=$(jq -r .stage "$F")
  DRAFT_QA=0
  if [ "$STAGE" = "awaiting-approval" ]; then echo "ok $K: awaiting owner merge approval (no timeout)"; unlock_claim; continue; fi
  HK=$(hold_kind "$F")
  if [ "$HK" != "none" ]; then
    if [ "$HK" = "owner" ]; then echo "ok $K: parked on owner decision (no timeout)"
    elif [ "$HK" = "waiting-pr" ] || [ "$HK" = "waiting-issue" ]; then echo "ok $K: parked waiting for $(hold_label "$F") (no timeout, no automatic release)"
    else echo "ok $K: waiting for $(hold_label "$F") (no timeout)"; fi
    unlock_claim; continue
  fi
  SHORT_PENDING_HEAD=$(jq -r 'if (.shortReviewPending|type)=="object" then (.shortReviewPending.head // "") else "" end' "$F" 2>/dev/null) || SHORT_PENDING_HEAD=""
  NEEDS_FULL_HEAD=$(jq -r 'if (.reviewNeedsFullHead|type)=="string" and .reviewNeedsFullHead != "" and .reviewNeedsFullHead != ((.reviewPostedHead // "")|tostring) then .reviewNeedsFullHead else "" end' "$F" 2>/dev/null) || NEEDS_FULL_HEAD=""
  if [ "$STAGE" = "review" ] && { [ -n "$SHORT_PENDING_HEAD" ] || [ -n "$NEEDS_FULL_HEAD" ]; }; then
    RHEAD_LABEL=$SHORT_PENDING_HEAD
    [ -n "$RHEAD_LABEL" ] || RHEAD_LABEL=$NEEDS_FULL_HEAD
    if [ "$AGE_NOHB" -le "$LIMIT" ]; then
      echo "ok $K: review work in flight for head ${RHEAD_LABEL:0:7} (not settled, not mergeable; companion or full review pending)"
      [ $DRY = 1 ] || log "$K" watchdog "review work in flight for head ${RHEAD_LABEL:0:7} (not settled, not mergeable)"
      unlock_claim; continue
    fi
    if [ $DRY = 1 ]; then
      echo "WOULD park $K: review work in flight for head ${RHEAD_LABEL:0:7} timeout reached (limit ${LIMIT}m, no release)"
    else
      log "$K" watchdog "review work in flight for head ${RHEAD_LABEL:0:7} parked on timeout (limit ${LIMIT}m), no release"
      echo "parked $K: review work in flight for head ${RHEAD_LABEL:0:7} on timeout, no release"
    fi
    unlock_claim; continue
  fi
  if lead_handoff_waiting "$F"; then
    HANDOFF_D=$(jq -r '.dispatchId // empty' "$F" 2>/dev/null)
    HANDOFF_READY=$(jq -r '.leadReadyAt // empty' "$F" 2>/dev/null)
    HANDOFF_TAKEN=$(jq -r '.leadTakenAt // empty' "$F" 2>/dev/null)
    HANDOFF_TAKEN_FOR=$(jq -r '.leadTakenFor // empty' "$F" 2>/dev/null)
    HANDOFF_SIG=""
    HANDOFF_WAITING=0
    HANDOFF_DONE=0
    # Only a settled worker or one with a pending question waits for a session handoff. A live
    # worker with no question keeps the usual live-worker checks and stage timeout below.
    if [ -n "$HANDOFF_READY" ]; then HANDOFF_WAITING=1; fi
    if [ -n "$HANDOFF_TAKEN" ]; then
      HANDOFF_SIG=$(current_handoff_signal "$HANDOFF_D" 2>/dev/null) || HANDOFF_SIG=""
    fi
    if [ "$HANDOFF_WAITING" = 0 ]; then
      HANDOFF_SIG=$(current_handoff_signal "$HANDOFF_D" 2>/dev/null) || HANDOFF_SIG=""
      case "$HANDOFF_SIG" in settled|gone|question:*) HANDOFF_WAITING=1;; esac
    fi
    if [ "$HANDOFF_WAITING" = 1 ]; then
      if [ -n "$HANDOFF_READY" ] || [ -n "$HANDOFF_TAKEN" ]; then
        LR_EP=""
        if [ -n "$HANDOFF_READY" ]; then
          LR_EP=$(iso_to_epoch "$HANDOFF_READY" 2>/dev/null) || LR_EP=""
        fi
        # A session that takes a late handoff gets its own stageTimeoutMinutes from leadTakenAt,
        # but only for the signal it took (leadTakenFor). A second question is a new signal and
        # must not be timed from the earlier take.
        if [ -n "$HANDOFF_TAKEN" ] && [ -n "$HANDOFF_SIG" ] \
          && { [ -z "$HANDOFF_TAKEN_FOR" ] || [ "$HANDOFF_TAKEN_FOR" = "$HANDOFF_SIG" ]; }; then
          HT_EP=$(iso_to_epoch "$HANDOFF_TAKEN" 2>/dev/null) || HT_EP=""
          if [ -n "$HT_EP" ] && { [ -z "$LR_EP" ] || [ "$HT_EP" -gt "$LR_EP" ]; }; then
            LR_EP=$HT_EP
          fi
        fi
        if [ -n "$LR_EP" ]; then
          LR_AGE=$(( ( $(now_epoch) - LR_EP ) / 60 ))
          if [ "$LR_AGE" -le "$LIMIT" ]; then
            echo "ok $K: waiting for a session handoff (${LR_AGE}m of ${LIMIT}m)"
            [ $DRY = 1 ] || log "$K" watchdog "kept: script-started worker $HANDOFF_D is waiting for a session handoff (${LR_AGE}m of ${LIMIT}m)"
            unlock_claim; continue
          fi
          if [ "$AGE_NOHB" -le "$WORKER_HARD_CAP" ]; then
            if [ $DRY = 1 ]; then
              echo "WOULD release $K: script-started worker $HANDOFF_D waited ${LR_AGE}m for a session handoff (limit ${LIMIT}m)"
            else
              release_needs_human "$K" "script-started worker $HANDOFF_D waited ${LR_AGE} minutes for a session handoff (limit ${LIMIT})"
              echo "released $K: script-started worker $HANDOFF_D waited ${LR_AGE}m for a session handoff"
            fi
            HANDOFF_DONE=1
            unlock_claim; continue
          fi
        fi
      fi
      if [ "$HANDOFF_DONE" = 0 ] && [ "$AGE_NOHB" -le "$WORKER_HARD_CAP" ]; then
        echo "ok $K: waiting for a script-started worker to finish and a session handoff (hard cap ${WORKER_HARD_CAP}m)"
        [ $DRY = 1 ] || log "$K" watchdog "kept: script-started worker $HANDOFF_D is waiting for a handoff (before hard cap)"
        unlock_claim; continue
      fi
    fi
  fi
  RWU=$(jq -r '.reviewWaitUntil // empty' "$F")
  if [ "$AGE_NOHB" -gt "$LIMIT" ] || { [ -n "$RWU" ] && [[ "$RWU" =~ ^[0-9]+$ ]]; }; then
    : > "$ERRF"
    if OUT=$(retry orca linear issue "$K" --json 2>"$ERRF"); then
      TSTATE=$(printf '%s\n' "$OUT" | jq -r '(.result.issue.state | if type=="object" then . else {name:.} end) as $s
        | if ((($s.type // "") | tostring | ascii_downcase) == "canceled") or (($s.name // "") == "Canceled") then "Canceled"
          elif (($s.name // "") == "Done") then "Done"
          else (($s.name // "") | tostring) end' 2>/dev/null)
    else
      TSTATE=""
    fi
    case "$TSTATE" in
      Done|Canceled)
        echo "skip $K: ticket is $TSTATE, leaving the claim for cleanup/finish"
        [ $DRY = 1 ] || log "$K" watchdog "skip: ticket is $TSTATE, leaving the claim for cleanup/finish"
        unlock_claim_lock_only; continue;;
      ""|null)
        REASON="cannot read Linear issue $K"
        DETAIL=$(head -n 1 "$ERRF" 2>/dev/null | tr -d '\r' | cut -c1-200)
        [ -n "$DETAIL" ] || DETAIL="unreadable state"
        echo "skip $K: $REASON ($DETAIL)"
        [ $DRY = 1 ] || log "$K" watchdog "skip: $REASON ($DETAIL)"
        unlock_claim_lock_only; continue;;
    esac
  fi
  if [ -n "$RWU" ] && [[ "$RWU" =~ ^[0-9]+$ ]]; then
    NOW=$(now_epoch)
    RWPR=$(jq -r '.prNumber // empty' "$F"); RWS=$(jq -r '.mergeSubject // empty' "$F")
    if [ "$NOW" -lt "$RWU" ]; then
      if [ $DRY = 1 ]; then echo "WOULD rerun merge for $K: rechecking automated reviews before $RWU"; unlock_claim; continue; fi
      if [ -n "$RWPR" ] && [ -n "$RWS" ]; then
        unlock_claim
        nohup "$SF/bin/merge.sh" "$K" "$RWPR" "$RWS" > "$SF/logs/merge-$K.log" 2>&1 &
        log "$K" watchdog "rechecking automated reviews, rerunning merge for PR $RWPR (deadline $RWU pinned on the claim)"
        echo "rerun merge for $K PR $RWPR: rechecking automated reviews until $RWU"
      else
        unlock_claim
        log "$K" watchdog "review wait is active but prNumber or mergeSubject is missing on the claim"
        echo "skip $K: review wait is active but prNumber or mergeSubject is missing"
      fi
      continue
    fi
    if [ $DRY = 1 ]; then echo "WOULD rerun merge for $K: review wait window passed (park on timeout, no release)"; unlock_claim; continue; fi
    if [ -n "$RWPR" ] && [ -n "$RWS" ]; then
      unlock_claim
      nohup "$SF/bin/merge.sh" "$K" "$RWPR" "$RWS" > "$SF/logs/merge-$K.log" 2>&1 &
      log "$K" watchdog "review wait window passed, rerunning merge for PR $RWPR (park on timeout, no release)"
      echo "rerun merge for $K PR $RWPR: review wait window passed (park on timeout, no release)"
    else
      unlock_claim
      log "$K" watchdog "review wait window passed but prNumber or mergeSubject is missing on the claim"
      echo "skip $K: review wait window passed but prNumber or mergeSubject is missing"
    fi
    continue
  fi
  if [ "$AGE_NOHB" -gt "$LIMIT" ]; then
    PR=$(jq -r '.prNumber // empty | select(type=="number")' "$F" 2>/dev/null)
    if ! [[ "$PR" =~ ^[0-9]+$ ]]; then
      LIST_RC=0
      PR_LIST=$(retry cr_list "$REPO_GH" number,state --head "factory/$K" --state open 2>/dev/null) || LIST_RC=$?
      if [ "$LIST_RC" -ne 0 ] || { [ -n "$PR_LIST" ] && ! printf '%s' "$PR_LIST" | jq -e 'type=="array"' >/dev/null 2>&1; }; then
        REASON="stage $STAGE idle ${AGE}m but open PR list for factory/$K could not be read, not released"
        echo "skip $K: $REASON"
        log "$K" watchdog "$REASON"
        READ_FAILED=1
        unlock_claim; continue
      fi
      PR=$(printf '%s' "$PR_LIST" | jq -r '.[0].number // empty' 2>/dev/null) || PR=""
    fi
    if [ "$STAGE" = "qa" ] && draft_during_qa && [[ "$PR" =~ ^[0-9]+$ ]]; then
      is_draft "$REPO_GH" "$PR"; DRAFT_RC=$?
      if [ "$DRAFT_RC" = 0 ]; then
        DRAFT_QA=1
      elif [ "$DRAFT_RC" = 2 ]; then
        REASON="stage $STAGE idle ${AGE}m but could not read whether PR $PR is a draft"
        echo "skip $K: $REASON"
        log "$K" watchdog "$REASON"
        READ_FAILED=1
        unlock_claim; continue
      fi
    fi
    RELEASE=0; [ "$AGE" -gt "$LIMIT" ] && RELEASE=1
    RELEASE_CI=0
    CAPPED=0
    if [ "$AGE_NOHB" -gt "$WORKER_HARD_CAP" ]; then CAPPED=1; RELEASE=1; fi
    if [ "$DRAFT_QA" = 0 ] && [[ "$PR" =~ ^[0-9]+$ ]]; then
      ci_wait_info "$K" "$F" "$PR" "$DRY"; CI_RC=$?
      if [ "$CI_RC" = 13 ] || [ "$CI_RC" = 14 ]; then
        if [ "$CI_RC" = 13 ]; then REASON="stage $STAGE idle ${AGE}m but PR $PR checks could not be read, not released"
        else REASON="stage $STAGE idle ${AGE}m but PR $PR head could not be read, not released"; fi
        echo "skip $K: $REASON"
        log "$K" watchdog "$REASON"
        READ_FAILED=1
        unlock_claim; continue
      fi
      if [ "$CAPPED" = 0 ] && [ -n "$CI_PUSH_AGE" ] && [ "$CI_PUSH_AGE" -le "$LIMIT" ]; then
        REASON="stage $STAGE, PR $PR pushed ${CI_PUSH_AGE}m ago, not released"
        echo "ok $K: $REASON"
        log "$K" watchdog "$REASON"
        unlock_claim; continue
      fi
      case "$CI_RC" in
        0)
          if [ "$CAPPED" = 0 ]; then
            REASON="stage $STAGE waiting on CI for PR $PR ($CI_RUNNING checks running), not released"
            echo "ok $K: $REASON"
            log "$K" watchdog "$REASON"
            if [ $DRY = 1 ] && [ "${CI_WAIT_DIRTY:-0}" = 1 ]; then
              echo "WOULD start CI wait timer for $K: PR $PR pending checks need a recorded fallback start"
              unlock_claim; continue
            fi
            [ $DRY = 1 ] || "$SF/bin/claimctl.sh" heartbeat "$K"
            unlock_claim; continue
          fi;; # past the hard cap: fall through to release instead of exempting a pending CI wait
        10|11)
          # CI wait limit exceeded or cr_checks permanent failure: stop heartbeating and fall through to release,
          # even when a heartbeat kept the ordinary stage timeout fresh.
          RELEASE=1; RELEASE_CI=1;;
        12) ;; # no pending checks: release only when the ordinary stage timeout is exceeded
        13|14) ;; # read failure handled above, never treated as "no work" or a release
      esac
    fi
    if [ "$RELEASE" = 1 ]; then
      IDLE_AGE=$AGE
      if [ "$RELEASE_CI" = 1 ] && [ "$AGE_NOHB" -gt "$AGE" ]; then IDLE_AGE=$AGE_NOHB; fi
      GATE_REASON=
      if [ "$RELEASE_CI" = 1 ]; then
        # The CI wait limit and a permanent check failure release regardless of the worker's own activity, on
        # purpose, so worker_gate's activity checks are skipped here; resolve_start_mark is not, since a mark left
        # by a killed start is just as real on this path and the release below must not drop it blind.
        resolve_start_mark "$K" "$F" "$STAGE" "$IDLE_AGE" "$DRY"; MRC=$?
        [ "$MRC" = 1 ] && { unlock_claim; continue; }
      elif ! worker_gate "$K" "$F" "$STAGE" "$IDLE_AGE" "$DRY"; then
        unlock_claim; continue
      fi
      if [ $DRY = 1 ]; then
        if [ -n "$GATE_REASON" ]; then echo "WOULD release $K: stage $STAGE idle ${IDLE_AGE}m (limit ${LIMIT}m; $GATE_REASON)"
        else echo "WOULD release $K: stage $STAGE idle ${IDLE_AGE}m (limit ${LIMIT}m)"; fi
      else
        if [ -n "$GATE_REASON" ]; then
          release_needs_human "$K" "stage $STAGE made no progress for ${IDLE_AGE} minutes (limit ${LIMIT}); $GATE_REASON"
          echo "released $K: stage $STAGE idle ${IDLE_AGE}m ($GATE_REASON)"
        else
          release_needs_human "$K" "stage $STAGE made no progress for ${IDLE_AGE} minutes (limit ${LIMIT})"
          echo "released $K: stage $STAGE idle ${IDLE_AGE}m"
        fi
      fi
    elif [ "$DRAFT_QA" = 1 ]; then echo "ok $K: stage $STAGE, ${AGE}m of ${LIMIT}m (draft pull request PR $PR in QA)"
    else echo "ok $K: stage $STAGE, ${AGE}m of ${LIMIT}m"; fi
  else echo "ok $K: stage $STAGE, ${AGE}m of ${LIMIT}m"; fi
  unlock_claim
done
[ "$READ_FAILED" = 0 ] || exit 2
