#!/bin/bash
# cleanup.sh [--dry] [--pending]
# Remove finished factory workspaces (merged-done or canceled-clean) after backing up uncommitted files,
# and remove stale scoring leftovers whose scorer lock is not held and that are older than the age threshold.
# --dry prints the same decisions and changes nothing, remembering planned claim releases in memory so the
# workspace pass sees the released stage and prints the same removals as a real sweep without writing a claim.
# --pending is the read-only gate used by the health precheck: exit 0 when a workspace cleanup would actually
# remove, an aged unlocked scoring leftover exists, a finished ticket's claim is due to be released or a
# finished ticket's live idle current or stranded worker needs the idle path (no first idle observation yet, a
# recorded observation that must be reset to newer progress, or a due stop), 1 when nothing is pending, 2 on its
# own failure. It takes the per-ticket claim lock and makes Linear and forge reads; local guards that rule out a
# release run before any Linear read, and in --pending each ticket is read once without retry sleeps and a failed
# read counts as nothing due; a working worker or an idle worker with a young current observation marker wakes
# nothing, a working current worker with no idle candidate makes no Linear read, an unreadable worker never wakes
# --pending, and a confirmed gone worker (dispatch_not_found) does not keep the claim.
# It also closes the claim of a finished Linear ticket (Done or Canceled). A Done ticket with a merged change
# request is left alone only when another sweep really finishes it: stage awaiting-approval (bin/approvals.sh), the
# merge stages ci-wait, pr-maintenance, merge-queue, merging and fix (bin/recover.sh), or stage review with
# reviewApproved true for the current change request head (bin/recover.sh). The merge stages and approved review are
# left to bin/recover.sh only while it reaches its merged exception: not on hold, no reviewWaitUntil (even a past
# one), and progress within limits.stageTimeoutMinutes by progress_since; otherwise cleanup releases the claim
# through the normal path after its lock, review-wait and worker checks. Every other finished stage releases the
# claim itself with bin/claimctl.sh release and never calls bin/finish.sh, whose comment claims CI was green and a
# reviewer approved, which may be untrue when somebody merged by hand. A failed release is printed and logged and
# the sweep continues with the other claims. An unreadable ticket state or worker status is kept fail-closed and a
# kept worker line names the worker and says the slot stays taken until it can be read, a confirmed gone worker
# (dispatch_not_found) does not keep the claim and a gone stranded id is dropped from the stale list in the same
# real sweep, a live worker keeps the claim except that an idle live worker on a finished ticket is closed through
# the idle path first because a finished ticket counts as not at stage, and the release makes no Linear label,
# comment or status change, takes the per-ticket claim lock, checks every stranded dispatch (staleDispatchIds and
# an older staleDispatchId) as well as the current one before deciding and keeps the claim while any is live or
# unreadable, respects the pr-<N> and merge-queue locks and a future review wait, and is reported by --pending so
# the sweep wakes for it, as is a live idle current or stranded worker on a finished ticket that needs the idle
# path (no first observation yet, a recorded observation reset to newer progress, or a due stop); an unreadable
# stranded worker blocks the release but does not block the idle stop of the current worker. A keep decided before
# the Linear read (in-flight locks, a future review wait, or a working or unreadable worker) stays silent because
# the ticket is not known to be finished; only a release, a keep after the ticket read, or an unreadable ticket
# state prints. Under --dry planned
# claim releases are remembered in memory so the workspace pass decides with the released stage and prints the
# same removals as a real sweep; no claim file is written. A live working worker on a finished ticket is left
# until its turn ends, then the idle path or the next sweep releases the claim.
# Exit codes for the sweep: 0 ran (held items are normal), 1 a backup or removal failed, 2 a setup failure.
. "$(dirname "$0")/lib.sh"
# shellcheck disable=SC2034 # read by bin/forge.sh's cr_* functions at call time
FORGE_READONLY=1   # this script only reads the forge; workspace removal is local through orca

DRY=0; PENDING=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dry) DRY=1;;
    --pending) PENDING=1;;
    *) echo "cleanup: unknown option: $1" >&2; exit 2;;
  esac
  shift
done
if [ "$DRY" = 1 ] && [ "$PENDING" = 1 ]; then
  echo "cleanup: --dry and --pending cannot be combined" >&2
  exit 2
fi

LOCK_BIN="$SF/bin/lock.sh"
BACKUP_BIN="$SF/bin/backup-worktree.sh"
CLAIMCTL="$SF/bin/claimctl.sh"
[ -x "$LOCK_BIN" ] || { echo "cleanup: lock.sh not found or not executable: $LOCK_BIN" >&2; exit 2; }
[ -x "$BACKUP_BIN" ] || { echo "cleanup: backup-worktree.sh not found or not executable: $BACKUP_BIN" >&2; exit 2; }
[ -x "$CLAIMCTL" ] || { echo "cleanup: claimctl.sh not found or not executable: $CLAIMCTL" >&2; exit 2; }

WORKSPACES="$HOME/orca/workspaces/$REPO_NAME"
AGE_HOURS="${FACTORY_CLEANUP_SCORE_MAX_AGE_HOURS:-24}"
case "$AGE_HOURS" in ""|*[!0-9]*|0) AGE_HOURS=24;; esac
MAX_AGE_SEC=$(( AGE_HOURS * 3600 ))
IDLE_HOURS="${FACTORY_CLEANUP_WORKER_MAX_IDLE_HOURS:-6}"
case "$IDLE_HOURS" in ""|*[!0-9]*|0) IDLE_HOURS=6;; esac
MAX_IDLE_SEC=$(( IDLE_HOURS * 3600 ))
STAGE_LIMIT=$(policy '.limits.stageTimeoutMinutes // 45')
case "$STAGE_LIMIT" in ""|*[!0-9]*) STAGE_LIMIT=45;; esac

REMOVED_WS=0
REMOVED_SCORE=0
STOPPED_WORKERS=0
HELD=0
FAILED=0
CLEANUP_LOCKED_KEY=""
WS_DECISION=""
WS_REASON=""
WS_ERR=""
WS_MERGED_HEAD=""
FC_DECISION=""
FC_REASON=""
FIN_STATE=""
FC_IDLE_PENDING=0
FC_DROP_STALE_IDS=""
DRY_RELEASED_KEYS=""
dry_claim_released() { # KEY: true when a --dry sweep already planned this claim's release
  case $'\n'"$DRY_RELEASED_KEYS" in *$'\n'"$1"$'\n'*) return 0;; esac
  return 1
}
dry_mark_claim_released() { # KEY
  DRY_RELEASED_KEYS="${DRY_RELEASED_KEYS}$1"$'\n'
}

is_checkout() { # PATH
  local a b
  [ -d "$1" ] || return 1
  a=$(cd "$1" 2>/dev/null && pwd -P) || return 1
  b=$(cd "$CHECKOUT" 2>/dev/null && pwd -P) || b="$CHECKOUT"
  [ "$a" = "$b" ]
}

is_aged() { # PATH: 0 older than threshold, 1 younger, 2 age unreadable
  local m now
  m=$(stat -f '%m' "$1" 2>/dev/null) || m=$(stat -c '%Y' "$1" 2>/dev/null) || return 2
  [[ "$m" =~ ^[0-9]+$ ]] || return 2
  now=$(now_epoch)
  [ $(( now - m )) -gt "$MAX_AGE_SEC" ] && return 0
  return 1
}

hold_item() { # NAME REASON
  echo "hold $1: $2"
  HELD=$((HELD + 1))
}

cleanup_release_lock() {
  if [ -n "${CLEANUP_LOCKED_KEY:-}" ]; then
    "$CLAIMCTL" unlock "$CLEANUP_LOCKED_KEY" >/dev/null 2>&1
    CLEANUP_LOCKED_KEY=""
  fi
}

workspace_head_unmerged() { # DIR -> sets WH_COUNT, fails when the count cannot be read
  local c
  c=$(git -C "$1" rev-list --count "origin/$BASE_BRANCH..HEAD" 2>/dev/null) || return 1
  [[ "$c" =~ ^[0-9]+$ ]] || return 1
  WH_COUNT=$c
  return 0
}

# 0 clean, 1 has uncommitted or untracked files, 2 status unreadable. The factory plan file is
# never committed, so an untracked FACTORY_PLAN.md in the workspace root is the one ignored path.
workspace_dirty_state() { # DIR
  local out
  out=$(git -C "$1" status --porcelain=v1 --untracked-files=all 2>/dev/null) || return 2
  out=$(printf '%s\n' "$out" | grep -vxF '?? FACTORY_PLAN.md')
  [ -z "$out" ] || return 1
  return 0
}

score_workspace_pr() { # NAME -> sets SW_PR
  local rest
  case "$1" in
    "score-$PROJECT_SLUG-"*) rest=${1#"score-$PROJECT_SLUG-"} ;;
    *) return 1 ;;
  esac
  if [[ "$rest" =~ ^([0-9]+)-[0-9]+$ ]]; then
    SW_PR=${BASH_REMATCH[1]}
    return 0
  fi
  return 1
}

score_evidence_pr() { # NAME -> sets SE_PR
  if [[ "$1" =~ ^score-([0-9]+)\..+$ ]]; then
    SE_PR=${BASH_REMATCH[1]}
    return 0
  fi
  return 1
}

evidence_owner_state() { # DIR -> 0 this project, 1 another project, 2 owner unknown or unreadable
  local f="$1/.owner" owner names count
  if [ -e "$f" ] || [ -L "$f" ]; then
    [ -f "$f" ] && [ -r "$f" ] || return 2
    owner=$(cat "$f" 2>/dev/null) || return 2
    owner=${owner%%$'\n'*}
    [ -n "$owner" ] || return 2
    [ "$owner" = "$PROJECT_SLUG" ] && return 0
    return 1
  fi
  # Older folders have no owner marker. Only a single-project policy can attribute them unambiguously.
  names=$(policy_projects 2>/dev/null) || return 2
  count=$(printf '%s\n' "$names" | grep -c .)
  [ "$count" = 1 ] || return 2
  return 0
}

