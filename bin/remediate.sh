#!/bin/bash
# remediate.sh [--dry]   Deterministic pull request remediation. Walks the open factory/<KEY> pull requests of the
# current project and, for each one whose only blocker is fixable (an unresolved review thread, a conflict with the
# base branch, a changes-requested review from someone other than the factory account, or a stale factory review or
# owner approval after a head change) and that has no live worker and no pr-<N> lock, starts one pr-maintenance fix
# worker under the pr-<N> lock. The start counts one round against limits.maxRemediationAttempts. A claim whose
# attempts are used up, that is parked on an owner decision, or whose ticket or pull request carries an owner-only
# hold label, is left with the owner instead (one Linear comment and label, never a second one).
# Exit codes: 0 for every reported, started, asked or skipped item. 2 only when the script itself cannot run.
. "$(dirname "$0")/lib.sh"
DRY=0; [ "$1" = "--dry" ] && DRY=1
MAXA=$(policy '.limits.maxRemediationAttempts // 3')
FIX_MODEL=$(policy '.models["pr-maintenance"][0]')
CLAIM_STATE=$(policy '.linear.claimState // "In Progress"')
LOCK_HELD=0
K=""
unlock_claim() { # release the per-ticket lock held for the current claim, once
  [ "$LOCK_HELD" = 1 ] || return 0
  "$SF/bin/claimctl.sh" unlock "$K"
  LOCK_HELD=0
}
live() { worker_live "$1"; }
ask_owner() { # KEY PR BLOCKER ATTEMPTS
  local k=$1 pr=$2 blocker=$3 a=$4 url
  if [ "$DRY" = 1 ]; then echo "WOULD ask the owner for $k: $a of $MAXA fix attempts used, blocker: $blocker"; return 0; fi
  url=$(change_request_url "$pr")
  retry orca linear label add "$k" --label needs-human >/dev/null 2>&1
  retry orca linear comment add "$k" --body "Factory remediation: pull request $url is blocked by $blocker and $a of $MAXA fix attempts have already been used. A person needs to look at this. Authored by AI" >/dev/null 2>&1
  "$SF/bin/claimctl.sh" set-field "$k" ownerAskedAt "$(date -u +%FT%TZ)"
  log "$k" remediate "left with the owner: $a of $MAXA fix attempts used, blocker: $blocker"
  echo "asked the owner for $k: PR $pr blocker $blocker ($a of $MAXA fix attempts used)"
}
LIST_RC=0
if [ "$FORGE" = gitlab ]; then
  # forge_gitlab_list treats --limit as a single-page cap, not a total count: omit it so every page of open
  # merge requests is read, the same split prechecks/precheck-health.sh uses.
  RAW=$(retry cr_list "$REPO_GH" number,headBranch,labels,mergeable,title --state open 2>&1) || LIST_RC=$?
else
  RAW=$(retry cr_list "$REPO_GH" number,headBranch,labels,mergeable,title --state open --limit 100 2>&1) || LIST_RC=$?
fi
if [ "$LIST_RC" -ne 0 ]; then
  REASON="could not list open pull requests for $REPO_GH: $(printf '%s' "$RAW" | head -c 300 | tr '\n' ' ')"
  echo "skip: $REASON"; log "" remediate "$REASON"
  exit 0
fi
if ! printf '%s' "$RAW" | jq -e 'type=="array"' >/dev/null 2>&1; then
  REASON="pull request list for $REPO_GH is not an array"
  echo "skip: $REASON"; log "" remediate "$REASON"
  exit 0
fi
COUNT=$(printf '%s' "$RAW" | jq 'length')
if [ "$FORGE" != gitlab ] && [ "$COUNT" -ge 100 ]; then
  echo "note: the pull request list for $REPO_GH reached the 100 cap, it may be incomplete"
  log "" remediate "pull request list for $REPO_GH reached the 100 cap, may be incomplete"
