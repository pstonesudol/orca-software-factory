#!/bin/bash
# Deterministic gate: wake the AI only if the factory is enabled and there is something to look at:
# an active claim (watchdog and restart recovery) or an open pull request.
# Exit codes: 0 = work exists, wake the AI. 1 = nothing to do (a normal skip). 2 = the precheck itself failed; the reason is printed on stderr.
# An error never looks like "no work".
# The automation runner has a minimal PATH, so add the places jq, gh and orca live (appended, so nothing already on PATH is overridden).
# Test hook: PRECHECK_EXTRA_PATH replaces that list (set it empty in a test).
export PATH="$PATH:${PRECHECK_EXTRA_PATH-/opt/homebrew/bin:/usr/local/bin:/Applications/Orca.app/Contents/Resources/bin}"
SF="$HOME/.orca/software-factory"; P="$SF/intake-policy.json"
err() { echo "PRECHECK ERROR (precheck-health.sh): $1" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || err "jq not found in PATH ($PATH)"
[ -r "$P" ] || err "policy file not readable: $P"
jq -e . "$P" >/dev/null 2>&1 || err "policy file is not valid JSON: $P"
[ "$(jq -r .enabled "$P")" = "true" ] || exit 1
command -v gh >/dev/null 2>&1 || err "gh not found in PATH ($PATH)"
[ -x "$SF/bin/claimctl.sh" ] || err "claimctl.sh not found or not executable: $SF/bin/claimctl.sh"
ACTIVE=$("$SF/bin/claimctl.sh" active all 2>/dev/null | wc -l | tr -d ' ')
[ "${ACTIVE:-0}" -gt 0 ] && exit 0
REPO=$(jq -r '.repositories["<Project Name>"].github // empty' "$P")
[ -n "$REPO" ] || err "policy has no repositories[\"<Project Name>\"].github"
ERRF=$(mktemp "${TMPDIR:-/tmp}/precheck-health.XXXXXX") || err "cannot create a temp file"
N=$(gh pr list --repo "$REPO" --state open --json number --jq length 2>"$ERRF"); RC=$?
if [ $RC -ne 0 ]; then MSG=$(head -c 300 "$ERRF" | tr '\n' ' '); rm -f "$ERRF"; err "gh pr list failed for $REPO (exit $RC): $MSG"; fi
rm -f "$ERRF"
[ "${N:-0}" -gt 0 ]
