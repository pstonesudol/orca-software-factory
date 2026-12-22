#!/bin/bash
# overlap.sh KEY   hold a ticket whose plan touches files changed by an open pull request or planned by another active claim.
# Exit 0: no overlap (any earlier overlap hold is cleared), proceed.
# Exit 1: overlap, claim parked on the blocking PR or ticket and commented, stop.
# Exit 2: cannot determine the plan, open pull requests, active claim plans, or the gate lock, neither hold nor proceed.
# Exit 3: the plan is readable but has no usable `## Files to change` list; reject it before the developer starts.
. "$(dirname "$0")/lib.sh"
K=$1
[[ "$K" =~ ^[A-Za-z0-9]+-[0-9]+$ ]] || { echo "overlap: invalid issue key" >&2; exit 2; }
W=$(worktree_of "$K")
PLAN="${FACTORY_PLAN_PATH:-${W:+$W/FACTORY_PLAN.md}}"
# Lift this claim's own overlap hold. An owner-decision hold carries none of these
# overlap fields and is never touched.
lift_overlap_hold() {
  local F
  F="$(claim_dir "$K")/state.json"
  if [ -f "$F" ] && jq -e '(.overlapPr // null) != null or (.overlapFiles // null) != null or (.overlapIssue // null) != null' "$F" >/dev/null; then
    "$SF/bin/claimctl.sh" set-field "$K" onHold false || exit 2
    "$SF/bin/claimctl.sh" set-field "$K" overlapPr null || exit 2
    "$SF/bin/claimctl.sh" set-field "$K" overlapFiles null || exit 2
    if jq -e '(.overlapIssue // null) != null' "$F" >/dev/null; then
      "$SF/bin/claimctl.sh" set-field "$K" overlapIssue null || exit 2
    fi
    log "$K" overlap "hold lifted"
  fi
}
# A policy switch turns the gate off completely. Nothing is compared and no lock is
# taken: only this claim's state file is written, so a contended lock must not turn a
# switched-off gate into exit 2.
if ! overlap_enabled; then
  lift_overlap_hold
  log "$K" overlap "check off (policy)"
  echo "overlap: check off (policy)"
  exit 0
fi
# Serialize the check-then-act for this project so two simultaneous gates cannot both
# pass against each other before either records its hold.
LOCK_NAME="overlap-$PROJECT_SLUG"
LOCK_OWNER="overlap-$K-$$"
LOCK_WAIT="${OVERLAP_LOCK_WAIT:-10}"
[ "${GH_TRY_FAST:-0}" = 1 ] && LOCK_WAIT="${OVERLAP_LOCK_WAIT:-2}"
LOCK_END=$(( $(now_epoch) + LOCK_WAIT ))
until "$SF/bin/lock.sh" acquire "$LOCK_NAME" "$LOCK_OWNER" >/dev/null 2>&1; do
  if [ "$(now_epoch)" -ge "$LOCK_END" ]; then
    echo "overlap: cannot acquire overlap gate lock $LOCK_NAME" >&2
    exit 2
  fi
  sleep 0.2 2>/dev/null || sleep 1
