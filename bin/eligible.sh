#!/bin/bash
# eligible.sh   print eligible tickets, one per line as "PROJECT<TAB>KEY", ordered by priority
# (none last) then createdAt. This is the ticket selection shared by precheck-intake.sh and
# bin/intake-start.sh: same policy team and project, state per linear.eligibleStates, label
# agent-ready, assignee per linear.assignee, excluded labels and title prefixes, onlyIssues,
# no active claim and no unreadable or outstanding blocker. No writes except its own temp files;
# diagnostics go to stderr. Exit 0 lists tickets (possibly none), exit 2 when a read failed and
# no eligible ticket could be confirmed.
eligible_tickets() {
  local sf="${SF:-$HOME/.orca/software-factory}"
  local pol="${P:-${POL:-$sf/intake-policy.json}}"
  local tmp out rc errf line project key st team assignee afl pfx ex only claimed rows errs n repo_key
  [ -r "$pol" ] || { echo "eligible: policy file not readable: $pol" >&2; return 2; }
  command -v jq >/dev/null 2>&1 || { echo "eligible: jq not found in PATH ($PATH)" >&2; return 2; }
  command -v orca >/dev/null 2>&1 || { echo "eligible: orca not found in PATH ($PATH)" >&2; return 2; }
  local claimctl="$sf/bin/claimctl.sh"
  [ -x "$claimctl" ] || { echo "eligible: claimctl.sh not found or not executable: $claimctl" >&2; return 2; }
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/ofs-eligible.XXXXXX") || { echo "eligible: cannot create a temp directory" >&2; return 2; }
  rows="$tmp/rows"; errs="$tmp/errs"; errf="$tmp/err"
  : > "$rows"; : > "$errs"
  ex=$(jq -c '.linear.excludedLabels // []' "$pol" 2>/dev/null) || { rm -rf "$tmp"; echo "eligible: cannot read linear.excludedLabels" >&2; return 2; }
  only=$(jq -c '.linear.onlyIssues // []' "$pol" 2>/dev/null) || { rm -rf "$tmp"; echo "eligible: cannot read linear.onlyIssues" >&2; return 2; }
  assignee=$(jq -r '.linear.assignee // "me"' "$pol" 2>/dev/null) || { rm -rf "$tmp"; echo "eligible: cannot read linear.assignee" >&2; return 2; }
  case "$assignee" in me) afl="--assignee me";; unassigned|null) afl="--assignee null";; *) afl="--assignee $assignee";; esac
  pfx=$(jq -c '.linear.excludedTitlePrefixes // []' "$pol" 2>/dev/null) || { rm -rf "$tmp"; echo "eligible: cannot read linear.excludedTitlePrefixes" >&2; return 2; }
  claimed=$(FACTORY_PROJECT='' "$claimctl" active all 2>"$errf"); rc=$?
  if [ $rc -ne 0 ]; then
    echo "eligible: cannot list claims (exit $rc): $(head -c 300 "$errf" 2>/dev/null)" >&2
    rm -rf "$tmp"; return 2
  fi
  # Project names come from bin/projects.sh, including verified projects that inherit settings.
  if declare -F projects >/dev/null 2>&1; then
    local names
    names=$(projects 2>"$errf") || { echo "eligible: cannot list repositories: $(head -c 300 "$errf" 2>/dev/null)" >&2; rm -rf "$tmp"; return 2; }
  else
    local names
    # shellcheck disable=SC1090
    POL="$pol" SF="$sf" . "$sf/bin/projects.sh" 2>/dev/null || { rm -rf "$tmp"; echo "eligible: cannot load projects.sh" >&2; return 2; }
    names=$(POL="$pol" SF="$sf" projects 2>"$errf") || { echo "eligible: cannot list repositories: $(head -c 300 "$errf" 2>/dev/null)" >&2; rm -rf "$tmp"; return 2; }
  fi
  [ -n "$names" ] || { rm -rf "$tmp"; return 0; }
  while IFS= read -r project; do
    [ -n "$project" ] || continue
    repo_key=$(FACTORY_PROJECT="$project" POL="$pol" SF="$sf" repository_key 2>/dev/null) || repo_key=""
    [ -n "$repo_key" ] || repo_key="$project"
    team=$(jq -r --arg p "$repo_key" '(.repositories[$p].team // .linear.teams[0]) // empty' "$pol" 2>/dev/null) || team=""
    [ -n "$team" ] || continue
    while IFS= read -r st; do
      [ -n "$st" ] || continue
      st="${st//_/ }"
      out=$(orca linear list-issues --team "$team" --project "$project" --state "$st" --label agent-ready $afl --json 2>"$errf"); rc=$?
      if [ $rc -ne 0 ]; then
        printf '%s\n' "orca linear list-issues failed (exit $rc): $(head -c 300 "$errf") $(printf '%s' "$out" | head -c 200)" >> "$errs"
        continue
      fi
      if ! printf '%s' "$out" | jq -e '.result.issues' >/dev/null 2>&1; then
        printf '%s\n' "orca linear list-issues did not return an issue list: $(head -c 300 "$errf") $(printf '%s' "$out" | head -200)" >> "$errs"
        continue
      fi
      if ! printf '%s\n' "$out" | jq -r --argjson ex "$ex" --argjson only "$only" --argjson pfx "$pfx" '
        .result.issues[]
        | select(([.labels | (if type=="array" then map(.name) else (.nodes|map(.name)) end)[]] | map(. as $l | $ex | index($l)) | any) | not)
        | select(. as $i | ($pfx | map(. as $p | $i.title | startswith($p)) | any) | not)
        | select(($only|length)==0 or ([.identifier] | inside($only)))
        | [.identifier,
           ((.priority // 0) | if type == "number" and . >= 1 and . <= 4 then tostring else "99" end),
           ((.createdAt // "") | tostring)] | @tsv
      ' > "$tmp/issued" 2>"$errf"; then
        printf '%s\n' "could not filter the issue list: $(head -c 300 "$errf")" >> "$errs"
        continue
      fi
      while IFS=$'\t' read -r key pri created; do
        [ -n "$key" ] || continue
        printf '%s\n' "$claimed" | grep -qxF "$key" && continue
        if FACTORY_PROJECT="$project" "$claimctl" unblocked "$key" 2>"$errf"; then
          printf '%s\t%s\t%s\t%s\n' "$pri" "$created" "$project" "$key" >> "$rows"
        else
          rc=$?
          if [ "$rc" != 1 ]; then
            printf '%s\n' "cannot check blockers for $key: $(tail -c 300 "$errf")" >> "$errs"
          fi
        fi
      done < "$tmp/issued"
    done < <(jq -r '.linear.eligibleStates[]?' "$pol" 2>/dev/null)
  done <<< "$names"
  if [ -s "$rows" ]; then
    if [ -s "$errs" ]; then
      while IFS= read -r line; do [ -n "$line" ] && printf 'eligible: %s\n' "$line" >&2; done < "$errs"
    fi
    LC_ALL=C sort -t $'\t' -k1,1n -k2,2 -k4,4 "$rows" | awk -F '\t' '{ printf "%s\t%s\n", $3, $4 }'
    rm -rf "$tmp"
    return 0
  fi
  if [ -s "$errs" ]; then
    n=0
    while IFS= read -r line; do [ -n "$line" ] || continue; if [ $n -eq 0 ]; then printf '%s\n' "$line" >&2; else printf '; %s\n' "$line" >&2; fi; n=$((n+1)); done < "$errs"
    rm -rf "$tmp"
    return 2
  fi
  rm -rf "$tmp"
  return 0
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  SF="${FACTORY_SF:-$HOME/.orca/software-factory}"
  P="${FACTORY_POLICY:-$SF/intake-policy.json}"
  export PATH="$PATH:${PRECHECK_EXTRA_PATH-/opt/homebrew/bin:/usr/local/bin:/Applications/Orca.app/Contents/Resources/bin}"
  eligible_tickets
  exit $?
fi
