#!/bin/bash
# Deterministic gate: wake the AI only if the factory is enabled and the health sweep has something to do:
# bin/approvals.sh --dry, bin/watchdog.sh --dry or bin/recover.sh --dry prints a WOULD line (or recover reports an
# unknown stage), or an open pull request on a factory/ branch needs action (orphaned claim, conflict, failing CI,
# unresolved review comments or a stalled head), or cleanup is pending.
# A quiet factory starts no session: healthy in-flight claims, held claims, awaiting approval with no signal and human
# pull requests all exit 1. A Linear ticket In Progress with no claim directory is deliberately not counted: the playbook
# asks the session to report those, never to act on them, so waking on them would wake every sweep forever.
# A claim left with the owner (ownerAskedAt set, or only the owner comment pending after the label was delivered) reads
# the Linear ticket labels and wakes when the owner removed needs-human, while a ticket still carrying the label stays
# quiet. An unreadable label read is not a hand-back and falls through to the remaining checks.
# Exit codes: 0 = work exists, wake the AI. 1 = nothing to do (a normal skip). 2 = the precheck itself failed; the reason is printed on stderr.
# An error never looks like "no work".
# The automation runner has a minimal PATH, so add the places jq, gh and orca live (appended, so nothing already on PATH is overridden).
# Test hook: PRECHECK_EXTRA_PATH replaces that list (set it empty in a test).
export PATH="$PATH:${PRECHECK_EXTRA_PATH-/opt/homebrew/bin:/usr/local/bin:/Applications/Orca.app/Contents/Resources/bin}"
SF="$HOME/.orca/software-factory"; P="${FACTORY_POLICY:-$SF/intake-policy.json}"
# shellcheck disable=SC2034 # read by the sourced project and forge helpers
POL="$P"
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
# shellcheck disable=SC2034 # read by the sourced forge layer
FORGE_READONLY=1   # this precheck only ever lists pull requests; refuse any forge write by mistake
. "$SF/bin/forge.sh" || err "cannot load forge.sh"
NAMES=$(policy_projects) || err "cannot list repositories"
[ -n "$NAMES" ] || exit 1
jq -e '[.repositories[]|(.forge//"github")]|index("github")!=null' "$P" >/dev/null 2>&1 && { command -v gh >/dev/null 2>&1 || err "gh not found in PATH ($PATH)"; }
jq -e '[.repositories[]|(.forge//"github")]|index("gitlab")!=null' "$P" >/dev/null 2>&1 && { command -v glab >/dev/null 2>&1 || err "glab not found in PATH ($PATH)"; }
command -v orca >/dev/null 2>&1 || err "orca not found in PATH ($PATH)"
ERRF=$(mktemp "${TMPDIR:-/tmp}/precheck-health.XXXXXX") || err "cannot create a temp file"
trap 'rm -f "$ERRF"' EXIT
AWAITING=$(jq -r '.merge.approval.awaitingLabel // "awaiting-merge-approval"' "$P") || err "cannot read merge.approval.awaitingLabel"
has_claim() { # KEY -> 0 when a claim directory exists for KEY, current or legacy layout
  local key=$1 d
  for d in "$SF/state/claims"/*/"$key" "$SF/state/claims/$key"; do
    [ -d "$d" ] && return 0
  done
  return 1
}
claim_state_file() { # KEY -> path of the claim state.json, current or legacy layout
  local key=$1 d
  for d in "$SF/state/claims"/*/"$key" "$SF/state/claims/$key"; do
    [ -f "$d/state.json" ] && { printf '%s\n' "$d/state.json"; return 0; }
  done
  return 1
}