done
release_overlap_lock() { "$SF/bin/lock.sh" release "$LOCK_NAME" "$LOCK_OWNER" || true; }
trap release_overlap_lock EXIT
read_plan() {
  [ -n "$PLAN" ] || return 1
  plan_files "$PLAN"
}
# Open PR list must be complete. A list of 100 is the forge's page/limit boundary and may be
# truncated, and a per-PR file list of 100 may be capped by the forge: fail closed (exit 2)
# rather than call either "no overlap". GitLab's list leaves files null, so fetch each MR's
# files through cr_view and treat a failed or non-array file list as an error too.
read_prs() {
  local out count i num files fetched
  out=$(cr_list "$REPO_GH" "number,state,headBranch,files" --state open --limit 100) || return 1
  printf '%s\n' "$out" | jq -e '
    type=="array" and all(.[];
      type=="object" and (.number|type)=="number" and (.headBranch|type)=="string")' >/dev/null || return 1
  if ! printf '%s\n' "$out" | jq -e 'length < 100' >/dev/null; then
    echo "overlap: open pull request list reached 100 items; completeness cannot be established" >&2
    return 1
  fi
  count=$(printf '%s\n' "$out" | jq 'length') || return 1
  i=0
  while [ "$i" -lt "$count" ]; do
    num=$(printf '%s\n' "$out" | jq -r ".[$i].number") || return 1
    files=$(printf '%s\n' "$out" | jq -c ".[$i].files // null") || return 1
    if [ "$files" = null ]; then
      fetched=$(cr_view "$REPO_GH" "$num" files) || return 1
      files=$(printf '%s\n' "$fetched" | jq -c '.files') || return 1
      printf '%s\n' "$files" | jq -e 'type=="array"' >/dev/null || return 1
      out=$(printf '%s\n' "$out" | jq --argjson i "$i" --argjson f "$files" '.[$i].files = $f') || return 1
    fi
    if ! printf '%s\n' "$files" | jq -e '
      type=="array"
      and all(.[]; (type=="string") or (type=="object" and (.path|type)=="string"))
      and length < 100' >/dev/null; then
      echo "overlap: pull request $num has an unavailable or possibly capped file list" >&2
      return 1
    fi
    i=$((i+1))
  done
  printf '%s\n' "$out"
}
# Plans of other active implementation claims, so two factory tickets without PRs yet cannot
# both pass the gate and build into each other. A claim already held on another ticket
# (overlapIssue) is parked behind it and skipped so two claims cannot hold each other in a
# cycle. A claim held only on a pull request is still compared: if two PR-backed holds lift,
# the first claim to re-run the gate proceeds and the second then holds on the first.
# A claim whose ticket is already Done or Canceled is settled and skipped even when its old
# state file is still active, so a finished blocker cannot re-hold a waiting ticket forever.
read_other_plans() {
  local active k state w p pl out lstate json='[]'
  active=$("$SF/bin/claimctl.sh" active) || return 1
  while IFS= read -r k; do
    [ -n "$k" ] || continue
    [ "$k" = "$K" ] && continue
    state="$(claim_dir "$k")/state.json"
    [ -f "$state" ] || continue
    if jq -e '.onHold == true and (.overlapIssue // null) != null' "$state" >/dev/null 2>&1; then continue; fi
    w=$(worktree_of "$k")
    [ -n "$w" ] || continue
    p="$w/FACTORY_PLAN.md"
    [ -f "$p" ] && [ -r "$p" ] || continue
    out=$(orca linear issue "$k" --json 2>/dev/null) || return 1
    lstate=$(printf '%s\n' "$out" | jq -r '(.result.issue.state | if type=="object" then .name else . end) // empty' 2>/dev/null) || return 1
    case "$lstate" in
      Done|Canceled) continue;;
      ""|null) return 1;;
    esac
    pl=$(plan_files "$p") || return 1
    json=$(printf '%s\n' "$json" | jq --arg k "$k" --arg t "$pl" '
      ($t | split("\n") | map(select(length>0))) as $files
      | if ($files | length) > 0 then . + [{issue:$k, files:$files}] else . end') || return 1
  done <<< "$active"
  printf '%s\n' "$json"
}
if ! PLAN_LIST=$(retry read_plan); then
  echo "overlap: cannot read plan for $K (${PLAN:-no worktree plan})" >&2
  exit 2
fi
# Reject a readable plan that lists no files to change before any forge call or claim write.
if ! printf '%s\n' "$PLAN_LIST" | grep -q '[^[:space:]]'; then
  echo "overlap: plan for $K lists no files to change under ## Files to change ($PLAN)" >&2
  exit 3
fi
# Drop paths named by the global overlap.ignore glob list. A path not in the plan can
# never match either comparison, so filtering the plan list covers both open pull
# requests and other active claims' plans.
IGNORE_GLOBS=$(overlap_ignore_globs)
if [ -n "$IGNORE_GLOBS" ] && [ -n "$PLAN_LIST" ]; then
  KEPT_PLAN=""; DROPPED_PLAN=""
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    ignored=0
    while IFS= read -r g; do
      [ -n "$g" ] || continue
      # shellcheck disable=SC2254 # overlap.ignore entries are path globs on purpose
      case "$f" in
        $g) ignored=1; break;;
      esac
    done <<< "$IGNORE_GLOBS"
    if [ "$ignored" = 1 ]; then
      DROPPED_PLAN="${DROPPED_PLAN:+$DROPPED_PLAN, }$f"
    else
      KEPT_PLAN+="$f"$'\n'
    fi
  done <<< "$PLAN_LIST"
  if [ -n "$DROPPED_PLAN" ]; then
    echo "overlap: ignored by policy: $DROPPED_PLAN"
  fi
  PLAN_LIST="$KEPT_PLAN"
