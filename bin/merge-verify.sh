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
# record_review_head HEAD: when the factory review comment is accepted for HEAD (including a carried-over base-only
# update), keep the claim's reviewPostedHead aligned so recover.sh and bin/status.sh see the same fresh approval.
# Also record the local branch head at that moment in reviewPostedLocalHead, so plain status.sh --json can tell an
# unchanged local ref is behind the forge head until that local ref moves.
record_review_head() {
  local cur lhead
  cur=$(jq -r '.reviewPostedHead // empty' "$(claim_dir "$K")/state.json" 2>/dev/null) || cur=""
  [ "$cur" = "$1" ] && return 0
  lhead=$(local_branch_head "${CHECKOUT:-}" "factory/$K" 2>/dev/null) || lhead=""
  "$B/claimctl.sh" set-field "$K" reviewPostedHead "$1" >/dev/null 2>&1 || true
  if [ -n "$lhead" ]; then
    "$B/claimctl.sh" set-field "$K" reviewPostedLocalHead "$lhead" >/dev/null 2>&1 || true
  else
    "$B/claimctl.sh" set-field "$K" reviewPostedLocalHead null >/dev/null 2>&1 || true
  fi
}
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
  if [ "$chead" = "$head" ]; then
    record_review_head "$head"
    return 0
  fi
  if [ "$cdiff" = "$ds" ]; then
    if gh_try cr_comment "$R" "$PR" --body "<!-- factory-review:v1 head=$head diff=$cdiff verdict=APPROVED -->
