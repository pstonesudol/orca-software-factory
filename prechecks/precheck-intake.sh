#!/bin/bash
# Deterministic gate: wake the AI only if the factory is enabled, a non-held concurrency slot is free, the held
# claims are under limits.maxHeldClaims, and at least one eligible ticket exists: team and project per repository,
# state per linear.eligibleStates (Todo), label agent-ready, no excluded label, title not starting with an excluded
# prefix (linear.excludedTitlePrefixes), assignee per policy (linear.assignee, "me" means the owner), and in linear.onlyIssues when that list is non-empty.
# Exit codes: 0 = work exists, wake the AI. 1 = nothing to do (a normal skip). 2 = the precheck itself failed; the reason is printed on stderr.
# An error never looks like "no work".
# The automation runner has a minimal PATH, so add the places jq, gh and orca live.
export PATH="$PATH:${PRECHECK_EXTRA_PATH-/opt/homebrew/bin:/usr/local/bin:/Applications/Orca.app/Contents/Resources/bin}"
SF="$HOME/.orca/software-factory"; P="${FACTORY_POLICY:-$SF/intake-policy.json}"
# shellcheck disable=SC2034 # kept for sourced helpers that read the policy path
POL="$P"
err() { echo "PRECHECK ERROR (precheck-intake.sh): $1" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || err "jq not found in PATH ($PATH)"
[ -r "$P" ] || err "policy file not readable: $P"
[ "$(jq -r .enabled "$P")" = "true" ] || exit 1
if [ -x "$SF/bin/lock.sh" ] && "$SF/bin/lock.sh" show install >/dev/null 2>&1; then
  echo "precheck-intake: install-fix is running (lock install is held); skipping intake sweep" >&2
  exit 1
fi
if [ -x "$SF/bin/intake-pause.sh" ]; then
  P_INFO=$("$SF/bin/intake-pause.sh" show 2>/dev/null); P_RC=$?
  case "$P_RC" in
    0)
      P_OWNER=${P_INFO%% *}; P_EXP=${P_INFO##* }; P_REASON=${P_INFO#* }; P_REASON=${P_REASON% *}
      echo "precheck-intake: intake is paused by $P_OWNER until $P_EXP ($P_REASON); skipping intake sweep" >&2
      exit 1;;
    1) ;;
    *) err "cannot read intake pause state";;
  esac
