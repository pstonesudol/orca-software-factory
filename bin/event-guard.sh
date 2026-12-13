#!/bin/bash
# event-guard.sh pr <N> | key <KEY>   Event-triggered chats (github.ci_failed, github.review_comment, linear.issue_created, linear.issue_moved)
# run this FIRST. Exit 0: free to act. Exit 10: busy, the chat must exit silently: no comment, label, push, status change or
# any other touch of that PR or ticket (a one line result for the owner is fine).
# Busy means: a state/locks/pr-<N> lock is held (not stale), or an active claim exists for the ticket (implementation or idea
# lane, test claims included), or the ticket is an idea (label idea, spec-ready, approve-split) or has an excluded title prefix.
. "$(dirname "$0")/lib.sh"
busy() { echo "BUSY: $1"; exit 10; }
claim_active() { local s; s=$(jq -r .stage "$(claim_dir "$1")/state.json" 2>/dev/null); [ -n "$s" ] && [ "$s" != "done" ] && [ "$s" != "released" ]; }
KEY=""
case $1 in
 pr) N=$2
   if [ -d "$LOCKS/pr-$N" ]; then
     since=$(jq -r .since "$LOCKS/pr-$N/owner.json" 2>/dev/null); age=$(( ( $(now_epoch) - $(iso_to_epoch "${since:-1970-01-01T00:00:00Z}") ) / 60 ))
     [ "$age" -lt 90 ] && busy "PR $N has an active lock held by $(jq -r .owner "$LOCKS/pr-$N/owner.json" 2>/dev/null)"
   fi
   BR=$(retry gh pr view "$N" -R "$REPO_GH" --json headRefName --jq .headRefName 2>/dev/null); KEY=$(echo "$BR" | sed -n "s#^factory/\\($TEAM-[0-9]*\\)\$#\\1#p")
   [ -n "$KEY" ] || { echo "PR $N is not a factory branch ($BR): nothing to do"; exit 10; };;
 key) KEY=$2;;
 *) echo "usage: event-guard.sh pr N | key KEY"; exit 1;;
esac
claim_active "$KEY" && busy "$KEY has an active claim (stage $(jq -r .stage "$(claim_dir "$KEY")/state.json"))"
J=$(retry orca linear issue "$KEY" --json 2>/dev/null)
LAB=$(echo "$J" | jq -r '[.result.issue.labels[].name]|join(",")' 2>/dev/null); TT=$(echo "$J" | jq -r '.result.issue.title // ""' 2>/dev/null)
case ",$LAB," in *",idea,"*|*",spec-ready,"*|*",approve-split,"*) busy "$KEY belongs to the idea lane";; esac
for p in $(jq -r '.linear.excludedTitlePrefixes[]?' "$POL"); do case "$TT" in "$p"*) busy "$KEY has an excluded title prefix";; esac; done
echo "FREE: $KEY has no lock, claim or idea label"; exit 0
