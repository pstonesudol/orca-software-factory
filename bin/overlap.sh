#!/bin/bash
# overlap.sh KEY   hold a ticket whose plan touches files changed by an open pull request.
# Exit 0: no overlap (any earlier overlap hold is cleared), proceed.
# Exit 1: overlap, claim parked on the blocking PR and commented, stop.
# Exit 2: cannot determine the plan or the open pull requests, neither hold nor proceed.
. "$(dirname "$0")/lib.sh"
K=$1
[[ "$K" =~ ^[A-Za-z0-9]+-[0-9]+$ ]] || { echo "overlap: invalid issue key" >&2; exit 2; }
W=$(worktree_of "$K")
PLAN="${FACTORY_PLAN_PATH:-${W:+$W/FACTORY_PLAN.md}}"
read_plan() {
  [ -n "$PLAN" ] || return 1
  plan_files "$PLAN"
}
if ! PLAN_LIST=$(retry read_plan); then
  echo "overlap: cannot read plan for $K (${PLAN:-no worktree plan})" >&2
  exit 2
fi
read_prs() {
  local out
  out=$(cr_list "$REPO_GH" "number,state,headBranch,files" --state open --limit 100) || return 1
  printf '%s\n' "$out" | jq -e '
    type=="array" and all(.[];
      type=="object" and (.number|type)=="number" and (.headBranch|type)=="string"
      and ((.files // [])|type)=="array")' >/dev/null || return 1
  printf '%s\n' "$out"
}
if ! PRS=$(retry read_prs); then
  echo "overlap: cannot list open pull requests for $REPO_GH" >&2
  exit 2
fi
PLAN_JSON=$(jq -n --arg t "$PLAN_LIST" '
  $t | split("\n") | map(select(length>0))
  | reduce .[] as $x ([]; if index($x) then . else . + [$x] end)') || exit 2
MATCH=$(jq -n --argjson plan "$PLAN_JSON" --argjson prs "$PRS" --arg own "factory/$K" '
  [ $prs[]
    | select((.state // "open") | ascii_downcase == "open")
    | select(.headBranch != $own)
    | . as $pr
    | (($pr.files // []) | map(if type=="object" then .path elif type=="string" then . else empty end)) as $pf
    | ($plan | map(select(. as $f | ($pf | index($f)) != null))) as $hit
    | select(($hit | length) > 0)
    | {number: $pr.number, files: $hit}
  ] | .[0] // empty') || { echo "overlap: cannot compare plan files with open pull requests" >&2; exit 2; }

if [ -z "$MATCH" ]; then
  F="$(claim_dir "$K")/state.json"
  if [ -f "$F" ] && jq -e '(.overlapPr // null) != null or (.overlapFiles // null) != null' "$F" >/dev/null; then
    "$SF/bin/claimctl.sh" set-field "$K" onHold false || exit 2
    "$SF/bin/claimctl.sh" set-field "$K" overlapPr null || exit 2
    "$SF/bin/claimctl.sh" set-field "$K" overlapFiles null || exit 2
    log "$K" overlap "hold lifted"
  fi
  exit 0
fi
PRNUM=$(jq -r '.number' <<< "$MATCH")
OFILES=$(jq -r '.files | join(",")' <<< "$MATCH")
URL=$(retry change_request_url "$PRNUM") || { echo "overlap: cannot get URL for pull request $PRNUM" >&2; exit 2; }
"$SF/bin/claimctl.sh" set-field "$K" onHold true || exit 2
"$SF/bin/claimctl.sh" set-field "$K" overlapPr "$PRNUM" || exit 2
"$SF/bin/claimctl.sh" set-field "$K" overlapFiles "$OFILES" || exit 2
BODY="On hold: the plan touches files changed by open pull request PR $PRNUM (#$PRNUM): $URL. The ticket waits for that pull request to merge or close. Authored by AI"
found=$(issue_comment_present "$K" "$BODY") || { echo "overlap: cannot read comments for $K" >&2; exit 2; }
if [ "$found" != true ]; then
  retry orca linear comment add "$K" --body "$BODY" >/dev/null || { echo "overlap: cannot comment on $K" >&2; exit 2; }
fi
log "$K" overlap "held: PR $PRNUM overlaps $OFILES"
echo "held $K: waiting for PR $PRNUM ($OFILES)"
exit 1