fi
. "$SF/bin/projects.sh" || err "cannot load projects.sh"
# shellcheck disable=SC2034 # read by sourced forge.sh helpers
FORGE_READONLY=1   # this precheck only reads pull request state, labels and comments
. "$SF/bin/forge.sh" || err "cannot load forge.sh"
NAMES=$(projects) || err "cannot list repositories"
[ -n "$NAMES" ] || exit 1
ERRF=$(mktemp "${TMPDIR:-/tmp}/precheck-intake.XXXXXX") || err "cannot create a temp file"
trap 'rm -f "$ERRF"' EXIT
# Waiting PRs must still wake approvals when every global slot is occupied.
ACTIVE=0
HELD=0
# A held claim does not use an implementation slot; it counts against limits.maxHeldClaims instead.
bump() {
  if [ "$ONHOLD" = true ]; then HELD=$((HELD+1)); else ACTIVE=$((ACTIVE+1)); fi
}
REPOS=$(policy_projects) || err "cannot list policy repositories"
while IFS= read -r FACTORY_PROJECT; do
  export FACTORY_PROJECT
  KEYS=$("$SF/bin/claimctl.sh" active) || err "cannot list claims for $FACTORY_PROJECT"
  for k in $KEYS; do
    CLAIM=$("$SF/bin/claimctl.sh" show "$k") || err "cannot read claim $k"
    STAGE=$(printf '%s\n' "$CLAIM" | jq -er .stage) || err "cannot read claim $k"
    ONHOLD=$(printf '%s\n' "$CLAIM" | jq -r '.onHold == true') || err "cannot read claim $k"
    OVERLAP_PR=$(printf '%s\n' "$CLAIM" | jq -r 'if .onHold == true then (.overlapPr // empty) else empty end') || err "cannot read claim $k"
    OVERLAP_ISSUE=$(printf '%s\n' "$CLAIM" | jq -r 'if .onHold == true then (.overlapIssue // empty) else empty end') || err "cannot read claim $k"
    if [ -n "$OVERLAP_PR" ]; then
      # With the overlap gate switched off for this repository, or every recorded overlap
      # path matched by overlap.ignore, wake the lead so it reruns bin/overlap.sh and
      # lifts the hold instead of polling the PR.
      if ! overlap_enabled; then exit 0; fi
      OVERLAP_FILES=$(printf '%s\n' "$CLAIM" | jq -r 'if .onHold == true then (.overlapFiles // empty) else empty end') || err "cannot read claim $k"
      if overlap_files_ignored "$OVERLAP_FILES"; then exit 0; fi
      CR=$(printf '%s\n' "$CLAIM" | jq -r '.repo // empty') || err "cannot read claim $k"
      FORGE=$(repo_value '.forge // "github"')
      if [ "$FORGE" = gitlab ]; then
        GLHOST=$(repo_value '.host // "gitlab.com"'); GLPROJECT=$(repo_value '.project // empty')
        REPO="https://$GLHOST/$GLPROJECT"
      else
        REPO=$(repo_value '.github // empty')
      fi
      [ -n "$REPO" ] || err "missing github for $FACTORY_PROJECT"
      if [ -z "$CR" ] || [ "$CR" = "$REPO" ]; then
        STATE_JSON=$(cr_view "$REPO" "$OVERLAP_PR" state 2>"$ERRF"); RC=$?
        [ $RC -eq 0 ] || err "cannot read PR state for $REPO#$OVERLAP_PR (exit $RC): $(head -c 300 "$ERRF")"
        STATE=$(printf '%s\n' "$STATE_JSON" | jq -er .state) || err "cannot parse PR state for $REPO#$OVERLAP_PR"
        case "$STATE" in merged|closed) exit 0;; esac
      fi
      bump
      continue
    fi
    if [ -n "$OVERLAP_ISSUE" ]; then
      # Same wake rules as an overlapPr hold: gate off or ignore rules covering every
      # recorded overlap path release the parked claim to bin/overlap.sh.
      if ! overlap_enabled; then exit 0; fi
      OVERLAP_FILES=$(printf '%s\n' "$CLAIM" | jq -r 'if .onHold == true then (.overlapFiles // empty) else empty end') || err "cannot read claim $k"
      if overlap_files_ignored "$OVERLAP_FILES"; then exit 0; fi
      printf '%s\n' "$KEYS" | grep -qxF "$OVERLAP_ISSUE" || exit 0
      bump
      continue
    fi
    if [ "$STAGE" = awaiting-approval ]; then
      PR=$(printf '%s\n' "$CLAIM" | jq -r '.prNumber // empty')
      CR=$(printf '%s\n' "$CLAIM" | jq -r '.repo // empty')
      if [ -n "$PR" ]; then
        FORGE=$(repo_value '.forge // "github"')
        if [ "$FORGE" = gitlab ]; then
          GLHOST=$(repo_value '.host // "gitlab.com"'); GLPROJECT=$(repo_value '.project // empty')
          REPO="https://$GLHOST/$GLPROJECT"
        else
          REPO=$(repo_value '.github // empty')
        fi
        [ -n "$REPO" ] || err "missing github for $FACTORY_PROJECT"
        if [ -z "$CR" ] || [ "$CR" = "$REPO" ]; then
          STATE_JSON=$(cr_view "$REPO" "$PR" state 2>"$ERRF"); RC=$?
          [ $RC -eq 0 ] || err "cannot read PR state for $REPO#$PR (exit $RC): $(head -c 300 "$ERRF")"
          STATE=$(printf '%s\n' "$STATE_JSON" | jq -er .state) || err "cannot parse PR state for $REPO#$PR"
          case "$STATE" in merged|closed) exit 0;; esac
          "$SF/bin/approval.sh" "$k" "$PR" >/dev/null 2>"$ERRF"; RC=$?
          case $RC in
            0) exit 0;;
            1) bump; continue;;
            *) err "cannot check approval for $k PR $PR (exit $RC): $(head -c 300 "$ERRF")";;
          esac
        fi
      fi
    fi
    bump
  done
