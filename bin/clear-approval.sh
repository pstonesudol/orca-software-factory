#!/bin/bash
# clear-approval.sh [--dry] KEY PR
# Clear a stale merge-approved label after a maintenance push changes the PR's own diff, and restore
# awaiting-merge-approval. Idempotent and always exits 0: the authoritative approval verdict stays in bin/merge.sh.
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/diff-checks.sh"
. "$(dirname "$0")/approval-diff.sh"
DRY=0
if [ "${1:-}" = "--dry" ]; then DRY=1; shift; fi
K=${1:-}; PR=${2:-}; R=$REPO_GH
cleanup() { rm -f "$GH_TRY_FILE" "$TMP/ghtry-$$.err" "$TMP/cmp-old-$$.diff" "$TMP/cmp-new-$$.diff" "$TMP/cmp-base-$$.txt" "$TMP/cmp-base-$$.diff"; }
trap cleanup EXIT
[ -n "$K" ] && [ -n "$PR" ] || exit 0
F="$(claim_dir "$K")/state.json"
[ -f "$F" ] || exit 0
WANT=$(jq -r '.awaitingDiffSha // empty' "$F" 2>/dev/null)
[ -n "$WANT" ] || exit 0
WANT_HEAD=$(jq -r '.awaitingHead // empty' "$F" 2>/dev/null)
WANT_PID=$(jq -r '.awaitingPatchId // empty' "$F" 2>/dev/null)
WANT_SHAPE=$(jq -r '.awaitingPatchShape // empty' "$F" 2>/dev/null)
AP=$(approval_label); AL=$(awaiting_label)
gh_try cr_view "$R" "$PR" labels || exit 0
LBL=$(jq -r '.labels[]?' < "$GH_TRY_FILE" 2>/dev/null)
printf '%s\n' "$LBL" | grep -qx "$AP" || exit 0
gh_try cr_view "$R" "$PR" headSha || exit 0
CUR_HEAD=$(jq -r '.headSha // empty' < "$GH_TRY_FILE" 2>/dev/null)
[ -n "$CUR_HEAD" ] || exit 0
diff_sha_checked || exit 0
KEEP=0
if [ "$DIFF_SHA" = "$WANT" ]; then
  KEEP=1
elif [ -n "$WANT_HEAD" ]; then
  base_only_carry_ok "$WANT_HEAD" "$CUR_HEAD"; prc=$?
  if [ "$prc" = 3 ]; then exit 0; fi
  if [ "$prc" = 0 ] && [ -n "$WANT_PID" ] && [ -n "$WANT_SHAPE" ] && [ "$PATCH_ID" = "$WANT_PID" ] && [ "$PATCH_SHAPE" = "$WANT_SHAPE" ]; then KEEP=1; fi
fi
[ "$KEEP" = 1 ] && exit 0
if [ "$DRY" = 1 ]; then echo "WOULD clear $AP on PR $PR: the code changed after approval"; exit 0; fi
cr_label_remove "$R" "$PR" "$AP" >/dev/null 2>&1
cr_label_add "$R" "$PR" "$AL" >/dev/null 2>&1
retry cr_comment "$R" "$PR" --body "The code of this PR changed after approval, so the earlier approval is void. Approve again with the label $AP or a comment that is exactly $(approval_cmd). Authored by AI" >/dev/null 2>&1
log "$K" clear-approval "approval cleared: PR diff changed (PR $PR)"
echo "cleared $AP on PR $PR: the diff changed after approval; added $AL"
exit 0
