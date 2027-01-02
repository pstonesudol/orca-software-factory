#!/bin/bash
# approval-diff.sh: shared forge retry and approval-diff comparison helpers, sourced by bin/merge.sh,
# bin/clear-approval.sh and bin/approvals.sh (through clear-approval.sh). Depends on lib.sh, diff-checks.sh and the forge layer.
# No behavior change: these functions used to live inline in bin/merge.sh; the approval cases in tests/merge-approval-suite.sh guard the move.

# gh_try CMD...: run a forge call up to 3 times (backoff 2s, then 5s). Stdout goes to the file $GH_TRY_FILE; the stderr of every
# failed attempt is printed to the merge log (this script's output) instead of being discarded. Returns 1 only after the last attempt.
# Exception: when CMD is cr_compare_diff and it returns bin/forge-gitlab.sh's FG_COMPARE_DIFF_REFUSED (a permanent forge
# refusal, never a transient error), that exact code is returned at once with no retry, since the result cannot change on
# a later attempt; base_only_carry_ok relies on seeing it rather than a generic 1. Test hook: GH_TRY_FAST=1 skips the sleeps.
GH_TRY_FILE="$TMP/ghtry-$$.out"
gh_try() {
  local n=0 err="$TMP/ghtry-$$.err" d rc
  while :; do
    "$@" >"$GH_TRY_FILE" 2>"$err"; rc=$?
    if [ $rc -eq 0 ]; then rm -f "$err"; return 0; fi
    if [ "$1" = cr_compare_diff ] && [ $rc -eq "$FG_COMPARE_DIFF_REFUSED" ]; then
      echo "gh call permanently refused (not retried): ${*:1:4} :: $(head -c 300 "$err" | tr '\n' ' ')"
      rm -f "$err"; return $rc
    fi
    n=$((n+1)); echo "gh call failed (attempt $n of 3): ${*:1:4} :: $(head -c 300 "$err" | tr '\n' ' ')"
    if [ $n -ge 3 ]; then rm -f "$err"; return 1; fi
    d=2; [ $n -ge 2 ] && d=5; [ "${GH_TRY_FAST:-0}" = 1 ] || sleep $d
  done
}
# diff_sha_checked: sets DIFF_SHA to the hash of the PR diff (same hash as review-comment.sh). Retries like gh_try. If the diff cannot
# be read it returns 1 and leaves DIFF_SHA empty: callers must treat that as "unknown" (api_error), never as an empty or changed diff.
# Not run in a subshell on purpose: the retry messages go to the merge log.
DIFF_SHA=""
diff_sha_checked() {
  DIFF_SHA=""
  gh_try cr_diff "$R" "$PR" || return 1
  DIFF_SHA=$(shasum -a 256 < "$GH_TRY_FILE" | cut -c1-16)
  [ -n "$DIFF_SHA" ]
}
# clean_base_merge_ok OLD_HEAD NEW_HEAD [READ_ONLY]: the single shared entry point every caller uses to prove that
# NEW_HEAD is only a clean, automatic merge of the base branch into the approved head OLD_HEAD. Reads $CHECKOUT and
# $BASE_BRANCH, uses remote origin, and returns the result of git_clean_base_merge_ok in bin/diff-checks.sh; an empty or
# missing $CHECKOUT returns 1. READ_ONLY=1 runs the proof in a throwaway git dir so read-only callers write nothing to
# the checkout; the default real mode fetches into the checkout as before. Prints one short line to the script log when
# it keeps, like gh_try's diagnostics. GitLab updates a merge request by rebasing, so its new head is never a merge
# commit and this check simply never matches there: GitLab keeps today's behavior.
clean_base_merge_ok() { # OLD_HEAD NEW_HEAD [READ_ONLY]
  local old_head=$1 new_head=$2 read_only=${3:-0}
  [ -n "${CHECKOUT:-}" ] || return 1
  git_clean_base_merge_ok "$CHECKOUT" origin "$BASE_BRANCH" "$old_head" "$new_head" "$read_only" || return 1
  echo "clean merge of the base branch, no new code"
  return 0
}
# base_only_carry_ok OLD_HEAD NEW_HEAD decides whether the PR's own change at NEW_HEAD is still the change approved at
# OLD_HEAD because only the base branch moved. PATCH_ID and PATCH_SHAPE are left set for NEW_HEAD when its diff was read.
# CARRY_REASON is set to a short explanation on every mismatch path (patch id differs, patch shape differs, hunk headers
# changed with no base movement, base did not touch <file>, hunk position not explained in <file>, compare refused, or a
# missing/unreadable fingerprint) so callers can name why an approval or review was voided in logs and comments. Before
# giving up with patch id differs or patch shape differs, clean_base_merge_ok checks whether the new head is only a
# clean, automatic merge of the base branch: when it holds, CARRY_CLEAN_MERGE is set to 1, CARRY_REASON becomes
# "clean merge of the base branch, no new code" and the function returns 0; unknown or any other result never matches.
# CARRY_CLEAN_MERGE is reset to 0 on every entry to this function and each other function that reads fingerprints, so
# a keep decided in one block can never leak into the next.
# Returns 0 (match), 1 (mismatch: void the carry-over, or NEW_HEAD's compare diff is permanently unreadable per
# FG_COMPARE_DIFF_REFUSED: a collapsed, too-large or binary file, or a compare timeout, none of which would read any
# differently on a later sweep), 3 (forge API error fetching a merge-base, the base's changed files or own diff, or
# NEW_HEAD's compare diff when the failure was not FG_COMPARE_DIFF_REFUSED: unknown, retry) or 4 (OLD_HEAD compare diff
# could not be read). PATCH_ID, PATCH_SHAPE and the base-window check must all agree, or the clean base merge proof
# must hold; unknown never counts as the same.
# shellcheck disable=SC2034 # read by bin/merge.sh and bin/clear-approval.sh after base_only_carry_ok decides
CARRY_REASON=""
# shellcheck disable=SC2034 # read by bin/merge.sh and bin/clear-approval.sh after base_only_carry_ok decides
CARRY_CLEAN_MERGE=0
base_only_carry_ok() { # OLD_HEAD NEW_HEAD [READ_ONLY]
  local old_head=$1 new_head=$2 read_only=${3:-0}
  local old_diff="$TMP/cmp-old-$$.diff" new_diff="$TMP/cmp-new-$$.diff" base_files="$TMP/cmp-base-$$.txt" base_diff="$TMP/cmp-base-$$.diff"
  local old_pid old_shape old_hunks new_hunks old_mb new_mb new_rc hprc base_diff_rc hunk_reason
  PATCH_ID=""; PATCH_SHAPE=""; CARRY_REASON=""; CARRY_CLEAN_MERGE=0
  [ -n "$old_head" ] && [ -n "$new_head" ] || { CARRY_REASON="approved head is missing"; return 1; }
  gh_try cr_compare_diff "$R" "$BASE_BRANCH" "$old_head" || { CARRY_REASON="approved head compare unreadable"; return 4; }
  cp "$GH_TRY_FILE" "$old_diff" || { CARRY_REASON="approved head compare unreadable"; return 4; }
  diff_fingerprints "$old_diff" || { CARRY_REASON="approved head diff has no patch id"; return 1; }
  old_pid=$PATCH_ID; old_shape=$PATCH_SHAPE
  old_hunks=$(raw_hunk_hash "$old_diff")
  gh_try cr_compare_diff "$R" "$BASE_BRANCH" "$new_head"; new_rc=$?
  if [ $new_rc -ne 0 ]; then
    # A permanent forge refusal on the new head (collapsed/too-large/binary file, compare timeout) will never read
    # differently later: void the carry-over now, the same as an unreachable OLD_HEAD above, instead of returning 3
    # and retrying forever on a result that cannot change (PR 19 discussion r4941172543). Clear PATCH_ID/PATCH_SHAPE
    # first: they still hold OLD_HEAD's values here, and a caller that records them against NEW_HEAD on this void
    # path must never pair NEW_HEAD with fingerprints that describe a different head (PR 19 discussion r4947235738).
    if [ $new_rc -eq "$FG_COMPARE_DIFF_REFUSED" ]; then PATCH_ID=""; PATCH_SHAPE=""; CARRY_REASON="compare refused"; return 1; fi
    return 3
  fi
  cp "$GH_TRY_FILE" "$new_diff" || return 3
  diff_fingerprints "$new_diff" || { CARRY_REASON="new head diff has no patch id"; return 1; }
  new_hunks=$(raw_hunk_hash "$new_diff")
  if [ -z "$old_pid" ] || [ -z "$old_shape" ] || [ -z "$PATCH_ID" ] || [ -z "$PATCH_SHAPE" ]; then CARRY_REASON="patch shape differs"; return 1; fi
  if [ "$PATCH_ID" != "$old_pid" ]; then
    if clean_base_merge_ok "$old_head" "$new_head" "$read_only"; then
      CARRY_CLEAN_MERGE=1; CARRY_REASON="clean merge of the base branch, no new code"; return 0
    fi
    CARRY_REASON="patch id differs"; return 1
  fi
  if [ "$PATCH_SHAPE" != "$old_shape" ]; then
    if clean_base_merge_ok "$old_head" "$new_head" "$read_only"; then
      CARRY_CLEAN_MERGE=1; CARRY_REASON="clean merge of the base branch, no new code"; return 0
    fi
    CARRY_REASON="patch shape differs"; return 1
  fi
  gh_try cr_merge_base "$R" "$BASE_BRANCH" "$old_head" || return 3
  old_mb=$(tr -d '[:space:]' < "$GH_TRY_FILE")
  gh_try cr_merge_base "$R" "$BASE_BRANCH" "$new_head" || return 3
  new_mb=$(tr -d '[:space:]' < "$GH_TRY_FILE")
  [ -n "$old_mb" ] && [ -n "$new_mb" ] || return 3
  if [ "$old_mb" = "$new_mb" ]; then
    # No base movement between the two checks: any hunk shift is not explained by the base, so require exact hunk headers too.
    if [ "$old_hunks" != "$new_hunks" ]; then CARRY_REASON="hunk headers changed with no base movement"; return 1; fi
    return 0
  fi
  # The base branch moved: its own changed files and its own edit positions must explain every file whose hunk positions
  # shifted. A transient base_diff fetch or parse failure is unknown (return 3, retry); a permanent forge refusal on
  # the base-window comparison itself (an unrelated collapsed, too-large or binary file in that range, or a compare
  # timeout) will never read differently later, so it voids the carry-over now (return 1), the same as a permanent
  # refusal on the new head above, instead of retrying forever on a result that cannot change.
  gh_try cr_compare_files "$R" "$old_mb" "$new_mb" || return 3
  cp "$GH_TRY_FILE" "$base_files" || return 3
  gh_try cr_compare_diff "$R" "$old_mb" "$new_mb"; base_diff_rc=$?
  if [ $base_diff_rc -ne 0 ]; then
    if [ $base_diff_rc -eq "$FG_COMPARE_DIFF_REFUSED" ]; then CARRY_REASON="compare refused"; return 1; fi
    return 3
  fi
  cp "$GH_TRY_FILE" "$base_diff" || return 3
  hunk_reason=$(hunk_positions_ok "$old_diff" "$new_diff" "$base_files" "$base_diff"); hprc=$?
  case $hprc in
    0) ;;
    3)
      CARRY_REASON=${hunk_reason:-base window diff could not be parsed}
      return 3
      ;;
    *)
      # shellcheck disable=SC2034 # read by bin/merge.sh and bin/clear-approval.sh after base_only_carry_ok returns
      CARRY_REASON=${hunk_reason:-hunk position not explained}
      return 1
      ;;
  esac
  return 0
}
# base_clash_proof KEY PR: read-only proof that the reason an approved pull request needs a repair round is a
# failed required check caused by another merge into the base branch. Returns 0 only when all five hold:
#   1. the owner merge approval is recorded for this pull request (bin/approval.sh exits 0) and the claim
#      carries its awaitingHead baseline;
#   2. the claim records checksGreenHead and it differs from the current head;
#   3. the merge base with the base branch differs between checksGreenHead and the current head, so the base
#      branch really moved; equal, empty or unreadable merge bases are not proven;
#   4. base_only_carry_ok checksGreenHead currentHead 1 returns 0, so the update brought in base commits only
#      and left the pull request's own change the same;
#   5. the current required checks report a failure.
# Any missing, unreadable or unproven step returns 1, so callers count that round as a real problem.
# On success BASE_CLASH_HEAD is the current head the proof was made for.
# shellcheck disable=SC2034 # read by bin/recover.sh after base_clash_proof succeeds
BASE_CLASH_HEAD=""
base_clash_proof() { # KEY PR
  local key=$1 pr=$2 bindir claim green head raw lines rc mb_green mb_head
  bindir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
  claim="$(claim_dir "$key")/state.json"
  BASE_CLASH_HEAD=""
  [ -f "$claim" ] || return 1
  # 1. owner merge approval recorded for this PR, with its recorded awaiting baseline
  [ -n "$(jq -r '.awaitingHead // empty' "$claim" 2>/dev/null)" ] || return 1
  "$bindir/approval.sh" "$key" "$pr" >/dev/null 2>&1 || return 1
  # 2. a recorded green head from before the branch update, now different from the current head
  green=$(jq -r '.checksGreenHead // empty' "$claim" 2>/dev/null) || return 1
  [ -n "$green" ] || return 1
  raw=$(cr_view "$REPO_GH" "$pr" headSha 2>/dev/null) || return 1
  head=$(printf '%s' "$raw" | jq -r '.headSha // empty' 2>/dev/null) || return 1
  [ -n "$head" ] && [ "$head" != null ] || return 1
  [ "$green" != "$head" ] || return 1
  # 3. the base branch moved between the two checks: a different merge base with the base branch
  mb_green=$(retry cr_merge_base "$REPO_GH" "$BASE_BRANCH" "$green" 2>/dev/null) || return 1
  mb_head=$(retry cr_merge_base "$REPO_GH" "$BASE_BRANCH" "$head" 2>/dev/null) || return 1
  mb_green=$(printf '%s' "$mb_green" | tr -d '[:space:]')
  mb_head=$(printf '%s' "$mb_head" | tr -d '[:space:]')
  [ -n "$mb_green" ] && [ "$mb_green" != null ] || return 1
  [ -n "$mb_head" ] && [ "$mb_head" != null ] || return 1
  [ "$mb_green" != "$mb_head" ] || return 1
  # 4. base-only update proof, read only
  # shellcheck disable=SC2034 # read by base_only_carry_ok from approval-diff.sh
  R="$REPO_GH"
  # shellcheck disable=SC2034 # read by base_only_carry_ok from approval-diff.sh
  PR="$pr"
  base_only_carry_ok "$green" "$head" 1; rc=$?
  [ "$rc" -eq 0 ] || return 1
  # 5. current required checks report a failure
  raw=$(retry cr_checks "$REPO_GH" "$pr" 2>/dev/null) || return 1
  printf '%s' "$raw" | jq -e 'type=="array"' >/dev/null 2>&1 || return 1
  lines=$(printf '%s' "$raw" | checks_by_name 2>/dev/null) || return 1
  printf '%s\n' "$lines" | grep -q $'^fail\t' || return 1
  # shellcheck disable=SC2034 # read by bin/recover.sh after base_clash_proof succeeds
  BASE_CLASH_HEAD=$head
  return 0
}
# review_marker_state: read-only decision for the recorded factory review marker against the current head in $CUR_HEAD.
# Sets REVIEW_STATE to exactly one token: none (no APPROVED marker), same (reviewed head equals current head, reviewed
# diff hash equals the current diff hash, only the base branch moved under an unchanged own change, or the new head is
# only a clean, automatic merge of the base branch under an unchanged own change per base_only_carry_ok), changed (the
# PR own change differs from the reviewed head, including a permanent forge refusal or an unreachable reviewed head),
# or unknown (forge or network error after retries, including base_only_carry_ok returning 3). Call it directly, not in
# a command substitution: gh_try and base_only_carry_ok write diagnostics to stdout and they must stay in the script log.
# It posts nothing and leaves PATCH_ID, PATCH_SHAPE and CARRY_CLEAN_MERGE cleared on every return so approval work after
# it never reads fingerprints or a clean-merge keep from the reviewed head. Sets REVIEW_CLEAN_MERGE to 1 only when the
# review was kept because the new head is a clean, automatic merge of the base branch, so clear-approval.sh can log it.
REVIEW_STATE=""
# shellcheck disable=SC2034 # read by bin/clear-approval.sh after review_marker_state decides
REVIEW_CLEAN_MERGE=0
review_marker_state() { # [READ_ONLY]
  local head="${CUR_HEAD:-}" line chead cdiff cverdict token=unknown prc read_only=${1:-0}
  PATCH_ID=""; PATCH_SHAPE=""; CARRY_CLEAN_MERGE=0; REVIEW_CLEAN_MERGE=0
  if [ -n "$head" ] && gh_try cr_list_comments "$R" "$PR"; then
    if line=$(jq -r '[.[]|select(.body|startswith("<!-- factory-review:v1 "))|.body|split("\n")[0]]|last // empty' < "$GH_TRY_FILE" 2>/dev/null); then
      if [ -z "$line" ]; then
        token=none
      else
        chead=$(echo "$line" | sed -n 's/.*head=\([0-9a-f]*\).*/\1/p'); cdiff=$(echo "$line" | sed -n 's/.*diff=\([0-9a-f]*\).*/\1/p'); cverdict=$(echo "$line" | sed -n 's/.*verdict=\([A-Z_]*\).*/\1/p')
        if [ "$cverdict" != "APPROVED" ]; then
          token=none
        elif [ "$chead" = "$head" ]; then
          token=same
        elif [ -z "${DIFF_SHA:-}" ] && ! diff_sha_checked; then
          token=unknown
        elif [ "$cdiff" = "$DIFF_SHA" ]; then
          token=same
        else
          base_only_carry_ok "$chead" "$head" "$read_only"; prc=$?
          case $prc in
            0)
              token=same
              # shellcheck disable=SC2034 # read by bin/clear-approval.sh after review_marker_state decides
              [ "${CARRY_CLEAN_MERGE:-0}" = 1 ] && REVIEW_CLEAN_MERGE=1
              ;;
            3) token=unknown;;
            *) token=changed;;
          esac
        fi
      fi
    fi
  fi
  PATCH_ID=""; PATCH_SHAPE=""; CARRY_CLEAN_MERGE=0
  # shellcheck disable=SC2034 # read by bin/clear-approval.sh after review_marker_state decides
  REVIEW_STATE=$token
  return 0
}
# patch_id_for_head HEAD: sets PATCH_ID and PATCH_SHAPE for the PR's own change at HEAD (the compare diff of merge-base..HEAD)
# and records HEAD in PATCH_HEAD. On an API failure it returns 3; if the diff is empty or has no patch id it returns 1 and
# leaves PATCH_ID and PATCH_SHAPE empty. Callers must never treat an unknown patch id or shape as the same as a recorded one.
PATCH_ID=""
PATCH_SHAPE=""
PATCH_HEAD=""
patch_id_for_head() {
  local head=$1
  PATCH_ID=""; PATCH_SHAPE=""; CARRY_CLEAN_MERGE=0; PATCH_HEAD=$head
  [ -n "$head" ] || return 1
  gh_try cr_compare_diff "$R" "$BASE_BRANCH" "$head" || return 3
  diff_fingerprints "$GH_TRY_FILE"
}
# patch_id_checked [HEAD]: same as patch_id_for_head, reading the current PR head when HEAD is not given.
patch_id_checked() {
  local head=${1:-}
  PATCH_ID=""; PATCH_SHAPE=""
  # shellcheck disable=SC2034 # read by bin/merge.sh and bin/clear-approval.sh after patch_id_checked
  CARRY_CLEAN_MERGE=0
  # shellcheck disable=SC2034 # read by bin/merge.sh after patch_id_checked records the approved head
  PATCH_HEAD=""
  if [ -z "$head" ]; then
    gh_try cr_view "$R" "$PR" headSha || return 3
    head=$(jq -r .headSha < "$GH_TRY_FILE"); [ -n "$head" ] && [ "$head" != null ] || return 3
  fi
  patch_id_for_head "$head"
}
