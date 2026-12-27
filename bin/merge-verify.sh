#!/bin/bash
# merge-verify.sh: shared merge verification for bin/merge.sh and bin/merge-batch.sh, sourced after
# diff-checks.sh, approval-diff.sh and the forge layer. Callers define R, PR, K, GH_TRY_FILE, log, fail and
# api_error. Moved verbatim from bin/merge.sh so single merges keep the same behaviour.

# review_comment_ok returns 0 (approved review for the latest head), 1 (review comment missing, not APPROVED, or stale: a real
# failure) or 3 (forge API or network error after 3 attempts: not a verdict on the review, retried by the next sweep).
# Sets VERIFIED_HEAD to the head sha it just read, before anything else can move the branch: the squash merge step
# pins to this value on both forges instead of reading the head again right before merging, which would leave a
# gap for an unreviewed push to slip through between the last check and the merge call.
VERIFIED_HEAD=""
# shellcheck disable=SC2034 # read by the sourcing merge scripts after review_comment_ok sets it
review_comment_ok() {
  local head ds line chead cdiff cverdict prc
  CARRY_REASON=""
  gh_try cr_view "$R" "$PR" headSha || return 3
  head=$(jq -r .headSha < "$GH_TRY_FILE"); [ -n "$head" ] || { echo "cr_view returned an empty head"; return 3; }
  VERIFIED_HEAD="$head"
  diff_sha_checked || return 3
  ds=$DIFF_SHA
  gh_try cr_list_comments "$R" "$PR" || return 3
  line=$(jq -r '[.[]|select(.body|startswith("<!-- factory-review:v1 "))|.body|split("\n")[0]]|last // empty' < "$GH_TRY_FILE")
  [ -n "$line" ] || return 1
  chead=$(echo "$line" | sed -n 's/.*head=\([0-9a-f]*\).*/\1/p'); cdiff=$(echo "$line" | sed -n 's/.*diff=\([0-9a-f]*\).*/\1/p'); cverdict=$(echo "$line" | sed -n 's/.*verdict=\([A-Z_]*\).*/\1/p')
  [ "$cverdict" = "APPROVED" ] || return 1
  [ "$chead" = "$head" ] && return 0
  if [ "$cdiff" = "$ds" ]; then
    gh_try cr_comment "$R" "$PR" --body "<!-- factory-review:v1 head=$head diff=$cdiff verdict=APPROVED -->
Review carried over to head \`${head:0:12}\`: the PR diff is unchanged since the approved review of \`${chead:0:12}\` (only a branch update was added). Authored by AI" && return 0
    return 3
  fi
  # The base branch may have moved since the review, changing the literal PR diff while the PR's own change is the same.
  # Carry the review over only when the patch ids and shape (files, hunk count/order, mode lines) match, and the base
  # branch's own history explains any hunk line shifts; unknown never counts as the same.
  base_only_carry_ok "$chead" "$head"; prc=$?
  case $prc in
    0) ;;
    3) return 3;;
    *) return 1;; # mismatch or an unreachable old review head (force-push, rebase, 404): stale review, not an API retry
  esac
  if [ "${CARRY_CLEAN_MERGE:-0}" = 1 ]; then
    gh_try cr_comment "$R" "$PR" --body "<!-- factory-review:v1 head=$head diff=$ds verdict=APPROVED -->
Review carried over to head \`${head:0:12}\`: the new head is only a clean, automatic merge of the base branch into the approved head \`${chead:0:12}\`, with no new code. Authored by AI" || return 3
    log "$K" merge "review kept: clean merge of the base branch, no new code"
    return 0
  fi
  if [ -n "$PATCH_ID" ] && [ -n "$PATCH_SHAPE" ]; then
    gh_try cr_comment "$R" "$PR" --body "<!-- factory-review:v1 head=$head diff=$ds verdict=APPROVED -->
Review carried over to head \`${head:0:12}\`: the PR's own change has the same patch id, changed files and hunk structure, and base-window hunk positions, as the approved review of \`${chead:0:12}\` (only the base branch moved). Authored by AI" && return 0
    return 3
  fi
  return 1
}
# Conditions that do not depend on the branch being up to date (merge.requires, minus CI and merge state).
verify_common() { # [ready]: "ready" skips only the allowBotMerge check (global and repository), for the first pass that parks the PR as green and reviewed
  local un="" base revs me blocked lj labels
  gh_try cr_view "$R" "$PR" baseBranch || api_error "could not read PR base"
  base=$(jq -r .baseBranch < "$GH_TRY_FILE")
  [ "$base" = "$BASE_BRANCH" ] || fail "PR base is not $BASE_BRANCH"
  gh_try cr_unresolved_threads "$R" "$PR" \
    || api_error "could not read the review threads of PR $PR from GitHub after 3 attempts"
  un=$(cat "$GH_TRY_FILE")
  [ -n "$un" ] || api_error "GitHub returned no review thread count for PR $PR"
  [ "$un" = "0" ] || fail "unresolved review threads: $un"
  # no-changes-requested: the latest review per reviewer (anyone but the factory account) must not be
  # CHANGES_REQUESTED. cr_latest_reviews returns nothing on GitLab, so this is GitHub-only in practice.
  gh_try cr_latest_reviews "$R" "$PR" \
    || api_error "could not read the reviews of PR $PR from GitHub after 3 attempts"
  revs=$(cat "$GH_TRY_FILE")
  if [ -n "$revs" ] && [ "$revs" != "[]" ]; then
    gh_try cr_whoami "$R" || api_error "could not read the factory account login for PR $PR after 3 attempts"
    me=$(cat "$GH_TRY_FILE")
    blocked=$(printf '%s' "$revs" | jq -r --arg me "$me" '[.[] | select(.state=="CHANGES_REQUESTED" and .login!=$me) | .login] | unique | join(", ")')
    [ -z "$blocked" ] || fail "changes requested by $blocked"
  fi
  # Read the ticket labels without a pipeline: a failed, empty or malformed Linear answer is an API error to retry,
  # never "no blocking label". This applies to bin/merge.sh as well as the batch verification.
  lj=$(retry orca linear issue "$K" --json 2>/dev/null) || api_error "could not read the labels of $K from Linear after 3 attempts"
  [ -n "$lj" ] || api_error "could not read the labels of $K from Linear: the answer was empty"
  labels=$(printf '%s\n' "$lj" | jq -r '
    if ((.result | type) != "object")
       or ((.result.issue | type) != "object")
       or ((.result.issue.labels | type) != "array")
       or any(.result.issue.labels[]; (type != "object") or ((.name | type) != "string"))
    then error("malformed issue labels")
    else [.result.issue.labels[].name] | join(",") end
  ' 2>/dev/null) || api_error "could not parse the labels of $K from Linear"
  if printf '%s\n' "$labels" | grep -qE '(^|,)(needs-human|security)(,|$)'; then fail "blocking label on $K"; fi
  if [ "$1" = ready ]; then jq -e '.enabled==true' "$POL" >/dev/null || fail "policy is disabled"
  else
    jq -e '.enabled==true' "$POL" >/dev/null || fail "policy is disabled"
    allow_bot_merge || fail "policy forbids merge"
  fi
  review_comment_ok; rc=$?
  case $rc in
    0) ;;
    3) api_error "could not read PR $PR or its review comment from GitHub after 3 attempts";;
    *) fail "no factory review comment with verdict APPROVED for the latest head on PR $PR (bin/review-comment.sh)${CARRY_REASON:+: $CARRY_REASON}";;
  esac
}
