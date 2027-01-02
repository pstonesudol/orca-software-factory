#!/bin/bash
# merge-batch.sh: merge two or more approved pull requests of one repository with one CI run.
# Reads one candidate per line on stdin as KEY<TAB>PR<TAB>SUBJECT. Exit codes: 0 all merged, 2 needs human (tree mismatch,
# unreadable tree after the merges, a member whose merge state is unknown after the merge call, or only part of the tested
# group merged), 3 merge queue busy, 6 forge API error (retry next sweep), 8 not applicable (caller uses today's single
# path), 9 none merged or batch discarded and the single path started for the candidates (skipped when
# FACTORY_BATCH_NO_FALLBACK=1). An unknown member is never called open or not merged and never starts on the single path: it
# gets one NEEDS HUMAN output line, log line and Linear comment, leaves its claim for bin/recover.sh on a later sweep, and
# the batch exits 2; the signal path shares that handling. A refused merge is retried once when the pull request is open
# with an unchanged head and the base tip is still what this batch left there; a signal after every member merged runs the
# same tree comparison once and keeps the signal exit code. Dropped candidates start on the single path after locks are
# released on exits 0, 2 and 9, never on exit 8.
# Test hooks: GH_TRY_FAST=1 skips sleeps, FACTORY_CI_POLL_SECONDS overrides the 30 second check poll interval,
# FACTORY_MERGE_QUEUE_WAIT_MINUTES bounds the wait for the merge queue lock, FACTORY_BATCH_NO_FALLBACK=1 skips single relaunches.
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/diff-checks.sh" || exit 2
. "$(dirname "$0")/approval-diff.sh" || exit 2
. "$(dirname "$0")/merge-queue.sh" || exit 2
. "$(dirname "$0")/merge-verify.sh" || exit 2
. "$(dirname "$0")/test-rerun.sh" || exit 2

B="$SF/bin"; R="$REPO_GH"
HAVE_Q=0; CREATED_BUILD=0; CREATED_TEST=0; BUILD_DELETE_REPORTED=0; TEST_DELETE_REPORTED=0
BUILD_BRANCH=""; TEST_BRANCH=""; BATCH_SHA=""; BASE_TIP=""; CI_ERR_FILE=""; MERGE_ERR_FILE=""
BUILD_MERGE_OUT=""; BUILD_MERGE_ERR=""
MERGING_STARTED=0; BATCH_REPORTED=0; SIGNAL_RC=""
SIGNAL_KEPT_N=0; SIGNAL_MERGED_N=0
TREE_ERR=""; NEW_TIP=""; MAIN_TREE=""; BATCH_TREE=""; TREE_READ_DONE=0; TREE_REPORTED=0; TREE_RESULT_RC=0
QUEUE_LOCK_OWNER=""
N=0
C_KEYS=(); C_PRS=(); C_SUBJS=(); C_HEADS=(); C_READY=()
C_KEPT=(); C_LOCK=(); C_PRLOCK=(); C_MQ=(); C_MERGED=(); C_DROPPED=(); C_SIGNAL_STATE=(); C_UNKNOWN=()
C_CLAIM_OWNER=(); C_PR_OWNER=()
ACTIVE=()
BATCH_JSON=""
WAIT_CI_MSG=""
BATCH_FAIL_MSG=""
BATCH_FAIL_SIDE=""
BATCH_PM_DONE=0
BATCH_PM_RUN=""
BATCH_CANCEL_PM=0
BATCH_PMS_GATED=0
BATCH_BLOCKED=()
BATCH_BLOCKED_MSG=()

# delete_temp_branch BRANCH: retry the delete with the normal retry helper and return 0 when the branch is gone
# (deleted, or confirmed missing by the forge). The caller clears its creation flag only on 0.
delete_temp_branch() { # BRANCH
  local branch=$1
  [ -n "$branch" ] || return 0
  retry cr_delete_branch "$R" "$branch" >/dev/null 2>&1
}
# warn_temp_branch_left BRANCH: one output line and one log line naming a temporary branch that could not be deleted.
# The caller keeps its creation flag set and marks the branch reported so a later teardown call does not repeat it.
warn_temp_branch_left() { # BRANCH
  echo "merge-batch: could not delete temporary branch $1; bin/cleanup.sh removes it later"
  log "" merge-batch "could not delete temporary branch $1; bin/cleanup.sh removes it later"
}

# teardown_branches: delete the temporary test and build branches, clearing each creation flag only when its branch is
# gone. A delete that still fails after the retries prints one warning, keeps the flag set and marks the branch reported
# so a later teardown call does not repeat it; bin/cleanup.sh removes it later.
teardown_branches() {
  if [ "$CREATED_TEST" = 1 ] && [ -n "$TEST_BRANCH" ] && [ "$TEST_DELETE_REPORTED" = 0 ]; then
    if delete_temp_branch "$TEST_BRANCH"; then
      CREATED_TEST=0
    else
      TEST_DELETE_REPORTED=1
      warn_temp_branch_left "$TEST_BRANCH"
    fi
  fi
  if [ "$CREATED_BUILD" = 1 ] && [ -n "$BUILD_BRANCH" ] && [ "$BUILD_DELETE_REPORTED" = 0 ]; then
    if delete_temp_branch "$BUILD_BRANCH"; then
      CREATED_BUILD=0
    else
      BUILD_DELETE_REPORTED=1
      warn_temp_branch_left "$BUILD_BRANCH"
    fi
  fi
  return 0
}

teardown_all() {
  local i k pr
  teardown_branches
  i=0
  while [ "$i" -lt "$N" ]; do
    if [ "${C_MQ[$i]:-0}" = 1 ]; then
      mq_remove "${C_KEYS[$i]}" "${C_PRS[$i]}"
      C_MQ[$i]=0
    fi
    i=$((i+1))
  done
  if [ "$HAVE_Q" = 1 ]; then
    "$B/lock.sh" release merge-queue "$QUEUE_LOCK_OWNER" >/dev/null 2>&1 || true
    HAVE_Q=0
  fi
  i=0
  while [ "$i" -lt "$N" ]; do
    pr=${C_PRS[$i]}; k=${C_KEYS[$i]}
    if [ "${C_PRLOCK[$i]:-0}" = 1 ]; then
      "$B/lock.sh" release "pr-$pr" "${C_PR_OWNER[$i]}" >/dev/null 2>&1 || true
      C_PRLOCK[$i]=0
    fi
    if [ "${C_LOCK[$i]:-0}" = 1 ]; then
      "$B/claimctl.sh" unlock "$k" "${C_CLAIM_OWNER[$i]}" >/dev/null 2>&1 || true
      C_LOCK[$i]=0
    fi
    i=$((i+1))
  done
  return 0
}

cleanup() {
  local rc=$? signal_report=0
  trap - EXIT INT TERM HUP
  if [ -n "$SIGNAL_RC" ] && [ "$MERGING_STARTED" = 1 ] && [ "$BATCH_REPORTED" != 1 ]; then
    signal_report=1
    signal_prepare
  fi
  teardown_all
  rm -f "$GH_TRY_FILE" "$TMP/ghtry-$$.err" "$CI_ERR_FILE" "$MERGE_ERR_FILE" 2>/dev/null || true
  if [ "$signal_report" = 1 ]; then
    signal_finish || true
  fi
  exit "$rc"
}
trap cleanup EXIT
trap 'SIGNAL_RC=130; exit 130' INT
trap 'SIGNAL_RC=143; exit 143' TERM
trap 'SIGNAL_RC=129; exit 129' HUP

fail8() { echo "$1"; log "" merge-batch "$1"; exit 8; }
api_error() { echo "api error, will retry on next sweep: $1"; log "" merge-batch "api error, will retry on next sweep: $1"; exit 6; }

release_candidate() { # INDEX
  local i=$1 k=${C_KEYS[$1]} pr=${C_PRS[$1]}
  if [ "${C_MQ[$i]:-0}" = 1 ]; then
    mq_remove "$k" "$pr"
    C_MQ[$i]=0
  fi
  if [ "${C_PRLOCK[$i]:-0}" = 1 ]; then
    "$B/lock.sh" release "pr-$pr" "${C_PR_OWNER[$i]}" >/dev/null 2>&1 || true
    C_PRLOCK[$i]=0
  fi
  if [ "${C_LOCK[$i]:-0}" = 1 ]; then
    "$B/claimctl.sh" unlock "$k" "${C_CLAIM_OWNER[$i]}" >/dev/null 2>&1 || true
    C_LOCK[$i]=0
  fi
  return 0
}

refresh_all_locks() {
  local i k pr
  i=0
  while [ "$i" -lt "$N" ]; do
    if [ "${C_KEPT[$i]:-0}" = 1 ]; then
      k=${C_KEYS[$i]}; pr=${C_PRS[$i]}
      if [ "${C_LOCK[$i]:-0}" = 1 ]; then
        "$B/lock.sh" refresh "claim-$PROJECT_SLUG-$k" "${C_CLAIM_OWNER[$i]}" || return 1
        "$B/claimctl.sh" heartbeat "$k" 2>/dev/null || true
      fi
      if [ "${C_PRLOCK[$i]:-0}" = 1 ]; then
        "$B/lock.sh" refresh "pr-$pr" "${C_PR_OWNER[$i]}" || return 1
      fi
    fi
    i=$((i+1))
  done
  if [ "$HAVE_Q" = 1 ]; then
    "$B/lock.sh" refresh merge-queue "$QUEUE_LOCK_OWNER" || return 1
  fi
  return 0
}

