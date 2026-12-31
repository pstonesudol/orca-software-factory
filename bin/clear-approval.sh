#!/bin/bash
# clear-approval.sh [--dry] KEY PR
# Void the recorded code review and clear a stale merge-approved label after a maintenance push changes the PR's own diff,
# and restore awaiting-merge-approval. Idempotent; a real run always exits 0 (the authoritative verdict stays in
# bin/merge.sh). A new head that is only a clean, automatic merge of the base branch into the approved head keeps both
# the review and the approval through the shared clean_base_merge_ok check in bin/approval-diff.sh and logs that reason.
# --dry passes READ_ONLY=1 through that check so the clean base merge proof runs in a throwaway git dir and writes
# nothing to the checkout's refs or object store.
# In --dry mode any forge read that fails exits 2 instead of looking like "nothing to do", so a sweep
# precheck never treats an unreadable approval state as quiet.
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/diff-checks.sh"
. "$(dirname "$0")/approval-diff.sh"
DRY=0
if [ "${1:-}" = "--dry" ]; then DRY=1; shift; fi
K=${1:-}; PR=${2:-}; R=$REPO_GH
dry_read_failed() { # MESSAGE
  [ "$DRY" = 1 ] || exit 0
  echo "clear-approval.sh: $1" >&2
  exit 2
}
cleanup() { rm -f "$GH_TRY_FILE" "$TMP/ghtry-$$.err" "$TMP/cmp-old-$$.diff" "$TMP/cmp-new-$$.diff" "$TMP/cmp-base-$$.txt" "$TMP/cmp-base-$$.diff"; }
trap cleanup EXIT
[ -n "$K" ] && [ -n "$PR" ] || exit 0
F="$(claim_dir "$K")/state.json"
[ -f "$F" ] || exit 0
STAGE_AT_VOID=$(jq -r '.stage // empty' "$F" 2>/dev/null)
# Persist that a stale review or approval still needs a remediation worker even if a later sweep (approvals.sh runs
# before remediate.sh) no longer sees the invalidation itself. A fix worker's own push is cleared by the orchestrator,
# so do not mark the post-fix stage fix as a new remediation request.
mark_stale_pending() {
  [ "$STAGE_AT_VOID" = fix ] && return 0
  "$SF/bin/claimctl.sh" set-field "$K" staleReviewPending true
  # A new stale event starts a fresh record: drop any leftover start head/PR from an earlier stale fix so
  # remediate.sh cannot mistake the old head for this event and clear the new flag as already verified.
  "$SF/bin/claimctl.sh" set-field "$K" pendingStaleReviewHead null
  "$SF/bin/claimctl.sh" set-field "$K" pendingStaleReviewPr null
  "$SF/bin/claimctl.sh" set-field "$K" staleReviewStartedHead null
  "$SF/bin/claimctl.sh" set-field "$K" staleReviewStartedPr null
}
post_review_void_comment() {
  retry cr_comment "$R" "$PR" --body "The pull request's own code changed after the review, so the earlier review is void and a new review is needed. Authored by AI" >/dev/null 2>&1
}
# Block A: void the recorded code review when the PR's own change moved since it was reviewed. Runs before any approval
# work and independent of the awaiting baseline, so a fix pushed while the claim is in review, ci-wait or fix still
# voids the review. Unknown (a forge or network error, or an unreadable diff) never voids. If the void comment cannot be
# posted, reviewVoidCommentPending keeps the notice owed and a later sweep retries it while reviewApproved stays false.
REVIEW_APPROVED=$(jq -r '.reviewApproved // false' "$F" 2>/dev/null)
RV_PENDING=$(jq -r '.reviewVoidCommentPending // false' "$F" 2>/dev/null)
if [ "$REVIEW_APPROVED" = "true" ]; then
  REVIEW_STATE=unknown
  REVIEW_CLEAN_MERGE=0
  READ_ERR=""
  if gh_try cr_view "$R" "$PR" headSha; then
    CUR_HEAD=$(jq -r '.headSha // empty' < "$GH_TRY_FILE" 2>/dev/null) || { CUR_HEAD=""; READ_ERR="cannot parse the PR head for PR $PR"; }
    if [ -n "$CUR_HEAD" ]; then
      if diff_sha_checked; then
        review_marker_state "$DRY"
      else
        READ_ERR="cannot read the PR diff for PR $PR"
      fi
    elif [ -z "$READ_ERR" ]; then
      READ_ERR="PR $PR head is missing from the response"
    fi
  else
    READ_ERR="cannot read the PR head for PR $PR"
  fi
  if [ "$DRY" = 1 ] && [ -n "$READ_ERR" ]; then
    echo "clear-approval.sh: $READ_ERR" >&2
    exit 2
  fi
  if [ "$DRY" = 1 ] && [ "$REVIEW_STATE" = unknown ]; then
    dry_read_failed "cannot read the recorded review state for PR $PR"
  fi
  if [ "$REVIEW_STATE" = "changed" ]; then
    if [ "$DRY" = 1 ]; then
      echo "WOULD void the code review on PR $PR: the PR own code changed after the review"
    else
      "$SF/bin/claimctl.sh" set-field "$K" reviewApproved false
      mark_stale_pending
      if post_review_void_comment; then
        "$SF/bin/claimctl.sh" set-field "$K" reviewVoidCommentPending false
        log "$K" clear-approval "review void: the PR own change differs from the reviewed head"
        echo "voided the code review on PR $PR: the PR own code changed after the review"
      else
        "$SF/bin/claimctl.sh" set-field "$K" reviewVoidCommentPending true
        echo "warning: failed to post the new-review notice on PR $PR; will retry next sweep"
        log "$K" clear-approval "failed to post the new-review notice on PR $PR; will retry next sweep"
      fi
    fi
  elif [ "$REVIEW_STATE" = "same" ] && [ "$DRY" = 0 ]; then
    RP_HEAD=$(jq -r '.reviewPostedHead // empty' "$F" 2>/dev/null) || RP_HEAD=""
    if [ "$RP_HEAD" != "$CUR_HEAD" ]; then
      LOCAL_RP_HEAD=$(local_branch_head "${CHECKOUT:-}" "factory/$K" 2>/dev/null) || LOCAL_RP_HEAD=""
      "$SF/bin/claimctl.sh" set-field "$K" reviewPostedHead "$CUR_HEAD"
      if [ -n "$LOCAL_RP_HEAD" ]; then
        "$SF/bin/claimctl.sh" set-field "$K" reviewPostedLocalHead "$LOCAL_RP_HEAD"
      else
        "$SF/bin/claimctl.sh" set-field "$K" reviewPostedLocalHead null
      fi
      log "$K" clear-approval "review kept: recorded reviewPostedHead updated to ${CUR_HEAD:0:7}"
    fi
    [ "${REVIEW_CLEAN_MERGE:-0}" = 1 ] && log "$K" clear-approval "review kept: clean merge of the base branch, no new code"
  fi