remove_workspace() { # NAME DIR KEY REASON
  local name=$1 W=$2 KEY=$3 reason=$4 BK_OUT BRC DETAIL BR_REF BR_TIP BR_COUNT BR_DELETE=0 BR_REASON=""
  if [ "$DRY" = 1 ]; then
    echo "removed $name ($reason)"
    REMOVED_WS=$((REMOVED_WS + 1))
    return 0
  fi
  BK_OUT=$("$BACKUP_BIN" "$W" "$KEY" 2>&1); BRC=$?
  if [ $BRC -ne 0 ]; then
    DETAIL=$(printf '%s' "$BK_OUT" | tr '\n' ' ' | cut -c1-300)
    echo "failed $name: backup failed${DETAIL:+: $DETAIL}"
    log "$KEY" cleanup "REMOVAL FAILED: backup failed for workspace $name${DETAIL:+: $DETAIL}"
    FAILED=$((FAILED + 1))
    return 0
  fi
  rm -f "$W/FACTORY_PLAN.md"
  orca worktree rm --worktree "path:$W" --force --delete-branch >/dev/null 2>&1
  git -C "$CHECKOUT" worktree prune >/dev/null 2>&1
  if [ -d "$W" ]; then
    echo "failed $name: workspace still exists after removal"
    log "$KEY" cleanup "REMOVAL FAILED: workspace $name still exists after removal"
    FAILED=$((FAILED + 1))
    return 0
  fi
  echo "removed $name ($reason)"
  log "$KEY" cleanup "removed workspace $name ($reason)"
  REMOVED_WS=$((REMOVED_WS + 1))
  BR_REF="refs/heads/factory/$KEY"
  if git -C "$CHECKOUT" show-ref --verify --quiet "$BR_REF"; then
    if ! BR_TIP=$(git -C "$CHECKOUT" rev-parse --verify "$BR_REF" 2>/dev/null) || [ -z "$BR_TIP" ]; then
      BR_REASON="tip could not be read"
    else
      BR_COUNT=$(git -C "$CHECKOUT" rev-list --count "origin/$BASE_BRANCH..$BR_REF" 2>/dev/null)
      if [[ "$BR_COUNT" =~ ^[0-9]+$ ]] && [ "$BR_COUNT" -eq 0 ]; then
        BR_DELETE=1
      elif [ -n "${WS_MERGED_HEAD:-}" ] && { branch_is_merged "$BR_TIP" "$WS_MERGED_HEAD" || trees_identical "$BR_TIP" "$WS_MERGED_HEAD"; }; then
        BR_DELETE=1
      else
        BR_REASON="commits not in merged change request"
      fi
    fi
    if [ "$BR_DELETE" = 1 ]; then
      if git -C "$CHECKOUT" branch -D "factory/$KEY" >/dev/null 2>&1 \
         && ! git -C "$CHECKOUT" show-ref --verify --quiet "$BR_REF"; then
        echo "removed branch factory/$KEY"
        log "$KEY" cleanup "removed branch factory/$KEY"
      else
        echo "kept branch factory/$KEY (deletion failed)"
        log "$KEY" cleanup "kept branch factory/$KEY (deletion failed)"
      fi
    else
      echo "kept branch factory/$KEY ($BR_REASON)"
      log "$KEY" cleanup "kept branch factory/$KEY ($BR_REASON)"
    fi
  fi
  return 0
}

claim_worker_status_reason() { # KEY
  local r="failed to read worker status for $1"
  if [ "${SF_CLAIM_WORKER_CHAIN_UNREADABLE:-0}" = 1 ]; then
    r="$r (worker ${SF_CLAIM_WORKER_CHAIN_DISPATCH} chain could not be read)"
  fi
  printf '%s\n' "$r"
}

assess_workspace_locked() { # NAME DIR KEY -> sets WS_DECISION (remove|hold|error), WS_REASON, WS_ERR
  local name=$1 W=$2 KEY=$3 F STAGE CRS CRC OPEN LATEST_N LATEST_S VIEW VRC VSTATE
  local SRC COUNT TJ CANCELED DONE PR_HEAD TIP READONLY=0 CR_COUNT CLAIM_PR CANDIDATE DIRTY WORKER
  WS_DECISION=""; WS_REASON=""; WS_ERR=""; WS_MERGED_HEAD=""
  if [ "$DRY" = 1 ] || [ "$PENDING" = 1 ]; then READONLY=1; fi
  F="$(claim_dir "$KEY")/state.json"
  STAGE=""
  if [ -e "$F" ]; then
    if [ ! -f "$F" ] || ! STAGE=$(jq -r '.stage // empty' "$F" 2>/dev/null); then
      WS_DECISION=error
      WS_REASON="failed to read claim $KEY"
      WS_ERR="cannot read claim $F"
      return 0
    fi
    if [ -z "$STAGE" ]; then
      WS_DECISION=hold; WS_REASON="claim $KEY has no stage"
      return 0
    fi
    if [ "$DRY" = 1 ] && dry_claim_released "$KEY"; then STAGE=released; fi
    if [ "$STAGE" != "done" ] && [ "$STAGE" != "released" ]; then
      WS_DECISION=hold; WS_REASON="active claim (stage $STAGE)"
      return 0
    fi
  fi

  CRS=$(cr_list "$REPO_GH" number,state --head "factory/$KEY" --state all 2>/dev/null); CRC=$?
  if [ $CRC -ne 0 ] || ! printf '%s\n' "$CRS" | jq -e 'type == "array"' >/dev/null 2>&1; then
    WS_DECISION=hold; WS_REASON="failed to read change requests for factory/$KEY"
    return 0
  fi
  OPEN=$(printf '%s\n' "$CRS" | jq -r '[.[] | select(((.state // "") | ascii_downcase) == "open")] | length' 2>/dev/null)
  if [ -z "$OPEN" ]; then
    WS_DECISION=hold; WS_REASON="failed to parse change requests for factory/$KEY"
    return 0
  fi
  CR_COUNT=$(printf '%s\n' "$CRS" | jq -r 'length' 2>/dev/null)
  if ! [[ "$CR_COUNT" =~ ^[0-9]+$ ]]; then
    WS_DECISION=hold; WS_REASON="failed to parse change requests for factory/$KEY"
    return 0
  fi
  if [ "$OPEN" != "0" ]; then
    WS_DECISION=hold; WS_REASON="open pull request on factory/$KEY"
    return 0
  fi
  if ! LATEST_N=$(printf '%s\n' "$CRS" | jq -r '.[0].number // empty' 2>/dev/null); then
    WS_DECISION=hold; WS_REASON="failed to parse change requests for factory/$KEY"
    return 0
  fi
  LATEST_S=$(printf '%s\n' "$CRS" | jq -r '((.[0].state // "") | ascii_downcase)' 2>/dev/null)

  if [ -n "$LATEST_N" ] && [ "$LATEST_S" = "merged" ] && [ "$STAGE" = "done" ]; then
    VIEW=$(cr_view "$REPO_GH" "$LATEST_N" state,headSha 2>/dev/null); VRC=$?
    if [ $VRC -ne 0 ] || ! VSTATE=$(printf '%s\n' "$VIEW" | jq -r '((.state // "") | ascii_downcase)' 2>/dev/null) || [ -z "$VSTATE" ]; then
      WS_DECISION=hold; WS_REASON="failed to read change request #$LATEST_N state for factory/$KEY"
      return 0
    fi
    if [ "$VSTATE" != "merged" ]; then
      WS_DECISION=hold; WS_REASON="claim stage done but change request #$LATEST_N is $VSTATE, not merged"
      return 0
    fi
    PR_HEAD=$(printf '%s\n' "$VIEW" | jq -r '.headSha // empty' 2>/dev/null)
    if ! workspace_head_unmerged "$W"; then
      WS_DECISION=hold; WS_REASON="failed to read unmerged commits of workspace HEAD"
      return 0
    fi
    if [ "$WH_COUNT" -gt 0 ]; then
      if ! TIP=$(git -C "$W" rev-parse --verify HEAD 2>/dev/null) || [ -z "$TIP" ]; then
        WS_DECISION=hold; WS_REASON="failed to read workspace HEAD"
        return 0
      fi
      if [ -z "$PR_HEAD" ]; then
        WS_DECISION=hold; WS_REASON="failed to read change request #$LATEST_N head for factory/$KEY"
        return 0
      fi
      if ! branch_is_merged "$TIP" "$PR_HEAD" "$READONLY"; then
        if trees_identical "$TIP" "$PR_HEAD" "$READONLY"; then
          claim_worker_running "$KEY"; WORKER=$?
          if [ "$WORKER" -eq 2 ]; then
            WS_DECISION=hold; WS_REASON="$(claim_worker_status_reason "$KEY")"
            return 0
          fi
          if [ "$WORKER" -eq 0 ]; then
            WS_DECISION=hold; WS_REASON="worker is still running for $KEY"
            return 0
          fi
          WS_MERGED_HEAD=$PR_HEAD
          WS_DECISION=remove; WS_REASON=merged-identical
          return 0
        fi
        WS_DECISION=hold; WS_REASON="workspace HEAD has $WH_COUNT commit(s) not in merged change request #$LATEST_N"
        return 0
      fi
    fi
    WS_MERGED_HEAD=$PR_HEAD
    WS_DECISION=remove; WS_REASON=merged-done
    return 0
  fi

  if [ -n "$LATEST_N" ] && [ "$LATEST_S" = "merged" ] && { [ "$STAGE" = "released" ] || [ ! -e "$F" ]; }; then
    if ! workspace_head_unmerged "$W"; then
      WS_DECISION=hold; WS_REASON="failed to read unmerged commits of workspace HEAD"
      return 0
    fi
    if [ "$WH_COUNT" -gt 0 ]; then
      if ! TIP=$(git -C "$W" rev-parse --verify HEAD 2>/dev/null) || [ -z "$TIP" ]; then
        WS_DECISION=hold; WS_REASON="failed to read workspace HEAD"
        return 0
      fi
      VIEW=$(cr_view "$REPO_GH" "$LATEST_N" state,headSha 2>/dev/null); VRC=$?
      if [ $VRC -ne 0 ] || ! VSTATE=$(printf '%s\n' "$VIEW" | jq -r '((.state // "") | ascii_downcase)' 2>/dev/null) || [ -z "$VSTATE" ]; then
        WS_DECISION=hold; WS_REASON="failed to read change request #$LATEST_N state for factory/$KEY"
        return 0
      fi
      if [ "$VSTATE" != "merged" ]; then
        WS_DECISION=hold; WS_REASON="change request #$LATEST_N is $VSTATE, not merged"
        return 0
      fi
      PR_HEAD=$(printf '%s\n' "$VIEW" | jq -r '.headSha // empty' 2>/dev/null)
      if [ -z "$PR_HEAD" ]; then
        WS_DECISION=hold; WS_REASON="failed to read change request #$LATEST_N head for factory/$KEY"
        return 0
      fi
      if trees_identical "$TIP" "$PR_HEAD" "$READONLY"; then
        claim_worker_running "$KEY"; WORKER=$?
        if [ "$WORKER" -eq 2 ]; then
          WS_DECISION=hold; WS_REASON="$(claim_worker_status_reason "$KEY")"
          return 0
        fi
        if [ "$WORKER" -eq 0 ]; then
          WS_DECISION=hold; WS_REASON="worker is still running for $KEY"
          return 0
        fi
        WS_MERGED_HEAD=$PR_HEAD
        WS_DECISION=remove; WS_REASON=merged-identical
        return 0
      fi
    fi
  fi

  git -C "$CHECKOUT" show-ref --verify --quiet "refs/heads/factory/$KEY"; SRC=$?
  if [ $SRC -ne 0 ] && [ $SRC -ne 1 ]; then
    WS_DECISION=hold; WS_REASON="failed to read branch factory/$KEY"
    return 0
  fi
  if [ $SRC -eq 0 ]; then
    COUNT=$(git -C "$CHECKOUT" rev-list --count "origin/$BASE_BRANCH..factory/$KEY" 2>/dev/null)
    if ! [[ "$COUNT" =~ ^[0-9]+$ ]]; then
      WS_DECISION=hold; WS_REASON="failed to read unmerged commits of factory/$KEY"
      return 0
    fi
    if [ "$COUNT" -gt 0 ]; then
      WS_DECISION=hold; WS_REASON="branch factory/$KEY has $COUNT unmerged commit(s)"
      return 0
    fi
  fi

  CLAIM_PR=""
  if [ -e "$F" ]; then
    if ! CLAIM_PR=$(jq -r 'if (.prNumber // null) == null then "" else (.prNumber | tostring) end' "$F" 2>/dev/null); then
      WS_DECISION=hold; WS_REASON="failed to read claim $KEY"
      return 0
    fi
  fi

  if ! TJ=$(orca linear issue "$KEY" --json 2>/dev/null); then
    WS_DECISION=hold; WS_REASON="failed to read Linear ticket $KEY"
    return 0
  fi
  if ! printf '%s\n' "$TJ" | jq -e '.result.issue | type == "object"' >/dev/null 2>&1; then
    WS_DECISION=hold; WS_REASON="failed to read Linear ticket $KEY"
    return 0
  fi
  CANCELED=$(printf '%s\n' "$TJ" | jq -r '((.result.issue.state.name // "") == "Canceled") or (((.result.issue.state.type? // "") | ascii_downcase) == "canceled")' 2>/dev/null)
  if [ "$CANCELED" != "true" ] && [ "$CANCELED" != "false" ]; then
    WS_DECISION=hold; WS_REASON="failed to read Linear ticket $KEY state"
    return 0
  fi
  DONE=$(printf '%s\n' "$TJ" | jq -r '((.result.issue.state.name // "") == "Done") or (((.result.issue.state.type? // "") | ascii_downcase) == "completed")' 2>/dev/null)
  if [ "$DONE" != "true" ] && [ "$DONE" != "false" ]; then
    WS_DECISION=hold; WS_REASON="failed to read Linear ticket $KEY state"
    return 0
  fi
  if [ "$CANCELED" != "true" ]; then
    CANDIDATE=""
    case "$STAGE" in
      released)
        CANDIDATE=released-clean
        ;;
      done)
        if [ "$CR_COUNT" -eq 0 ] && [ -z "$CLAIM_PR" ] && [ "$DONE" = "true" ]; then
          CANDIDATE=done-no-change-request
        else
          WS_DECISION=hold; WS_REASON="claim stage done but no merged change request for factory/$KEY"
          return 0
        fi
        ;;
      *)
        if [ "$CR_COUNT" -eq 0 ] && [ "$DONE" = "true" ]; then
          CANDIDATE=done-no-change-request
        else
          WS_DECISION=hold; WS_REASON="no claim and ticket is not Canceled"
          return 0
        fi
        ;;
    esac
    if ! workspace_head_unmerged "$W"; then
      WS_DECISION=hold; WS_REASON="failed to read unmerged commits of workspace HEAD"
      return 0
    fi
    if [ "$WH_COUNT" -gt 0 ]; then
      WS_DECISION=hold; WS_REASON="workspace HEAD has $WH_COUNT unmerged commit(s)"
      return 0
    fi
    workspace_dirty_state "$W"; DIRTY=$?
    if [ "$DIRTY" -eq 2 ]; then
      WS_DECISION=hold; WS_REASON="failed to read workspace status"
      return 0
    fi
    if [ "$DIRTY" -eq 1 ]; then
      WS_DECISION=hold; WS_REASON="workspace has uncommitted or untracked files"
      return 0
    fi
    claim_worker_running "$KEY"; WORKER=$?
    if [ "$WORKER" -eq 2 ]; then
      WS_DECISION=hold; WS_REASON="$(claim_worker_status_reason "$KEY")"
      return 0
    fi
    if [ "$WORKER" -eq 0 ]; then
      WS_DECISION=hold; WS_REASON="worker is still running for $KEY"
      return 0
    fi
    WS_DECISION=remove; WS_REASON=$CANDIDATE
    return 0
  fi
  if ! workspace_head_unmerged "$W"; then
    WS_DECISION=hold; WS_REASON="failed to read unmerged commits of workspace HEAD"
    return 0
  fi
  if [ "$WH_COUNT" -gt 0 ]; then
    WS_DECISION=hold; WS_REASON="workspace HEAD has $WH_COUNT unmerged commit(s)"
    return 0
  fi
  WS_DECISION=remove; WS_REASON=canceled-clean
  return 0
}