# Keep every held lock and claim heartbeat fresh while waiting for the macOS pending job to post the run url before
# cancelling a batch run this batch started.
cancel_wait_refresh() {
  refresh_all_locks || api_error "lost a batch lock while waiting for the macOS run url"
}

launch_fallbacks() {
  local i k pr subj
  [ "${FACTORY_BATCH_NO_FALLBACK:-0}" = 1 ] && return 0
  i=0
  while [ "$i" -lt "$N" ]; do
    if [ "${C_KEPT[$i]:-0}" = 1 ] && [ "${C_MERGED[$i]:-0}" != 1 ] && [ "${C_UNKNOWN[$i]:-0}" != 1 ]; then
      k=${C_KEYS[$i]}; pr=${C_PRS[$i]}; subj=${C_SUBJS[$i]}
      launch_single_merge "$k" "$pr" "$subj"
    fi
    i=$((i+1))
  done
  return 0
}

# Start the single path for candidates the running batch dropped (conflict, verification failure, over maxSize). Busy
# candidates are never marked dropped: another process holds their lock and is working on them. Call only after
# teardown_all released the batch locks and the queue lock, and never on exit 8 where the caller starts every candidate.
launch_dropped() {
  local i k pr subj
  [ "${FACTORY_BATCH_NO_FALLBACK:-0}" = 1 ] && return 0
  i=0
  while [ "$i" -lt "$N" ]; do
    if [ "${C_DROPPED[$i]:-0}" = 1 ]; then
      C_DROPPED[$i]=0
      k=${C_KEYS[$i]}; pr=${C_PRS[$i]}; subj=${C_SUBJS[$i]}
      launch_single_merge "$k" "$pr" "$subj"
    fi
    i=$((i+1))
  done
  return 0
}

# report_partial_merged: give the partial-batch NEEDS HUMAN output, log line and single Linear comment for every
# member already recorded as merged, then finish those tickets. Sets BATCH_REPORTED so a signal never reports twice.
report_partial_merged() {
  local i k pr
  BATCH_REPORTED=1
  i=0
  while [ "$i" -lt "$N" ]; do
    if [ "${C_MERGED[$i]:-0}" = 1 ]; then
      k=${C_KEYS[$i]}; pr=${C_PRS[$i]}
      echo "NEEDS HUMAN: $k PR $pr merged in a partial batch: only part of the tested group was merged, so this combination on $BASE_BRANCH was not tested"
      log "$k" merge "NEEDS HUMAN: batch merged PR $pr but only part of the tested group was merged, so this combination on $BASE_BRANCH was not tested"
      retry orca linear comment add "$k" --body "Factory: PR $pr was merged in a batch, but only part of the tested group was merged, so this combination on $BASE_BRANCH was not tested. The ticket is finished; the remaining pull requests are tested again by the single merge path, and a human should check $BASE_BRANCH. Authored by AI" >/dev/null 2>&1 || true
    fi
    i=$((i+1))
  done
  i=0
  while [ "$i" -lt "$N" ]; do
    if [ "${C_MERGED[$i]:-0}" = 1 ]; then
      "$B/finish.sh" "${C_KEYS[$i]}" "${C_PRS[$i]}" || true
    fi
    i=$((i+1))
  done
  return 0
}

# read_member PR: print "state|mergeCommitSha|headSha" when the pull request view is readable, else nothing.
read_member() {
  local pr=$1 out
  out=$(retry cr_view "$R" "$pr" state,mergeCommitSha,headSha 2>/dev/null) || return 1
  printf '%s' "$out" | jq -r 'if type=="object" and ((.state // "")|type)=="string" and (.state|length)>0 then (.state|ascii_downcase) + "|" + ((.mergeCommitSha // "")|tostring) + "|" + ((.headSha // "")|tostring) else empty end' 2>/dev/null
}
# member_field VIEW POS: print one "|" separated field of a read_member view.
member_field() {
  local rv=$1 pos=$2 rest
  case "$pos" in
    1) printf '%s' "${rv%%|*}";;
    2) rest=${rv#*|}; printf '%s' "${rest%%|*}";;
    3) rest=${rv#*|}; printf '%s' "${rest#*|}";;
  esac
}
# report_unknown_member INDEX: one NEEDS HUMAN output line, one log line and one Linear comment naming the member
# whose merge state could not be read as unknown, never as open or not merged. Shared by the merge loop and signal path.
report_unknown_member() {
  local i=$1 k=${C_KEYS[$1]} pr=${C_PRS[$1]}
  C_UNKNOWN[$i]=1
  BATCH_REPORTED=1
  echo "NEEDS HUMAN: batch: $k PR $pr state unknown: could not read the merge state; base branch $BASE_BRANCH may hold an untested part of the tested group"
  log "$k" merge "NEEDS HUMAN: batch: PR $pr state unknown: could not read the merge state; base branch $BASE_BRANCH may hold an untested part of the tested group"
  retry orca linear comment add "$k" --body "Factory: PR $pr state unknown: could not read its merge state after the batch merge call, so base branch $BASE_BRANCH may hold an untested part of the tested group. The ticket is left for recovery on a later sweep; a human should check $BASE_BRANCH. Authored by AI" >/dev/null 2>&1 || true
}
# read_batch_trees: read the new base tip and the tested batch tree. Call before teardown_all deletes the temporary
# test branch. Sets TREE_ERR, MAIN_TREE and BATCH_TREE.
read_batch_trees() {
  TREE_ERR=""
  NEW_TIP=$(retry cr_branch_tip "$R" "$BASE_BRANCH" 2>/dev/null) || NEW_TIP=""
  if [[ ! "$NEW_TIP" =~ ^[0-9a-f]+$ ]]; then
    TREE_ERR="could not read the tip of $BASE_BRANCH after the batch merges"
    MAIN_TREE=""
  else
    MAIN_TREE=$(retry cr_commit_tree "$R" "$NEW_TIP" 2>/dev/null) || MAIN_TREE=""
    [ -n "$MAIN_TREE" ] || TREE_ERR="could not read the tree of $NEW_TIP"
  fi
  BATCH_TREE=$(retry cr_commit_tree "$R" "$BATCH_SHA" 2>/dev/null) || BATCH_TREE=""
  if [ -z "$TREE_ERR" ] && [ -z "$BATCH_TREE" ]; then
    TREE_ERR="could not read the tree of $TEST_BRANCH"
  fi
}
# report_batch_tree: after teardown_all, compare the saved trees once, finish the merged tickets, report NEEDS HUMAN
# and one Linear comment per ticket on a difference or unreadable tree, and start dropped candidates. Returns 0 when
# the trees match and 2 otherwise.
report_batch_tree() {
  local i k pr merged_n=0
  if [ "${TREE_REPORTED:-0}" = 1 ]; then return "$TREE_RESULT_RC"; fi
  TREE_REPORTED=1
  BATCH_REPORTED=1
  if [ -z "$TREE_ERR" ] && [ "$MAIN_TREE" = "$BATCH_TREE" ]; then
    i=0
    while [ "$i" -lt "$N" ]; do
      if [ "${C_KEPT[$i]:-0}" = 1 ]; then
        "$B/finish.sh" "${C_KEYS[$i]}" "${C_PRS[$i]}" || true
      fi
      i=$((i+1))
    done
    launch_dropped
    merged_n=0
    i=0
    while [ "$i" -lt "$N" ]; do
      [ "${C_MERGED[$i]:-0}" = 1 ] && merged_n=$((merged_n+1))
      i=$((i+1))
    done
    log "" merge-batch "batch merged $merged_n pull requests on $BASE_BRANCH, tree $MAIN_TREE matches the tested batch"
    TREE_RESULT_RC=0
    return 0
  fi
  i=0
  while [ "$i" -lt "$N" ]; do
    if [ "${C_KEPT[$i]:-0}" = 1 ]; then
      k=${C_KEYS[$i]}; pr=${C_PRS[$i]}
      if [ -n "$TREE_ERR" ]; then
        echo "NEEDS HUMAN: $k PR $pr merged in a batch but the comparison of $BASE_BRANCH with the tested batch branch could not be made: $TREE_ERR"
        log "$k" merge "NEEDS HUMAN: batch merged PR $pr but the comparison of $BASE_BRANCH with the tested batch branch could not be made: $TREE_ERR"
        retry orca linear comment add "$k" --body "Factory: PR $pr merged in a batch, but the comparison of the files on $BASE_BRANCH with the tested batch branch could not be made ($TREE_ERR). The ticket is finished; a human should check $BASE_BRANCH. Authored by AI" >/dev/null 2>&1 || true
      else
        echo "NEEDS HUMAN: $k PR $pr merged in a batch but $BASE_BRANCH tree $MAIN_TREE differs from the tested batch tree $BATCH_TREE"
        log "$k" merge "NEEDS HUMAN: batch merged PR $pr but $BASE_BRANCH tree $MAIN_TREE differs from tested batch tree $BATCH_TREE"
        retry orca linear comment add "$k" --body "Factory: PR $pr merged in a batch, but the files on $BASE_BRANCH ($MAIN_TREE) no longer match the tested batch branch ($BATCH_TREE). The ticket is finished; a human should check $BASE_BRANCH. Authored by AI" >/dev/null 2>&1 || true
      fi
    fi
    i=$((i+1))
  done
  i=0
  while [ "$i" -lt "$N" ]; do
    if [ "${C_KEPT[$i]:-0}" = 1 ]; then
      "$B/finish.sh" "${C_KEYS[$i]}" "${C_PRS[$i]}" || true
    fi
    i=$((i+1))
  done
  launch_dropped
  TREE_RESULT_RC=2
  return 2
}
# signal_prepare: called from cleanup on INT, TERM or HUP once the merge loop has started, before the temporary
# branches are deleted and the locks released. Reads the real state of every kept member: merged, open, closed or
# unknown (never merged or open when unreadable). Reports nothing by itself; signal_finish does the reporting after
# teardown released the locks.
signal_prepare() {
  local i k pr rv st kept=0 merged_n=0
  i=0
  while [ "$i" -lt "$N" ]; do
    if [ "${C_KEPT[$i]:-0}" = 1 ]; then
      kept=$((kept+1))
      C_MERGED[$i]=0
      C_UNKNOWN[$i]=0
      k=${C_KEYS[$i]}; pr=${C_PRS[$i]}
      rv=$(read_member "$pr") || rv=""
      st=$(member_field "$rv" 1)
      case "$st" in
        merged) C_SIGNAL_STATE[$i]=merged; C_MERGED[$i]=1; merged_n=$((merged_n+1));;
        open) C_SIGNAL_STATE[$i]=open;;
        closed) C_SIGNAL_STATE[$i]=closed;;
        *) C_SIGNAL_STATE[$i]=unknown;;
      esac
    fi
    i=$((i+1))
  done
  SIGNAL_KEPT_N=$kept
  SIGNAL_MERGED_N=$merged_n
  if [ "$kept" -gt 0 ] && [ "$merged_n" -ge "$kept" ]; then
    if [ "${TREE_READ_DONE:-0}" != 1 ]; then
      read_batch_trees
      TREE_READ_DONE=1
    fi
  fi
}
# signal_finish: after teardown, reports every unknown member through the shared handler, gives the existing partial
# report and finish for merged members when only part of the tested group merged, starts confirmed open members on the
# single path and leaves unknown members for recovery. Reports nothing when none merged and none is unknown.
signal_finish() {
  local i k kept=${SIGNAL_KEPT_N:-0} merged_n=${SIGNAL_MERGED_N:-0} has_unknown=0
  i=0
  while [ "$i" -lt "$N" ]; do
    if [ "${C_KEPT[$i]:-0}" = 1 ] && [ "${C_SIGNAL_STATE[$i]:-}" = unknown ]; then
      has_unknown=1
      report_unknown_member "$i"
    fi
    i=$((i+1))
  done
  if [ "$merged_n" -lt 1 ] && [ "$has_unknown" = 0 ]; then
    return 0
  fi
  if [ "$merged_n" -ge 1 ] && [ "$merged_n" -lt "$kept" ]; then
    report_partial_merged
  fi
  if [ "$merged_n" -ge 1 ] && [ "$merged_n" -ge "$kept" ]; then
    report_batch_tree || true
    return 0
  fi
  i=0
  while [ "$i" -lt "$N" ]; do
    if [ "${C_KEPT[$i]:-0}" = 1 ] && [ "${C_SIGNAL_STATE[$i]:-}" = open ]; then
      k=${C_KEYS[$i]}
      if start_mark_guard "$k" merge-batch; then
        "$B/claimctl.sh" set-stage "$k" merge-queue >/dev/null 2>&1 || true
        log "$k" merge "batch stopped before these PRs merged; falling back to single merge"
      else
        log "$k" merge "batch stopped before these PRs merged; start in progress, leaving the claim for the next sweep"
      fi
    fi
    i=$((i+1))
  done
  if [ "${FACTORY_BATCH_NO_FALLBACK:-0}" != 1 ]; then
    i=0
    while [ "$i" -lt "$N" ]; do
      if [ "${C_KEPT[$i]:-0}" = 1 ] && [ "${C_SIGNAL_STATE[$i]:-}" = open ]; then
        k=${C_KEYS[$i]}; pr=${C_PRS[$i]}; subj=${C_SUBJS[$i]}
        launch_single_merge "$k" "$pr" "$subj"
      fi
      i=$((i+1))
    done
  fi
  launch_dropped
  return 0
}

