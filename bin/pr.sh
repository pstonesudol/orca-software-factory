#!/bin/bash
# pr.sh ISSUE "conventional title (KEY)" bodyfile   push branch factory/KEY and open the PR
. "$(dirname "$0")/lib.sh"
K=$1; T=$2; B=$3
W=$(worktree_of "$K"); [ -n "$W" ] || { echo "no worktree" >&2; exit 1; }
git -C "$W" push -u origin "factory/$K" 2>&1 | tail -1
URL=$(cr_create "$REPO_GH" "$BASE_BRANCH" "factory/$K" "$T" "$B" 2>&1 | tail -1)
echo "$URL"
# Link the worktree to the GitLab merge request, the same way orca worktree set --pr links it to a GitHub PR (not wired
# in here: no script currently does that for GitHub, so GitHub behaviour is unchanged).
[ "$FORGE" = gitlab ] && orca worktree set --worktree "path:$W" --gitlab-mr "${URL##*/}" --json >/dev/null 2>&1
"$SF/bin/claimctl.sh" set-stage "$K" ci-wait
log "$K" pr "PR opened $URL"
