#!/bin/bash
# Deterministic gate: wake the AI only if the factory is enabled and the health sweep has something to do:
# bin/approvals.sh --dry, bin/watchdog.sh --dry or bin/recover.sh --dry prints a WOULD line (or recover reports an
# unknown stage), or an open factory/* pull request has a conflict, a failing check or an unresolved thread.
# A quiet factory starts no session: healthy in-flight claims, held claims, awaiting approval with no signal and human
# pull requests all exit 1. A Linear ticket In Progress with no claim directory is deliberately not counted: the playbook
# asks the session to report those, never to act on them, so waking on them would wake every sweep forever.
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
if [ -x "$SF/bin/lock.sh" ] && "$SF/bin/lock.sh" show install >/dev/null 2>&1; then
  echo "precheck-health: install-fix is running (lock install is held); skipping health sweep" >&2
  exit 1
fi
[ -x "$SF/bin/claimctl.sh" ] || err "claimctl.sh not found or not executable: $SF/bin/claimctl.sh"
. "$SF/bin/projects.sh" || err "cannot load projects.sh"
FORGE_READONLY=1   # this precheck only ever lists pull requests; refuse any forge write by mistake
. "$SF/bin/forge.sh" || err "cannot load forge.sh"
NAMES=$(policy_projects) || err "cannot list repositories"
[ -n "$NAMES" ] || exit 1
jq -e '[.repositories[]|(.forge//"github")]|index("github")!=null' "$P" >/dev/null 2>&1 && { command -v gh >/dev/null 2>&1 || err "gh not found in PATH ($PATH)"; }
jq -e '[.repositories[]|(.forge//"github")]|index("gitlab")!=null' "$P" >/dev/null 2>&1 && { command -v glab >/dev/null 2>&1 || err "glab not found in PATH ($PATH)"; }
command -v orca >/dev/null 2>&1 || err "orca not found in PATH ($PATH)"
ERRF=$(mktemp "${TMPDIR:-/tmp}/precheck-health.XXXXXX") || err "cannot create a temp file"
trap 'rm -f "$ERRF"' EXIT

# Ask the real remediation scripts what they would do. FORGE_READONLY=1 keeps the children read only:
# a write path reached by mistake returns 99 instead of acting.
dry_run() { # SCRIPT
  local out rc
  out=$(FACTORY_PROJECT='' FORGE_READONLY=1 "$SF/bin/$1.sh" --dry 2>&1); rc=$?
  [ $rc -eq 0 ] || err "$1.sh --dry failed (exit $rc): $(printf '%s\n' "$out" | tail -n 20 | head -c 400)"
  if printf '%s\n' "$out" | grep -qE '^(WOULD |unknown stage )'; then exit 0; fi
}
dry_run approvals
dry_run watchdog
dry_run recover

while IFS= read -r FACTORY_PROJECT; do
  FORGE=$(repo_value '.forge // "github"')
  if [ "$FORGE" = gitlab ]; then
    GLHOST=$(repo_value '.host // "gitlab.com"'); GLPROJECT=$(repo_value '.project // empty')
    REPO="https://$GLHOST/$GLPROJECT"; TOOL=glab; CRN=mr
  else
    REPO=$(repo_value '.github // empty'); TOOL='gh'; CRN='pr'
  fi
  [ -n "$REPO" ] || err "missing github for $FACTORY_PROJECT"
  RAW=$(cr_list "$REPO" number,headBranch,mergeable --state open 2>"$ERRF"); RC=$?
  if [ $RC -ne 0 ]; then MSG=$(head -c 300 "$ERRF" | tr '\n' ' '); err "$TOOL $CRN list failed for $REPO (exit $RC): $MSG"; fi
  ROWS=$(printf '%s\n' "$RAW" | jq -r 'if type!="array" then error("not an array") else
    .[] | select((.headBranch // "") | startswith("factory/")) | [.number, (.mergeable // "")] | @tsv end' 2>"$ERRF") \
    || err "$TOOL $CRN list returned unreadable JSON for $REPO: $(head -c 300 "$ERRF")"
  while IFS=$'\t' read -r NUM MERGEABLE; do
    [ -n "$NUM" ] || continue
    [[ "$NUM" =~ ^[0-9]+$ ]] || err "pull request list entry has no number for $REPO"
    [ "$MERGEABLE" = conflict ] && exit 0
    CHECKS=$(cr_checks "$REPO" "$NUM" 2>"$ERRF"); RC=$?
    case $RC in
      0)
        printf '%s\n' "$CHECKS" | jq -e 'type=="array" and any(.[]; .state=="fail")' >/dev/null 2>&1 && exit 0
        printf '%s\n' "$CHECKS" | jq -e 'type=="array"' >/dev/null 2>&1 || err "cannot parse checks for $REPO#$NUM: $(head -c 300 "$ERRF")";;
      3) exit 0;;
      *) err "cannot read checks for $REPO#$NUM (exit $RC): $(head -c 300 "$ERRF")";;
    esac
    THREADS=$(cr_unresolved_threads "$REPO" "$NUM" 2>"$ERRF"); RC=$?
    [ $RC -eq 0 ] || err "cannot read unresolved threads for $REPO#$NUM (exit $RC): $(head -c 300 "$ERRF")"
    [[ "$THREADS" =~ ^[0-9]+$ ]] || err "cannot parse unresolved thread count for $REPO#$NUM: $(head -c 200 "$THREADS")"
    [ "$THREADS" -gt 0 ] && exit 0
  done <<< "$ROWS"
done < <(printf '%s\n' "$NAMES")

if [ -x "$SF/bin/cleanup.sh" ]; then
  "$SF/bin/cleanup.sh" --pending >/dev/null 2>"$ERRF"; RC=$?
  case $RC in
    0) exit 0;;
    1) ;;
    *) MSG=$(head -c 300 "$ERRF" | tr '\n' ' '); err "cleanup.sh --pending failed (exit $RC): $MSG";;
  esac
fi
exit 1