while IFS=$'\t' read -r k pr subj || [ -n "$k" ]; do
  [ -n "$k" ] || continue
  [ -n "$pr" ] || continue
  C_KEYS[$N]=$k; C_PRS[$N]=$pr; C_SUBJS[$N]=$subj
  C_HEADS[$N]=""; C_KEPT[$N]=0; C_LOCK[$N]=0; C_PRLOCK[$N]=0; C_MQ[$N]=0; C_MERGED[$N]=0; C_DROPPED[$N]=0; C_UNKNOWN[$N]=0
  C_CLAIM_OWNER[$N]="batch-$k-claim-$$"
  C_PR_OWNER[$N]="batch-$k-pr$pr-$$"
  N=$((N+1))
done

[ "$N" -ge 2 ] || fail8 "batching off: fewer than two approved candidates"
jq -e '.enabled==true' "$POL" >/dev/null 2>&1 || fail8 "batching off: policy is disabled"
BATCH_JSON=$(batch_config 2>/dev/null) || BATCH_JSON=""
[ -n "$BATCH_JSON" ] && [ "$BATCH_JSON" != null ] || fail8 "batching off: merge.batch is not enabled"
if ! printf '%s' "$BATCH_JSON" | jq -e 'type=="object"' >/dev/null 2>&1; then
  fail8 "batching off: merge.batch is not an object"
fi
if ! printf '%s' "$BATCH_JSON" | jq -e '.enabled==true' >/dev/null 2>&1; then
  fail8 "batching off: merge.batch is not enabled"
fi
[ "$FORGE" = github ] || fail8 "batching off: GitLab is not batched"
allow_bot_merge || fail8 "batching off: bots may not merge"
BATCH_MAX_INFO=$(batch_max_size "$BATCH_JSON")
MAX_SIZE=${BATCH_MAX_INFO%% *}
BATCH_MAX_STATUS=${BATCH_MAX_INFO#* }
if [ "$BATCH_MAX_STATUS" != set ]; then
  RAW_MAX=$(printf '%s' "$BATCH_JSON" | jq -r 'if has("maxSize") then (.maxSize | if type=="string" then . else tojson end) else "missing" end' 2>/dev/null)
  echo "batch: ignored merge.batch.maxSize: $RAW_MAX; using $MAX_SIZE"
  log "" merge-batch "ignored merge.batch.maxSize: $RAW_MAX; using $MAX_SIZE"
fi

STRICTNESS=$(retry cr_base_strict "$R" "$BASE_BRANCH" 2>/dev/null) || STRICTNESS=unknown
case "$STRICTNESS" in
  loose) ;;
  strict) fail8 "batching off: $BASE_BRANCH still requires branches to be up to date";;
  *) fail8 "batching off: $BASE_BRANCH could not be read";;
esac

# Lock each candidate without waiting. A busy candidate is dropped, never waited for. Each flag is set before the
# call so a signal that arrives while the call runs still finds it in teardown, and cleared only when the call
# certainly took nothing; every release is owner checked, so releasing a lock this run does not hold changes nothing.
i=0
while [ "$i" -lt "$N" ]; do
  k=${C_KEYS[$i]}; pr=${C_PRS[$i]}; co=${C_CLAIM_OWNER[$i]}; po=${C_PR_OWNER[$i]}
  C_LOCK[$i]=1
  CLAIM_LOCK_OWNER="$co" "$B/claimctl.sh" lock "$k" >/dev/null 2>&1; lrc=$?
  if [ "$lrc" -ne 0 ]; then
    C_LOCK[$i]=0
    echo "batch: drop $k PR $pr: claim busy"
    log "$k" merge "batch: claim busy, dropped from batch"
    i=$((i+1)); continue
  fi
  C_PRLOCK[$i]=1
  if ! "$B/lock.sh" acquire "pr-$pr" "$po" 90 >/dev/null 2>&1; then
    C_PRLOCK[$i]=0
    echo "batch: drop $k PR $pr: PR is locked"
    log "$k" merge "batch: PR $pr is locked, dropped from batch"
    "$B/claimctl.sh" unlock "$k" "$co" >/dev/null 2>&1 || true
    C_LOCK[$i]=0
    i=$((i+1)); continue
  fi
  C_KEPT[$i]=1
  i=$((i+1))
done
KEPT_COUNT=0
i=0
while [ "$i" -lt "$N" ]; do
  [ "${C_KEPT[$i]:-0}" = 1 ] && KEPT_COUNT=$((KEPT_COUNT+1))
  i=$((i+1))
done
[ "$KEPT_COUNT" -ge 2 ] || fail8 "batching off: fewer than two candidates remain after locks"

