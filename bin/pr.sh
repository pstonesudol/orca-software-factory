#!/bin/bash
# pr.sh ISSUE "conventional title (KEY)" bodyfile   push branch factory/KEY and open the PR
. "$(dirname "$0")/lib.sh"
K=$1; T=$2; B=$3
W=$(worktree_of "$K"); [ -n "$W" ] || { echo "no worktree" >&2; exit 1; }
git -C "$W" push -u origin "factory/$K" 2>&1 | tail -1
URL=$(gh pr create -R "$REPO_GH" --base "$BASE_BRANCH" --head "factory/$K" --title "$T" --body-file "$B" 2>&1 | tail -1)
echo "$URL"
"$SF/bin/claimctl.sh" set-stage "$K" ci-wait
log "$K" pr "PR opened $URL"