elif [ "$REVIEW_APPROVED" = "false" ] && [ "$RV_PENDING" = "true" ]; then
  if [ "$DRY" = 1 ]; then
    echo "WOULD post the new-review notice on PR $PR: an earlier post failed"
  elif post_review_void_comment; then
    "$SF/bin/claimctl.sh" set-field "$K" reviewApproved false
    mark_stale_pending
    "$SF/bin/claimctl.sh" set-field "$K" reviewVoidCommentPending false
    log "$K" clear-approval "review void: the PR own change differs from the reviewed head"
    echo "voided the code review on PR $PR: the PR own code changed after the review"
  else
    echo "warning: still failed to post the new-review notice on PR $PR; will retry next sweep"
    log "$K" clear-approval "still failed to post the new-review notice on PR $PR; will retry next sweep"
  fi
fi
# Block B: clear the stale owner approval (existing behavior, unchanged).
WANT=$(jq -r '.awaitingDiffSha // empty' "$F" 2>/dev/null)
[ -n "$WANT" ] || exit 0
WANT_HEAD=$(jq -r '.awaitingHead // empty' "$F" 2>/dev/null)
WANT_PID=$(jq -r '.awaitingPatchId // empty' "$F" 2>/dev/null)
WANT_SHAPE=$(jq -r '.awaitingPatchShape // empty' "$F" 2>/dev/null)
PENDING=$(jq -r '.awaitingLabelPending // false' "$F" 2>/dev/null)
AP=$(approval_label); AL=$(awaiting_label)
gh_try cr_view "$R" "$PR" labels || dry_read_failed "cannot read labels for PR $PR"
LBL=$(jq -r '.labels[]?' < "$GH_TRY_FILE" 2>/dev/null) || dry_read_failed "cannot parse labels for PR $PR"
# If a previous clear removed merge-approved but could not add the awaiting label, restore it even though
# merge-approved is now absent; otherwise a temporary forge outage hides the PR's waiting state forever.
if [ "$PENDING" = true ] && printf '%s\n' "$LBL" | grep -qx "$AL" && [ "$DRY" = 0 ]; then
  "$SF/bin/claimctl.sh" set-field "$K" awaitingLabelPending false