# Verify every candidate against its latest head. Each runs in a subshell whose fail/api_error drop only that candidate.
verify_candidate() { # KEY PR (runs in a subshell with its own fail/api_error)
  local K=$1 PR=$2 F want want_pid want_shape want_head prc cur_head ck crc lines st st_raw unknown_reads arc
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
        unknown_reads=$((unknown_reads + 1))
        if [ "$unknown_reads" -ge 6 ]; then fail "merge state is not clean: $st"; fi
        [ "${GH_TRY_FAST:-0}" = 1 ] || sleep 15
        ;;
      *) fail "merge state is not clean: $st";;
    esac
  done
  verify_common
  "$B/approval.sh" "$K" "$PR" >/dev/null
  arc=$?
  case "$arc" in
    0) ;;
    1) fail "no owner approval signal for PR $PR";;
    *) api_error "could not read the owner approval signal for PR $PR";;
  esac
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

i=0
while [ "$i" -lt "$N" ]; do
  if [ "${C_KEPT[$i]:-0}" = 1 ]; then
    k=${C_KEYS[$i]}; pr=${C_PRS[$i]}
    vout=$( (
      fail() { echo "batch: drop $K PR $PR: $1"; exit 2; }
      api_error() { echo "batch: drop $K PR $PR: $1"; exit 6; }
      # A live or unreadable startInProgress mark means a start is already under way for this claim;
      # leave it out of the batch without touching the claim, like any other candidate that cannot join.
      start_mark_guard "$k" merge-batch || fail "start in progress for PR $pr"
      verify_candidate "$k" "$pr"
    ) 2>&1 ); vrc=$?
    vhead=$(printf '%s\n' "$vout" | tail -n 1 | tr -d '\r')
    if [ "$vrc" -eq 0 ] && [[ "$vhead" =~ ^[0-9a-f]+$ ]]; then
      C_HEADS[$i]=$vhead
    else
      C_KEPT[$i]=0
      C_DROPPED[$i]=1
      echo "batch: drop $k PR $pr: verification failed"
      [ -n "$vout" ] && printf '%s\n' "$vout"
      log "$k" merge "batch: dropped during verification: $(printf '%s' "$vout" | tr '\n' ' ' | cut -c1-240)"
      release_candidate "$i"
    fi
  fi
  i=$((i+1))
done

# Order by approval time (merge-approved label event time, falling back to the claim awaitingSince), oldest first.
SORT_FILE=$(mktemp "$TMP/batch-sort.XXXXXX") || api_error "could not create a temporary file"
i=0
while [ "$i" -lt "$N" ]; do
  if [ "${C_KEPT[$i]:-0}" = 1 ]; then
    k=${C_KEYS[$i]}; pr=${C_PRS[$i]}; ep=""
    ev=$(retry cr_label_events "$R" "$pr" "$(approval_label)" 2>/dev/null) || ev=""
    if [ -n "$ev" ] && printf '%s' "$ev" | jq -e 'type=="array"' >/dev/null 2>&1; then
      at=$(printf '%s' "$ev" | jq -r '[.[] | select(.action=="labeled") | .at] | last // empty' 2>/dev/null)
      [ -n "$at" ] && ep=$(iso_to_epoch "$at" 2>/dev/null)
    fi
    if [ -z "$ep" ]; then
      since=$(jq -r '.awaitingSince // empty' "$(claim_dir "$k")/state.json" 2>/dev/null)
      [ -n "$since" ] && ep=$(iso_to_epoch "$since" 2>/dev/null)
    fi
    [[ "$ep" =~ ^[0-9]+$ ]] || ep=9999999999
    printf '%s\t%s\t%s\n' "$ep" "$pr" "$i" >> "$SORT_FILE"
  fi
  i=$((i+1))
done
LC_ALL=C sort -t$'\t' -k1,1n -k2,2n "$SORT_FILE" > "$SORT_FILE.sorted" 2>/dev/null || cp "$SORT_FILE" "$SORT_FILE.sorted"
while IFS=$'\t' read -r ep pr idx; do
  [ -n "$idx" ] || continue
  ACTIVE+=("$idx")
done < "$SORT_FILE.sorted"
rm -f "$SORT_FILE" "$SORT_FILE.sorted"
[ "${#ACTIVE[@]}" -ge 2 ] || fail8 "batching off: fewer than two candidates remain after verification"
pos=0
for idx in "${ACTIVE[@]}"; do
  if [ "$pos" -ge "$MAX_SIZE" ]; then
    k=${C_KEYS[$idx]}
    echo "batch: drop $k PR ${C_PRS[$idx]}: batch max size $MAX_SIZE"
    log "$k" merge "batch: over maxSize $MAX_SIZE, left for the single path"
    C_KEPT[$idx]=0
    C_DROPPED[$idx]=1
    release_candidate "$idx"
  fi
  pos=$((pos+1))
done
FINAL_ACTIVE=()
for idx in "${ACTIVE[@]}"; do
  [ "${C_KEPT[$idx]:-0}" = 1 ] && FINAL_ACTIVE+=("$idx")
done
ACTIVE=("${FINAL_ACTIVE[@]}")
[ "${#ACTIVE[@]}" -ge 2 ] || fail8 "batching off: fewer than two candidates remain after maxSize"

# The merge queue lock keeps the normal owner form merge-<KEY>-pr<PR>-<PID>, naming the first pull
# request of the batch as the lead and this batch process's PID, so status.sh and every other reader
# of the owner name understand it. If the lead is dropped later the lock keeps its name until the end.
LEAD_IDX=${ACTIVE[0]}
LEAD_KEY=${C_KEYS[$LEAD_IDX]}; LEAD_PR=${C_PRS[$LEAD_IDX]}
LEAD_ID=$(mq_id "$LEAD_KEY" "$LEAD_PR")
QUEUE_LOCK_OWNER="merge-$LEAD_KEY-pr$LEAD_PR-$$"

# Register every batched pull request with the advisory merge queue and wait for this repository's queue lock. The
# queue entry flag is set before mq_register so a signal during the write still removes the entry; a failed register
# that certainly wrote nothing clears it again.
for idx in "${ACTIVE[@]}"; do
  k=${C_KEYS[$idx]}; pr=${C_PRS[$idx]}
  since=$(jq -r '.awaitingSince // .reviewPostedAt // .stageStartedAt // empty' "$(claim_dir "$k")/state.json" 2>/dev/null)
  C_MQ[$idx]=1
  mq_register "$k" "$pr" "$since" || C_MQ[$idx]=0
  C_READY[$idx]="$MQ_REGISTERED_READY"
done
LEAD_READY=${C_READY[$LEAD_IDX]}
# Resolve merge.queue.maxPassOvers once in this process (logging a bad value at most once); mq_next inherits the value.
# shellcheck disable=SC2034 # read by mq_next in the command-substitution subshells below
MQ_MAX_PASS_OVERS=$(mq_max_pass_overs)
MQ_WAIT_MIN=${FACTORY_MERGE_QUEUE_WAIT_MINUTES:-330}
[[ "$MQ_WAIT_MIN" =~ ^[0-9]+$ ]] || MQ_WAIT_MIN=330
MQ_REFRESH_SEC=${MQ_REFRESH_SEC:-60}
[[ "$MQ_REFRESH_SEC" =~ ^[0-9]+$ ]] || MQ_REFRESH_SEC=60
MQ_LAST_REFRESH=0
end=$(( $(now_epoch) + MQ_WAIT_MIN*60 ))

# batch_is_own_id ID: true when ID is the queue entry of one of this batch's active pull requests.
batch_is_own_id() {
  local id=$1 idx own
  [ -n "$id" ] || return 1
  for idx in "${ACTIVE[@]}"; do
    own=$(mq_id "${C_KEYS[$idx]}" "${C_PRS[$idx]}")
    [ "$own" = "$id" ] && return 0
  done
  return 1
}

# batch_live_peers: ids of live waiting entries of this repository that are not members of this batch.
batch_live_peers() {
  local id
  while IFS= read -r id; do
    [ -n "$id" ] || continue
    batch_is_own_id "$id" && continue
    printf '%s\n' "$id"
  done < <(mq_live_others "$LEAD_KEY" "$LEAD_PR")
}

batch_refresh_tick() {
  local idx now
  now=$(now_epoch)
  if [ $(( now - MQ_LAST_REFRESH )) -ge "$MQ_REFRESH_SEC" ]; then
    for idx in "${ACTIVE[@]}"; do
      mq_refresh "${C_KEYS[$idx]}" "${C_PRS[$idx]}" 2>/dev/null || true
    done
    MQ_LAST_REFRESH=$(now_epoch)
  fi
}

batch_wake_gap() {
  local reset=${1:-1} room
  if mq_wake_check "$LEAD_KEY" "$LEAD_PR" "$reset"; then
    MQ_LAST_REFRESH=0
    room=$(( $(now_epoch) + $(mq_wake_grace_seconds) + $(mq_gap_seconds) + 20 ))
    [ "$room" -gt "$end" ] && end=$room
    log "" merge-batch "merge queue wake after a gap, holding the order for one waiting round"
    return 0
  fi
  return 1
}