list_orphan_batch_refs() { # sets ORPHAN_LOCAL_REFS and ORPHAN_REMOTE_REFS, or ORPHAN_LIST_ERROR and returns 1
  local raw
  ORPHAN_LOCAL_REFS=""; ORPHAN_REMOTE_REFS=""; ORPHAN_LIST_ERROR=""
  ORPHAN_LOCAL_REFS=$(git -C "$CHECKOUT" for-each-ref --format='%(refname:short)' refs/heads/factory/batch refs/heads/factory/batch-build 2>/dev/null) || {
    ORPHAN_LOCAL_REFS=""
    ORPHAN_LIST_ERROR="git for-each-ref failed"
    return 1
  }
  raw=$(git -C "$CHECKOUT" ls-remote --heads origin 'refs/heads/factory/batch/*' 'refs/heads/factory/batch-build/*' 2>/dev/null) || {
    ORPHAN_LOCAL_REFS=""
    ORPHAN_REMOTE_REFS=""
    ORPHAN_LIST_ERROR="git ls-remote failed"
    return 1
  }
  ORPHAN_REMOTE_REFS=$(printf '%s\n' "$raw" | awk '{print $2}' | sed 's#^refs/heads/##')
  return 0
}

report_orphan_list_failure() {
  local msg="cleanup: leftover batch branches could not be listed: $ORPHAN_LIST_ERROR"
  echo "$msg"
  [ "$DRY" = 1 ] || log "" cleanup "leftover batch branches could not be listed: $ORPHAN_LIST_ERROR"
}

cleanup_orphan_batch_refs() (
  local branch had ok all_refs owner
  if [ "$DRY" = 1 ]; then
    # A dry run takes no lock and deletes nothing.
    if ! list_orphan_batch_refs; then report_orphan_list_failure; exit 0; fi
    all_refs=$(printf '%s\n%s\n' "$ORPHAN_LOCAL_REFS" "$ORPHAN_REMOTE_REFS" | sed '/^$/d' | LC_ALL=C sort -u)
    while IFS= read -r branch; do
      [ -n "$branch" ] || continue
      echo "WOULD delete orphan branch $branch"
    done <<< "$all_refs"
    exit 0
  fi
  # Gate on a read-only listing so a sweep with no leftover batch ref takes no merge-queue lock. A failed gate
  # listing is reported and exits without the lock, exactly as before.
  if ! list_orphan_batch_refs; then report_orphan_list_failure; exit 0; fi
  if [ -z "$ORPHAN_LOCAL_REFS" ] && [ -z "$ORPHAN_REMOTE_REFS" ]; then exit 0; fi
  owner="cleanup-orphan-$$"
  # Take the repository's merge-queue lock without waiting, hold it while listing and deleting, release it on every
  # exit, and delete nothing when another process (a batch) already holds it.
  "$LOCK_BIN" acquire merge-queue "$owner" 90 >/dev/null 2>&1 || exit 0
  trap '"$LOCK_BIN" release merge-queue "$owner" >/dev/null 2>&1 || true' EXIT
  trap 'exit 130' INT
  trap 'exit 143' TERM
  trap 'exit 129' HUP
  if ! list_orphan_batch_refs; then report_orphan_list_failure; exit 0; fi
  all_refs=$(printf '%s\n%s\n' "$ORPHAN_LOCAL_REFS" "$ORPHAN_REMOTE_REFS" | sed '/^$/d' | LC_ALL=C sort -u)
  while IFS= read -r branch; do
    [ -n "$branch" ] || continue
    had=0; ok=1
    if [ -n "$ORPHAN_LOCAL_REFS" ] && printf '%s\n' "$ORPHAN_LOCAL_REFS" | grep -qxF -- "$branch"; then
      had=1
      git -C "$CHECKOUT" branch -D "$branch" >/dev/null 2>&1 || ok=0
    fi
    if [ -n "$ORPHAN_REMOTE_REFS" ] && printf '%s\n' "$ORPHAN_REMOTE_REFS" | grep -qxF -- "$branch"; then
      had=1
      git -C "$CHECKOUT" push --quiet origin ":refs/heads/$branch" >/dev/null 2>&1 || ok=0
    fi
    [ "$had" = 1 ] || continue
    if [ "$ok" = 1 ]; then
      echo "deleted orphan branch $branch"
      log "" cleanup "deleted orphan branch $branch"
    else
      echo "kept orphan branch $branch (deletion failed)"
      log "" cleanup "kept orphan branch $branch (deletion failed)"
    fi
  done <<< "$all_refs"
  exit 0
)

# True (0) when bin/recover.sh will reach its merged exception for this Done claim and finish it: the claim is
# not on hold, carries no reviewWaitUntil (even a past one makes recover skip early) and its last progress
# (progress_since) is within limits.stageTimeoutMinutes, the same age clock and limit bin/recover.sh uses.
recover_reaches_merged_exception() { # FILE
  local F=$1 HK RWU SINCE E AGE
  HK=$(hold_kind "$F")
  [ "$HK" = "none" ] || return 1
  RWU=$(jq -r '.reviewWaitUntil // empty' "$F" 2>/dev/null)
  [ -z "$RWU" ] || return 1
  SINCE=$(progress_since "$F" 2>/dev/null) || SINCE=""
  E=""
  if [ -n "$SINCE" ]; then E=$(iso_to_epoch "$SINCE" 2>/dev/null) || E=""; fi
  [[ "$E" =~ ^[0-9]+$ ]] || return 0
  AGE=$(( ( $(now_epoch) - E ) / 60 ))
  [ "$AGE" -le "$STAGE_LIMIT" ]
}