fi
if ! PRS=$(retry read_prs); then
  echo "overlap: cannot list open pull requests for $REPO_GH" >&2
  exit 2
fi
if ! CLAIM_PLANS=$(retry read_other_plans); then
  echo "overlap: cannot list active claim plans" >&2
  exit 2
fi
PLAN_JSON=$(jq -n --arg t "$PLAN_LIST" '
  $t | split("\n") | map(select(length>0))
  | reduce .[] as $x ([]; if index($x) then . else . + [$x] end)') || exit 2
MATCH=$(jq -n --argjson plan "$PLAN_JSON" --argjson prs "$PRS" --argjson claims "$CLAIM_PLANS" --arg own "factory/$K" '
  ([ $prs[]
    | select((.state // "open") | ascii_downcase == "open")
    | select(.headBranch != $own)
    | . as $pr
    | (($pr.files // []) | map(
        if type=="object" then
          (if (.path|type)=="string" then .path else empty end),
          (if ((.previousPath // null)|type)=="string" and .previousPath != "" then .previousPath else empty end)
        elif type=="string" then . else empty end)) as $pf
    | ($plan | map(select(. as $f | ($pf | index($f)) != null))) as $hit
    | select(($hit | length) > 0)
    | {kind:"pr", number: $pr.number, files: $hit}
  ] | .[0])
  // ([ $claims[]
    | . as $c
    | ($plan | map(select(. as $f | ($c.files | index($f)) != null))) as $hit
    | select(($hit | length) > 0)
    | {kind:"claim", issue: $c.issue, files: $hit}
  ] | .[0])
  // empty') || { echo "overlap: cannot compare plan files with open pull requests and active claims" >&2; exit 2; }

if [ -z "$MATCH" ]; then
  lift_overlap_hold
  exit 0
fi
KIND=$(jq -r '.kind' <<< "$MATCH")
OFILES=$(jq -r '.files | join(",")' <<< "$MATCH")
F="$(claim_dir "$K")/state.json"
if [ "$KIND" = pr ]; then
  PRNUM=$(jq -r '.number' <<< "$MATCH")
  URL=$(retry change_request_url "$PRNUM") || { echo "overlap: cannot get URL for pull request $PRNUM" >&2; exit 2; }
  "$SF/bin/claimctl.sh" set-field "$K" onHold true || exit 2
  "$SF/bin/claimctl.sh" set-field "$K" overlapPr "$PRNUM" || exit 2
  "$SF/bin/claimctl.sh" set-field "$K" overlapFiles "$OFILES" || exit 2
  if [ -f "$F" ] && jq -e '(.overlapIssue // null) != null' "$F" >/dev/null; then
    "$SF/bin/claimctl.sh" set-field "$K" overlapIssue null || exit 2
  fi
  BODY="On hold: the plan touches files changed by open pull request PR $PRNUM (#$PRNUM): $URL. The ticket waits for that pull request to merge or close. Authored by AI"
  LABEL="PR $PRNUM"
else
  OTHER=$(jq -r '.issue' <<< "$MATCH")
  "$SF/bin/claimctl.sh" set-field "$K" onHold true || exit 2
  "$SF/bin/claimctl.sh" set-field "$K" overlapIssue "$OTHER" || exit 2
  "$SF/bin/claimctl.sh" set-field "$K" overlapFiles "$OFILES" || exit 2
  if [ -f "$F" ] && jq -e '(.overlapPr // null) != null' "$F" >/dev/null; then
    "$SF/bin/claimctl.sh" set-field "$K" overlapPr null || exit 2
  fi
  BODY="On hold: the plan touches files also planned by active ticket $OTHER. The ticket waits for that ticket to finish or change its plan. Authored by AI"
  LABEL="ticket $OTHER"
fi
# Recheck presence on every attempt: if Linear accepted the write but the response was lost,
# the retry sees the comment and does not post a duplicate or notify the owner twice.
post_comment() {
  local found
  found=$(issue_comment_present "$K" "$BODY") || return 1
  [ "$found" != true ] || return 0
  orca linear comment add "$K" --body "$BODY" >/dev/null
}
if ! retry post_comment; then
  echo "overlap: cannot comment on $K" >&2
  exit 2
fi
log "$K" overlap "held: $LABEL overlaps $OFILES"
echo "held $K: waiting for $LABEL ($OFILES)"
exit 1