batch_take_queue_lock() {
  if mq_in_grace || batch_wake_gap 0; then
    return 2
  fi
  HAVE_Q=1
  if ! "$B/lock.sh" acquire merge-queue "$QUEUE_LOCK_OWNER" 90 >/dev/null 2>&1; then
    HAVE_Q=0
    return 1
  fi
  if mq_in_grace || batch_wake_gap 0; then
    "$B/lock.sh" release merge-queue "$QUEUE_LOCK_OWNER" >/dev/null 2>&1 || true
    HAVE_Q=0
    return 2
  fi
  return 0
}

qrc=0
while :; do
  refresh_all_locks || api_error "lost a batch lock while waiting for the merge queue"
  for idx in "${ACTIVE[@]}"; do
    mq_touch "${C_KEYS[$idx]}" "${C_PRS[$idx]}" 2>/dev/null || true
  done
  batch_wake_gap 0 || true
  if mq_in_grace; then
    batch_refresh_tick
  elif batch_wake_gap 0; then
    batch_refresh_tick
  else
    mq_prune 2>/dev/null || true
    if [ -z "$(batch_live_peers)" ]; then
      batch_take_queue_lock; qrc=$?
      if [ "$qrc" = 0 ]; then break; fi
      batch_refresh_tick
    else
      batch_refresh_tick
      if batch_is_own_id "$(mq_next)"; then
        batch_take_queue_lock; qrc=$?
        if [ "$qrc" = 0 ]; then break; fi
        if [ "$qrc" = 2 ]; then batch_refresh_tick; fi
      fi
    fi
  fi
  batch_wake_gap || true
  if [ "$(now_epoch)" -ge "$end" ]; then
    echo "merge queue busy"
    log "" merge-batch "batch: merge queue busy, retry next sweep"
    exit 3
  fi
  [ "${GH_TRY_FAST:-0}" = 1 ] || sleep 20
done
if ! mq_record_turn "$LEAD_ID" "$LEAD_PR" "$LEAD_READY"; then
  log "$LEAD_KEY" merge-batch "could not record merge queue turn"
fi
mq_status_merging "$LEAD_KEY" "$LEAD_PR" 2>/dev/null || true

# Save the normal repository check values before the batch override replaces them, only once: the complete
# re-verification of each pull request's own head after the wait must still use these normal values. The temporary error
# files are created once here too and reused across every round.
NORMAL_CHECKS_RE="$CHECKS_RE"
NORMAL_REQUIRED_COUNT="$REQUIRED_COUNT"
OV_RE=$(printf '%s' "$BATCH_JSON" | jq -r 'if (.checksRe|type)=="string" and (.checksRe|length)>0 then .checksRe else empty end' 2>/dev/null)
# shellcheck disable=SC2034 # read by checks_by_name from bin/lib.sh
[ -n "$OV_RE" ] && CHECKS_RE="$OV_RE"
OV_COUNT=$(printf '%s' "$BATCH_JSON" | jq -r 'if (.requiredCheckCount|type)=="number" and .requiredCheckCount>=1 and .requiredCheckCount==(.requiredCheckCount|floor) then (.requiredCheckCount|floor|tostring) else empty end' 2>/dev/null)
# shellcheck disable=SC2034 # read by checks_ok from bin/lib.sh
[ -n "$OV_COUNT" ] && REQUIRED_COUNT="$OV_COUNT"
CI_ERR_FILE=$(mktemp "${TMPDIR:-/tmp}/merge-batch-checks.XXXXXX") || api_error "could not create a temporary file"
MERGE_ERR_FILE=$(mktemp "${TMPDIR:-/tmp}/merge-batch-build-merge.XXXXXX") || api_error "could not create a temporary file"

# merge_into_build_branch BRANCH HEAD KEY PR: merge one candidate into the temporary build branch with the same
# four-attempt retry as bin/lib.sh retry (no wait on exit 3, a wait between attempts). Capture standard output only,
# keep only the last attempt's result in BUILD_MERGE_OUT, and keep the last attempt's error text in BUILD_MERGE_ERR
# so a temporary failure followed by success cannot contaminate the result that is compared below.
merge_into_build_branch() {
  local branch=$1 head=$2 k=$3 pr=$4 n=0 rc
  BUILD_MERGE_OUT=""; BUILD_MERGE_ERR=""
  while :; do
    : > "$MERGE_ERR_FILE"
    BUILD_MERGE_OUT=$(cr_merge_into "$R" "$branch" "$head" "Batch build: merge PR $pr ($k)" 2>"$MERGE_ERR_FILE"); rc=$?
    if [ "$rc" -eq 0 ]; then BUILD_MERGE_ERR=""; return 0; fi
    BUILD_MERGE_ERR=$(cat "$MERGE_ERR_FILE" 2>/dev/null)
    [ "$rc" -eq 3 ] && return 3
    n=$((n+1)); [ "$n" -ge 4 ] && return 1
    [ "${GH_TRY_FAST:-0}" = 1 ] || sleep 5
  done
}

# build_batch ROUND: read a fresh base tip, create this round's temporary build branch (set before its create call and
# never cleared after a failed create, so teardown tries the delete), merge every kept member into it, and create the
# tested branch at the finished build tip. Rounds after the first get a -rN suffix after the PID so two rounds never
# share a branch name. A conflict leaves that candidate out for the single path. Round 1 stops with exit 8 when fewer
# than two members remain; a later round calls discard_batch instead so exit 8 can never make the caller start every
# original candidate including a blocked one.
build_batch() { # ROUND
  local round=$1 suffix idx k pr head merr mout remain
  BASE_TIP=$(retry cr_branch_tip "$R" "$BASE_BRANCH" 2>/dev/null) || api_error "could not read the tip of $BASE_BRANCH"
  [[ "$BASE_TIP" =~ ^[0-9a-f]+$ ]] || api_error "could not read the tip of $BASE_BRANCH"
  EPOCH=$(now_epoch)
  suffix=""
  [ "$round" -ge 2 ] && suffix="-r$round"
  BUILD_BRANCH="factory/batch-build/$PROJECT_SLUG-$EPOCH-$$$suffix"
  TEST_BRANCH="factory/batch/$PROJECT_SLUG-$EPOCH-$$$suffix"
  CREATED_BUILD=1
  retry cr_create_branch "$R" "$BUILD_BRANCH" "$BASE_TIP" >/dev/null 2>&1 || api_error "could not create $BUILD_BRANCH"
  for idx in "${ACTIVE[@]}"; do
    [ "${C_KEPT[$idx]:-0}" = 1 ] || continue
    k=${C_KEYS[$idx]}; pr=${C_PRS[$idx]}; head=${C_HEADS[$idx]}
    if ! merge_into_build_branch "$BUILD_BRANCH" "$head" "$k" "$pr"; then
      merr=$BUILD_MERGE_OUT
      [ -n "$BUILD_MERGE_ERR" ] && merr="${merr:+$merr; }$BUILD_MERGE_ERR"
      api_error "could not merge PR $pr into $BUILD_BRANCH: $merr"
    fi
    mout=$BUILD_MERGE_OUT
    case "$mout" in
      merged|uptodate) ;;
      conflict)
        echo "batch: PR $pr conflicts, left out"
        log "$k" merge "batch: PR $pr conflicts, left out"
        C_KEPT[$idx]=0
        C_DROPPED[$idx]=1
        release_candidate "$idx"
        ;;
      *) api_error "unexpected cr_merge_into result for PR $pr: $mout";;
    esac
  done
  remain=0
  for idx in "${ACTIVE[@]}"; do
    [ "${C_KEPT[$idx]:-0}" = 1 ] && remain=$((remain+1))
  done
  if [ "$remain" -lt 2 ]; then
    if [ "$round" -le 1 ]; then
      fail8 "batching off: fewer than two candidates remain after conflicts"
    fi
    discard_batch "fewer than two candidates remain after conflicts"
  fi
  BUILD_TIP=$(retry cr_branch_tip "$R" "$BUILD_BRANCH" 2>/dev/null) || api_error "could not read the tip of $BUILD_BRANCH"
  [[ "$BUILD_TIP" =~ ^[0-9a-f]+$ ]] || api_error "could not read the tip of $BUILD_BRANCH"
  CREATED_TEST=1
  retry cr_create_branch "$R" "$TEST_BRANCH" "$BUILD_TIP" >/dev/null 2>&1 || api_error "could not create $TEST_BRANCH"
  BATCH_SHA=$BUILD_TIP
}