# Read-only assessor for the claim of a finished Linear ticket. Must run under the per-ticket claim lock.
# Sets FIN_STATE to the normalised ticket state (empty when unreadable or not read), FC_STATE_READ to 1 once
# the ticket state was read, FC_DECISION to release, keep or none, and FC_REASON; FC_DROP_STALE_IDS lists
# confirmed gone stranded ids to drop from the stale list in the same real sweep. A live idle current or stranded
# worker on a finished ticket needs the idle path:
# FC_IDLE_PENDING marks a --pending wake for no first idle observation yet, a recorded observation that must be
# reset to newer progress, or a due stop, using the same shared decision for both. Every stranded dispatch
# (staleDispatchIds and an older staleDispatchId) is checked before deciding, so one that waits does not hide
# another that is due; a live one keeps the claim and a gone one keeps nothing, while an unreadable one keeps the
# claim fail-closed and names the worker with the slot staying taken until it can be read without blocking the
# current worker's idle path (retry_stale_dispatch records and stops stranded idle workers). Writes nothing and
# logs nothing. Local guards that can rule out a release run before the Linear read. In --pending the Linear
# read is tried once without retry sleeps and a failed read is treated as nothing due.
assess_finished_claim_locked() { # KEY
  local K=$1 F STAGE OUT PR CRS CRC CR_COUNT CR_STATE CR_HEAD VIEW VRC VSTATE OWNER RWU NOW D STOPPED
  local APPROVED RPHEAD CR_REPO SD STALE_IDS CURRENT_IDLE=0 CURRENT_WORKING_ID="" CURRENT_UNREADABLE=""
  local STALE_WORKING_ID="" STALE_UNREADABLE="" STALE_IDLE_IDS=""
  FC_DECISION=none; FC_REASON=""; FIN_STATE=""; FC_STATE_READ=0; FC_IDLE_PENDING=0; FC_DROP_STALE_IDS=""
  F="$(claim_dir "$K")/state.json"
  [ -f "$F" ] || return 0
  STAGE=$(jq -r '.stage // empty' "$F" 2>/dev/null) || STAGE=""
  case "$STAGE" in ""|done|released) return 0;; esac
  PR=$(jq -r '.prNumber // empty | select(type=="number")' "$F" 2>/dev/null)
  if [[ "$PR" =~ ^[0-9]+$ ]] && "$LOCK_BIN" show "pr-$PR" >/dev/null 2>&1; then
    FC_DECISION=keep; FC_REASON="pr-$PR lock is held"
    return 0
  fi
  OWNER=$("$LOCK_BIN" show merge-queue 2>/dev/null) || OWNER=""
  case "$OWNER" in
    merge-"$K"-pr*) FC_DECISION=keep; FC_REASON="merge queue lock $OWNER is held"; return 0;;
  esac
  RWU=$(jq -r '.reviewWaitUntil // empty' "$F" 2>/dev/null)
  if [[ "$RWU" =~ ^[0-9]+$ ]]; then
    NOW=$(now_epoch)
    if [ "$RWU" -gt "$NOW" ]; then
      FC_DECISION=keep; FC_REASON="review wait until $RWU is in the future"
      return 0
    fi
  fi
  D=$(jq -r '.dispatchId // empty' "$F" 2>/dev/null)
  STOPPED=$(jq -r '.stoppedDispatchId // empty' "$F" 2>/dev/null)
  if [ -n "$D" ] && [ "$STOPPED" != "$D" ]; then
    if ! worker_show_fields "$D"; then
      if [ "${WORKER_GONE:-0}" != 1 ]; then CURRENT_UNREADABLE=$D; fi
    elif ! worker_state_settled; then
      if worker_activity_idle; then
        CURRENT_IDLE=1
      else
        CURRENT_WORKING_ID=$D
      fi
    fi
  fi
  STALE_IDS=$(jq -r "$SF_STALE_IDS_FILTER | .[]" "$F" 2>/dev/null) || STALE_IDS=""
  while IFS= read -r SD; do
    [ -n "$SD" ] || continue
    [ "$STOPPED" != "$SD" ] || continue
    if ! worker_show_fields "$SD"; then
      if [ "${WORKER_GONE:-0}" = 1 ]; then
        FC_DROP_STALE_IDS="${FC_DROP_STALE_IDS}$SD"$'\n'
      elif [ -z "$STALE_UNREADABLE" ]; then
        STALE_UNREADABLE=$SD
      fi
      continue
    fi
    if ! worker_state_settled; then
      if worker_activity_idle; then
        STALE_IDLE_IDS="${STALE_IDLE_IDS}$SD"$'\n'
      elif [ -z "$STALE_WORKING_ID" ]; then
        STALE_WORKING_ID=$SD
      fi
    fi
  done <<< "$STALE_IDS"
  # A working or unreadable worker alone keeps the claim regardless of the ticket state, so no Linear read.
  if [ "$CURRENT_IDLE" = 0 ] && [ -z "$STALE_IDLE_IDS" ] && \
     { [ -n "$CURRENT_UNREADABLE" ] || [ -n "$STALE_UNREADABLE" ] || [ -n "$CURRENT_WORKING_ID" ] || [ -n "$STALE_WORKING_ID" ]; }; then
    if [ -n "$CURRENT_UNREADABLE" ]; then
      FC_DECISION=keep; FC_REASON="worker $CURRENT_UNREADABLE status could not be read; slot stays taken until it can be read"
    elif [ -n "$STALE_UNREADABLE" ]; then
      FC_DECISION=keep; FC_REASON="worker $STALE_UNREADABLE status could not be read; slot stays taken until it can be read"
    elif [ -n "$CURRENT_WORKING_ID" ]; then
      FC_DECISION=keep; FC_REASON="worker $CURRENT_WORKING_ID is live"
    else
      FC_DECISION=keep; FC_REASON="worker $STALE_WORKING_ID is live"
    fi
    return 0
  fi
  FC_STATE_READ=1
  if [ "$PENDING" = 1 ]; then
    OUT=$(orca linear issue "$K" --json 2>/dev/null) || OUT=""
  else
    OUT=$(retry orca linear issue "$K" --json 2>/dev/null) || OUT=""
  fi
  if [ -n "$OUT" ]; then
    FIN_STATE=$(printf '%s\n' "$OUT" | jq -r '(.result.issue.state | if type=="object" then . else {name:.} end) as $s
      | if ((($s.type // "") | tostring | ascii_downcase) == "canceled") or (($s.name // "") == "Canceled") then "Canceled"
        elif (($s.name // "") == "Done") then "Done"
        else (($s.name // "") | tostring) end' 2>/dev/null) || FIN_STATE=""
  else
    FIN_STATE=""
  fi
  case "$FIN_STATE" in
    Done|Canceled) ;;
    ""|null)
      FIN_STATE=""
      if [ "$PENDING" = 1 ]; then
        FC_DECISION=none; FC_REASON=""
      else
        FC_DECISION=keep; FC_REASON="cannot read Linear issue $K"
      fi
      return 0;;
    *)
      FC_DECISION=none; FC_REASON=""
      return 0;;
  esac
  if [ "$PENDING" = 1 ]; then
    if [ "$CURRENT_IDLE" = 1 ] && idle_path_wake_needed "$K" "$D"; then
      FC_IDLE_PENDING=1
    fi
    while IFS= read -r SD; do
      [ -n "$SD" ] || continue
      if idle_path_wake_needed "$K" "$SD"; then
        FC_IDLE_PENDING=1
      fi
    done <<< "$STALE_IDLE_IDS"
  fi
  if [ -n "$CURRENT_UNREADABLE" ]; then
    FC_DECISION=keep; FC_REASON="worker $CURRENT_UNREADABLE status could not be read; slot stays taken until it can be read"; return 0
  fi
  if [ -n "$STALE_UNREADABLE" ]; then
    FC_DECISION=keep; FC_REASON="worker $STALE_UNREADABLE status could not be read; slot stays taken until it can be read"; return 0
  fi
  if [ -n "$CURRENT_WORKING_ID" ]; then
    FC_DECISION=keep; FC_REASON="worker $CURRENT_WORKING_ID is live"; return 0
  fi
  if [ -n "$STALE_WORKING_ID" ]; then
    FC_DECISION=keep; FC_REASON="worker $STALE_WORKING_ID is live"; return 0
  fi
  if [ "$CURRENT_IDLE" = 1 ]; then
    FC_DECISION=keep; FC_REASON="worker $D is live"; return 0
  fi
  if [ -n "$STALE_IDLE_IDS" ]; then
    SD=$(printf '%s\n' "$STALE_IDLE_IDS" | head -n 1)
    FC_DECISION=keep; FC_REASON="worker $SD is live"; return 0
  fi
  if [ "$FIN_STATE" = "Done" ]; then
    case "$STAGE" in
      awaiting-approval)
        # bin/approvals.sh finishes this claim only when it carries a prNumber for a merged change request in this repo.
        if [[ "$PR" =~ ^[0-9]+$ ]]; then
          CR_REPO=$(jq -r '.repo // empty' "$F" 2>/dev/null)
          if [ -z "$CR_REPO" ] || [ "$CR_REPO" = "$REPO_GH" ]; then
            VIEW=$(cr_view "$REPO_GH" "$PR" state 2>/dev/null); VRC=$?
            VSTATE=""
            if [ $VRC -eq 0 ]; then
              VSTATE=$(printf '%s\n' "$VIEW" | jq -r '((.state // "") | tostring | ascii_downcase)' 2>/dev/null) || VSTATE=""
            fi
            if [ -z "$VSTATE" ]; then
              FC_DECISION=keep; FC_REASON="cannot read change request #$PR state"
              return 0
            fi
            if [ "$VSTATE" = "merged" ]; then
              FC_DECISION=keep; FC_REASON="change request #$PR is merged, leaving it to bin/approvals.sh"
              return 0
            fi
          fi
        fi;;
      ci-wait|pr-maintenance|merge-queue|merging|fix)
        # bin/recover.sh finishes these stages, fix included, when the newest change request on the branch is
        # merged: at fix an open pull request is handed to bin/remediate.sh instead, but a merged one is still
        # finished here, the same as the other merge-queue stages.
        CRS=$(cr_list "$REPO_GH" number,state --head "factory/$K" --state all 2>/dev/null); CRC=$?
        if [ $CRC -ne 0 ] || ! printf '%s\n' "$CRS" | jq -e 'type == "array"' >/dev/null 2>&1; then
          FC_DECISION=keep; FC_REASON="cannot read change requests for factory/$K"
          return 0
        fi
        CR_COUNT=$(printf '%s\n' "$CRS" | jq -r 'length' 2>/dev/null) || CR_COUNT=""
        case "$CR_COUNT" in
          ''|*[!0-9]*) FC_DECISION=keep; FC_REASON="cannot parse change requests for factory/$K"; return 0;;
        esac
        if [ "$CR_COUNT" -gt 0 ]; then
          PR=$(printf '%s\n' "$CRS" | jq -r '.[0].number // empty' 2>/dev/null) || PR=""
          CR_STATE=$(printf '%s\n' "$CRS" | jq -r '((.[0].state // "") | tostring | ascii_downcase)' 2>/dev/null) || CR_STATE=""
          if ! [[ "$PR" =~ ^[0-9]+$ ]] || [ -z "$CR_STATE" ]; then
            FC_DECISION=keep; FC_REASON="cannot parse change requests for factory/$K"
            return 0
          fi
          if [ "$CR_STATE" = "merged" ]; then
            if "$LOCK_BIN" show "pr-$PR" >/dev/null 2>&1; then
              FC_DECISION=keep; FC_REASON="pr-$PR lock is held"
              return 0
            fi
            if recover_reaches_merged_exception "$F"; then
              FC_DECISION=keep; FC_REASON="change request #$PR is merged, leaving it to bin/recover.sh"
              return 0
            fi
          fi
        fi;;
      review)
        # bin/recover.sh finishes an approved review only when reviewApproved is true and reviewPostedHead
        # is the current head of the newest change request, and that change request is merged.
        APPROVED=$(jq -r '.reviewApproved // false' "$F" 2>/dev/null)
        if [ "$APPROVED" = "true" ]; then
          RPHEAD=$(jq -r '.reviewPostedHead // empty' "$F" 2>/dev/null)
          CRS=$(cr_list "$REPO_GH" number,state,headSha --head "factory/$K" --state all 2>/dev/null); CRC=$?
          if [ $CRC -ne 0 ] || ! printf '%s\n' "$CRS" | jq -e 'type == "array"' >/dev/null 2>&1; then
            FC_DECISION=keep; FC_REASON="cannot read change requests for factory/$K"
            return 0
          fi
          CR_COUNT=$(printf '%s\n' "$CRS" | jq -r 'length' 2>/dev/null) || CR_COUNT=""
          case "$CR_COUNT" in
            ''|*[!0-9]*) FC_DECISION=keep; FC_REASON="cannot parse change requests for factory/$K"; return 0;;
          esac
          if [ "$CR_COUNT" -gt 0 ]; then
            PR=$(printf '%s\n' "$CRS" | jq -r '.[0].number // empty' 2>/dev/null) || PR=""
            CR_STATE=$(printf '%s\n' "$CRS" | jq -r '((.[0].state // "") | tostring | ascii_downcase)' 2>/dev/null) || CR_STATE=""
            CR_HEAD=$(printf '%s\n' "$CRS" | jq -r '.[0].headSha // empty' 2>/dev/null) || CR_HEAD=""
            if ! [[ "$PR" =~ ^[0-9]+$ ]] || [ -z "$CR_STATE" ]; then
              FC_DECISION=keep; FC_REASON="cannot parse change requests for factory/$K"
              return 0
            fi
            if [ -z "$CR_HEAD" ]; then
              FC_DECISION=keep; FC_REASON="cannot read change request #$PR head"
              return 0
            fi
            if [ "$CR_STATE" = "merged" ] && [ -n "$RPHEAD" ] && [ "$RPHEAD" = "$CR_HEAD" ]; then
              if "$LOCK_BIN" show "pr-$PR" >/dev/null 2>&1; then
                FC_DECISION=keep; FC_REASON="pr-$PR lock is held"
                return 0
              fi
              if recover_reaches_merged_exception "$F"; then
                FC_DECISION=keep; FC_REASON="change request #$PR is merged, leaving it to bin/recover.sh"
                return 0
              fi
            fi
          fi
        fi;;
    esac
  fi
  FC_DECISION=release; FC_REASON="ticket $FIN_STATE"
  return 0
}

