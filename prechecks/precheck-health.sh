#!/bin/bash
# Deterministic gate: wake the AI only if the factory is enabled and there is something to look at:
# an active claim (watchdog and restart recovery) or an open pull request.
# Exit codes: 0 = work exists, wake the AI. 1 = nothing to do (a normal skip). 2 = the precheck itself failed; the reason is printed on stderr.
# An error never looks like "no work".
# The automation runner has a minimal PATH, so add the places jq, gh and orca live (appended, so nothing already on PATH is overridden).
# Test hook: PRECHECK_EXTRA_PATH replaces that list (set it empty in a test).
export PATH="$PATH:${PRECHECK_EXTRA_PATH-/opt/homebrew/bin:/usr/local/bin:/Applications/Orca.app/Contents/Resources/bin}"
SF="$HOME/.orca/software-factory"; P="${FACTORY_POLICY:-$SF/intake-policy.json}"; POL="$P"
err() { echo "PRECHECK ERROR (precheck-health.sh): $1" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || err "jq not found in PATH ($PATH)"
[ -r "$P" ] || err "policy file not readable: $P"
jq -e . "$P" >/dev/null 2>&1 || err "policy file is not valid JSON: $P"
[ "$(jq -r .enabled "$P")" = "true" ] || exit 1
[ -x "$SF/bin/claimctl.sh" ] || err "claimctl.sh not found or not executable: $SF/bin/claimctl.sh"
. "$SF/bin/projects.sh" || err "cannot load projects.sh"
FORGE_READONLY=1   # this precheck only ever lists pull requests; refuse any forge write by mistake
. "$SF/bin/forge.sh" || err "cannot load forge.sh"
NAMES=$(policy_projects) || err "cannot list repositories"
[ -n "$NAMES" ] || exit 1
jq -e '[.repositories[]|(.forge//"github")]|index("github")!=null' "$P" >/dev/null 2>&1 && { command -v gh >/dev/null 2>&1 || err "gh not found in PATH ($PATH)"; }
jq -e '[.repositories[]|(.forge//"github")]|index("gitlab")!=null' "$P" >/dev/null 2>&1 && { command -v glab >/dev/null 2>&1 || err "glab not found in PATH ($PATH)"; }
ACTIVE=$(FACTORY_PROJECT='' "$SF/bin/claimctl.sh" active all) || err "cannot list claims"
[ -z "$ACTIVE" ] || exit 0
ERRF=$(mktemp "${TMPDIR:-/tmp}/precheck-health.XXXXXX") || err "cannot create a temp file"
trap 'rm -f "$ERRF"' EXIT
FOUND=1
while IFS= read -r FACTORY_PROJECT; do
  FORGE=$(repo_value '.forge // "github"')
  if [ "$FORGE" = gitlab ]; then
    GLHOST=$(repo_value '.host // "gitlab.com"'); GLPROJECT=$(repo_value '.project // empty')
    REPO="https://$GLHOST/$GLPROJECT"; TOOL=glab; CRN=mr
  else
    REPO=$(repo_value '.github // empty'); TOOL='gh'; CRN='pr'
  fi
  [ -n "$REPO" ] || err "missing github for $FACTORY_PROJECT"
  RAW=$(cr_list "$REPO" number --state open 2>"$ERRF"); RC=$?
  if [ $RC -ne 0 ]; then MSG=$(head -c 300 "$ERRF" | tr '\n' ' '); err "$TOOL $CRN list failed for $REPO (exit $RC): $MSG"; fi
  N=$(echo "$RAW" | jq length)
  [ "${N:-0}" -gt 0 ] && FOUND=0
done < <(printf '%s\n' "$NAMES")
if [ "$FOUND" = 1 ] && [ -x "$SF/bin/cleanup.sh" ]; then
  "$SF/bin/cleanup.sh" --pending >/dev/null 2>"$ERRF"; RC=$?
  case $RC in
    0) FOUND=0;;
    1) ;;
    *) MSG=$(head -c 300 "$ERRF" | tr '\n' ' '); err "cleanup.sh --pending failed (exit $RC): $MSG";;
  esac
fi
exit "$FOUND"
