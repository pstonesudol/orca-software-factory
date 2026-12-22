#!/bin/bash
# event-guard.sh pr <N> | key <KEY>   Event-triggered chats (github.ci_failed, github.review_comment, linear.issue_created, linear.issue_moved)
# run this FIRST. Exit 0: free to act. Exit 10: busy, the chat must exit silently: no comment, label, push, status change or
# any other touch of that PR or ticket (a one line result for the owner is fine).
# Busy means: a project PR lock is held (not stale), or an active claim exists for the ticket (implementation or idea
# lane, test claims included), or the ticket is an idea (label idea, spec-ready, approve-split) or has an excluded title
# prefix, or the pull request is not on a factory branch and does not carry the watch label while watching is on.
. "$(dirname "$0")/lib.sh"
busy() { echo "BUSY: $1"; exit 10; }
claim_active() { local s; s=$(jq -r .stage "$(claim_dir "$1")/state.json" 2>/dev/null); [ -n "$s" ] && [ "$s" != "done" ] && [ "$s" != "released" ]; }
excluded_prefix() { # TITLE -> 0 when it starts with an excluded title prefix
  local p
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    case "$1" in "$p"*) return 0;; esac
  done < <(jq -r '.linear.excludedTitlePrefixes[]?' "$POL")
  return 1
}
KEY=""
case $1 in
 pr) N=$2
   DIR=$(lock_dir "pr-$N")
   if [ -d "$DIR" ]; then
     since=$(jq -r .since "$DIR/owner.json" 2>/dev/null); age=$(( ( $(now_epoch) - $(iso_to_epoch "${since:-1970-01-01T00:00:00Z}") ) / 60 ))
     [ "$age" -lt 90 ] && busy "PR $N has an active lock held by $(jq -r .owner "$DIR/owner.json" 2>/dev/null)"
   fi
   V=$(retry cr_view "$REPO_GH" "$N" headBranch,labels,title 2>/dev/null)
   BR=$(echo "$V" | jq -r .headBranch 2>/dev/null); KEY=$(echo "$BR" | sed -n "s#^factory/\\($TEAM-[0-9]*\\)\$#\\1#p")
   if [ -z "$KEY" ]; then
     if ! watch_enabled; then
       echo "PR $N is not a factory branch ($BR): nothing to do"; exit 10
     fi
     WL=$(watch_label)
     if ! echo "$V" | jq -e --arg l "$WL" 'any(.labels[]?; . == $l)' >/dev/null 2>&1; then
       echo "PR $N is not a factory branch ($BR) and has no $WL label: nothing to do"; exit 10
     fi
     TT=$(echo "$V" | jq -r '.title // ""' 2>/dev/null)
     excluded_prefix "$TT" && busy "PR $N has an excluded title prefix"
     echo "FREE: PR $N carries the $WL label"; exit 0
   fi;;
 key) KEY=$2;;
 *) echo "usage: event-guard.sh pr N | key KEY"; exit 1;;
esac
claim_active "$KEY" && busy "$KEY has an active claim (stage $(jq -r .stage "$(claim_dir "$KEY")/state.json"))"
J=$(retry orca linear issue "$KEY" --json 2>/dev/null)
LAB=$(echo "$J" | jq -r '[.result.issue.labels[].name]|join(",")' 2>/dev/null); TT=$(echo "$J" | jq -r '.result.issue.title // ""' 2>/dev/null)
case ",$LAB," in *",idea,"*|*",spec-ready,"*|*",approve-split,"*) busy "$KEY belongs to the idea lane";; esac
excluded_prefix "$TT" && busy "$KEY has an excluded title prefix"
echo "FREE: $KEY has no lock, claim or idea label"; exit 0