process_workspace() { # NAME DIR
  local name=$1 W=$2 base num KEY
  if ! [[ "$name" =~ ^([a-z0-9]+)-([0-9]+)(-.*)?$ ]]; then
    hold_item "$name" "unrecognized workspace name"
    return 0
  fi
  base=${BASH_REMATCH[1]}; num=${BASH_REMATCH[2]}
  KEY=$(printf '%s-%s' "$base" "$num" | tr 'a-z' 'A-Z')
  if ! "$CLAIMCTL" lock "$KEY" >/dev/null 2>&1; then
    hold_item "$name" "claim lock busy for $KEY"
    return 0
  fi
  CLEANUP_LOCKED_KEY=$KEY
  trap cleanup_release_lock EXIT
  assess_workspace_locked "$name" "$W" "$KEY"
  case "$WS_DECISION" in
    remove) remove_workspace "$name" "$W" "$KEY" "$WS_REASON" ;;
    *) hold_item "$name" "$WS_REASON" ;;
  esac
  cleanup_release_lock
  trap - EXIT
  return 0
}

process_scoring_workspace() { # NAME DIR
  local name=$1 W=$2 pr aged
  if ! score_workspace_pr "$name"; then
    hold_item "$name" "unrecognized scoring workspace name"
    return 0
  fi
  pr=$SW_PR
  if "$LOCK_BIN" show "score-$PROJECT_SLUG-$pr" >/dev/null 2>&1; then
    hold_item "$name" "scorer lock score-$PROJECT_SLUG-$pr held"
    return 0
  fi
  is_aged "$W"; aged=$?
  if [ $aged -eq 2 ]; then
    hold_item "$name" "failed to read folder age"
    return 0
  fi
  if [ $aged -eq 1 ]; then
    hold_item "$name" "younger than ${AGE_HOURS}h age threshold"
    return 0
  fi
  if [ "$DRY" = 1 ]; then
    echo "removed $name (scoring)"
    REMOVED_SCORE=$((REMOVED_SCORE + 1))
    return 0
  fi
  orca worktree rm --worktree "path:$W" --force --delete-branch >/dev/null 2>&1
  git -C "$CHECKOUT" worktree prune >/dev/null 2>&1
  if [ -d "$W" ]; then
    echo "failed $name: scoring workspace still exists after removal"
    log "" cleanup "REMOVAL FAILED: scoring workspace $name still exists after removal"
    FAILED=$((FAILED + 1))
    return 0
  fi
  echo "removed $name (scoring)"
  log "" cleanup "removed scoring workspace $name"
  REMOVED_SCORE=$((REMOVED_SCORE + 1))
  return 0
}

process_evidence() { # NAME DIR
  local name=$1 P=$2 pr aged own
  if ! score_evidence_pr "$name"; then
    hold_item "$name" "unrecognized scoring folder name"
    return 0
  fi
  pr=$SE_PR
  evidence_owner_state "$P"; own=$?
  case $own in
    0) ;;
    1) return 0 ;;
    *) hold_item "$name" "cannot determine evidence owner"; return 0 ;;
  esac
  if "$LOCK_BIN" show "score-$PROJECT_SLUG-$pr" >/dev/null 2>&1; then
    hold_item "$name" "scorer lock score-$PROJECT_SLUG-$pr held"
    return 0
  fi
  is_aged "$P"; aged=$?
  if [ $aged -eq 2 ]; then
    hold_item "$name" "failed to read folder age"
    return 0
  fi
  if [ $aged -eq 1 ]; then
    hold_item "$name" "younger than ${AGE_HOURS}h age threshold"
    return 0
  fi
  if [ "$DRY" = 1 ]; then
    echo "removed $name (scoring)"
    REMOVED_SCORE=$((REMOVED_SCORE + 1))
    return 0
  fi
  rm -rf -- "$P"
  if [ -e "$P" ]; then
    echo "failed $name: scoring folder still exists after removal"
    log "" cleanup "REMOVAL FAILED: scoring folder $name still exists after removal"
    FAILED=$((FAILED + 1))
    return 0
  fi
  echo "removed $name (scoring)"
  log "" cleanup "removed scoring evidence folder $name"
  REMOVED_SCORE=$((REMOVED_SCORE + 1))
  return 0
}

# True (0) when KEY's claim is no longer at the stage the current dispatch worker belongs to:
# the claim is done or released, the ticket is already finished (Done or Canceled, passed as the
# second argument because a finished ticket counts as not at stage), or its recorded dispatchStage
# differs from the current stage.
claim_worker_not_at_stage() { # KEY [FIN_STATE]
  local F STAGE DSTAGE
  F="$(claim_dir "$1")/state.json"
  [ -f "$F" ] || return 1
  case "${2:-}" in Done|Canceled) return 0;; esac
  STAGE=$(jq -r '.stage // empty' "$F" 2>/dev/null) || return 1
  case "$STAGE" in done|released) return 0;; esac
  DSTAGE=$(jq -r '.dispatchStage // empty' "$F" 2>/dev/null)
  [ -n "$DSTAGE" ] && [ "$DSTAGE" != "$STAGE" ]
}

# Path of the idle observation marker for DISPATCH on claim KEY, keyed to the latest dispatch in
# its handedOnTo chain so an observation for an earlier dispatch never ages a later one. A live
# worker has no turn-end timestamp in real worker-show output (worker.updatedAt is its
# start/state-change time, dispatch.completedAt is null until it settles and progressUpdatedAt
# only moves on a progress note), so the sweep records when it first saw the worker live and idle
# and measures age from that observation instead of from stale start timestamps.
idle_marker_file() { # KEY DISPATCH
  local safe
  safe=$(printf '%s' "$2" | tr -c 'A-Za-z0-9_.-' '_')
  printf '%s/idle-worker-%s.json\n' "$(claim_dir "$1")" "$safe"
}

idle_marker_since() { # MARKER_FILE [DISPATCH [RECORDED_DISPATCH]]
  local v id rec
  [ -f "$1" ] || return 1
  v=$(jq -r '.firstIdleAt // empty' "$1" 2>/dev/null) || return 1
  case "$v" in ''|*[!0-9]*) return 1;; esac
  if [ -n "${2:-}" ]; then
    id=$(jq -r '.dispatchId // empty' "$1" 2>/dev/null) || return 1
    [ -z "$id" ] || [ "$id" = "$2" ] || return 1
  fi
  if [ -n "${3:-}" ]; then
    rec=$(jq -r '.recordedDispatchId // empty' "$1" 2>/dev/null) || return 1
    [ -z "$rec" ] || [ "$rec" = "$3" ] || return 1
  fi
  printf '%s\n' "$v"
}

# Write DISPATCH's first-idle observation to MARKER_FILE, recording the dispatch id whose chain
# the marker belongs to when RECORDED_DISPATCH is given.
idle_marker_write() { # MARKER_FILE DISPATCH EPOCH [RECORDED_DISPATCH]
  local M=$1 D=$2 S=$3 R=${4:-}
  if [ -n "$R" ]; then
    if ! { printf '{"dispatchId":"%s","recordedDispatchId":"%s","firstIdleAt":%s}\n' "$D" "$R" "$S" > "$M.tmp.$$" && mv "$M.tmp.$$" "$M"; }; then
      rm -f "$M.tmp.$$"
    fi
  elif ! { printf '{"dispatchId":"%s","firstIdleAt":%s}\n' "$D" "$S" > "$M.tmp.$$" && mv "$M.tmp.$$" "$M"; }; then
    rm -f "$M.tmp.$$"
  fi
}

