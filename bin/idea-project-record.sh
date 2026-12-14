#!/bin/bash
# idea-project-record.sh KEY project|url|milestone|ticket|confirm REF VALUE
. "$(dirname "$0")/lib.sh"
set -e
K=$1
[[ "$K" =~ ^[A-Za-z0-9]+-[0-9]+$ ]] || exit 2
F="$SF/state/ideas/$K.project.json"
trap 'rm -f "$F.$$"' EXIT
jq -e --arg kind "$2" --arg ref "$3" --arg value "$4" --arg source "$FACTORY_PROJECT" '
  def remember: if .==null or .==$value then $value else error("cannot replace recorded id") end;
  select(.complete==false and .source==$source and ($value|test("^[^[:space:]]+$")))
  | if $kind=="project" and $ref=="project" then .projectId |= remember
    elif .projectId==null then error("record project first")
    elif $kind=="url" and $ref=="project" and ($value|startswith("https://linear.app/")) then .url |= remember
    elif $kind=="milestone" and (.milestones|has($ref)) then .milestones[$ref] |= remember
    elif $kind=="ticket" and (.tickets|has($ref)) and ($value|test("^[A-Za-z0-9]+-[0-9]+$"))
      then .tickets[$ref].key |= remember
    elif $kind=="confirm" and .tickets[$ref].key!=null and
      (.milestones[.plan.tickets[] | select(.ref==$ref) | .milestone]==$value)
      then .tickets[$ref].confirmed=true
    else error("invalid kind, ref, value or placement") end
  | if ([.tickets[].key|values]|length==(unique|length)) and ([.milestones[]|values]|length==(unique|length))
    then . else error("duplicate key or id") end' "$F" > "$F.$$"
cmp -s "$F.$$" "$F" && exit 0
mv "$F.$$" "$F"
log "$K" idea-project "recorded $2 $3"
