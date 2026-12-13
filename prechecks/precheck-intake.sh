#!/bin/bash
# Deterministic gate: wake the AI only if the factory is enabled, a concurrency slot is free, and at least one
# eligible ticket exists: team <TEAM>, project <Project Name>, state per linear.eligibleStates (Todo), label agent-ready, no excluded label,
# title not starting with an excluded prefix (linear.excludedTitlePrefixes), assignee per policy (linear.assignee, "me" means the owner), and in linear.onlyIssues when that list is non-empty.
# Exit codes: 0 = work exists, wake the AI. 1 = nothing to do (a normal skip). 2 = the precheck itself failed; the reason is printed on stderr.
# An error never looks like "no work".
# The automation runner has a minimal PATH, so add the places jq, gh and orca live.
export PATH="/opt/homebrew/bin:/usr/local/bin:/Applications/Orca.app/Contents/Resources/bin:$PATH"
SF="$HOME/.orca/software-factory"; P="$SF/intake-policy.json"
err() { echo "PRECHECK ERROR (precheck-intake.sh): $1" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || err "jq not found in PATH ($PATH)"
[ -r "$P" ] || err "policy file not readable: $P"
[ "$(jq -r .enabled "$P")" = "true" ] || exit 1
# Wake when an approved or waiting PR may need merging, so bin/approvals.sh runs.
[ -n "$("$SF/bin/claimctl.sh" active 2>/dev/null | while read k; do [ "$(jq -r .stage "$SF/state/claims/$k/state.json")" = "awaiting-approval" ] && echo $k; done)" ] && exit 0
MAX=$(jq -r '.limits.maxConcurrentImplementations // 5' "$P")
ACTIVE=$("$SF/bin/claimctl.sh" active 2>/dev/null | wc -l | tr -d ' ')
[ "${ACTIVE:-0}" -lt "$MAX" ] || exit 1
command -v orca >/dev/null 2>&1 || err "orca not found in PATH ($PATH); add the Orca bin directory"
EX="$(jq -c .linear.excludedLabels "$P")"
ONLY="$(jq -c '.linear.onlyIssues // []' "$P")"
ASSIGNEE="$(jq -r '.linear.assignee // "me"' "$P")"
case "$ASSIGNEE" in me) AFLAG="--assignee me";; unassigned|null) AFLAG="--assignee null";; *) AFLAG="--assignee $ASSIGNEE";; esac
PFX="$(jq -c '.linear.excludedTitlePrefixes // []' "$P")"
ERRF=$(mktemp "${TMPDIR:-/tmp}/precheck-intake.XXXXXX"); trap 'rm -f "$ERRF"' EXIT
N=0
for ST in $(jq -r '.linear.eligibleStates[]' "$P" | tr ' ' '_'); do
  ST="${ST//_/ }"
  OUT=$(orca linear list-issues --team <TEAM> --project "<Project Name>" --state "$ST" --label agent-ready $AFLAG --json 2>"$ERRF"); RC=$?
  [ $RC -eq 0 ] || err "orca linear list-issues failed (exit $RC): $(head -c 300 "$ERRF") $(echo "$OUT" | head -c 200)"
  echo "$OUT" | jq -e '.result.issues' >/dev/null 2>&1 || err "orca linear list-issues did not return an issue list: $(head -c 300 "$ERRF") $(echo "$OUT" | head -c 200)"
  C=$(echo "$OUT" | jq --argjson ex "$EX" --argjson only "$ONLY" --argjson pfx "$PFX" '[.result.issues[]
    | select(([.labels | (if type=="array" then map(.name) else (.nodes|map(.name)) end)[]] | map(. as $l | $ex | index($l)) | any) | not)
    | select(. as $i | ($pfx | map(. as $p | $i.title | startswith($p)) | any) | not)
    | select(($only|length)==0 or ([.identifier] | inside($only)))] | length') || err "could not filter the issue list"
  N=$((N + ${C:-0}))
done
[ "${N:-0}" -gt 0 ]