# True when claim KEY has an idle marker owned by recorded dispatch D, either named after D,
# carrying recordedDispatchId D under a later dispatch's file name, or an older marker without
# recordedDispatchId that still has to be attributed under the claim lock.
idle_marker_exists_for() { # KEY DISPATCH
  local K=$1 D=$2 F RID
  [ -n "$D" ] || return 1
  [ -f "$(idle_marker_file "$K" "$D")" ] && return 0
  for F in "$(claim_dir "$K")"/idle-worker-*.json; do
    [ -f "$F" ] || continue
    RID=$(jq -r '.recordedDispatchId // empty' "$F" 2>/dev/null) || RID=""
    if [ -n "$RID" ]; then
      [ "$RID" = "$D" ] && return 0
    else
      return 0
    fi
  done
  return 1
}

# Remove the idle markers owned by recorded dispatch REC on claim KEY, keeping marker file KEEP
# when non-empty. Markers carrying recordedDispatchId REC are matched without reading any chain.
# Markers named after the chain ids last read by worker_chain_fields or passed as EXTRA are also
# removed, and older markers without recordedDispatchId are attributed by reading REC's chain so
# other stale ids' markers are never touched. Call only on real sweeps.
idle_marker_clear_for() { # KEY RECORDED KEEP [EXTRA_CHAIN_DISPATCH...]
  local K=$1 REC=$2 KEEP=${3:-} F RID DID CHAIN="" LEGACY="" D
  if [ $# -ge 3 ]; then shift 3; else set --; fi
  for D in ${SF_CHAIN_IDS:-} "$@"; do
    [ -n "$D" ] || continue
    CHAIN="$CHAIN $D"
  done
  for F in "$(claim_dir "$K")"/idle-worker-*.json; do
    [ -f "$F" ] || continue
    if [ -n "$KEEP" ] && [ "$F" = "$KEEP" ]; then continue; fi
    RID=$(jq -r '.recordedDispatchId // empty' "$F" 2>/dev/null) || RID=""
    if [ -n "$REC" ] && [ "$RID" = "$REC" ]; then
      rm -f "$F"
      continue
    fi
    [ -z "$RID" ] || continue
    DID=$(jq -r '.dispatchId // empty' "$F" 2>/dev/null) || DID=""
    if [ -n "$DID" ]; then
      case " $CHAIN " in *" $DID "*) rm -f "$F"; continue;; esac
    fi
    LEGACY="$LEGACY $F"
  done
  if [ -z "$LEGACY" ] || [ -z "$REC" ]; then return 0; fi
  CHAIN=$( ( worker_chain_fields "$REC" >/dev/null 2>&1 && printf '%s' "$SF_CHAIN_IDS" ) )
  [ -n "$CHAIN" ] || return 0
  for F in $LEGACY; do
    [ -f "$F" ] || continue
    DID=$(jq -r '.dispatchId // empty' "$F" 2>/dev/null) || DID=""
    if [ -n "$DID" ]; then
      case " $CHAIN " in *" $DID "*) rm -f "$F";; esac
    fi
  done
}

# Parse the progress timestamp from the last worker_show_fields call as epoch seconds. Missing,
# empty or unreadable values fail so callers ignore them instead of aging a worker further.
worker_progress_epoch() {
  local t=${WORKER_PROGRESS:-} e
  [ -n "$t" ] || return 1
  e=$(ts_to_epoch "$t" 2>/dev/null) || return 1
  case "$e" in ''|*[!0-9]*) return 1;; esac
  [ "$e" -gt 0 ] || return 1
  printf '%s\n' "$e"
}

# Keep the first-idle marker for the latest dispatch in a live worker's chain when it still
# reports done/idle, or remove the markers for the chain when the worker is working, settled,
# unreadable or blocked by a guard so a later idle period starts fresh. A new observation for a
# newly handed-on dispatch always replaces the earlier dispatch's observation, which is removed.
# When the worker reported progress newer than the stored observation, move the marker forward
# to that progress time so the idle interval restarts from the newer work. Must run under the
# per-ticket claim lock and only on real sweeps.
idle_observe_live() { # KEY DISPATCH
  local K=$1 D=$2 TGT M NOW SINCE
  [ "$DRY" = 0 ] || return 0
  TGT=${IDLE_LATEST_D:-$D}
  M=$(idle_marker_file "$K" "$TGT")
  if [ -n "${IDLE_LIVE_D:-}" ] && [ "$IDLE_LIVE_D" = "$TGT" ]; then
    idle_marker_clear_for "$K" "$D" "$M" "$TGT"
    if SINCE=$(idle_marker_since "$M" "$TGT" "$D" 2>/dev/null); then
      if [ -n "${IDLE_LIVE_SINCE:-}" ] && [ "$IDLE_LIVE_SINCE" -gt "$SINCE" ]; then
        idle_marker_write "$M" "$TGT" "$IDLE_LIVE_SINCE" "$D"
      fi
      return 0
    fi
    NOW=$(now_epoch)
    idle_marker_write "$M" "$TGT" "$NOW" "$D"
  else
    idle_marker_clear_for "$K" "$D" "" "$TGT"
  fi
}

# True (0) when DISPATCH on claim KEY is idle long enough to close: the claim is not onHold,
# has no live pull request lock or merge queue entry and no future review wait, and worker-show
# reports a real idle shape: a settled worker (succeeded/failed/stopped whose terminal may still
# be reclaimable, or already released), or a live worker whose turn is finished (activity done;
# idle is accepted for older hosts). A live working worker, an unrecognized or missing activity
# and an unreadable worker-show are never treated as idle. A settled worker's age comes from
# its newest worker/dispatch timestamp (verified real shapes set worker.updatedAt and
# dispatch.completedAt at settlement), with an already released terminal due regardless so its
# claim marker can be cleared; a live worker is aged from its first-idle observation marker,
# moved forward to WORKER_PROGRESS when that reports newer work, so a long turn cannot make it
# look idle immediately and progress after an old observation protects it again. A missing or
# unreadable progress time is ignored. Judges the latest dispatch in D's handedOnTo chain and
# sets IDLE_DUE_D to that latest dispatch (the one to stop or release), IDLE_DUE_AGE_H,
# IDLE_LATEST_D (the latest dispatch in the chain when it was read), IDLE_LIVE_D (that latest
# dispatch observed live and idle, due or not) and IDLE_LIVE_SINCE (the epoch its age is
# measured from when live). The idle marker is keyed to that latest dispatch and never to an
# earlier dispatch in the chain. Also resets WORKER_GONE=0 and SF_CHAIN_IDS up front, before any
# early return that skips the worker-show read, so a caller checking WORKER_GONE or the chain ids
# after a 1 never sees a leftover value from an earlier dispatch or ticket. Pure read: takes no
# lock and changes nothing.
idle_dispatch_due() { # KEY DISPATCH
  local K=$1 D=$2 F ONHOLD STAGE PR OWNER RWU NOW STAMPS T E NEWEST BAD_TS AGE ELIGIBLE=0 M SINCE PROG RC TGT
  IDLE_DUE_D=""
  IDLE_DUE_AGE_H=""
  IDLE_LATEST_D=""
  IDLE_LIVE_D=""
  IDLE_LIVE_SINCE=""
  SF_CHAIN_IDS=""
  WORKER_GONE=0
  F="$(claim_dir "$K")/state.json"
  [ -f "$F" ] || return 1
  [ -n "$D" ] || return 1
  ONHOLD=$(jq -r '.onHold // false' "$F" 2>/dev/null)
  [ "$ONHOLD" != "true" ] || return 1
  STAGE=$(jq -r '.stage // empty' "$F" 2>/dev/null)
  [ -n "$STAGE" ] || return 1
  PR=$(jq -r '.prNumber // empty | select(type=="number")' "$F" 2>/dev/null)
  if [[ "$PR" =~ ^[0-9]+$ ]] && "$LOCK_BIN" show "pr-$PR" >/dev/null 2>&1; then return 1; fi
  # The sweep selects a project, so this show checks this repository's merge-queue-<slug> lock.
  # An unreadable lock state counts as held so idle cleanup does not act during a merge.
  RC=0; OWNER=$("$LOCK_BIN" show merge-queue 2>/dev/null) || RC=$?
  case "$RC" in
    0) ;;
    1) OWNER="";;
    *) return 1;;
  esac
  case "$OWNER" in merge-"$K"-pr*) return 1;; esac
  RWU=$(jq -r '.reviewWaitUntil // empty' "$F" 2>/dev/null)
  NOW=$(now_epoch)
  if [[ "$RWU" =~ ^[0-9]+$ ]] && [ "$RWU" -gt "$NOW" ]; then return 1; fi
  # Judge the latest dispatch in D's handedOnTo chain so a settled dispatch that handed on
  # to a live worker is not closed as idle, and an unreadable chain is left alone.
  worker_chain_fields "$D"; RC=$?
  [ "$RC" = 0 ] || return 1
  [ "${WORKER_GONE:-0}" = 1 ] && return 1
  TGT=${SF_CHAIN_DISPATCH:-$D}
  IDLE_LATEST_D=$TGT
  if ! worker_state_settled; then
    worker_activity_idle || return 1
    IDLE_LIVE_D=$TGT
    M=$(idle_marker_file "$K" "$TGT")
    SINCE=$(idle_marker_since "$M" "$TGT" "$D" 2>/dev/null) || SINCE=""
    [ -n "$SINCE" ] || return 1
    if PROG=$(worker_progress_epoch); then
      if [ "$PROG" -gt "$SINCE" ]; then SINCE=$PROG; fi
    fi
    IDLE_LIVE_SINCE=$SINCE
    AGE=$(( NOW - SINCE ))
    if [ "$AGE" -le "$MAX_IDLE_SEC" ]; then return 1; fi
    IDLE_DUE_D=$TGT
    IDLE_DUE_AGE_H=$(( AGE / 3600 ))
    return 0
  fi
  if [ "$WORKER_TERMINAL" = released ]; then
    IDLE_DUE_D=$TGT
    IDLE_DUE_AGE_H=0
    return 0
  fi
  ELIGIBLE=1
  [ "$ELIGIBLE" = 1 ] || return 1
  STAMPS=$(printf '%s\n%s\n%s\n' "$WORKER_UPDATED" "$WORKER_COMPLETED" "$WORKER_PROGRESS")
  NEWEST=0; BAD_TS=0
  while IFS= read -r T; do
    [ -n "$T" ] || continue
    E=$(ts_to_epoch "$T" 2>/dev/null) || E=""
    if ! [[ "$E" =~ ^[0-9]+$ ]]; then BAD_TS=1; break; fi
    [ "$E" -gt "$NEWEST" ] && NEWEST=$E
  done <<< "$STAMPS"
  { [ "$BAD_TS" = 0 ] && [ "$NEWEST" -gt 0 ]; } || return 1
  AGE=$(( NOW - NEWEST ))
  if [ "$AGE" -le "$MAX_IDLE_SEC" ]; then return 1; fi
  IDLE_DUE_D=$TGT
  IDLE_DUE_AGE_H=$(( AGE / 3600 ))
  return 0
}

