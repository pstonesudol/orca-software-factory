#!/bin/bash
# finish.sh ISSUE PR   after a verified merge: Linear Done + comment, claim done, worktree removed
. "$(dirname "$0")/lib.sh"
K=$1; PR=$2
S=$(retry cr_view "$REPO_GH" "$PR" state | jq -r .state); [ "$S" = "merged" ] || { echo "PR $PR is $S, not merged"; exit 1; }
for i in 1 2 3 4; do orca linear status set "$K" --to Done 2>&1 | grep -q -E "Set $K to Done" && break; sleep 5; done
CUR=$(orca linear issue "$K" --json | jq -r .result.issue.state.name); [ "$CUR" = "Done" ] || { echo "Linear status is $CUR"; exit 1; }
retry orca linear comment add "$K" --body "Merged: $(change_request_url "$PR") (squash, CI green, reviewer approved). Authored by AI" >/dev/null
"$SF/bin/claimctl.sh" release "$K" done
if jq -e '.scoring.enabled==true' "$POL" >/dev/null 2>&1 \
   && jq -e --arg k "$REPOSITORY_KEY" '((.scoring.repositories // []) | index($k)!=null)' "$POL" >/dev/null 2>&1; then
  (
    "$SF/bin/score-pr.sh" "$PR"
    rc=$?
    [ "$rc" -eq 0 ] || log "$K" score "FAILED: scorer exited $rc for PR $PR"
  ) >> "$SF/logs/score-pr.log" 2>&1 &
  log "$K" finish "scorer started in background for PR $PR"
fi
W=$(worktree_of "$K"); if [ -n "$W" ]; then rm -f "$W/FACTORY_PLAN.md"; orca worktree rm --worktree "path:$W" --json >/dev/null 2>&1; fi
log "$K" finish "PR $PR merged; Linear Done; claim released; worktree removed"
echo "$K done"
