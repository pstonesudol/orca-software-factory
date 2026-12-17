#!/bin/bash
# merge.sh ISSUE PR "squash subject"
# Merge mode per ticket (see effective_mode in lib.sh): auto, or onApproval.
#   auto        : merge queue, then squash merge once every merge.requires condition holds.
#   onApproval  : do everything up to a green, reviewed, conflict-free PR, then STOP: PR label awaiting-merge-approval,
#                 comments on the PR and the Linear issue, claim stage "awaiting-approval" (exit 5). The owner approves with the PR
#                 label merge-approved or a PR comment that is exactly /merge. bin/approvals.sh sees the signal and reruns this
#                 script, which then re-verifies every condition on the latest head, updates the branch, re-tests and merges.
# Merge queue: one PR at a time under the global merge-queue lock; per-PR lock so only one remediator or merger touches a PR.
# With merge.allowBotMerge false the onApproval stop still happens but says the PR is ready for the owner to merge by hand (nothing ever merges it).
# Exit: 0 merged, 2 needs human, 3 PR locked by someone else, 4 conflicts, 5 awaiting approval, 6 GitHub API error (retried next sweep),
#       7 waiting for automated reviewers, retry next sweep (merge.reviewWait configured and the head is not settled yet).
# Test hooks: DRY_MERGE=1 stops just before the real gh pr merge (exit 0, prints DRY_MERGE).
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/diff-checks.sh" || exit 2
K=$1; PR=$2; SUBJ=$3; R=$REPO_GH; B="$SF/bin"
"$B/lock.sh" acquire "pr-$PR" "merge-$K" 90 || { echo "PR $PR is locked: $(cat "$(lock_dir "pr-$PR")/owner.json")"; exit 3; }
HAVE_Q=0
cleanup() { rm -f "$GH_TRY_FILE" "$TMP/ghtry-$$.err" "$CI_ERR_FILE" "$TMP/reviewwait-$$.out" "$TMP/cmp-old-$$.diff" "$TMP/cmp-new-$$.diff" "$TMP/cmp-base-$$.txt" "$TMP/cmp-base-$$.diff"; "$B/lock.sh" release "pr-$PR"; [ "$HAVE_Q" = 1 ] && "$B/lock.sh" release merge-queue; }
trap cleanup EXIT
# Leaving the review wait through any terminal outcome (needs human, conflict, API error, or a successful merge started by
# a background review-wait relaunch) restores normal claim recovery and stale-claim handling: clear the wait ownership
# fields so recover.sh/watchdog.sh no longer treat this claim as waiting for automated reviews.
clear_review_wait() {
  local f
  f="$(claim_dir "$K")/state.json"
  if jq -e '((.reviewWaitUntil // null) != null) or ((.reviewWaitHead // null) != null)' "$f" >/dev/null 2>&1; then
    "$B/claimctl.sh" set-field "$K" reviewWaitUntil null
    "$B/claimctl.sh" set-field "$K" reviewWaitHead null
  fi
}
fail() { clear_review_wait; echo "$1"; log "$K" merge "NEEDS HUMAN: $1"; exit ${2:-2}; }
[ -n "$CHECKS_RE" ] && [[ "$REQUIRED_COUNT" =~ ^[1-9][0-9]*$ ]] || fail "missing or invalid repository CI configuration"
# CI_ERR_FILE: cr_checks's own stderr for the most recent req() call, as a real file, never a variable req() sets:
# req() is normally called as "s=$(req)", a command substitution, which runs the whole function in a subshell, so any
# plain variable assignment inside it (the previous round's $CI_ERR) is thrown away the instant the subshell exits and
# never reaches wait_ci at all (the exact bug this round's item 2 is: "CI error: " with nothing after it). A file
# redirect does not have this problem: the shell opens and truncates "2>$CI_ERR_FILE" before the subshell is even
# forked, so the bytes a failed cr_checks writes land on disk regardless of which subshell wrote them, and any caller
# can read the same file back after req() returns. Removed by cleanup() below along with the other temp files.
CI_ERR_FILE=$(mktemp "${TMPDIR:-/tmp}/merge-cr-checks.XXXXXX")
# req: prints the comma-joined state list on stdout, exit 0, same as before. cr_checks returns its own specific exit
# code (3, forge-gitlab.sh's FG_CHECKS_FATAL) only for a pipeline that has definitively ended with no jobs at all
# (most commonly: the account is not verified for CI) -- a permanent result, never worth retrying. retry() (bin/lib.sh)
# does not repeat that one exit code; every other nonzero exit (a dropped connection, a transient 5xx, and so on) is
# retried by retry() as always, and if still failing after that is treated by wait_ci (below) as transient: it keeps
# looping on it within its usual ~40 minute budget, the same as a GitHub outage has always gotten, rather than ending
# the sweep as NEEDS HUMAN over what the next sweep could have read cleanly a few seconds later.
req() {
  local out rc
  out=$(retry cr_checks "$R" "$PR" 2>"$CI_ERR_FILE"); rc=$?
  [ $rc -eq 0 ] || return $rc
  printf '%s' "$out" | jq -r --arg re "$CHECKS_RE" '[.[]|select(.name|test($re))|.state]|join(",")'
}
checks_ok() { # all matching required checks are pass and at least requiredCheckCount (default 2) of them exist
  local s=$1 need=$REQUIRED_COUNT
  if [ -z "$s" ]; then [ "$FACTORY_ALLOW_NO_CHECKS" = 1 ]; return; fi
  [ "$(echo "$s" | tr ',' '\n' | wc -l | tr -d ' ')" -ge "$need" ] || [ "$FACTORY_ALLOW_NO_CHECKS" = 1 ] || return 1
  ! echo "$s" | tr ',' '\n' | grep -qv '^pass$'
}
# WAIT_CI_MSG: the reason the most recent wait_ci call failed, for the caller's own fail/api_error message; set on
# every return (success or failure) so a caller never has to call req() a second time just to redisplay it.
WAIT_CI_MSG=""
wait_ci() {
  local s rc lasterr=""
  for _ in $(seq 1 80); do
    s=$(req); rc=$?
    "$B/claimctl.sh" heartbeat "$K" 2>/dev/null
    if [ $rc -ne 0 ]; then
      lasterr=$(cat "$CI_ERR_FILE" 2>/dev/null)
      if [ $rc -eq 3 ]; then WAIT_CI_MSG="CI error: $lasterr"; echo "$WAIT_CI_MSG"; return 1; fi
      [ "${GH_TRY_FAST:-0}" = 1 ] || sleep 30; continue
    fi
    case "$s" in *fail*) WAIT_CI_MSG="CI failed: $s"; echo "$WAIT_CI_MSG"; return 1;; esac
    checks_ok "$s" && { WAIT_CI_MSG=""; return 0; }
    [ "${GH_TRY_FAST:-0}" = 1 ] || sleep 30
  done
  if [ -n "$s" ]; then WAIT_CI_MSG="CI timeout: $s"; else WAIT_CI_MSG="CI timeout, last error: $lasterr"; fi
  echo "$WAIT_CI_MSG"; return 1
}
# merge.requires code-reviewer-approved: the PR must carry the factory review comment (bin/review-comment.sh) with verdict
# APPROVED for the latest head. update-branch only adds a merge commit, so a comment whose reviewed diff hash still equals the
# PR diff hash is carried over to the new head with a short comment instead of being rejected. When only the base branch moved
# the literal PR diff hash changes, so a comment whose PR own-change patch id and shape still match, and whose hunk line shifts
# are explained by the base branch's own history, is carried over too.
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
# base_only_carry_ok OLD_HEAD NEW_HEAD decides whether the PR's own change at NEW_HEAD is still the change approved at
# OLD_HEAD because only the base branch moved. PATCH_ID and PATCH_SHAPE are left set for NEW_HEAD when its diff was read.
# Returns 0 (match), 1 (mismatch: void the carry-over, or NEW_HEAD's compare diff is permanently unreadable per
# FG_COMPARE_DIFF_REFUSED: a collapsed, too-large or binary file, or a compare timeout, none of which would read any
# differently on a later sweep), 3 (forge API error fetching a merge-base, the base's changed files or own diff, or
# NEW_HEAD's compare diff when the failure was not FG_COMPARE_DIFF_REFUSED: unknown, retry) or 4 (OLD_HEAD compare diff
# could not be read). PATCH_ID, PATCH_SHAPE and the base-window check must all agree; unknown never counts as the same.
base_only_carry_ok() {
  local old_head=$1 new_head=$2
  local old_diff="$TMP/cmp-old-$$.diff" new_diff="$TMP/cmp-new-$$.diff" base_files="$TMP/cmp-base-$$.txt" base_diff="$TMP/cmp-base-$$.diff"
  local old_pid old_shape old_hunks new_hunks old_mb new_mb new_rc hprc base_diff_rc
  PATCH_ID=""; PATCH_SHAPE=""
  [ -n "$old_head" ] && [ -n "$new_head" ] || return 1
  gh_try cr_compare_diff "$R" "$BASE_BRANCH" "$old_head" || return 4
  cp "$GH_TRY_FILE" "$old_diff" || return 4
  diff_fingerprints "$old_diff" || return 1
  old_pid=$PATCH_ID; old_shape=$PATCH_SHAPE
  old_hunks=$(raw_hunk_hash "$old_diff")
  gh_try cr_compare_diff "$R" "$BASE_BRANCH" "$new_head"; new_rc=$?
  if [ $new_rc -ne 0 ]; then
    # A permanent forge refusal on the new head (collapsed/too-large/binary file, compare timeout) will never read
    # differently later: void the carry-over now, the same as an unreachable OLD_HEAD above, instead of returning 3
    # and retrying forever on a result that cannot change (PR 19 discussion r4941172543). Clear PATCH_ID/PATCH_SHAPE
    # first: they still hold OLD_HEAD's values here, and a caller that records them against NEW_HEAD on this void
    # path must never pair NEW_HEAD with fingerprints that describe a different head (PR 19 discussion r4947235738).
    if [ $new_rc -eq "$FG_COMPARE_DIFF_REFUSED" ]; then PATCH_ID=""; PATCH_SHAPE=""; return 1; fi
    return 3
  fi
  cp "$GH_TRY_FILE" "$new_diff" || return 3
  diff_fingerprints "$new_diff" || return 1
  new_hunks=$(raw_hunk_hash "$new_diff")
  [ -n "$old_pid" ] && [ -n "$old_shape" ] && [ "$PATCH_ID" = "$old_pid" ] && [ "$PATCH_SHAPE" = "$old_shape" ] || return 1
  gh_try cr_merge_base "$R" "$BASE_BRANCH" "$old_head" || return 3
  old_mb=$(tr -d '[:space:]' < "$GH_TRY_FILE")
  gh_try cr_merge_base "$R" "$BASE_BRANCH" "$new_head" || return 3
  new_mb=$(tr -d '[:space:]' < "$GH_TRY_FILE")
  [ -n "$old_mb" ] && [ -n "$new_mb" ] || return 3
  if [ "$old_mb" = "$new_mb" ]; then
    # No base movement between the two checks: any hunk shift is not explained by the base, so require exact hunk headers too.
    [ "$old_hunks" = "$new_hunks" ] || return 1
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
    [ $base_diff_rc -eq "$FG_COMPARE_DIFF_REFUSED" ] && return 1
    return 3
  fi
  cp "$GH_TRY_FILE" "$base_diff" || return 3
  hunk_positions_ok "$old_diff" "$new_diff" "$base_files" "$base_diff"; hprc=$?
  case $hprc in
    0) ;;
    3) return 3;;
    *) return 1;;
  esac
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
  PATCH_ID=""; PATCH_SHAPE=""; PATCH_HEAD=$head
  [ -n "$head" ] || return 1
  gh_try cr_compare_diff "$R" "$BASE_BRANCH" "$head" || return 3
  diff_fingerprints "$GH_TRY_FILE"
}
# patch_id_checked [HEAD]: same as patch_id_for_head, reading the current PR head when HEAD is not given.
patch_id_checked() {
  local head=${1:-}
  PATCH_ID=""; PATCH_SHAPE=""; PATCH_HEAD=""
  if [ -z "$head" ]; then
    gh_try cr_view "$R" "$PR" headSha || return 3
    head=$(jq -r .headSha < "$GH_TRY_FILE"); [ -n "$head" ] && [ "$head" != null ] || return 3
  fi
  patch_id_for_head "$head"
}
# review_comment_ok returns 0 (approved review for the latest head), 1 (review comment missing, not APPROVED, or stale: a real
# failure) or 3 (forge API or network error after 3 attempts: not a verdict on the review, retried by the next sweep).
# Sets VERIFIED_HEAD to the head sha it just read, before anything else can move the branch: the squash merge step
# pins to this value on the GitLab path instead of reading the head again right before merging, which would leave a
# gap for an unreviewed push to slip through between the last check and the merge call.
VERIFIED_HEAD=""
review_comment_ok() {
  local head ds line chead cdiff cverdict prc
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
  # Carry the review over only when the patch ids and shape (files, hunk count/order, section context) match, and the base
  # branch's own history explains any hunk line shifts; unknown never counts as the same.
  base_only_carry_ok "$chead" "$head"; prc=$?
  case $prc in
    0) ;;
    3) return 3;;
    *) return 1;; # mismatch or an unreachable old review head (force-push, rebase, 404): stale review, not an API retry
  esac
  if [ -n "$PATCH_ID" ] && [ -n "$PATCH_SHAPE" ]; then
    gh_try cr_comment "$R" "$PR" --body "<!-- factory-review:v1 head=$head diff=$ds verdict=APPROVED -->