# True (0) when a live idle worker DISPATCH on claim KEY needs the idle path now: its stop is due,
# or no first idle observation is recorded yet, or the recorded observation must move forward to
# newer progress. Shared by the current and stranded dispatch checks in assess_finished_claim_locked.
# A working, settled, unreadable or young idle worker with a current marker returns 1. Pure read.
idle_path_wake_needed() { # KEY DISPATCH
  local K=$1 D=$2 M CUR
  if idle_dispatch_due "$K" "$D"; then return 0; fi
  [ -n "${IDLE_LIVE_D:-}" ] || return 1
  M=$(idle_marker_file "$K" "$IDLE_LIVE_D")
  CUR=$(idle_marker_since "$M" "$IDLE_LIVE_D" "$D" 2>/dev/null) || CUR=""
  [ -z "$CUR" ] && return 0
  if [ -n "${IDLE_LIVE_SINCE:-}" ] && [ "$IDLE_LIVE_SINCE" -gt "$CUR" ]; then return 0; fi
  return 1
}

process_idle_worker() { # KEY [FIN_STATE]
  local K=$1 FIN=${2:-} F D D2 TARGET STOPPED STOPPED2 STAGE OUTCOME M CUR LJ
  F="$(claim_dir "$K")/state.json"
  [ -f "$F" ] || return 0
  D=$(jq -r '.dispatchId // empty' "$F" 2>/dev/null) || return 0
  [ -n "$D" ] || return 0
  STOPPED=$(jq -r '.stoppedDispatchId // empty' "$F" 2>/dev/null)
  [ "$STOPPED" != "$D" ] || return 0
  if ! claim_worker_not_at_stage "$K" "$FIN"; then
    # process_finished_claim checks worker liveness before any Linear read so a live worker
    # rules out a release without a network call, leaving FIN_STATE empty here. Only when the
    # worker is actually due to be closed do we read the ticket state to see whether the claim's
    # ticket is finished, because a finished ticket counts as not at stage for the idle path.
    [ -z "$FIN" ] || return 0
    [ "$PENDING" = 1 ] && return 0
    if ! idle_dispatch_due "$K" "$D"; then
      # A finished ticket's working worker is still at the claim's stage with FIN_STATE empty.
      # When an idle marker exists for this dispatch or the latest dispatch in its chain, clear
      # or reset it under the claim lock by the same idle_observe_live rules the idle path uses,
      # so a later idle period starts fresh; without a marker there is nothing to change, and dry
      # runs write nothing.
      idle_marker_exists_for "$K" "$D" || return 0
      [ "$DRY" = 0 ] || return 0
      if ! "$CLAIMCTL" lock "$K" >/dev/null 2>&1; then return 0; fi
      CLEANUP_LOCKED_KEY=$K
      trap cleanup_release_lock EXIT
      if [ -f "$F" ]; then
        D2=$(jq -r '.dispatchId // empty' "$F" 2>/dev/null) || D2=""
        STOPPED2=$(jq -r '.stoppedDispatchId // empty' "$F" 2>/dev/null) || STOPPED2=""
        if [ "$D2" = "$D" ] && [ "$STOPPED2" != "$D2" ] && ! idle_dispatch_due "$K" "$D2"; then
          idle_observe_live "$K" "$D2"
        fi
      fi
      cleanup_release_lock
      trap - EXIT
      return 0
    fi
    FIN=""
    if LJ=$(retry orca linear issue "$K" --json 2>/dev/null); then
      FIN=$(printf '%s\n' "$LJ" | jq -r '(.result.issue.state | if type=="object" then . else {name:.} end) as $s
        | if ((($s.type // "") | tostring | ascii_downcase) == "canceled") or (($s.name // "") == "Canceled") then "Canceled"
          elif (($s.name // "") == "Done") then "Done"
          else (($s.name // "") | tostring) end' 2>/dev/null) || FIN=""
    fi
    case "$FIN" in Done|Canceled) ;; *) return 0;; esac
    claim_worker_not_at_stage "$K" "$FIN" || return 0
  fi
  if ! "$CLAIMCTL" lock "$K" >/dev/null 2>&1; then return 0; fi
  CLEANUP_LOCKED_KEY=$K
  trap cleanup_release_lock EXIT
  if [ ! -f "$F" ]; then
    echo "skipped idle stop for $K: claim was released"
    [ "$DRY" = 1 ] || log "$K" worker "skipped idle stop: claim was released"
    cleanup_release_lock
    trap - EXIT
    return 0
  fi
  D2=$(jq -r '.dispatchId // empty' "$F" 2>/dev/null) || D2=""
  STOPPED2=$(jq -r '.stoppedDispatchId // empty' "$F" 2>/dev/null) || STOPPED2=""
  if [ "$D2" != "$D" ]; then
    echo "skipped idle stop for $K: dispatch changed from $D to ${D2:-none}"
    [ "$DRY" = 1 ] || log "$K" worker "skipped idle stop for $D: dispatch changed to ${D2:-none}"
    cleanup_release_lock
    trap - EXIT
    return 0
  fi
  if [ -z "$D2" ] || [ "$STOPPED2" = "$D2" ]; then
    cleanup_release_lock
    trap - EXIT
    return 0
  fi
  IDLE_LATEST_D=""
  IDLE_LIVE_D=""
  IDLE_LIVE_SINCE=""
  SF_CHAIN_IDS=""
  if claim_worker_not_at_stage "$K" "$FIN" && idle_dispatch_due "$K" "$D2"; then
    STAGE=$(jq -r '.stage // empty' "$F" 2>/dev/null)
    TARGET=${IDLE_DUE_D:-$D2}
    if [ "$STOPPED2" = "$TARGET" ]; then
      cleanup_release_lock
      trap - EXIT
      return 0
    fi
    if [ "$DRY" = 1 ]; then
      echo "would stop worker $TARGET for $K (claim $STAGE, idle ${IDLE_DUE_AGE_H}h)"
    else
      M=$(idle_marker_file "$K" "$TARGET")
      idle_marker_clear_for "$K" "$D2" "$M" "$TARGET"
      CUR=$(idle_marker_since "$M" "$TARGET" "$D2" 2>/dev/null) || CUR=""
      if [ -n "$CUR" ] && [ -n "${IDLE_LIVE_SINCE:-}" ] && [ "$IDLE_LIVE_SINCE" -gt "$CUR" ]; then
        idle_marker_write "$M" "$TARGET" "$IDLE_LIVE_SINCE" "$D2"
      fi
      # shellcheck disable=SC2034 # read by bin/lib.sh idle_progress_guard
      SF_IDLE_GUARD_MARKER=$M
      SF_IDLE_GUARD_RESET=0
      stop_stage_worker "$K" "claim $STAGE, idle ${IDLE_DUE_AGE_H}h" 1 1 "$D2" "$TARGET"
      OUTCOME=${STOP_STAGE_OUTCOME:-}
      # shellcheck disable=SC2034 # read by bin/lib.sh idle_progress_guard
      SF_IDLE_GUARD_MARKER=""
      if [ "$OUTCOME" = stopped ] && [ "$(jq -r '.stoppedDispatchId // empty' "$F" 2>/dev/null)" = "$TARGET" ]; then
        echo "stopped worker $TARGET for $K (claim $STAGE, idle ${IDLE_DUE_AGE_H}h)"
        STOPPED_WORKERS=$((STOPPED_WORKERS + 1))
      fi
      if [ "$OUTCOME" = stopped ] || [ "$OUTCOME" = skipped ]; then
        idle_marker_clear_for "$K" "$D2" "" "$TARGET"
      elif [ "$OUTCOME" = aborted ] && [ "${SF_IDLE_GUARD_RESET:-0}" != 1 ]; then
        idle_marker_clear_for "$K" "$D2" "" "$TARGET"
      fi
    fi
  else
    idle_observe_live "$K" "$D2"
  fi
  cleanup_release_lock
  trap - EXIT
  return 0
}

# jq filter: the set of stranded dispatch ids pending a stop retry, merging staleDispatchIds
# with any earlier single-value staleDispatchId field (a claim written before that array
# existed), deduplicated.
SF_STALE_IDS_FILTER='((.staleDispatchIds // []) + (if (.staleDispatchId // "") != "" then [.staleDispatchId] else [] end)) | unique'

clear_stale_dispatch() { # KEY DISPATCH
  local K=$1 D=$2 F
  F="$(claim_dir "$K")/state.json"
  [ -f "$F" ] || return 0
  jq --arg d "$D" \
    '.staleDispatchIds = ((.staleDispatchIds // []) - [$d])
     | (if (.staleDispatchId? // "") == $d then del(.staleDispatchId) else . end)
     | (if ((.staleDispatchIds // []) | length) == 0 then del(.staleDispatchIds) else . end)' \
    "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
}

# A stale dispatch is a worker whose claim moved on to a new stage or a fresh claim while it was
# not closed (a worker that had not reported stays alone at the transition, or a stop failed).
# The claim is no longer at that worker's stage, so the idle sweep revisits each id with the same
# guards and age threshold as the current dispatch, closing the latest dispatch in its handedOnTo
# chain and keeping the recorded id until that latest dispatch is confirmed closed. Every id
# stays recorded until its own close succeeds, worker-show confirms its terminal is already
# released, or worker-show confirms the recorded dispatch itself is gone (dispatch_not_found
# with no chain hops); one failing id never blocks a retry of the others.
retry_stale_dispatch() { # KEY
  local K=$1 F ids D TARGET SRC M CUR
  F="$(claim_dir "$K")/state.json"
  [ -f "$F" ] || return 0
  ids=$(jq -r "$SF_STALE_IDS_FILTER | .[]" "$F" 2>/dev/null) || return 0
  [ -n "$ids" ] || return 0
  if ! "$CLAIMCTL" lock "$K" >/dev/null 2>&1; then return 0; fi
  CLEANUP_LOCKED_KEY=$K
  trap cleanup_release_lock EXIT
  ids=$(jq -r "$SF_STALE_IDS_FILTER | .[]" "$F" 2>/dev/null)
  while IFS= read -r D; do
    [ -n "$D" ] || continue
    if [ "$(jq -r '.stoppedDispatchId // empty' "$F" 2>/dev/null)" = "$D" ]; then
      if [ "$DRY" = 1 ]; then
        echo "would clear stale dispatch $D for $K"
      else
        clear_stale_dispatch "$K" "$D"
        idle_marker_clear_for "$K" "$D" "" "$D"
      fi
      continue
    fi
    if ! idle_dispatch_due "$K" "$D"; then
      if [ "${WORKER_GONE:-0}" = 1 ] && [ "${SF_CHAIN_HOPS:-0}" -eq 0 ]; then
        if [ "$DRY" = 1 ]; then
          echo "would clear stale dispatch $D for $K"
        else
          clear_stale_dispatch "$K" "$D"
          idle_marker_clear_for "$K" "$D" "" "$D"
        fi
        continue
      fi
      if [ "${WORKER_GONE:-0}" = 1 ]; then
        # A later dispatch in the chain is gone: the chain could not be read, so keep the
        # recorded id and leave its marker alone for a later sweep.
        continue
      fi
      idle_observe_live "$K" "$D"
      continue
    fi
    TARGET=${IDLE_DUE_D:-$D}
    if [ "$DRY" = 1 ]; then
      echo "would stop stranded worker $TARGET for $K"
    else
      M=$(idle_marker_file "$K" "$TARGET")
      idle_marker_clear_for "$K" "$D" "$M" "$TARGET"
      CUR=$(idle_marker_since "$M" "$TARGET" "$D" 2>/dev/null) || CUR=""
      if [ -n "$CUR" ] && [ -n "${IDLE_LIVE_SINCE:-}" ] && [ "$IDLE_LIVE_SINCE" -gt "$CUR" ]; then
        idle_marker_write "$M" "$TARGET" "$IDLE_LIVE_SINCE" "$D"
      fi
      # shellcheck disable=SC2034 # read by bin/lib.sh idle_progress_guard
      SF_IDLE_GUARD_MARKER=$M
      SF_IDLE_GUARD_RESET=0
      stop_dispatch "$TARGET" 1; SRC=$?
      # shellcheck disable=SC2034 # read by bin/lib.sh idle_progress_guard
      SF_IDLE_GUARD_MARKER=""
      if [ $SRC -eq 0 ]; then
        clear_stale_dispatch "$K" "$D"
        idle_marker_clear_for "$K" "$D" "" "$TARGET"
        echo "stopped stranded worker $TARGET for $K"
        log "$K" worker "stopped stranded worker $TARGET"
        STOPPED_WORKERS=$((STOPPED_WORKERS + 1))
      elif [ $SRC -eq "$SF_STOP_ABORTED" ]; then
        [ "${SF_IDLE_GUARD_RESET:-0}" = 1 ] || idle_marker_clear_for "$K" "$D" "" "$TARGET"
      else
        echo "WARNING: stranded worker stop failed for $TARGET" >&2
        log "$K" worker "WARNING: stranded worker stop failed for $TARGET"
      fi
    fi
  done <<< "$ids"
  cleanup_release_lock
  trap - EXIT
  return 0
}

# Close the claim of a finished ticket under the per-ticket claim lock. The assessor makes the decision;
# this actor only reports it (and logs the unreadable keeps), releases the claim with no Linear write
# on a real sweep, or changes nothing under --dry. A busy lock prints a kept line and leaves the claim; an
# assessor keep decided before the ticket read prints nothing because the ticket is not known to be finished.
process_finished_claim() { # KEY
  local K=$1 F RD SD
  F="$(claim_dir "$K")/state.json"
  FIN_STATE=""; FC_DECISION=""; FC_REASON=""; FC_STATE_READ=0; FC_IDLE_PENDING=0; FC_DROP_STALE_IDS=""
  if ! "$CLAIMCTL" lock "$K" >/dev/null 2>&1; then
    case "$(jq -r '.stage // empty' "$F" 2>/dev/null)" in ""|done|released) return 0;; esac
    echo "kept claim $K: claim lock busy"
    return 0
  fi
  CLEANUP_LOCKED_KEY=$K
  trap cleanup_release_lock EXIT
  if [ -f "$F" ]; then
    assess_finished_claim_locked "$K"
  else
    FC_DECISION=none; FC_REASON=""
  fi
  if [ "$DRY" = 0 ] && [ -n "${FC_DROP_STALE_IDS:-}" ]; then
    while IFS= read -r SD; do
      [ -n "$SD" ] || continue
      clear_stale_dispatch "$K" "$SD"
      idle_marker_clear_for "$K" "$SD" "" "$SD"
    done <<< "$FC_DROP_STALE_IDS"
  fi
  case "$FC_DECISION" in
    release)
      if [ "$DRY" = 1 ]; then
        echo "would release claim $K (ticket $FIN_STATE)"
        dry_mark_claim_released "$K"
      elif "$CLAIMCTL" release "$K" released; then
        echo "released claim $K (ticket $FIN_STATE)"
        log "$K" cleanup "released claim: ticket $FIN_STATE (no label, comment or status change)"
        RD=$(jq -r '.dispatchId // empty' "$F" 2>/dev/null) || RD=""
        [ -z "$RD" ] || idle_marker_clear_for "$K" "$RD" "" "$RD"
      else
        echo "failed to release claim $K (ticket $FIN_STATE)"
        log "$K" cleanup "release failed: claim $K (ticket $FIN_STATE)"
      fi;;
    keep)
      if [ "$FC_STATE_READ" = 1 ]; then
        echo "kept claim $K: $FC_REASON"
        if [ "$DRY" = 0 ]; then
          case "$FC_REASON" in
            "cannot read Linear issue "*|worker*" status could not be read"*)
              log "$K" cleanup "kept claim: $FC_REASON";;
          esac
        fi
      fi;;
  esac
  cleanup_release_lock
  trap - EXIT
  return 0
}

check_pending() {
  local W name base num key rc aged P own CF CD CKEY
  if [ -d "$WORKSPACES" ]; then
    for W in "$WORKSPACES"/*; do
      [ -d "$W" ] && [ ! -L "$W" ] || continue
      is_checkout "$W" && continue
      name=${W##*/}
      case "$name" in score-*) continue ;; esac
      if ! [[ "$name" =~ ^([a-z0-9]+)-([0-9]+)(-.*)?$ ]]; then
        continue
      fi
      base=${BASH_REMATCH[1]}; num=${BASH_REMATCH[2]}
      key=$(printf '%s-%s' "$base" "$num" | tr 'a-z' 'A-Z')
      if ! "$CLAIMCTL" lock "$key" >/dev/null 2>&1; then
        continue
      fi
      CLEANUP_LOCKED_KEY=$key
      trap cleanup_release_lock EXIT
      assess_workspace_locked "$name" "$W" "$key"
      cleanup_release_lock
      trap - EXIT
      case "$WS_DECISION" in
        remove) return 0 ;;
        error)
          echo "cleanup: ${WS_ERR:-$WS_REASON}" >&2
          return 2
          ;;
      esac
    done
    for W in "$WORKSPACES"/*; do
      [ -d "$W" ] && [ ! -L "$W" ] || continue
      is_checkout "$W" && continue
      name=${W##*/}
      case "$name" in score-*) ;; *) continue ;; esac
      score_workspace_pr "$name" || continue
      if "$LOCK_BIN" show "score-$PROJECT_SLUG-$SW_PR" >/dev/null 2>&1; then
        continue
      fi
      is_aged "$W"; aged=$?
      if [ $aged -eq 2 ]; then
        echo "cleanup: cannot read age of $W" >&2
        return 2
      fi
      [ $aged -eq 0 ] && return 0
    done
  fi
  for CF in "$CLAIMS"/*/state.json "$CLAIM_ROOT"/*/state.json; do
    [ -f "$CF" ] || continue
    CD=${CF%/*}
    CKEY=${CD##*/}
    [ "$CD" = "$(claim_dir "$CKEY")" ] || continue
    if ! "$CLAIMCTL" lock "$CKEY" >/dev/null 2>&1; then
      continue
    fi
    CLEANUP_LOCKED_KEY=$CKEY
    trap cleanup_release_lock EXIT
    assess_finished_claim_locked "$CKEY"
    cleanup_release_lock
    trap - EXIT
    [ "$FC_DECISION" = "release" ] && return 0
    [ "$FC_IDLE_PENDING" = "1" ] && return 0
  done
  if [ -d "$TMP" ]; then
    for P in "$TMP"/score-*; do
      [ -d "$P" ] && [ ! -L "$P" ] || continue
      name=${P##*/}
      score_evidence_pr "$name" || continue
      evidence_owner_state "$P"; own=$?
      [ "$own" = 0 ] || continue
      if "$LOCK_BIN" show "score-$PROJECT_SLUG-$SE_PR" >/dev/null 2>&1; then
        continue
      fi
      is_aged "$P"; aged=$?
      if [ $aged -eq 2 ]; then
        echo "cleanup: cannot read age of $P" >&2
        return 2
      fi
      [ $aged -eq 0 ] && return 0
    done
  fi
  return 1
}

if [ "$PENDING" = 1 ]; then
  NAMES=$(policy_projects) || { echo "cleanup: cannot list projects" >&2; exit 2; }
  PENDING_RC=1
  if [ -n "$NAMES" ]; then
    while IFS= read -r project; do
      # shellcheck disable=SC2034 # sf_load_project exports FACTORY_PROJECT and claim checks read it
      FACTORY_PROJECT=$project
      if ! sf_load_project; then
        PENDING_RC=2
        continue
      fi
      WORKSPACES="$HOME/orca/workspaces/$REPO_NAME"
      check_pending
      rc=$?
      case "$rc" in
        0) [ "$PENDING_RC" = 2 ] || PENDING_RC=0 ;;
        1) ;;
        *) PENDING_RC=2 ;;
      esac
    done < <(printf '%s\n' "$NAMES")
  fi
  exit "$PENDING_RC"