batch_kept_keys() {
  local idx list=""
  for idx in "${ACTIVE[@]}"; do
    [ "${C_KEPT[$idx]:-0}" = 1 ] && list="${list}${list:+ }${C_KEYS[$idx]}"
  done
  printf '%s' "$list"
}
wait_batch_gates() {
  local poll active_budget total_budget active=0 total=0 total_minutes last_queued=0
  local s="" rc out lasterr="" ci_done=0 last_read_ok=0 active_reset_head="" trc i pr
  local gated=0 mac_done=1 ctx="${PMS_CTX:-}" wait_min=0 rounds=0 round=0 st detail url run_id
  local bkeys="" tr_poll="" pm_poll="" pm_state="" st_eff="" offer="" names="" stop_out="" stop_rid=""
  WAIT_CI_MSG=""; BATCH_FAIL_MSG=""; BATCH_FAIL_SIDE=""; BATCH_CANCEL_PM=0; BATCH_PM_DONE=0; BATCH_PM_RUN=""
  BATCH_BLOCKED=(); BATCH_BLOCKED_MSG=()
  # shellcheck disable=SC2034 # read by bin/test-rerun.sh
  TR_BATCH=1
  bkeys=$(batch_kept_keys)
  local _idx _prs=""
  for _idx in "${ACTIVE[@]}"; do
    [ "${C_KEPT[$_idx]:-0}" = 1 ] && _prs="${_prs}${_prs:+,}${C_PRS[$_idx]}"
  done
  # shellcheck disable=SC2034 # read by bin/test-rerun.sh
  TR_PRS_JSON="[${_prs}]"
  poll=${FACTORY_CI_POLL_SECONDS:-30}
  [[ "$poll" =~ ^[1-9][0-9]*$ ]] || poll=30
  active_budget=$(( 40 * 60 / poll ))
  [ "$active_budget" -ge 1 ] || active_budget=1
  total_budget=$(( $(ci_total_wait_minutes) * 60 / poll ))
  [ "$total_budget" -ge $((active_budget + 1)) ] || total_budget=$((active_budget + 1))
  total_minutes=$(( total_budget * poll / 60 ))
  [ "$total_minutes" -ge 1 ] || total_minutes=1
  if [ "${BATCH_PMS_GATED:-0}" = 1 ]; then
    gated=1; mac_done=0
    wait_min=$(pre_merge_status_wait_minutes)
    rounds=$(( wait_min * 2 ))
    [ "$rounds" -ge 1 ] || rounds=1
    thread_poll_start
  fi
  while :; do
    [ "$ci_done" = 1 ] && [ "$mac_done" = 1 ] && return 0
    if [ "$ci_done" = 0 ]; then
      refresh_all_locks || api_error "lost a batch lock while waiting for required checks"
    else
      refresh_all_locks || api_error "lost a batch lock while waiting for $ctx"
    fi
    if [ "$gated" = 1 ] && thread_poll_due; then
      # Read every kept member's review threads at the steady interval. A failed or malformed read for one member is
      # logged once and the other members are still read; any blocked members are recorded together and the wait ends
      # with return 2 so the caller leaves only them out of the group.
      i=0
      while [ "$i" -lt "$N" ]; do
        if [ "${C_KEPT[$i]:-0}" = 1 ]; then
          pr=${C_PRS[$i]}
          open_threads_read "$R" "$pr"; trc=$?
          if [ "$trc" -eq 2 ]; then
            echo "could not read the review threads of PR $pr while waiting, still waiting"
            log "" merge-batch "could not read the review threads of PR $pr while waiting, still waiting"
          elif [ "$trc" -eq 1 ]; then
            BATCH_BLOCKED+=("$i")
            BATCH_BLOCKED_MSG+=("$THREAD_MSG")
          fi
        fi
        i=$((i+1))
      done
      [ "${#BATCH_BLOCKED[@]}" -gt 0 ] && return 2
    fi
    if [ "$ci_done" = 0 ]; then
      total=$((total+1))
      tr_poll=""
      if [ -n "$bkeys" ]; then tr_poll=$(test_rerun_poll "$bkeys" "$R" "$BATCH_SHA" ci 2>/dev/null) || tr_poll=""; fi
      out=$(retry cr_commit_checks "$R" "$BATCH_SHA" 2>"$CI_ERR_FILE"); rc=$?
      if [ "$rc" -eq 0 ] && ! printf '%s' "$out" | jq -e 'type=="array"' >/dev/null 2>&1; then
        rc=1
        echo "invalid check-runs response" > "$CI_ERR_FILE"
      fi
      if [ "$rc" -eq 0 ]; then
        last_read_ok=1
        s=$(printf '%s' "$out" | checks_by_name)
        if [ -n "$tr_poll" ]; then s=$(apply_test_rerun_poll "$s" "$tr_poll"); fi
        if [ "$gated" = 1 ] && [ -n "$ctx" ]; then s=$(_tr_mask_premerge_ctx "$s" "$ctx"); fi
        if [ -n "$tr_poll" ] && printf '%s\n' "$tr_poll" | grep -q $'^readerr\t'; then
          lasterr="could not read the test rerun run"
        fi
        if printf '%s\n' "$s" | grep -q $'^fail\t'; then
          names=$(printf '%s\n' "$s" | awk -F'\t' '$1=="fail"{print $2}')
          offer="none"
          if [ -n "$bkeys" ]; then offer=$(test_rerun_offer "$bkeys" "$R" "$BATCH_SHA" ci "$names" "" 2>/dev/null) || offer="none"; fi
          case "$offer" in
            requested) active=0; last_queued=0;;
            wait)
              # A live test run with jobs still running counts as active time; only a pure queue wait freezes it.
              if checks_queued_wait "$s"; then last_queued=1; else active=$((active+1)); last_queued=0; fi;;
            *)
              WAIT_CI_MSG="CI failed: $(checks_brief "$s")"
              echo "$WAIT_CI_MSG"
              BATCH_FAIL_SIDE=ci
              if [ "$gated" = 1 ] && [ "$BATCH_PM_DONE" != 1 ]; then BATCH_CANCEL_PM=1; fi
              return 1;;
          esac
        elif checks_ok "$s"; then ci_done=1; WAIT_CI_MSG=""
        elif checks_queued_wait "$s"; then last_queued=1
        else active=$((active+1)); last_queued=0
        fi
      else
        last_read_ok=0
        active=$((active+1))
        last_queued=0
        lasterr=$(cat "$CI_ERR_FILE" 2>/dev/null)
        if [ "$rc" -eq 3 ]; then
          WAIT_CI_MSG="CI error: $lasterr"
          echo "$WAIT_CI_MSG"
          BATCH_FAIL_SIDE=ci
          if [ "$gated" = 1 ] && [ "$BATCH_PM_DONE" != 1 ]; then BATCH_CANCEL_PM=1; fi
          return 1
        fi
      fi
      if [ "$ci_done" = 0 ] && { [ "$active" -ge "$active_budget" ] || [ "$total" -ge "$total_budget" ]; }; then
        if [ "$active" -ge "$active_budget" ] && [ "$total" -lt "$total_budget" ] && [ "$last_read_ok" = 1 ] && [ -n "$bkeys" ] && [ "$active_reset_head" != "$BATCH_SHA" ]; then
          stop_out=$(test_rerun_stop_check "$bkeys" "$R" "$BATCH_SHA" ci "$s" 2>/dev/null) || stop_out=""
          if [ "${stop_out%%$'\t'*}" = stopping ]; then
            stop_rid=$(printf '%s\n' "$stop_out" | awk -F'\t' '{print $2}')
            active_reset_head=$BATCH_SHA
            active=0; last_queued=0
            log "" merge "test rerun: active limit reached, stopping run $stop_rid on ${BATCH_SHA:0:12} to rerun failed jobs"
            cr_cancel_run "$R" "$stop_rid" >/dev/null 2>&1 || true
            s=""
            [ "${GH_TRY_FAST:-0}" = 1 ] || sleep 30
            continue
          fi
        fi
        if [ "$active" -ge "$active_budget" ]; then
          if [ -n "$s" ]; then WAIT_CI_MSG="CI timeout: $(checks_brief "$s")"; else WAIT_CI_MSG="CI timeout, last error: $lasterr"; fi
        elif [ "$last_queued" = 1 ]; then
          WAIT_CI_MSG="CI queue timeout after $total_minutes minutes: required jobs never got a machine: $(checks_brief "$s")"
        elif [ -n "$s" ]; then
          WAIT_CI_MSG="CI timeout: $(checks_brief "$s")"
        else
          WAIT_CI_MSG="CI timeout, last error: $lasterr"
        fi
        echo "$WAIT_CI_MSG"
        BATCH_FAIL_SIDE=ci
        if [ "$gated" = 1 ] && [ "$BATCH_PM_DONE" != 1 ]; then BATCH_CANCEL_PM=1; fi
        return 1
      fi
    fi
    if [ "$gated" = 1 ] && [ "$mac_done" = 0 ]; then
      round=$((round+1))
      pm_poll=""
      if [ -n "$bkeys" ]; then pm_poll=$(test_rerun_poll "$bkeys" "$R" "$BATCH_SHA" pm 2>/dev/null) || pm_poll=""; fi
      pm_state=$(printf '%s\n' "$pm_poll" | awk -F'\t' -v c="$ctx" '$2==c{print $1; exit}')
      if [ "$pm_state" = readerr ]; then api_error "could not read the test rerun run for $ctx on ${BATCH_SHA:0:12}"; fi
      detail=$(retry cr_commit_status_detail "$R" "$BATCH_SHA" "$ctx" 2>/dev/null); rc=$?
      [ "$rc" -eq 0 ] || api_error "could not read commit status $ctx on ${BATCH_SHA:0:12}"
      st=$(printf '%s\n' "$detail" | sed -n '1p')
      url=$(printf '%s\n' "$detail" | sed -n '2p')
      st_eff=$st
      if [ "$pm_state" = failed ]; then
        st_eff=fail
      else
      case "$st" in
        pass)
          [ "$pm_state" = inflight ] && st_eff=pending;;
        fail)
          case "$pm_state" in
            inflight|passed) st_eff=pending;;
            failed) st_eff=fail;;
            *)
              offer="none"
              if [ -n "$bkeys" ]; then offer=$(test_rerun_offer "$bkeys" "$R" "$BATCH_SHA" pm "" "" "$ctx" 2>/dev/null) || offer="none"; fi
              case "$offer" in requested|wait) st_eff=pending;; *) st_eff=fail;; esac;;
          esac;;
        pending) [ -n "$pm_state" ] && st_eff=pending;;
        none) case "$pm_state" in inflight|passed) st_eff=pending;; esac;;
      esac
      fi
      case "$st_eff" in
        pass)
          BATCH_PM_DONE=1; mac_done=1
          log "" merge-batch "preMergeStatus $ctx passed on ${BATCH_SHA:0:12}";;
        fail)
          BATCH_FAIL_MSG="preMergeStatus $ctx failed on ${BATCH_SHA:0:12}"
          BATCH_FAIL_SIDE=pm
          return 1;;
        pending)
          if [ "$st" = pending ]; then
            # Record the run id as soon as the status names the run started for this batch commit, so a later run that
            # replaced it behind the status is never cancelled as this batch's own.
            if [ -z "${BATCH_PM_RUN:-}" ] && [ -n "$url" ]; then
              run_id=$(pre_merge_run_id "$url") || run_id=""
              [[ "$run_id" =~ ^[0-9]+$ ]] && BATCH_PM_RUN="$run_id"
            fi
          fi;;
        none) ;;
        *)
          api_error "could not read commit status $ctx on ${BATCH_SHA:0:12} (unexpected state $st)";;
      esac
      if [ "$mac_done" = 0 ] && [ "$round" -ge "$rounds" ]; then
        BATCH_FAIL_MSG="preMergeStatus $ctx timed out after $wait_min minutes on ${BATCH_SHA:0:12}"
        BATCH_FAIL_SIDE=pm
        return 1
      fi
    fi
    [ "$ci_done" = 1 ] && [ "$mac_done" = 1 ] && return 0
    [ "${GH_TRY_FAST:-0}" = 1 ] || sleep 30
  done
}

