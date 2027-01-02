#!/bin/bash
# release-holds.sh [--dry]   run by the health sweep right after approvals.sh, and by the intake sweep before it claims.
# For every active claim parked on a blocker (overlapPr, overlapIssue or blockerIssue), recheck whether that pull request
# merged or closed or that ticket is Done, Canceled or no longer active. When it settled, reserve a free global
# implementation slot. For an overlap hold, or a blocker hold once a plan exists (stage spec or dev), rerun
# bin/overlap.sh under the per-ticket claim lock and release the hold. If the gate passes, advance the stage and start
# the developer worker; if it exits 1 the claim stays held behind the new blocker; if it exits 2 leave the hold and log
# why. For a blocker hold recorded before a plan exists (any other stage, for example triage's "wait for DEV-271"),
# skip the gate and resume straight at the next non-skipped stage after the held one, starting that stage's worker
# with no human step. A blocker hold recorded at stage fix has no next stage, so the hold is cleared and the claim is
# left active at stage fix for bin/remediate.sh, which decides the next step itself (restarts the fix worker, waits
# on CI, continues the merge queue, starts a review, or reports a blocker it cannot fix).
# A blocker hold is never cleared before this decision runs, so a failed or interrupted release cannot leave an
# owner-decision hold behind. An owner-decision hold (onHold true with none of those three fields) is never touched,
# and a recorded wait (onHold true with waitingForPr or waitingForIssue) is never lifted either: it is parked with no
# automatic release so the owner or Factory Lead resumes it by hand.
# A failed worker start is reported and logged, its claim lock is released, and the claim is left active at its new
# stage with the hold already cleared for bin/recover.sh on the next sweep (stage fix is handled by bin/remediate.sh).
# An unknown start result (bin/run.sh exit 7 or an exit by signal, 128 or higher) keeps the claim active with nothing
# restored and no second worker started, because a worker may already be running.
. "$(dirname "$0")/lib.sh"
DRY=0; [ "$1" = "--dry" ] && DRY=1
FOUND=0
LOCK_HELD=0
CAP_LOCK_HELD=0
CAP_OWNER=""
CAP_ACTIVE=""
CAP_MAX=""
release_capacity() { # release the global capacity reservation held for the current claim, once
  [ "$CAP_LOCK_HELD" = 1 ] || return 0
  "$SF/bin/lock.sh" release capacity "$CAP_OWNER" || true
  CAP_LOCK_HELD=0
}
unlock_claim() { # release the per-ticket lock and any capacity reservation held for the current claim, once
  release_capacity
  [ "$LOCK_HELD" = 1 ] || return 0
  "$SF/bin/claimctl.sh" unlock "$K" "$LOCK_OWNER"
  LOCK_HELD=0
}
unlock_claim_if_ours() { # release the per-ticket claim lock only when this sweep still owns it
  "$SF/bin/claimctl.sh" unlock "$K" "$LOCK_OWNER"
}
read_capacity() { # sets CAP_ACTIVE and CAP_MAX; exits 1 when global counts or the limit cannot be read
  local out
  CAP_ACTIVE=""; CAP_MAX=""
  CAP_MAX=$(jq -r '.limits.maxConcurrentImplementations // 5' "$POL" 2>/dev/null) || return 1
  [[ "$CAP_MAX" =~ ^[0-9]+$ ]] || return 1
  out=$(FACTORY_PROJECT='' "$SF/bin/claimctl.sh" active --summary 2>/dev/null) || return 1
  CAP_ACTIVE=$(printf '%s\n' "$out" | awk -F'[ ,]+' '/^[0-9]+ active, [0-9]+ held$/{print $1; exit}')
  [[ "$CAP_ACTIVE" =~ ^[0-9]+$ ]]
}
model_role_for_stage() { # stage -> policy model role
  case "$1" in
    claimed|triage) echo triage;;
    architect) echo architect;;
    spec) echo spec-validator;;
    dev) echo developer;;
    qa) echo qa-validator;;
    review) echo code-reviewer;;
    fix) echo pr-maintenance;;
    *) echo developer;;
  esac
}
ERRF=$(mktemp "${TMPDIR:-/tmp}/release-holds-err.XXXXXX" 2>/dev/null) || ERRF="$TMP/release-holds-err.$$"
trap 'rm -f "$ERRF"' EXIT
if ! ACTIVE=$("$SF/bin/claimctl.sh" active); then
  echo "release-holds: cannot list active claims" >&2
  exit 2
