#!/bin/bash
# Deterministic gate: wake the AI only if the factory is enabled and a covered project has a claim in stage
# awaiting-approval whose pull request carries an owner approval signal that bin/approval.sh accepts (the
# merge-approved label or an owner comment whose whole body is the approval command after awaitingSince), and
# only when allowBotMerge is true for that repository. Read only: no comment, label, claim state or merge.
# Exit codes: 0 = approval is waiting, wake the AI. 1 = nothing to do (a normal skip). 2 = the precheck itself
# failed; the reason is printed on stderr. An error never looks like "no work".
# The automation runner has a minimal PATH, so add the places jq, gh, glab and orca live.
export PATH="$PATH:${PRECHECK_EXTRA_PATH-/opt/homebrew/bin:/usr/local/bin:/Applications/Orca.app/Contents/Resources/bin}"
SF="$HOME/.orca/software-factory"; P="${FACTORY_POLICY:-$SF/intake-policy.json}"
# shellcheck disable=SC2034 # kept for sourced helpers that read the policy path
POL="$P"
err() { echo "PRECHECK ERROR (precheck-approvals.sh): $1" >&2; exit 2; }
command -v jq >/dev/null 2>&1 || err "jq not found in PATH ($PATH)"
[ -r "$P" ] || err "policy file not readable: $P"
jq -e . "$P" >/dev/null 2>&1 || err "policy file is not valid JSON: $P"
[ -x "$SF/bin/claimctl.sh" ] || err "claimctl.sh not found or not executable: $SF/bin/claimctl.sh"
[ "$(jq -r .enabled "$P")" = "true" ] || exit 1
if [ -x "$SF/bin/lock.sh" ] && "$SF/bin/lock.sh" show install >/dev/null 2>&1; then
  echo "precheck-approvals: install-fix is running (lock install is held); skipping approval sweep" >&2
  exit 1
fi
. "$SF/bin/projects.sh" || err "cannot load projects.sh"
# shellcheck disable=SC2034 # read by sourced forge.sh helpers
export FORGE_READONLY=1   # this precheck only reads pull request labels, user and comments
. "$SF/bin/forge.sh" || err "cannot load forge.sh"
NAMES=$(policy_projects) || err "cannot list repositories"
[ -n "$NAMES" ] || exit 1
ERRF=$(mktemp "${TMPDIR:-/tmp}/precheck-approvals.XXXXXX") || err "cannot create a temp file"
trap 'rm -f "$ERRF"' EXIT
# policy_projects already drops excluded project keys; drop a project whose forge identifier is also
# excluded, so exclusion matches by policy project key and by GitHub owner/repo (or GitLab project path).
REPOS=""
while IFS= read -r FACTORY_PROJECT; do
  [ -n "$FACTORY_PROJECT" ] || continue
  jq -e --arg p "$FACTORY_PROJECT" '
    . as $policy
    | (.linear.excludedProjects // []) as $x
    | ($x | index($p)) == null
      and ($x | index($policy.repositories[$p].github // "x")) == null
      and ($x | index($policy.repositories[$p].project // "x")) == null
  ' "$P" >/dev/null 2>"$ERRF"; RC=$?
  case $RC in
    0) REPOS="${REPOS:+$REPOS$'\n'}$FACTORY_PROJECT";;
    1) continue;;
    *) err "cannot check excluded projects in policy: $(head -c 300 "$ERRF")";;
  esac
done < <(printf '%s\n' "$NAMES")
[ -n "$REPOS" ] || exit 1
while IFS= read -r FACTORY_PROJECT; do
  export FACTORY_PROJECT
  FORGE_KIND=$(jq -r --arg p "$FACTORY_PROJECT" '.repositories[$p].forge // "github"' "$P") || err "cannot read forge for $FACTORY_PROJECT"
  if [ "$FORGE_KIND" = gitlab ]; then
    GLHOST=$(jq -r --arg p "$FACTORY_PROJECT" '.repositories[$p].host // "gitlab.com"' "$P") || err "cannot read host for $FACTORY_PROJECT"
    GLPROJECT=$(jq -r --arg p "$FACTORY_PROJECT" '.repositories[$p].project // empty' "$P") || err "cannot read project for $FACTORY_PROJECT"
    REPO="https://$GLHOST/$GLPROJECT"
  else
    REPO=$(jq -r --arg p "$FACTORY_PROJECT" '.repositories[$p].github // empty' "$P") || err "cannot read github for $FACTORY_PROJECT"
  fi
  [ -n "$REPO" ] || err "missing repository identifier for $FACTORY_PROJECT"
  KEYS=$("$SF/bin/claimctl.sh" active) || err "cannot list claims for $FACTORY_PROJECT"
  for k in $KEYS; do
    CLAIM=$("$SF/bin/claimctl.sh" show "$k") || err "cannot read claim $k"
    STAGE=$(printf '%s\n' "$CLAIM" | jq -er .stage) || err "cannot read claim $k"
    [ "$STAGE" = awaiting-approval ] || continue
    PR=$(printf '%s\n' "$CLAIM" | jq -r '.prNumber // empty') || err "cannot read claim $k"
    [ -n "$PR" ] || continue
    CR=$(printf '%s\n' "$CLAIM" | jq -r '.repo // empty') || err "cannot read claim $k"
    if [ -n "$CR" ] && [ "$CR" != "$REPO" ]; then continue; fi
    ALLOW=$(jq -r --arg p "$FACTORY_PROJECT" '
      .merge.allowBotMerge == true and
      (.repositories[$p] | type == "object" and ((has("allowBotMerge") | not) or .allowBotMerge == true))
    ' "$P" 2>"$ERRF") || err "cannot read allowBotMerge for $FACTORY_PROJECT: $(head -c 300 "$ERRF")"
    if [ "$ALLOW" != true ]; then
      echo "precheck-approvals: skip $k PR $PR: allowBotMerge is false for $FACTORY_PROJECT" >&2
      continue
    fi
    "$SF/bin/approval.sh" "$k" "$PR" >/dev/null 2>"$ERRF"; RC=$?
    case $RC in
      0) exit 0;;
      1) continue;;
      *) err "cannot check approval for $k PR $PR (exit $RC): $(head -c 300 "$ERRF")";;
    esac
  done
done < <(printf '%s\n' "$REPOS")
exit 1