batch_check_failed() { # REASON
  local reason=$1 i k
  echo "batch checks failed: $reason"
  log "" merge-batch "batch checks failed on ${BATCH_SHA:0:12}: $reason"
  if [ "${BATCH_CANCEL_PM:-0}" = 1 ] && [ -n "${PMS_CTX:-}" ]; then
    cancel_pre_merge_run "" "$R" "$BATCH_SHA" "$PMS_CTX" cancel_wait_refresh "" "$BATCH_PM_RUN"
    BATCH_CANCEL_PM=0
  fi
  teardown_all
  i=0
  while [ "$i" -lt "$N" ]; do
    if [ "${C_KEPT[$i]:-0}" = 1 ]; then
      k=${C_KEYS[$i]}
      log "$k" merge "batch checks failed on ${BATCH_SHA:0:12}: $reason; falling back to single merge"
    fi
    i=$((i+1))
  done
  launch_fallbacks
  launch_dropped
  exit 9
}

discard_batch() { # REASON
  local reason=$1 i k
  echo "batch discarded: $reason"
  log "" merge-batch "batch discarded: $reason"
  i=0
  while [ "$i" -lt "$N" ]; do
    if [ "${C_KEPT[$i]:-0}" = 1 ]; then
      k=${C_KEYS[$i]}
      log "$k" merge "batch discarded: $reason"
    fi
    i=$((i+1))
  done
  teardown_all
  launch_fallbacks
  launch_dropped
  exit 9
}

PMS_CTX=$(pre_merge_status)
ROUND=0
while :; do
  ROUND=$((ROUND+1))
  build_batch "$ROUND"
  BATCH_PMS_GATED=0
  if [ -n "$PMS_CTX" ]; then
    if [ "$FORGE" = gitlab ]; then
      log "" merge-batch "preMergeStatus ignored on GitLab"
    else
      BATCH_PMS_GATED=1
    fi
  fi
  wait_batch_gates; wrc=$?
  if [ "$wrc" -eq 2 ]; then
    # A new open review thread blocked one or more kept members during the gated wait. Leave only those out, report
    # each under its own ticket key, release their locks and claim locks at once so repair does not wait for the group,
    # and never mark them dropped or start them on the single path; their claims keep their stage.
    bi=0
    while [ "$bi" -lt "${#BATCH_BLOCKED[@]}" ]; do
      bidx=${BATCH_BLOCKED[$bi]}
      bmsg=${BATCH_BLOCKED_MSG[$bi]}
      bk=${C_KEYS[$bidx]}; bpr=${C_PRS[$bidx]}
      echo "NEEDS HUMAN: $bmsg ($bk PR $bpr left out of the batch group)"
      log "$bk" merge "NEEDS HUMAN: $bmsg ($bk PR $bpr left out of the batch group)"
      C_KEPT[$bidx]=0
      release_candidate "$bidx"
      bi=$((bi + 1))
    done
    # Cancel this group's macOS run when it is still pending on this round's batch commit, after the blocked members
    # were released and before the temporary branches are deleted.
    if [ "$BATCH_PMS_GATED" = 1 ] && [ "${BATCH_PM_DONE:-0}" != 1 ] && [ -n "${PMS_CTX:-}" ]; then
      cancel_pre_merge_run "" "$R" "$BATCH_SHA" "$PMS_CTX" cancel_wait_refresh "" "$BATCH_PM_RUN"
    fi
    teardown_branches
    CREATED_BUILD=0; CREATED_TEST=0; BUILD_DELETE_REPORTED=0; TEST_DELETE_REPORTED=0
    remain=0
    i=0
    while [ "$i" -lt "$N" ]; do
      [ "${C_KEPT[$i]:-0}" = 1 ] && remain=$((remain + 1))
      i=$((i + 1))
    done
    if [ "$remain" -ge 2 ]; then
      continue
    fi
    discard_batch "fewer than two candidates remain after a review thread stop"
  fi
  if [ "$wrc" -ne 0 ]; then
    if [ "$BATCH_FAIL_SIDE" = pm ]; then
      batch_check_failed "${BATCH_FAIL_MSG:-preMergeStatus $PMS_CTX failed}"
    fi
    batch_check_failed "$WAIT_CI_MSG"
  fi
  # Once both sides finished, read the configured status again on the exact batch commit about to be merged. An early
  # pass remembered while the Linux checks were still running must not hide a later failed, pending, missing or unreadable
  # status on that same commit.
  if [ "$BATCH_PMS_GATED" = 1 ]; then
    pm_final=$(confirm_pre_merge_status "$R" "$BATCH_SHA" "$PMS_CTX"); pm_final_rc=$?
    if [ "$pm_final_rc" -eq 6 ]; then api_error "$pm_final"; fi
    if [ "$pm_final_rc" -ne 0 ]; then
      BATCH_FAIL_SIDE=pm
      batch_check_failed "$pm_final"
    fi
  fi
  break
done

# After the checks and any preMergeStatus passed, run the complete verification again for every kept candidate. A
# failed condition discards the batch; a forge API error merges nothing and exits 6. The pull request's own head is
# checked with the normal repository values even when the batch override was used for the batch commit above, and
# the verified head must still equal the head recorded before the batch was built.
for idx in "${ACTIVE[@]}"; do
  [ "${C_KEPT[$idx]:-0}" = 1 ] || continue
  k=${C_KEYS[$idx]}; pr=${C_PRS[$idx]}; want=${C_HEADS[$idx]}
  vout=$( (
    # shellcheck disable=SC2034 # read by checks_by_name and checks_ok from bin/lib.sh
    CHECKS_RE="$NORMAL_CHECKS_RE"
    # shellcheck disable=SC2034 # read by checks_by_name and checks_ok from bin/lib.sh
    REQUIRED_COUNT="$NORMAL_REQUIRED_COUNT"
    fail() { echo "$1"; exit 2; }
    api_error() { echo "$1"; exit 6; }
    verify_candidate "$k" "$pr"
  ) 2>&1 ); vrc=$?
  vreason=$(printf '%s' "$vout" | tr '\n' ' ' | sed 's/[[:space:]]*$//' | cut -c1-240)
  if [ "$vrc" -eq 6 ]; then
    api_error "batch re-verification could not read PR $pr: $vreason"
  elif [ "$vrc" -ne 0 ]; then
    discard_batch "re-verification failed for PR $pr: $vreason"
  fi
  vhead=$(printf '%s\n' "$vout" | tail -n 1 | tr -d '\r')
  [[ "$vhead" =~ ^[0-9a-f]+$ ]] || api_error "batch re-verification returned no verified head for PR $pr"
  [ "$vhead" = "$want" ] || discard_batch "PR $pr head moved from ${want:0:12} to ${vhead:0:12}"
done

# Re-read every candidate's head and approval signal, then the base tip last, directly before the first merge; any
# change discards the batch.
for idx in "${ACTIVE[@]}"; do
  [ "${C_KEPT[$idx]:-0}" = 1 ] || continue
  k=${C_KEYS[$idx]}; pr=${C_PRS[$idx]}
  hv=$(retry cr_view "$R" "$pr" headSha 2>/dev/null) || api_error "could not re-read the head of PR $pr"
  cur=$(printf '%s' "$hv" | jq -r '.headSha // empty' 2>/dev/null)
  [ -n "$cur" ] || api_error "could not read the head of PR $pr"
  [ "$cur" = "${C_HEADS[$idx]}" ] || discard_batch "PR $pr head moved from ${C_HEADS[$idx]:0:12} to ${cur:0:12}"
  "$B/approval.sh" "$k" "$pr" >/dev/null
  arc=$?
  case "$arc" in
    0) ;;
    1) discard_batch "approval signal disappeared for PR $pr";;
    *) api_error "could not read the owner approval signal for PR $pr";;
  esac