# Ask the real remediation scripts what they would do. FORGE_READONLY=1 keeps the children read only:
# a write path reached by mistake returns 99 instead of acting.
dry_run() { # SCRIPT
  local out rc
  out=$(FACTORY_PROJECT='' FORGE_READONLY=1 "$SF/bin/$1.sh" --dry 2>&1); rc=$?
  [ $rc -eq 0 ] || err "$1.sh --dry failed (exit $rc): $(printf '%s\n' "$out" | tail -n 20 | head -c 400)"
  # approvals.sh --dry also announces ensuring the watch label while watch.enabled is true. That setup is not
  # actionable on its own: the next sweep that wakes for real work creates the label, so on a quiet factory this
  # line must not wake the health sweep.
  if printf '%s\n' "$out" | grep -v '^WOULD ensure the watch label ' | grep -qE '^(WOULD |unknown stage )'; then exit 0; fi
}
dry_run approvals
dry_run release-holds
dry_run watchdog
dry_run recover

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
  LIST_LIMIT=100
  if [ "$FORGE" = gitlab ]; then
    # forge_gitlab_list treats --limit as a single-page cap, not a total count: omit it so every page of open
    # merge requests is read and a factory branch past the first page is never hidden behind unrelated MRs.
    RAW=$(cr_list "$REPO" number,headBranch,labels,mergeable --state open 2>"$ERRF"); RC=$?
  else
    RAW=$(cr_list "$REPO" number,headBranch,labels,mergeable --state open --limit "$LIST_LIMIT" 2>"$ERRF"); RC=$?
  fi
  if [ $RC -ne 0 ]; then MSG=$(head -c 300 "$ERRF" | tr '\n' ' '); err "$TOOL $CRN list failed for $REPO (exit $RC): $MSG"; fi
  TOTAL=$(printf '%s\n' "$RAW" | jq 'length' 2>"$ERRF") || err "cannot count $TOOL $CRN list for $REPO: $(head -c 300 "$ERRF")"
  # gh pr list has no pagination here: a response that reaches the cap may hide a factory branch past it, so wake
  # conservatively instead of treating the capped list as complete.
  if [ "$FORGE" != gitlab ] && [ "$TOTAL" -ge "$LIST_LIMIT" ]; then exit 0; fi
  PRS=$(printf '%s\n' "$RAW" | jq -c '[.[] | select(((.headBranch // "") | startswith("factory/")))]' 2>"$ERRF") || err "cannot parse $TOOL $CRN list for $REPO: $(head -c 300 "$ERRF")"
  COUNT=$(printf '%s\n' "$PRS" | jq 'length' 2>"$ERRF") || err "cannot count factory pull requests for $REPO: $(head -c 300 "$ERRF")"
  i=0
  while [ "$i" -lt "$COUNT" ]; do
    PR=$(printf '%s\n' "$PRS" | jq -c --argjson i "$i" '.[$i]' 2>"$ERRF") || err "cannot read factory pull request for $REPO: $(head -c 300 "$ERRF")"
    NUM=$(printf '%s\n' "$PR" | jq -r '.number // empty') || err "cannot read number of factory pull request for $REPO"
    [[ "$NUM" =~ ^[0-9]+$ ]] || err "pull request list entry has no number for $REPO"
    BR=$(printf '%s\n' "$PR" | jq -r '.headBranch // empty') || err "cannot read branch of $REPO#$NUM"
    LABELS=$(printf '%s\n' "$PR" | jq -r '(.labels // [])[]' 2>"$ERRF") || err "cannot parse labels of $REPO#$NUM: $(head -c 300 "$ERRF")"
    if printf '%s\n' "$LABELS" | grep -qxE 'needs-human|security'; then i=$((i+1)); continue; fi
    KEY=${BR#factory/}
    [ -n "$KEY" ] || exit 0
    if ! has_claim "$KEY"; then exit 0; fi
    CS=$(claim_state_file "$KEY" || true)
    CSTAGE=""
    if [ -n "$CS" ]; then
      CSTAGE=$(jq -r '.stage // empty' "$CS" 2>"$ERRF") || err "cannot read claim state for $KEY: $(head -c 300 "$ERRF")"
      # A bot code review inside its reply window is healthy work in flight (the same BOTWAIT guard as recover.sh):
      # remediate skips it and recover does not act on it, so its pull request blockers must not wake the sweep.
      BOT_ROUTE=$(jq -r '.reviewRoute // empty' "$CS" 2>"$ERRF") || err "cannot read claim state for $KEY: $(head -c 300 "$ERRF")"
      BOT_REPLY=$(jq -r '.botReplyAt // empty' "$CS" 2>"$ERRF") || err "cannot read claim state for $KEY: $(head -c 300 "$ERRF")"
      if [ "$CSTAGE" = "review" ] && [ "$BOT_ROUTE" = "bot" ] && [ -z "$BOT_REPLY" ]; then
        BOTTO=$(jq -r '(.stageRouting.botReplyTimeoutMinutes // 10) as $t | if ($t|type)=="number" and $t==($t|floor) and $t>=3 and $t<=30 then $t else 10 end' "$P" 2>"$ERRF") || err "cannot read botReplyTimeoutMinutes from policy: $(head -c 300 "$ERRF")"
        BOTS=$(jq -r '.botSentAt // empty' "$CS" 2>"$ERRF") || err "cannot read claim state for $KEY: $(head -c 300 "$ERRF")"
        if [ -n "$BOTS" ]; then
          BOTEPOCH=$(printf '%s\n' "$BOTS" | jq -R -r 'fromdateiso8601' 2>"$ERRF") || err "cannot parse botSentAt for $KEY: $BOTS"
          case "$BOTEPOCH" in ''|*[!0-9]*) err "cannot parse botSentAt for $KEY: $BOTS";; esac
          BOTAGE=$(( ( $(date -u +%s) - BOTEPOCH ) / 60 ))
        else
          BOTAGE=$BOTTO
        fi
        if [ "$BOTAGE" -lt "$BOTTO" ]; then i=$((i+1)); continue; fi
      fi
    fi
    MERGEABLE=$(printf '%s\n' "$PR" | jq -r '.mergeable // empty') || err "cannot read mergeability of $REPO#$NUM"
    case "$MERGEABLE" in conflict|behind|unknown) exit 0;; esac
    CHECKS=$(cr_checks "$REPO" "$NUM" 2>"$ERRF"); RC=$?
    # GitLab's FG_CHECKS_FATAL (3) is a permanent, actionable CI failure (a pipeline that ended with no jobs, or
    # CI switched off), not a transient read error: wake the sweep so remediation can run instead of exiting 2.
    if [ "$FORGE" = gitlab ] && [ $RC -eq "${FG_CHECKS_FATAL:-3}" ]; then exit 0; fi
    [ $RC -eq 0 ] || { MSG=$(head -c 300 "$ERRF" | tr '\n' ' '); err "cr_checks failed for $REPO#$NUM (exit $RC): $MSG"; }
    FAIL=$(printf '%s\n' "$CHECKS" | jq -r 'if type=="array" then any(.[]; (.state // "") == "fail") else error("not an array") end' 2>"$ERRF") || err "cannot parse checks for $REPO#$NUM: $(head -c 300 "$ERRF")"
    [ "$FAIL" = true ] && exit 0
    THREADS=$(cr_unresolved_threads "$REPO" "$NUM" 2>"$ERRF"); RC=$?
    [ $RC -eq 0 ] || { MSG=$(head -c 300 "$ERRF" | tr '\n' ' '); err "cr_unresolved_threads failed for $REPO#$NUM (exit $RC): $MSG"; }
    THREADS=$(printf '%s\n' "$THREADS" | tr -d '[:space:]')
    case "$THREADS" in ''|*[!0-9]*) err "cannot parse unresolved thread count for $REPO#$NUM: $THREADS";; esac
    [ "$THREADS" -gt 0 ] && exit 0
    # A fixable change-requested review (from anyone other than the factory account) must wake the sweep even when
    # checks pass, there are no unresolved threads and the awaiting-merge-approval label suppresses the old-head wake.
    if [ -n "$CS" ]; then
      case "$CSTAGE" in
        done|claimed|triage|architect|spec|dev|qa) ;;
        *)
          # onHold means the ticket is already parked: check it first so a ticket that is already parked does not
          # wake forever on a stale-review marker alone. A claim left with the owner also stays quiet on stale
          # markers, unless the owner removed needs-human from the Linear ticket (a hand-back), which wakes the sweep
          # so remediate.sh can resume it. A pending owner notification (the needs-human label or comment from
          # remediate.sh still not delivered) is not yet "with the owner" and must still wake the sweep so it can be
          # retried.
          if [ "$(jq -r '.onHold // false' "$CS" 2>"$ERRF")" != true ]; then
            ASK_AT=$(jq -r '.ownerAskedAt // empty' "$CS" 2>"$ERRF") || err "cannot read claim state for $KEY: $(head -c 300 "$ERRF")"
            ASK_LP=$(jq -r '.ownerAskLabelPending // false' "$CS" 2>"$ERRF") || err "cannot read claim state for $KEY: $(head -c 300 "$ERRF")"
            ASK_CP=$(jq -r '.ownerAskCommentPending // false' "$CS" 2>"$ERRF") || err "cannot read claim state for $KEY: $(head -c 300 "$ERRF")"
            if [ -n "$ASK_AT" ] || { [ "$ASK_LP" = false ] && [ "$ASK_CP" = true ]; }; then
              LJ_ASK=$(orca linear issue "$KEY" --json 2>/dev/null) || LJ_ASK=""
              ASK_LABEL_STATE=$(printf '%s' "$LJ_ASK" | jq -r '
                try (
                  if ((.result.issue? | type) != "object") then "unreadable"
                  elif (((.result.issue.identifier? // "") | (type == "string" and length > 0)) | not) then "unreadable"
                  elif (.result.issue | has("labels") | not) then "unreadable"
                  elif ((.result.issue.labels | type) != "array") then "unreadable"
                  elif ([.result.issue.labels[] | if type == "object" then (.name // "") else . end] | index("needs-human") != null) then "held"
                  else "handback" end
                ) catch "unreadable"
              ' 2>/dev/null) || ASK_LABEL_STATE="unreadable"
              [ -n "$ASK_LABEL_STATE" ] || ASK_LABEL_STATE="unreadable"
              # Only a readable labels array with needs-human gone is a hand-back; held stays with the owner,
              # and unreadable, missing or non-array labels fall through to the remaining checks.
              if [ "$ASK_LABEL_STATE" = "handback" ]; then exit 0; fi
            fi
            if [ -z "$ASK_AT" ]; then
              if [ "$ASK_LP" = true ] || [ "$ASK_CP" = true ]; then exit 0; fi
              if [ "$(jq -r '.staleReviewPending // false' "$CS" 2>"$ERRF")" = true ]; then exit 0; fi
              REVS=$(cr_latest_reviews "$REPO" "$NUM" 2>"$ERRF"); RC=$?
              [ $RC -eq 0 ] || { MSG=$(head -c 300 "$ERRF" | tr '\n' ' '); err "cr_latest_reviews failed for $REPO#$NUM (exit $RC): $MSG"; }
              if [ -n "$REVS" ] && [ "$REVS" != "[]" ]; then
                printf '%s' "$REVS" | jq -e 'type=="array"' >/dev/null 2>"$ERRF" || err "cannot parse reviews for $REPO#$NUM: $(head -c 300 "$ERRF")"
                if printf '%s' "$REVS" | jq -e 'any(.[]; .state == "CHANGES_REQUESTED")' >/dev/null 2>&1; then
                  ME=$(cr_whoami "$REPO" 2>"$ERRF"); RC=$?
                  [ $RC -eq 0 ] || { MSG=$(head -c 300 "$ERRF" | tr '\n' ' '); err "cr_whoami failed for $REPO (exit $RC): $MSG"; }
                  CR_JSON=$(printf '%s' "$REVS" | jq -c --arg me "$ME" '[.[] | select(.state=="CHANGES_REQUESTED" and .login!=$me)] | sort_by(.login, (.at // ""), (.id // ""))')
                  if [ "$CR_JSON" != "[]" ]; then
                    HANDLED_CR=$(jq -r '.handledChangesRequested // empty' "$CS" 2>"$ERRF")
                    CR_UNHANDLED=0
                    while IFS= read -r CR_REV; do
                      [ -n "$CR_REV" ] || continue
                      CR_TOKEN=$(printf '%s' "$CR_REV" | jq -c '{login, state, at: (.at // ""), id: (.id // "")}' | shasum -a 256 | cut -c1-16)
                      case " $HANDLED_CR " in *" $CR_TOKEN "*) ;; *) CR_UNHANDLED=1;; esac
                    done < <(printf '%s' "$CR_JSON" | jq -c '.[]')
                    [ "$CR_UNHANDLED" = 1 ] && exit 0
                  fi
                fi
              fi
            fi
          fi;;
      esac
    fi
    PUSHED=$(cr_head_pushed "$REPO" "$NUM" 2>"$ERRF"); RC=$?
    if [ $RC -ne 0 ]; then
      # GitHub's cr_head_pushed returns 1 when the activity feed has no entry for this head, which is not an API
      # error: wake conservatively instead of failing the precheck, while a real read failure still exits 2.
      if grep -q 'no push activity found for head' "$ERRF"; then exit 0; fi
      MSG=$(head -c 300 "$ERRF" | tr '\n' ' '); err "cr_head_pushed failed for $REPO#$NUM (exit $RC): $MSG"
    fi
    PUSHED=$(printf '%s\n' "$PUSHED" | head -n1 | tr -d '\r')
    if [ -n "$PUSHED" ]; then
      P_EPOCH=$(printf '%s\n' "$PUSHED" | jq -R -r 'fromdateiso8601' 2>"$ERRF") || err "cannot parse head push time for $REPO#$NUM: $PUSHED"
      case "$P_EPOCH" in ''|*[!0-9]*) err "cannot parse head push time for $REPO#$NUM: $PUSHED";; esac
      NOW=$(date -u +%s)
      if [ $((NOW - P_EPOCH)) -gt 7200 ] && ! printf '%s\n' "$LABELS" | grep -qxF "$AWAITING"; then exit 0; fi
    fi
    i=$((i+1))
  done
done < <(printf '%s\n' "$NAMES")
if [ "$FOUND" = 1 ] && [ -x "$SF/bin/cleanup.sh" ]; then
  "$SF/bin/cleanup.sh" --pending >/dev/null 2>"$ERRF"; RC=$?
  case $RC in
    0) FOUND=0;;
    1) ;;
    *) MSG=$(head -c 300 "$ERRF" | tr '\n' ' '); err "cleanup.sh --pending failed (exit $RC): $MSG";;
  esac
fi
if [ "$FOUND" = 1 ] && [ -x "$SF/bin/score-failures.sh" ]; then
  "$SF/bin/score-failures.sh" --pending >/dev/null 2>"$ERRF"; RC=$?
  case $RC in
    0) FOUND=0;;
    1) ;;
    *) MSG=$(head -c 300 "$ERRF" | tr '\n' ' '); err "score-failures.sh --pending failed (exit $RC): $MSG";;
  esac
fi
exit "$FOUND"
