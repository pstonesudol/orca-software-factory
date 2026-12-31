#!/bin/bash
# Normalize incoming blocks only. Unknown relation data must not release work.
blockers() {
  jq -ce '
    .result
    | if (.meta.sections.relations|type!="object") then error("missing relation metadata")
      elif .meta.partial or ((.meta.includeErrors // [])|length>0) or
        (.meta.sections.relations | .hasMore or .capReached)
      then error("incomplete relations") else . end
    | if (.relations|type)!="array" then error("missing relations") else .relations end
    | [.[] |
        if (.direction|IN("inbound","outbound",null)|not) then error("unknown relation direction")
        elif (.type|IN("blocks","related","duplicate","similar",null)|not) then error("unknown relation type")
        else . end
        | (.relationship // (if .type=="blocks" and .direction=="inbound" then "blockedBy"
            elif .type=="blocks" and .direction==null then error("missing block direction")
            else .type end)) as $kind
        | if $kind=="blockedBy" then .relatedIssue
          elif ($kind|IN("blocks","relatedTo","related","duplicate","duplicateOf","duplicatedBy","similar")) then empty
          else error("unknown relationship") end]
    | map({key:.identifier,
           state:(.state|if type=="object" then .name else . end),
           stateType:(.state|if type=="object" then (.type // null) else null end)})
    | if all(.[]; .key|test("^[A-Za-z0-9]+-[0-9]+$")) then . else error("invalid blocker") end'
}

check_blockers() {
  local issue rows key state
  if ! issue=$(retry orca linear issue "$1" --relations --json) ||
     ! rows=$(printf '%s\n' "$issue" | blockers); then
    log "$1" intake "skip: cannot read relations"; echo "cannot read relations for $1" >&2; return 2
  fi
  while IFS=$'\t' read -r key state; do
    if [ -z "$state" ]; then
      state=$(retry orca linear issue "$key" --json | jq -er --arg k "$key" '
        .result.issue | select(.identifier==$k) | .state | if type=="object" then .name else . end
        | select(type=="string")') || state=""
    fi
    case "$state" in
      Done|Canceled) ;;
      ""|null) log "$1" intake "skip: unreadable blocker $key"; echo "unreadable blocker $key for $1" >&2; return 2;;
      *) log "$1" intake "skip: blocked by $key ($state)"; return 1;;
    esac
  done < <(jq -r '.[]|[.key,.state]|@tsv' <<< "$rows")
  return 0
}