done
NEW_BASE=$(retry cr_branch_tip "$R" "$BASE_BRANCH" 2>/dev/null) || api_error "could not re-read the tip of $BASE_BRANCH"
[[ "$NEW_BASE" =~ ^[0-9a-f]+$ ]] || api_error "could not re-read the tip of $BASE_BRANCH"
[ "$NEW_BASE" = "$BASE_TIP" ] || discard_batch "$BASE_BRANCH moved from ${BASE_TIP:0:12} to ${NEW_BASE:0:12}"

# Check every kept claim for a startInProgress mark before any of them moves to stage merging: set-stage drops the
# mark unconditionally, so a live or unreadable mark must discard the batch before anything is touched.
for idx in "${ACTIVE[@]}"; do
  [ "${C_KEPT[$idx]:-0}" = 1 ] || continue
  start_mark_guard "${C_KEYS[$idx]}" merge-batch || discard_batch "start in progress for PR ${C_PRS[$idx]}"
done
for idx in "${ACTIVE[@]}"; do
  [ "${C_KEPT[$idx]:-0}" = 1 ] || continue
  "$B/claimctl.sh" set-stage "${C_KEYS[$idx]}" merging >/dev/null 2>&1 || true
done

STOPPED=0
STOP_UNKNOWN=0
MERGING_STARTED=1
LAST_BASE_TIP=$BASE_TIP
for idx in "${ACTIVE[@]}"; do
  [ "${C_KEPT[$idx]:-0}" = 1 ] || continue
  k=${C_KEYS[$idx]}; pr=${C_PRS[$idx]}; head=${C_HEADS[$idx]}; subj=${C_SUBJS[$idx]}
  MERGE_ATTEMPT=1
  MERGE_DONE=0; MERGE_STATE=""; MERGED_SHA=""
  while :; do
    MERGE_OUT=$(cr_squash_merge "$R" "$pr" "$subj" "Authored by AI" "$head" 2>&1); MERGE_RC=$?
    if [ -n "$MERGE_OUT" ]; then printf '%s\n' "$MERGE_OUT"; fi
    if [ "$MERGE_RC" -ne 0 ]; then
      RV=$(read_member "$pr") || RV=""
      if [ -z "$RV" ]; then
        MERGE_STATE=unknown
      else
        rv_state=$(member_field "$RV" 1); rv_sha=$(member_field "$RV" 2); rv_head=$(member_field "$RV" 3)
        case "$rv_state" in
          merged)
            MERGE_DONE=1; MERGE_STATE=merged; MERGED_SHA=$rv_sha
            log "$k" merge "PR $pr squash merged $rv_sha (batch ${TEST_BRANCH}, merged after the merge call returned)"
            ;;
          open|closed)
            if [ -n "$rv_head" ] && [ "$rv_head" != "$head" ]; then
              MERGE_STATE="$rv_state"
              echo "batch merge stopped at PR $pr: head moved from ${head:0:12} to ${rv_head:0:12}"
              log "$k" merge "batch merge stopped: PR $pr head moved from ${head:0:12} to ${rv_head:0:12}"
            elif [ "$MERGE_ATTEMPT" -lt 2 ] && [ "$rv_state" = open ] && [ -n "$rv_head" ] && [ "$rv_head" = "$head" ] && [ -n "$LAST_BASE_TIP" ]; then
              CUR_BASE_TIP=$(retry cr_branch_tip "$R" "$BASE_BRANCH" 2>/dev/null) || CUR_BASE_TIP=""
              if [ -n "$CUR_BASE_TIP" ] && [ "$CUR_BASE_TIP" = "$LAST_BASE_TIP" ]; then
                [ "${GH_TRY_FAST:-0}" = 1 ] || sleep 5
                MERGE_ATTEMPT=$((MERGE_ATTEMPT+1))
                continue
              fi
              MERGE_STATE="$rv_state"
              echo "batch merge stopped at PR $pr: merge call exit $MERGE_RC: ${MERGE_OUT:-no output}"
              log "$k" merge "batch merge stopped: PR $pr merge call refused (exit $MERGE_RC)"
            else
              MERGE_STATE="$rv_state"
              echo "batch merge stopped at PR $pr: merge call exit $MERGE_RC: ${MERGE_OUT:-no output}"
              log "$k" merge "batch merge stopped: PR $pr merge call refused (exit $MERGE_RC)"
            fi
            ;;
          *) MERGE_STATE=unknown;;
        esac
      fi
      break
    else
      OUT=""
      for _ in 1 2 3 4 5 6; do
        RV=$(read_member "$pr") || RV=""
        rv_state=$(member_field "$RV" 1); rv_sha=$(member_field "$RV" 2)
        OUT="$rv_state $rv_sha"
        case "$OUT" in merged*) break;; esac
        sleep 5
      done
      if [ "${OUT%% *}" != merged ]; then
        RV=$(read_member "$pr") || RV=""
        if [ -z "$RV" ]; then
          MERGE_STATE=unknown
        else
          rv_state=$(member_field "$RV" 1); rv_sha=$(member_field "$RV" 2); rv_head=$(member_field "$RV" 3)
          case "$rv_state" in
            merged) MERGE_DONE=1; MERGE_STATE=merged; MERGED_SHA=$rv_sha; OUT="merged $rv_sha";;
            open|closed)
              MERGE_STATE="$rv_state"
              echo "batch merge stopped at PR $pr: merge did not complete: $rv_state"
              log "$k" merge "batch merge stopped: PR $pr merge did not complete: $rv_state"
              ;;
            *) MERGE_STATE=unknown;;
          esac
        fi
      else
        MERGE_DONE=1; MERGE_STATE=merged; MERGED_SHA=${OUT#merged }
      fi
      break
    fi
  done
  if [ "$MERGE_STATE" = unknown ]; then
    C_UNKNOWN[$idx]=1
    STOPPED=1; STOP_UNKNOWN=1
    break
  fi
  if [ "$MERGE_DONE" = 1 ]; then
    C_MERGED[$idx]=1
    if [ -n "$MERGED_SHA" ]; then LAST_BASE_TIP="$MERGED_SHA"; else LAST_BASE_TIP=""; fi
    if [ "$MERGE_RC" -eq 0 ]; then
      log "$k" merge "PR $pr squash merged ${OUT#merged } (batch ${TEST_BRANCH})"
    fi
  else
    STOPPED=1
    break
  fi
done
if [ "$STOPPED" = 1 ]; then
  MERGED_COUNT=0; KEPT_TOTAL=0
  i=0
  while [ "$i" -lt "$N" ]; do
    if [ "${C_KEPT[$i]:-0}" = 1 ]; then
      KEPT_TOTAL=$((KEPT_TOTAL + 1))
      [ "${C_MERGED[$i]:-0}" = 1 ] && MERGED_COUNT=$((MERGED_COUNT + 1))
    fi
    i=$((i+1))
  done
  teardown_all
  i=0
  while [ "$i" -lt "$N" ]; do
    if [ "${C_KEPT[$i]:-0}" = 1 ] && [ "${C_MERGED[$i]:-0}" != 1 ] && [ "${C_UNKNOWN[$i]:-0}" != 1 ]; then
      k=${C_KEYS[$i]}
      if start_mark_guard "$k" merge-batch; then
        "$B/claimctl.sh" set-stage "$k" merge-queue >/dev/null 2>&1 || true
        log "$k" merge "batch stopped before these PRs merged; falling back to single merge"
      else
        log "$k" merge "batch stopped before these PRs merged; start in progress, leaving the claim for the next sweep"
      fi
    fi
    i=$((i+1))
  done
  if [ "$STOP_UNKNOWN" = 1 ]; then
    if [ "$MERGED_COUNT" -ge 1 ]; then
      report_partial_merged
    fi
    i=0
    while [ "$i" -lt "$N" ]; do
      if [ "${C_KEPT[$i]:-0}" = 1 ] && [ "${C_UNKNOWN[$i]:-0}" = 1 ]; then
        report_unknown_member "$i"
      fi
      i=$((i+1))
    done
    launch_fallbacks
    launch_dropped
    exit 2
  fi
  if [ "$MERGED_COUNT" -ge 1 ] && [ "$MERGED_COUNT" -lt "$KEPT_TOTAL" ]; then
    report_partial_merged
    launch_fallbacks
    launch_dropped
    exit 2
  fi
  i=0
  while [ "$i" -lt "$N" ]; do
    if [ "${C_MERGED[$i]:-0}" = 1 ]; then
      "$B/finish.sh" "${C_KEYS[$i]}" "${C_PRS[$i]}" || true
    fi
    i=$((i+1))
  done
  launch_fallbacks
  launch_dropped
  exit 9
fi

read_batch_trees
TREE_READ_DONE=1
teardown_all
report_batch_tree
exit $?
