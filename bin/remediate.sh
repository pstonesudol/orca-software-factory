#!/bin/bash
# remediate.sh [--dry]   Deterministic pull request remediation. Walks the open factory/<KEY> pull requests of the
# current project and, for each one whose only blocker is fixable (an unresolved review thread, a conflict with the
# base branch, a changes-requested review from someone other than the factory account, a stale factory review or
# owner approval after a head change, unaddressed factory review findings for the current head at stage fix or
# review only (a fix that died before pushing, or a confirmed fix dispatch whose outcome, findings answers and
# completion time against the posted review time together cannot confirm it finished), or, at stage fix only,
# failing required checks) and that has no live worker and no pr-<N> lock, starts one pr-maintenance fix worker
# under the pr-<N> lock. At stage fix with no live worker and no blocker at all, including the unaddressed-findings
# one, a claim whose checks are still pending waits and says so; one whose checks passed is then confirmed finished
# (its dispatch settled successfully, and either every then-open finding carries a fresh answer or the dispatch
# completed after the posted review) or never had anything of this head to address, with nobody moving it on, so
# it continues the merge queue (an approval recorded for the current head) or starts a review worker (no such
# approval), the same way bin/recover.sh does for those cases, using the limit and counter of the round that just
# finished: a clash round moves on within limits.maxClashRounds and clashRounds, an extra review round within
# limits.autoExtraReviewRounds and extraReviewRounds, a real-problem round within
# limits.maxRemediationAttempts and attempts (a review start or bot review request that fails clearly still charges
# the counter of that round, and the owner question names the matching limit).
# Failing checks stay ignored at every other stage, as today. The start counts one round against
# limits.maxRemediationAttempts for a real problem, against limits.autoExtraReviewRounds when only open review
# findings block and the extra budget is above 0 with the review record past limits.maxReviewRounds, or against limits.maxClashRounds when the base branch conflict
# is the only blocker and the round is clash-only: not when the claim's review record has an open blocking finding
# for this pull request while its latest recorded round is not APPROVED, or is malformed, and not when the required
# checks fail without proof of a base-only update. At stage fix without a conflict, failing required checks as the
# only blocker are likewise a clash round only when base_clash_proof proves the base-only update caused them and
# the review record allows a clash round; otherwise they are a real-problem round, also when a read fails, and any
# other blocker next to them makes the round real. A conflict together with failing required checks at stage fix is
# a real-problem round unless base_clash_proof proves a base-only update, and a conflict together with unaddressed
# factory review findings is a real-problem round. The confirmed or adopted fix start records its round kind on the
# claim in lastFixRoundKind and its dispatch in lastFixRoundDispatch, and bin/run.sh clears that record on every new
# fix start so an older kind never stands for a later start and a hand-started fix or older claim counts as real.
# Blocker detection is
# read-only (clear-approval.sh --dry); the real review/approval clear runs only after the round cap and pr-<N> lock are
# settled, and a clear persists staleReviewPending so a later sweep (for example after approvals.sh already ran the
# clear) still sees the stale blocker; it is cleared only once the PR head moves past the head and PR recorded at
# fix start, so an unfinished fix is retried under the round cap for its kind and then raised to the owner. A claim
# whose Linear ticket is Done or Canceled is left for cleanup/finish with no worker, label or status change, and an
# unreadable ticket state fails closed with a skipped, logged reason. A handled changes-requested review identity is
# remembered so waiting for a reviewer does not spend another round. A claim whose real-problem attempts or clash
# rounds have reached the matching limit, that is parked on an owner decision or an unanswered owner question, or
# whose ticket or pull request carries an owner-only hold label, is left with the owner instead (one Linear comment
# and label, never a second one; a failed notification stays pending and retries on the next sweep). A needs-human
# label added by a factory release (watchdog.sh, recover.sh or approvals.sh) is recognized by the
# factoryReleaseReason marker recorded on the claim at release time, so fixable work the factory parked itself restarts
# while a round of its kind remains; that factory-added label is removed when the fix worker starts. A failed ticket or pull request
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
# its owner ask fields cleared and attempts and clashRounds reset; a released claim is marked stage fix under the claim lock and
# capacity reservation before the lock is released so a second sweep cannot take the same implementation slot; a busy
# or clear-failure start restores the released stage and the factory release reason under the claim lock so a later
# sweep can retry, while an unknown start result (bin/run.sh exit 7, or an exit by signal, 128 or higher) keeps the
# claim at stage fix with any recorded dispatch so it still counts as a used slot.
# Exit codes: 0 for every reported, started, asked or skipped item. 2 only when the script itself cannot run.
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/diff-checks.sh" || exit 2
. "$(dirname "$0")/approval-diff.sh" || exit 2
. "$(dirname "$0")/test-rerun.sh" || exit 2
DRY=0; [ "$1" = "--dry" ] && DRY=1
# Remove the temporary files approval-diff.sh writes for every exit path. remediate.sh registers no other EXIT trap.
cleanup_tmp() { rm -f "$GH_TRY_FILE" "$TMP/ghtry-$$.err" "$TMP/cmp-old-$$.diff" "$TMP/cmp-new-$$.diff" "$TMP/cmp-base-$$.txt" "$TMP/cmp-base-$$.diff"; }
trap cleanup_tmp EXIT
FIX_MODEL=$(policy '.models["pr-maintenance"][0]')
CLAIM_STATE=$(policy '.linear.claimState // "In Progress"')
REVIEW_ROUND_LIMIT=$(policy '(.limits.maxReviewRounds // 3) as $n | if ($n|type)=="number" and $n==($n|floor) then (if $n < 1 then 1 else $n end) else 3 end' 2>/dev/null) || REVIEW_ROUND_LIMIT=3
[[ "$REVIEW_ROUND_LIMIT" =~ ^[0-9]+$ ]] && [ "$REVIEW_ROUND_LIMIT" -ge 1 ] || REVIEW_ROUND_LIMIT=3
LOCK_HELD=0
CAP_LOCK_HELD=0
CAP_OWNER=""
CAP_ACTIVE=""
CAP_MAX=""
PENDING_ATTEMPTS=0
PENDING_CLASH=0
PENDING_REVIEW=0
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
increment_round_counter() { # FILE KIND [CLEAR_CLASH_HEAD] [SPEND_RECORD]: count one round through the shared helper
  count_round "$1" "$2" "${3:-0}" "" "${4:-1}"
}
clear_stale_clash_approval() { # KEY PR: real clear under the pr-PR lock for a stale clash review, judged by its result
  local k=$1 pr=$2 ap f after_approved after_labels dry_out dry_rc label_present
  if ! "$SF/bin/lock.sh" acquire "pr-$pr" "fix-$k" 90; then
    echo "skip $k PR $pr: could not acquire the pr-$pr lock"
    log "$k" remediate "could not acquire the pr-$pr lock for PR $pr, skipping"
    return 1
  fi
  "$SF/bin/clear-approval.sh" "$k" "$pr" >/dev/null 2>&1 || true
  ap=$(approval_label)
  f="$(claim_dir "$k")/state.json"
  after_approved=$(jq -r 'if has("reviewApproved") then (.reviewApproved | tostring) else "false" end' "$f" 2>/dev/null) || after_approved=""
  after_labels=$(retry cr_view "$REPO_GH" "$pr" labels 2>/dev/null) || after_labels=""
  label_present=0
  if printf '%s' "$after_labels" | jq -e '(.labels | type) == "array"' >/dev/null 2>&1 \
    && printf '%s' "$after_labels" | jq -e --arg n "$ap" '[.labels[]?] | index($n)' >/dev/null 2>&1; then
    label_present=1
  fi
  dry_rc=0; dry_out=""
  # A merge-approved label that is still there can be a fresh owner approval added after the real
  # clear, or an old approval the clear failed to remove. Accept it only when the dry run succeeds
  # and reports nothing left to void or clear; a stale or unreadable state stays a skip.
  if [ "$label_present" = 1 ]; then
    dry_out=$("$SF/bin/clear-approval.sh" --dry "$k" "$pr" 2>&1) || dry_rc=$?
  fi
  "$SF/bin/lock.sh" release "pr-$pr"
  # A real clear-approval.sh always exits 0, so confirm the result by reading the claim and the label
  # again: the recorded review must not still be approved and the labels must be readable.
  if [ -z "$after_approved" ] || [ "$after_approved" = true ] \
    || ! printf '%s' "$after_labels" | jq -e '(.labels | type) == "array"' >/dev/null 2>&1; then
    echo "skip $k PR $pr: could not confirm the stale review or approval state was cleared"
    log "$k" remediate "could not confirm the stale review or approval state of PR $pr was cleared, skipping"
    return 1
  fi
  if [ "$label_present" = 1 ] \
    && { [ "$dry_rc" != 0 ] || printf '%s\n' "$dry_out" | grep -qE '^WOULD (void|clear) '; }; then
    echo "skip $k PR $pr: could not confirm the stale review or approval state was cleared"
    log "$k" remediate "could not confirm the stale review or approval state of PR $pr was cleared, skipping"
    return 1
  fi
  if [ "$STAGE" = fix ]; then
    "$SF/bin/claimctl.sh" set-field "$k" staleReviewPending true
    "$SF/bin/claimctl.sh" set-field "$k" staleReviewStartedHead null
    "$SF/bin/claimctl.sh" set-field "$k" staleReviewStartedPr null
  fi
  return 0
}
write_hand_clash_start_record() { # FILE FIX_DISPATCH: record the hand-started clash kind before the review start, keeping the proof
  local f=$1 disp=$2 tmp="$1.tmp.$$"
  if jq --arg disp "$disp" '
    .lastFixRoundKind="clash"
    | (if $disp != "" then .lastFixRoundDispatch=$disp else del(.lastFixRoundDispatch) end)
  ' "$f" > "$tmp" && mv "$tmp" "$f"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}
clear_round_start_record() { # KEY [WRITE_CLASH_RECORD] [FIX_DISPATCH] [REVIEW_HEAD] [PR]: spend the clash proof once the next stage really started
  local k=$1 write_clash=${2:-0} disp=${3:-} head=${4:-} pr=${5:-} update
  lock_claim "$k" || true
  if [ "$CLAIM_LOCKED" = 1 ]; then
    # The shared helper in lib.sh writes the same record bin/review-stage.sh start applies for a
    # script-started request, under the claim lock. Keep lastFixRoundKind and lastFixRoundDispatch
    # until the merge rerun that continues this repair counts the round and spends them in the same
    # write (count_round), and record the head the review just started for.
    apply_round_start_record "$k" "$write_clash" "$disp" "$head" "$pr" || true
    "$SF/bin/claimctl.sh" unlock "$k"
    CLAIM_LOCKED=0
  else
    # The claim lock stayed busy after the review really started: journal the same write the way
    # the other post-start claim updates in this file do, so the next sweep or recovery fold applies
    # it once instead of losing the clash record, the proof spend or the review-start head.
    update=$(round_start_record_update "$write_clash" "$disp" "$head" "$pr")
    if ! write_pending_update "$k" "$update"; then
      echo "warning: could not journal the clash round start record for $k"
      log "$k" remediate "could not journal the clash round start record after the review started: claim lock busy"
    fi
  fi
}
increment_review_retry() { # FILE: add one extraReviewRetries continuation retry
  local f=$1
  jq '.extraReviewRetries=((.extraReviewRetries//0)+1)' "$f" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f"
}
mark_root_cause_handoff_retry() { # FILE: record that the root-cause hand-on has run, so later sweeps apply the round budget
  local f=$1
  jq 'if (.rootCause|type)=="object" then .rootCause.handoffRetry=true else . end' "$f" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f"
}
review_continuation_budget_ok() { # FILE: 0 when extraReviewRetries is below limits.maxRemediationAttempts
  local file=$1 retries max
  retries=$(jq -r '.extraReviewRetries // 0' "$file" 2>/dev/null) || retries=0
  case "$retries" in ''|*[!0-9]*) retries=0;; esac
  max=$(max_remediation_attempts)
  ROUND_LIMIT_KEY=limits.maxRemediationAttempts
  ROUND_USED=$retries
  ROUND_MAX=$max
  [ "$retries" -lt "$max" ]
}
set_label_removal_record() { # KEY FIELD VALUE [PR_OR_NULL] [PRS_JSON_OR_NULL] [LOCK_HELD]: record a pending factory label removal, writing directly when the caller already holds the claim lock, otherwise locking or journaling if the claim lock is busy
  local k=$1 field=$2 value=$3 pr=${4-} prs=${5-} held=${6:-0} locked=0 update rc=0
  if [ "$held" = 1 ]; then
    "$SF/bin/claimctl.sh" set-field "$k" "$field" "$value" || rc=1
    if [ -n "$pr" ]; then "$SF/bin/claimctl.sh" set-field "$k" factoryLabelRemovalPr "$pr" || rc=1; fi
    if [ -n "$prs" ]; then "$SF/bin/claimctl.sh" set-json "$k" factoryLabelRemovalPrs "$prs" || rc=1; fi
    return $rc
  fi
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
record_pending_pr_removal_set() { # KEY NEWLINE_TARGETS [LOCK_HELD]: rewrite the pending pull request removal set, locking or journaling unless the claim lock is already held
  local k=$1 remaining=$2 held=${3:-0} n first prs="" rc=0
  local -a nums
  nums=()
  while IFS= read -r n; do
    [ -n "$n" ] || continue
    [[ "$n" =~ ^[0-9]+$ ]] || continue
    nums+=("$n")
  done <<< "$remaining"
  if [ "${#nums[@]}" = 0 ]; then
    set_label_removal_record "$k" factoryLabelRemovalPrPending false null null "$held"
    return $?
  fi
  first=${nums[0]}
  # Keep the array whenever more than one pull request remains or the record already carried an array, so a set that
  # shrinks to one member still records that member until its own removal succeeds.
  if [ "${#nums[@]}" -gt 1 ] || jq -e '(.factoryLabelRemovalPrs // null) | type == "array"' "$(claim_dir "$k")/state.json" >/dev/null 2>&1; then
    prs=$(printf '%s\n' "${nums[@]}" | jq -sc 'map(tonumber)')
  fi
  if [ -n "$prs" ]; then
    set_label_removal_record "$k" factoryLabelRemovalPrPending true "$first" "$prs" "$held" || rc=1
  else
    set_label_removal_record "$k" factoryLabelRemovalPrPending true "$first" "" "$held" || rc=1
  fi
  return $rc
}
# remove_factory_hold_labels KEY PR [LOCK_HELD]: remove the factory-added needs-human labels from the
# Linear ticket and the pull request and clear their pending removal records, as a confirmed fix start
# or a finished root-cause step handing the claim to review or the merge queue must do. Uses the
# loop's current label flags; records a pending removal on any failure and returns 1 when one failed.
remove_factory_hold_labels() { # KEY PR [LOCK_HELD]
  local k=$1 pr=$2 held=${3:-0} state failed=0 pr_record_other remaining primary union
  state="$(claim_dir "$k")/state.json"
  if [ "$TICKET_NEEDS_HUMAN" = 1 ] && [ "$TICKET_LABEL_RETRIED" = 0 ]; then
    TICKET_LABEL_RETRIED=1
    if retry orca linear label remove "$k" --label needs-human >/dev/null 2>&1; then
      log "$k" remediate "removed factory-added needs-human label from $k while restarting PR $pr"
      set_label_removal_record "$k" factoryLabelRemovalTicketPending false "" "" "$held" || true
      TICKET_NEEDS_HUMAN=0
    else
      echo "warning: failed to remove factory-added needs-human label from $k"
      log "$k" remediate "failed to remove factory-added needs-human label from $k for PR $pr"
      if ! set_label_removal_record "$k" factoryLabelRemovalTicketPending true "" "" "$held"; then
        log "$k" remediate "could not record pending factory label removal for $k"
      fi
      failed=1
    fi
  fi
  if [ "$PR_NEEDS_HUMAN" = 1 ] && [ "$PR_LABEL_RETRIED_PR" != "$pr" ]; then
    PR_LABEL_RETRIED_PR=$pr
    # A pending removal record can name another open pull request on the same branch, so only touch the record when it
    # is this pull request's own (or absent); a retry for another pull request does not skip this removal.
    pr_record_other=0
    if jq -e --arg pr "$pr" '(.factoryLabelRemovalPrPending == true) and (((.factoryLabelRemovalPr // "") | tostring) as $p | ($p | test("^[0-9]+$")) and ($p != $pr))' "$state" >/dev/null 2>&1; then
      pr_record_other=1
    fi
    if retry cr_label_remove "$REPO_GH" "$pr" needs-human >/dev/null 2>&1; then
      log "$k" remediate "removed factory-added needs-human label from PR $pr while restarting"
      if [ "$(jq -r '.factoryLabelRemovalPrPending // false' "$state" 2>/dev/null)" = true ]; then
        remaining=$(pending_pr_targets "$state" "$pr")
        if printf '%s\n' "$remaining" | grep -qx -- "$pr"; then
          remaining=$(printf '%s\n' "$remaining" | grep -vx -- "$pr" || true)
          if ! record_pending_pr_removal_set "$k" "$remaining" "$held"; then
            log "$k" remediate "could not update the pending factory label removal record after removing PR $pr from the pending set"
          fi
        fi
      fi
      PR_NEEDS_HUMAN=0
    else
      echo "warning: failed to remove factory-added needs-human label from PR $pr"
      log "$k" remediate "failed to remove factory-added needs-human label from PR $pr"
      if [ "$pr_record_other" = 1 ]; then
        log "$k" remediate "kept pending factory pull request label removal record for another pull request; failed to record PR $pr"
        primary=$(jq -r '.factoryLabelRemovalPr // empty' "$state" 2>/dev/null)
        union=$(jq -c --argjson cur "$pr" --arg primary "$primary" '
          (if ($primary | test("^[0-9]+$")) then [($primary | tonumber)] else [] end)
          + ((.factoryLabelRemovalPrs // []) | if type == "array" then . else [] end)
          + [$cur]
          | map(select(type == "number" or ((tostring | test("^[0-9]+$")))))
          | map(tonumber) | unique | sort
        ' "$state" 2>/dev/null)
        if [ -z "$union" ] || ! set_label_removal_record "$k" factoryLabelRemovalPrPending true "$primary" "$union" "$held"; then
          log "$k" remediate "could not record pending factory label removal for PR $pr"
        else
          log "$k" remediate "added PR $pr to the pending factory pull request label removal set for $k"
        fi
      elif ! set_label_removal_record "$k" factoryLabelRemovalPrPending true "$pr" "" "$held"; then
        log "$k" remediate "could not record pending factory label removal for PR $pr"
      fi
      failed=1
    fi
  fi
  return $failed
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
    PENDING_REVIEW=$(jq -s 'map(.extraReviewRoundsDelta // 0) | add // 0' "${files[@]}" 2>/dev/null) || PENDING_REVIEW=0
    return 0
  fi
  fold_pending_updates "$dir" "$F"
}
# ask_owner KEY PR BLOCKER LIMIT_KEY USED MAX [KIND]
# Record the escalation as complete only after both Linear notifications succeed. Each write keeps its own pending
# flag, so a temporary Linear outage retries the unfinished part on the next sweep without a duplicate label or comment.
# The blocker text is persisted (ownerAskBlocker), the limit key (ownerAskLimitKey) and the round kind (ownerAskKind)
# so a later sweep that only needs to retry a pending notification sends the same text and names the same limit and
# counter without redoing blocker detection. KIND is real, clash, review or review-retry; a caller without KIND uses
# the limit key mapping.
ask_owner() {
  local k=$1 pr=$2 blocker=$3 limit_key=$4 used=$5 max=$6 kind=${7:-} url lp cp label limit_desc
  if [ -z "$kind" ]; then
    case "$limit_key" in
      limits.maxClashRounds) kind=clash;;
      limits.autoExtraReviewRounds) kind=review;;
      *) kind=real;;
    esac
  fi
  case "$kind" in
    clash) label="base branch repair rounds";;
    review) label="extra review rounds";;
    review-retry) label="extra review round retries";;
    *) label="fix rounds";;
  esac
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
  "$SF/bin/claimctl.sh" set-field "$k" ownerAskKind "$kind"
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
  if draft_during_qa; then
    is_draft "$REPO_GH" "$PR"; DRAFT_RC=$?
    if [ "$DRAFT_RC" = 0 ]; then
      echo "skip $K PR $PR: draft pull request is still in QA"
      [ "$DRY" = 1 ] || log "$K" remediate "skipped draft pull request PR $PR (draftDuringQa)"
      unlock_claim; continue
    elif [ "$DRAFT_RC" = 2 ]; then
      echo "skip $K PR $PR: could not read whether the pull request is a draft"
      [ "$DRY" = 1 ] || log "$K" remediate "could not read whether PR $PR is a draft, skipping"
      unlock_claim; continue
    fi
  fi
  if lead_handoff_waiting "$F"; then
    HANDOFF_D=$(jq -r '.dispatchId // empty' "$F" 2>/dev/null)
    echo "skip $K PR $PR: script-started worker $HANDOFF_D is waiting for a session handoff"
    [ "$DRY" = 1 ] || log "$K" remediate "skip: script-started worker $HANDOFF_D is waiting for a session handoff for PR $PR, no round charged"
    unlock_claim; continue
  fi
  PENDING_ATTEMPTS=0
  PENDING_CLASH=0
  PENDING_REVIEW=0
  if ! reconcile_pending_updates "$K"; then
    echo "skip $K PR $PR: could not reconcile pending fix updates"
    log "$K" remediate "could not reconcile pending fix updates for PR $PR, skipping"
    unlock_claim; continue
  fi
  # A fix start whose bin/run.sh recorded a dispatch (exit 0, or exit 7 with a dispatch in the
  # response) moves the claim with claimctl.sh set-stage, which drops the startInProgress mark on the
  # spot; if the sweep that called bin/run.sh died before applying the fixStartPending bookkeeping
  # (the confirmed-start path below never ran), no mark is ever left for a later probe to resolve.
  # dispatchStage alone is not enough to tell that this particular pending field's start really
  # happened: it can still read fix from an earlier round even when this attempt never reached
  # bin/run.sh, or bin/run.sh never recorded a dispatch, so the field and dispatchStage are both
  # stale leftovers. fixStartPending.priorDispatchId is the dispatchId the claim had before this
  # attempt; applying is only safe once the claim's dispatchId has actually moved on from that
  # value, with no mark, and with dispatchStage fix. The same dispatchId and no mark instead means
  # nothing ever started for this field: drop it and charge nothing.
  if [ "$DRY" = 0 ] && jq -e '(.fixStartPending | type) == "object" and (has("startInProgress") | not)' "$F" >/dev/null 2>&1; then
    if jq -e '(.dispatchStage // "") == "fix" and (.dispatchId // "") != (.fixStartPending.priorDispatchId // "")' "$F" >/dev/null 2>&1; then
      apply_fix_start_update "$K" fix
      log "$K" remediate "applied the pending fix start bookkeeping for PR $PR left behind by an earlier confirmed start"
    else
      clear_fix_start_update "$K"
      log "$K" remediate "dropped a pending fix start bookkeeping for PR $PR left behind by an attempt that never started a worker"
    fi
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
  # A claim waiting for automated reviews is owned by bin/watchdog.sh (it reruns bin/merge.sh on each sweep to
  # recheck whether the reviews settled, or to park on timeout, with the deadline pinned per head), the same
  # exemption bin/recover.sh applies: without it, a merge.sh this sweep itself started in the background (the
  # continue-merge-queue step below) that is still waiting leaves the claim at stage fix, so the next sweep
  # reruns merge.sh again, charges another attempt and eventually asks the owner while the wait still runs.
  if [ -n "$(jq -r '.reviewWaitUntil // empty' "$F")" ]; then
    echo "skip $K PR $PR: waiting for automated reviews (the watchdog handles it)"
    unlock_claim; continue
  fi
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
    PENDING_REVIEW=0
  elif [ -n "$(jq -r '.ownerAskedAt // empty' "$F")" ]; then
    echo "report $K PR $PR: already with the owner"; unlock_claim; continue
  fi
  D=$(jq -r '.dispatchId // empty' "$F")
  if [ -n "$D" ]; then
    worker_live_chain "$D"; WLC_RC=$?
    if [ "$WLC_RC" = 0 ]; then
      claim_follow_dispatch "$K" "$D" "${SF_CHAIN_DISPATCH:-$D}" "$DRY"
      echo "report $K PR $PR: worker $D is live or its status could not be confirmed"; unlock_claim; continue
    fi
    if [ "$WLC_RC" = 1 ] && [ "${WORKER_GONE:-0}" = 1 ]; then
      # Keep the behaviour from before handedOnTo: a dispatch Orca reports as not found is never
      # treated as confirmed settled here, so no second fix worker starts for it.
      echo "report $K PR $PR: worker $D is live or its status could not be confirmed"; unlock_claim; continue
    fi
    if [ "$WLC_RC" = 2 ]; then
      echo "report $K PR $PR: worker $D is live or its status could not be confirmed (chain could not be read)"
      log "$K" remediate "worker $D chain could not be read (failed read, loop or hop cap), skipping PR $PR"
      unlock_claim; continue
    fi
  fi
  # Resolve a start-in-progress mark before taking the per-PR lock or starting anything: adopt a
  # live worker, wait while Orca cannot be read, or clear the mark and continue when none is there.
  start_mark_probe "$K"
  case "$SF_START_PROBE" in
    live)
      ADOPT_STAGE=$SF_START_PROBE_STAGE
      if [ "$DRY" = 1 ]; then
        echo "WOULD adopt $K PR $PR at $ADOPT_STAGE: live dispatch $SF_START_PROBE_DISPATCH found for a start in progress"
        unlock_claim; continue
      fi
      ADOPT_RELEASE_REASON=$(jq -r '.factoryReleaseReason // empty' "$F" 2>/dev/null) || ADOPT_RELEASE_REASON=""
      apply_fix_start_update "$K" "$ADOPT_STAGE" "$SF_START_PROBE_DISPATCH"
      if "$SF/bin/claimctl.sh" set-stage "$K" "$ADOPT_STAGE" "$SF_START_PROBE_DISPATCH"; then
        if [ "$ADOPT_STAGE" = root-cause ] && [ -n "$ADOPT_RELEASE_REASON" ]; then
          "$SF/bin/claimctl.sh" set-field "$K" factoryReleaseReason "$ADOPT_RELEASE_REASON"
        fi
        log "$K" remediate "adopted dispatch $SF_START_PROBE_DISPATCH for stage $ADOPT_STAGE start in progress at PR $PR; no second worker started"
        echo "skip $K PR $PR: adopted dispatch $SF_START_PROBE_DISPATCH for stage $ADOPT_STAGE start in progress; no second worker started"
      else
        log "$K" remediate "could not adopt live dispatch $SF_START_PROBE_DISPATCH for PR $PR, skipping"
        echo "skip $K PR $PR: could not adopt live dispatch $SF_START_PROBE_DISPATCH"
      fi
      unlock_claim; continue;;
    unreadable)
      if [ "$DRY" = 1 ]; then
        echo "WOULD keep $K PR $PR: start in progress and Orca could not be read"
        unlock_claim; continue
      fi
      log "$K" remediate "start in progress for PR $PR and Orca could not be read; starting nothing"
      echo "skip $K PR $PR: start in progress and Orca could not be read; starting nothing"
      unlock_claim; continue;;
    none)
      if [ "$SF_START_PROBE_MARK" = 1 ] && [ "$DRY" = 0 ]; then
        "$SF/bin/claimctl.sh" set-field "$K" startInProgress null
        clear_fix_start_update "$K"
      fi;;
  esac
  if "$SF/bin/lock.sh" show "pr-$PR" >/dev/null 2>&1; then
    echo "report $K PR $PR: the pr-$PR lock is held"; unlock_claim; continue
  fi
  if [ "$(jq -r '.ownerAskLabelPending // false' "$F")" = true ] || [ "$(jq -r '.ownerAskCommentPending // false' "$F")" = true ]; then
    # A notification from an earlier ask_owner call that only partly succeeded (the needs-human label
    # went through but the comment did not, or the reverse) must be retried here, before the Linear
    # ticket label is read below: once the label is on, that read alone would hold the ticket forever
    # without ever finishing the comment. Still never starts a worker for a held ticket.
    PENDING_LIMIT_KEY=$(jq -r '.ownerAskLimitKey // "limits.maxRemediationAttempts"' "$F" 2>/dev/null)
    PENDING_KIND=$(jq -r '.ownerAskKind // empty' "$F" 2>/dev/null) || PENDING_KIND=""
    if [ "$PENDING_KIND" != clash ] && [ "$PENDING_KIND" != review ] && [ "$PENDING_KIND" != review-retry ] && [ "$PENDING_KIND" != real ]; then
      if [ "$PENDING_LIMIT_KEY" = limits.maxClashRounds ]; then PENDING_KIND=clash
      elif [ "$PENDING_LIMIT_KEY" = limits.autoExtraReviewRounds ]; then PENDING_KIND=review
      else PENDING_KIND=real; fi
    fi
    if [ "$PENDING_KIND" = clash ]; then
      PENDING_EXTRA=$PENDING_CLASH
      round_budget_ok "$F" clash "$PENDING_EXTRA" || true
    elif [ "$PENDING_KIND" = review ]; then
      PENDING_EXTRA=$PENDING_REVIEW
      round_budget_ok "$F" review "$PENDING_EXTRA" || true
    elif [ "$PENDING_KIND" = review-retry ]; then
      PENDING_EXTRA=$PENDING_REVIEW
      review_continuation_budget_ok "$F" || true
    else
      PENDING_EXTRA=$PENDING_ATTEMPTS
      round_budget_ok "$F" real "$PENDING_EXTRA" || true
    fi
    ask_owner "$K" "$PR" "$(jq -r '.ownerAskBlocker // empty' "$F")" "$ROUND_LIMIT_KEY" "$ROUND_USED" "$ROUND_MAX" "$PENDING_KIND"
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
  # stays unhandled so the next sweep retries it, or asks the owner once real-problem attempts are used up. A stale-review fix is
  # treated as complete the same way: staleReviewPending and its recorded start head stay until the head moves.
  PENDING_CR=$(jq -r '.pendingChangesRequested // empty' "$F")
  PENDING_CR_HEAD=$(jq -r '.pendingChangesRequestedHead // empty' "$F")
  PENDING_CR_PR=$(jq -r '.pendingChangesRequestedPr // empty' "$F")
  STALE_PENDING=$(jq -r '.staleReviewPending // false' "$F")
  PENDING_STALE_HEAD=$(jq -r '.pendingStaleReviewHead // empty' "$F")
  PENDING_STALE_PR=$(jq -r '.pendingStaleReviewPr // empty' "$F")
  STALE_STARTED_HEAD=$(jq -r '.staleReviewStartedHead // empty' "$F")
  STALE_STARTED_PR=$(jq -r '.staleReviewStartedPr // empty' "$F")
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
  STALE_STARTED_ACTIVE=0
  if [ "$STALE_PENDING" = true ] && [ -n "$STALE_STARTED_HEAD" ] && { [ -z "$STALE_STARTED_PR" ] || [ "$STALE_STARTED_PR" = "$PR" ]; }; then
    STALE_STARTED_ACTIVE=1
  fi
  PR_HEAD=""
  if [ "$PENDING_CR_ACTIVE" = 1 ] || [ "$PENDING_STALE_ACTIVE" = 1 ] || [ "$STALE_STARTED_ACTIVE" = 1 ]; then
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
  # The stale flag that a finished clash repair sets at stage fix must not count as a blocker once
  # the review for that same head really started, until that review has a verdict. A new head after
  # the review started, or a stale approval with no running review, keeps today's real blocker.
  if [ "$STALE_STARTED_ACTIVE" = 1 ] && [ "$PR_HEAD" = "$STALE_STARTED_HEAD" ]; then
    STALE_RUNNING=0
    SR_ROUTE=$(jq -r '.reviewRoute // empty' "$F")
    SR_BOT_HEAD=$(jq -r '.botHead // empty' "$F")
    SR_BOT_REPLY=$(jq -r '.botReplyAt // empty' "$F")
    SR_POSTED=$(jq -r '.reviewPostedHead // empty' "$F")
    SR_APPROVED=$(jq -r '.reviewApproved // false' "$F")
    SR_DSTAGE=$(jq -r '.dispatchStage // empty' "$F")
    SR_DISP=$(jq -r '.dispatchId // empty' "$F")
    if [ "$SR_ROUTE" = bot ]; then
      if [ "$SR_BOT_HEAD" = "$PR_HEAD" ] && [ -z "$SR_BOT_REPLY" ]; then STALE_RUNNING=1; fi
    elif [ "$STAGE" = review ] && [ "$SR_DSTAGE" = review ] && [ -n "$SR_DISP" ]; then
      STALE_RUNNING=1
    fi
    if [ "$SR_APPROVED" = true ] || [ "$SR_POSTED" = "$PR_HEAD" ]; then STALE_RUNNING=0; fi
    if [ "$STALE_RUNNING" = 1 ]; then
      echo "skip $K PR $PR: review for head ${PR_HEAD:0:7} is running, waiting for its verdict before judging the stale review flag"
      [ "$DRY" = 1 ] || log "$K" remediate "review for PR $PR head ${PR_HEAD:0:7} is running, waiting for its verdict before judging the stale review flag"
      unlock_claim; continue
    fi
  fi
  if [ "$PENDING_STALE_ACTIVE" = 1 ] && [ "$PR_HEAD" != "$PENDING_STALE_HEAD" ]; then
    STALE_PENDING=false
    PENDING_STALE_HEAD=""
    PENDING_STALE_PR=""
    if [ "$DRY" = 0 ]; then
      "$SF/bin/claimctl.sh" set-field "$K" staleReviewPending false
      "$SF/bin/claimctl.sh" set-field "$K" pendingStaleReviewHead null
      "$SF/bin/claimctl.sh" set-field "$K" pendingStaleReviewPr null
      "$SF/bin/claimctl.sh" set-field "$K" staleReviewStartedHead null
      "$SF/bin/claimctl.sh" set-field "$K" staleReviewStartedPr null
      log "$K" remediate "stale review fix for PR $PR verified after head moved"
    fi
  elif [ "$STALE_PENDING" != true ] && { [ -n "$PENDING_STALE_HEAD" ] || [ -n "$PENDING_STALE_PR" ] || [ -n "$STALE_STARTED_HEAD" ] || [ -n "$STALE_STARTED_PR" ]; }; then
    # The flag was cleared elsewhere (for example bin/review-comment.sh posted a fresh factory review): drop the
    # leftover marker without needing a forge read.
    PENDING_STALE_HEAD=""
    PENDING_STALE_PR=""
    STALE_STARTED_HEAD=""
    STALE_STARTED_PR=""
    STALE_STARTED_ACTIVE=0
    if [ "$DRY" = 0 ]; then
      "$SF/bin/claimctl.sh" set-field "$K" pendingStaleReviewHead null
      "$SF/bin/claimctl.sh" set-field "$K" pendingStaleReviewPr null
      "$SF/bin/claimctl.sh" set-field "$K" staleReviewStartedHead null
      "$SF/bin/claimctl.sh" set-field "$K" staleReviewStartedPr null
    fi
  fi
  # Blockers, cheapest and most specific first; failing CI is read further down, but only at stage fix
  # (bin/recover.sh and the ci_failed event own it at every other stage). When the base branch conflict is the only
  # blocker, the round is a real-problem round when review_rounds_real finds a malformed review record, or an open
  # blocking review finding for this pull request while the latest recorded round is not APPROVED. It is also real
  # when the required checks fail or cannot be read, unless base_clash_proof proves a base-only update caused it;
  # a conflict together with unaddressed factory review findings is real. Pending checks are not a failure, and
  # neither an open review finding nor a failed check ever becomes a blocker or a trigger on its own.
  BLOCKERS=()
  HAS_CLASH=0
  HAS_NON_CLASH=0
  HAS_STALE=0
  STALE_CLASH_REVIEW=0
  HAS_REVIEW=0
  HAS_NON_REVIEW=0
  RB_RC=0
  review_blockers_read "$F" "$PR" "$PENDING_HANDLED_CR" || RB_RC=$?
  if [ "$RB_RC" -ne 0 ]; then
    if [ "$RB_RC" = 2 ]; then RB_WHAT="the unresolved review threads"; else RB_WHAT="the changes-requested reviews"; fi
    echo "skip $K PR $PR: could not read $RB_WHAT"
    log "$K" remediate "could not read $RB_WHAT of PR $PR, skipping"
    unlock_claim; continue
  fi
  if [ "$REVIEW_THREADS" -gt 0 ]; then
    BLOCKERS+=("$REVIEW_THREADS unresolved review thread(s)")
    HAS_NON_CLASH=1
    HAS_REVIEW=1
    HAS_NON_REVIEW=1
  fi
  MERGEABLE=$(printf '%s' "$ROW" | jq -r '.mergeable // empty')
  if [ "$MERGEABLE" = conflict ]; then
    BLOCKERS+=("a conflict with the base branch")
    HAS_CLASH=1
    HAS_NON_REVIEW=1
  fi
  if [ "$CR_UNHANDLED" = 1 ]; then
    BLOCKERS+=("changes requested by $CR_BLOCKED_BY")
    HAS_NON_CLASH=1
    HAS_REVIEW=1
    HAS_NON_REVIEW=1
  fi
  # Always detect with --dry: never let blocker detection mutate PR labels or the claim before the round cap, the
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
      "$SF/bin/claimctl.sh" set-field "$K" staleReviewStartedHead null
      "$SF/bin/claimctl.sh" set-field "$K" staleReviewStartedPr null
      log "$K" remediate "stale review record complete for PR $PR: factory review and owner approval current"
    fi
  fi
  STALE_INVOLVED=0
  if [ "$STALE_BLOCK" = 1 ] || [ "$STALE_PENDING" = true ]; then
    BLOCKERS+=("a stale factory review or owner approval after a head change")
    STALE_INVOLVED=1
    HAS_STALE=1
    HAS_NON_REVIEW=1
  fi
  # Failing required checks are a fixable blocker only at stage fix with no live worker (every other
  # stage still leaves CI failures alone, as today: bin/recover.sh and the ci_failed event own them there).
  # Judged through checks_by_name/checks_ok (bin/checks.sh), the same per-name, newest-run-wins rule
  # bin/merge.sh and bin/merge-queue.sh already judge CI through, instead of tallying raw rows here: a raw
  # tally counts every row regardless of CHECKS_RE, and an older failed run next to a newer passing one on
  # the same name as two separate rows, so a check that failed and then passed on a rerun, or one that is
  # not required at all, could start a fix worker with nothing to fix.
  # Only "fail" is a fixable blocker: bin/forge-github.sh maps SKIPPED, NEUTRAL, ACTION_REQUIRED and STALE
  # to "other", and bin/forge-gitlab.sh maps a manual or skipped job to it the same way, none of them
  # something a fix worker can repair, and "other" also covers conflicting or unordered runs checks_by_name
  # cannot resolve to one state; a fix worker started for "other" alone would have nothing to fix. "pending"
  # and "queued" are both still running, the same as bin/merge.sh's own wait.
  CHECKS_FAILED_NAMES=""
  CHECKS_OTHER_NAMES=""
  CHECKS_RUNNING_COUNT=0
  CHECKS_READ_FAILED=0
  # Read the required checks at every stage before choosing the round kind: a failed or unreadable
  # read is never an extra review round (F1). Failing checks stay a fixable blocker only at stage fix.
  if [ -z "$CHECKS_RE" ] || [[ ! "$REQUIRED_COUNT" =~ ^[1-9][0-9]*$ ]]; then
    CHECKS_READ_FAILED=1
  else
    CHECKS_RAW=$(retry cr_checks "$REPO_GH" "$PR" 2>/dev/null); CHECKS_RC=$?
    if [ "$CHECKS_RC" -eq 3 ]; then
      CHECKS_FAILED_NAMES="the pipeline ended with no required check able to make progress"
    elif [ "$CHECKS_RC" -ne 0 ] || ! printf '%s' "$CHECKS_RAW" | jq -e 'type=="array"' >/dev/null 2>&1; then
      CHECKS_READ_FAILED=1
    else
      CHECKS_LINES=$(printf '%s' "$CHECKS_RAW" | checks_by_name) || CHECKS_READ_FAILED=1
      if [ "$CHECKS_READ_FAILED" = 0 ]; then
        CHECKS_FAILED_NAMES=$(printf '%s\n' "$CHECKS_LINES" | awk -F'\t' '$1=="fail"{if (n++) printf ", "; printf "%s", $2} END{print ""}' 2>/dev/null) || CHECKS_READ_FAILED=1
      fi
      if [ "$CHECKS_READ_FAILED" = 0 ]; then
        CHECKS_OTHER_NAMES=$(printf '%s\n' "$CHECKS_LINES" | awk -F'\t' '$1=="other"{if (n++) printf ", "; printf "%s", $2} END{print ""}' 2>/dev/null) || CHECKS_READ_FAILED=1
      fi
      if [ "$CHECKS_READ_FAILED" = 0 ] && [ -z "$CHECKS_FAILED_NAMES" ] && [ -z "$CHECKS_OTHER_NAMES" ] && ! checks_ok "$CHECKS_LINES"; then
        CHECKS_RUNNING_COUNT=$(printf '%s\n' "$CHECKS_LINES" | awk -F'\t' '$1=="pending" || $1=="queued"' | wc -l | tr -d ' ')
        if [ "$CHECKS_RUNNING_COUNT" = 0 ]; then
          CHECKS_SEEN=$(printf '%s\n' "$CHECKS_LINES" | grep -c . || true)
          CHECKS_RUNNING_COUNT=$(( REQUIRED_COUNT > CHECKS_SEEN ? REQUIRED_COUNT - CHECKS_SEEN : 1 ))
        fi
      fi
    fi
  fi
  if [ "$STAGE" = fix ] && [ "$CHECKS_READ_FAILED" = 1 ]; then
    echo "skip $K PR $PR: could not read the required checks"
    log "$K" remediate "could not read the required checks of PR $PR, skipping"
    unlock_claim; continue
  fi
  if [ "$CHECKS_READ_FAILED" = 1 ]; then
    HAS_NON_REVIEW=1
  elif [ -n "$CHECKS_FAILED_NAMES" ]; then
    if [ "$STAGE" = fix ]; then
      BLOCKERS+=("failing required checks: $CHECKS_FAILED_NAMES")
    fi
    HAS_NON_REVIEW=1
  fi
  # A factory review's CHANGES_REQUESTED findings are posted as a plain PR comment, never a forge review state or a
  # thread, so a fix started for them that died before pushing (killed before recording its own dispatch, or clearly
  # failed) leaves no other blocker here: the head is unchanged from the one reviewPostedHead and reviewApproved
  # false already name, so the fix was never really addressed. Comparing the current head against those two claim
  # fields (no push since that verdict) catches it without an extra review thread or review-state read.
  CUR_HEAD=$(retry cr_view "$REPO_GH" "$PR" headSha 2>/dev/null | jq -r '.headSha // empty' 2>/dev/null)
  if [ -z "$CUR_HEAD" ]; then
    echo "skip $K PR $PR: could not read the PR head"
    log "$K" remediate "could not read the head of PR $PR, skipping"
    unlock_claim; continue
  fi
  RPHEAD_UNADDRESSED=$(jq -r '.reviewPostedHead // empty' "$F")
  # Only stage fix or review can show this exact pattern honestly (a fix that died before pushing,
  # or a finished fix nobody moved on): any other stage reading it would mean something else went
  # wrong, and yanking a merge-queue claim back to fix on that reading would do more harm than good.
  if { [ "$STAGE" = fix ] || [ "$STAGE" = review ]; } && [ "$(jq -r '.reviewApproved // false' "$F")" = false ] && [ -n "$RPHEAD_UNADDRESSED" ] && [ "$RPHEAD_UNADDRESSED" = "$CUR_HEAD" ]; then
    # A finished fix (every then-open finding answered through bin/findings.sh check, whatever the
    # answers were, even "not fixed - <why>" with nothing pushed) must go on to a re-review, not be
    # mistaken for a fix that died before pushing: both leave the head unchanged, so only the
    # claim's own recorded fix dispatch and its confirmed outcome tell them apart, never the head
    # alone. dispatchStage names the stage the claim's own dispatchId was actually started for,
    # which can still read review, or an earlier fix, when this round's own fix start was killed
    # before it recorded its own dispatch, so a settled outcome only counts here when dispatchStage
    # also reads fix. bin/findings.sh record resets a finding's answer to null every time it reopens
    # or repeats it, and check only ever writes a real answer for every then-open finding in one
    # atomic pass, never a partial one, so requiring every currently open finding to carry a
    # non-null answer can never be fooled by one stale answer left on a finding this round never
    # touched: a finding this round actually opened or reopened still reads null until check runs.
    # check is a separate, later step that the chat starting the fix dispatch does not always reach
    # (it can end before anyone runs it), so an answered set is sufficient but not required: a
    # succeeded dispatch that completed after this round's review was posted (reviewPostedAt) has
    # finished for it either way, answers recorded or not, since nothing else could have run since;
    # one that completed at or before that time is an earlier, unrelated dispatch, so only fresh
    # answers count there, same as before.
    FIX_FINISHED=0; TIME_UNKNOWN=0
    if [ "$STAGE" = fix ] && [ -n "$D" ] && [ "$(jq -r '.dispatchStage // empty' "$F")" = fix ]; then
      worker_chain_fields "$D"; CF_RC=$?
      if [ "$CF_RC" != 0 ] || [ "${WORKER_GONE:-0}" = 1 ]; then
        echo "skip $K PR $PR: could not confirm the outcome of fix dispatch $D"
        log "$K" remediate "could not confirm the outcome of fix dispatch $D for PR $PR, skipping"
        unlock_claim; continue
      fi
      if [ "$WORKER_STATE" = succeeded ]; then
        OPEN_UNANSWERED=1
        if jq -e '(.reviewRounds|type)=="object" and (.reviewRounds.findings|type)=="array"' "$F" >/dev/null 2>&1; then
          OPEN_UNANSWERED=$(jq -r '[.reviewRounds.findings[] | select(.status == "open" and ((.answer // null) == null))] | length' "$F" 2>/dev/null)
          [[ "$OPEN_UNANSWERED" =~ ^[0-9]+$ ]] || OPEN_UNANSWERED=1
        fi
        if [ "$OPEN_UNANSWERED" = 0 ]; then
          FIX_FINISHED=1
        else
          RPAT=$(jq -r '.reviewPostedAt // empty' "$F")
          WC_EPOCH=$(ts_to_epoch "$WORKER_COMPLETED" 2>/dev/null) || WC_EPOCH=""
          RP_EPOCH=$(ts_to_epoch "$RPAT" 2>/dev/null) || RP_EPOCH=""
          if [ -n "$WC_EPOCH" ] && [ -n "$RP_EPOCH" ]; then
            [ "$WC_EPOCH" -gt "$RP_EPOCH" ] && FIX_FINISHED=1
          else
            TIME_UNKNOWN=1
          fi
        fi
      fi
    fi
    if [ "$TIME_UNKNOWN" = 1 ]; then
      echo "skip $K PR $PR: could not confirm whether fix dispatch $D finished before or after the posted review"
      log "$K" remediate "could not confirm whether fix dispatch $D for PR $PR finished before or after the posted review, skipping"
      unlock_claim; continue
    fi
    if [ "$FIX_FINISHED" = 0 ]; then
      BLOCKERS+=("unaddressed factory review findings for the current head")
      HAS_NON_CLASH=1
      HAS_REVIEW=1
    fi
  fi
  # A stale factory review or owner approval that follows a finished clash repair is not a real problem:
  # the clash fix changed the pull request's own diff, so a lone stale blocker moves on to a fresh review on
  # the clash counter through the finished-fix path instead of asking the owner at the real-problem limit.
  # Any other stale case keeps today's real-problem classification.
  if [ "$HAS_STALE" = 1 ]; then
    STALE_CLASH_ROUND=0
    if [ "$STAGE" = fix ] && ! review_rounds_real "$F" "$PR" "$CUR_HEAD"; then
      if [ "$(finished_fix_round_kind "$F")" = clash ] || hand_clash_round "$F" "$REPO_GH" "$CUR_HEAD"; then
        STALE_CLASH_ROUND=1
      fi
    fi
    if [ "$STALE_CLASH_ROUND" = 1 ] && [ "${#BLOCKERS[@]}" -eq 1 ]; then
      BLOCKERS=()
      STALE_CLASH_REVIEW=1
    else
      HAS_NON_CLASH=1
    fi
  fi
  # One automatic rerun of failed Mac or Linux test groups per commit: at stage fix with no live worker, when the
  # failing required checks are the only blocker, ask the helper whether to request it, wait for it or skip while it
  # is in flight. A rerun never counts a round or starts a worker; a stale in-flight entry follows today's path.
  if [ "$STAGE" = fix ] && [ -n "$CUR_HEAD" ]; then
    # shellcheck disable=SC2034 # read by bin/test-rerun.sh
    TR_PRS_JSON="[$PR]"
    # shellcheck disable=SC2034 # read by bin/test-rerun.sh
    TR_PR=$PR
    TR_POLL=""
    if [ "$DRY" != 1 ]; then TR_POLL=$(test_rerun_poll "$K" "$REPO_GH" "$CUR_HEAD" 2>/dev/null) || TR_POLL=""; fi
    # A poll can save a pass for a run whose old failure row was read before it. Re-read the required checks and treat
    # that check as pending until its fresh row catches up, so the stale failure snapshot cannot start a repair round.
    if [ -n "$TR_POLL" ] && printf '%s\n' "$TR_POLL" | grep -q $'^passed\t'; then
      TR_OLD_FAILED="$CHECKS_FAILED_NAMES"
      CHECKS_FAILED_NAMES=""
      CHECKS_OTHER_NAMES=""
      CHECKS_RUNNING_COUNT=0
      CHECKS_READ_FAILED=0
      if [ -z "$CHECKS_RE" ] || [[ ! "$REQUIRED_COUNT" =~ ^[1-9][0-9]*$ ]]; then
        CHECKS_READ_FAILED=1
      else
        CHECKS_RAW=$(retry cr_checks "$REPO_GH" "$PR" 2>/dev/null); CHECKS_RC=$?
        if [ "$CHECKS_RC" -eq 3 ]; then
          CHECKS_FAILED_NAMES="the pipeline ended with no required check able to make progress"
        elif [ "$CHECKS_RC" -ne 0 ] || ! printf '%s' "$CHECKS_RAW" | jq -e 'type=="array"' >/dev/null 2>&1; then
          CHECKS_READ_FAILED=1
        else
          CHECKS_LINES=$(printf '%s' "$CHECKS_RAW" | checks_by_name) || CHECKS_READ_FAILED=1
          if [ "$CHECKS_READ_FAILED" = 0 ]; then
            CHECKS_LINES=$(apply_test_rerun_poll "$CHECKS_LINES" "$TR_POLL")
            CHECKS_FAILED_NAMES=$(printf '%s\n' "$CHECKS_LINES" | awk -F'\t' '$1=="fail"{if (n++) printf ", "; printf "%s", $2} END{print ""}' 2>/dev/null) || CHECKS_READ_FAILED=1
          fi
          if [ "$CHECKS_READ_FAILED" = 0 ]; then
            CHECKS_OTHER_NAMES=$(printf '%s\n' "$CHECKS_LINES" | awk -F'\t' '$1=="other"{if (n++) printf ", "; printf "%s", $2} END{print ""}' 2>/dev/null) || CHECKS_READ_FAILED=1
          fi
          if [ "$CHECKS_READ_FAILED" = 0 ] && [ -z "$CHECKS_FAILED_NAMES" ] && [ -z "$CHECKS_OTHER_NAMES" ] && ! checks_ok "$CHECKS_LINES"; then
            CHECKS_RUNNING_COUNT=$(printf '%s\n' "$CHECKS_LINES" | awk -F'\t' '$1=="pending" || $1=="queued"' | wc -l | tr -d ' ')
            if [ "$CHECKS_RUNNING_COUNT" = 0 ]; then
              CHECKS_SEEN=$(printf '%s\n' "$CHECKS_LINES" | grep -c . || true)
              CHECKS_RUNNING_COUNT=$(( REQUIRED_COUNT > CHECKS_SEEN ? REQUIRED_COUNT - CHECKS_SEEN : 1 ))
            fi
          fi
        fi
      fi
      if [ "$CHECKS_READ_FAILED" = 1 ]; then
        echo "skip $K PR $PR: could not read the required checks"
        log "$K" remediate "could not read the required checks of PR $PR, skipping"
        unlock_claim; continue
      fi
      if [ -n "$TR_OLD_FAILED" ]; then
        TR_NEW_BLOCKERS=()
        for TR_BLOCKER in "${BLOCKERS[@]}"; do
          [ "$TR_BLOCKER" = "failing required checks: $TR_OLD_FAILED" ] || TR_NEW_BLOCKERS+=("$TR_BLOCKER")
        done
        BLOCKERS=("${TR_NEW_BLOCKERS[@]}")
      fi
      if [ -n "$CHECKS_FAILED_NAMES" ]; then
        BLOCKERS+=("failing required checks: $CHECKS_FAILED_NAMES")
      fi
      HAS_NON_REVIEW=0
      if [ "${REVIEW_THREADS:-0}" -gt 0 ] || [ "$HAS_CLASH" = 1 ] || [ "${CR_UNHANDLED:-0}" = 1 ] \
        || [ "${STALE_INVOLVED:-0}" = 1 ] || [ "$CHECKS_READ_FAILED" = 1 ] || [ -n "$CHECKS_FAILED_NAMES" ]; then
        HAS_NON_REVIEW=1
      fi
    fi
    if [ -n "$CHECKS_FAILED_NAMES" ] && [ "${#BLOCKERS[@]}" -eq 1 ] && [ "${BLOCKERS[0]}" = "failing required checks: $CHECKS_FAILED_NAMES" ]; then
      # Read the failing names straight from the tab separated check lines, never by splitting the comma joined
      # display string: a check name may itself hold a comma, as GitHub's matrix job names do.
      TR_FAIL_NAMES=$(printf '%s\n' "${CHECKS_LINES:-}" | awk -F'\t' '$1=="fail"{print $2}' 2>/dev/null) || TR_FAIL_NAMES=""
      TR_ELIGIBLE=0
      if [ -n "$TR_FAIL_NAMES" ] && [ "${FORGE:-github}" = github ]; then
        TR_ELIGIBLE=1
        while IFS= read -r TR_CHK; do
          [ -n "$TR_CHK" ] || continue
          is_test_check "$TR_CHK" || { TR_ELIGIBLE=0; break; }
        done <<< "$TR_FAIL_NAMES"
      fi
      if [ "$TR_ELIGIBLE" = 1 ]; then
        TR_ACTIVE=$(test_rerun_active_names "$K" "$CUR_HEAD" "$TR_FAIL_NAMES" "$(ci_total_wait_minutes)" 2>/dev/null) || TR_ACTIVE=""
        if [ -n "$TR_ACTIVE" ]; then
          TR_NAMES=$(printf '%s\n' "$TR_ACTIVE" | tr '\n' ',' | sed 's/,$//')
          echo "skip $K PR $PR: test rerun in progress for $TR_NAMES"
          [ "$DRY" = 1 ] || log "$K" remediate "skip: test rerun in progress for $TR_NAMES"
          unlock_claim; continue
        fi
        # The configured preMergeStatus context is a commit status, not a workflow job name. Offer it through the pm
        # path when it fails, and offer the other failing test checks through the Linux path, even when both fail
        # together and checksRe includes the context.
        TR_CTX=$(pre_merge_status 2>/dev/null) || TR_CTX=""
        TR_CI_NAMES=""
        TR_PM_NAMES=""
        while IFS= read -r TR_CHK; do
          [ -n "$TR_CHK" ] || continue
          if [ -n "$TR_CTX" ] && [ "$TR_CHK" = "$TR_CTX" ]; then
            TR_PM_NAMES="$TR_CHK"
          else
            TR_CI_NAMES="${TR_CI_NAMES}${TR_CI_NAMES:+
}$TR_CHK"
          fi
        done <<< "$TR_FAIL_NAMES"
        TR_OFFER_ANY=0
        if [ -n "$TR_CI_NAMES" ]; then
          TR_PRESENT=$(test_rerun_entry_present "$K" "$CUR_HEAD" "$TR_CI_NAMES" 2>/dev/null) || TR_PRESENT=""
          if [ -z "$TR_PRESENT" ]; then
            if [ "$DRY" = 1 ]; then TR_DRY=1; export TR_DRY; fi
            TR_OFFER=$(test_rerun_offer "$K" "$REPO_GH" "$CUR_HEAD" ci "$TR_CI_NAMES" "$PR" "$TR_CTX" 2>/dev/null) || TR_OFFER="none"
            if [ "$DRY" = 1 ]; then TR_DRY=0; export TR_DRY; fi
            case "$TR_OFFER" in
              requested) TR_OFFER_ANY=1;;
              wait) [ "$DRY" = 1 ] || TR_OFFER_ANY=1;;
            esac
          fi
        fi
        if [ -n "$TR_PM_NAMES" ]; then
          TR_PRESENT=$(test_rerun_entry_present "$K" "$CUR_HEAD" "$TR_PM_NAMES" 2>/dev/null) || TR_PRESENT=""
          if [ -z "$TR_PRESENT" ]; then
            if [ "$DRY" = 1 ]; then TR_DRY=1; export TR_DRY; fi
            TR_OFFER=$(test_rerun_offer "$K" "$REPO_GH" "$CUR_HEAD" pm "" "$PR" "$TR_CTX" 2>/dev/null) || TR_OFFER="none"
            if [ "$DRY" = 1 ]; then TR_DRY=0; export TR_DRY; fi
            case "$TR_OFFER" in
              requested) TR_OFFER_ANY=1;;
              wait) [ "$DRY" = 1 ] || TR_OFFER_ANY=1;;
            esac
          fi
        fi
        if [ "$TR_OFFER_ANY" = 1 ]; then
          if [ "$DRY" = 1 ]; then
            echo "WOULD rerun failed tests for $K PR $PR: $CHECKS_FAILED_NAMES"
          else
            TR_NAMES=$(printf '%s\n' "$TR_FAIL_NAMES" | tr '\n' ',' | sed 's/,$//')
            echo "skip $K PR $PR: test rerun in progress for $TR_NAMES"
            log "$K" remediate "skip: test rerun in progress for $TR_NAMES"
          fi
          unlock_claim; continue
        fi
      fi
    fi
  fi
  if [ "${#BLOCKERS[@]}" -eq 0 ]; then
    if [ "$STAGE" != fix ]; then
      echo "report $K PR $PR: no fixable blocker"; unlock_claim; continue
    fi
    if [ -n "$CHECKS_OTHER_NAMES" ]; then
      echo "skip $K PR $PR: required checks ended without a pass or a failure ($CHECKS_OTHER_NAMES), no fixable blocker"
      log "$K" remediate "stage fix: required checks for PR $PR ended without a pass or a failure ($CHECKS_OTHER_NAMES), no fixable blocker"
      unlock_claim; continue
    fi
    if [ "$CHECKS_RUNNING_COUNT" -gt 0 ]; then
      echo "skip $K PR $PR: waiting on CI ($CHECKS_RUNNING_COUNT checks running), no fixable blocker"
      log "$K" remediate "stage fix: waiting on CI for PR $PR ($CHECKS_RUNNING_COUNT checks running), no fixable blocker"
      unlock_claim; continue
    fi
    # A finished root-cause worker reads only and never changed the head. When nothing fixable is
    # left (a check passed on rerun or a person resolved the thread), hand the claim on to review or
    # the merge queue without charging a round, since the root-cause step never charges one.
    ROOT_CAUSE_HANDON=0
    ROOT_CAUSE_HANDOFF_RETRY=0
    if [ "$(jq -r '.dispatchStage // empty' "$F" 2>/dev/null)" = root-cause ]; then
      ROOT_CAUSE_HANDON=1
      if jq -e --arg pr "$PR" '(.rootCause|type)=="object" and (((.rootCause.pr // "")|tostring)==$pr) and (.rootCause.handoffRetry == true)' "$F" >/dev/null 2>&1; then
        ROOT_CAUSE_HANDOFF_RETRY=1
      fi
    fi
    # A finished fix that nobody can move on to review or merge uses the limit and counter of the
    # round that just finished: a clash round moves on within limits.maxClashRounds and clashRounds,
    # a real-problem round, a hand-started fix or an older claim without the record, within
    # limits.maxRemediationAttempts and attempts. A claim stuck here (a review start that keeps
    # failing, say) still reaches the owner instead of retrying forever.
    FINISHED_ROUND_KIND=$(finished_fix_round_kind "$F")
    HAND_CLASH_ROUND=0
    HAND_CLASH_DISPATCH=""
    if [ "$FINISHED_ROUND_KIND" = real ] && hand_clash_round "$F" "$REPO_GH" "$CUR_HEAD" \
      && ! review_rounds_real "$F" "$PR" "$CUR_HEAD"; then
      FINISHED_ROUND_KIND=clash
      HAND_CLASH_ROUND=1
      HAND_CLASH_DISPATCH=$(jq -r '.dispatchId // empty' "$F" 2>/dev/null) || HAND_CLASH_DISPATCH=""
      log "$K" remediate "hand-started clash round for PR $PR: head $CUR_HEAD is recorded in clashCountedHead"
    fi
    if [ "$FINISHED_ROUND_KIND" = clash ]; then
      FINISHED_EXTRA=$PENDING_CLASH
    elif [ "$FINISHED_ROUND_KIND" = review ]; then
      FINISHED_EXTRA=$PENDING_REVIEW
    else
      FINISHED_EXTRA=$PENDING_ATTEMPTS
    fi
    if [ "$ROOT_CAUSE_HANDON" = 0 ] || [ "$ROOT_CAUSE_HANDOFF_RETRY" = 1 ]; then
      if [ "$FINISHED_ROUND_KIND" = review ]; then
        # A finished extra review round always goes on to its review, also the last one of the
        # budget: only continuation retries that already reached limits.maxRemediationAttempts
        # stop and ask the owner, naming retries rather than used up extra review rounds (F3).
        if ! review_continuation_budget_ok "$F"; then
          # Clear a lone stale approval before asking the owner, the same as the blocker path does.
          if [ "$DRY" = 0 ] && [ "$STALE_CLASH_REVIEW" = 1 ]; then
            clear_stale_clash_approval "$K" "$PR" || true
          fi
          ask_owner "$K" "$PR" "a finished fix that could not be moved on to review or merge" "$ROUND_LIMIT_KEY" "$ROUND_USED" "$ROUND_MAX" "review-retry"
          unlock_claim; continue
        fi
      elif ! round_budget_ok "$F" "$FINISHED_ROUND_KIND" "$FINISHED_EXTRA"; then
        # Clear a lone stale approval before asking the owner, the same as the blocker path does.
        if [ "$DRY" = 0 ] && [ "$STALE_CLASH_REVIEW" = 1 ]; then
          clear_stale_clash_approval "$K" "$PR" || true
        fi
        ask_owner "$K" "$PR" "a finished fix that could not be moved on to review or merge" "$ROUND_LIMIT_KEY" "$ROUND_USED" "$ROUND_MAX" "$FINISHED_ROUND_KIND"
        unlock_claim; continue
      fi
    fi
    # No blocker and checks passed: the fix already finished but nobody moved the claim on. If the
    # recorded review approval is for the current head, continue the merge queue the way bin/recover.sh
    # does for an approved review; otherwise move the claim to stage review and start one the way
    # bin/recover.sh already relaunches a review worker.
    if "$SF/bin/lock.sh" show "pr-$PR" >/dev/null 2>&1; then
      echo "report $K PR $PR: the pr-$PR lock is held"; unlock_claim; continue
    fi
    # CUR_HEAD was already read above, before the unaddressed-findings blocker check, and reused here.
    RPHEAD=$(jq -r '.reviewPostedHead // empty' "$F")
    if [ "$(jq -r '.reviewApproved // false' "$F")" = true ] && [ -n "$RPHEAD" ] && [ "$RPHEAD" = "$CUR_HEAD" ]; then
      PT=$(printf '%s' "$ROW" | jq -r '.title // empty')
      if [ -z "$PT" ]; then
        echo "skip $K PR $PR: could not read the pull request title, not continuing the merge queue"
        log "$K" remediate "could not read the title of PR $PR to continue the merge queue after a finished fix, skipping"
        unlock_claim; continue
      fi
      if [ "$DRY" = 1 ]; then
        echo "WOULD continue the merge queue for $K: PR $PR has no fixable blocker and is approved for the current head"
        unlock_claim; continue
      fi
      if ! remove_factory_hold_labels "$K" "$PR" 1; then
        echo "warning: could not remove factory-added needs-human label before continuing the merge queue for $K PR $PR"
        log "$K" remediate "could not remove factory-added needs-human label before continuing the merge queue for PR $PR, retrying next sweep"
        unlock_claim; continue
      fi
      if [ "$ROOT_CAUSE_HANDON" = 1 ]; then
        if ! mark_root_cause_handoff_retry "$F"; then
          echo "warning: could not record the root-cause hand-on for $K PR $PR"
          log "$K" remediate "could not record the root-cause hand-on for PR $PR, retrying next sweep"
          unlock_claim; continue
        fi
      fi
      if [ "$ROOT_CAUSE_HANDON" = 0 ] || [ "$ROOT_CAUSE_HANDOFF_RETRY" = 1 ]; then
        if [ "$FINISHED_ROUND_KIND" = review ]; then
          increment_review_retry "$F"
        else
          increment_round_counter "$F" "$FINISHED_ROUND_KIND" 1
        fi
      fi
      unlock_claim
      nohup "$SF/bin/merge.sh" "$K" "$PR" "$PT (#$PR)" > "$SF/logs/merge-$K.log" 2>&1 &
      log "$K" remediate "stage fix finished with no blocker and the review approved for the current head; continuing the merge queue for PR $PR (log logs/merge-$K.log)"
      echo "continued merge queue for $K PR $PR: review already approved for the current head"
      continue
    fi
    # The route comes from the same policy key the initial post-push review request and
    # bin/recover.sh's own review relaunch read; a bot-routed request is a message, not a
    # worker, so it needs no capacity slot, and bin/recover.sh's existing botReplyTimeoutMinutes
    # fallback (stage review, reviewRoute bot, no botReplyAt) already covers a bot that never
    # answers, the same as any other bot-routed review, once review-stage.sh start records
    # reviewRoute and moves the claim to stage review below.
    if [ "$(policy '.stageRouting.codeReviewer // "worker"')" = bot ]; then
      if [ "$DRY" = 1 ]; then
        echo "WOULD request a bot review for $K: PR $PR has no fixable blocker and no approval for the current head"
        unlock_claim; continue
      fi
      if ! remove_factory_hold_labels "$K" "$PR" 1; then
        echo "warning: could not remove factory-added needs-human label before requesting a bot review for $K PR $PR"
        log "$K" remediate "could not remove factory-added needs-human label before requesting a bot review for PR $PR, retrying next sweep"
        unlock_claim; continue
      fi
      if [ "$STALE_CLASH_REVIEW" = 1 ]; then
        if ! clear_stale_clash_approval "$K" "$PR"; then unlock_claim; continue; fi
      fi
      if [ "$HAND_CLASH_ROUND" = 1 ] && ! write_hand_clash_start_record "$F" "$HAND_CLASH_DISPATCH"; then
        echo "skip $K PR $PR: could not record the hand-started clash round before requesting a bot review; retry next sweep"
        log "$K" remediate "could not record the hand-started clash round for PR $PR before requesting a bot review; retry next sweep"
        unlock_claim; continue
      fi
      if [ "${FACTORY_SCRIPT_START:-}" = 1 ]; then
        # The health sweep job has no calling chat: a bot question sent from here would deliver its
        # reply to the idle script runner terminal and lose it. Hand the start to a session instead,
        # leaving the round start record on the claim for bin/review-stage.sh start to apply when its
        # request succeeds and to drop if the head moved.
        if ! set_round_start_pending "$K" "$HAND_CLASH_ROUND" "$HAND_CLASH_DISPATCH" "$CUR_HEAD" "$PR"; then
          echo "skip $K PR $PR: could not record the pending round start for the session bot review; retry next sweep"
          log "$K" remediate "could not record the pending round start before handing the bot review to a session for PR $PR; retry next sweep"
          unlock_claim
          continue
        fi
        log "$K" remediate "stage fix finished with no blocker and no current approval; bot review left to a session because a script-started request would lose its reply for PR $PR"
        unlock_claim
        echo "bot-review $K PR $PR project=${REPOSITORY_KEY:-${FACTORY_PROJECT:-}}: stage fix finished with no blocker and no current approval; run bin/review-stage.sh start $K $PR from this session"
        continue
      fi
      unlock_claim
      "$SF/bin/review-stage.sh" start "$K" "$PR"; RSC=$?
      case "$RSC" in
        0)
          clear_round_start_record "$K" "$HAND_CLASH_ROUND" "$HAND_CLASH_DISPATCH" "$CUR_HEAD" "$PR"
          log "$K" remediate "stage fix finished with no blocker and no current approval; requested a bot review for PR $PR"
          echo "requested bot review for $K PR $PR: fix finished with no blocker"
          continue;;
        2)
          echo "skip $K PR $PR: bot review refused, PR conflicts with $BASE_BRANCH; retry next sweep"
          log "$K" remediate "bot review refused for PR $PR after a finished fix: conflicts with $BASE_BRANCH, retrying next sweep"
          continue;;
        5)
          echo "skip $K PR $PR: bot review busy (per-ticket claim lock held); retry next sweep"
          continue;;
        6)
          "$SF/bin/claimctl.sh" set-field "$K" onHold true
          log "$K" remediate "bot review at the review round limit after a finished fix; no request sent (owner question open)"
          echo "skip $K PR $PR: bot review at the review round limit (owner question open); retry after bin/findings.sh resume $K"
          continue;;
        7)
          echo "skip $K PR $PR: bot review start result unknown (a start may already be in progress); leaving the claim active for the next sweep"
          log "$K" remediate "bot review start mark in progress for PR $PR after a finished fix; leaving the claim active"
          continue;;
        *)
          if start_rc_unknown "$RSC"; then
            echo "skip $K PR $PR: bot review start result unknown (killed by signal, exit $RSC; a request may have been sent); leaving the claim active for the next sweep"
            log "$K" remediate "bot review start result unknown for PR $PR after a finished fix (killed by signal, exit $RSC; a request may have been sent); leaving the claim active"
            continue
          fi
          # A clear failure (including a failed send): no request was sent, but unlike run.sh's own
          # fix-start bookkeeping this path carries nothing pending to drop, so charge the attempt
          # directly so it cannot retry forever.
          lock_claim "$K" || true
          if [ "$CLAIM_LOCKED" = 1 ]; then
            if [ "$FINISHED_ROUND_KIND" = review ]; then
              increment_review_retry "$F"
            else
              increment_round_counter "$F" "$FINISHED_ROUND_KIND" 0 0
            fi
            [ "$ROOT_CAUSE_HANDON" = 1 ] && mark_root_cause_handoff_retry "$F"
            "$SF/bin/claimctl.sh" unlock "$K"
          fi
          echo "failed to request a bot review for $K PR $PR after a finished fix"
          log "$K" remediate "failed to request a bot review for PR $PR after a finished fix"
          continue;;
      esac
    fi
    if [ "$DRY" = 1 ]; then
      echo "WOULD move $K to stage review: PR $PR has no fixable blocker and no approval for the current head"
      unlock_claim; continue
    fi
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
    if ! remove_factory_hold_labels "$K" "$PR" 1; then
      echo "warning: could not remove factory-added needs-human label before handing $K PR $PR to review"
      log "$K" remediate "could not remove factory-added needs-human label before handing PR $PR to review, retrying next sweep"
      unlock_claim; continue
    fi
    REVIEW_ROLE=$(stage_role review)
    REVIEW_MODEL=$(jq -r --arg r "$REVIEW_ROLE" '.models[$r][0]' "$POL")
    if [ "$STALE_CLASH_REVIEW" = 1 ]; then
      if ! clear_stale_clash_approval "$K" "$PR"; then unlock_claim; continue; fi
    fi
    if [ "$HAND_CLASH_ROUND" = 1 ] && ! write_hand_clash_start_record "$F" "$HAND_CLASH_DISPATCH"; then
      echo "skip $K PR $PR: could not record the hand-started clash round before starting a review worker; retry next sweep"
      log "$K" remediate "could not record the hand-started clash round for PR $PR before starting a review worker; retry next sweep"
      unlock_claim; continue
    fi
    unlock_claim
    "$SF/bin/run.sh" "$K" review "$REVIEW_MODEL"; RRC=$?
    if [ "$RRC" = 5 ]; then
      echo "skip $K PR $PR: stage review busy (per-ticket claim lock held); retry next sweep"
      continue
    fi
    if [ "$RRC" = 6 ]; then
      "$SF/bin/claimctl.sh" set-field "$K" onHold true
      log "$K" remediate "stage review at the review round limit after a finished fix; no worker started (owner question open)"
      echo "skip $K PR $PR: stage review at the review round limit (owner question open); retry after bin/findings.sh resume $K"
      continue
    fi
    if start_rc_unknown "$RRC"; then
      if [ "$RRC" = 7 ]; then
        echo "skip $K PR $PR: stage review start result unknown (worker may be running); leaving the claim active for the next sweep"
        log "$K" remediate "review start result unknown for PR $PR after a finished fix; leaving the claim active"
      else
        echo "skip $K PR $PR: stage review start result unknown (killed by signal, exit $RRC; worker may be running); leaving the claim active for the next sweep"
        log "$K" remediate "review start result unknown for PR $PR after a finished fix (killed by signal, exit $RRC; worker may be running); leaving the claim active"
      fi
      continue
    fi
    if [ "$RRC" != 0 ]; then
      # A clear failure: no worker started, but unlike run.sh's own fix-start bookkeeping this path
      # carries nothing pending to drop, so charge the attempt directly so it cannot retry forever.
      lock_claim "$K" || true
      if [ "$CLAIM_LOCKED" = 1 ]; then
        if [ "$FINISHED_ROUND_KIND" = review ]; then
          increment_review_retry "$F"
        else
          increment_round_counter "$F" "$FINISHED_ROUND_KIND" 0 0
        fi
        [ "$ROOT_CAUSE_HANDON" = 1 ] && mark_root_cause_handoff_retry "$F"
        "$SF/bin/claimctl.sh" unlock "$K"
      fi
      echo "failed to start a review worker for $K PR $PR after a finished fix"
      log "$K" remediate "failed to start a review worker for PR $PR after a finished fix"
      continue
    fi
    clear_round_start_record "$K" "$HAND_CLASH_ROUND" "$HAND_CLASH_DISPATCH" "$CUR_HEAD" "$PR"
    log "$K" remediate "stage fix finished with no blocker and no current approval; moved to stage review for PR $PR"
    echo "moved $K to stage review: PR $PR fix finished with no blocker"
    continue
  fi
  BLOCKER_DESC=$(IFS='; '; echo "${BLOCKERS[*]}")
  # A round is a base branch clash round only when the base branch conflict (or, at stage fix without a
  # conflict, failing required checks alone) is the sole blocker, the claim's review record is readable with
  # no open blocking finding for this pull request still outstanding (a latest APPROVED round supersedes
  # earlier open findings), and the required checks are not failing (or a failed or unreadable read is proven
  # to come from a base-only update). Pending checks are not a failure. Failing required checks alone are a
  # clash round only when base_clash_proof proves the base-only update caused them and the review record
  # allows it; otherwise they are a real-problem round, also when a read fails.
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
  elif [ "$HAS_CLASH" = 0 ] && [ "$HAS_NON_CLASH" = 0 ] && [ -n "$CHECKS_FAILED_NAMES" ]; then
    REVIEW_HEAD=${ROW_HEAD:-$PR_HEAD}
    if ! review_rounds_real "$F" "$PR" "$REVIEW_HEAD" && base_clash_proof "$K" "$PR"; then
      ROUND_KIND=clash
    fi
  fi
  # An extra review round runs only for open review findings with no other real blocker, when the
  # extra budget is above 0 and the shared judgement in bin/lib.sh allows it (same function
  # bin/run.sh uses for a hand start). It charges extraReviewRounds and is neither charged to nor
  # stopped by limits.maxRemediationAttempts.
  if [ "$ROUND_KIND" = real ] && [ "$HAS_REVIEW" = 1 ] && [ "$HAS_NON_REVIEW" = 0 ] \
    && review_extra_round_eligible "$F" "$PR" "$REVIEW_ROUND_LIMIT" "$PENDING_HANDLED_CR"; then
    ROUND_KIND=review
  fi
  if [ "$ROUND_KIND" = clash ]; then
    ROUND_EXTRA=$PENDING_CLASH
    ROUND_WORD="clash round"
  elif [ "$ROUND_KIND" = review ]; then
    ROUND_EXTRA=$PENDING_REVIEW
    ROUND_WORD="extra review round"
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
    ask_owner "$K" "$PR" "$BLOCKER_DESC" "$ROUND_LIMIT_KEY" "$ROUND_USED" "$ROUND_MAX" "$ROUND_KIND"
    unlock_claim; continue
  fi
  # Root-cause step (DEV-818): after the round budget check, so an exhausted limit still asks the
  # owner first. State failed asks the owner once with the existing real-round limit values; --dry
  # with state due prints the WOULD line and writes nothing.
  SNAP_FILE=$(mktemp "$TMP/remediate-snap.XXXXXX" 2>/dev/null) || SNAP_FILE="$TMP/remediate-snap-$$.json"
  ( fix_open_snapshot "$K" "$PR" ) > "$SNAP_FILE" 2>/dev/null || true
  if [ "$ROUND_KIND" = clash ]; then
    RC_CAUSE=conflict
  else
    RC_CAUSE=$(fix_round_cause "$F" "$PR" "$SNAP_FILE")
  fi
  RC_STATE=$(root_cause_state "$F" "$PR" "$RC_CAUSE")
  rm -f "$SNAP_FILE"
  if [ "$RC_STATE" = failed ]; then
    round_budget_ok "$F" real "$PENDING_ATTEMPTS" || true
    ask_owner "$K" "$PR" "the root-cause step ended twice without a written note" "$ROUND_LIMIT_KEY" "$ROUND_USED" "$ROUND_MAX" "real"
    unlock_claim; continue
  fi
  if [ "$DRY" = 1 ] && [ "$RC_STATE" = due ]; then
    echo "WOULD start the root-cause step for $K"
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
  # Remember the review and the head seen at worker start; handledChangesRequested is written by a later sweep only
  # once the PR head has moved past that head.
  PENDING_TOKENS=""
  if [ "$CR_UNHANDLED" = 1 ] && [ -n "$CR_TOKENS" ]; then
    PENDING_TOKENS=$(printf '%s\n' "$CR_TOKENS" | tr ' ' '\n' | sed '/^$/d' | sort -u | tr '\n' ' ' | sed 's/ $//')
  fi
  SET_CR=0
  if [ -n "$PENDING_TOKENS" ]; then SET_CR=1; fi
  SET_STALE=0
  if [ "$STALE_INVOLVED" = 1 ]; then SET_STALE=1; fi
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
  # Store what a confirmed start would record on the claim (one round for the round kind, clashRounds
  # for a clash start and attempts for a real-problem start, plus the stale-review and
  # changes-requested bookkeeping) before calling bin/run.sh, under the claim lock, so the same
  # bookkeeping can still be applied by apply_fix_start_update even when a different, later sweep
  # (bin/recover.sh, bin/remediate.sh, bin/watchdog.sh or bin/run.sh itself) is the one that finds
  # this start's worker alive and adopts it, instead of this process living to see RC=0 below.
  # roundKind carries the round kind so apply_fix_start_update charges only the matching counter.
  # priorDispatchId is the claim's own dispatchId right now, before this start: dispatchStage can
  # stay fix from an earlier round even when this particular attempt never ran at all (bin/run.sh
  # was never reached, or it never recorded a dispatch), so the backfill below only trusts a
  # dispatchStage of fix once the claim's dispatchId has actually moved on from this value.
  FIX_START_PENDING_JSON=$(jq -nc --argjson cr "$SET_CR" --arg pt "$PENDING_TOKENS" --arg ph "$CR_START_HEAD" --arg ppr "$PR" --argjson sr "$SET_STALE" --arg sh "$CR_START_HEAD" --arg pd "$D" --arg kind "$ROUND_KIND" '
    {roundKind:$kind, attemptsDelta:1, priorDispatchId:$pd}
    + (if $sr==1 then {staleReviewPending:true,pendingStaleReviewHead:$sh,pendingStaleReviewPr:$ppr} else {staleReviewPending:false} end)
    + (if $cr==1 then {pendingChangesRequested:$pt,pendingChangesRequestedHead:$ph,pendingChangesRequestedPr:$ppr} else {} end)
  ')
  if ! "$SF/bin/claimctl.sh" set-json "$K" fixStartPending "$FIX_START_PENDING_JSON"; then
    "$SF/bin/lock.sh" release "pr-$PR"
    echo "skip $K PR $PR: could not record the fix start bookkeeping before starting"
    log "$K" remediate "could not record the fix start bookkeeping for PR $PR before starting, skipping"
    unlock_claim; continue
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
    # Busy means nothing started for this call: bin/run.sh's own probe already applied or dropped the
    # pending bookkeeping when it adopted or found an unreadable mark, but a bare claim-lock-busy exit
    # never touches it, and a busy claim lock or start lock (bin/run.sh's own header names a manual or
    # Factory Lead retry right after a killed run.sh as exactly this race) means this call never even
    # reached its own probe. Check under the claim lock before doing anything else: a mark still there
    # belongs to a start that may genuinely be in progress, so leave the field alone and skip restoring
    # a released claim, which would otherwise release it and drop a mark that is not this call's own.
    lock_claim "$K" || true
    HAS_MARK=1
    if [ "$CLAIM_LOCKED" = 1 ]; then
      if jq -e 'has("startInProgress")' "$F" >/dev/null 2>&1; then HAS_MARK=1; else HAS_MARK=0; clear_fix_start_update "$K"; fi
      "$SF/bin/claimctl.sh" unlock "$K"
    fi
    if [ "$PREV_STAGE" = released ] && [ "$HAS_MARK" = 0 ]; then
      restore_released_claim "$K" "$FACTORY_RELEASE_REASON" "$LEFT_DISPATCH"
    fi
    "$SF/bin/lock.sh" release "pr-$PR"
    echo "skip $K PR $PR: stage fix busy (per-ticket claim lock held); retry next sweep"
    continue
  fi
  if [ "$RC" = 8 ]; then
    # The root-cause step started: no fix worker runs, no fix round is charged, and the labels stay
    # for the later fix start after the note is written.
    "$SF/bin/lock.sh" release "pr-$PR"
    [ "$PREV_STAGE" = released ] && retry orca linear status set "$K" --to "$CLAIM_STATE" >/dev/null 2>&1
    log "$K" remediate "started the root-cause step for PR $PR; no fix round charged"
    echo "started the root-cause step for $K PR $PR: blocker $BLOCKER_DESC"
    continue
  fi
  if [ "$RC" = 9 ]; then
    # The root-cause step ended twice without a written note: release the lock, clear pending
    # bookkeeping and restore a released claim, as for a clear failure; the next sweep asks the owner.
    [ "$PREV_STAGE" = released ] && restore_released_claim "$K" "$FACTORY_RELEASE_REASON" "$LEFT_DISPATCH"
    lock_claim "$K" || true
    [ "$CLAIM_LOCKED" = 1 ] && clear_fix_start_update "$K"
    [ "$CLAIM_LOCKED" = 1 ] && "$SF/bin/claimctl.sh" unlock "$K"
    "$SF/bin/lock.sh" release "pr-$PR"
    echo "root-cause step ended twice without a written note for $K PR $PR"
    log "$K" remediate "root-cause step ended twice without a written note for PR $PR: blocker $BLOCKER_DESC"
    continue
  fi
  if start_rc_unknown "$RC"; then
    # The start result is unknown and a worker may be running. With no dispatch recorded, the mark is
    # kept and a later sweep's mark probe decides whether the pending bookkeeping is applied (adopted)
    # or dropped (confirmed gone), the same as for any other stage. With a dispatch recorded, set-stage
    # already dropped the mark; bin/remediate.sh applies the pending bookkeeping itself the next time
    # it handles this claim, before it reads the attempts or review fields.
    "$SF/bin/lock.sh" release "pr-$PR"
    if [ "$RC" = 7 ]; then
      echo "skip $K PR $PR: stage fix start result unknown (worker may be running); leaving the claim active for the next sweep"
      log "$K" remediate "fix start result unknown for PR $PR: blocker $BLOCKER_DESC; leaving the claim active"
    else
      echo "skip $K PR $PR: stage fix start result unknown (killed by signal, exit $RC; worker may be running); leaving the claim active for the next sweep"
      log "$K" remediate "fix start result unknown for PR $PR (killed by signal, exit $RC; worker may be running): blocker $BLOCKER_DESC; leaving the claim active"
    fi
    continue
  fi
  if [ "$RC" = 6 ]; then
    # The review round limit is reached: run.sh started no worker; park the claim onHold and drop
    # the pending bookkeeping without charging, since no start was attempted at all.
    "$SF/bin/claimctl.sh" set-field "$K" onHold true
    lock_claim "$K" || true
    [ "$CLAIM_LOCKED" = 1 ] && clear_fix_start_update "$K"
    [ "$CLAIM_LOCKED" = 1 ] && "$SF/bin/claimctl.sh" unlock "$K"
    "$SF/bin/lock.sh" release "pr-$PR"
    echo "skip $K PR $PR: review round limit reached (owner question open); no fix worker started"
    log "$K" remediate "review round limit reached for PR $PR: blocker $BLOCKER_DESC; no fix worker started"
    continue
  fi
  if [ "$RC" != 0 ]; then
    # A clear failure: no worker started at all, so the pending bookkeeping is dropped, never charged.
    [ "$PREV_STAGE" = released ] && restore_released_claim "$K" "$FACTORY_RELEASE_REASON" "$LEFT_DISPATCH"
    lock_claim "$K" || true
    [ "$CLAIM_LOCKED" = 1 ] && clear_fix_start_update "$K"
    [ "$CLAIM_LOCKED" = 1 ] && "$SF/bin/claimctl.sh" unlock "$K"
    "$SF/bin/lock.sh" release "pr-$PR"
    echo "failed to start a fix worker for $K PR $PR"
    log "$K" remediate "failed to start a fix worker for PR $PR: blocker $BLOCKER_DESC"
    continue
  fi
  # run.sh has already released the per-ticket claim lock (it only holds it until the worker is
  # observed ready), so re-acquire it here: without the lock this write can lose or overwrite fields
  # the worker (or another script) just wrote to the same state.json. apply_fix_start_update reads and
  # applies the fixStartPending field recorded on the claim before run.sh was called, the same helper
  # used when a later sweep adopts this same start instead, so either way it ends with the same claim.
  # It also records the round kind of this start in lastFixRoundKind with lastFixRoundDispatch, the
  # record a finished clash round reads to use the clash limit and counter.
  lock_claim "$K" || true
  ATTEMPT_RC=1
  if [ "$CLAIM_LOCKED" = 1 ]; then
    if apply_fix_start_update "$K" fix; then ATTEMPT_RC=0; fi
    "$SF/bin/claimctl.sh" unlock "$K"
  fi
  if [ "$ATTEMPT_RC" != 0 ]; then
    # A worker started, so the attempt must still be counted even when another process holds the per-ticket claim
    # lock after run.sh returns (or the locked write fails). Never rewrite state.json without the lock: journal the
    # same fixStartPending effect in a separate place, reconciled under the lock before the next start, and
    # neutralize the field itself so a later reconcile cannot apply it a second time. The journal delta field
    # carries the same round kind (clashRoundsDelta for a clash, attemptsDelta for a real round), and its set
    # writes the same lastFixRoundKind and lastFixRoundDispatch record as apply_fix_start_update.
    START_DISPATCH=$(jq -r '.dispatchId // empty' "$F" 2>/dev/null) || START_DISPATCH=""
    UPDATE_JSON=$(printf '%s' "$FIX_START_PENDING_JSON" | jq -c --arg df "$(round_delta_field "$ROUND_KIND")" --arg disp "$START_DISPATCH" '
      . as $p
      | {($df): ($p.attemptsDelta // 1), roundKind: ($p.roundKind // "real"),
         set: (del(.attemptsDelta, .clashRoundsDelta, .priorDispatchId, .roundKind)
               + {fixStartPending:null, factoryReleaseReason:null,
                  lastFixRoundKind: ($p.roundKind // "real"),
                  lastFixRoundDispatch: (if $disp != "" then $disp else null end)}
               + (if ($p.roundKind // "real") == "clash" then {} else {clashCountedHead:null} end)
               + (if ($p.roundKind // "real") == "review" then {extraReviewRetries: 0} else {} end))}
    ')
    if write_pending_update "$K" "$UPDATE_JSON"; then ATTEMPT_RC=0; fi
  fi
  if [ "$ATTEMPT_RC" != 0 ]; then
    echo "failed to record the fix attempt for $K PR $PR"
    log "$K" remediate "failed to record the fix attempt for PR $PR: could not update attempts"
  fi
  remove_factory_hold_labels "$K" "$PR" 0 || true
  [ "$PREV_STAGE" = released ] && retry orca linear status set "$K" --to "$CLAIM_STATE" >/dev/null 2>&1
  log "$K" fix "fix worker started for PR $PR: blocker $BLOCKER_DESC, round $ROUND of $ROUND_MAX, $ROUND_WORD, limit $ROUND_LIMIT_KEY"
  echo "fix worker started for $K PR $PR: blocker $BLOCKER_DESC, round $ROUND of $ROUND_MAX, $ROUND_WORD, limit $ROUND_LIMIT_KEY"
  STARTED="$STARTED $PR"
done
exit 0