fi
GLOBAL_ACTIVE_OK=1
if ! GLOBAL_ACTIVE=$(FACTORY_PROJECT='' "$SF/bin/claimctl.sh" active 2>/dev/null); then
  GLOBAL_ACTIVE=""
  GLOBAL_ACTIVE_OK=0
fi
for K in $ACTIVE; do
  LOCK_OWNER="release-holds-$K-$$"
  CLAIM_LOCK_OWNER="$LOCK_OWNER" "$SF/bin/claimctl.sh" lock "$K"; rc=$?
  if [ $rc -ne 0 ]; then
    [ $rc -eq 1 ] && echo "skip $K: claim busy (lock held)"
    continue
  fi
  LOCK_HELD=1
  F="$(claim_dir "$K")/state.json"
  KIND=$(hold_kind "$F")
  if [ "$KIND" = "none" ]; then unlock_claim; continue; fi
  FOUND=1
  if [ "$KIND" = "owner" ]; then echo "ok $K: parked on an owner decision"; unlock_claim; continue; fi
  if [ "$KIND" = "waiting-pr" ] || [ "$KIND" = "waiting-issue" ]; then
    echo "ok $K: parked waiting for $(hold_label "$F") (no automatic release)"
    unlock_claim; continue
  fi
  LABEL=$(hold_label "$F")
  STAGE=$(jq -r '.stage // empty' "$F")
  BKEY=""
  case "$KIND" in
    overlap-pr)
      PR=$(jq -r '.overlapPr // empty' "$F")
      CR=$(jq -r '.repo // empty' "$F")
      if [ -n "$CR" ] && [ "$CR" != "$REPO_GH" ]; then
        echo "skip $K: claim is for repo $CR, not $REPO_GH"
        unlock_claim; continue
      fi
      : > "$ERRF"
      if OUT=$(retry cr_view "$REPO_GH" "$PR" state 2>"$ERRF"); then
        PSTATE=$(printf '%s\n' "$OUT" | jq -r '.state // empty' 2>/dev/null)
      else
        PSTATE=""
      fi
      case "$PSTATE" in
        merged|closed) ;;
        open) echo "ok $K: waiting for $LABEL"; unlock_claim; continue;;
        *)
          REASON="cannot read state for PR $PR"
          DETAIL=$(head -n 1 "$ERRF" 2>/dev/null | tr -d '\r' | cut -c1-200)
          [ -n "$DETAIL" ] || DETAIL="unreadable state"
          echo "skip $K: $REASON ($DETAIL)"
          [ $DRY = 1 ] || log "$K" release-holds "skip: $REASON ($DETAIL)"
          unlock_claim; continue;;
      esac
      ;;
    overlap-issue|blocker)
      if [ "$KIND" = "blocker" ]; then
        BKEY=$(jq -r '.blockerIssue // empty' "$F")
        CHECK_LINEAR=1
      else
        BKEY=$(jq -r '.overlapIssue // empty' "$F")
        CHECK_LINEAR=0
        if [ "$GLOBAL_ACTIVE_OK" = 1 ]; then
          # Dependency holds are global: the blocking ticket may be active in another repository.
          if printf '%s\n' "$GLOBAL_ACTIVE" | grep -qxF "$BKEY"; then CHECK_LINEAR=1; fi
        else
          # Cannot tell whether a blocking claim remains anywhere; verify Linear state instead of settling.
          CHECK_LINEAR=1
        fi
      fi
      if [ "$CHECK_LINEAR" = 1 ]; then
        : > "$ERRF"
        if OUT=$(retry orca linear issue "$BKEY" --json 2>"$ERRF"); then
          BSTATE=$(printf '%s\n' "$OUT" | jq -r '(.result.issue.state | if type=="object" then .name else . end) // empty' 2>/dev/null)
        else
          BSTATE=""
        fi
        case "$BSTATE" in
          Done|Canceled) ;;
          ""|null)
            REASON="cannot read Linear issue $BKEY"
            DETAIL=$(head -n 1 "$ERRF" 2>/dev/null | tr -d '\r' | cut -c1-200)
            [ -n "$DETAIL" ] || DETAIL="unreadable state"
            echo "skip $K: $REASON ($DETAIL)"
            [ $DRY = 1 ] || log "$K" release-holds "skip: $REASON ($DETAIL)"
            unlock_claim; continue;;
          *) echo "ok $K: waiting for $LABEL"; unlock_claim; continue;;
        esac
      fi
      ;;
  esac
  if [ "$KIND" = "blocker" ]; then
    GATE=1
    if [ "$STAGE" != "spec" ] && [ "$STAGE" != "dev" ]; then GATE=0; fi
    if [ "$GATE" = 1 ]; then
      W=$(worktree_of "$K")
      if [ -z "$W" ] || [ ! -r "$W/FACTORY_PLAN.md" ]; then GATE=0; fi
    fi
  fi
  # Never lift a hold and start a worker for a ticket that is already Done or Canceled.
  # Leave the claim for cleanup/finish and fail closed when the state cannot be read.
  : > "$ERRF"
  if OUT=$(retry orca linear issue "$K" --json 2>"$ERRF"); then
    OWNSTATE=$(printf '%s\n' "$OUT" | jq -r '(.result.issue.state | if type=="object" then .name else . end) // empty' 2>/dev/null)
  else
    OWNSTATE=""
  fi
  case "$OWNSTATE" in
    Done|Canceled)
      echo "skip $K: ticket is $OWNSTATE, leaving the claim for cleanup/finish"
      [ $DRY = 1 ] || log "$K" release-holds "skip: ticket is $OWNSTATE, leaving the claim for cleanup/finish"
      unlock_claim; continue;;
    ""|null)
      REASON="cannot read Linear issue $K"
      DETAIL=$(head -n 1 "$ERRF" 2>/dev/null | tr -d '\r' | cut -c1-200)
      [ -n "$DETAIL" ] || DETAIL="unreadable state"
      echo "skip $K: $REASON ($DETAIL)"
      [ $DRY = 1 ] || log "$K" release-holds "skip: $REASON ($DETAIL)"
      unlock_claim; continue;;
  esac
  # A released claim returns to the active implementation slots; reserve one globally
  # before lifting the hold so two settled claims (or two repository sweeps) cannot
  # both pass the cap. With no slot free the claim stays parked for a later sweep.
  if [ $DRY = 1 ]; then
    if ! read_capacity; then
      echo "skip $K: cannot read global implementation capacity"
      unlock_claim; continue
    fi
    if [ "$CAP_ACTIVE" -ge "$CAP_MAX" ]; then
      echo "ok $K: waiting for a free implementation slot ($CAP_ACTIVE active, limit $CAP_MAX)"
      unlock_claim; continue
    fi
  else
    CAP_OWNER="release-holds-$K-$$"
    CAP_WAIT="${RELEASE_CAPACITY_WAIT:-10}"
    [ "${GH_TRY_FAST:-0}" = 1 ] && CAP_WAIT="${RELEASE_CAPACITY_WAIT:-2}"
    CAP_END=$(( $(now_epoch) + CAP_WAIT ))
    CAP_OK=0
    until [ "$CAP_OK" = 1 ] || [ "$(now_epoch)" -ge "$CAP_END" ]; do
      if "$SF/bin/lock.sh" acquire capacity "$CAP_OWNER" 5; then
        CAP_OK=1
      else
        sleep 0.2 2>/dev/null || sleep 1
      fi
    done
    if [ "$CAP_OK" != 1 ]; then
      echo "skip $K: capacity lock busy (another release sweep is reserving a slot); retry next sweep"
      unlock_claim; continue
    fi
    CAP_LOCK_HELD=1
    if ! read_capacity; then
      echo "skip $K: cannot read global implementation capacity"
      log "$K" release-holds "skip: cannot read global implementation capacity"
      unlock_claim; continue
    fi
    if [ "$CAP_ACTIVE" -ge "$CAP_MAX" ]; then
      echo "ok $K: waiting for a free implementation slot ($CAP_ACTIVE active, limit $CAP_MAX)"
      unlock_claim; continue
    fi
  fi
  if [ "$KIND" = "blocker" ] && [ "$GATE" = 0 ]; then
    claim_skip_list "$K" "$F"
    NEXT=$(next_stage "$STAGE" "$K")
    if [ $DRY = 1 ]; then
      if [ -n "$NEXT" ]; then
        echo "WOULD release $K: $LABEL settled (resume stage $NEXT)"
      elif [ "$STAGE" = "fix" ]; then
        echo "WOULD release $K: $LABEL settled (stage fix handed to bin/remediate.sh)"
      else
        echo "WOULD release $K: $LABEL settled (resume stage $STAGE)"
      fi
      unlock_claim; continue
    fi
    # A manual or Factory Lead retry of bin/run.sh (which does not check onHold itself) can leave a
    # startInProgress mark on an on-hold claim, the only way one gets there at all, since the automated
    # sweeps that would otherwise start a worker all skip an on-hold claim; the set-stage call below
    # drops that mark unconditionally, the same gap bin/merge.sh and bin/review-stage.sh start already
    # guard against. Probe it first, before touching onHold or blockerIssue, the same as merge.sh
    # probes before anything else: a live or unreadable mark must leave the whole hold untouched, not
    # just the stage.
    if [ -n "$NEXT" ]; then
      start_mark_guard "$K" release-holds || { unlock_claim; continue; }
    fi
    # Clear onHold first so an interrupted clear cannot leave onHold true with no
    # blocker field, which hold_kind would read as an owner-decision hold.
    if ! "$SF/bin/claimctl.sh" set-field "$K" onHold false; then
      echo "skip $K: cannot clear hold"
      log "$K" release-holds "skip: cannot clear hold"
      unlock_claim; continue
    fi
    if ! "$SF/bin/claimctl.sh" set-field "$K" blockerIssue null; then
      echo "skip $K: cannot clear blockerIssue"
      log "$K" release-holds "skip: cannot clear blockerIssue"
      unlock_claim; continue
    fi
    if [ -z "$NEXT" ]; then
      if [ "$STAGE" = "fix" ]; then
        # Stage fix is handled by bin/remediate.sh, which decides the next step itself.
        log "$K" release-holds "released: $LABEL settled, stage fix is handled by bin/remediate.sh"
        echo "released $K: $LABEL settled, stage fix is handled by bin/remediate.sh"
      else
        # STAGE is not a recognised pipeline stage: fall back to resuming the recorded
        # stage itself, as recover.sh would.
        log "$K" release-holds "released: $LABEL settled, resume stage $STAGE"
        echo "released $K: $LABEL settled, resume stage $STAGE"
      fi
      unlock_claim; continue
    fi
    # Triage sets a blocker hold only after it already decided PROCEED, so the ticket
    # resumes at the next non-skipped stage (architect, after triage) instead of rerunning
    # the held stage: no gate applies here since no plan exists yet to compare for overlap.
    ROLE=$(model_role_for_stage "$NEXT")
    MODEL=$(jq -r --arg r "$ROLE" '.models[$r][0] // .models.developer[0] // empty' "$POL")
    "$SF/bin/claimctl.sh" set-stage "$K" "$NEXT"
    log "$K" release-holds "released: $LABEL settled, next stage $NEXT"
    echo "released $K: $LABEL settled, starting $NEXT"
    release_capacity
    LOCK_HELD=0
    RUN_SH_LOCK_OWNER="$LOCK_OWNER" "$SF/bin/run.sh" "$K" "$NEXT" "$MODEL"; RRC=$?
    if [ "$RRC" = 5 ]; then
      # Safety net: the real bin/run.sh already releases the handed-over lock on its exit 5 paths;
      # this owner-checked unlock only clears a lock left behind by a stub or a death before that trap.
      unlock_claim_if_ours
      log "$K" release-holds "skip: stage $NEXT busy; bin/recover.sh retries it on the next sweep"
      echo "skip $K: stage $NEXT busy; bin/recover.sh retries it on the next sweep"
    elif [ "$RRC" = 6 ]; then
      "$SF/bin/claimctl.sh" set-field "$K" onHold true
      log "$K" release-holds "stage $NEXT at the review round limit; no worker started (owner question open)"
      echo "skip $K: stage $NEXT at the review round limit (owner question open); retry after bin/findings.sh resume $K"
    elif [ "$RRC" = 10 ]; then
      unlock_claim_if_ours
      log "$K" release-holds "skip: stage $NEXT handled by the plan size check (no worker started)"
      echo "skip $K: stage $NEXT handled by the plan size check (no worker started)"
    elif start_rc_unknown "$RRC"; then
      if [ "$RRC" = 7 ]; then
        log "$K" release-holds "stage $NEXT start result unknown; leaving the claim active for the next sweep"
        echo "skip $K: stage $NEXT start result unknown (worker may be running); leaving the claim active for the next sweep"
      else
        log "$K" release-holds "stage $NEXT start result unknown (killed by signal, exit $RRC; worker may be running); leaving the claim active for the next sweep"
        echo "skip $K: stage $NEXT start result unknown (killed by signal, exit $RRC; worker may be running); leaving the claim active for the next sweep"
      fi
    elif [ "$RRC" != 0 ]; then
      unlock_claim_if_ours
      log "$K" release-holds "skip: $LABEL settled, stage $NEXT did not start a worker (bin/recover.sh retries it next sweep)"
      echo "skip $K: $LABEL settled, stage $NEXT did not start a worker (bin/recover.sh retries it next sweep)"
    fi
    continue
  fi
  if [ $DRY = 1 ]; then
    echo "WOULD release $K: $LABEL settled, rerun overlap gate"
    unlock_claim; continue
  fi
  : > "$ERRF"
  "$SF/bin/overlap.sh" "$K" >/dev/null 2>"$ERRF"; GRC=$?
  case "$GRC" in
    0)
      # Same mark check as the blocker-hold branch above, and for the same reason: probe before
      # touching onHold, blockerIssue or anything else, since the set-stage call below always runs
      # in this branch and would otherwise drop a live or unreadable mark blind.
      start_mark_guard "$K" release-holds || { unlock_claim; continue; }
      if [ "$KIND" = "blocker" ]; then
        # overlap.sh leaves a blocker hold alone on exit 0. Lift onHold before clearing
        # blockerIssue so a failure between the calls can never produce an owner hold.
        if ! "$SF/bin/claimctl.sh" set-field "$K" onHold false; then
          echo "skip $K: cannot clear hold"
          log "$K" release-holds "skip: cannot clear hold"
          unlock_claim; continue
        fi
        if ! "$SF/bin/claimctl.sh" set-field "$K" blockerIssue null; then
          echo "skip $K: cannot clear blockerIssue"
          log "$K" release-holds "skip: cannot clear blockerIssue"
          unlock_claim; continue
        fi
      elif [ "$(jq -r '.onHold // false' "$F")" = "true" ]; then
        if ! "$SF/bin/claimctl.sh" set-field "$K" onHold false; then
          echo "skip $K: cannot clear hold"
          log "$K" release-holds "skip: cannot clear hold"
          unlock_claim; continue
        fi
      fi
      claim_skip_list "$K" "$F"
      NEXT=$(next_stage "$STAGE" "$K")
      if [ "$STAGE" = "dev" ] || [ -z "$NEXT" ]; then NEXT=dev; fi
      ROLE=$(model_role_for_stage "$NEXT")
      MODEL=$(jq -r --arg r "$ROLE" '.models[$r][0] // .models.developer[0] // empty' "$POL")
      "$SF/bin/claimctl.sh" set-stage "$K" "$NEXT"
      log "$K" release-holds "released: $LABEL settled, next stage $NEXT"
      echo "released $K: $LABEL settled, starting $NEXT"
      release_capacity
      LOCK_HELD=0
      RUN_SH_LOCK_OWNER="$LOCK_OWNER" "$SF/bin/run.sh" "$K" "$NEXT" "$MODEL"; RRC=$?
      if [ "$RRC" = 5 ]; then
        # Safety net: the real bin/run.sh already releases the handed-over lock on its exit 5 paths;
        # this owner-checked unlock only clears a lock left behind by a stub or a death before that trap.
        unlock_claim_if_ours
        log "$K" release-holds "skip: stage $NEXT busy; bin/recover.sh retries it on the next sweep"
        echo "skip $K: stage $NEXT busy; bin/recover.sh retries it on the next sweep"
      elif [ "$RRC" = 6 ]; then
        "$SF/bin/claimctl.sh" set-field "$K" onHold true
        log "$K" release-holds "stage $NEXT at the review round limit; no worker started (owner question open)"
        echo "skip $K: stage $NEXT at the review round limit (owner question open); retry after bin/findings.sh resume $K"
      elif [ "$RRC" = 10 ]; then
        unlock_claim_if_ours
        log "$K" release-holds "skip: stage $NEXT handled by the plan size check (no worker started)"
        echo "skip $K: stage $NEXT handled by the plan size check (no worker started)"
      elif start_rc_unknown "$RRC"; then
        if [ "$RRC" = 7 ]; then
          log "$K" release-holds "stage $NEXT start result unknown; leaving the claim active for the next sweep"
          echo "skip $K: stage $NEXT start result unknown (worker may be running); leaving the claim active for the next sweep"
        else
          log "$K" release-holds "stage $NEXT start result unknown (killed by signal, exit $RRC; worker may be running); leaving the claim active for the next sweep"
          echo "skip $K: stage $NEXT start result unknown (killed by signal, exit $RRC; worker may be running); leaving the claim active for the next sweep"
        fi
      elif [ "$RRC" != 0 ]; then
        unlock_claim_if_ours
        log "$K" release-holds "skip: $LABEL settled, stage $NEXT did not start a worker (bin/recover.sh retries it next sweep)"
        echo "skip $K: $LABEL settled, stage $NEXT did not start a worker (bin/recover.sh retries it next sweep)"
      fi
      ;;
    1)
      if [ "$KIND" = "blocker" ]; then
        # The gate already recorded the new overlap hold; drop the stale blocker field.
        if ! "$SF/bin/claimctl.sh" set-field "$K" blockerIssue null; then
          echo "skip $K: cannot clear stale blockerIssue"
          log "$K" release-holds "skip: cannot clear stale blockerIssue"
          unlock_claim; continue
        fi
      fi
      NEWLABEL=$(hold_label "$F")
      echo "held $K: now waiting for $NEWLABEL"
      log "$K" release-holds "re-held: now waiting for $NEWLABEL"
      unlock_claim
      ;;
    *)
      REASON=$(grep -m 1 '^overlap:' "$ERRF" 2>/dev/null | tr -d '\r' | cut -c1-200)
      [ -n "$REASON" ] || REASON=$(head -n 1 "$ERRF" 2>/dev/null | tr -d '\r' | cut -c1-200)
      [ -n "$REASON" ] || REASON="overlap.sh exited $GRC"
      echo "skip $K: gate could not decide ($REASON)"
      log "$K" release-holds "skip: gate could not decide ($REASON)"
      unlock_claim
      ;;
  esac
done
[ $FOUND = 0 ] && echo "no held claims"
exit 0
