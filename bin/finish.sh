#!/bin/bash
# finish.sh ISSUE PR   after a verified merge: Linear Done + comment, claim done, worktree removed
# Exit 0 finished; exit 5 the per-ticket claim lock is busy (nothing was marked Done, retry next sweep); other nonzero = failure.
. "$(dirname "$0")/lib.sh"
K=$1; PR=$2
"$SF/bin/claimctl.sh" lock "$K"; rc=$?
if [ $rc -ne 0 ]; then
  [ $rc -eq 1 ] || exit $rc
  echo "claim busy: $K"; exit 5
fi
trap '"$SF/bin/claimctl.sh" unlock "$K"' EXIT
S=$(retry cr_view "$REPO_GH" "$PR" state | jq -r .state); [ "$S" = "merged" ] || { echo "PR $PR is $S, not merged"; exit 1; }
for _ in 1 2 3 4; do orca linear status set "$K" --to Done 2>&1 | grep -q -E "Set $K to Done" && break; sleep 5; done
CUR=$(orca linear issue "$K" --json | jq -r .result.issue.state.name); [ "$CUR" = "Done" ] || { echo "Linear status is $CUR"; exit 1; }
retry orca linear comment add "$K" --body "Merged: $(change_request_url "$PR") (squash, CI green, reviewer approved). Authored by AI" >/dev/null
"$SF/bin/claimctl.sh" release "$K" "done"
if jq -e '.scoring.enabled==true' "$POL" >/dev/null 2>&1 \
   && jq -e --arg k "$REPOSITORY_KEY" '((.scoring.repositories // []) | index($k)!=null)' "$POL" >/dev/null 2>&1; then
  # Detach fully: setsid puts the scorer in its own session so a caller's SIGHUP or process-group kill does not take it down;
  # plain nohup is the fallback where setsid is unavailable. The wrapper stays alive to log failures, including SIGKILL
  # (exit 137). SIGTERM/SIGINT (143/130) are already logged as STOPPED by score-pr.sh, so skip a second line for them.
  # On an unexpected exit the scorer's EXIT trap did not run, so release its lock here; safe because the child has exited.
  # A unique owner token identifies this run, so the release only removes the lock if owner.json still names this run.
  score_bg() {
    local rc=0 token
    token="score-pr-$$-$(date -u +%s)-${RANDOM:-0}"
    export SCORE_LOCK_TOKEN="$token"
    "$SF/bin/score-pr.sh" "$PR" || rc=$?
    case "$rc" in
      0|130|143) ;;
      *)
        log "$K" score "FAILED: scorer exited $rc for PR $PR"
        "$SF/bin/lock.sh" release "score-$PROJECT_SLUG-$PR" "$token"
        ;;
    esac
  }
  export -f score_bg log
  export SF PR K PROJECT_SLUG
  if command -v setsid >/dev/null 2>&1; then
    setsid nohup bash -c score_bg </dev/null >> "$SF/logs/score-pr.log" 2>&1 &
  else
    nohup bash -c score_bg </dev/null >> "$SF/logs/score-pr.log" 2>&1 &
  fi
  log "$K" finish "scorer started in background for PR $PR"
fi
# Cleanup after the merge. The ticket is already Done, so a failed step is logged and flagged needs-human, never fatal.
FAILED=""
post_finish_comment() { # BODY
  local found
  found=$(issue_comment_present "$K" "$1") || return 1
  [ "$found" != true ] || return 0
  orca linear comment add "$K" --body "$1" >/dev/null 2>&1
}
finish_fail() { # REASON
  log "$K" finish "REMOVAL FAILED: $1"
  FAILED="${FAILED:+$FAILED; }$1"
  if ! retry orca linear label add "$K" --label needs-human >/dev/null 2>&1; then
    log "$K" finish "WARNING: could not add needs-human label for $K"
  fi
  local body="Factory finish: $1. The merge is Done but cleanup needs a human. Authored by AI"
  if ! retry post_finish_comment "$body"; then
    log "$K" finish "WARNING: could not add needs-human comment for $K"
  fi
}
# Never force-remove the worktree or delete the branches while the branch tip has commits
# that are not in the merged PR. Only the PR's recorded head (or the claim's last recorded
# head) proves those commits were merged. A missing/unreadable head fails safe by keeping it.
PR_HEAD=""
branch_is_merged() { # TIP
  local tip=$1
  [ -n "$PR_HEAD" ] || return 1
  [ "$tip" = "$PR_HEAD" ] && return 0
  if ! git -C "$CHECKOUT" cat-file -e "$PR_HEAD^{commit}" 2>/dev/null; then
    git -C "$CHECKOUT" fetch -q origin "$PR_HEAD" >/dev/null 2>&1 || true
  fi
  git -C "$CHECKOUT" merge-base --is-ancestor "$tip" "$PR_HEAD" >/dev/null 2>&1
}
BRANCH_UNSAFE=0
BRANCH_EXISTS=0
if git -C "$CHECKOUT" show-ref --verify --quiet "refs/heads/factory/$K"; then
  BRANCH_EXISTS=1
  BRANCH_TIPS=("$(git -C "$CHECKOUT" rev-parse --verify "refs/heads/factory/$K")")
