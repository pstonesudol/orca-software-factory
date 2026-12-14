#!/bin/bash
# Shared by prechecks and bin/lib.sh. Project names can contain spaces.
projects() {
  jq -r 'if (.repositories|type!="object" or length==0) then error("missing repositories") else . end
    | .linear.excludedProjects as $excluded
    | .repositories | keys_unsorted[]
    | if length==0 or test("[[:cntrl:]]") then error("invalid project name") else . end
    | select(. as $p | ($excluded // [] | index($p)) == null)' "$POL"
}

repo_value() {
  jq -r --arg p "$FACTORY_PROJECT" ". as \$policy | .repositories[\$p] | $1" "$POL"
}

# Re-enter a sweep once per project. Children (including background jobs)
# inherit the selector. Never guess the target of a single-ticket operation.
sweep_projects() {
  [ -z "${FACTORY_PROJECT:-}" ] || return 0
  local names project rc=0
  names=$(projects) || exit 2
  [ -n "$names" ] || exit 0
  if [ "$names" = "${names%%$'\n'*}" ]; then FACTORY_PROJECT="$names"; return 0; fi
  while IFS= read -r project; do
    FACTORY_PROJECT="$project" bash "$0" "$@" </dev/null || rc=$?
  done < <(printf '%s\n' "$names")
  exit "$rc"
}
