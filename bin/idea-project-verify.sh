#!/bin/bash
# idea-project-verify.sh KEY   recheck approval, inventory and incoming blockers.
. "$(dirname "$0")/lib.sh"
. "$SF/bin/blockers.sh"
set -eo pipefail
K=$1
refuse() { echo "$K: $1" >&2; exit 1; }
[[ "$K" =~ ^[A-Za-z0-9]+-[0-9]+$ ]] || refuse "invalid issue key"
F="$SF/state/ideas/$K.project.json"; REG="$SF/state/projects.json"
[ -s "$F" ] || refuse "missing project state; run idea-project-prepare.sh first"
jq -e '.complete' "$F" >/dev/null && exit 0
AP=$(policy '.ideas.labels.approveProject // "approve-project"')
# Remove the approval only when it is still there; absence already confirms it.
remove_approval() {
  local present
  present=$(orca linear issue "$K" --json | jq -r --arg k "$K" --arg ap "$AP" '
    .result.issue | select(.identifier==$k) | .labels | .nodes? // .
    | select(type=="array" and all(.[]; .name|type=="string")) | any(.[]; .name==$ap)') || return 1
  case "$present" in
    true) orca linear label remove "$K" --label "$AP" >/dev/null;;
    false) return 0;;
    *) return 1;;
  esac
}
# Finish an idea whose project was verified, registered and posted. Refuse any
# state that does not match the recorded registration, so a hand edit cannot win.
finalize() {
  [ "$(policy '.enabled and .ideas.enabled')" = true ] || refuse "idea lane disabled"
  [ -f "$REG" ] || refuse "invalid finalization receipt"
  jq -e --arg p "$FACTORY_PROJECT" --arg k "$K" --arg ap "$AP" --slurpfile reg "$REG" '
    .source==$p and .posted==true and .finalizing==$ap and .registration.idea==$k and
    (.registration as $row | $reg[0] | index($row)!=null)' "$F" >/dev/null || refuse "invalid finalization receipt"
  retry remove_approval || refuse "could not confirm removal of $AP"
  jq '.complete=true | del(.finalizing)' "$F" > "$F.$$"
  mv "$F.$$" "$F"
  log "$K" idea-project "verified and registered $(jq -r .registration.name "$F")"
}
# An interruption before completion leaves finalizing set: retry only this step.
if jq -e .finalizing "$F" >/dev/null; then
  finalize
  exit 0
fi
"$SF/bin/idea-project-prepare.sh" "$K" >/dev/null
jq -e '.projectId and .url and all(.milestones[]; .!=null) and
  all(.tickets[]; .key and .confirmed==true)' "$F" >/dev/null || refuse "missing project details, ticket keys or milestone confirmations"
name=$(jq -r .plan.project.name "$F")
PL=$(policy '.ideas.labels.childPlanLabel // "plan-approval-required"')
CS=$(policy '.ideas.childState // "Todo"')
retry orca linear list-issues --team "$TEAM" --project "$name" --json |
  jq -e --slurpfile f "$F" '$f[0] as $s | .result |
    select((.truncated or .meta.hasMore or .meta.partial or
      ((.meta.workspaceErrors // [])|length>0))|not) |
    ([.issues[].identifier]|sort)==([$s.tickets[].key]|sort)' >/dev/null || refuse "incomplete or mismatched project inventory"
while read -r ref; do
  key=$(jq -r --arg r "$ref" '.tickets[$r].key' "$F")
  issue=$(retry orca linear issue "$key" --relations --json) || refuse "cannot read $key"
  deps=$(blockers <<< "$issue" 2>/dev/null) || refuse "cannot verify relations for $key"
  jq -e --slurpfile f "$F" --arg ref "$ref" --arg pl "$PL" --arg cs "$CS" --argjson deps "$deps" '
    $f[0] as $s | ($s.plan.tickets[]|select(.ref==$ref)) as $t | .result.issue
    | .identifier==$s.tickets[$ref].key and .title==$t.title
      and (.project.name? // .project)==$s.plan.project.name and (.project.id? // $s.projectId)==$s.projectId
      and (.state|if type=="object" then .name else . end)==$cs
      and (.labels|.nodes? // .|map(.name)|sort)==([$pl, (if $t.opsOnly then "needs-human" else empty end)]|sort)
      and ($deps|map(.key)|sort)==([$t.blockedBy[]|$s.tickets[.].key]|sort)' <<< "$issue" >/dev/null ||
    { log "$K" idea-project "verification failed for $key"; refuse "$key does not match the plan, labels, state or blockers"; }
done < <(jq -r '.plan.tickets[].ref' "$F")

# Save an identical receipt beside the plan. A registry row alone grants nothing.
"$SF/bin/lock.sh" acquire project-registry "$K" || refuse "project registry busy; retry later"
trap '"$SF/bin/lock.sh" release project-registry' EXIT
[ -f "$REG" ] || echo '[]' > "$REG"
jq --arg k "$K" --arg now "$(date -u +%FT%TZ)" '
  .registration //= {name:.plan.project.name,repository:.repository,idea:$k,createdAt:$now}' "$F" > "$F.$$"
mv "$F.$$" "$F"
jq -e --slurpfile f "$F" '$f[0].registration as $row |
  if index($row) then . elif any(.[]; .name==$row.name or .idea==$row.idea)
  then empty else .+[$row] end' "$REG" > "$REG.$$" || {
    rm -f "$REG.$$"
    refuse "conflicting project registration"
  }
mv "$REG.$$" "$REG"
"$SF/bin/lock.sh" release project-registry
trap - EXIT
post_summary() {
  local found
  found=$(issue_comment_present "$K" "$body") || refuse "cannot read complete idea comments"
  [ "$found" = true ] || orca linear comment add "$K" --body "$body" >/dev/null
}
if ! jq -e .posted "$F" >/dev/null; then
  body=$(jq -r '. as $s | "Registered [\(.registration.name)](\(.url)) for intake.",
    (.plan.tickets[]|"- \($s.tickets[.ref].key): \(.title) (\(.milestone))"),
    "Remove plan-approval-required and add agent-ready per ticket. Authored by AI"' "$F")
  retry post_summary || refuse "could not post project summary"
fi
jq --arg ap "$AP" '.posted=true | .finalizing=$ap' "$F" > "$F.$$"
mv "$F.$$" "$F"
finalize