fi
if [ "$PENDING" = true ] && ! printf '%s\n' "$LBL" | grep -qx "$AL" && ! printf '%s\n' "$LBL" | grep -qx "$AP"; then
  if [ "$DRY" = 1 ]; then echo "WOULD add $AL on PR $PR: restore the awaiting label after an earlier failed add"; exit 0; fi
  retry cr_label_add "$R" "$PR" "$AL" >/dev/null 2>&1
  RC=$?
  if [ "$RC" != 0 ]; then
    echo "warning: still failed to add $AL on PR $PR (exit $RC); will retry next sweep"
    log "$K" clear-approval "still failed to add $AL on PR $PR (exit $RC); will retry next sweep"
    exit 0
  fi
  "$SF/bin/claimctl.sh" set-field "$K" awaitingLabelPending false
  log "$K" clear-approval "restored $AL on PR $PR after an earlier failed add"
  echo "restored $AL on PR $PR after an earlier failed add"
fi
printf '%s\n' "$LBL" | grep -qx "$AP" || exit 0
gh_try cr_view "$R" "$PR" headSha || dry_read_failed "cannot read the PR head for PR $PR"
CUR_HEAD=$(jq -r '.headSha // empty' < "$GH_TRY_FILE" 2>/dev/null) || dry_read_failed "cannot parse the PR head for PR $PR"
[ -n "$CUR_HEAD" ] || dry_read_failed "PR $PR head is missing from the response"
diff_sha_checked || dry_read_failed "cannot read the PR diff for PR $PR"
KEEP=0; CLEAN_KEEP=0; CARRY_CLEAN_MERGE=0
if [ "$DIFF_SHA" = "$WANT" ]; then
  KEEP=1
elif [ -n "$WANT_HEAD" ]; then
  base_only_carry_ok "$WANT_HEAD" "$CUR_HEAD" "$DRY"; prc=$?
  if [ "$prc" = 3 ]; then dry_read_failed "cannot read the compare diff for PR $PR"; fi
  if [ "$prc" = 0 ] && { [ "${CARRY_CLEAN_MERGE:-0}" = 1 ] || { [ -n "$WANT_PID" ] && [ -n "$WANT_SHAPE" ] && [ "$PATCH_ID" = "$WANT_PID" ] && [ "$PATCH_SHAPE" = "$WANT_SHAPE" ]; }; }; then
    KEEP=1
    [ "${CARRY_CLEAN_MERGE:-0}" = 1 ] && CLEAN_KEEP=1
  fi
else
  CARRY_REASON="approved head is missing"
fi
if [ "$KEEP" = 1 ]; then
  if [ "$CLEAN_KEEP" = 1 ]; then
    [ "$DRY" = 1 ] || log "$K" clear-approval "approval kept: clean merge of the base branch, no new code"
    echo "approval kept: clean merge of the base branch, no new code"
  fi
  exit 0
