#!/bin/bash
# release-holds.sh [--dry]   run by the health sweep right after approvals.sh.
# For every active claim parked on a blocker (overlapPr, overlapIssue or blockerIssue), recheck whether that pull request
# merged or closed or that ticket is Done, Canceled or no longer active. When it settled, rerun bin/overlap.sh under the
# per-ticket claim lock and release the hold. If the gate passes, advance the stage and start the developer worker; if it
# exits 1 the claim stays held behind the new blocker; if it exits 2 leave the hold and log why. An owner-decision hold
# (onHold true with none of those three fields) is never touched.
. "$(dirname "$0")/lib.sh"
DRY=0; [ "$1" = "--dry" ] && DRY=1
FOUND=0
LOCK_HELD=0
unlock_claim() { # release the per-ticket lock held for the current claim, once
  [ "$LOCK_HELD" = 1 ] || return 0
  "$SF/bin/claimctl.sh" unlock "$K"
  LOCK_HELD=0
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
ACTIVE=$("$SF/bin/claimctl.sh" active)
for K in $ACTIVE; do
  "$SF/bin/claimctl.sh" lock "$K"; rc=$?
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
        if printf '%s\n' "$ACTIVE" | grep -qxF "$BKEY"; then CHECK_LINEAR=1; fi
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
    if [ "$GATE" = 0 ]; then
      if [ $DRY = 1 ]; then
        echo "WOULD release $K: $LABEL settled (resume stage $STAGE)"
      else
        "$SF/bin/claimctl.sh" set-field "$K" blockerIssue null
        "$SF/bin/claimctl.sh" set-field "$K" onHold false
        log "$K" release-holds "released: $LABEL settled, resume stage $STAGE"
        echo "released $K: $LABEL settled, resume stage $STAGE"
      fi
      unlock_claim; continue
    fi
  fi
  if [ $DRY = 1 ]; then
    echo "WOULD release $K: $LABEL settled, rerun overlap gate"
    unlock_claim; continue
  fi
  if [ "$KIND" = "blocker" ]; then
    "$SF/bin/claimctl.sh" set-field "$K" blockerIssue null
  fi
  : > "$ERRF"
  "$SF/bin/overlap.sh" "$K" >/dev/null 2>"$ERRF"; GRC=$?
  case "$GRC" in
    0)
      if [ "$(jq -r '.onHold // false' "$F")" = "true" ]; then
        "$SF/bin/claimctl.sh" set-field "$K" onHold false
      fi
      resolve_skip_list
      NEXT=$(next_stage "$STAGE")
      if [ "$STAGE" = "dev" ] || [ -z "$NEXT" ]; then NEXT=dev; fi
      ROLE=$(model_role_for_stage "$NEXT")
      MODEL=$(jq -r --arg r "$ROLE" '.models[$r][0] // .models.developer[0] // empty' "$POL")
      "$SF/bin/claimctl.sh" set-stage "$K" "$NEXT"
      log "$K" release-holds "released: $LABEL settled, next stage $NEXT"
      echo "released $K: $LABEL settled, starting $NEXT"
      unlock_claim
      "$SF/bin/run.sh" "$K" "$NEXT" "$MODEL"; RRC=$?
      [ "$RRC" = 5 ] && echo "skip $K: stage $NEXT busy (per-ticket claim lock held); retry next sweep"
      ;;
    1)
      NEWLABEL=$(hold_label "$F")
      echo "held $K: now waiting for $NEWLABEL"
      log "$K" release-holds "re-held: now waiting for $NEWLABEL"
      unlock_claim
      ;;
    *)
      REASON=$(grep -m 1 '^overlap:' "$ERRF" 2>/dev/null | tr -d '\r' | cut -c1-200)
      [ -n "$REASON" ] || REASON=$(head -n 1 "$ERRF" 2>/dev/null | tr -d '\r' | cut -c1-200)
      [ -n "$REASON" ] || REASON="overlap.sh exited $GRC"
      if [ "$KIND" = "blocker" ] && [ -n "$BKEY" ]; then
        "$SF/bin/claimctl.sh" set-field "$K" blockerIssue "$BKEY"
      fi
      echo "skip $K: gate could not decide ($REASON)"
      log "$K" release-holds "skip: gate could not decide ($REASON)"
      unlock_claim
      ;;
  esac
done
[ $FOUND = 0 ] && echo "no held claims"
exit 0
