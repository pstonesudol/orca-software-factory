#!/bin/bash
# Shared by prechecks and bin/lib.sh. Project names can contain spaces.
policy_projects() {
  jq -r 'if (.repositories|type!="object" or length==0) then error("missing repositories") else . end
    | .linear.excludedProjects as $excluded
    | .repositories | keys_unsorted[]
    | if length==0 or test("[[:cntrl:]]") then error("invalid project name") else . end
    | select(. as $p | ($excluded // [] | index($p)) == null)' "$POL"
}

# Registry rows are only pointers. Require the matching verifier receipt and
# bind it to the original policy key and GitHub repo, never to supplied settings.
verified_projects() {
  local file="$SF/state/projects.json" key receipt
  [ -f "$file" ] || return 0
  while IFS= read -r key; do
    [[ "$key" =~ ^[A-Za-z0-9]+-[0-9]+$ ]] || continue
    receipt="$SF/state/ideas/$key.project.json"
    [ -f "$receipt" ] || continue
    jq -c --arg key "$key" --slurpfile state "$receipt" --slurpfile rows "$file" '
      . as $policy | $state[0] as $s | $s.registration
      | select(.idea==$key and .name==$s.plan.project.name and .repository==$s.repository)
      | select((.name|type=="string" and length>0 and (test("[[:cntrl:]]")|not))
          and ($policy.repositories[.repository].github==$s.github) and ($s.github|type=="string"))
      | select(.name as $n | ($policy.repositories|has($n)|not))
      | select(.repository as $r | .name as $n | ($policy.linear.excludedProjects // [] | index($n)==null and index($r)==null))
      | select(. as $row | $rows[0]|index($row)!=null)' "$POL"
  done < <(jq -r '.[].idea' "$file")
}

projects() {
  policy_projects || return 1
  verified_projects | jq -rs 'group_by(.name)[] | select(length==1) | .[0].name'
}

repository_key() {
  if jq -e --arg p "$FACTORY_PROJECT" '($p|length>0 and (test("[[:cntrl:]]")|not)) and
    (.repositories[$p]|type=="object") and (.linear.excludedProjects // [] | index($p)==null)' "$POL" >/dev/null; then
    printf '%s\n' "$FACTORY_PROJECT"
  else
    verified_projects | jq -ers --arg p "$FACTORY_PROJECT" 'map(select(.name==$p)) | select(length==1) | .[0].repository'
  fi
}

repo_value() {
  local key
  key=${REPOSITORY_KEY:-$(repository_key)} || return 2
  jq -r --arg p "$key" ". as \$policy | .repositories[\$p] | $1" "$POL"
}

# Re-enter a sweep once per project. Children (including background jobs)
# inherit the selector. Never guess the target of a single-ticket operation.
sweep_projects() {
  [ -z "${FACTORY_PROJECT:-}" ] || return 0
  local names project rc=0
  # Claims, locks and PRs belong to repositories, not their project aliases.
  if [ "${0##*/}" = idea-list.sh ]; then names=$(projects) || exit 2
  else names=$(policy_projects) || exit 2; fi
  [ -n "$names" ] || exit 0
  if [ "$names" = "${names%%$'\n'*}" ]; then FACTORY_PROJECT="$names"; return 0; fi
  while IFS= read -r project; do
    FACTORY_PROJECT="$project" bash "$0" "$@" </dev/null || rc=$?
  done < <(printf '%s\n' "$names")
  exit "$rc"
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  SF="$HOME/.orca/software-factory"; POL="${FACTORY_POLICY:-$SF/intake-policy.json}"
  projects
fi
