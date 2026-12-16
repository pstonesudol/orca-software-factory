#!/bin/bash
# approval.sh KEY PR   exit 0 if the owner has approved the merge, 1 otherwise. Prints how.
# Signals (the bots push as the owner, so a GitHub Approve is impossible):
#   1. the PR carries the label merge.approval.approvedLabel (merge-approved), or
#   2. a PR conversation comment whose whole body is exactly the command (/merge), written by the owner after the PR entered awaiting-approval.
# Bots must never add the approved label and must never post a comment that is only the command.
. "$(dirname "$0")/lib.sh"
K=$1; PR=$2; F="$(claim_dir "$K")/state.json"
LAB=$(approval_label); CMD=$(approval_cmd)
if cr_view "$REPO_GH" "$PR" labels 2>/dev/null | jq -r '.labels[]' | grep -qx "$LAB"; then echo "label $LAB"; exit 0; fi
ME=$(cr_whoami "$REPO_GH" 2>/dev/null)
[ -n "$ME" ] || exit 1   # an unreadable or empty user name must never match anything
SINCE=$(jq -r '.awaitingSince // "1970-01-01T00:00:00Z"' "$F" 2>/dev/null)
HIT=$(cr_list_comments "$REPO_GH" "$PR" 2>/dev/null | jq -r --arg me "$ME" --arg cmd "$CMD" --arg since "$SINCE" \
  '.[] | select(.author==$me) | select((.body|gsub("^\\s+|\\s+$";""))==$cmd) | select(.createdAt >= $since) | .createdAt' | tail -1)
[ -n "$HIT" ] && { echo "comment $CMD at $HIT"; exit 0; }
exit 1
