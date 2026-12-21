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

# Overlap gate on for the current repository? Exit 0 when on, 1 when off.
# A per-repository boolean wins, else the global boolean, else on. A non-boolean value
# falls through (never disables the gate), so read the flag with explicit type checks,
# never jq's // operator (which would treat an explicit false as missing).
overlap_enabled() {
  local key value
  key=${REPOSITORY_KEY:-$(repository_key)} || return 0
  value=$(jq -r --arg p "$key" '
    . as $policy
    | ($policy.repositories[$p].overlap.enabled) as $repo
    | if ($repo | type) == "boolean" then $repo
      elif (($policy.overlap.enabled) | type) == "boolean" then $policy.overlap.enabled
      else true end
  ' "$POL" 2>/dev/null) || value=true
  [ "$value" != false ]
}

# One path glob per line from the global overlap.ignore list. A malformed value prints
# nothing here and is failed by setup/validate-policy.sh.
overlap_ignore_globs() {
  jq -r '
    if (.overlap.ignore | type) == "array"
    then .overlap.ignore[] | select(type == "string" and length > 0)
    else empty end
  ' "$POL" 2>/dev/null || true
}

# Exit 0 when every path in a comma-separated overlapFiles list matches a global
# overlap.ignore glob. An empty or unreadable list returns 1 (not ignored).
overlap_files_ignored() {
  local files="$1" globs f g ignored seen=0
  [ -n "$files" ] || return 1
  globs=$(overlap_ignore_globs)
  [ -n "$globs" ] || return 1
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    seen=1; ignored=0
    while IFS= read -r g; do
      [ -n "$g" ] || continue
      # shellcheck disable=SC2254 # overlap.ignore entries are path globs on purpose
      case "$f" in
        $g) ignored=1; break;;
      esac
    done <<< "$globs"
    [ "$ignored" = 1 ] || return 1
  done < <(printf '%s\n' "$files" | tr ',' '\n')
  [ "$seen" = 1 ]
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