fi
STARTED=""
i=0
while [ "$i" -lt "$COUNT" ]; do
  ROW=$(printf '%s' "$RAW" | jq -c --argjson i "$i" '.[$i]')
  i=$((i+1))
  BR=$(printf '%s' "$ROW" | jq -r '.headBranch // empty')
  case "$BR" in factory/*) ;; *) continue;; esac
  K=${BR#factory/}
  [[ "$K" =~ ^[A-Za-z0-9]+-[0-9]+$ ]] || continue
  PR=$(printf '%s' "$ROW" | jq -r '.number // empty')
  [[ "$PR" =~ ^[0-9]+$ ]] || continue
  LABELS=$(printf '%s' "$ROW" | jq -r '(.labels // [])[]' 2>/dev/null)
  if printf '%s\n' "$LABELS" | grep -qxE 'needs-human|security'; then
    echo "report $K PR $PR: labeled needs-human or security"
    continue
  fi
  case " $STARTED " in *" $PR "*) echo "report $K PR $PR: already started in this run"; continue;; esac
  F="$(claim_dir "$K")/state.json"
  if [ ! -f "$F" ]; then
    echo "report $K PR $PR: no claim directory, the normal pipeline does not own this pull request"
    continue
  fi
  "$SF/bin/claimctl.sh" lock "$K"; rc=$?
  if [ $rc -ne 0 ]; then
    [ $rc -eq 1 ] && echo "skip $K PR $PR: claim busy (lock held)"
    continue
  fi
  LOCK_HELD=1
  STAGE=$(jq -r .stage "$F")
  case "$STAGE" in
    done|claimed|triage|architect|spec|dev|qa)
      echo "report $K PR $PR: claim stage $STAGE, the normal pipeline owns it"; unlock_claim; continue;;
  esac
  if [ "$(jq -r '.onHold // false' "$F")" = "true" ]; then
    echo "report $K PR $PR: parked on an owner decision"; unlock_claim; continue
  fi
  if [ -n "$(jq -r '.ownerAskedAt // empty' "$F")" ]; then
    echo "report $K PR $PR: already with the owner"; unlock_claim; continue
  fi
  D=$(jq -r '.dispatchId // empty' "$F")
  if live "$D"; then
    echo "report $K PR $PR: worker $D is live"; unlock_claim; continue
  fi
  if "$SF/bin/lock.sh" show "pr-$PR" >/dev/null 2>&1; then
    echo "report $K PR $PR: the pr-$PR lock is held"; unlock_claim; continue
  fi
  LJ=$(retry orca linear issue "$K" --json 2>/dev/null)
  if ! printf '%s' "$LJ" | jq -e '.result.issue.identifier' >/dev/null 2>&1; then
    echo "skip $K PR $PR: could not read the Linear labels of $K"
    log "$K" remediate "could not read the Linear labels of $K, skipping PR $PR"
    unlock_claim; continue
  fi
  LLABELS=$(printf '%s' "$LJ" | jq -r '.result.issue.labels[]?.name // empty')
  if printf '%s\n' "$LLABELS" | grep -qxE 'needs-human|security'; then
    echo "report $K PR $PR: owner-only hold (Linear ticket label)"; unlock_claim; continue
  fi
  # Blockers, cheapest and most specific first. Failing CI is never a trigger here (bin/recover.sh and the ci_failed
  # event already own it); it is not read at all.
  BLOCKERS=()
  THR=$(retry cr_unresolved_threads "$REPO_GH" "$PR" 2>/dev/null); THRRC=$?
  if [ $THRRC -ne 0 ] || ! [[ "$THR" =~ ^[0-9]+$ ]]; then
    echo "skip $K PR $PR: could not read the unresolved review threads"
    log "$K" remediate "could not read the unresolved review threads of PR $PR, skipping"
    unlock_claim; continue
  fi
  [ "$THR" -gt 0 ] && BLOCKERS+=("$THR unresolved review thread(s)")
  MERGEABLE=$(printf '%s' "$ROW" | jq -r '.mergeable // empty')
  [ "$MERGEABLE" = conflict ] && BLOCKERS+=("a conflict with the base branch")
  REVS=$(retry cr_latest_reviews "$REPO_GH" "$PR" 2>/dev/null)
  if [ -n "$REVS" ] && [ "$REVS" != "[]" ] && printf '%s' "$REVS" | jq -e 'type=="array"' >/dev/null 2>&1; then
    ME=$(retry cr_whoami "$REPO_GH" 2>/dev/null)
    if [ -n "$ME" ]; then
      CR_BLOCKED_BY=$(printf '%s' "$REVS" | jq -r --arg me "$ME" '[.[] | select(.state=="CHANGES_REQUESTED" and .login!=$me) | .login] | unique | join(", ")')
      [ -n "$CR_BLOCKED_BY" ] && BLOCKERS+=("changes requested by $CR_BLOCKED_BY")
    fi
  fi
  if [ "$DRY" = 1 ]; then CA_OUT=$("$SF/bin/clear-approval.sh" --dry "$K" "$PR" 2>&1)
  else CA_OUT=$("$SF/bin/clear-approval.sh" "$K" "$PR" 2>&1)
  fi
  if printf '%s\n' "$CA_OUT" | grep -qE '^(voided|cleared) |^WOULD (void|clear) '; then
    BLOCKERS+=("a stale factory review or owner approval after a head change")
  fi
  if [ "${#BLOCKERS[@]}" -eq 0 ]; then
    echo "report $K PR $PR: no fixable blocker"; unlock_claim; continue
  fi
  BLOCKER_DESC=$(IFS='; '; echo "${BLOCKERS[*]}")
  ATTEMPTS=$(jq -r '.attempts // 0' "$F")
  if [ "$ATTEMPTS" -ge "$MAXA" ]; then
    ask_owner "$K" "$PR" "$BLOCKER_DESC" "$ATTEMPTS"
    unlock_claim; continue
  fi
  ROUND=$((ATTEMPTS+1))
  if [ "$DRY" = 1 ]; then
    echo "WOULD start a fix worker for $K: PR $PR blocked by $BLOCKER_DESC (round $ROUND of $MAXA)"
    unlock_claim; continue
  fi
  if ! "$SF/bin/lock.sh" acquire "pr-$PR" "fix-$K" 90; then
    echo "skip $K PR $PR: could not acquire the pr-$PR lock"
    unlock_claim; continue
  fi
  BLOCKER_FILE="$TMP/$K-fix-blocker.md"
  {
    echo "The pull request is blocked by: $BLOCKER_DESC."
    case "$BLOCKER_DESC" in
      *"stale factory review"*) echo "Requesting a fresh factory review is the orchestrator's step, not yours: push the fix and stop there.";;
    esac
  } > "$BLOCKER_FILE"
  PREV_STAGE=$STAGE
  unlock_claim
  "$SF/bin/run.sh" "$K" fix "$FIX_MODEL" "$BLOCKER_FILE"; RC=$?
  if [ "$RC" = 5 ]; then
    "$SF/bin/lock.sh" release "pr-$PR"
    echo "skip $K PR $PR: stage fix busy (per-ticket claim lock held); retry next sweep"
    continue
  fi
  if [ "$RC" != 0 ]; then
    "$SF/bin/lock.sh" release "pr-$PR"
    echo "failed to start a fix worker for $K PR $PR"
    log "$K" remediate "failed to start a fix worker for PR $PR: blocker $BLOCKER_DESC"
    continue
  fi
  jq '.attempts=((.attempts//0)+1)' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  [ "$PREV_STAGE" = released ] && retry orca linear status set "$K" --to "$CLAIM_STATE" >/dev/null 2>&1
  log "$K" fix "fix worker started for PR $PR: blocker $BLOCKER_DESC, round $ROUND of $MAXA"
  echo "fix worker started for $K PR $PR: blocker $BLOCKER_DESC, round $ROUND of $MAXA"
  STARTED="$STARTED $PR"
done
exit 0