fi

if [ "$DRY" = 0 ]; then
  git -C "$CHECKOUT" fetch -q origin "$BASE_BRANCH" >/dev/null 2>&1 || true
fi
cleanup_orphan_batch_refs

for FIN_F in "$CLAIMS"/*/state.json "$CLAIM_ROOT"/*/state.json; do
  [ -f "$FIN_F" ] || continue
  FIN_DIR=${FIN_F%/*}
  FIN_KEY=${FIN_DIR##*/}
  [ "$FIN_DIR" = "$(claim_dir "$FIN_KEY")" ] || continue
  process_finished_claim "$FIN_KEY"
  process_idle_worker "$FIN_KEY" "$FIN_STATE"
  retry_stale_dispatch "$FIN_KEY"
done
if [ -d "$WORKSPACES" ]; then
  for W in "$WORKSPACES"/*; do
    [ -d "$W" ] && [ ! -L "$W" ] || continue
    is_checkout "$W" && continue
    name=${W##*/}
    case "$name" in score-*) continue ;; esac
    process_workspace "$name" "$W"
  done
  for W in "$WORKSPACES"/*; do
    [ -d "$W" ] && [ ! -L "$W" ] || continue
    is_checkout "$W" && continue
    name=${W##*/}
    case "$name" in score-*) process_scoring_workspace "$name" "$W" ;; esac
  done
fi
if [ -d "$TMP" ]; then
  for P in "$TMP"/score-*; do
    [ -d "$P" ] && [ ! -L "$P" ] || continue
    process_evidence "${P##*/}" "$P"
  done
fi

SUMMARY="cleanup: removed $REMOVED_WS workspace(s), $REMOVED_SCORE scoring folder(s), held $HELD, failed $FAILED"
echo "$SUMMARY"
if [ "$DRY" = 0 ]; then
  log "" cleanup "$SUMMARY"
fi
[ "$FAILED" = 0 ] || exit 1
exit 0
