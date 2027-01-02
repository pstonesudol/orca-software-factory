#!/bin/bash
# Deterministic gate: wake the AI only if the factory is enabled and the health sweep has something to do:
# bin/approvals.sh --dry, bin/watchdog.sh --dry or bin/recover.sh --dry prints a WOULD line (or recover reports an
# unknown stage), or an open pull request on a factory/ branch needs action (orphaned claim, conflict, failing CI,
# unresolved review comments or a stalled head), or cleanup is pending.
# A needs-human label on a factory pull request is not ignored outright: when its claim carries the factory release
# marker (before an owner ask) or a pending factory pull request label removal for this pull request, with no owner
# hold or unanswered owner question taking precedence, the label is factory-added and the pull request is checked
# like an unlabelled one. A pending owner notification is not proof the pull request label is factory-added (ask_owner
# only adds the Linear ticket label), but still wakes the sweep on its own, even when a pending ticket label removal
# record exists too, so the unfinished notification is retried, unless the Linear ticket is already Done or Canceled:
# bin/remediate.sh's finished-ticket report runs before it ever reaches the ask_owner retry, so that state stays
# quiet while an unreadable ticket state or a security label still let the notification wake the sweep.
# A factory-parked needs-human pull request wakes only for blockers bin/remediate.sh acts on (conflict, unresolved
# threads, changes-requested review or stale review/approval), not for being behind, an unknown merge state or failing
# CI alone, and not for an old head. A factory-parked claim whose ticket is Done or Canceled stays quiet for a blocker
# too, using the same terminal-state check as the pending label removal path. A pending factory label removal still
# wakes the sweep, and a pending Linear ticket label removal wakes the sweep before a needs-human pull request label
# check can skip the pull request, without treating that as permission to remove the pull request label or start a worker.
# A security label is always ignored, and a needs-human pull request with no claim directory or without the factory
# proof still does not wake the sweep.
# The hold conditions bin/remediate.sh reports for a factory-parked claim keep the precheck quiet on every path that
# would otherwise admit it: onHold, an unanswered owner question, ownerAskedAt while the ticket still carries
# needs-human or its labels cannot be read, a security label on the pull request or on any target of its pending
# removal set, and a Linear ticket that carries security or whose labels cannot be read. Linear labels are read
# lazily, only for a claim that would otherwise wake. A claim with a pending factory label removal wakes the sweep
# even when its pull request is otherwise green and quiet, so the removal retry gets a session, unless its ticket is
# already Done or Canceled (left for cleanup/finish); a pending pull request removal still wakes after an owner ask
# because bin/remediate.sh keeps retrying it, while onHold and an unanswered owner question keep precedence for both
# and ownerAskedAt keeps precedence for a pending ticket removal. Pending records journaled while the claim lock was
# busy count as pending too, and a security-held or unreadable Linear ticket, or a held or unreadable removal target in
# the pending set, does not wake for a pending removal the remediation sweep skips.
# A quiet factory starts no session: healthy in-flight claims, held claims, awaiting approval with no signal and human
# pull requests all exit 1. A Linear ticket In Progress with no claim directory is deliberately not counted: the playbook
# asks the session to report those, never to act on them, so waking on them would wake every sweep forever.
# A claim left with the owner (ownerAskedAt set, or only the owner comment pending after the label was delivered) reads
# the Linear ticket labels and wakes when the owner removed needs-human, while a ticket still carrying the label stays
# quiet. An unreadable label read is not a hand-back and falls through to the remaining checks, and neither is a Done
# or Canceled ticket, since bin/remediate.sh's own hand-back check never resumes a finished ticket.
# Exit codes: 0 = work exists, wake the AI. 1 = nothing to do (a normal skip). 2 = the precheck itself failed; the reason is printed on stderr.
# An error never looks like "no work".
# The automation runner has a minimal PATH, so add the places jq, gh and orca live (appended, so nothing already on PATH is overridden).
# Test hook: PRECHECK_EXTRA_PATH replaces that list (set it empty in a test).
export PATH="$PATH:${PRECHECK_EXTRA_PATH-/opt/homebrew/bin:/usr/local/bin:/Applications/Orca.app/Contents/Resources/bin}"
SF="$HOME/.orca/software-factory"; P="${FACTORY_POLICY:-$SF/intake-policy.json}"
# shellcheck disable=SC2034 # read by the sourced project and forge helpers
POL="$P"
err() {
  local msg=$1
  msg=${msg//$'\n'/ }
  msg=${msg//$'\r'/ }
  echo "PRECHECK ERROR (precheck-health.sh): $msg" >&2
  exit 2
}
COLLECT=${PRECHECK_HEALTH_COLLECT:-0}
WAKE_COUNT=0
wake() {
  WAKE_COUNT=$((WAKE_COUNT+1))
  echo "$1"
  [ "$COLLECT" = 1 ] || exit 0
  return 0
}
command -v jq >/dev/null 2>&1 || err "jq not found in PATH ($PATH)"
[ -r "$P" ] || err "policy file not readable: $P"
jq -e . "$P" >/dev/null 2>&1 || err "policy file is not valid JSON: $P"
[ "$(jq -r .enabled "$P")" = "true" ] || exit 1
if [ -x "$SF/bin/lock.sh" ] && "$SF/bin/lock.sh" show install >/dev/null 2>&1; then
  echo "precheck-health: install-fix is running (lock install is held); skipping health sweep" >&2
  exit 1
fi
[ -x "$SF/bin/claimctl.sh" ] || err "claimctl.sh not found or not executable: $SF/bin/claimctl.sh"
[ "${FACTORY_REPORTS_SWEEP:-1}" = 0 ] || [ ! -x "$SF/bin/reports.sh" ] || "$SF/bin/reports.sh" refresh --json --daily </dev/null >/dev/null 2>&1 || true
. "$SF/bin/projects.sh" || err "cannot load projects.sh"
# shellcheck disable=SC2034 # read by the sourced forge layer
FORGE_READONLY=1   # this precheck only ever lists pull requests; refuse any forge write by mistake
. "$SF/bin/forge.sh" || err "cannot load forge.sh"
. "$SF/bin/checks.sh" || err "cannot load checks.sh"
NAMES=$(policy_projects) || err "cannot list repositories"
[ -n "$NAMES" ] || exit 1
jq -e '[.repositories[]|(.forge//"github")]|index("github")!=null' "$P" >/dev/null 2>&1 && { command -v gh >/dev/null 2>&1 || err "gh not found in PATH ($PATH)"; }
jq -e '[.repositories[]|(.forge//"github")]|index("gitlab")!=null' "$P" >/dev/null 2>&1 && { command -v glab >/dev/null 2>&1 || err "glab not found in PATH ($PATH)"; }
command -v orca >/dev/null 2>&1 || err "orca not found in PATH ($PATH)"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/precheck-health.XXXXXX") || err "cannot create a temp directory"
ERRF="$WORK/err"
: > "$ERRF"
trap 'rm -rf "$WORK"' EXIT
STATE_SEQ=0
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
claim_effective_state() { # KEY -> state.json path, or a temp file folding in journaled pending updates
  local key=$1 raw dir pd merged
  local -a files
  raw=$(claim_state_file "$key") || return 1
  dir=${raw%/state.json}
  pd="$dir/pending-updates"
  if [ ! -d "$pd" ]; then printf '%s\n' "$raw"; return 0; fi
  files=("$pd"/*.json)
  if [ ! -e "${files[0]}" ]; then printf '%s\n' "$raw"; return 0; fi
  STATE_SEQ=$((STATE_SEQ+1))
  merged="$WORK/claim-$STATE_SEQ.json"
  if jq -s '
      .[0] as $s
      | (.[1:] | map(.set // {}) | add // {}) as $sets
      | $s + $sets
    ' "$raw" "${files[@]}" > "$merged" 2>/dev/null; then
    printf '%s\n' "$merged"
    return 0
  fi
  rm -f "$merged"
  printf '%s\n' "$raw"
}
# 0 when Orca cannot confirm DISPATCH's worker chain settled: a live worker or an unreadable read.
# 1 only when the latest dispatch in the chain is confirmed settled or gone. Follows handedOnTo hops
# with the same hop cap as bin/lib.sh so a worker given more to do still counts as in flight.
worker_chain_in_flight() { # DISPATCH
  local d=$1 visited="" hops=0 o rc line state stage detail handed
  while [ -n "$d" ]; do
    case " $visited " in *" $d "*) return 0;; esac
    visited="$visited $d"
    rc=0
    o=$(orca orchestration worker-show --dispatch "$d" --json --full 2>/dev/null) || rc=$?
    if [ -n "$o" ] && printf '%s' "$o" | jq -e '.ok == false and .error.code == "dispatch_not_found"' >/dev/null 2>&1; then
      return 1
    fi
    [ "$rc" -eq 0 ] || return 0
    [ -n "$o" ] || return 0
    line=$(printf '%s' "$o" | jq -r '
      if .ok != true or (.result | type) != "object" then empty else
      [ (.result.worker.state // .result.state // ""),
        (.result.worker.stage // .result.stage // ""),
        (.result.projection.stage.detail // .result.stage // ""),
        (.result.handedOnTo // "")
      ] | map(if . == null then "" else tostring end) | join("\u001f") end' 2>/dev/null) || return 0
    [ -n "$line" ] || return 0
    IFS=$'\x1f' read -r state stage detail handed <<< "$line"
    if [ -n "$handed" ]; then
      hops=$((hops+1)); [ "$hops" -le 5 ] || return 0
      d=$handed
      continue
    fi
    case "$state" in succeeded|failed|stopped|abandoned) return 1;; esac
    case "$stage" in settled|process_stopped|released) return 1;; esac
    case "$detail" in settled|process_stopped|released) return 1;; esac
    return 0
  done
  return 1
}
# Linear reads are lazy: only a claim that would otherwise wake the sweep calls ensure_ticket_labels, once per
# pull request iteration. bin/remediate.sh skips a claim whose Linear labels cannot be read and reports an owner-only
# hold for security, so either means the precheck stays quiet instead of waking a session every sweep.
TICKET_LABELS_CHECKED=0
TICKET_LABELS_OK=0
TICKET_LABELS=""
TICKET_STATE=""
TARGET_PR_CHECKED=0
TARGET_PR_HELD=0
reset_claim_checks() {
  TICKET_LABELS_CHECKED=0
  TICKET_LABELS_OK=0
  TICKET_LABELS=""
  TICKET_STATE=""
  TARGET_PR_CHECKED=0
  TARGET_PR_HELD=0
}
ensure_ticket_labels() { # KEY: sets TICKET_LABELS_OK, TICKET_LABELS and TICKET_STATE without exiting
  local key=$1 out labels
  [ "$TICKET_LABELS_CHECKED" = 1 ] && return 0
  TICKET_LABELS_CHECKED=1
  TICKET_LABELS_OK=0
  TICKET_LABELS=""
  TICKET_STATE=""
  out=$(orca linear issue "$key" --json 2>/dev/null) || return 0
  labels=$(printf '%s' "$out" | jq -r '
    if ((.result.issue? | type) != "object") then error("issue")
    elif (((.result.issue.identifier? // "") | (type == "string" and length > 0)) | not) then error("identifier")
    elif (.result.issue | has("labels") | not) then error("labels")
    elif ((.result.issue.labels | type) != "array") then error("labels")
    else .result.issue.labels[] | if type == "object" then (.name // "") else . end
      | select(type == "string" and length > 0)
    end
  ' 2>/dev/null) || return 0
  TICKET_STATE=$(printf '%s' "$out" | jq -r '(.result.issue.state | if type=="object" then .name else . end) // empty' 2>/dev/null) || TICKET_STATE=""
  TICKET_LABELS="$labels"
  TICKET_LABELS_OK=1
}
check_pending_pr_target() { # KEY CS CURRENT_NUM: sets TARGET_PR_HELD when any pending removal target cannot be changed
  local cs=$2 num=$3 targets target confirmed view labels marker
  [ "$TARGET_PR_CHECKED" = 1 ] && return 0
  TARGET_PR_CHECKED=1
  TARGET_PR_HELD=0
  jq -e '(.factoryLabelRemovalPrPending // false) == true' "$cs" >/dev/null 2>&1 || return 0
  # Same gate as bin/remediate.sh: only a pending removal that is not blocked by an owner hold precedence is checked.
  if [ "$(jq -r '.onHold // false' "$cs" 2>/dev/null)" = true ] \
    || [ "$(jq -r '(. as $s | (($s.heldQuestions // []) | type) == "array" and (($s.heldQuestions // []) | length) > 0 and (($s.heldAnswer // "") == ""))' "$cs" 2>/dev/null)" = true ]; then
    return 0
  fi
  # Same target order and fallback as bin/remediate.sh pending_pr_targets: the numeric primary first, then the rest of
  # the pending set, falling back to the current pull request when the record names none.
  targets=$(jq -r --arg num "$num" '
    . as $s
    | (($s.factoryLabelRemovalPr // "") | tostring) as $primary
    | (if ($primary | test("^[0-9]+$")) then $primary else null end) as $p
    | ([($s.factoryLabelRemovalPrs // [])
        | if type == "array" then .[] else empty end
        | tostring | select(test("^[0-9]+$")) | tonumber] | unique | sort) as $arr
    | ((if $p != null then [$p | tonumber] else [] end)
       + ($arr | map(select($p == null or (tostring) != $p))))
    | if length == 0 then [$num | tonumber] else . end
    | .[] | tostring
  ' "$cs" 2>/dev/null) || targets=""
  if [ -z "$targets" ]; then targets=$num; fi
  marker=$(jq -r '.factoryReleaseReason // empty' "$cs" 2>/dev/null)
  while IFS= read -r target; do
    [ -n "$target" ] || continue
    confirmed=0
    if jq -e --arg t "$target" '
      ((((.factoryLabelRemovalPr // "") | tostring) | test("^[0-9]+$")) and (((.factoryLabelRemovalPr // "") | tostring) == $t))
      or ((.factoryLabelRemovalPrs // []) | if type == "array" then any(.[]; (tostring) == $t) else false end)
    ' "$cs" >/dev/null 2>&1; then confirmed=1; fi
    view=$(cr_view "$REPO" "$target" labels 2>/dev/null) || { TARGET_PR_HELD=1; return 0; }
    labels=$(printf '%s' "$view" | jq -r 'if (.labels | type) == "array" then (.labels[]? // empty) else error("bad labels") end' 2>/dev/null) \
      || { TARGET_PR_HELD=1; return 0; }
    if printf '%s\n' "$labels" | grep -qx 'security'; then TARGET_PR_HELD=1; return 0; fi
    if printf '%s\n' "$labels" | grep -qx 'needs-human' && [ "$confirmed" != 1 ] && [ -z "$marker" ]; then
      TARGET_PR_HELD=1
      return 0
    fi
  done <<< "$targets"
  return 0
}
factory_parked_held() { # KEY CS NUM -> 0 when bin/remediate.sh would only report a hold and change nothing
  local key=$1 cs=$2 num=$3 pending_pr notify_pending owner_asked
  jq -e '(.stage // "") == "released" and ((.factoryReleaseReason // "") != "")' "$cs" >/dev/null 2>&1 || return 1
  if [ "$(jq -r '.onHold // false' "$cs" 2>/dev/null)" = true ]; then return 0; fi
  if [ "$(jq -r '(. as $s | (($s.heldQuestions // []) | type) == "array" and (($s.heldQuestions // []) | length) > 0 and (($s.heldAnswer // "") == ""))' "$cs" 2>/dev/null)" = true ]; then return 0; fi
  pending_pr=$(jq -r --arg num "$num" '((.factoryLabelRemovalPrPending // false) == true) and (((((.factoryLabelRemovalPr // "") | tostring) as $p | (($p | test("^[0-9]+$")) | not) or ($p == $num))) or ((.factoryLabelRemovalPrs // []) | if type == "array" then any(.[]; (tostring) == $num) else false end))' "$cs" 2>/dev/null) || pending_pr=false
  owner_asked=$(jq -r '.ownerAskedAt // empty' "$cs" 2>/dev/null)
  check_pending_pr_target "$key" "$cs" "$num"
  [ "$TARGET_PR_HELD" = 1 ] && return 0
  # An unfinished owner notification is retried before remediate reads the Linear labels, so let that wake through,
  # unless the ticket is already Done or Canceled: bin/remediate.sh's finished-ticket report runs before it ever
  # reaches the ask_owner retry, so a finished ticket falls through to the same terminal-state check below instead
  # of returning here. An unreadable ticket state keeps waking so the notification delivery is retried.
  notify_pending=$(jq -r '
    ((.ownerAskLabelPending // false) == true or (.ownerAskCommentPending // false) == true)
    and (.onHold != true)
    and ((.ownerAskedAt // "") == "")
    and (((((.heldQuestions // []) | type) == "array") and (((.heldQuestions // []) | length) > 0) and ((.heldAnswer // "") == "")) | not)
  ' "$cs" 2>/dev/null) || notify_pending=false
  if [ "$notify_pending" = true ]; then
    ensure_ticket_labels "$key"
    if [ "$TICKET_LABELS_OK" != 1 ]; then return 1; fi
    case "$TICKET_STATE" in
      Done|Canceled) ;;
      *) return 1;;
    esac
  fi
  ensure_ticket_labels "$key"
  [ "$TICKET_LABELS_OK" = 1 ] || return 0
  if printf '%s\n' "$TICKET_LABELS" | grep -qx 'security'; then return 0; fi
  # A Done or Canceled ticket is left for cleanup/finish by bin/remediate.sh, so a factory-parked claim must not wake
  # every sweep for a blocker either. An empty or unreadable state falls through unchanged.
  case "$TICKET_STATE" in
    Done|Canceled) return 0;;
  esac
  # An owner ask is a hold only while the ticket still carries needs-human; once the owner removes it the claim is
  # handed back and a fixable blocker wakes the sweep again. A pending pull request label removal still wins.
  if [ -n "$owner_asked" ] && [ "$pending_pr" != true ] \
    && printf '%s\n' "$TICKET_LABELS" | grep -qx 'needs-human'; then return 0; fi
  return 1
}

# The recovery dry run output is kept so a claim it decided is still waiting on the bot review can skip its pull
# request blockers below without reading the bot chat a second time.
RECOVER_DRY="$WORK/recover-dry.out"
: > "$RECOVER_DRY"
# Ask the real remediation scripts what they would do. FORGE_READONLY=1 keeps the children read only:
# a write path reached by mistake returns 99 instead of acting.
dry_run() { # SCRIPT
  local out rc line
  out=$(FACTORY_PROJECT='' FORGE_READONLY=1 "$SF/bin/$1.sh" --dry 2>&1); rc=$?
  [ $rc -eq 0 ] || err "$1.sh --dry failed (exit $rc): $(printf '%s\n' "$out" | tail -n 20 | head -c 400)"
  if [ "$1" = recover ]; then printf '%s\n' "$out" > "$RECOVER_DRY"; fi
  # approvals.sh --dry also announces ensuring the watch label while watch.enabled is true. That setup is not
  # actionable on its own: the next sweep that wakes for real work creates the label, so on a quiet factory this
  # line must not wake the health sweep.
  while IFS= read -r line || [ -n "$line" ]; do
    [ -n "$line" ] || continue
    wake "dry-run $1 $line"
  done < <(printf '%s\n' "$out" | grep -v '^WOULD ensure the watch label ' | grep -E '^(WOULD |unknown stage )')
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
  # shellcheck disable=SC2034 # read by checks_by_name/checks_ok below, the same CI judgment bin/remediate.sh uses
  CHECKS_RE=$(repo_value '.checksRe // empty')
  # shellcheck disable=SC2034 # read by checks_ok below
  REQUIRED_COUNT=$(repo_value '.requiredCheckCount // $policy.merge.requiredCheckCount // 2')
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
  if [ "$FORGE" != gitlab ] && [ "$TOTAL" -ge "$LIST_LIMIT" ]; then
    wake "pr-list-cap $REPO"
    if [ "$COLLECT" = 1 ]; then continue; fi
  fi
  PRS=$(printf '%s\n' "$RAW" | jq -c '[.[] | select(((.headBranch // "") | startswith("factory/")))]' 2>"$ERRF") || err "cannot parse $TOOL $CRN list for $REPO: $(head -c 300 "$ERRF")"
  COUNT=$(printf '%s\n' "$PRS" | jq 'length' 2>"$ERRF") || err "cannot count factory pull requests for $REPO: $(head -c 300 "$ERRF")"
  i=0
  while [ "$i" -lt "$COUNT" ]; do
    PR=$(printf '%s\n' "$PRS" | jq -c --argjson i "$i" '.[$i]' 2>"$ERRF") || err "cannot read factory pull request for $REPO: $(head -c 300 "$ERRF")"
    NUM=$(printf '%s\n' "$PR" | jq -r '.number // empty') || err "cannot read number of factory pull request for $REPO"
    [[ "$NUM" =~ ^[0-9]+$ ]] || err "pull request list entry has no number for $REPO"
    BR=$(printf '%s\n' "$PR" | jq -r '.headBranch // empty') || err "cannot read branch of $REPO#$NUM"
    LABELS=$(printf '%s\n' "$PR" | jq -r '(.labels // [])[]' 2>"$ERRF") || err "cannot parse labels of $REPO#$NUM: $(head -c 300 "$ERRF")"
    if printf '%s\n' "$LABELS" | grep -qx 'security'; then i=$((i+1)); continue; fi
    PR_NEEDS_HUMAN=0
    if printf '%s\n' "$LABELS" | grep -qx 'needs-human'; then PR_NEEDS_HUMAN=1; fi
    KEY=${BR#factory/}
    if [ -z "$KEY" ]; then
      wake "orphan-pr $NUM $REPO project=$FACTORY_PROJECT"
      if [ "$COLLECT" = 1 ]; then i=$((i+1)); continue; fi
    fi
    if ! has_claim "$KEY"; then
      # A needs-human pull request the factory does not own is kept skipped as before, never treated as orphaned.
      if [ "$PR_NEEDS_HUMAN" = 1 ]; then i=$((i+1)); continue; fi
      wake "orphan-pr $NUM $REPO project=$FACTORY_PROJECT"
      if [ "$COLLECT" = 1 ]; then i=$((i+1)); continue; fi
    fi
    CS=$(claim_effective_state "$KEY" || true)
    CSTAGE=""
    reset_claim_checks
    if [ "$PR_NEEDS_HUMAN" = 1 ]; then
      # The label is factory-added only with the factory release marker or a pending pull request label removal, and no
      # owner hold or asked owner question taking precedence (the same gate bin/remediate.sh applies). Missing or
      # unreadable claim state counts as not factory-added. A pending owner notification is not proof the label is
      # factory-added (ask_owner only adds the Linear ticket label), but still wakes the sweep on its own so the
      # unfinished notification is retried, unless an owner hold or asked owner question takes precedence.
      if [ -z "$CS" ]; then i=$((i+1)); continue; fi
      FACTORY_LABEL=$(jq -r --arg num "$NUM" '
        . as $s
        | (.onHold != true)
          and (((($s.heldQuestions // []) | type) == "array"
                and (($s.heldQuestions // []) | length) > 0
                and (($s.heldAnswer // "") == "")) | not)
          and ((((.factoryReleaseReason // "") != "")
                and ((.ownerAskedAt // "") == ""))
            or ((.factoryLabelRemovalPrPending == true)
                and (((((.factoryLabelRemovalPr // "") | tostring) as $p
                      | (($p | test("^[0-9]+$")) | not) or ($p == $num)))
                  or ((.factoryLabelRemovalPrs // []) | if type == "array" then any(.[]; (tostring) == $num) else false end))))
      ' "$CS" 2>/dev/null) || FACTORY_LABEL=false
      if [ "$FACTORY_LABEL" != true ]; then
        # A pending Linear ticket label removal wakes the sweep even when the pull request label check would skip
        # this needs-human pull request, as long as the same gates bin/remediate.sh applies allow the retry. The
        # PENDING_LABEL_REMOVAL block below then applies its own target, security and terminal-state gates, so this
        # is never permission to remove the pull request label or start a worker.
        PENDING_TICKET_ONLY=$(jq -r '
          . as $s
          | ((.factoryLabelRemovalTicketPending // false) == true)
            and (.onHold != true)
            and ((.ownerAskedAt // "") == "")
            and (((((.heldQuestions // []) | type) == "array") and (((.heldQuestions // []) | length) > 0) and ((.heldAnswer // "") == "")) | not)
        ' "$CS" 2>/dev/null) || PENDING_TICKET_ONLY=false
        OWNER_NOTIFY_PENDING=$(jq -r '
          . as $s
          | ((.stage // "") != "done" and (.stage // "") != "claimed" and (.stage // "") != "triage"
              and (.stage // "") != "architect" and (.stage // "") != "spec" and (.stage // "") != "dev"
              and (.stage // "") != "qa")
            and ((.ownerAskLabelPending // false) == true
              or (.ownerAskCommentPending // false) == true)
            and (.onHold != true)
            and ((.ownerAskedAt // "") == "")
            and (((($s.heldQuestions // []) | type) == "array"
                  and (($s.heldQuestions // []) | length) > 0
                  and (($s.heldAnswer // "") == "")) | not)
        ' "$CS" 2>/dev/null) || OWNER_NOTIFY_PENDING=false
        if [ "$OWNER_NOTIFY_PENDING" = true ]; then
          # bin/remediate.sh's finished-ticket report runs before it ever reaches the ask_owner retry, so a Done or
          # Canceled ticket must not wake every sweep for this notification either. An unreadable ticket state keeps
          # waking so the notification delivery is retried, and a security ticket is not Done or Canceled so it still
          # wakes below (remediate retries the notification regardless of a security label).
          ensure_ticket_labels "$KEY"
          if [ "$TICKET_LABELS_OK" != 1 ]; then
            wake "owner-notify $KEY"
            if [ "$COLLECT" = 1 ]; then i=$((i+1)); continue; fi
          fi
          case "$TICKET_STATE" in
            Done|Canceled) ;;
            *) wake "owner-notify $KEY"; if [ "$COLLECT" = 1 ]; then i=$((i+1)); continue; fi;;
          esac
        fi
        if [ "$PENDING_TICKET_ONLY" != true ]; then
          i=$((i+1)); continue
        fi
      fi
    fi
    if [ -n "$CS" ]; then
      # A claim still owing a factory label removal wakes the sweep whatever its stage, even on a green pull request,
      # so bin/remediate.sh retries the removal before its pipeline-owned stage gate. This matches exactly what
      # bin/remediate.sh retries: a pending ticket removal needs no owner ask and no hold, while a pending pull request
      # removal for this pull request is still retried after an owner ask; onHold and an unanswered owner question keep
      # precedence for both.
      PENDING_LABEL_REMOVAL=$(jq -r --arg num "$NUM" '
        . as $s
        | (.onHold != true)
          and (((($s.heldQuestions // []) | type) == "array"
                and (($s.heldQuestions // []) | length) > 0
                and (($s.heldAnswer // "") == "")) | not)
          and (((.factoryLabelRemovalTicketPending // false) == true
                and ((.ownerAskedAt // "") == ""))
            or ((.factoryLabelRemovalPrPending // false) == true
                and (((((.factoryLabelRemovalPr // "") | tostring) as $p
                      | (($p | test("^[0-9]+$")) | not) or ($p == $num)))
                  or ((.factoryLabelRemovalPrs // []) | if type == "array" then any(.[]; (tostring) == $num) else false end))))
      ' "$CS" 2>/dev/null) || PENDING_LABEL_REMOVAL=false
      if [ "$PENDING_LABEL_REMOVAL" = true ]; then
        # Match bin/remediate.sh: the removal target's own labels are checked first, then the Linear ticket labels.
        # A target security or owner hold, unreadable target labels, or a Linear security hold or unreadable orca
        # read means remediate only reports or skips and changes nothing, so stay quiet and skip this pull request.
        check_pending_pr_target "$KEY" "$CS" "$NUM"
        if [ "$TARGET_PR_HELD" = 1 ]; then i=$((i+1)); continue; fi
        ensure_ticket_labels "$KEY"
        if [ "$TICKET_LABELS_OK" != 1 ] || printf '%s\n' "$TICKET_LABELS" | grep -qx 'security'; then
          i=$((i+1)); continue
        fi
        # A Done or Canceled ticket is left for cleanup/finish by bin/remediate.sh, so a pending removal must not wake
        # every sweep.
        case "$TICKET_STATE" in
          Done|Canceled) i=$((i+1)); continue;;
        esac
        wake "pending-label-removal $NUM $REPO project=$FACTORY_PROJECT"
        if [ "$COLLECT" = 1 ]; then i=$((i+1)); continue; fi
      fi
      CSTAGE=$(jq -r '.stage // empty' "$CS" 2>"$ERRF") || err "cannot read claim state for $KEY: $(head -c 300 "$ERRF")"
      # A bot code review still inside its reply window, or past it with a fresh botWorkingAt after botSentAt (still
      # working, so the worker hard cap applies), is healthy work in flight (the same bot_wait_state guard as
      # recover.sh): remediate skips it and recover does not act on it, so its pull request blockers must not wake
      # the sweep. This reads claim state only, so it still holds when recover.sh --dry could not take the claim lock.
      BOT_ROUTE=$(jq -r '.reviewRoute // empty' "$CS" 2>"$ERRF") || err "cannot read claim state for $KEY: $(head -c 300 "$ERRF")"
      BOT_REPLY=$(jq -r '.botReplyAt // empty' "$CS" 2>"$ERRF") || err "cannot read claim state for $KEY: $(head -c 300 "$ERRF")"
      if [ "$CSTAGE" = "review" ] && [ "$BOT_ROUTE" = "bot" ] && [ -z "$BOT_REPLY" ]; then
        BOTTO=$(jq -r '(.stageRouting.botReplyTimeoutMinutes // 10) as $t | if ($t|type)=="number" and $t==($t|floor) and $t>=3 and $t<=30 then $t else 10 end' "$P" 2>"$ERRF") || err "cannot read botReplyTimeoutMinutes from policy: $(head -c 300 "$ERRF")"
        BOTCAP=$(jq -r '(.limits.workerHardCapMinutes // 180) as $h | if ($h|type)=="number" and $h==($h|floor) and $h>=1 then $h else 180 end' "$P" 2>"$ERRF") || err "cannot read workerHardCapMinutes from policy: $(head -c 300 "$ERRF")"
        BOTS=$(jq -r '.botSentAt // empty' "$CS" 2>"$ERRF") || err "cannot read claim state for $KEY: $(head -c 300 "$ERRF")"
        BOTW=$(jq -r '.botWorkingAt // empty' "$CS" 2>"$ERRF") || err "cannot read claim state for $KEY: $(head -c 300 "$ERRF")"
        BOTFRESH=0
        if [ -n "$BOTS" ]; then
          BOTEPOCH=$(printf '%s\n' "$BOTS" | jq -R -r 'fromdateiso8601' 2>"$ERRF") || err "cannot parse botSentAt for $KEY: $BOTS"
          case "$BOTEPOCH" in ''|*[!0-9]*) err "cannot parse botSentAt for $KEY: $BOTS";; esac
          BOTAGE=$(( ( $(date -u +%s) - BOTEPOCH ) / 60 ))
          if [ -n "$BOTW" ]; then
            BOTWEPOCH=$(printf '%s\n' "$BOTW" | jq -R -r 'fromdateiso8601' 2>/dev/null) || BOTWEPOCH=""
            case "$BOTWEPOCH" in ''|*[!0-9]*) ;; *) [ "$BOTWEPOCH" -ge "$BOTEPOCH" ] && BOTFRESH=1;; esac
          fi
        else
          BOTAGE=$BOTTO
        fi
        BOTLIMIT=$BOTTO
        [ "$BOTFRESH" = 1 ] && BOTLIMIT=$BOTCAP
        [ "$BOTLIMIT" -le "$BOTCAP" ] || BOTLIMIT=$BOTCAP
        if [ "$BOTAGE" -lt "$BOTLIMIT" ]; then i=$((i+1)); continue; fi
        # Past the reply window without a recorded botWorkingAt, recover.sh --dry reads the live chat: a working or
        # unreadable chat stays quiet until the worker hard limit, and a stopped, silent or past-hard-limit chat
        # makes recover.sh --dry print a WOULD fall back line instead, which already woke the sweep above. Its skip
        # line names the repository, so only a decision for this repository can silence this claim on the bot route.
        if grep -F "skip $KEY: bot review " "$RECOVER_DRY" 2>/dev/null | grep -qF " [repo=$REPO]"; then i=$((i+1)); continue; fi
      fi
      # A script-started worker waiting for its session handoff, or a fix worker still live, is work
      # the scripts already took care of. Skip its pull request blockers so no session starts for
      # them, and the sweep goes on to any later pull request that still needs a decision.
      IN_FLIGHT=0
      if jq -e '((.leadPending // "") != "") and ((.leadPending // "") == (.dispatchId // ""))' "$CS" >/dev/null 2>&1; then
        IN_FLIGHT=1
      else
        IN_DISPATCH=$(jq -r '.dispatchId // empty' "$CS" 2>/dev/null) || IN_DISPATCH=""
        IN_FIX=$(jq -r 'if (.stage // "") == "fix" or (.dispatchStage // "") == "fix" then "yes" else "" end' "$CS" 2>/dev/null) || IN_FIX=""
        if [ "$IN_FIX" = yes ] && [ -n "$IN_DISPATCH" ] && worker_chain_in_flight "$IN_DISPATCH"; then
          IN_FLIGHT=1
        fi
      fi
      if [ "$IN_FLIGHT" = 1 ]; then i=$((i+1)); continue; fi
    fi
    MERGEABLE=$(printf '%s\n' "$PR" | jq -r '.mergeable // empty') || err "cannot read mergeability of $REPO#$NUM"
    case "$MERGEABLE" in
      conflict)
        if [ -n "$CS" ] && factory_parked_held "$KEY" "$CS" "$NUM"; then i=$((i+1)); continue; fi
        wake "pr-conflict $NUM $REPO project=$FACTORY_PROJECT"
        if [ "$COLLECT" = 1 ]; then i=$((i+1)); continue; fi;;
      unknown)
        # A factory-parked needs-human pull request that is only behind or of unknown merge state has no blocker
        # bin/remediate.sh acts on, so keep checking its other blockers instead of waking every sweep.
        if [ "$PR_NEEDS_HUMAN" = 1 ]; then
          :
        else
          if [ -n "$CS" ] && factory_parked_held "$KEY" "$CS" "$NUM"; then i=$((i+1)); continue; fi
          wake "pr-mergeable-unknown $NUM $REPO project=$FACTORY_PROJECT"
          if [ "$COLLECT" = 1 ]; then i=$((i+1)); continue; fi
        fi;;
      # A pull request that is only behind its base is not a blocker on its own: keep checking other blockers and
      # stay quiet when it is otherwise healthy (DEV-593).
    esac
    CHECKS=$(cr_checks "$REPO" "$NUM" 2>"$ERRF"); RC=$?
    FAIL=false
    # GitLab's FG_CHECKS_FATAL (3) is a permanent, actionable CI failure (a pipeline that ended with no jobs, or
    # CI switched off), not a transient read error: wake the sweep so remediation can run instead of exiting 2.
    if [ "$FORGE" = gitlab ] && [ $RC -eq "${FG_CHECKS_FATAL:-3}" ]; then
      if [ "$PR_NEEDS_HUMAN" != 1 ]; then
        if [ -n "$CS" ] && factory_parked_held "$KEY" "$CS" "$NUM"; then i=$((i+1)); continue; fi
        wake "pr-checks-fatal $NUM $REPO project=$FACTORY_PROJECT"
        if [ "$COLLECT" = 1 ]; then i=$((i+1)); continue; fi
      fi
    else
      [ $RC -eq 0 ] || { MSG=$(head -c 300 "$ERRF" | tr '\n' ' '); err "cr_checks failed for $REPO#$NUM (exit $RC): $MSG"; }
      printf '%s\n' "$CHECKS" | jq -e 'type=="array"' >/dev/null 2>"$ERRF" || err "cannot parse checks for $REPO#$NUM: $(head -c 300 "$ERRF")"
      [ -n "$CHECKS_RE" ] && [[ "$REQUIRED_COUNT" =~ ^[1-9][0-9]*$ ]] || err "missing or invalid repository CI configuration for $REPO"
      # Judged through checks_by_name (bin/checks.sh), the same per-name, newest-run-wins, CHECKS_RE-filtered rule
      # bin/remediate.sh now judges stage fix through, instead of a raw any-row tally: a raw tally counted every row
      # regardless of CHECKS_RE and an older failed run next to a newer passing one on the same name as two separate
      # rows, so it could wake the sweep for a check that already recovered on a rerun, or one that is not required
      # at all, while bin/remediate.sh itself would find no fixable blocker.
      # Only "fail" wakes the sweep, matching bin/remediate.sh's own read: "other" also covers SKIPPED, NEUTRAL,
      # ACTION_REQUIRED and STALE on GitHub and a manual or skipped job on GitLab, none of them something a fix
      # worker can repair, so "other" alone must not wake the sweep for nothing.
      CHECKS_LINES=$(printf '%s\n' "$CHECKS" | checks_by_name) || err "cannot judge checks for $REPO#$NUM"
      if printf '%s\n' "$CHECKS_LINES" | grep -qE $'^fail\t'; then FAIL=true; fi
    fi
    if [ "$FAIL" = true ]; then
      # Failing CI is not a blocker bin/remediate.sh acts on at every stage but fix, so a factory-parked needs-human
      # pull request keeps checking its other blockers instead of waking on CI alone.
      if [ "$PR_NEEDS_HUMAN" != 1 ]; then
        if [ -n "$CS" ] && factory_parked_held "$KEY" "$CS" "$NUM"; then i=$((i+1)); continue; fi
        wake "pr-ci-fail $NUM $REPO project=$FACTORY_PROJECT"
        if [ "$COLLECT" = 1 ]; then i=$((i+1)); continue; fi
      fi
    fi
    THREADS=$(cr_unresolved_threads "$REPO" "$NUM" 2>"$ERRF"); RC=$?
    [ $RC -eq 0 ] || { MSG=$(head -c 300 "$ERRF" | tr '\n' ' '); err "cr_unresolved_threads failed for $REPO#$NUM (exit $RC): $MSG"; }
    THREADS=$(printf '%s\n' "$THREADS" | tr -d '[:space:]')
    case "$THREADS" in ''|*[!0-9]*) err "cannot parse unresolved thread count for $REPO#$NUM: $THREADS";; esac
    if [ "$THREADS" -gt 0 ]; then
      if [ -n "$CS" ] && factory_parked_held "$KEY" "$CS" "$NUM"; then i=$((i+1)); continue; fi
      wake "pr-threads $NUM $REPO project=$FACTORY_PROJECT"
      if [ "$COLLECT" = 1 ]; then i=$((i+1)); continue; fi
    fi
    # A fixable change-requested review (from anyone other than the factory account) must wake the sweep even when
    # checks pass, there are no unresolved threads and the awaiting-merge-approval label suppresses the old-head wake.
    if [ -n "$CS" ]; then
      case "$CSTAGE" in
        done|claimed|triage|architect|spec|dev|qa) ;;
        *)
          # onHold and an unanswered owner question mean the ticket is already parked: check them first so a
          # parked ticket does not wake forever on a stale-review marker alone. A claim left with the owner stays
          # quiet on stale markers, unless the owner removed needs-human from the Linear ticket (a hand-back), which
          # wakes the sweep so remediate.sh can resume it. A pending owner notification (the needs-human label or
          # comment from remediate.sh still not delivered) is not yet "with the owner" and must still wake the
          # sweep so it can be retried.
          if [ "$(jq -r '.onHold // false' "$CS" 2>"$ERRF")" != true ] \
            && [ "$(jq -r '(. as $s | (($s.heldQuestions // []) | type) == "array" and (($s.heldQuestions // []) | length) > 0 and (($s.heldAnswer // "") == ""))' "$CS" 2>"$ERRF")" != true ]; then
            ASK_AT=$(jq -r '.ownerAskedAt // empty' "$CS" 2>"$ERRF") || err "cannot read claim state for $KEY: $(head -c 300 "$ERRF")"
            ASK_LP=$(jq -r '.ownerAskLabelPending // false' "$CS" 2>"$ERRF") || err "cannot read claim state for $KEY: $(head -c 300 "$ERRF")"
            ASK_CP=$(jq -r '.ownerAskCommentPending // false' "$CS" 2>"$ERRF") || err "cannot read claim state for $KEY: $(head -c 300 "$ERRF")"
            if [ -n "$ASK_AT" ] || { [ "$ASK_LP" = false ] && [ "$ASK_CP" = true ]; }; then
              ensure_ticket_labels "$KEY"
              # Only a readable labels array with needs-human gone is a hand-back; held stays with the owner, and
              # unreadable, missing or non-array labels fall through to the remaining checks. bin/remediate.sh's
              # handback_check never resumes a Done or Canceled ticket even once needs-human is gone, so that state
              # must not wake the sweep either.
              if [ "$TICKET_LABELS_OK" = 1 ] && ! printf '%s\n' "$TICKET_LABELS" | grep -qx 'needs-human'; then
                case "$TICKET_STATE" in
                  Done|Canceled) ;;
                  *) wake "handback $KEY"; if [ "$COLLECT" = 1 ]; then i=$((i+1)); continue; fi;;
                esac
              fi
            fi
            if [ -z "$ASK_AT" ]; then
              if [ "$ASK_LP" = true ] || [ "$ASK_CP" = true ]; then
                # Same finished-ticket gate as the needs-human OWNER_NOTIFY_PENDING check: bin/remediate.sh's report
                # runs before the ask_owner retry, so a Done or Canceled ticket stays quiet while an unreadable
                # state keeps waking so the notification is retried.
                ensure_ticket_labels "$KEY"
                if [ "$TICKET_LABELS_OK" != 1 ]; then
                  wake "owner-notify $KEY"
                  if [ "$COLLECT" = 1 ]; then i=$((i+1)); continue; fi
                fi
                case "$TICKET_STATE" in
                  Done|Canceled) ;;
                  *) wake "owner-notify $KEY"; if [ "$COLLECT" = 1 ]; then i=$((i+1)); continue; fi;;
                esac
              fi
              if [ "$(jq -r '.staleReviewPending // false' "$CS" 2>"$ERRF")" = true ]; then
                # Same factory_parked_held gate as the changes-requested-review check just below: a Done or Canceled
                # ticket means bin/remediate.sh only reports "ticket is Done" and leaves the stale marker alone.
                if [ -z "$CS" ] || ! factory_parked_held "$KEY" "$CS" "$NUM"; then
                  wake "stale-review $KEY"
                  if [ "$COLLECT" = 1 ]; then i=$((i+1)); continue; fi
                fi
              fi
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
                    if [ "$CR_UNHANDLED" = 1 ]; then
                      if [ -z "$CS" ] || ! factory_parked_held "$KEY" "$CS" "$NUM"; then
                        wake "changes-requested $KEY"
                        if [ "$COLLECT" = 1 ]; then i=$((i+1)); continue; fi
                      fi
                    fi
                  fi
                fi
              fi
              # Checks passed (handled above) and no thread, conflict, changes-requested or stale-review
              # blocker was found: at stage fix the fix already finished and nobody moved the claim on
              # (bin/remediate.sh continues the merge queue or starts a review), so wake every time.
              if [ "$CSTAGE" = fix ]; then
                wake "fix-finished $KEY"
                if [ "$COLLECT" = 1 ]; then i=$((i+1)); continue; fi
              fi
            fi
          fi;;
      esac
    fi
    PUSHED=$(cr_head_pushed "$REPO" "$NUM" 2>"$ERRF"); RC=$?
    if [ $RC -ne 0 ]; then
      # GitHub's cr_head_pushed returns 1 when the activity feed has no entry for this head, which is not an API
      # error: wake conservatively instead of failing the precheck, while a real read failure still exits 2.
      if grep -q 'no push activity found for head' "$ERRF"; then
        wake "head-unknown $KEY"
        if [ "$COLLECT" = 1 ]; then i=$((i+1)); continue; fi
      fi
      MSG=$(head -c 300 "$ERRF" | tr '\n' ' '); err "cr_head_pushed failed for $REPO#$NUM (exit $RC): $MSG"
    fi
    PUSHED=$(printf '%s\n' "$PUSHED" | head -n1 | tr -d '\r')
    if [ -n "$PUSHED" ]; then
      P_EPOCH=$(printf '%s\n' "$PUSHED" | jq -R -r 'fromdateiso8601' 2>"$ERRF") || err "cannot parse head push time for $REPO#$NUM: $PUSHED"
      case "$P_EPOCH" in ''|*[!0-9]*) err "cannot parse head push time for $REPO#$NUM: $PUSHED";; esac
      NOW=$(date -u +%s)
      # A factory-parked needs-human pull request with no fixable blocker must not wake on an old head alone:
      # remediate has nothing to do for it, so it would wake every sweep. A real blocker already exited above.
      if [ $((NOW - P_EPOCH)) -gt 7200 ] && ! printf '%s\n' "$LABELS" | grep -qxF "$AWAITING" && [ "$PR_NEEDS_HUMAN" != 1 ]; then
        if [ -n "$CS" ] && factory_parked_held "$KEY" "$CS" "$NUM"; then i=$((i+1)); continue; fi
        wake "old-head $KEY"
        if [ "$COLLECT" = 1 ]; then i=$((i+1)); continue; fi
      fi
    fi
    i=$((i+1))
  done
done < <(printf '%s\n' "$NAMES")
WAKE_REASON=""
if [ "$FOUND" = 1 ] && [ -x "$SF/bin/cleanup.sh" ]; then
  "$SF/bin/cleanup.sh" --pending >/dev/null 2>"$ERRF"; RC=$?
  case $RC in
    0) FOUND=0; WAKE_REASON="cleanup pending";;
    1) ;;
    *) MSG=$(head -c 300 "$ERRF" | tr '\n' ' '); err "cleanup.sh --pending failed (exit $RC): $MSG";;
  esac
fi
if [ "$FOUND" = 1 ] && [ -x "$SF/bin/score-failures.sh" ]; then
  "$SF/bin/score-failures.sh" --pending >/dev/null 2>"$ERRF"; RC=$?
  case $RC in
    0) FOUND=0; WAKE_REASON="score-failures pending";;
    1) ;;
    *) MSG=$(head -c 300 "$ERRF" | tr '\n' ' '); err "score-failures.sh --pending failed (exit $RC): $MSG";;
  esac
fi
if [ "$FOUND" = 0 ]; then wake "$WAKE_REASON"; fi
if [ "$WAKE_COUNT" -gt 0 ]; then exit 0; fi
exit 1