fi
if [ -z "$CARRY_REASON" ]; then
  if [ -z "$WANT_PID" ] || [ -z "$WANT_SHAPE" ]; then CARRY_REASON="recorded approval fingerprints are missing"
  elif [ "$PATCH_ID" != "$WANT_PID" ]; then CARRY_REASON="patch id differs"
  else CARRY_REASON="patch shape differs"
  fi
fi
if [ "$DRY" = 1 ]; then echo "WOULD clear $AP on PR $PR: the code changed after approval ($CARRY_REASON)"; exit 0; fi
# Swap the labels in one forge call, then re-read: never announce a clear or refresh the approval baseline unless
# merge-approved is confirmed gone. A failed swap is logged and retried by the next approvals.sh sweep.
ensure_label "$R" "$AL" FBCA04 "Software Factory: PR is green and reviewed, waiting for the owner's merge approval"
retry cr_label_swap "$R" "$PR" "$AL" "$AP" >/dev/null 2>&1
SWAP_RC=$?
REMOVED=0; ADDED=0
if gh_try cr_view "$R" "$PR" labels; then
  jq -re --arg n "$AP" '[.labels[]?] | index($n)' < "$GH_TRY_FILE" >/dev/null 2>&1 || REMOVED=1
  jq -re --arg n "$AL" '[.labels[]?] | index($n)' < "$GH_TRY_FILE" >/dev/null 2>&1 && ADDED=1
fi
if [ "$REMOVED" != 1 ]; then
  echo "failed to clear $AP on PR $PR (exit $SWAP_RC); approval not cleared, will retry next sweep"
  log "$K" clear-approval "failed to clear $AP on PR $PR (exit $SWAP_RC); approval not cleared, will retry next sweep"
  exit 0
fi
if [ "$ADDED" = 1 ]; then
  "$SF/bin/claimctl.sh" set-field "$K" awaitingLabelPending false
else
  "$SF/bin/claimctl.sh" set-field "$K" awaitingLabelPending true
  echo "warning: cleared $AP on PR $PR but failed to add $AL (exit $SWAP_RC); will restore it next sweep"
  log "$K" clear-approval "cleared $AP on PR $PR but failed to add $AL (exit $SWAP_RC); will restore it next sweep"
fi
mark_stale_pending
# Refresh the awaiting baseline to the new head, as merge.sh's void path does: the old snapshot must not match a fresh
# owner approval on this head, and awaitingSince must move so an old /merge comment cannot count as renewed approval.
PATCH_ID=""; PATCH_SHAPE=""
patch_id_checked "$CUR_HEAD" >/dev/null 2>&1 || true
"$SF/bin/claimctl.sh" set-field "$K" awaitingSince "$(date -u +%FT%TZ)"
"$SF/bin/claimctl.sh" set-field "$K" awaitingDiffSha "$DIFF_SHA"
"$SF/bin/claimctl.sh" set-field "$K" awaitingHead "$CUR_HEAD"
"$SF/bin/claimctl.sh" set-field "$K" awaitingPatchId "$PATCH_ID"
"$SF/bin/claimctl.sh" set-field "$K" awaitingPatchShape "$PATCH_SHAPE"
retry cr_comment "$R" "$PR" --body "The code of this PR changed after approval, so the earlier approval is void (reason: $CARRY_REASON). Approve again with the label $AP or a comment that is exactly $(approval_cmd). Authored by AI" >/dev/null 2>&1
log "$K" clear-approval "approval cleared: PR diff changed ($CARRY_REASON) (PR $PR)"
if [ "$ADDED" = 1 ]; then echo "cleared $AP on PR $PR: the diff changed after approval ($CARRY_REASON); added $AL"; else echo "cleared $AP on PR $PR: the diff changed after approval ($CARRY_REASON); will add $AL on the next sweep"; fi
exit 0
