#!/bin/bash
# remediate.sh [--dry]   Deterministic pull request remediation. Walks the open factory/<KEY> pull requests of the
# current project and, for each one whose only blocker is fixable (an unresolved review thread, a conflict with the
# base branch, a changes-requested review from someone other than the factory account, or a stale factory review or
# owner approval after a head change) and that has no live worker and no pr-<N> lock, starts one pr-maintenance fix
# worker under the pr-<N> lock. The start counts one round against limits.maxRemediationAttempts for a real problem,
# or against limits.maxClashRounds when the base branch conflict is the only blocker and the round is clash-only: not
# when the claim's review record has an open blocking finding for this pull request while its latest recorded round is
# not APPROVED, or is malformed, and not when the required checks fail without proof of a base-only update. Blocker detection is
# read-only (clear-approval.sh --dry); the real review/approval clear runs only after the round cap and pr-<N> lock are
# settled, and a clear persists staleReviewPending so a later sweep (for example after approvals.sh already ran the
# clear) still sees the stale blocker; it is cleared only once the PR head moves past the head and PR recorded at
# fix start, so an unfinished fix is retried under the attempts cap and then raised to the owner. A claim whose Linear
# ticket is Done or Canceled is left for cleanup/finish with no worker, label or status change, and an unreadable
# ticket state fails closed with a skipped, logged reason. A handled changes-requested review identity is remembered
# so waiting for a reviewer does not spend another round. A claim whose attempts are used up, that is parked on an
# owner decision or an unanswered owner question, or whose ticket or pull request carries an owner-only hold label, is
# left with the owner instead (one Linear comment and label, never a second one; a failed notification stays pending
# and retries on the next sweep). A needs-human label added by a factory release (watchdog.sh, recover.sh or approvals.sh) is recognized by the
# factoryReleaseReason marker recorded on the claim at release time, so fixable work the factory parked itself restarts
# when attempts remain; that factory-added label is removed when the fix worker starts. A failed ticket or pull request
# label removal is recorded on the claim (factoryLabelRemovalTicketPending, factoryLabelRemovalPrPending,
# factoryLabelRemovalPr and, when two pull requests on one branch owe a removal, factoryLabelRemovalPrs) and retried on
# a later sweep; the retry validates the Linear labels with linear_issue_labels and skips when they cannot be read,
# each pending record proves only its own label is factory-added so it is never read as an owner hold, a pull request
# pending record names the pull request or the set of pull requests it is for, a failed removal on one pull request
# keeps every pending record including its own so neither record is lost, and a successful removal drops only that
# pull request from the pending set and moves the primary to the next pending one; a
# pending ticket removal is skipped and cleared once an owner ask starts so the escalation ticket label is never
# removed while a pending pull request removal is kept and retried after an owner ask because ask_owner never owns the
# pull request label; both pending retries are skipped under an owner hold or an unanswered owner question so a label
# the owner added for that hold is never removed. security, an owner hold after the marker, or needs-human without the
# marker or its own pending removal all stay owner-only. --dry writes nothing, including no pending record and no label
# retry. A ticket handed back by the owner removing needs-human from its Linear ticket resumes in the same sweep with
# its owner ask fields cleared and attempts reset; a released claim is marked stage fix under the claim lock and
# capacity reservation before the lock is released so a second sweep cannot take the same implementation slot; a busy
# or clear-failure start restores the released stage and the factory release reason under the claim lock so a later
# sweep can retry, while an unknown start result keeps the claim at stage fix with any recorded dispatch so it still
# counts as a used slot.
# Exit codes: 0 for every reported, started, asked or skipped item. 2 only when the script itself cannot run.
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/diff-checks.sh" || exit 2
. "$(dirname "$0")/approval-diff.sh" || exit 2
DRY=0; [ "$1" = "--dry" ] && DRY=1
# Remove the temporary files approval-diff.sh writes for every exit path. remediate.sh registers no other EXIT trap.
cleanup_tmp() { rm -f "$GH_TRY_FILE" "$TMP/ghtry-$$.err" "$TMP/cmp-old-$$.diff" "$TMP/cmp-new-$$.diff" "$TMP/cmp-base-$$.txt" "$TMP/cmp-base-$$.diff"; }
trap cleanup_tmp EXIT
FIX_MODEL=$(policy '.models["pr-maintenance"][0]')
CLAIM_STATE=$(policy '.linear.claimState // "In Progress"')
LOCK_HELD=0
CAP_LOCK_HELD=0
CAP_OWNER=""
CAP_ACTIVE=""
CAP_MAX=""
PENDING_ATTEMPTS=0
PENDING_CLASH=0
K=""
release_capacity() { # release the global capacity reservation held for the current claim, once
  [ "$CAP_LOCK_HELD" = 1 ] || return 0
  "$SF/bin/lock.sh" release capacity "$CAP_OWNER" || true
  CAP_LOCK_HELD=0
}
unlock_claim() { # release the per-ticket lock and any capacity reservation held for the current claim, once
  release_capacity
  [ "$LOCK_HELD" = 1 ] || return 0
  "$SF/bin/claimctl.sh" unlock "$K"
  LOCK_HELD=0
}
lock_claim() { # KEY [TRYS]: acquire the per-ticket claim lock with short retries, sets CLAIM_LOCKED
  local k=$1 trys=${2:-3} _try
  CLAIM_LOCKED=0
  for ((_try=1; _try<=trys; _try++)); do
    if "$SF/bin/claimctl.sh" lock "$k"; then CLAIM_LOCKED=1; return 0; fi
    [ "$_try" = "$trys" ] || sleep 0.2 2>/dev/null || sleep 1
  done
  return 1
}
restore_released_claim() { # KEY RELEASE_REASON LEFT_DISPATCH: restore a released claim after a failed start
  local k=$1 reason=$2 left_dispatch=${3:-} f cur_stage cur_dispatch
  f="$(claim_dir "$k")/state.json"
  if ! lock_claim "$k"; then
    echo "warning: could not lock $k to restore the released stage"
    log "$k" remediate "could not restore the released stage after a failed fix start: claim lock busy"
    return 1
  fi
  cur_stage=$(jq -r '.stage // empty' "$f" 2>/dev/null) || cur_stage=""
  cur_dispatch=$(jq -r '.dispatchId // empty' "$f" 2>/dev/null) || cur_dispatch=""
  if [ "$cur_stage" != fix ] || [ "$cur_dispatch" != "$left_dispatch" ]; then
    echo "warning: $k changed while restoring the released stage (stage ${cur_stage:-none}, dispatch ${cur_dispatch:-none}); leaving it unchanged"
    log "$k" remediate "claim changed while restoring the released stage (stage ${cur_stage:-none}, dispatch ${cur_dispatch:-none}); leaving it unchanged"
    "$SF/bin/claimctl.sh" unlock "$k"
    return 1
  fi
  if "$SF/bin/claimctl.sh" release "$k" released "$reason"; then
    retry orca linear status set "$k" --to "$RESET_STATE" >/dev/null 2>&1
  else
    echo "warning: could not restore $k to the released stage after a failed fix start"
    log "$k" remediate "could not restore the released stage after a failed fix start"
    "$SF/bin/claimctl.sh" unlock "$k"
    return 1
  fi
  "$SF/bin/claimctl.sh" unlock "$k"
}
read_capacity() { # sets CAP_ACTIVE and CAP_MAX; exits 1 when global counts or the limit cannot be read
  local out
  CAP_ACTIVE=""; CAP_MAX=""
  CAP_MAX=$(jq -r '.limits.maxConcurrentImplementations // 5' "$POL" 2>/dev/null) || return 1
  [[ "$CAP_MAX" =~ ^[0-9]+$ ]] || return 1
  out=$(FACTORY_PROJECT='' "$SF/bin/claimctl.sh" active --summary 2>/dev/null) || return 1
  CAP_ACTIVE=$(printf '%s\n' "$out" | awk -F'[ ,]+' '/^[0-9]+ active, [0-9]+ held$/{print $1; exit}')
  [[ "$CAP_ACTIVE" =~ ^[0-9]+$ ]]
}
write_pending_update() { # KEY JSON: journal a post-start claim update without holding the claim lock
  local k=$1 json=$2 dir tmp target
  dir="$(claim_dir "$k")/pending-updates"
  mkdir -p "$dir" || return 1
  tmp=$(mktemp "$dir/.tmp.XXXXXX") || return 1
  if ! printf '%s\n' "$json" > "$tmp"; then rm -f "$tmp"; return 1; fi
  target="$dir/update-$(basename "$tmp").json"
  if ! mv "$tmp" "$target"; then rm -f "$tmp"; return 1; fi
}
set_label_removal_record() { # KEY FIELD VALUE [PR_OR_NULL] [PRS_JSON_OR_NULL]: record a pending factory label removal, journaling if the claim lock is busy
  local k=$1 field=$2 value=$3 pr=${4-} prs=${5-} locked=0 update rc=0
  for _try in 1 2 3; do
    if "$SF/bin/claimctl.sh" lock "$k"; then locked=1; break; fi
    [ "$_try" = 3 ] || sleep 0.2
  done
  if [ "$locked" = 1 ]; then
    "$SF/bin/claimctl.sh" set-field "$k" "$field" "$value" || rc=1
    if [ -n "$pr" ]; then "$SF/bin/claimctl.sh" set-field "$k" factoryLabelRemovalPr "$pr" || rc=1; fi
    if [ -n "$prs" ]; then "$SF/bin/claimctl.sh" set-json "$k" factoryLabelRemovalPrs "$prs" || rc=1; fi
    "$SF/bin/claimctl.sh" unlock "$k"
    return $rc
  fi
  update=$(jq -nc --arg f "$field" --argjson v "$value" --arg pr "$pr" --arg prs "$prs" '
    {set:{($f):$v}}
    | if $pr != "" then .set.factoryLabelRemovalPr=($pr | if . == "null" then null else tonumber end) else . end
    | if $prs != "" then .set.factoryLabelRemovalPrs=($prs | if . == "null" then null else fromjson end) else . end')
  # If the claim lock stays busy the union is journaled from the state the caller read; like the scalar fields this
  # is last-write-wins when another process journals a pull request removal record at the same moment.
  write_pending_update "$k" "$update"
}
pending_pr_targets() { # STATE_FILE CURRENT_PR: pending pull request targets in retry order, falling back to CURRENT_PR
  local f=$1 cur=$2 targets
  targets=$(jq -r '
    . as $s
    | (($s.factoryLabelRemovalPr // "") | tostring) as $primary
    | (if ($primary | test("^[0-9]+$")) then $primary else null end) as $p
    | ([($s.factoryLabelRemovalPrs // [])
        | if type == "array" then .[] else empty end
        | tostring | select(test("^[0-9]+$")) | tonumber] | unique | sort) as $arr
    | ((if $p != null then [$p | tonumber] else [] end)
       + ($arr | map(select($p == null or (tostring) != $p))))
    | .[] | tostring
  ' "$f" 2>/dev/null) || targets=""
  if [ -n "$targets" ]; then printf '%s\n' "$targets"; else printf '%s\n' "$cur"; fi
}
write_pending_pr_removal_set() { # KEY NEWLINE_TARGETS: rewrite the pending pull request removal set under the held claim lock
  local k=$1 remaining=$2 n first rc=0 arr
  local -a nums
  nums=()
  while IFS= read -r n; do
    [ -n "$n" ] || continue
    [[ "$n" =~ ^[0-9]+$ ]] || continue
    nums+=("$n")
  done <<< "$remaining"
  if [ "${#nums[@]}" = 0 ]; then
    "$SF/bin/claimctl.sh" set-field "$k" factoryLabelRemovalPrPending false || rc=1
    "$SF/bin/claimctl.sh" set-field "$k" factoryLabelRemovalPr null || rc=1
    "$SF/bin/claimctl.sh" set-json "$k" factoryLabelRemovalPrs null || rc=1
    return $rc
  fi
  first=${nums[0]}
  "$SF/bin/claimctl.sh" set-field "$k" factoryLabelRemovalPrPending true || rc=1
  "$SF/bin/claimctl.sh" set-field "$k" factoryLabelRemovalPr "$first" || rc=1
  # Keep the array whenever more than one pull request remains or the record already carried an array, so a set that
  # shrinks to one member still records that member until its own removal succeeds.
  if [ "${#nums[@]}" -gt 1 ] || jq -e '(.factoryLabelRemovalPrs // null) | type == "array"' "$(claim_dir "$k")/state.json" >/dev/null 2>&1; then
    arr=$(printf '%s\n' "${nums[@]}" | jq -sc 'map(tonumber)')
    "$SF/bin/claimctl.sh" set-json "$k" factoryLabelRemovalPrs "$arr" || rc=1
  fi
  return $rc
}
record_pending_pr_removal_set() { # KEY NEWLINE_TARGETS: rewrite the pending pull request removal set, locking or journaling
  local k=$1 remaining=$2 n first prs="" rc=0
  local -a nums
  nums=()
  while IFS= read -r n; do
    [ -n "$n" ] || continue
    [[ "$n" =~ ^[0-9]+$ ]] || continue
    nums+=("$n")
  done <<< "$remaining"
  if [ "${#nums[@]}" = 0 ]; then
    set_label_removal_record "$k" factoryLabelRemovalPrPending false null null
    return $?
  fi
  first=${nums[0]}
  # Keep the array whenever more than one pull request remains or the record already carried an array, so a set that
  # shrinks to one member still records that member until its own removal succeeds.
  if [ "${#nums[@]}" -gt 1 ] || jq -e '(.factoryLabelRemovalPrs // null) | type == "array"' "$(claim_dir "$k")/state.json" >/dev/null 2>&1; then
    prs=$(printf '%s\n' "${nums[@]}" | jq -sc 'map(tonumber)')
  fi
  if [ -n "$prs" ]; then
    set_label_removal_record "$k" factoryLabelRemovalPrPending true "$first" "$prs" || rc=1
  else
    set_label_removal_record "$k" factoryLabelRemovalPrPending true "$first" || rc=1
  fi
  return $rc
}
stale_record_complete() { # KEY PR: factory review approved for the current head and current owner approval accepted
  local k=$1 pr=$2 f head aw pending_pr ok=0
  f="$(claim_dir "$k")/state.json"
  head=$(retry cr_view "$REPO_GH" "$pr" headSha 2>/dev/null | jq -r '.headSha // empty' 2>/dev/null)
  aw=$(jq -r '.awaitingDiffSha // empty' "$f" 2>/dev/null)
  pending_pr=$(jq -r '.pendingStaleReviewPr // empty' "$f" 2>/dev/null)
  if [ -n "$head" ] && [ -n "$aw" ] && { [ -z "$pending_pr" ] || [ "$pending_pr" = "$pr" ]; }; then
    # shellcheck disable=SC2034 # read by review_marker_state in approval-diff.sh
    R="$REPO_GH"
    PR="$pr"
    # shellcheck disable=SC2034 # read by review_marker_state in approval-diff.sh
    CUR_HEAD="$head"
    # shellcheck disable=SC2034 # read by review_marker_state in approval-diff.sh
    DIFF_SHA=""
    REVIEW_STATE=""
    review_marker_state 1 >/dev/null 2>&1
    if [ "$REVIEW_STATE" = same ] && "$SF/bin/approval.sh" "$k" "$pr" >/dev/null 2>&1; then ok=1; fi
  fi
  rm -f "$GH_TRY_FILE" "$TMP/ghtry-$$.err" "$TMP/cmp-old-$$.diff" "$TMP/cmp-new-$$.diff" "$TMP/cmp-base-$$.txt" "$TMP/cmp-base-$$.diff"
  [ "$ok" = 1 ]
}
reconcile_pending_updates() { # KEY: under the held claim lock, compute pending attempts in dry mode or fold them
  local k=$1 dir
  dir="$(claim_dir "$k")/pending-updates"
  if [ "$DRY" = 1 ]; then
    [ -d "$dir" ] || return 0
    local -a files=("$dir"/*.json)
    [ -e "${files[0]}" ] || return 0
    PENDING_ATTEMPTS=$(jq -s 'map(.attemptsDelta // 0) | add // 0' "${files[@]}" 2>/dev/null) || PENDING_ATTEMPTS=0
    PENDING_CLASH=$(jq -s 'map(.clashRoundsDelta // 0) | add // 0' "${files[@]}" 2>/dev/null) || PENDING_CLASH=0
    return 0
  fi
  fold_pending_updates "$dir" "$F"
}
# ask_owner KEY PR BLOCKER LIMIT_KEY USED MAX
# Record the escalation as complete only after both Linear notifications succeed. Each write keeps its own pending
# flag, so a temporary Linear outage retries the unfinished part on the next sweep without a duplicate label or comment.
# The blocker text is persisted (ownerAskBlocker) and the limit key (ownerAskLimitKey) so a later sweep that only needs
# to retry a pending notification names the same limit without redoing blocker detection.
ask_owner() {
  local k=$1 pr=$2 blocker=$3 limit_key=$4 used=$5 max=$6 url lp cp label limit_desc
  if [ "$limit_key" = limits.maxClashRounds ]; then label="base branch repair rounds"; else label="fix rounds"; fi
  limit_desc="$limit_key ($used of $max $label used)"
  if [ "$DRY" = 1 ]; then echo "WOULD ask the owner for $k: $limit_desc, blocker: $blocker"; return 0; fi
  # Once the ticket is handed to the owner the Linear needs-human label belongs to the owner ask, not to an earlier
  # factory removal that still owed a retry: clear only the ticket pending removal record so no later sweep removes
  # that escalation label. ask_owner never adds the pull request label, so keep any pending pull request removal.
  if [ "$(jq -r '.factoryLabelRemovalTicketPending // false' "$F")" = true ]; then
    "$SF/bin/claimctl.sh" set-field "$k" factoryLabelRemovalTicketPending false
    log "$k" remediate "cleared pending ticket factory label removal for $k; the owner ask keeps the ticket needs-human label"
  fi
  "$SF/bin/claimctl.sh" set-field "$k" ownerAskBlocker "$blocker"
  "$SF/bin/claimctl.sh" set-field "$k" ownerAskLimitKey "$limit_key"
  url=$(change_request_url "$pr")
  lp=$(jq -r 'if has("ownerAskLabelPending") then (.ownerAskLabelPending|tostring) else "true" end' "$F")
  cp=$(jq -r 'if has("ownerAskCommentPending") then (.ownerAskCommentPending|tostring) else "true" end' "$F")
  if [ "$lp" = true ]; then
    if retry orca linear label add "$k" --label needs-human >/dev/null 2>&1; then
      "$SF/bin/claimctl.sh" set-field "$k" ownerAskLabelPending false
      lp=false
    else
      "$SF/bin/claimctl.sh" set-field "$k" ownerAskLabelPending true
    fi
  fi
  if [ "$cp" = true ]; then
    if retry orca linear comment add "$k" --body "Factory remediation: pull request $url is blocked by $blocker and $limit_desc. A person needs to look at this. Authored by AI" >/dev/null 2>&1; then
      "$SF/bin/claimctl.sh" set-field "$k" ownerAskCommentPending false
      cp=false
    else
      "$SF/bin/claimctl.sh" set-field "$k" ownerAskCommentPending true
    fi
  fi
  if [ "$lp" = false ] && [ "$cp" = false ]; then
    "$SF/bin/claimctl.sh" set-field "$k" ownerAskedAt "$(date -u +%FT%TZ)"
    log "$k" remediate "left with the owner: $limit_desc, blocker: $blocker"
    echo "asked the owner for $k: PR $pr blocker $blocker ($limit_desc)"
  else
    log "$k" remediate "failed to notify the owner about PR $pr (blocker: $blocker); will retry next sweep"
    echo "could not ask the owner for $k: notification delivery failed, will retry next sweep"
  fi
}
LIST_ERR=$(mktemp "${TMPDIR:-/tmp}/remediate-list.XXXXXX")
LIST_RC=0
if [ "$FORGE" = gitlab ]; then
  # forge_gitlab_list treats --limit as a single-page cap, not a total count: omit it so every page of open
  # merge requests is read, the same split prechecks/precheck-health.sh uses.
  RAW=$(retry cr_list "$REPO_GH" number,headBranch,labels,mergeable,title,headSha --state open 2>"$LIST_ERR") || LIST_RC=$?
else
  RAW=$(retry cr_list "$REPO_GH" number,headBranch,labels,mergeable,title,headSha --state open --limit 100 2>"$LIST_ERR") || LIST_RC=$?
fi
LIST_ERR_TEXT=$(cat "$LIST_ERR" 2>/dev/null)
rm -f "$LIST_ERR"
if [ "$LIST_RC" -ne 0 ]; then
  REASON="could not list open pull requests for $REPO_GH: $(printf '%s' "$LIST_ERR_TEXT" | head -c 300 | tr '\n' ' ')"
  echo "skip: $REASON"; log "" remediate "$REASON"
  exit 0
fi
if ! printf '%s' "$RAW" | jq -e 'type=="array"' >/dev/null 2>&1; then
  REASON="pull request list for $REPO_GH is not an array: $(printf '%s' "$RAW" | head -c 200 | tr '\n' ' ')"
  echo "skip: $REASON"; log "" remediate "$REASON"
  exit 0
fi
COUNT=$(printf '%s' "$RAW" | jq 'length')
if [ "$FORGE" != gitlab ] && [ "$COUNT" -ge 100 ]; then
  echo "note: the pull request list for $REPO_GH reached the 100 cap, it may be incomplete"
  log "" remediate "pull request list for $REPO_GH reached the 100 cap, may be incomplete"
fi
STARTED=""
PR_LABELS_REMOVED=""
i=0
while [ "$i" -lt "$COUNT" ]; do
  ROW=$(printf '%s' "$RAW" | jq -c --argjson i "$i" '.[$i]')
  i=$((i+1))
  ROW_HEAD=$(printf '%s' "$ROW" | jq -r 'if (.headSha | type) == "string" then .headSha else "" end' 2>/dev/null) || ROW_HEAD=""
  BR=$(printf '%s' "$ROW" | jq -r '.headBranch // empty')
  case "$BR" in factory/*) ;; *) continue;; esac
  K=${BR#factory/}
  [[ "$K" =~ ^[A-Za-z0-9]+-[0-9]+$ ]] || continue
  PR=$(printf '%s' "$ROW" | jq -r '.number // empty')
  [[ "$PR" =~ ^[0-9]+$ ]] || continue
  LABELS=$(printf '%s' "$ROW" | jq -r '(.labels // [])[]' 2>/dev/null)
  PR_NEEDS_HUMAN=0
  if printf '%s\n' "$LABELS" | grep -qx 'needs-human'; then PR_NEEDS_HUMAN=1; fi
  if printf '%s\n' "$LABELS" | grep -qx 'security'; then
    echo "report $K PR $PR: labeled needs-human or security"
    continue
  fi
  case " $STARTED " in *" $PR "*) echo "report $K PR $PR: already started in this run"; continue;; esac
  F="$(claim_dir "$K")/state.json"
  if [ ! -f "$F" ]; then
    echo "report $K PR $PR: no claim directory, the normal pipeline does not own this pull request"
    continue
  fi
  "$SF/bin/claimctl.sh" lock "$K"; rc=$?
  if [ $rc -ne 0 ]; then
    [ $rc -eq 1 ] && echo "skip $K PR $PR: claim busy (lock held)"
    continue
  fi
  LOCK_HELD=1
  PENDING_ATTEMPTS=0
  PENDING_CLASH=0
  if ! reconcile_pending_updates "$K"; then
    echo "skip $K PR $PR: could not reconcile pending fix updates"
    log "$K" remediate "could not reconcile pending fix updates for PR $PR, skipping"
    unlock_claim; continue
  fi
  # Retry a factory label removal left pending by an earlier failed sweep before the pipeline stage gate, so a fix
  # worker that moved the claim into a pipeline stage cannot hide the retry. The retry changes only the label record
  # and makes no other claim change; --dry performs no retry and writes nothing.
  TICKET_LABEL_RETRIED=0
  PR_LABEL_RETRIED_PR=""
  TICKET_LABEL_REMOVED=0
  PENDING_TICKET_LABEL=$(jq -r '.factoryLabelRemovalTicketPending // false' "$F")
  PENDING_PR_LABEL=$(jq -r '.factoryLabelRemovalPrPending // false' "$F")
  PENDING_PR_MATCH=0
  PENDING_PR_TARGETS=""
  if [ "$PENDING_PR_LABEL" = true ]; then
    PENDING_PR_TARGETS=$(pending_pr_targets "$F" "$PR")
    if printf '%s\n' "$PENDING_PR_TARGETS" | grep -qx -- "$PR"; then PENDING_PR_MATCH=1; fi
  fi
  OWNER_HELD=0
  if [ "$(jq -r '.onHold // false' "$F")" = true ] \
    || [ -n "$(jq -r '.ownerAskedAt // empty' "$F")" ] \
    || [ "$(jq -r '.ownerAskLabelPending // false' "$F")" = true ] \
    || [ "$(jq -r '.ownerAskCommentPending // false' "$F")" = true ] \
    || [ "$(jq -r '(. as $s | (($s.heldQuestions // []) | type) == "array" and (($s.heldQuestions // []) | length) > 0 and (($s.heldAnswer // "") == ""))' "$F" 2>/dev/null)" = true ]; then
    OWNER_HELD=1
  fi
  HOLD_PRECEDENCE=0
  if [ "$(jq -r '.onHold // false' "$F")" = true ] \
    || [ "$(jq -r '(. as $s | (($s.heldQuestions // []) | type) == "array" and (($s.heldQuestions // []) | length) > 0 and (($s.heldAnswer // "") == ""))' "$F" 2>/dev/null)" = true ]; then
    HOLD_PRECEDENCE=1
  fi
  # When two open pull requests share a factory branch, a pending removal recorded for one pull request can be
  # retried while another pull request on that branch is processed. Check each removal target's own labels, never
  # only the current list entry's labels, for a security hold or an unproved owner hold before changing anything.
  TARGET_LABELS_READ=0
  if [ "$PENDING_PR_LABEL" = true ] && [ "$HOLD_PRECEDENCE" = 0 ]; then
    TARGET_SKIP=0
    while IFS= read -r REMOVAL_PR; do
      [ -n "$REMOVAL_PR" ] || continue
      if ! TARGET_VIEW=$(retry cr_view "$REPO_GH" "$REMOVAL_PR" labels 2>/dev/null) \
        || ! printf '%s' "$TARGET_VIEW" | jq -e '(.labels | type) == "array"' >/dev/null 2>&1; then
        echo "skip $K PR $PR: could not read the labels of PR $REMOVAL_PR for the pending factory label removal"
        [ "$DRY" = 1 ] || log "$K" remediate "could not read the labels of PR $REMOVAL_PR for the pending factory label removal, skipping PR $PR"
        TARGET_SKIP=1; break
      fi
      TARGET_LABELS=$(printf '%s' "$TARGET_VIEW" | jq -r '.labels[]? // empty')
      if printf '%s\n' "$TARGET_LABELS" | grep -qx 'security'; then
        echo "report $K PR $PR: owner-only hold (PR $REMOVAL_PR label security)"
        [ "$DRY" = 1 ] || log "$K" remediate "PR $REMOVAL_PR carries security, leaving the pending factory label removal in place"
        TARGET_SKIP=1; break
      fi
      # A needs-human label on the target is factory-added only when the pending record names that pull request, or
      # the claim still carries the factory release marker; otherwise it is an owner hold and stays in place.
      TARGET_RECORDED=0
      if jq -e --arg t "$REMOVAL_PR" '
        ((((.factoryLabelRemovalPr // "") | tostring) | test("^[0-9]+$")) and (((.factoryLabelRemovalPr // "") | tostring) == $t))
        or ((.factoryLabelRemovalPrs // []) | if type == "array" then any(.[]; (tostring) == $t) else false end)
      ' "$F" >/dev/null 2>&1; then TARGET_RECORDED=1; fi
      TARGET_FACTORY_MARKER=$(jq -r '.factoryReleaseReason // empty' "$F" 2>/dev/null)
      if printf '%s\n' "$TARGET_LABELS" | grep -qx 'needs-human' && [ "$TARGET_RECORDED" != 1 ] && [ -z "$TARGET_FACTORY_MARKER" ]; then
        echo "report $K PR $PR: owner-only hold (PR $REMOVAL_PR label needs-human)"
        [ "$DRY" = 1 ] || log "$K" remediate "PR $REMOVAL_PR carries an owner needs-human label, leaving the pending factory label removal in place"
        TARGET_SKIP=1; break
      fi
    done <<< "$PENDING_PR_TARGETS"
    if [ "$TARGET_SKIP" = 1 ]; then unlock_claim; continue; fi
    TARGET_LABELS_READ=1
  fi
  LJ=""
  LLABELS=""
  # security keeps precedence over a pending factory label removal: check the Linear labels before any retry removes
  # needs-human from a security ticket. A pending pull request removal is still retried after an owner ask because
  # ask_owner only owns the Linear ticket label, but an owner hold or an unanswered owner question keeps precedence.
  if { [ "$PENDING_PR_LABEL" = true ] && [ "$HOLD_PRECEDENCE" = 0 ]; } \
    || { [ "$OWNER_HELD" = 0 ] && [ "$PENDING_TICKET_LABEL" = true ]; }; then
    LJ=$(retry orca linear issue "$K" --json 2>/dev/null)
    if [ -z "$LJ" ] || ! LLABELS=$(linear_issue_labels "$LJ"); then
      echo "skip $K PR $PR: could not read the Linear labels of $K"
      [ "$DRY" = 1 ] || log "$K" remediate "could not read the Linear labels of $K, skipping PR $PR"
      unlock_claim; continue
    fi
    if printf '%s\n' "$LLABELS" | grep -qx 'security'; then
      echo "report $K PR $PR: owner-only hold (Linear ticket label security)"; unlock_claim; continue
    fi
    if [ -n "$LJ" ]; then
      TSTATE=$(printf '%s' "$LJ" | jq -r '(.result.issue.state | if type=="object" then .name else . end) // empty' 2>/dev/null)
      case "$TSTATE" in
        Done|Canceled)
          echo "report $K PR $PR: ticket is $TSTATE, leaving the claim for cleanup/finish"
          [ "$DRY" = 1 ] || log "$K" remediate "report PR $PR: ticket is $TSTATE, leaving the claim for cleanup/finish"
          unlock_claim; continue;;
        ""|null)
          echo "skip $K PR $PR: could not read the Linear state of $K"
          [ "$DRY" = 1 ] || log "$K" remediate "could not read the Linear state of $K, skipping PR $PR"
          unlock_claim; continue;;
      esac
    fi
  fi
  if [ "$DRY" = 1 ]; then
    if { [ "$OWNER_HELD" = 0 ] && [ "$PENDING_TICKET_LABEL" = true ]; } \
      || { [ "$PENDING_PR_LABEL" = true ] && [ "$HOLD_PRECEDENCE" = 0 ]; }; then
      echo "WOULD retry the factory-added needs-human label removal for $K PR $PR"
    fi
  else
    if [ "$OWNER_HELD" = 0 ] && [ "$PENDING_TICKET_LABEL" = true ]; then
      TICKET_LABEL_RETRIED=1
      if retry orca linear label remove "$K" --label needs-human >/dev/null 2>&1; then
        "$SF/bin/claimctl.sh" set-field "$K" factoryLabelRemovalTicketPending false
        PENDING_TICKET_LABEL=false
        TICKET_LABEL_REMOVED=1
        log "$K" remediate "retried and removed factory-added needs-human label from $K for PR $PR"
      else
        echo "warning: failed to remove factory-added needs-human label from $K"
        log "$K" remediate "retry failed to remove factory-added needs-human label from $K for PR $PR"
      fi
    fi
    if [ "$PENDING_PR_LABEL" = true ] && [ "$HOLD_PRECEDENCE" = 0 ] && [ "$TARGET_LABELS_READ" = 1 ]; then
      PR_REMOVAL_REMAINING="$PENDING_PR_TARGETS"
      while IFS= read -r REMOVAL_PR; do
        [ -n "$REMOVAL_PR" ] || continue
        PR_LABEL_RETRIED_PR=$REMOVAL_PR
        if retry cr_label_remove "$REPO_GH" "$REMOVAL_PR" needs-human >/dev/null 2>&1; then
          PR_REMOVAL_REMAINING=$(printf '%s\n' "$PR_REMOVAL_REMAINING" | grep -vx -- "$REMOVAL_PR" || true)
          if ! write_pending_pr_removal_set "$K" "$PR_REMOVAL_REMAINING"; then
            log "$K" remediate "could not update the pending factory label removal record after removing PR $REMOVAL_PR from the pending set"
          fi
          if [ -z "$PR_REMOVAL_REMAINING" ]; then PENDING_PR_LABEL=false; fi
          PR_LABELS_REMOVED="$PR_LABELS_REMOVED $REMOVAL_PR"
          log "$K" remediate "retried and removed factory-added needs-human label from PR $REMOVAL_PR for $K"
        else
          echo "warning: failed to remove factory-added needs-human label from PR $REMOVAL_PR"
          log "$K" remediate "retry failed to remove factory-added needs-human label from PR $REMOVAL_PR for $K"
        fi
      done <<< "$PENDING_PR_TARGETS"
    fi
  fi
  case " $PR_LABELS_REMOVED " in *" $PR "*) PR_NEEDS_HUMAN=0;; esac
  STAGE=$(jq -r .stage "$F")
  FACTORY_RELEASE_REASON=$(jq -r '.factoryReleaseReason // empty' "$F")
  case "$STAGE" in
    done|claimed|triage|architect|spec|dev|qa)
      echo "report $K PR $PR: claim stage $STAGE, the normal pipeline owns it"; unlock_claim; continue;;
  esac
  # A bot code review inside its reply window is healthy work in flight (the same BOTWAIT guard as recover.sh):
  # do not start a fix worker for its claim until the bot replies or the reply timeout passes.
  if [ "$STAGE" = "review" ] && [ "$(jq -r '.reviewRoute // empty' "$F")" = "bot" ] && [ -z "$(jq -r '.botReplyAt // empty' "$F")" ]; then
    BOTTO=$(bot_reply_timeout); BOTS=$(jq -r '.botSentAt // empty' "$F")
    if [ -n "$BOTS" ]; then BOTAGE=$(( ( $(now_epoch) - $(iso_to_epoch "$BOTS") ) / 60 )); else BOTAGE=$BOTTO; fi
    if [ "$BOTAGE" -lt "$BOTTO" ]; then
      echo "skip $K PR $PR: bot review running (${BOTAGE} of ${BOTTO} minutes)"
      unlock_claim; continue
    fi
  fi
  if [ "$(jq -r '.onHold // false' "$F")" = "true" ]; then
    case "$(hold_kind "$F")" in
      owner) echo "report $K PR $PR: parked on an owner decision";;
      waiting-pr|waiting-issue) echo "report $K PR $PR: parked waiting for $(hold_label "$F") (no automatic release)";;
      *) echo "report $K PR $PR: parked waiting for $(hold_label "$F")";;
    esac
    unlock_claim; continue
  fi
  UNANSWERED_Q=$(jq -r '(. as $s | ($s.heldQuestions // []) as $q | (($q | type) == "array" and ($q | length) > 0 and (($s.heldAnswer // "") == "")))' "$F" 2>/dev/null)
  if [ "$UNANSWERED_Q" = true ]; then
    echo "report $K PR $PR: parked on an unanswered owner question"; unlock_claim; continue
  fi
  HANDBACK_RC=0
  handback_check "$K" "$F" "$DRY" || HANDBACK_RC=$?
  if [ "$HANDBACK_RC" = 2 ]; then
    echo "skip $K PR $PR: could not read the Linear labels or state of $K"
    log "$K" remediate "could not read the Linear labels or state of $K, skipping PR $PR"
    unlock_claim; continue
  fi
  # Reuse the ticket response handback_check already read and validated, otherwise read it once here for both the
  # finished-ticket gate and the owner-only label checks.
  if [ "${SF_HANDBACK_LABELS_KEY:-}" = "$K" ]; then
    LLABELS="$SF_HANDBACK_LABELS"
  else
    LJ=$(retry orca linear issue "$K" --json 2>/dev/null)
    if [ -z "$LJ" ] || ! LLABELS=$(linear_issue_labels "$LJ"); then
      echo "skip $K PR $PR: could not read the Linear labels of $K"
      log "$K" remediate "could not read the Linear labels of $K, skipping PR $PR"
      unlock_claim; continue
    fi
  fi
  # Never lift a hold, start a worker, change labels or set the ticket status for a ticket that is already Done or
  # Canceled, and fail closed when its state cannot be read (the same gate as bin/release-holds.sh). Runs before
  # handback_check's mutation is honoured so a finished ticket never has its claim fields or attempts reset.
  if [ "${SF_HANDBACK_LABELS_KEY:-}" = "$K" ]; then
    TSTATE="${SF_HANDBACK_STATE:-}"
  else
    TSTATE=$(printf '%s' "$LJ" | jq -r '(.result.issue.state | if type=="object" then .name else . end) // empty' 2>/dev/null)
  fi
  case "$TSTATE" in
    Done|Canceled)
      echo "report $K PR $PR: ticket is $TSTATE, leaving the claim for cleanup/finish"
      [ "$DRY" = 1 ] || log "$K" remediate "report PR $PR: ticket is $TSTATE, leaving the claim for cleanup/finish"
      unlock_claim; continue;;
    ""|null)
      echo "skip $K PR $PR: could not read the Linear state of $K"
      log "$K" remediate "could not read the Linear state of $K, skipping PR $PR"
      unlock_claim; continue;;
  esac
  if [ "$HANDBACK_RC" = 0 ]; then
    [ "$DRY" = 1 ] && { unlock_claim; continue; }
    FACTORY_RELEASE_REASON=""
    PENDING_ATTEMPTS=0
    PENDING_CLASH=0
  elif [ -n "$(jq -r '.ownerAskedAt // empty' "$F")" ]; then
    echo "report $K PR $PR: already with the owner"; unlock_claim; continue
  fi
  D=$(jq -r '.dispatchId // empty' "$F")
  if [ -n "$D" ] && ! worker_settled "$D"; then
    echo "report $K PR $PR: worker $D is live or its status could not be confirmed"; unlock_claim; continue
  fi
  if "$SF/bin/lock.sh" show "pr-$PR" >/dev/null 2>&1; then
    echo "report $K PR $PR: the pr-$PR lock is held"; unlock_claim; continue
  fi
  if [ "$(jq -r '.ownerAskLabelPending // false' "$F")" = true ] || [ "$(jq -r '.ownerAskCommentPending // false' "$F")" = true ]; then
    # A notification from an earlier ask_owner call that only partly succeeded (the needs-human label
    # went through but the comment did not, or the reverse) must be retried here, before the Linear
    # ticket label is read below: once the label is on, that read alone would hold the ticket forever
    # without ever finishing the comment. Still never starts a worker for a held ticket.
    PENDING_LIMIT_KEY=$(jq -r '.ownerAskLimitKey // "limits.maxRemediationAttempts"' "$F" 2>/dev/null)
    if [ "$PENDING_LIMIT_KEY" = limits.maxClashRounds ]; then PENDING_KIND=clash; else PENDING_KIND=real; fi
    if [ "$PENDING_KIND" = clash ]; then PENDING_EXTRA=$PENDING_CLASH; else PENDING_EXTRA=$PENDING_ATTEMPTS; fi
    round_budget_ok "$F" "$PENDING_KIND" "$PENDING_EXTRA" || true
    ask_owner "$K" "$PR" "$(jq -r '.ownerAskBlocker // empty' "$F")" "$ROUND_LIMIT_KEY" "$ROUND_USED" "$ROUND_MAX"
    unlock_claim; continue
  fi
  if [ "$PR_NEEDS_HUMAN" = 1 ] && [ -z "$FACTORY_RELEASE_REASON" ] && [ "$PENDING_PR_MATCH" != 1 ]; then
    echo "report $K PR $PR: labeled needs-human (no factory release marker)"
    unlock_claim; continue
  fi
  if printf '%s\n' "$LLABELS" | grep -qx 'security'; then
    echo "report $K PR $PR: owner-only hold (Linear ticket label security)"; unlock_claim; continue
  fi
  TICKET_NEEDS_HUMAN=0
  if printf '%s\n' "$LLABELS" | grep -qx 'needs-human'; then TICKET_NEEDS_HUMAN=1; fi
  if [ "$TICKET_LABEL_REMOVED" = 1 ]; then TICKET_NEEDS_HUMAN=0; fi
  if [ "$TICKET_NEEDS_HUMAN" = 1 ] && [ -z "$FACTORY_RELEASE_REASON" ] && [ "$PENDING_TICKET_LABEL" != true ]; then
    echo "report $K PR $PR: owner-only hold (Linear ticket label)"; unlock_claim; continue
  fi
  # A changes-requested review is treated as handled only once the PR head has moved past the head seen when the fix
  # worker started. While the head is unchanged (including a worker that died or finished without pushing), the review
  # stays unhandled so the next sweep retries it, or asks the owner once attempts are used up. A stale-review fix is
  # treated as complete the same way: staleReviewPending and its recorded start head stay until the head moves.
  PENDING_CR=$(jq -r '.pendingChangesRequested // empty' "$F")
  PENDING_CR_HEAD=$(jq -r '.pendingChangesRequestedHead // empty' "$F")
  PENDING_CR_PR=$(jq -r '.pendingChangesRequestedPr // empty' "$F")
  STALE_PENDING=$(jq -r '.staleReviewPending // false' "$F")
  PENDING_STALE_HEAD=$(jq -r '.pendingStaleReviewHead // empty' "$F")
  PENDING_STALE_PR=$(jq -r '.pendingStaleReviewPr // empty' "$F")
  PENDING_HANDLED_CR=""
  PENDING_UNVERIFIED=0
  PENDING_CR_ACTIVE=0
  if [ -n "$PENDING_CR" ] && { [ -z "$PENDING_CR_PR" ] || [ "$PENDING_CR_PR" = "$PR" ]; }; then
    PENDING_CR_ACTIVE=1
  fi
  PENDING_STALE_ACTIVE=0
  if [ "$STALE_PENDING" = true ] && [ -n "$PENDING_STALE_HEAD" ] && { [ -z "$PENDING_STALE_PR" ] || [ "$PENDING_STALE_PR" = "$PR" ]; }; then
    PENDING_STALE_ACTIVE=1
  fi
  PR_HEAD=""
  if [ "$PENDING_CR_ACTIVE" = 1 ] || [ "$PENDING_STALE_ACTIVE" = 1 ]; then
    PR_HEAD=$(retry cr_view "$REPO_GH" "$PR" headSha 2>/dev/null | jq -r '.headSha // empty' 2>/dev/null)
    if [ -z "$PR_HEAD" ]; then PENDING_UNVERIFIED=1; fi
  fi
  if [ "$PENDING_CR_ACTIVE" = 1 ] && [ "$PENDING_UNVERIFIED" = 0 ] && [ -n "$PENDING_CR_HEAD" ] && [ "$PR_HEAD" != "$PENDING_CR_HEAD" ]; then
    OLD_HANDLED=$(jq -r '.handledChangesRequested // empty' "$F")
    NEW_HANDLED=$( { printf '%s\n' "$OLD_HANDLED" | tr ' ' '\n'; printf '%s\n' "$PENDING_CR" | tr ' ' '\n'; } | sed '/^$/d' | sort -u | tr '\n' ' ' | sed 's/ $//')
    # Use the reconciled set locally for blocker detection; persist it only outside dry mode so --dry never
    # mutates the claim.
    PENDING_HANDLED_CR="$NEW_HANDLED"
    if [ "$DRY" = 0 ]; then
      "$SF/bin/claimctl.sh" set-field "$K" handledChangesRequested "$NEW_HANDLED"
      "$SF/bin/claimctl.sh" set-field "$K" pendingChangesRequested null
      "$SF/bin/claimctl.sh" set-field "$K" pendingChangesRequestedHead null
      "$SF/bin/claimctl.sh" set-field "$K" pendingChangesRequestedPr null
      log "$K" remediate "changes-requested review for PR $PR handled after head moved"
    fi
  fi
  if [ "$PENDING_UNVERIFIED" = 1 ]; then
    echo "skip $K PR $PR: could not read the PR head to check the pending review records"
    log "$K" remediate "could not read the PR head of PR $PR to check the pending review records, skipping"
    unlock_claim; continue
  fi
  if [ "$PENDING_STALE_ACTIVE" = 1 ] && [ "$PR_HEAD" != "$PENDING_STALE_HEAD" ]; then
    STALE_PENDING=false
    PENDING_STALE_HEAD=""
    PENDING_STALE_PR=""
    if [ "$DRY" = 0 ]; then
      "$SF/bin/claimctl.sh" set-field "$K" staleReviewPending false
      "$SF/bin/claimctl.sh" set-field "$K" pendingStaleReviewHead null
      "$SF/bin/claimctl.sh" set-field "$K" pendingStaleReviewPr null
      log "$K" remediate "stale review fix for PR $PR verified after head moved"
    fi
  elif [ "$STALE_PENDING" != true ] && { [ -n "$PENDING_STALE_HEAD" ] || [ -n "$PENDING_STALE_PR" ]; }; then
    # The flag was cleared elsewhere (for example bin/review-comment.sh posted a fresh factory review): drop the
    # leftover marker without needing a forge read.
    PENDING_STALE_HEAD=""
    PENDING_STALE_PR=""
    if [ "$DRY" = 0 ]; then
      "$SF/bin/claimctl.sh" set-field "$K" pendingStaleReviewHead null
      "$SF/bin/claimctl.sh" set-field "$K" pendingStaleReviewPr null
    fi
  fi
  # Blockers, cheapest and most specific first. Failing CI is never a trigger here (bin/recover.sh and the ci_failed
  # event already own it). When the base branch conflict is the only blocker, the round is a real-problem round when
  # review_rounds_real finds a malformed review record, or an open blocking review finding for this pull request
  # while the latest recorded round is not APPROVED. It is
  # also real when the required checks fail or cannot be read, unless base_clash_proof proves a base-only update
  # caused it. Pending checks are not a failure, and neither an open review finding nor a failed check ever becomes a
  # blocker or a trigger on its own.
  BLOCKERS=()
  HAS_CLASH=0
  HAS_NON_CLASH=0
  THR=$(retry cr_unresolved_threads "$REPO_GH" "$PR" 2>/dev/null); THRRC=$?
  if [ $THRRC -ne 0 ] || ! [[ "$THR" =~ ^[0-9]+$ ]]; then
    echo "skip $K PR $PR: could not read the unresolved review threads"
    log "$K" remediate "could not read the unresolved review threads of PR $PR, skipping"
    unlock_claim; continue
  fi
  if [ "$THR" -gt 0 ]; then
    BLOCKERS+=("$THR unresolved review thread(s)")
    HAS_NON_CLASH=1
  fi
  MERGEABLE=$(printf '%s' "$ROW" | jq -r '.mergeable // empty')
  if [ "$MERGEABLE" = conflict ]; then
    BLOCKERS+=("a conflict with the base branch")
    HAS_CLASH=1
  fi
  REVS=$(retry cr_latest_reviews "$REPO_GH" "$PR" 2>/dev/null)
  CR_BLOCKED_BY=""; CR_TOKENS=""; HANDLED_CR=""; CR_UNHANDLED=0
  if [ -n "$REVS" ] && [ "$REVS" != "[]" ] && printf '%s' "$REVS" | jq -e 'type=="array"' >/dev/null 2>&1; then
    ME=$(retry cr_whoami "$REPO_GH" 2>/dev/null)
    if [ -n "$ME" ]; then
      CR_JSON=$(printf '%s' "$REVS" | jq -c --arg me "$ME" '[.[] | select(.state=="CHANGES_REQUESTED" and .login!=$me)] | sort_by(.login, (.at // ""), (.id // ""))')
      CR_BLOCKED_BY=$(printf '%s' "$CR_JSON" | jq -r 'map(.login) | unique | join(", ")')
      if [ -n "$CR_BLOCKED_BY" ]; then
        if [ -n "$PENDING_HANDLED_CR" ]; then
          HANDLED_CR="$PENDING_HANDLED_CR"
        else
          HANDLED_CR=$(jq -r '.handledChangesRequested // empty' "$F")
        fi
        while IFS= read -r CR_REV; do
          [ -n "$CR_REV" ] || continue
          CR_TOKEN=$(printf '%s' "$CR_REV" | jq -c '{login, state, at: (.at // ""), id: (.id // "")}' | shasum -a 256 | cut -c1-16)
          CR_TOKENS="$CR_TOKENS $CR_TOKEN"
          case " $HANDLED_CR " in *" $CR_TOKEN "*) ;; *) CR_UNHANDLED=1;; esac
        done < <(printf '%s' "$CR_JSON" | jq -c '.[]')
      fi
    fi
  fi
  if [ "$CR_UNHANDLED" = 1 ]; then
    BLOCKERS+=("changes requested by $CR_BLOCKED_BY")
    HAS_NON_CLASH=1
  fi
  # Always detect with --dry: never let blocker detection mutate PR labels or the claim before the attempts cap, the
  # pr-N lock and a successful start are decided. A marker persisted by an earlier real clear (for example
  # approvals.sh running clear-approval.sh before this sweep) still identifies the stale blocker on later sweeps.
  CA_OUT=$("$SF/bin/clear-approval.sh" --dry "$K" "$PR" 2>&1); CA_RC=$?
  if [ "$CA_RC" != 0 ]; then
    echo "skip $K PR $PR: could not check the stale review or approval state"
    log "$K" remediate "could not check the stale review or approval state of PR $PR, skipping"
    unlock_claim; continue
  fi
  STALE_BLOCK=0
  if printf '%s\n' "$CA_OUT" | grep -qE '^WOULD (void|clear) '; then STALE_BLOCK=1; fi
  # A stale record is also complete once the factory review is approved for the current head and a current owner
  # approval is accepted (a stale approval leaves STALE_BLOCK=1 and a failed or unknown read never gets here as
  # complete), so an owner re-approval does not start fix workers with nothing left to push.
  if [ "$STALE_PENDING" = true ] && [ "$STALE_BLOCK" = 0 ] && stale_record_complete "$K" "$PR"; then
    STALE_PENDING=false
    PENDING_STALE_HEAD=""
    PENDING_STALE_PR=""
    if [ "$DRY" = 0 ]; then
      "$SF/bin/claimctl.sh" set-field "$K" staleReviewPending false
      "$SF/bin/claimctl.sh" set-field "$K" pendingStaleReviewHead null
      "$SF/bin/claimctl.sh" set-field "$K" pendingStaleReviewPr null
      log "$K" remediate "stale review record complete for PR $PR: factory review and owner approval current"
    fi
  fi
  STALE_INVOLVED=0
  if [ "$STALE_BLOCK" = 1 ] || [ "$STALE_PENDING" = true ]; then
    BLOCKERS+=("a stale factory review or owner approval after a head change")
    STALE_INVOLVED=1
    HAS_NON_CLASH=1
  fi
  if [ "${#BLOCKERS[@]}" -eq 0 ]; then
    echo "report $K PR $PR: no fixable blocker"; unlock_claim; continue
  fi
  BLOCKER_DESC=$(IFS='; '; echo "${BLOCKERS[*]}")
  # A round is a base branch clash round only when the base branch conflict is the sole blocker, the claim's review
  # record is readable with no open blocking finding for this pull request still outstanding (a latest APPROVED
  # round supersedes earlier open findings), and the required checks are not failing (or a failed or unreadable read
  # is proven to come from a base-only update). Pending checks are not a failure.
  ROUND_KIND=real
  if [ "$HAS_CLASH" = 1 ] && [ "$HAS_NON_CLASH" = 0 ]; then
    REVIEW_HEAD=${ROW_HEAD:-$PR_HEAD}
    if ! review_rounds_real "$F" "$PR" "$REVIEW_HEAD"; then
      ROUND_KIND=clash
      CHK_RAW=""; CHK_RC=0; CHK_FAIL=0
      CHK_RAW=$(retry cr_checks "$REPO_GH" "$PR" 2>/dev/null) || CHK_RC=$?
      if [ "$CHK_RC" -ne 0 ] || ! printf '%s' "$CHK_RAW" | jq -e 'type=="array"' >/dev/null 2>&1; then
        CHK_FAIL=1
      elif ! CHK_LINES=$(printf '%s' "$CHK_RAW" | checks_by_name 2>/dev/null); then
        CHK_FAIL=1
      elif printf '%s\n' "$CHK_LINES" | grep -q $'^fail\t'; then
        CHK_FAIL=1
      fi
      if [ "$CHK_FAIL" = 1 ]; then
        if base_clash_proof "$K" "$PR"; then ROUND_KIND=clash; else ROUND_KIND=real; fi
      fi
    fi
  fi
  if [ "$ROUND_KIND" = clash ]; then
    ROUND_EXTRA=$PENDING_CLASH
    ROUND_WORD="clash round"
  else
    ROUND_EXTRA=$PENDING_ATTEMPTS
    ROUND_WORD="real-problem round"
  fi
  if ! round_budget_ok "$F" "$ROUND_KIND" "$ROUND_EXTRA"; then
    # The PR still needs its void-approval label fixed even though no worker will run; do the real clear only under
    # the pr-N lock (and after the cap has decided the owner path).
    if [ "$DRY" = 0 ] && { [ "$STALE_BLOCK" = 1 ] || [ "$STALE_PENDING" = true ]; }; then
      if "$SF/bin/lock.sh" acquire "pr-$PR" "fix-$K" 90; then
        "$SF/bin/clear-approval.sh" "$K" "$PR" >/dev/null 2>&1 || true
        "$SF/bin/lock.sh" release "pr-$PR"
      fi
      # clear-approval.sh's own mark_stale_pending does nothing at stage fix (it assumes a fix worker
      # about to start will carry the fix); no worker will ever start on this exhausted path, so keep
      # the pending flag ourselves or the stale blocker is lost for good.
      [ "$STAGE" = fix ] && "$SF/bin/claimctl.sh" set-field "$K" staleReviewPending true
    fi
    ask_owner "$K" "$PR" "$BLOCKER_DESC" "$ROUND_LIMIT_KEY" "$ROUND_USED" "$ROUND_MAX"
    unlock_claim; continue
  fi
  ROUND=$((ROUND_USED+1))
  # Reviving a released claim needs a free global implementation slot (release-holds.sh reserves one under the capacity
  # lock); an active claim is already counted, so allow it at the cap but never above it (as recover.sh does).
  if [ "$DRY" = 1 ]; then
    if ! read_capacity; then
      echo "skip $K PR $PR: cannot read global implementation capacity"
      unlock_claim; continue
    fi
    if [ "$STAGE" = released ]; then
      if [ "$CAP_ACTIVE" -ge "$CAP_MAX" ]; then
        echo "ok $K: waiting for a free implementation slot ($CAP_ACTIVE active, limit $CAP_MAX)"
        unlock_claim; continue
      fi
    elif [ "$CAP_ACTIVE" -gt "$CAP_MAX" ]; then
      echo "skip $K: over global implementation cap ($CAP_ACTIVE active, limit $CAP_MAX)"
      unlock_claim; continue
    fi
  elif [ "$STAGE" = released ]; then
    CAP_OWNER="remediate-$K-$$"
    CAP_WAIT="${REMEDIATE_CAPACITY_WAIT:-10}"
    [ "${GH_TRY_FAST:-0}" = 1 ] && CAP_WAIT="${REMEDIATE_CAPACITY_WAIT:-2}"
    CAP_END=$(( $(now_epoch) + CAP_WAIT ))
    CAP_OK=0
    until [ "$CAP_OK" = 1 ] || [ "$(now_epoch)" -ge "$CAP_END" ]; do
      if "$SF/bin/lock.sh" acquire capacity "$CAP_OWNER" 5; then
        CAP_OK=1
      else
        sleep 0.2 2>/dev/null || sleep 1
      fi
    done
    if [ "$CAP_OK" != 1 ]; then
      echo "skip $K PR $PR: capacity lock busy (another sweep is reserving a slot); retry next sweep"
      log "$K" remediate "skip: capacity lock busy for PR $PR"
      unlock_claim; continue
    fi
    CAP_LOCK_HELD=1
    if ! read_capacity; then
      echo "skip $K PR $PR: cannot read global implementation capacity"
      log "$K" remediate "skip: cannot read global implementation capacity for PR $PR"
      unlock_claim; continue
    fi
    if [ "$CAP_ACTIVE" -ge "$CAP_MAX" ]; then
      echo "ok $K: waiting for a free implementation slot ($CAP_ACTIVE active, limit $CAP_MAX)"
      unlock_claim; continue
    fi
  else
    if ! read_capacity; then
      echo "skip $K PR $PR: cannot read global implementation capacity"
      log "$K" remediate "skip: cannot read global implementation capacity for PR $PR"
      unlock_claim; continue
    fi
    if [ "$CAP_ACTIVE" -gt "$CAP_MAX" ]; then
      echo "skip $K: over global implementation cap ($CAP_ACTIVE active, limit $CAP_MAX)"
      log "$K" remediate "skip: over global implementation cap for PR $PR"
      unlock_claim; continue
    fi
  fi
  if [ "$DRY" = 1 ]; then
    echo "WOULD start a fix worker for $K: PR $PR blocked by $BLOCKER_DESC (round $ROUND of $ROUND_MAX, $ROUND_WORD, limit $ROUND_LIMIT_KEY)"
    unlock_claim; continue
  fi
  CR_START_HEAD=""
  if { [ "$CR_UNHANDLED" = 1 ] && [ -n "$CR_TOKENS" ]; } || [ "$STALE_INVOLVED" = 1 ]; then
    CR_START_HEAD=$(retry cr_view "$REPO_GH" "$PR" headSha 2>/dev/null | jq -r '.headSha // empty' 2>/dev/null)
    if [ -z "$CR_START_HEAD" ]; then
      echo "skip $K PR $PR: could not read the PR head for the pending review records"
      log "$K" remediate "could not read the PR head of PR $PR for the pending review records, skipping"
      unlock_claim; continue
    fi
  fi
  if ! "$SF/bin/lock.sh" acquire "pr-$PR" "fix-$K" 90; then
    echo "skip $K PR $PR: could not acquire the pr-$PR lock"
    unlock_claim; continue
  fi
  # Run the real clear only once the pr-N lock is held, so a failed lock or start cannot lose the stale blocker.
  if [ "$STALE_BLOCK" = 1 ] || [ "$STALE_PENDING" = true ]; then
    CLEAR_RC=0
    "$SF/bin/clear-approval.sh" "$K" "$PR" >/dev/null 2>&1 || CLEAR_RC=$?
    if [ "$CLEAR_RC" != 0 ]; then
      "$SF/bin/lock.sh" release "pr-$PR"
      echo "skip $K PR $PR: could not clear the stale review or approval state"
      log "$K" remediate "could not clear the stale review or approval state of PR $PR, skipping"
      unlock_claim; continue
    fi
    # clear-approval.sh's own mark_stale_pending does nothing at stage fix (it assumes the fix worker
    # about to start will carry the fix). Keep the pending flag ourselves until run.sh actually confirms
    # a worker started below, so a failed start does not lose the blocker.
    [ "$STAGE" = fix ] && "$SF/bin/claimctl.sh" set-field "$K" staleReviewPending true
  fi
  BLOCKER_FILE="$TMP/$K-fix-blocker.md"
  {
    echo "The pull request is blocked by: $BLOCKER_DESC."
    case "$BLOCKER_DESC" in
      *"stale factory review"*) echo "Requesting a fresh factory review is the orchestrator's step, not yours: push the fix and stop there.";;
    esac
  } > "$BLOCKER_FILE"
  PREV_STAGE=$STAGE
  LEFT_DISPATCH=""
  if [ "$STAGE" = released ]; then
    # Mark the claim active while the claim lock and capacity reservation are still held,
    # so another sweep cannot count the slot as free once the reservation is released.
    if ! "$SF/bin/claimctl.sh" set-stage "$K" fix; then
      "$SF/bin/lock.sh" release "pr-$PR"
      echo "skip $K PR $PR: could not set the claim stage to fix before releasing the slot"
      log "$K" remediate "could not set the claim stage to fix for PR $PR, skipping"
      unlock_claim; continue
    fi
    # set-stage clears the factory release marker. Restore it while the claim lock is still held so a
    # failed or busy start leaves the factory-parked claim restartable instead of stranded behind the
    # needs-human label it still carries; a successful start clears it below.
    if [ -n "$FACTORY_RELEASE_REASON" ] && ! "$SF/bin/claimctl.sh" set-field "$K" factoryReleaseReason "$FACTORY_RELEASE_REASON"; then
      "$SF/bin/lock.sh" release "pr-$PR"
      echo "skip $K PR $PR: could not keep the factory release marker before releasing the slot"
      log "$K" remediate "could not keep the factory release marker for PR $PR, skipping"
      unlock_claim; continue
    fi
    LEFT_DISPATCH=$(jq -r '.dispatchId // empty' "$F" 2>/dev/null) || LEFT_DISPATCH=""
  fi
  unlock_claim
  "$SF/bin/run.sh" "$K" fix "$FIX_MODEL" "$BLOCKER_FILE"; RC=$?
  if [ "$RC" = 5 ]; then
    [ "$PREV_STAGE" = released ] && restore_released_claim "$K" "$FACTORY_RELEASE_REASON" "$LEFT_DISPATCH"
    "$SF/bin/lock.sh" release "pr-$PR"
    echo "skip $K PR $PR: stage fix busy (per-ticket claim lock held); retry next sweep"
    continue
  fi
  if [ "$RC" = 7 ]; then
    # The start result is unknown and a worker may be running with its dispatch recorded at stage fix.
    # Never restore the released stage: keep the claim active at stage fix so it still counts as a slot.
    "$SF/bin/lock.sh" release "pr-$PR"
    echo "skip $K PR $PR: stage fix start result unknown (worker may be running); leaving the claim active for the next sweep"
    log "$K" remediate "fix start result unknown for PR $PR: blocker $BLOCKER_DESC; leaving the claim active"
    continue
  fi
  if [ "$RC" = 6 ]; then
    # The review round limit is reached: run.sh started no worker; park the claim onHold.
    "$SF/bin/claimctl.sh" set-field "$K" onHold true
    "$SF/bin/lock.sh" release "pr-$PR"
    echo "skip $K PR $PR: review round limit reached (owner question open); no fix worker started"
    log "$K" remediate "review round limit reached for PR $PR: blocker $BLOCKER_DESC; no fix worker started"
    continue
  fi
  if [ "$RC" != 0 ]; then
    [ "$PREV_STAGE" = released ] && restore_released_claim "$K" "$FACTORY_RELEASE_REASON" "$LEFT_DISPATCH"
    "$SF/bin/lock.sh" release "pr-$PR"
    echo "failed to start a fix worker for $K PR $PR"
    log "$K" remediate "failed to start a fix worker for PR $PR: blocker $BLOCKER_DESC"
    continue
  fi
  # run.sh has already released the per-ticket claim lock (it only holds it until the worker is
  # observed ready), so re-acquire it here: without the lock this write can lose or overwrite fields
  # the worker (or another script) just wrote to the same state.json.
  PENDING_TOKENS=""
  if [ "$CR_UNHANDLED" = 1 ] && [ -n "$CR_TOKENS" ]; then
    # Remember the review and the head seen at worker start; handledChangesRequested is written by a later sweep only
    # once the PR head has moved past that head.
    PENDING_TOKENS=$(printf '%s\n' "$CR_TOKENS" | tr ' ' '\n' | sed '/^$/d' | sort -u | tr '\n' ' ' | sed 's/ $//')
  fi
  SET_CR=0
  if [ -n "$PENDING_TOKENS" ]; then SET_CR=1; fi
  SET_STALE=0
  if [ "$STALE_INVOLVED" = 1 ]; then SET_STALE=1; fi
  lock_claim "$K" || true
  ATTEMPT_RC=1
  if [ "$CLAIM_LOCKED" = 1 ]; then
    if jq --argjson cr "$SET_CR" --arg pt "$PENDING_TOKENS" --arg ph "$CR_START_HEAD" --arg ppr "$PR" --argjson sr "$SET_STALE" --arg sh "$CR_START_HEAD" --arg kind "$ROUND_KIND" '
        (if $kind=="clash" then .clashRounds=((.clashRounds//0)+1) else .attempts=((.attempts//0)+1) end)
        | (if $sr==1
          then .staleReviewPending=true | .pendingStaleReviewHead=$sh | .pendingStaleReviewPr=$ppr
          else .staleReviewPending=false end)
        | del(.factoryReleaseReason)
        | if $cr==1 then .pendingChangesRequested=$pt | .pendingChangesRequestedHead=$ph | .pendingChangesRequestedPr=$ppr else . end
      ' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"; then
      ATTEMPT_RC=0
    else
      rm -f "$F.tmp.$$"
    fi
    "$SF/bin/claimctl.sh" unlock "$K"
  fi
  if [ "$ATTEMPT_RC" != 0 ]; then
    # A worker started, so the attempt must still be counted even when another process holds the per-ticket claim
    # lock after run.sh returns (or the locked write fails). Never rewrite state.json without the lock: journal the
    # attempt and post-start claim fields in a separate place, reconciled under the lock before the next start.
    UPDATE_JSON=$(jq -nc --argjson cr "$SET_CR" --arg pt "$PENDING_TOKENS" --arg ph "$CR_START_HEAD" --arg ppr "$PR" --argjson sr "$SET_STALE" --arg sh "$CR_START_HEAD" --arg df "$(round_delta_field "$ROUND_KIND")" '
      {($df):1, set:(
        (if $sr==1
          then {staleReviewPending:true,pendingStaleReviewHead:$sh,pendingStaleReviewPr:$ppr}
          else {staleReviewPending:false} end)
        + {factoryReleaseReason:null}
        + (if $cr==1
          then {pendingChangesRequested:$pt,pendingChangesRequestedHead:$ph,pendingChangesRequestedPr:$ppr}
          else {} end))}')
    if write_pending_update "$K" "$UPDATE_JSON"; then ATTEMPT_RC=0; fi
  fi
  if [ "$ATTEMPT_RC" != 0 ]; then
    echo "failed to record the fix attempt for $K PR $PR"
    log "$K" remediate "failed to record the fix attempt for PR $PR: could not update attempts"
  fi
  if [ "$TICKET_NEEDS_HUMAN" = 1 ] && [ "$TICKET_LABEL_RETRIED" = 0 ]; then
    if retry orca linear label remove "$K" --label needs-human >/dev/null 2>&1; then
      log "$K" remediate "removed factory-added needs-human label from $K while restarting PR $PR"
      set_label_removal_record "$K" factoryLabelRemovalTicketPending false || true
    else
      echo "warning: failed to remove factory-added needs-human label from $K"
      log "$K" remediate "failed to remove factory-added needs-human label from $K for PR $PR"
      if ! set_label_removal_record "$K" factoryLabelRemovalTicketPending true; then
        log "$K" remediate "could not record pending factory label removal for $K"
      fi
    fi
  fi
  if [ "$PR_NEEDS_HUMAN" = 1 ] && [ "$PR_LABEL_RETRIED_PR" != "$PR" ]; then
    # A pending removal record can name another open pull request on the same branch, so only touch the record when it
    # is this pull request's own (or absent); a retry for another pull request does not skip this removal.
    PR_RECORD_OTHER=0
    if jq -e --arg pr "$PR" '(.factoryLabelRemovalPrPending == true) and (((.factoryLabelRemovalPr // "") | tostring) as $p | ($p | test("^[0-9]+$")) and ($p != $pr))' "$F" >/dev/null 2>&1; then
      PR_RECORD_OTHER=1
    fi
    if retry cr_label_remove "$REPO_GH" "$PR" needs-human >/dev/null 2>&1; then
      log "$K" remediate "removed factory-added needs-human label from PR $PR while restarting"
      if [ "$(jq -r '.factoryLabelRemovalPrPending // false' "$F" 2>/dev/null)" = true ]; then
        PR_REMAINING_NOW=$(pending_pr_targets "$F" "$PR")
        if printf '%s\n' "$PR_REMAINING_NOW" | grep -qx -- "$PR"; then
          PR_REMAINING_NOW=$(printf '%s\n' "$PR_REMAINING_NOW" | grep -vx -- "$PR" || true)
          if ! record_pending_pr_removal_set "$K" "$PR_REMAINING_NOW"; then
            log "$K" remediate "could not update the pending factory label removal record after removing PR $PR from the pending set"
          fi
        fi
      fi
    else
      echo "warning: failed to remove factory-added needs-human label from PR $PR"
      log "$K" remediate "failed to remove factory-added needs-human label from PR $PR"
      if [ "$PR_RECORD_OTHER" = 1 ]; then
        log "$K" remediate "kept pending factory pull request label removal record for another pull request; failed to record PR $PR"
        PR_RECORD_PRIMARY=$(jq -r '.factoryLabelRemovalPr // empty' "$F" 2>/dev/null)
        PR_RECORD_UNION=$(jq -c --argjson cur "$PR" --arg primary "$PR_RECORD_PRIMARY" '
          (if ($primary | test("^[0-9]+$")) then [($primary | tonumber)] else [] end)
          + ((.factoryLabelRemovalPrs // []) | if type == "array" then . else [] end)
          + [$cur]
          | map(select(type == "number" or ((tostring | test("^[0-9]+$")))))
          | map(tonumber) | unique | sort
        ' "$F" 2>/dev/null)
        if [ -z "$PR_RECORD_UNION" ] || ! set_label_removal_record "$K" factoryLabelRemovalPrPending true "$PR_RECORD_PRIMARY" "$PR_RECORD_UNION"; then
          log "$K" remediate "could not record pending factory label removal for PR $PR"
        else
          log "$K" remediate "added PR $PR to the pending factory pull request label removal set for $K"
        fi
      elif ! set_label_removal_record "$K" factoryLabelRemovalPrPending true "$PR"; then
        log "$K" remediate "could not record pending factory label removal for PR $PR"
      fi
    fi
  fi
  [ "$PREV_STAGE" = released ] && retry orca linear status set "$K" --to "$CLAIM_STATE" >/dev/null 2>&1
  log "$K" fix "fix worker started for PR $PR: blocker $BLOCKER_DESC, round $ROUND of $ROUND_MAX, $ROUND_WORD, limit $ROUND_LIMIT_KEY"
  echo "fix worker started for $K PR $PR: blocker $BLOCKER_DESC, round $ROUND of $ROUND_MAX, $ROUND_WORD, limit $ROUND_LIMIT_KEY"
  STARTED="$STARTED $PR"
done
exit 0