done < <(printf '%s\n' "$REPOS")
MAX=$(jq -r '.limits.maxConcurrentImplementations // 5' "$P")
[ "${ACTIVE:-0}" -lt "$MAX" ] || exit 1
MAXHELD=$(jq -r '.limits.maxHeldClaims // 10' "$P") || err "cannot read limits.maxHeldClaims"
if [ "$HELD" -ge "$MAXHELD" ]; then
  echo "precheck-intake: held claims ($HELD) reached limits.maxHeldClaims ($MAXHELD); skipping intake sweep" >&2
  exit 1
fi
command -v orca >/dev/null 2>&1 || err "orca not found in PATH ($PATH); add the Orca bin directory"
EX="$(jq -c .linear.excludedLabels "$P")"
ONLY="$(jq -c '.linear.onlyIssues // []' "$P")"
ASSIGNEE="$(jq -r '.linear.assignee // "me"' "$P")"
case "$ASSIGNEE" in me) AFLAG="--assignee me";; unassigned|null) AFLAG="--assignee null";; *) AFLAG="--assignee $ASSIGNEE";; esac
PFX="$(jq -c '.linear.excludedTitlePrefixes // []' "$P")"
CLAIMED=$(FACTORY_PROJECT='' "$SF/bin/claimctl.sh" active all) || err "cannot list claims"
N=0; UNREADABLE=""
while IFS= read -r FACTORY_PROJECT; do
  TEAM=$(repo_value '.team // $policy.linear.teams[0]')
  for ST in $(jq -r '.linear.eligibleStates[]' "$P" | tr ' ' '_'); do
    ST="${ST//_/ }"
    OUT=$(orca linear list-issues --team "$TEAM" --project "$FACTORY_PROJECT" --state "$ST" --label agent-ready $AFLAG --json 2>"$ERRF"); RC=$?
    [ $RC -eq 0 ] || err "orca linear list-issues failed (exit $RC): $(head -c 300 "$ERRF") $(echo "$OUT" | head -c 200)"
    echo "$OUT" | jq -e '.result.issues' >/dev/null 2>&1 || err "orca linear list-issues did not return an issue list: $(head -c 300 "$ERRF") $(echo "$OUT" | head -c 200)"
    KEYS=$(echo "$OUT" | jq -r --argjson ex "$EX" --argjson only "$ONLY" --argjson pfx "$PFX" '.result.issues[]
      | select(([.labels | (if type=="array" then map(.name) else (.nodes|map(.name)) end)[]] | map(. as $l | $ex | index($l)) | any) | not)
      | select(. as $i | ($pfx | map(. as $p | $i.title | startswith($p)) | any) | not)
      | select(($only|length)==0 or ([.identifier] | inside($only))) | .identifier') || err "could not filter the issue list"
    for k in $KEYS; do
      printf '%s\n' "$CLAIMED" | grep -qxF "$k" && continue
      if "$SF/bin/claimctl.sh" unblocked "$k" 2>"$ERRF"; then N=$((N+1))
      elif [ "$?" != 1 ]; then UNREADABLE="cannot check blockers for $k: $(tail -c 300 "$ERRF")"; fi
    done
  done
done < <(printf '%s\n' "$NAMES")
[ "$N" -gt 0 ] && exit 0
[ -z "$UNREADABLE" ] || err "$UNREADABLE"
exit 1