else
  BRANCH_TIPS=()
fi
HAS_ORIGIN=0
REMOTE_CHECK_OK=1
REMOTE_TIP=""
if git -C "$CHECKOUT" remote get-url origin >/dev/null 2>&1; then
  HAS_ORIGIN=1
  ROUT=$(git -C "$CHECKOUT" ls-remote --heads origin "refs/heads/factory/$K" 2>/dev/null); rls=$?
  if [ $rls -ne 0 ]; then
    REMOTE_CHECK_OK=0
  elif [ -n "$ROUT" ]; then
    REMOTE_TIP="${ROUT%%[[:space:]]*}"
    BRANCH_TIPS+=("$REMOTE_TIP")
  fi
fi
if [ "$BRANCH_EXISTS" = 1 ] || [ "${#BRANCH_TIPS[@]}" -gt 0 ] || [ "$REMOTE_CHECK_OK" = 0 ]; then
  if [ "$REMOTE_CHECK_OK" = 1 ]; then
    PR_HEAD=$(retry cr_view "$REPO_GH" "$PR" headSha 2>/dev/null | jq -r '.headSha // empty' 2>/dev/null)
    if [ -z "$PR_HEAD" ]; then
      PR_HEAD=$(jq -r '.awaitingHead // .reviewWaitHead // .botHead // empty' \
        "$SF/state/claims/$PROJECT_SLUG/$K/state.json" 2>/dev/null)
    fi
  fi
  UNSAFE_TIP=""
  if [ "$REMOTE_CHECK_OK" = 0 ]; then
    UNSAFE_TIP="remote branch factory/$K tip could not be read"
  else
    for tip in "${BRANCH_TIPS[@]}"; do
      if ! branch_is_merged "$tip"; then UNSAFE_TIP="$tip"; break; fi
    done
  fi
  if [ -n "$UNSAFE_TIP" ]; then
    BRANCH_UNSAFE=1
    finish_fail "factory/$K has commits not in the merged PR"
    log "$K" finish "branch factory/$K kept ($UNSAFE_TIP)"
  fi
fi
W=$(worktree_of "$K")
REMOVED="no worktree found"; KEEP=0
if [ -n "$W" ]; then
  if [ "$BRANCH_UNSAFE" = 1 ]; then
    log "$K" finish "worktree kept at $W because branch factory/$K has commits not in the merged PR"
    KEEP=1; REMOVED="worktree kept; branch kept"
  elif "$SF/bin/backup-worktree.sh" "$W" "$K"; then
    rm -f "$W/FACTORY_PLAN.md"
    orca worktree rm --worktree "path:$W" --force --json >/dev/null 2>&1; wrc=$?
    if [ $wrc -ne 0 ] || [ -d "$W" ]; then finish_fail "workspace removal failed for $W"; REMOVED="worktree removal failed"; else REMOVED="worktree removed"; fi
  else
    log "$K" finish "backup failed; worktree kept at $W"
    KEEP=1; REMOVED="backup failed; worktree kept"
    finish_fail "backup of $W failed, workspace and branch left in place"
  fi
elif [ "$BRANCH_UNSAFE" = 1 ]; then
  REMOVED="branch kept"
fi
if [ "$KEEP" = 0 ] && [ "$BRANCH_UNSAFE" = 0 ]; then
  if git -C "$CHECKOUT" show-ref --verify --quiet "refs/heads/factory/$K"; then
    if ! git -C "$CHECKOUT" branch -D "factory/$K" >/dev/null 2>&1 \
       && git -C "$CHECKOUT" show-ref --verify --quiet "refs/heads/factory/$K"; then
      finish_fail "local branch factory/$K deletion failed"
    fi
  fi
  RO=""; rrc=0
  # Delete only if the remote branch still points at the verified tip, so a commit pushed after the check is never dropped.
  [ "$HAS_ORIGIN" = 1 ] && [ -n "$REMOTE_TIP" ] && { RO=$(git -C "$CHECKOUT" push --force-with-lease="refs/heads/factory/$K:$REMOTE_TIP" origin ":refs/heads/factory/$K" 2>&1); rrc=$?; }
  if [ $rrc -ne 0 ] && ! echo "$RO" | grep -qiE "remote ref does not exist|unable to delete .*(does not exist|not found)"; then
    finish_fail "remote branch factory/$K deletion failed"
  fi
  [ -z "$FAILED" ] && REMOVED="$REMOVED; branch removed"
fi
log "$K" finish "PR $PR merged; Linear Done; claim released; $REMOVED" "$(jq -nc --arg p "$PR" '{event:"merged",pr:($p|tonumber? // $p)}')"
echo "$K done"