Review carried over to head \`${head:0:12}\`: the PR's own change has the same patch id, changed files, hunk order and section context, and base-window hunk positions, as the approved review of \`${chead:0:12}\` (only the base branch moved). Authored by AI" && return 0
    return 3
  fi
  return 1
}
# An API or network error is not a failed merge rule: log it without NEEDS HUMAN, release the locks (EXIT trap) and exit 6. The
# claim keeps its stage, so approvals.sh (stage awaiting-approval) or recover.sh (stage merging) runs merge.sh again on the next sweep.
api_error() { clear_review_wait; echo "api error, will retry on next sweep: $1"; log "$K" merge "api error, will retry on next sweep: $1"; exit 6; }
# review_wait_state: prints one token line and sets RW_UNTIL and RW_NOTE. Tokens:
#   settled              no reviewWait, GitLab (ignored with a log line), or every listed check completed and every listed bot reviewed head
#   wait:<missing>       not settled yet and the deadline has not passed
#   timeout:<missing>    not settled and maxMinutes since the head was pushed (or the first-observed fallback) have passed
# Any read error from cr_checks, cr_list_reviews or cr_head_pushed counts as not settled until the deadline, then as a timeout
# with the error text named. The deadline is stored once per head on the claim as reviewWaitUntil so sweeps never extend it.
RW_UNTIL=""; RW_NOTE=""
review_wait_state() {
  local cfg checks bots maxi head short now deadline existing_until existing_head
  local checks_out checks_rc reviews_out reviews_rc pushed_out pushed_rc pushed pushed_epoch
  local item err read_err="" missing="" combined
  RW_UNTIL=""; RW_NOTE=""
  cfg=$(review_wait)
  case "$cfg" in ""|null) echo settled; return 0;; esac
  if [ "$FORGE" = gitlab ]; then log "$K" merge "reviewWait ignored on GitLab"; echo settled; return 0; fi
  checks=$(printf '%s' "$cfg" | jq -r '.checks[]?' 2>/dev/null)
  bots=$(printf '%s' "$cfg" | jq -r '.bots[]?' 2>/dev/null)
  maxi=$(printf '%s' "$cfg" | jq -r '.maxMinutes // 20' 2>/dev/null)
  [[ "$maxi" =~ ^[1-9][0-9]*$ ]] || maxi=20
  head="$VERIFIED_HEAD"; short="${head:0:7}"
  [ -n "$head" ] || { head="unknown"; short="unknown"; read_err="could not determine the current head"; }

  checks_rc=0
  checks_out=$(cr_checks "$R" "$PR" 2>&1) || checks_rc=$?
  if [ $checks_rc -eq 0 ] && printf '%s' "$checks_out" | jq -e 'type=="array"' >/dev/null 2>&1; then
    while IFS= read -r item; do
      [ -n "$item" ] || continue
      # A check is complete only when it has a terminal run and no pending run for the same name: statusCheckRollup keeps
      # an older completed duplicate alongside a newer pending replacement (bin/forge-github.sh), and that older run must
      # never settle the wait while its replacement is still running.
      printf '%s' "$checks_out" | jq -e --arg n "$item" \
        '[.[] | select(.name==$n)] as $runs
         | ($runs | any(.state=="pass" or .state=="fail" or .state=="other"))
           and ($runs | all(.state!="pending"))' >/dev/null 2>&1 \
        || missing="${missing:+$missing; }check $item did not complete on head $short within $maxi minutes"
    done <<< "$checks"
  else
    err=$(printf '%s' "$checks_out" | tr '\n' ' ' | sed 's/  */ /g; s/^ //; s/ $//' | cut -c1-200)
    read_err="could not read checks for head $short within $maxi minutes: ${err:-cr_checks failed}"
  fi

  reviews_rc=0
  reviews_out=$(cr_list_reviews "$R" "$PR" 2>&1) || reviews_rc=$?
  if [ $reviews_rc -eq 0 ] && printf '%s' "$reviews_out" | jq -e 'type=="array"' >/dev/null 2>&1; then
    while IFS= read -r item; do
      [ -n "$item" ] || continue
      printf '%s' "$reviews_out" | jq -e --arg b "$item" --arg h "$head" \
        'any(.[]; .author==$b and .commitId==$h)' >/dev/null 2>&1 \
        || missing="${missing:+$missing; }$item did not review head $short within $maxi minutes"
    done <<< "$bots"
  else
    err=$(printf '%s' "$reviews_out" | tr '\n' ' ' | sed 's/  */ /g; s/^ //; s/ $//' | cut -c1-200)
    read_err="${read_err:+$read_err; }could not read reviews for head $short within $maxi minutes: ${err:-cr_list_reviews failed}"
  fi

  pushed_rc=0
  pushed_out=$(cr_head_pushed "$R" "$PR" 2>&1) || pushed_rc=$?
  pushed=$(printf '%s' "$pushed_out" | head -n1 | tr -d '\r' | sed 's/^ //; s/ $//')
  pushed_epoch=""
  [ $pushed_rc -eq 0 ] && [ -n "$pushed" ] && pushed_epoch=$(iso_to_epoch "$pushed")
  if [ -z "$pushed_epoch" ]; then
    err=$(printf '%s' "$pushed_out" | tr '\n' ' ' | sed 's/  */ /g; s/^ //; s/ $//' | cut -c1-200)
    read_err="${read_err:+$read_err; }could not read head push time for head $short within $maxi minutes: ${err:-cr_head_pushed failed}"
  fi

  if [ -z "$missing" ] && [ -z "$read_err" ]; then echo settled; return 0; fi
  if [ -n "$missing" ] && [ -n "$read_err" ]; then combined="$missing; $read_err"
  else combined="${missing:-$read_err}"; fi

  now=$(now_epoch)
  existing_until=$(jq -r '.reviewWaitUntil // empty' "$(claim_dir "$K")/state.json" 2>/dev/null)
  existing_head=$(jq -r '.reviewWaitHead // empty' "$(claim_dir "$K")/state.json" 2>/dev/null)
  if [[ "$existing_until" =~ ^[0-9]+$ ]] && { [ -z "$existing_head" ] || [ "$existing_head" = "$head" ]; }; then
    deadline=$existing_until
  elif [ -n "$pushed_epoch" ]; then
    deadline=$(( pushed_epoch + maxi*60 ))
  else
    deadline=$(( now + maxi*60 ))
  fi
  RW_UNTIL="$deadline"
  if [ "$now" -ge "$deadline" ]; then
    RW_NOTE=" Review wait timed out: $combined."
    echo "timeout:$combined"
  else
    echo "wait:$combined"
  fi
}
# Conditions that do not depend on the branch being up to date (merge.requires, minus CI and merge state).
verify_common() { # [ready]: "ready" skips only the allowBotMerge check, for the first pass that parks the PR as green and reviewed
  local un="" base revs me blocked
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
  retry orca linear issue "$K" --json | jq -r '[.result.issue.labels[].name]|join(",")' | grep -q -E 'needs-human|security' && fail "blocking label on $K"
  if [ "$1" = ready ]; then jq -e '.enabled==true' "$POL" >/dev/null || fail "policy is disabled"
  else jq -e '.enabled==true and .merge.allowBotMerge==true' "$POL" >/dev/null || fail "policy forbids merge"; fi
  review_comment_ok; rc=$?
  case $rc in
    0) ;;
    3) api_error "could not read PR $PR or its review comment from GitHub after 3 attempts";;
    *) fail "no factory review comment with verdict APPROVED for the latest head on PR $PR (bin/review-comment.sh)";;
  esac
}
MODE=$(effective_mode "$K"); echo "merge mode for $K: $MODE"
case "$MODE" in auto|onApproval) ;; *) fail "invalid merge mode";; esac
APPROVED_HOW=""

BOT_MERGE=false
jq -e '.merge.allowBotMerge==true' "$POL" >/dev/null && BOT_MERGE=true
if [ "$BOT_MERGE" = false ] || [ "$MODE" = "onApproval" ]; then
  [ "$(jq -r '.reviewApproved // false' "$(claim_dir "$K")/state.json")" = "true" ] || fail "code review approval is not recorded on the claim (claimctl.sh set-field $K reviewApproved true)"
  wait_ci || fail "CI not green: $WAIT_CI_MSG"
  PRST=$(retry cr_view "$R" "$PR" mergeable | jq -r .mergeable); [ "$PRST" != "conflict" ] || fail "merge conflicts with $BASE_BRANCH, remediation needed" 4
  if [ "$BOT_MERGE" = true ]; then verify_common; else verify_common ready; fi
  if [ "$BOT_MERGE" = true ] && APPROVED_HOW=$("$B/approval.sh" "$K" "$PR"); then echo "approval signal: $APPROVED_HOW"
  else
    STAGE=$(jq -r .stage "$(claim_dir "$K")/state.json"); AL=$(awaiting_label); AP=$(approval_label); CMD=$(approval_cmd)
    # merge.reviewWait applies only to this parking step (green, reviewed PR waiting for owner approval). It never runs on
    # the approved merge path above, so an already approved PR (including a base-only update) merges without waiting.
    RW_NOTE=""
    if [ "$BOT_MERGE" = true ] && [ "$STAGE" != "awaiting-approval" ]; then
      RW_FILE="$TMP/reviewwait-$$.out"
      review_wait_state > "$RW_FILE"
      RW_TOKEN=$(cat "$RW_FILE")
      case "$RW_TOKEN" in
        wait:*)
          "$B/claimctl.sh" set-field "$K" prNumber "$PR"
          "$B/claimctl.sh" set-field "$K" repo "$R"
          "$B/claimctl.sh" set-field "$K" mergeSubject "$SUBJ"
          "$B/claimctl.sh" set-field "$K" reviewWaitHead "$VERIFIED_HEAD"
          "$B/claimctl.sh" set-field "$K" reviewWaitUntil "$RW_UNTIL"
          log "$K" merge "waiting for reviews: ${RW_TOKEN#wait:}"
          echo "waiting for reviewers: ${RW_TOKEN#wait:}"
          exit 7;;
      esac
    fi
    # Parking (on time out or when settled) retires the wait fields so later recover/watchdog sweeps treat the claim normally.
    clear_review_wait
    # Read the diff hash BEFORE anything changes (label, stage, comments): if GitHub cannot be read, nothing is half done.
    if [ "$STAGE" != "awaiting-approval" ]; then
      diff_sha_checked || api_error "could not read the diff of PR $PR from GitHub after 3 attempts"
      patch_id_checked || true
    fi
    ensure_label "$R" "$AL" FBCA04 "Software Factory: PR is green and reviewed, waiting for the owner's merge approval"
    ensure_label "$R" "$AP" 0E8A16 "Owner approval for the Software Factory to squash merge this PR"
    cr_label_add "$R" "$PR" "$AL" >/dev/null 2>&1
    if [ "$STAGE" != "awaiting-approval" ]; then
      "$B/claimctl.sh" set-stage "$K" awaiting-approval
      "$B/claimctl.sh" set-field "$K" awaitingSince "$(date -u +%FT%TZ)"
      "$B/claimctl.sh" set-field "$K" prNumber "$PR"
      "$B/claimctl.sh" set-field "$K" repo "$R"
      "$B/claimctl.sh" set-field "$K" mergeSubject "$SUBJ"
      "$B/claimctl.sh" set-field "$K" awaitingDiffSha "$DIFF_SHA"
      "$B/claimctl.sh" set-field "$K" awaitingHead "$PATCH_HEAD"
      "$B/claimctl.sh" set-field "$K" awaitingPatchId "$PATCH_ID"
      "$B/claimctl.sh" set-field "$K" awaitingPatchShape "$PATCH_SHAPE"
      if [ "$BOT_MERGE" = true ]; then
        MSG="This PR is green, reviewed and conflict free. The Software Factory is waiting for the owner's merge approval before it squash merges. To approve, add the label $AP or comment exactly $CMD on this PR.${RW_NOTE} Authored by AI"
        LINEAR_MSG="Waiting for merge approval on $(change_request_url "$PR"). Add the label $AP or comment exactly $CMD on the PR to approve.${RW_NOTE} Authored by AI"
      else
        MSG="This PR is green, reviewed and conflict free: it is ready for the owner to merge. Bot merging is switched off in the policy (merge.allowBotMerge is false), so the Software Factory will not merge it; please merge it yourself. Authored by AI"
        LINEAR_MSG="$(change_request_url "$PR") is ready for manual merge. Bot merging is switched off. Authored by AI"
      fi
      retry cr_comment "$R" "$PR" --body "$MSG" >/dev/null 2>&1
      retry orca linear comment add "$K" --body "$LINEAR_MSG" >/dev/null 2>&1
      log "$K" merge "awaiting merge approval, PR $PR"
    fi
    echo "awaiting approval for PR $PR"; exit 5
  fi
fi

"$B/claimctl.sh" set-stage "$K" merge-queue
end=$(( $(now_epoch) + 120*60 ))
until "$B/lock.sh" acquire merge-queue "merge-$K-pr$PR" 60; do "$B/claimctl.sh" heartbeat "$K" 2>/dev/null; [ "$(now_epoch)" -ge "$end" ] && fail "merge queue wait timeout"; sleep 20; done
HAVE_Q=1
"$B/claimctl.sh" set-stage "$K" merging
wait_ci || fail "CI not green before update: $WAIT_CI_MSG"
UBS=$(cr_update_from_base "$R" "$PR"); ubs_rc=$?
# GitHub's update-branch never fails this call (it always prints updated or conflict); GitLab's rebase+poll can:
# a failed rebase call, an unreadable status, a timeout, or an unconfirmed base all come back as a nonzero exit with
# nothing useful on stdout, and must be treated as an API error to retry, never silently taken as "updated".
[ $ubs_rc -eq 0 ] || api_error "could not update PR $PR from $BASE_BRANCH"
echo "update from base: $UBS"
if [ "$UBS" = conflict ]; then fail "merge conflicts with $BASE_BRANCH, remediation needed" 4; fi
sleep 60
wait_ci || fail "CI not green after update-branch: $WAIT_CI_MSG"
for _ in 1 2 3 4 5 6; do st=$(retry cr_view "$R" "$PR" mergeable | jq -r .mergeable); case "$st" in unknown) sleep 15;; *) break;; esac; done
echo "state: $st"
[ "$st" = "clean" ] || fail "not clean: $st" "$([ "$st" = "conflict" ] && echo 4 || echo 2)"
verify_common
if [ "$FORGE" = gitlab ]; then
  # verify_common (review_comment_ok) just set VERIFIED_HEAD to the head it checked, but the CI check most recently
  # run (wait_ci, above) happened before that read, not after it: the head could in principle have moved in between.
  # Confirm it has not, then check CI once more on it, before trusting VERIFIED_HEAD as the commit to merge; either
  # failing is an API error so the next sweep starts over from scratch, never a silent merge of unreviewed or red code.
  gh_try cr_view "$R" "$PR" headSha || api_error "could not re-read PR $PR's head before the final check"
  RECHECKED_HEAD=$(jq -r .headSha < "$GH_TRY_FILE")
  [ "$RECHECKED_HEAD" = "$VERIFIED_HEAD" ] || api_error "PR $PR's head moved after the last check (was ${VERIFIED_HEAD:0:12}, now ${RECHECKED_HEAD:0:12}), not merging"
  RS=$(req); rrc=$?; [ $rrc -eq 0 ] || RS=$(cat "$CI_ERR_FILE" 2>/dev/null)
  checks_ok "$RS" || api_error "CI is no longer green on PR $PR before merging: $RS"
fi
if [ "$MODE" = "onApproval" ]; then
  # Re-verify on the latest head: the approval must still hold and the code the owner approved must be what merges.
  "$B/approval.sh" "$K" "$PR" >/dev/null || fail "approval signal disappeared, not merging"
  CLAIM_F="$(claim_dir "$K")/state.json"
  WANT=$(jq -r '.awaitingDiffSha // empty' "$CLAIM_F")
  WANT_PID=$(jq -r '.awaitingPatchId // empty' "$CLAIM_F")
  WANT_SHAPE=$(jq -r '.awaitingPatchShape // empty' "$CLAIM_F")
  WANT_HEAD=$(jq -r '.awaitingHead // empty' "$CLAIM_F")
  # An unreadable diff is "unknown": exit 6 before touching the label, the stage or the merge. Only a diff that was read and differs voids.
  [ -z "$WANT" ] || diff_sha_checked || api_error "could not read the diff of PR $PR from GitHub after 3 attempts, approval kept, not merging"
  if [ -n "$WANT" ] && [ "$DIFF_SHA" != "$WANT" ]; then
    gh_try cr_view "$R" "$PR" headSha || api_error "could not read the compare diff of PR $PR after 3 attempts, approval kept, not merging"
    CUR_HEAD=$(jq -r .headSha < "$GH_TRY_FILE"); [ -n "$CUR_HEAD" ] && [ "$CUR_HEAD" != null ] || api_error "could not read the compare diff of PR $PR after 3 attempts, approval kept, not merging"
    if [ -n "$WANT_HEAD" ]; then
      base_only_carry_ok "$WANT_HEAD" "$CUR_HEAD"; prc=$?
    else
      # An older claim without its recorded head cannot prove the base moved: treat as a mismatch (void), never as a match.
      patch_id_checked "$CUR_HEAD"; prc=$?
      [ "$prc" = 0 ] && prc=1
    fi
    # A transient compare/API failure is "unknown", not a mismatch: keep the approval and retry next sweep. An unreachable
    # approved head (4, force-push or rebase) is not transient: it can never be read, so treat it as a mismatch (void)
    # below, the same as the review path does, instead of retrying forever.
    [ "$prc" = 3 ] && api_error "could not read the compare diff of PR $PR after 3 attempts, approval kept, not merging"
    if [ "$prc" = 0 ] && [ -n "$WANT_PID" ] && [ -n "$WANT_SHAPE" ] && [ "$PATCH_ID" = "$WANT_PID" ] && [ "$PATCH_SHAPE" = "$WANT_SHAPE" ]; then
      log "$K" merge "approval kept: only base moved"; echo "approval kept: only base moved"
    else
      cr_label_remove "$R" "$PR" "$(approval_label)" >/dev/null 2>&1
      "$B/claimctl.sh" set-stage "$K" awaiting-approval; "$B/claimctl.sh" set-field "$K" awaitingSince "$(date -u +%FT%TZ)"; "$B/claimctl.sh" set-field "$K" awaitingDiffSha "$DIFF_SHA"; "$B/claimctl.sh" set-field "$K" awaitingHead "$CUR_HEAD"; "$B/claimctl.sh" set-field "$K" awaitingPatchId "$PATCH_ID"; "$B/claimctl.sh" set-field "$K" awaitingPatchShape "$PATCH_SHAPE"
      retry cr_comment "$R" "$PR" --body "The code of this PR changed after it entered the approval queue, so the earlier approval is void. Approve again with the label $(approval_label) or a comment that is exactly $(approval_cmd). Authored by AI" >/dev/null 2>&1
      log "$K" merge "approval voided: PR diff changed"; echo "approval voided, awaiting again"; exit 5
    fi
  fi
fi
if [ "$DRY_MERGE" = 1 ]; then clear_review_wait; echo "DRY_MERGE: would squash merge PR $PR now (mode $MODE, approval ${APPROVED_HOW:-n/a})"; log "$K" merge "DRY_MERGE reached final step for PR $PR"; exit 0; fi
if [ "$FORGE" = gitlab ]; then
  # Pin the merge to VERIFIED_HEAD: review, conflicts and (just above) a fresh CI check have all been confirmed on
  # exactly this head. A fresh read here, right before merging, would reopen exactly the gap --sha is meant to close,
  # since a push landing in between would never be re-verified before merging it in.
  [ -n "$VERIFIED_HEAD" ] || api_error "no verified head sha was recorded before merging PR $PR"
  cr_squash_merge "$R" "$PR" "$SUBJ" "Authored by AI" "$VERIFIED_HEAD"
else
  cr_squash_merge "$R" "$PR" "$SUBJ" "Authored by AI"
fi
for _ in 1 2 3 4 5 6; do out=$(cr_view "$R" "$PR" state,mergeCommitSha 2>/dev/null | jq -r '.state+" "+(.mergeCommitSha//"")'); case "$out" in merged*) break;; esac; sleep 5; done
echo "$out"
case "$out" in merged*) clear_review_wait; log "$K" merge "PR $PR squash merged ${out#merged } (mode $MODE ${APPROVED_HOW:+approval: $APPROVED_HOW})"; exit 0;; *) fail "merge did not complete: $out";; esac
