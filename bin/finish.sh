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
finish_fail() { # REASON
  log "$K" finish "REMOVAL FAILED: $1"
  FAILED="${FAILED:+$FAILED; }$1"
  retry orca linear label add "$K" --label needs-human >/dev/null 2>&1
  retry orca linear comment add "$K" --body "Factory finish: $1. The merge is Done but cleanup needs a human. Authored by AI" >/dev/null 2>&1
}
W=$(worktree_of "$K")
REMOVED="no worktree found"; KEEP=0
if [ -n "$W" ]; then
  if "$SF/bin/backup-worktree.sh" "$W" "$K"; then
    rm -f "$W/FACTORY_PLAN.md"
    orca worktree rm --worktree "path:$W" --force --json >/dev/null 2>&1; wrc=$?
    if [ $wrc -ne 0 ] || [ -d "$W" ]; then finish_fail "workspace removal failed for $W"; REMOVED="worktree removal failed"; else REMOVED="worktree removed"; fi
  else
    log "$K" finish "backup failed; worktree kept at $W"
    KEEP=1; REMOVED="backup failed; worktree kept"
    finish_fail "backup of $W failed, workspace and branch left in place"
  fi
fi
if [ "$KEEP" = 0 ]; then
  if git -C "$CHECKOUT" show-ref --verify --quiet "refs/heads/factory/$K"; then
    if ! git -C "$CHECKOUT" branch -D "factory/$K" >/dev/null 2>&1 \
       && git -C "$CHECKOUT" show-ref --verify --quiet "refs/heads/factory/$K"; then
      finish_fail "local branch factory/$K deletion failed"
    fi
  fi
  RO=""; rrc=0
  git -C "$CHECKOUT" remote get-url origin >/dev/null 2>&1 && { RO=$(git -C "$CHECKOUT" push origin --delete "factory/$K" 2>&1); rrc=$?; }
  if [ $rrc -ne 0 ] && ! echo "$RO" | grep -qiE "remote ref does not exist|unable to delete .*(does not exist|not found)"; then
    finish_fail "remote branch factory/$K deletion failed"
  fi
  [ -z "$FAILED" ] && REMOVED="$REMOVED; branch removed"
fi
log "$K" finish "PR $PR merged; Linear Done; claim released; $REMOVED"
echo "$K done"