Review carried over to head \`${head:0:12}\`: the PR diff is unchanged since the approved review of \`${chead:0:12}\` (only a branch update was added). Authored by AI"; then
      record_review_head "$head"
      return 0
    fi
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
    if gh_try cr_comment "$R" "$PR" --body "<!-- factory-review:v1 head=$head diff=$ds verdict=APPROVED -->
Review carried over to head \`${head:0:12}\`: the new head is only a clean, automatic merge of the base branch into the approved head \`${chead:0:12}\`, with no new code. Authored by AI"; then
      record_review_head "$head"
      log "$K" merge "review kept: clean merge of the base branch, no new code"
      return 0
    fi
    return 3
  fi
  if [ -n "$PATCH_ID" ] && [ -n "$PATCH_SHAPE" ]; then
    if gh_try cr_comment "$R" "$PR" --body "<!-- factory-review:v1 head=$head diff=$ds verdict=APPROVED -->
Review carried over to head \`${head:0:12}\`: the PR's own change has the same patch id, changed files and hunk structure, and base-window hunk positions, as the approved review of \`${chead:0:12}\` (only the base branch moved). Authored by AI"; then
      record_review_head "$head"
      return 0
    fi
    return 3
  fi
  return 1
}
# verify_candidate KEY PR [waiting]: verify one candidate against its latest head. Runs in a subshell whose fail and
# api_error drop only that candidate. waiting skips only the owner approval signal and requires the current head to
# equal the claim's awaitingHead before verify_common runs, so a waiting check never posts a carried-over review comment.
verify_candidate() { # KEY PR [waiting]
  local K=$1 PR=$2 WAITING=${3:-} F want want_pid want_shape want_head prc cur_head ck crc lines st st_raw unknown_reads arc
  F="$(claim_dir "$K")/state.json"
  [ "$(jq -r '.reviewApproved // false' "$F" 2>/dev/null)" = "true" ] || fail "code review approval is not recorded on the claim (claimctl.sh set-field $K reviewApproved true)"
  ck=$(retry cr_checks "$R" "$PR" 2>/dev/null); crc=$?
  [ "$crc" -eq 0 ] || api_error "could not read the required checks of PR $PR"
  lines=$(printf '%s' "$ck" | checks_by_name)
  checks_ok "$lines" || fail "CI not green on PR $PR: $(checks_brief "$lines")"
  unknown_reads=0
  while :; do
    st_raw=$(retry cr_view "$R" "$PR" mergeable 2>/dev/null) || api_error "could not read the merge state of PR $PR"
    st=$(printf '%s\n' "$st_raw" | jq -r '.mergeable // empty' 2>/dev/null)
    [ -n "$st" ] || api_error "could not read the merge state of PR $PR"
    case "$st" in
      clean|behind) break;;
      unknown)
        if [ "$WAITING" = waiting ]; then fail "merge state is not clean: $st"; fi
        unknown_reads=$((unknown_reads + 1))
        if [ "$unknown_reads" -ge 6 ]; then fail "merge state is not clean: $st"; fi
        [ "${GH_TRY_FAST:-0}" = 1 ] || sleep 15
        ;;
      *) fail "merge state is not clean: $st";;
    esac
  done
  if [ "$WAITING" = waiting ]; then
    want_head=$(jq -r '.awaitingHead // empty' "$F" 2>/dev/null)
    cur_head=$(retry cr_view "$R" "$PR" headSha 2>/dev/null | jq -r '.headSha // empty' 2>/dev/null) || cur_head=""
    [ -n "$cur_head" ] || api_error "could not read the head of PR $PR"
    [ -n "$want_head" ] && [ "$cur_head" = "$want_head" ] || fail "current head ${cur_head:0:12} does not match the claim awaitingHead ${want_head:0:12} on PR $PR"
  fi
  verify_common
  if [ "$WAITING" != waiting ]; then
    "$B/approval.sh" "$K" "$PR" >/dev/null
    arc=$?
    case "$arc" in
      0) ;;
      1) fail "no owner approval signal for PR $PR";;
      *) api_error "could not read the owner approval signal for PR $PR";;
    esac
  fi
  diff_sha_checked || api_error "could not read the diff of PR $PR"
  want=$(jq -r '.awaitingDiffSha // empty' "$F" 2>/dev/null)
  want_pid=$(jq -r '.awaitingPatchId // empty' "$F" 2>/dev/null)
  want_shape=$(jq -r '.awaitingPatchShape // empty' "$F" 2>/dev/null)
  want_head=$(jq -r '.awaitingHead // empty' "$F" 2>/dev/null)
  if [ -n "$want" ] && [ "$DIFF_SHA" != "$want" ]; then
    cur_head="$VERIFIED_HEAD"
    if [ -n "$want_head" ]; then
      base_only_carry_ok "$want_head" "$cur_head"; prc=$?
    else
      prc=1
    fi
    [ "$prc" -eq 3 ] && api_error "could not compare the approved head of PR $PR"
    if [ "$prc" -eq 0 ] && { [ "${CARRY_CLEAN_MERGE:-0}" = 1 ] || { [ -n "$want_pid" ] && [ -n "$want_shape" ] && [ "$PATCH_ID" = "$want_pid" ] && [ "$PATCH_SHAPE" = "$want_shape" ]; }; }; then
      :
    else
      fail "approval diff fingerprints no longer match the head of PR $PR"
    fi
  fi
  printf '%s\n' "$VERIFIED_HEAD"
}
# Conditions that do not depend on the branch being up to date (merge.requires, minus CI and merge state).
# shellcheck disable=SC2120 # bin/merge.sh passes ready; this file's own call passes no argument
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
    else (.result.issue.labels[] | .name) end
  ' 2>/dev/null) || api_error "could not parse the labels of $K from Linear"
  if printf '%s\n' "$labels" | grep -qE 'needs-human|security'; then fail "blocking label on $K"; fi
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

# Poll interval, in seconds, for open review threads while a gated wait runs. FACTORY_THREAD_POLL_SECONDS overrides it
# for tests (0 means every round); an invalid value falls back to 180. The first read happens one interval after the
# wait starts. THREAD_MSG names the open thread from the most recent open_threads_read result 1.
THREAD_POLL_SECONDS=180
THREAD_POLL_LAST=0
# shellcheck disable=SC2034 # read by the sourcing merge scripts after open_threads_read sets it
THREAD_MSG=""
# shellcheck disable=SC2034 # read by the sourcing merge scripts after the helpers set them
thread_poll_start() {
  local v=${FACTORY_THREAD_POLL_SECONDS:-180}
  if [[ "$v" =~ ^[0-9]+$ ]]; then THREAD_POLL_SECONDS=$v; else THREAD_POLL_SECONDS=180; fi
  THREAD_POLL_LAST=$(now_epoch)
}
# thread_poll_due: return 0 when an interval passed since the last read, updating THREAD_POLL_LAST even when that read
# fails so a failed read waits a full interval before the next attempt. Otherwise return 1.
thread_poll_due() {
  local now
  now=$(now_epoch)
  if [ $(( now - THREAD_POLL_LAST )) -ge "$THREAD_POLL_SECONDS" ]; then
    THREAD_POLL_LAST=$now
    return 0
  fi
  return 1
}
# open_threads_read REPO PR: read the review threads of one pull request once, no retry. Returns 2 when the call fails
# or the answer is not an array whose items all carry a boolean isResolved, 0 when every thread is resolved, and 1 when
# at least one is open with THREAD_MSG set to "unresolved review threads: <count>: <name>". The name names the author,
# path:line and url (or the thread id when there is no url) of the first open thread and adds "and N more" when several
# are open; untrusted fields have control characters stripped, dashes replaced and the name capped at 300 characters.
# The comment body is never printed, and the JSON is always piped to jq on standard input, never passed as an argument.
open_threads_read() { # REPO PR
  local repo=$1 pr=$2 out rc msg
  THREAD_MSG=""
  out=$(cr_list_review_threads "$repo" "$pr" 2>/dev/null); rc=$?
  [ "$rc" -eq 0 ] || return 2
  [ -n "$out" ] || return 2
  printf '%s' "$out" | jq -e 'type=="array" and all(.[]; (type=="object") and ((.isResolved|type)=="boolean"))' >/dev/null 2>&1 || return 2
  msg=$(printf '%s' "$out" | jq -r '
    def clean: tostring | gsub("[[:cntrl:]]"; "") | gsub("[\u2013\u2014]"; "-");
    def cap300: .[0:300];
    [ .[] | select(.isResolved == false) ] as $open
    | ($open | length) as $n
    | if $n == 0 then empty
      else
        ($open[0]) as $t
        | (($t.author // "") | clean | cap300) as $author
        | (($t.path // "") | clean | cap300) as $path
        | (($t.line // "") | tostring | if . == "null" then "" else clean | .[0:40] end) as $line
        | (if (($t.url // "") | tostring | length) > 0 then (($t.url // "") | clean | cap300) else (($t.id // "") | clean | cap300) end) as $where
        | ("\($author) \($path):\($line) \($where)" | cap300) as $name
        | "unresolved review threads: \($n): \($name)\(if $n > 1 then " and \($n - 1) more" else "" end)"
      end
  ' 2>/dev/null) || return 2
  [ -n "$msg" ] || return 0
  # shellcheck disable=SC2034 # read by the sourcing merge scripts after open_threads_read returns 1
  THREAD_MSG=$msg
  return 1
}
