#!/bin/bash
# Deterministic gate for the idea sweep: wake the AI only if ideas are enabled and an idea ticket, an approved split or a requested revision needs work.
# Exit codes: 0 = work exists, wake the AI. 1 = nothing to do (a normal skip). 2 = the precheck itself failed; the reason is printed on stderr.
# An error never looks like "no work".
# The automation runner has a minimal PATH, so add the places jq, gh and orca live.
export PATH="$PATH:${PRECHECK_EXTRA_PATH-/opt/homebrew/bin:/usr/local/bin:/Applications/Orca.app/Contents/Resources/bin}"
SF="$HOME/.orca/software-factory"; P="$SF/intake-policy.json"
err() { echo "PRECHECK ERROR (precheck-ideas.sh): $1" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || err "jq not found in PATH ($PATH)"
[ -r "$P" ] || err "policy file not readable: $P"
[ "$(jq -r .enabled "$P")" = "true" ] && [ "$(jq -r '.ideas.enabled' "$P")" = "true" ] || exit 1
if [ -x "$SF/bin/lock.sh" ] && "$SF/bin/lock.sh" show install >/dev/null 2>&1; then
  echo "precheck-ideas: install-fix is running (lock install is held); skipping idea sweep" >&2
  exit 1
fi
if [ -x "$SF/bin/intake-pause.sh" ]; then
  P_INFO=$("$SF/bin/intake-pause.sh" show 2>/dev/null); P_RC=$?
  case "$P_RC" in
    0)
      P_OWNER=${P_INFO%% *}; P_EXP=${P_INFO##* }; P_REASON=${P_INFO#* }; P_REASON=${P_REASON% *}
      echo "precheck-ideas: intake is paused by $P_OWNER until $P_EXP ($P_REASON); skipping idea sweep" >&2
      exit 1;;
    1) ;;
    *) err "cannot read intake pause state";;
  esac
fi
command -v orca >/dev/null 2>&1 || err "orca not found in PATH ($PATH); add the Orca bin directory"
ERRF=$(mktemp "${TMPDIR:-/tmp}/precheck-ideas.XXXXXX"); trap 'rm -f "$ERRF"' EXIT
# Preflight: Linear must be reachable through orca, otherwise an empty list below would be mistaken for "no work".
PF=$(orca linear team list --json 2>"$ERRF"); RC=$?
{ [ $RC -eq 0 ] && echo "$PF" | jq -e '.ok == true' >/dev/null 2>&1; } || err "orca linear is not working (exit $RC): $(head -c 300 "$ERRF") $(echo "$PF" | head -c 200)"
OUT=$("$SF/bin/idea-list.sh" 2>"$ERRF"); RC=$?
[ $RC -eq 0 ] || err "bin/idea-list.sh failed (exit $RC): $(head -c 300 "$ERRF")"
printf '%s\n' "$OUT" | grep -qE '^(IDEA|SPLIT|PROJECT|REVISE) [A-Za-z0-9]+-[0-9]+$'
