#!/bin/bash
# watchdog.sh [--dry]   any active claim with no progress in one stage for longer than limits.stageTimeoutMinutes
# (default 45) gets: live worker stopped, needs-human label, Linear comment, issue back to $RESET_STATE (default Todo), claim released.
# The stage awaiting-approval never times out: the factory is waiting for the owner, not stuck.
# A claim with onHold true is also exempt: it is parked on an owner decision raised through an item.
# A claim with reviewWaitUntil is never released: on each sweep watchdog.sh reruns merge.sh in the background so it can
# park the PR as soon as the listed reviews settle, or on timeout with the missing reviews named. The deadline is already
# pinned per head on the claim, so these rechecks cannot extend it. Never release such a claim as needs-human.
# Progress means a stage change or a heartbeat (the merge queue heartbeats while it waits on CI).
# Pending checks heartbeat the claim only up to limits.ciWaitMaxMinutes (default 60) from the PR head push time
# (or from ciWaitStartedAt when the push time cannot be read); past that bound the claim is released as a stall.
. "$(dirname "$0")/lib.sh"
DRY=0; [ "$1" = "--dry" ] && DRY=1
LIMIT=$(policy '.limits.stageTimeoutMinutes // 45')
CI_WAIT_MAX=$(policy '.limits.ciWaitMaxMinutes // 60')
release_needs_human() { # KEY REASON
  local K=$1 REASON=$2 D
  D=$(jq -r '.dispatchId // empty' "$(claim_dir "$K")/state.json")
  [ -n "$D" ] && orca orchestration worker-stop --dispatch "$D" --json >/dev/null 2>&1
  retry orca linear label add "$K" --label needs-human >/dev/null 2>&1
  retry orca linear comment add "$K" --body "Factory watchdog: $REASON. The claim is released and the issue is back in $RESET_STATE with needs-human for a person to look at. Authored by AI" >/dev/null 2>&1
  [ "$(jq -r '.kind // "impl"' "$(claim_dir "$K")/state.json")" = idea ] || retry orca linear status set "$K" --to "$RESET_STATE" >/dev/null 2>&1   # idea tickets keep their state
  "$SF/bin/claimctl.sh" release "$K" released
  log "$K" watchdog "released with needs-human: $REASON"
}
LOCK_HELD=0
unlock_claim() { # release the per-ticket lock held for the current claim, once
  [ "$LOCK_HELD" = 1 ] || return 0
  "$SF/bin/claimctl.sh" unlock "$K"
  LOCK_HELD=0
}
for K in $("$SF/bin/claimctl.sh" active all); do
  "$SF/bin/claimctl.sh" lock "$K"; rc=$?
  if [ $rc -ne 0 ]; then
    [ $rc -eq 1 ] && echo "skip $K: claim busy (lock held)"
    continue
  fi
  LOCK_HELD=1
  F="$(claim_dir "$K")/state.json"
  SINCE=$(progress_since "$F")
  AGE=$(( ( $(now_epoch) - $(iso_to_epoch "$SINCE") ) / 60 ))
  STAGE=$(jq -r .stage "$F")
  if [ "$STAGE" = "awaiting-approval" ]; then echo "ok $K: awaiting owner merge approval (no timeout)"; unlock_claim; continue; fi
  if [ "$(jq -r '.onHold // false' "$F")" = "true" ]; then echo "ok $K: parked on owner decision (no timeout)"; unlock_claim; continue; fi
  RWU=$(jq -r '.reviewWaitUntil // empty' "$F")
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
  if [ "$AGE" -gt "$LIMIT" ]; then
    PR=$(jq -r '.prNumber // empty | select(type=="number")' "$F" 2>/dev/null)
    if ! [[ "$PR" =~ ^[0-9]+$ ]]; then
      LIST_RC=0
      PR_LIST=$(retry cr_list "$REPO_GH" number,state --head "factory/$K" --state open 2>/dev/null) || LIST_RC=$?
      if [ "$LIST_RC" -ne 0 ] || { [ -n "$PR_LIST" ] && ! printf '%s' "$PR_LIST" | jq -e 'type=="array"' >/dev/null 2>&1; }; then
        REASON="stage $STAGE idle ${AGE}m but open PR list for factory/$K could not be read, not released"
        echo "skip $K: $REASON"
        log "$K" watchdog "$REASON"
        unlock_claim; continue
      fi
      PR=$(printf '%s' "$PR_LIST" | jq -r '.[0].number // empty' 2>/dev/null) || PR=""
    fi
    if [[ "$PR" =~ ^[0-9]+$ ]]; then
      PUSHED=$(retry cr_head_pushed "$REPO_GH" "$PR" 2>/dev/null) || PUSHED=""
      PUSHED_EPOCH=""
      [ -n "$PUSHED" ] && PUSHED_EPOCH=$(iso_to_epoch "$(printf '%s\n' "$PUSHED" | head -n1 | tr -d '\r')")
      if [ -n "$PUSHED_EPOCH" ]; then
        PUSH_AGE=$(( ( $(now_epoch) - PUSHED_EPOCH ) / 60 ))
        if [ "$PUSH_AGE" -le "$LIMIT" ]; then
          REASON="stage $STAGE, PR $PR pushed ${PUSH_AGE}m ago, not released"
          echo "ok $K: $REASON"
          log "$K" watchdog "$REASON"
          unlock_claim; continue
        fi
      fi
      CHECKS_RC=0
      CHECKS=$(retry cr_checks "$REPO_GH" "$PR" 2>/dev/null) || CHECKS_RC=$?
      if [ "$CHECKS_RC" -ne 0 ] || ! printf '%s' "$CHECKS" | jq -e 'type=="array"' >/dev/null 2>&1; then
        REASON="stage $STAGE idle ${AGE}m but PR $PR checks could not be read, not released"
        echo "skip $K: $REASON"
        log "$K" watchdog "$REASON"
        unlock_claim; continue
      fi
      RUNNING=$(printf '%s' "$CHECKS" | jq '[.[] | select(.state=="pending")] | length' 2>/dev/null)
      if [[ "$RUNNING" =~ ^[0-9]+$ ]] && [ "$RUNNING" -gt 0 ]; then
        WAIT_EPOCH="$PUSHED_EPOCH"
        if [ -z "$WAIT_EPOCH" ]; then
          WAIT_EPOCH=$(iso_to_epoch "$(jq -r '.ciWaitStartedAt // empty' "$F" 2>/dev/null)")
          if [ -z "$WAIT_EPOCH" ]; then
            WAIT_EPOCH=$(now_epoch)
            [ $DRY = 1 ] || "$SF/bin/claimctl.sh" set-field "$K" ciWaitStartedAt "$(date -u +%FT%TZ)"
          fi
        fi
        CI_AGE=$(( ( $(now_epoch) - WAIT_EPOCH ) / 60 ))
        if [ "$CI_AGE" -le "$CI_WAIT_MAX" ]; then
          REASON="stage $STAGE waiting on CI for PR $PR ($RUNNING checks running), not released"
          echo "ok $K: $REASON"
          log "$K" watchdog "$REASON"
          [ $DRY = 1 ] || "$SF/bin/claimctl.sh" heartbeat "$K"
          unlock_claim; continue
        fi
        # CI wait limit exceeded: stop heartbeating and fall through to release.
      elif [[ "$RUNNING" =~ ^[0-9]+$ ]] && jq -e 'has("ciWaitStartedAt")' "$F" >/dev/null 2>&1; then
        [ $DRY = 1 ] || "$SF/bin/claimctl.sh" set-field "$K" ciWaitStartedAt null
      fi
    fi
    if [ $DRY = 1 ]; then echo "WOULD release $K: stage $STAGE idle ${AGE}m (limit ${LIMIT}m)"
    else release_needs_human "$K" "stage $STAGE made no progress for ${AGE} minutes (limit ${LIMIT})"; echo "released $K: stage $STAGE idle ${AGE}m"; fi
  else echo "ok $K: stage $STAGE, ${AGE}m of ${LIMIT}m"; fi
  unlock_claim
done
