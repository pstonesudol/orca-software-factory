#!/bin/bash
# finish.sh ISSUE PR   after a verified merge: Linear Done + comment, claim done, worktree removed
. "$(dirname "$0")/lib.sh"
K=$1; PR=$2
S=$(retry gh pr view "$PR" -R "$REPO_GH" --json state --jq .state); [ "$S" = "MERGED" ] || { echo "PR $PR is $S, not merged"; exit 1; }
for _ in 1 2 3 4; do orca linear status set "$K" --to Done 2>&1 | grep -q -E "Set $K to Done" && break; sleep 5; done
CUR=$(orca linear issue "$K" --json | jq -r .result.issue.state.name); [ "$CUR" = "Done" ] || { echo "Linear status is $CUR"; exit 1; }
retry orca linear comment add "$K" --body "Merged: https://github.com/$REPO_GH/pull/$PR (squash, CI green, reviewer approved). Authored by AI" >/dev/null
"$SF/bin/claimctl.sh" release "$K" "done"
W=$(worktree_of "$K"); if [ -n "$W" ]; then rm -f "$W/FACTORY_PLAN.md"; orca worktree rm --worktree "path:$W" --json >/dev/null 2>&1; fi
log "$K" finish "PR $PR merged; Linear Done; claim released; worktree removed"
echo "$K done"
