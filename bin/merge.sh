#!/bin/bash
# merge.sh ISSUE PR "squash subject"
# Merge mode per ticket (see effective_mode in lib.sh): auto, or onApproval.
#   auto        : merge queue, then squash merge once every merge.requires condition holds.
#   onApproval  : do everything up to a green, reviewed, conflict-free PR, then STOP: PR label awaiting-merge-approval,
#                 comments on the PR and the Linear issue, claim stage "awaiting-approval" (exit 5). The owner approves with the PR
#                 label merge-approved or a PR comment that is exactly /merge. bin/approvals.sh sees the signal and reruns this
#                 script, which then re-verifies every condition on the latest head, updates the branch, re-tests and merges.
# Merge queue: one PR at a time per repository under its merge-queue lock (state/locks/merge-queue-<slug>); per-PR lock so only one remediator or merger touches a PR.
# With merge.allowBotMerge false, or the repository's own allowBotMerge false, the onApproval stop still happens but says
# the PR is ready for the owner to merge by hand (nothing ever merges it).
# Exit: 0 merged, 2 needs human, 3 PR locked by someone else, 4 conflicts, 5 awaiting approval, 6 GitHub API error (retried next sweep),
#       7 waiting for automated reviewers, retry next sweep (merge.reviewWait configured and the head is not settled yet),
#       8 a start may already be in progress for this claim (its startInProgress mark is live or could not be read against
#         Orca), so nothing is touched here either; retry next sweep once that start resolves.
# Test hooks: DRY_MERGE=1 stops just before the real gh pr merge (exit 0, prints DRY_MERGE); FACTORY_CI_POLL_SECONDS
# overrides wait_ci's 30 second poll interval (tests only).
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/diff-checks.sh" || exit 2
. "$(dirname "$0")/approval-diff.sh" || exit 2
. "$(dirname "$0")/merge-queue.sh" || exit 2
. "$(dirname "$0")/merge-verify.sh" || exit 2
. "$(dirname "$0")/test-rerun.sh" || exit 2
K=$1; PR=$2; SUBJ=$3; R=$REPO_GH; B="$SF/bin"
# Include this process's PID in every lock owner name: a second merge.sh for the same ticket that takes over a stale lock
# (for example after a long sleep) gets a different owner, so the old process can neither refresh nor release the new
# holder's lock, and its own refresh fails with exit 6 instead of carrying on.
PR_LOCK_OWNER="merge-$K-$$"
QUEUE_LOCK_OWNER="merge-$K-pr$PR-$$"
CLAIM_LOCK_OWNER="merge-$K-claim-$$"
CLAIM_LOCK_OWNER="$CLAIM_LOCK_OWNER" "$B/claimctl.sh" lock "$K"; rc=$?
if [ $rc -ne 0 ]; then
  [ $rc -eq 1 ] || exit $rc
  echo "claim busy: $K"; exit 3
fi
"$B/lock.sh" acquire "pr-$PR" "$PR_LOCK_OWNER" 90 || { echo "PR $PR is locked: $(cat "$(lock_dir "pr-$PR")/owner.json")"; "$B/claimctl.sh" unlock "$K" "$CLAIM_LOCK_OWNER"; exit 3; }
HAVE_Q=0
RW_FILE="$TMP/reviewwait-$$.out"; RW_ERR_FILE="$TMP/reviewwait-$$.err"
cleanup() { mq_remove "$K" "$PR"; rm -f "$GH_TRY_FILE" "$TMP/ghtry-$$.err" "$CI_ERR_FILE" "$RW_FILE" "$RW_ERR_FILE" "$TMP/cmp-old-$$.diff" "$TMP/cmp-new-$$.diff" "$TMP/cmp-base-$$.txt" "$TMP/cmp-base-$$.diff"; "$B/lock.sh" release "pr-$PR" "$PR_LOCK_OWNER"; [ "$HAVE_Q" = 1 ] && "$B/lock.sh" release merge-queue "$QUEUE_LOCK_OWNER"; "$B/claimctl.sh" unlock "$K" "$CLAIM_LOCK_OWNER"; }
trap cleanup EXIT
# True only while this process still owns the per-ticket claim lock. A stale claim lock can be taken over during a long
# wait, after which this process must neither write claim state nor remove the new holder's lock.
claim_lock_owned() {
  [ "$(jq -r .owner "$(lock_dir "claim-$PROJECT_SLUG-$K")/owner.json" 2>/dev/null)" = "$CLAIM_LOCK_OWNER" ]
}
# Leaving the review wait through any terminal outcome (needs human, conflict, API error, or a successful merge started by
# a background review-wait relaunch) restores normal claim recovery and stale-claim handling: clear the wait ownership
# fields so recover.sh/watchdog.sh no longer treat this claim as waiting for automated reviews. Never write after the
# claim lock has been lost: the new holder owns the claim state.
clear_review_wait() {
  local f
  claim_lock_owned || return 0
  f="$(claim_dir "$K")/state.json"
  if jq -e '((.reviewWaitUntil // null) != null) or ((.reviewWaitHead // null) != null)' "$f" >/dev/null 2>&1; then
    "$B/claimctl.sh" set-field "$K" reviewWaitUntil null
    "$B/claimctl.sh" set-field "$K" reviewWaitHead null
  fi
}
fail() { clear_review_wait; echo "$1"; log "$K" merge "NEEDS HUMAN: $1"; exit ${2:-2}; }
# An API or network error is not a failed merge rule: log it without NEEDS HUMAN, release the locks (EXIT trap) and exit 6. The
# claim keeps its stage, so approvals.sh (stage awaiting-approval) or recover.sh (stage merging) runs merge.sh again on the next sweep.
api_error() { clear_review_wait; echo "api error, will retry on next sweep: $1"; log "$K" merge "api error, will retry on next sweep: $1"; exit 6; }
# Refresh every held lock in each wait round: the claim, this repository's merge-queue-<slug> and PR locks have stale ages
# for crash recovery, so a long CI wait, the macOS run or an extended merge queue wait must keep renewing since instead of
# expiring. A stale claim lock would let the watchdog take the claim over and release it at its worker hard cap while this merge is still waiting.
refresh_locks() {
  "$B/lock.sh" refresh "claim-$PROJECT_SLUG-$K" "$CLAIM_LOCK_OWNER" || api_error "lost lock claim-$PROJECT_SLUG-$K (owner $CLAIM_LOCK_OWNER)"
  "$B/lock.sh" refresh "pr-$PR" "$PR_LOCK_OWNER" || api_error "lost lock pr-$PR (owner $PR_LOCK_OWNER)"
  if [ "$HAVE_Q" = 1 ]; then
    "$B/lock.sh" refresh merge-queue "$QUEUE_LOCK_OWNER" || api_error "lost lock merge-queue (owner $QUEUE_LOCK_OWNER)"
  fi
}
# Keep every held lock and the claim heartbeat fresh while waiting for the macOS pending job to post the run url before
# cancelling a run this merge started. A taken-over lock stops the run as an API error, exactly as in the wait loop.
cancel_wait_refresh() {
  refresh_locks
  "$B/claimctl.sh" heartbeat "$K" 2>/dev/null
}
# A start killed before it recorded its dispatch leaves a startInProgress mark on the claim, and merge.sh can be
# called while one is still there: bin/remediate.sh starts a fix worker on a claim whose stage is still one of this
# script's own merge-queue stages, without moving it to fix first, and a manual or Factory Lead retry of bin/run.sh
# can land on this same claim between a caller's own probe and this process actually acquiring the claim lock. Every
# set-stage call below drops that mark unconditionally, the same release-without-a-probe gap bin/recover.sh had for
# its own attempt cap, so probe it once here, before anything else, and stop with a clear message while the mark
# is live or unreadable instead of touching the claim.
start_mark_probe "$K"
case "$SF_START_PROBE" in
  live)
    echo "start in progress for $K (live dispatch $SF_START_PROBE_DISPATCH for stage $SF_START_PROBE_STAGE); not touching the claim, retry next sweep"
    log "$K" merge "start in progress (live dispatch $SF_START_PROBE_DISPATCH for stage $SF_START_PROBE_STAGE); not touching the claim"
    exit 8;;
  unreadable)
    echo "start in progress for $K and Orca could not be read; not touching the claim, retry next sweep"
    log "$K" merge "start in progress and Orca could not be read; not touching the claim"
    exit 8;;
esac
if draft_during_qa; then
  is_draft "$R" "$PR"; DRAFT_RC=$?
  case "$DRAFT_RC" in
    0)
      echo "refusing to merge $K: PR $PR is still a draft; no checks, labels or merge were started"
      log "$K" merge "refused: PR $PR is still a draft"
      exit 2;;
    2)
      echo "cannot tell whether PR $PR is a draft for $K; not merging, retry next sweep"
      log "$K" merge "could not read whether PR $PR is a draft; not merging"
      exit 6;;
  esac
fi
[ -n "$CHECKS_RE" ] && [[ "$REQUIRED_COUNT" =~ ^[1-9][0-9]*$ ]] || fail "missing or invalid repository CI configuration"
# Fold journaled post-start claim updates under the claim lock before reading the fix round record,
# so a record journaled while the claim lock was busy is spent in this same run instead of being
# restored by a later sweep after this run has already counted the clash round and deleted the record.
MERGE_F="$(claim_dir "$K")/state.json"
if ! fold_pending_updates "$(dirname "$MERGE_F")/pending-updates" "$MERGE_F"; then
  echo "skip $K: could not reconcile journaled claim updates"
  log "$K" merge "could not reconcile journaled claim updates, skipping"
  exit 6
fi
# A merge run started directly (not by recover.sh or remediate.sh, which already counted and spent the
# record before launching this script) still sees lastFixRoundKind clash on the claim. The normal first
# merge after the repair's review approved (stage review or awaiting-approval) only spends the fix round
# record: that clash round was already charged when the repair started. A merge-stage rerun (stage
# ci-wait, pr-maintenance, merge-queue or merging) is the continuing clash round and charges it in one
# write under the claim lock already held. Either way a later rerun reads no record and counts a
# real-problem round.
if [ -f "$MERGE_F" ] && [ "$(last_fix_round_kind "$MERGE_F")" = clash ]; then
  case "$(jq -r '.stage // empty' "$MERGE_F" 2>/dev/null)" in
    ci-wait|pr-maintenance|merge-queue|merging)
      count_round "$MERGE_F" clash 0 "" 1 "" || true;;
    review|awaiting-approval)
      jq 'del(.lastFixRoundKind, .lastFixRoundDispatch)' "$MERGE_F" > "$MERGE_F.tmp.$$" && mv "$MERGE_F.tmp.$$" "$MERGE_F" || true;;
  esac
fi
# CI_ERR_FILE: cr_checks's own stderr for the most recent req() call, as a real file, never a variable req() sets:
# req() is normally called as "s=$(req)", a command substitution, which runs the whole function in a subshell, so any
# plain variable assignment inside it (the previous round's $CI_ERR) is thrown away the instant the subshell exits and
# never reaches wait_ci at all (the exact bug this round's item 2 is: "CI error: " with nothing after it). A file
# redirect does not have this problem: the shell opens and truncates "2>$CI_ERR_FILE" before the subshell is even
# forked, so the bytes a failed cr_checks writes land on disk regardless of which subshell wrote them, and any caller
# can read the same file back after req() returns. Removed by cleanup() below along with the other temp files.
CI_ERR_FILE=$(mktemp "${TMPDIR:-/tmp}/merge-cr-checks.XXXXXX")
# req: prints one "<state><TAB><name>" line per distinct matching check name (checks_by_name in bin/lib.sh) on stdout,
# exit 0. cr_checks returns its own specific exit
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
  printf '%s' "$out" | checks_by_name
}
# WAIT_CI_MSG: the Linux required-check reason from the most recent wait_gates call, for the caller's own fail or
# api_error message; PM_MSG is the matching reason for the macOS preMergeStatus side. GATE_FAIL_SIDE names which side
# failed (ci, pm or thread) and is set on every failure return so the caller can pick the right message and failure path.
WAIT_CI_MSG=""
GATE_FAIL_SIDE=""
# check_gate_head CONTEXT MAC_DONE HEAD: re-read the PR head while waiting for the preMergeStatus context. Returns 0 when
# the head is still HEAD, and 6 (with PM_MSG printed and GATE_FAIL_SIDE=pm) when it moved or could not be read, so a
# moved head always wins over a Linux check result that may belong to the old or the new head.
check_gate_head() { # CONTEXT MAC_DONE HEAD
  local ctx=$1 mac_done=$2 head=$3 sha
  gh_try cr_view "$R" "$PR" headSha || { PM_MSG="could not read head sha of PR $PR while waiting for $ctx"; echo "$PM_MSG"; GATE_FAIL_SIDE=pm; return 6; }
  sha=$(jq -r .headSha < "$GH_TRY_FILE"); [ -n "$sha" ] && [ "$sha" != null ] || { PM_MSG="could not read head sha of PR $PR while waiting for $ctx"; echo "$PM_MSG"; GATE_FAIL_SIDE=pm; return 6; }
  if [ "$sha" != "$head" ]; then
    if [ "$mac_done" = 1 ]; then
      PM_MSG="PR $PR's head moved after preMergeStatus $ctx passed on ${head:0:12} (now ${sha:0:12}), not merging"
    else
      PM_MSG="PR $PR head moved from ${head:0:12} to ${sha:0:12} while waiting for $ctx"
    fi
    echo "$PM_MSG"; GATE_FAIL_SIDE=pm; return 6
  fi
  return 0
}
wait_gates() { # [CONTEXT]
  local ctx=${1:-} gated=0
  local poll active_budget total_budget active=0 total=0 total_minutes last_queued=0
  local s="" rc lasterr="" ci_done=0 last_read_ok=0 active_reset_head="" trc
  local mac_done=1 wait_min=0 pm_rounds=0 pm_round=0 restart_after=1 pending_streak=0 restarts=0
  local label st detail url run_id cur_run_id head="${PM_WAIT_HEAD:-}"
  local tr_poll="" tr_st="" pm_poll="" pm_state="" offer="" names="" stop_out="" stop_rid="" stop_checks=""
  local st_eff="" nh="" pm_offer_inflight=0
  WAIT_CI_MSG=""; GATE_FAIL_SIDE=""
  # shellcheck disable=SC2034 # read by bin/test-rerun.sh
  TR_PRS_JSON="[$PR]"
  # shellcheck disable=SC2034 # read by bin/test-rerun.sh
  TR_PR=$PR
  poll=${FACTORY_CI_POLL_SECONDS:-30}
  [[ "$poll" =~ ^[1-9][0-9]*$ ]] || poll=30
  active_budget=$(( 40 * 60 / poll ))
  [ "$active_budget" -ge 1 ] || active_budget=1
  total_budget=$(( $(ci_total_wait_minutes) * 60 / poll ))
  [ "$total_budget" -ge $((active_budget + 1)) ] || total_budget=$((active_budget + 1))
  total_minutes=$(( total_budget * poll / 60 ))
  [ "$total_minutes" -ge 1 ] || total_minutes=1
  if [ -n "$ctx" ]; then
    gated=1
    mac_done=0
    [ "${PM_DONE:-0}" = 1 ] && mac_done=1
    wait_min=$(pre_merge_status_wait_minutes)
    pm_rounds=$(( wait_min * 2 ))
    [ "$pm_rounds" -ge 1 ] || pm_rounds=1
    restart_after=$(( pm_rounds / 2 ))
    [ "$restart_after" -ge 1 ] || restart_after=1
    thread_poll_start
  fi
  # Pin the head for the ungated wait too, but only for rerun decisions: read it up front only when the claim already
  # tracks a rerun, otherwise a failure or the active limit reads it when needed. A failed read leaves it empty and
  # never blocks today's path.
  if [ -z "$head" ]; then
    tr_st=$(_tr_state_json "$K" 2>/dev/null) || tr_st=""
    if [ -n "$tr_st" ] && [ "$tr_st" != "{}" ]; then
      head=$(cr_view "$R" "$PR" headSha 2>/dev/null | jq -r '.headSha // empty' 2>/dev/null) || head=""
    fi
  fi
  while :; do
    [ "$ci_done" = 1 ] && [ "$mac_done" = 1 ] && return 0
    refresh_locks
    "$B/claimctl.sh" heartbeat "$K" 2>/dev/null
    if [ "$gated" = 1 ]; then
      # Read the head on every gated round, including while only the Linux side is still pending after the macOS
      # status already passed, so a moved head ends as exit 6 instead of a CI failure on stale results.
      check_gate_head "$ctx" "$mac_done" "$head" || return 6
      # Read the review threads at the steady interval while the gated wait runs. A failed or malformed read is logged
      # once and the wait continues, leaving the final verify_common check unchanged; an open thread ends the wait after
      # re-reading the head so a moved head still wins with exit 6.
      if thread_poll_due; then
        open_threads_read "$R" "$PR"; trc=$?
        if [ "$trc" -eq 2 ]; then
          echo "could not read the review threads of PR $PR while waiting, still waiting"
          log "$K" merge "could not read the review threads of PR $PR while waiting, still waiting"
        elif [ "$trc" -eq 1 ]; then
          check_gate_head "$ctx" "$mac_done" "$head" || return 6
          echo "$THREAD_MSG"
          GATE_FAIL_SIDE=thread
          return 1
        fi
      fi
    fi
    if [ "$ci_done" = 0 ]; then
      total=$((total+1))
      tr_poll=""
      if [ -n "$head" ]; then tr_poll=$(test_rerun_poll "$K" "$R" "$head" ci 2>/dev/null) || tr_poll=""; fi
      if [ "$gated" = 0 ] && [ -n "$head" ]; then
        # The ungated wait drops rerun tracking for a moved head and goes on with the new head's checks. Refresh the
        # pinned head every poll, including after every rerun entry has finished and the poll is empty, so a new head
        # is never judged with the old commit's saved rerun entries.
        nh=$(cr_view "$R" "$PR" headSha 2>/dev/null | jq -r '.headSha // empty' 2>/dev/null) || nh=""
        if [ -n "$nh" ] && [ "$nh" != "$head" ]; then
          head=$nh; tr_poll=""; active=0; last_queued=0
        fi
      fi
      s=$(req); rc=$?
      if [ $rc -ne 0 ]; then
        last_read_ok=0
        active=$((active+1)); last_queued=0; lasterr=$(cat "$CI_ERR_FILE" 2>/dev/null)
        if [ $rc -eq 3 ]; then
          # A Linux failure read while the head may have moved in the same poll names neither the old nor the new
          # head reliably: re-read the head first so exit 6 wins over a CI error for a moved head.
          if [ "$gated" = 1 ]; then check_gate_head "$ctx" "$mac_done" "$head" || return 6; fi
          WAIT_CI_MSG="CI error: $lasterr"; echo "$WAIT_CI_MSG"; GATE_FAIL_SIDE=ci; return 1
        fi
      else
        last_read_ok=1
        if [ -n "$tr_poll" ]; then s=$(apply_test_rerun_poll "$s" "$tr_poll"); fi
        if [ "$gated" = 1 ] && [ -n "$ctx" ]; then s=$(_tr_mask_premerge_ctx "$s" "$ctx"); fi
        if [ -n "$tr_poll" ] && printf '%s\n' "$tr_poll" | grep -q $'^readerr\t'; then
          lasterr="could not read the test rerun run"
        fi
        if printf '%s\n' "$s" | grep -q $'^fail\t'; then
          if [ "$gated" = 1 ]; then check_gate_head "$ctx" "$mac_done" "$head" || return 6; fi
          names=$(printf '%s\n' "$s" | awk -F'\t' '$1=="fail"{print $2}')
          offer="none"
          if [ -z "$head" ]; then
            head=$(cr_view "$R" "$PR" headSha 2>/dev/null | jq -r '.headSha // empty' 2>/dev/null) || head=""
          fi
          if [ -n "$head" ]; then offer=$(test_rerun_offer "$K" "$R" "$head" ci "$names" "$PR" 2>/dev/null) || offer="none"; fi
          case "$offer" in
            requested) active=0; last_queued=0;;
            wait)
              # A live test run with jobs still running counts as active time; only a pure queue wait freezes it.
              if checks_queued_wait "$s"; then last_queued=1; else active=$((active+1)); last_queued=0; fi;;
            *) WAIT_CI_MSG="CI failed: $(checks_brief "$s")"; echo "$WAIT_CI_MSG"; GATE_FAIL_SIDE=ci; return 1;;
          esac
        elif checks_ok "$s"; then
          ci_done=1
        elif checks_queued_wait "$s"; then
          last_queued=1
        else
          active=$((active+1)); last_queued=0
        fi
      fi
      if [ "$ci_done" = 0 ] && { [ "$active" -ge "$active_budget" ] || [ "$total" -ge "$total_budget" ]; }; then
        if [ "$gated" = 1 ]; then check_gate_head "$ctx" "$mac_done" "$head" || return 6; fi
        if [ "$active" -ge "$active_budget" ] && [ "$total" -lt "$total_budget" ] && [ "$last_read_ok" = 1 ] && { [ -z "$head" ] || [ "$active_reset_head" != "$head" ]; }; then
          stop_out=""
          if [ -n "$s" ] && [ -z "$head" ]; then
            head=$(cr_view "$R" "$PR" headSha 2>/dev/null | jq -r '.headSha // empty' 2>/dev/null) || head=""
          fi
          if [ -n "$head" ] && [ -n "$s" ]; then
            # shellcheck disable=SC2034 # read by bin/test-rerun.sh
            TR_HEAD_PR=$PR
            stop_out=$(test_rerun_stop_check "$K" "$R" "$head" ci "$s" 2>/dev/null) || stop_out=""
          fi
          if [ "${stop_out%%$'\t'*}" = stopping ]; then
            stop_rid=$(printf '%s\n' "$stop_out" | awk -F'\t' '{print $2}')
            stop_checks=$(printf '%s\n' "$stop_out" | awk -F'\t' '{print $3}')
            active_reset_head=$head
            active=0; last_queued=0
            log "$K" merge "test rerun: active limit reached, stopping run $stop_rid on ${head:0:12} to rerun failed jobs ($stop_checks)"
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
        echo "$WAIT_CI_MSG"; GATE_FAIL_SIDE=ci; return 1
      fi
    fi
    if [ "$gated" = 1 ] && [ "$mac_done" = 0 ]; then
      pm_round=$((pm_round+1))
      pm_offer_inflight=0
      pm_poll=""
      if [ -n "$head" ]; then pm_poll=$(test_rerun_poll "$K" "$R" "$head" pm 2>/dev/null) || pm_poll=""; fi
      pm_state=$(printf '%s\n' "$pm_poll" | awk -F'\t' -v c="$ctx" '$2==c{print $1; exit}')
      if [ "$pm_state" = readerr ]; then
        PM_MSG="could not read the test rerun run for $ctx on ${head:0:12}"
        echo "$PM_MSG"; GATE_FAIL_SIDE=pm; return 6
      fi
      detail=$(retry cr_commit_status_detail "$R" "$head" "$ctx"); rc=$?
      [ $rc -eq 0 ] || { PM_MSG="could not read commit status $ctx on ${head:0:12}"; echo "$PM_MSG"; GATE_FAIL_SIDE=pm; return 6; }
      st=$(printf '%s\n' "$detail" | sed -n '1p')
      url=$(printf '%s\n' "$detail" | sed -n '2p')
      st_eff=$st
      if [ "$pm_state" = failed ]; then
        st_eff=fail
      else
      case "$st" in
        pass)
          if [ "$pm_state" = inflight ]; then st_eff=pending; fi;;
        fail)
          case "$pm_state" in
            inflight|passed) st_eff=pending;;
            failed) st_eff=fail;;
            *)
              offer=$(test_rerun_offer "$K" "$R" "$head" pm "" "$PR" "$ctx" 2>/dev/null) || offer="none"
              case "$offer" in
                requested|wait) st_eff=pending; PM_STARTED=1; pending_streak=0; pm_offer_inflight=1;;
                *) st_eff=fail;;
              esac;;
          esac;;
        pending)
          if [ -n "$pm_state" ]; then st_eff=pending; PM_STARTED=1; pending_streak=0; fi;;
        none)
          case "$pm_state" in inflight|passed) st_eff=pending; PM_STARTED=1; pending_streak=0;; esac;;
      esac
      fi
      case "$st_eff" in
        pass)
          PM_HEAD="$head"; PM_DONE=1; mac_done=1
          log "$K" merge "preMergeStatus $ctx passed on ${head:0:12}"
          echo "preMergeStatus $ctx passed on ${head:0:12}";;
        fail)
          PM_MSG="preMergeStatus $ctx failed on ${head:0:12}"; echo "$PM_MSG"; GATE_FAIL_SIDE=pm; return 1;;
        pending)
          PM_STARTED=1
          # Record the run id as soon as the status names the new run this merge requested, ignoring the cancelled run
          # a new label replaced, so a later label added by the owner that swaps in another run is never cancelled as
          # ours. Once recorded, a different run behind the status does not overwrite it.
          if [ "${PM_STARTED_HERE:-0}" = 1 ] && [ -z "${PM_RUN_ID:-}" ] && [ -n "$url" ]; then
            run_id=$(pre_merge_run_id "$url") || run_id=""
            if [[ "$run_id" =~ ^[0-9]+$ ]] && [ "$run_id" != "${PM_REPLACED_RUN:-}" ]; then
              PM_RUN_ID="$run_id"
            fi
          fi
          # A test rerun in flight never fires the half-wait label restart.
          if [ -z "$pm_state" ] && [ "$pm_offer_inflight" = 0 ]; then
            pending_streak=$((pending_streak + 1))
            if [ "$pending_streak" -ge "$restart_after" ] && [ "$restarts" -lt 1 ]; then
              restarts=$((restarts + 1)); pending_streak=0
              label=$(pre_merge_status_label)
              log "$K" merge "preMergeStatus $ctx: status stayed pending on ${head:0:12}, restarting run with label $label"
              echo "preMergeStatus $ctx: status stayed pending, restarting run on ${head:0:12}"
              start_pre_merge_run "$ctx" "$label" "$head"; rc=$?
              [ $rc -eq 0 ] || { GATE_FAIL_SIDE=pm; return "$rc"; }
              cur_run_id=""
              if [ -n "$url" ]; then cur_run_id=$(pre_merge_run_id "$url") || cur_run_id=""; fi
              if [[ "$cur_run_id" =~ ^[0-9]+$ ]] && [ "$cur_run_id" != "${PM_REPLACED_RUN:-}" ]; then
                PM_REPLACED_RUN="$cur_run_id"
              fi
              PM_RUN_ID=""
              PM_STARTED_HERE=1
              PM_RUN_HEAD="$head"
            fi
          fi;;
        none) pending_streak=0;;
        *) PM_MSG="could not read commit status $ctx on ${head:0:12} (unexpected state $st)"; echo "$PM_MSG"; GATE_FAIL_SIDE=pm; return 6;;
      esac
      if [ "$mac_done" = 0 ]; then
        if [ "${PM_STARTED:-0}" = 0 ] && [ "$pm_round" -ge 11 ]; then
          PM_MSG="preMergeStatus $ctx: no run reported within 5 minutes on ${head:0:12}"
          echo "$PM_MSG"; GATE_FAIL_SIDE=pm; return 1
        fi
        if [ "$pm_round" -ge "$pm_rounds" ]; then
          PM_MSG="preMergeStatus $ctx timed out after ${wait_min} minutes on ${head:0:12}"
          echo "$PM_MSG"; GATE_FAIL_SIDE=pm; return 1
        fi
      fi
    fi
    [ "$ci_done" = 1 ] && [ "$mac_done" = 1 ] && return 0
    [ "${GH_TRY_FAST:-0}" = 1 ] || sleep 30
  done
}
wait_ci() { wait_gates ""; }
# Optional repository setting preMergeStatus: the commit status context that must pass on the exact commit being merged,
# started by labeling the pull request with preMergeStatusLabel (default ci: macos). Absent or empty means no gate, so
# repositories without it merge exactly as before. Returns 0 pass, 1 needs human (PM_MSG names the reason), 6 API error
# (including the head moving while waiting, so the next sweep starts over on the new head). Sets PM_HEAD to the head sha
# the passing status was gated on, so the merge can refuse a different head (exit 6) and pin the merge to it.
# The wait defaults to preMergeStatusWaitMinutes (180 minutes: a one hour macOS queue plus the 55 minute job limit
# and margin). A status that stays pending for half that wait is restarted once by removing and re-adding the label,
# because a run whose report job failed to post leaves the status pending forever; the total wait still bounds the retry.
PM_MSG=""
PM_HEAD=""
PM_STARTED=0
PM_STARTED_HERE=0
PM_RUN_HEAD=""
PM_WAIT_HEAD=""
PM_REPLACED_RUN=""
PM_RUN_ID=""
PM_DONE=0
start_pre_merge_run() { # CONTEXT LABEL HEAD
  local ctx=$1 label=$2 head=$3
  ensure_label "$R" "$label" 1D76DB "Software Factory: run the full macOS suites on this pull request"
  gh_try cr_view "$R" "$PR" labels || { PM_MSG="could not read labels of PR $PR to start preMergeStatus $ctx"; return 6; }
  if jq -e --arg n "$label" '[.labels[]?] | index($n) != null' < "$GH_TRY_FILE" >/dev/null 2>&1; then
    retry cr_label_remove "$R" "$PR" "$label" >/dev/null 2>&1 || { PM_MSG="could not remove label $label from PR $PR"; return 6; }
  fi
  retry cr_label_add "$R" "$PR" "$label" >/dev/null 2>&1 || { PM_MSG="could not add label $label to PR $PR"; return 6; }
  log "$K" merge "preMergeStatus $ctx: requested run with label $label on ${head:0:12}"
  echo "preMergeStatus $ctx: requested run on ${head:0:12}"
  return 0
}
request_pre_merge_status() { # CONTEXT
  local ctx=$1 head detail st url rc label run_id rs pass_avail
  PM_MSG=""; PM_HEAD=""; PM_STARTED=0; PM_STARTED_HERE=0; PM_RUN_HEAD=""; PM_WAIT_HEAD=""; PM_REPLACED_RUN=""; PM_RUN_ID=""; PM_DONE=0
  gh_try cr_view "$R" "$PR" headSha || { PM_MSG="could not read head sha of PR $PR for preMergeStatus $ctx"; return 6; }
  head=$(jq -r .headSha < "$GH_TRY_FILE"); [ -n "$head" ] && [ "$head" != null ] || { PM_MSG="could not read head sha of PR $PR for preMergeStatus $ctx"; return 6; }
  PM_WAIT_HEAD="$head"
  detail=$(retry cr_commit_status_detail "$R" "$head" "$ctx"); rc=$?
  [ $rc -eq 0 ] || { PM_MSG="could not read commit status $ctx on ${head:0:12}"; echo "$PM_MSG"; return 6; }
  st=$(printf '%s\n' "$detail" | sed -n '1p')
  url=$(printf '%s\n' "$detail" | sed -n '2p')
  case "$st" in
    pass)
      # A rerun that finished while no merge ran leaves a pass to be logged by the next one, so an unfinished entry
      # keeps the gated wait polling this side; otherwise the pass is accepted as today.
      PM_HEAD="$head"
      if pass_avail=$(_tr_get_entry "$K" "$head" "$ctx" 2>/dev/null) && [ -n "$pass_avail" ] \
        && printf '%s' "$pass_avail" | jq -e '(.result // null) == null' >/dev/null 2>&1; then
        PM_STARTED=1
        log "$K" merge "preMergeStatus $ctx passed on ${head:0:12}, following test rerun"
        echo "preMergeStatus $ctx passed on ${head:0:12}"
        return 0
      fi
      PM_DONE=1
      log "$K" merge "preMergeStatus $ctx already passed on ${head:0:12}"
      echo "preMergeStatus $ctx already passed on ${head:0:12}"
      return 0;;
    pending)
      PM_STARTED=1
      # A run this factory cancelled leaves the status pending forever because the macOS workflow never posts a report
      # for a cancelled run. Read the real state of the run behind the status target url so a later merge of the same
      # head starts one new run at once, while a live, completed or unreadable run state counts as still running and
      # never starts a second run beside it.
      if [ -n "$url" ] && run_id=$(pre_merge_run_id "$url"); then
        rs=$(retry cr_run_state "$R" "$run_id" 2>/dev/null); rc=$?
        if [ $rc -eq 0 ] && [ "$rs" = cancelled ]; then
          log "$K" merge "preMergeStatus $ctx: run $run_id on ${head:0:12} was cancelled, starting a new run"
          echo "preMergeStatus $ctx: run $run_id on ${head:0:12} was cancelled, starting a new run"
          label=$(pre_merge_status_label)
          start_pre_merge_run "$ctx" "$label" "$head"; rc=$?
          [ $rc -eq 0 ] || return "$rc"
          PM_STARTED_HERE=1
          PM_RUN_HEAD="$head"
          PM_REPLACED_RUN="$run_id"
          return 0
        fi
      fi
      log "$K" merge "preMergeStatus $ctx: run already in flight on ${head:0:12}"
      echo "preMergeStatus $ctx: run already in flight on ${head:0:12}"
      return 0;;
    none)
      label=$(pre_merge_status_label)
      start_pre_merge_run "$ctx" "$label" "$head"; rc=$?
      [ $rc -eq 0 ] || return "$rc"
      PM_STARTED_HERE=1
      PM_RUN_HEAD="$head"
      return 0;;
    fail)
      if test_rerun_resume "$K" "$R" "$head" "$ctx" "$PR"; then
        PM_STARTED=1
        echo "preMergeStatus $ctx failed on ${head:0:12}; retrying failed test groups once"
        return 0
      fi
      PM_MSG="preMergeStatus $ctx failed on ${head:0:12}"
      echo "$PM_MSG"; return 1;;
    *)
      PM_MSG="could not read commit status $ctx on ${head:0:12} (unexpected state $st)"; return 6;;
  esac
}
# bot_finished_by_comment BOT HEAD COMMENTS_JSON PUSHED_EPOCH: prints completed or usage-limit and returns 0 when the
# listed bot counts as done from its conversation comments, returns 1 otherwise. Any comment authored by the bot whose
# last codex-review-state line reports a completed review for the current head ends the wait (the connector submits no
# review when it has no findings). A comment authored by the bot after the head push carrying the Codex usage-limit
# answer also ends it. Neither is an approval: the factory review comment and the open review threads gates live in
# verify_common and still apply.
bot_finished_by_comment() {
  local bot="$1" head="$2" comments="$3" pushed_epoch="$4"
  local state_lines state_line inner times t ep
  state_lines=$(printf '%s' "$comments" | jq -r --arg b "$bot" '
    .[] | select(.author==$b) | (.body // "") | split("\n")
    | map(select(startswith("<!-- codex-review-state:v1 ") and endswith(" -->")))
    | last // empty' 2>/dev/null)
  while IFS= read -r state_line; do
    [ -n "$state_line" ] || continue
    inner="${state_line#<!-- codex-review-state:v1 }"
    inner="${inner% -->}"
    if printf '%s' "$inner" | jq -e --arg h "$head" \
      '.code_review.status == "completed" and .code_review.commit_sha == $h' >/dev/null 2>&1; then
      echo completed; return 0
    fi
  done <<< "$state_lines"
  if [ -n "$pushed_epoch" ]; then
    times=$(printf '%s' "$comments" | jq -r --arg b "$bot" '
      .[] | select(.author==$b)
      | select((((.body // "") | startswith("<!-- codex-pull-request-review-summary -->")) | not))
      | select((((.body // "") | ascii_downcase) | contains("you have reached your codex usage limits for code reviews")))
      | .createdAt // empty' 2>/dev/null)
    while IFS= read -r t; do
      [ -n "$t" ] || continue
      ep=$(iso_to_epoch "$t" 2>/dev/null) || continue
      [[ "$ep" =~ ^[0-9]+$ ]] || continue
      if [ "$ep" -ge "$pushed_epoch" ]; then echo usage-limit; return 0; fi
    done <<< "$times"
  fi
  return 1
}
# review_wait_state: prints one token line and sets RW_UNTIL and RW_NOTE. Tokens:
#   settled              no reviewWait, GitLab (ignored with a log line), or every listed check completed and every listed bot reviewed head or reported completion by comment
#   wait:<missing>       not settled yet and the deadline has not passed
#   timeout:<missing>    not settled and maxMinutes since the head was pushed (or the first-observed fallback) have passed
# Any read error from cr_checks, cr_list_reviews, cr_list_comments or cr_head_pushed counts as not settled until the deadline, then as a timeout
# with the error text named. The deadline is stored once per head on the claim as reviewWaitUntil so sweeps never extend it.
RW_UNTIL=""; RW_NOTE=""
review_wait_state() {
  local cfg checks bots maxi head short now deadline existing_until existing_head
  local checks_out checks_rc reviews_out reviews_rc pushed_out pushed_rc pushed pushed_epoch pushed_err=""
  local item err read_err="" missing="" combined pending_bots="" comments_out comments_rc comments_ok=false result
  local checks_raw reviews_raw pushed_raw comments_raw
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
  checks_out=$(cr_checks "$R" "$PR" 2>"$RW_ERR_FILE") || checks_rc=$?
  if [ $checks_rc -eq 0 ] && printf '%s' "$checks_out" | jq -e 'type=="array"' >/dev/null 2>&1; then
    while IFS= read -r item; do
      [ -n "$item" ] || continue
      # A check is complete only when it has a terminal run and no pending run for the same name: statusCheckRollup keeps
      # an older completed duplicate alongside a newer pending replacement (bin/forge-github.sh), and that older run must
      # never settle the wait while its replacement is still running. This gate names an explicit list rather than a
      # required count, so it keeps its own logic separate from checks_by_name in bin/lib.sh (which applies the same
      # pending rule to the merge gate's required checks).
      printf '%s' "$checks_out" | jq -e --arg n "$item" \
        '[.[] | select(.name==$n)] as $runs
         | ($runs | any(.state=="pass" or .state=="fail" or .state=="other"))
           and ($runs | all(.state!="pending"))' >/dev/null 2>&1 \
        || missing="${missing:+$missing; }check $item did not complete on head $short within $maxi minutes"
    done <<< "$checks"
  else
    if [ $checks_rc -ne 0 ]; then checks_raw=$(cat "$RW_ERR_FILE" 2>/dev/null); else checks_raw=$checks_out; fi
    err=$(printf '%s' "$checks_raw" | tr '\n' ' ' | sed 's/  */ /g; s/^ //; s/ $//' | cut -c1-200)
    read_err="could not read checks for head $short within $maxi minutes: ${err:-cr_checks failed}"
  fi

  pushed_rc=0
  pushed_out=$(cr_head_pushed "$R" "$PR" 2>"$RW_ERR_FILE") || pushed_rc=$?
  pushed=$(printf '%s' "$pushed_out" | head -n1 | tr -d '\r' | sed 's/^ //; s/ $//')
  pushed_epoch=""
  [ $pushed_rc -eq 0 ] && [ -n "$pushed" ] && pushed_epoch=$(iso_to_epoch "$pushed")
  if [ -z "$pushed_epoch" ]; then
    if [ $pushed_rc -ne 0 ]; then pushed_raw=$(cat "$RW_ERR_FILE" 2>/dev/null); else pushed_raw=$pushed_out; fi
    err=$(printf '%s' "$pushed_raw" | tr '\n' ' ' | sed 's/  */ /g; s/^ //; s/ $//' | cut -c1-200)
    pushed_err="could not read head push time for head $short within $maxi minutes: ${err:-cr_head_pushed failed}"
  fi

  reviews_rc=0
  reviews_out=$(cr_list_reviews "$R" "$PR" 2>"$RW_ERR_FILE") || reviews_rc=$?
  if [ $reviews_rc -eq 0 ] && printf '%s' "$reviews_out" | jq -e 'type=="array"' >/dev/null 2>&1; then
    while IFS= read -r item; do
      [ -n "$item" ] || continue
      if ! printf '%s' "$reviews_out" | jq -e --arg b "$item" --arg h "$head" \
        'any(.[]; .author==$b and .commitId==$h)' >/dev/null 2>&1; then
        pending_bots="${pending_bots:+$pending_bots
}$item"
      fi
    done <<< "$bots"
  else
    if [ $reviews_rc -ne 0 ]; then reviews_raw=$(cat "$RW_ERR_FILE" 2>/dev/null); else reviews_raw=$reviews_out; fi
    err=$(printf '%s' "$reviews_raw" | tr '\n' ' ' | sed 's/  */ /g; s/^ //; s/ $//' | cut -c1-200)
    read_err="${read_err:+$read_err; }could not read reviews for head $short within $maxi minutes: ${err:-cr_list_reviews failed}"
  fi
  [ -z "$pushed_err" ] || read_err="${read_err:+$read_err; }$pushed_err"

  if [ -n "$pending_bots" ]; then
    comments_rc=0
    comments_out=$(cr_list_comments "$R" "$PR" 2>"$RW_ERR_FILE") || comments_rc=$?
    if [ $comments_rc -eq 0 ] && printf '%s' "$comments_out" | jq -e 'type=="array"' >/dev/null 2>&1; then
      comments_ok=true
    else
      if [ $comments_rc -ne 0 ]; then comments_raw=$(cat "$RW_ERR_FILE" 2>/dev/null); else comments_raw=$comments_out; fi
      err=$(printf '%s' "$comments_raw" | tr '\n' ' ' | sed 's/  */ /g; s/^ //; s/ $//' | cut -c1-200)
      read_err="${read_err:+$read_err; }could not read comments for head $short within $maxi minutes: ${err:-cr_list_comments failed}"
    fi
    while IFS= read -r item; do
      [ -n "$item" ] || continue
      if [ "$comments_ok" = true ]; then
        result=$(bot_finished_by_comment "$item" "$head" "$comments_out" "$pushed_epoch")
        case "$result" in
          completed) log "$K" merge "$item reported its review complete on head $short with no review submitted"; continue;;
          usage-limit) log "$K" merge "stopped waiting for $item: it reported its usage limit reached after head $short was pushed"; continue;;
        esac
      fi
      missing="${missing:+$missing; }$item did not review head $short within $maxi minutes"
    done <<< "$pending_bots"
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
MODE=$(effective_mode "$K"); echo "merge mode for $K: $MODE"
case "$MODE" in auto|onApproval) ;; *) fail "invalid merge mode";; esac
APPROVED_HOW=""

BOT_MERGE=false
allow_bot_merge && BOT_MERGE=true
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
      # A manual-merge park does not update the branch, so say when the branch is behind the base: the branch rule
      # requires branches to be up to date and will block the owner's merge until someone updates the branch.
      PARK_BEHIND_NOTE=""
      if [ "$BOT_MERGE" = false ] && [ "$(merge_state_pr "$R" "$PR")" = behind ]; then
        PARK_BEHIND_NOTE=" The branch is behind $BASE_BRANCH and the branch rule requires it to be up to date, so update it from $BASE_BRANCH before merging."
      fi
      if [ "$BOT_MERGE" = true ]; then
        MSG="This PR is green, reviewed and conflict free. The Software Factory is waiting for the owner's merge approval before it squash merges. To approve, add the label $AP or comment exactly $CMD on this PR.${RW_NOTE} Authored by AI"
        LINEAR_MSG="Waiting for merge approval on $(change_request_url "$PR"). Add the label $AP or comment exactly $CMD on the PR to approve.${RW_NOTE} Authored by AI"
      elif global_allow_bot_merge; then
        MSG="This PR is green, reviewed and conflict free: it is ready for the owner to merge. Bot merging is switched off for this repository in the policy (allowBotMerge is false for this repository), so the Software Factory will not merge it; please merge it yourself.${PARK_BEHIND_NOTE} Authored by AI"
        LINEAR_MSG="$(change_request_url "$PR") is ready for manual merge. Bot merging is switched off for this repository in the policy (allowBotMerge is false for this repository).${PARK_BEHIND_NOTE} Authored by AI"
      else
        MSG="This PR is green, reviewed and conflict free: it is ready for the owner to merge. Bot merging is switched off in the policy (merge.allowBotMerge is false), so the Software Factory will not merge it; please merge it yourself.${PARK_BEHIND_NOTE} Authored by AI"
        LINEAR_MSG="$(change_request_url "$PR") is ready for manual merge. Bot merging is switched off.${PARK_BEHIND_NOTE} Authored by AI"
      fi
      retry cr_comment "$R" "$PR" --body "$MSG" >/dev/null 2>&1
      retry orca linear comment add "$K" --body "$LINEAR_MSG" >/dev/null 2>&1
      log "$K" merge "awaiting merge approval, PR $PR"
    fi
    echo "awaiting approval for PR $PR"; exit 5
  fi
fi

"$B/claimctl.sh" set-stage "$K" merge-queue
# Wait longer than one holder can hold the queue: two wait_ci total budgets (60 minutes each by default), the branch
# update grace minute, the default 180 minute preMergeStatus wait and the 5 minute unstable merge-state retry add up to
# about 305 minutes, so the bound is 330 minutes. refresh_locks renews the claim, PR and merge-queue-<slug> locks in this
# loop too, so the watchdog cannot take the claim over and release it at its hard cap while the merge still waits for the
# queue. The merge-queue-<slug> lock's 90
# minute stale age is only for crash recovery: every wait round refreshes it well within that age, including each
# 180 minute preMergeStatus wait, so it cannot expire during a live merge.
MQ_READY_SINCE=$(jq -r '.awaitingSince // .reviewPostedAt // .stageStartedAt // empty' "$(claim_dir "$K")/state.json" 2>/dev/null)
mq_register "$K" "$PR" "$MQ_READY_SINCE"
MQ_READY_SINCE="$MQ_REGISTERED_READY"
MQ_SELF_ID=$(mq_id "$K" "$PR")
# Resolve merge.queue.maxPassOvers once in this process (logging a bad value at most once); mq_next inherits the value.
# shellcheck disable=SC2034 # read by mq_next in the command-substitution subshells below
MQ_MAX_PASS_OVERS=$(mq_max_pass_overs)
MQ_WAIT_MIN=${FACTORY_MERGE_QUEUE_WAIT_MINUTES:-330}
[[ "$MQ_WAIT_MIN" =~ ^[0-9]+$ ]] || MQ_WAIT_MIN=330
MQ_REFRESH_SEC=${MQ_REFRESH_SEC:-60}
[[ "$MQ_REFRESH_SEC" =~ ^[0-9]+$ ]] || MQ_REFRESH_SEC=60
MQ_LAST_REFRESH=0
end=$(( $(now_epoch) + MQ_WAIT_MIN*60 ))
# mq_wake_gap pushes end out to now + the wake grace window + one worst case waiting round (mq_gap_seconds, the
# gap threshold) + 20 seconds whenever it detects a newly armed own gap (a sleep or stall longer than the gap
# threshold), so this deadline cannot fire in the very round the grace window opens, while the lock is still free,
# and an 80 second or slower forced refresh right after waking still fits before the deadline. It never moves on a
# later round of the same grace window, and it never moves for a waiter that only sees the shared marker from a peer's
# gap without a gap of its own.
# queue_refresh_tick: refresh this waiter's forge facts at most every MQ_REFRESH_SEC and leave at once on a conflict.
queue_refresh_tick() {
  local now state
  now=$(now_epoch)
  if [ $(( now - MQ_LAST_REFRESH )) -ge "$MQ_REFRESH_SEC" ]; then
    mq_refresh "$K" "$PR"
    MQ_LAST_REFRESH=$(now_epoch)
    state=$(jq -r '.mergeState // empty' "$(mq_dir)/$MQ_SELF_ID.json" 2>/dev/null)
    [ "$state" = conflict ] && fail "merge conflicts with $BASE_BRANCH, remediation needed" 4
  fi
}
# mq_wake_gap [RESET]: run the one gap check; when it fires, reset the refresh timer, push the deadline out so the
# grace window plus one worst case round always fits before it (230 seconds with the defaults: 60 + 150 + 20), and
# log the wake once. Returns 0 on a gap. The deadline only moves here, on a newly detected own gap, never on a later
# round of the same grace window, so a waiter that merely sees the shared marker from a peer's gap never extends its
# own deadline. A waiter whose own refreshes are always slow arms at most FACTORY_MERGE_QUEUE_MAX_WAKE_WINDOWS windows
# in a row (default 3), after which mq_wake_check returns 1 and the waiter resumes the normal path. RESET (passed
# through to mq_wake_check, default 1) must be 0 at every call in the wait loop except the last one right before the
# deadline test: that is the only call made after this round's own refresh has had the chance to run, so it is the
# only one allowed to clear a reached cap back to 0 on a gap free round; every earlier call in the same round, and
# every call inside take_queue_lock, passes 0 so a quiet moment before this round's own (possibly slow) refresh runs
# cannot clear a cap reached on an earlier round and let the pattern hold off a lock attempt all over again, whatever
# MQ_REFRESH_SEC is and however many peers are waiting. Even that final call will not clear the cap when an earlier
# RESET 0 call in the same round already absorbed a capped gap, so a slow round with a held lock cannot reset the cap
# and start a fresh run of windows and deadline extensions.
mq_wake_gap() {
  local reset=${1:-1}
  if mq_wake_check "$K" "$PR" "$reset"; then
    MQ_LAST_REFRESH=0
    local room
    room=$(( $(now_epoch) + $(mq_wake_grace_seconds) + $(mq_gap_seconds) + 20 ))
    [ "$room" -gt "$end" ] && end=$room
    log "$K" merge "merge queue wake after a gap, holding the order for one waiting round"
    return 0
  fi
  return 1
}
# take_queue_lock: take this repository's merge-queue lock only when neither a shared or local grace window nor the gap check just
# before it holds this waiter off, then check once more right after acquisition; a grace window or gap seen after taking
# it releases our own lock and leaves this waiter waiting. In grace this neither logs a wake nor rewrites or re-arms the
# marker, so windows cannot chain. Keeps HAVE_Q set while the lock is held. Returns 0 with the lock held, 2 when held
# off by a gap or grace and 1 when another process holds it. Both gap checks pass RESET 0: see mq_wake_gap.
take_queue_lock() {
  if mq_in_grace || mq_wake_gap 0; then
    return 2
  fi
  "$B/lock.sh" acquire merge-queue "$QUEUE_LOCK_OWNER" 90 || return 1
  HAVE_Q=1
  if mq_in_grace || mq_wake_gap 0; then
    "$B/lock.sh" release merge-queue "$QUEUE_LOCK_OWNER" >/dev/null 2>&1 || true
    HAVE_Q=0
    return 2
  fi
  return 0
}
while :; do
  refresh_locks
  "$B/claimctl.sh" heartbeat "$K" 2>/dev/null
  mq_wake_gap 0 || true
  mq_touch "$K" "$PR" 2>/dev/null || true
  if mq_in_grace; then
    # After a sleep or a long stall, hold the order for one waiting round so sleeping peers can refresh before we prune
    # them or take the lone waiter fast path. A conflict found by the refresh still leaves at once with exit 4.
    queue_refresh_tick
  elif mq_wake_gap 0; then
    # A gap found right before the prune skips the prune and every lock attempt in this round.
    queue_refresh_tick
  else
    mq_prune 2>/dev/null || true
    if [ -z "$(mq_live_others "$K" "$PR")" ]; then
      # Lone waiter (or every other entry is stale): try the lock with no forge fact read, keeping the fast path unchanged.
      take_queue_lock; qrc=$?
      if [ "$qrc" = 0 ]; then break; fi
      # Someone else holds the lock without a live entry (for example an older waiter or an external holder), or a gap
      # was seen: still refresh facts so a new conflict leaves at once, but do not compute order since there are no peers.
      queue_refresh_tick
    else
      queue_refresh_tick
      if [ "$(mq_next)" = "$MQ_SELF_ID" ]; then
        take_queue_lock; qrc=$?
        if [ "$qrc" = 0 ]; then break; fi
        if [ "$qrc" = 2 ]; then queue_refresh_tick; fi
      fi
    fi
  fi
  # Check once more right before the deadline test, so a sleep that fell inside this round's refresh is still
  # noticed and extends the deadline whatever branch the round took (a fresh peer marker or mq_next picking a peer).
  # This is the one call in the loop left at the default RESET 1: it runs after this round's own refresh, if any, so
  # a gap free result here may clear a cap reached on an earlier round, except when an earlier RESET 0 check in this
  # same round already saw and consumed a capped gap; mq_wake_check remembers that and keeps the cap until a genuinely
  # gap free round.
  mq_wake_gap || true
  [ "$(now_epoch)" -ge "$end" ] && fail "merge queue wait timeout"
  sleep 20
done
if ! mq_record_turn "$MQ_SELF_ID" "$PR" "$MQ_READY_SINCE"; then
  log "$K" merge "could not record merge queue turn"
fi
mq_status_merging "$K" "$PR"
"$B/claimctl.sh" set-stage "$K" merging
# Read the head before and after the pre-update CI wait. Record it only when both reads succeed and name the same head,
# so a push during the wait is never recorded as tested green; otherwise clear any older green head. A failed read here
# is not a merge error.
PRE_WAIT_HEAD=""
POST_WAIT_HEAD=""
if PRE_WAIT_JSON=$(cr_view "$R" "$PR" headSha 2>/dev/null); then
  PRE_WAIT_HEAD=$(printf '%s' "$PRE_WAIT_JSON" | jq -r '.headSha // empty' 2>/dev/null) || PRE_WAIT_HEAD=""
fi
wait_ci || fail "CI not green before update: $WAIT_CI_MSG"
if POST_WAIT_JSON=$(cr_view "$R" "$PR" headSha 2>/dev/null); then
  POST_WAIT_HEAD=$(printf '%s' "$POST_WAIT_JSON" | jq -r '.headSha // empty' 2>/dev/null) || POST_WAIT_HEAD=""
fi
# Record the head whose required checks were green just before any branch update, so recover.sh can later prove
# that a failed check after an automatic base-only update came from another merge (base_clash_proof).
if [ -n "$PRE_WAIT_HEAD" ] && [ "$PRE_WAIT_HEAD" = "$POST_WAIT_HEAD" ]; then
  "$B/claimctl.sh" set-field "$K" checksGreenHead "$PRE_WAIT_HEAD"
  "$B/claimctl.sh" set-field "$K" checksGreenAt "$(date -u +%FT%TZ)"
else
  CLEAR_F="$(claim_dir "$K")/state.json"
  if jq 'del(.checksGreenHead, .checksGreenAt)' "$CLEAR_F" > "$CLEAR_F.tmp.$$" && mv "$CLEAR_F.tmp.$$" "$CLEAR_F"; then
    :
  else
    rm -f "$CLEAR_F.tmp.$$"
  fi
fi
MST=$(merge_state_pr "$R" "$PR")
case "$MST" in
  conflict) fail "merge conflicts with $BASE_BRANCH, remediation needed" 4;;
  behind|unknown)
    UBS=$(cr_update_from_base "$R" "$PR"); ubs_rc=$?
    # Both forges report a failed branch update as a nonzero exit with nothing useful on stdout (GitHub's update call,
    # GitLab's rebase call, an unreadable status, a timeout, or an unconfirmed base), and must be treated as an API error
    # to retry, never silently taken as "updated".
    [ $ubs_rc -eq 0 ] || api_error "could not update PR $PR from $BASE_BRANCH"
    echo "update from base: $UBS"
    if [ "$UBS" = conflict ]; then fail "merge conflicts with $BASE_BRANCH, remediation needed" 4; fi
    sleep 60;;
  *)
    echo "update from base: skipped, PR $PR is already up to date with $BASE_BRANCH"
    log "$K" merge "update from base: skipped, PR $PR is already up to date with $BASE_BRANCH";;
esac
PMS_CTX=$(pre_merge_status)
PMS_GATED=0
if [ -n "$PMS_CTX" ]; then
  if [ "$FORGE" = gitlab ]; then
    log "$K" merge "preMergeStatus ignored on GitLab"
    echo "preMergeStatus ignored on GitLab"
  else
    # Check reviews, unresolved threads, changes requested and blocking labels before starting the gated run, so an
    # unapproved pull request never requests the gated macOS suite run. The later verify_common still runs after the gate.
    verify_common
    request_pre_merge_status "$PMS_CTX"; pm_rc=$?
    if [ "$pm_rc" -eq 6 ]; then api_error "$PM_MSG"; fi
    [ "$pm_rc" -eq 0 ] || fail "$PM_MSG"
    PMS_GATED=1
  fi
fi
if [ "$PMS_GATED" = 1 ]; then wait_gates "$PMS_CTX"; else wait_gates ""; fi; wrc=$?
if [ "$wrc" -ne 0 ]; then
  if [ "$GATE_FAIL_SIDE" = pm ]; then
    if [ "$wrc" -eq 6 ]; then api_error "$PM_MSG"; fi
    fail "$PM_MSG"
  fi
  # Cancel a macOS run this merge started on the Linux failure path or when a new open review thread ends the wait,
  # and only while it is still pending on the exact head being gated. A run that was already pending, a run on another
  # commit and an ungated merge are left alone.
  if [ "$PMS_GATED" = 1 ] && [ "$PM_STARTED_HERE" = 1 ] && [ "$PM_DONE" != 1 ] && [ "$PM_RUN_HEAD" = "$PM_WAIT_HEAD" ]; then
    cancel_pre_merge_run "$K" "$R" "$PM_RUN_HEAD" "$PMS_CTX" cancel_wait_refresh "$PM_REPLACED_RUN" "$PM_RUN_ID"
  fi
  if [ "$GATE_FAIL_SIDE" = thread ]; then fail "$THREAD_MSG"; fi
  if [ "$wrc" -eq 6 ]; then api_error "$WAIT_CI_MSG"; fi
  fail "CI not green after update-branch: $WAIT_CI_MSG"
fi
# A pending non-required check run (the ci-macos.yml report job finishing right after it posts tests macOS=success)
# makes GitHub report mergeStateStatus UNSTABLE, which forge-github.sh maps to "unstable", until that run completes.
# Retry it as well as "unknown" only when the preMergeStatus gate ran, each for a bounded time, so a passing macOS gate
# never ends as needs human over a check that finishes a few seconds later while repositories without the gate keep
# failing on unstable immediately as before. 6 unknown reads and 12 unstable reads at 15 seconds each.
unknown_reads=0; unstable_reads=0
while :; do
  st=$(retry cr_view "$R" "$PR" mergeable | jq -r .mergeable)
  case "$st" in
    unknown) unknown_reads=$((unknown_reads + 1)); [ "$unknown_reads" -ge 6 ] && break;;
    unstable) [ "$PMS_GATED" = 1 ] || break; unstable_reads=$((unstable_reads + 1)); [ "$unstable_reads" -ge 12 ] && break;;
    *) break;;
  esac
  [ "${GH_TRY_FAST:-0}" = 1 ] || sleep 15
done
echo "state: $st"
[ "$st" = "clean" ] || fail "not clean: $st" "$([ "$st" = "conflict" ] && echo 4 || echo 2)"
verify_common
# verify_common re-reads the head (and can carry the review comment over to it): when a preMergeStatus gate ran, the
# head it passed on must still be the verified head. A push in that window (even one leaving the PR diff unchanged,
# such as an empty commit or a base merge) would otherwise merge a commit with no macOS run. Refuse as an API error so
# the next sweep starts over on the new head.
if [ -n "$PM_HEAD" ] && [ "$VERIFIED_HEAD" != "$PM_HEAD" ]; then
  api_error "PR $PR's head moved after preMergeStatus $PMS_CTX passed on ${PM_HEAD:0:12} (now ${VERIFIED_HEAD:0:12}), not merging"
fi
# verify_common (review_comment_ok) just set VERIFIED_HEAD to the head it checked, but the CI check most recently
# run (wait_ci, above) happened before that read, not after it: the head could in principle have moved in between.
# Confirm it has not, then check CI once more on it, before trusting VERIFIED_HEAD as the commit to merge; either
# failing is an API error so the next sweep starts over from scratch, never a silent merge of unreviewed or red code.
gh_try cr_view "$R" "$PR" headSha || api_error "could not re-read PR $PR's head before the final check"
RECHECKED_HEAD=$(jq -r .headSha < "$GH_TRY_FILE")
[ -n "$RECHECKED_HEAD" ] && [ "$RECHECKED_HEAD" != null ] || api_error "could not read PR $PR's head before the final check: the answer was empty"
[ "$RECHECKED_HEAD" = "$VERIFIED_HEAD" ] || api_error "PR $PR's head moved after the last check (was ${VERIFIED_HEAD:0:12}, now ${RECHECKED_HEAD:0:12}), not merging"
# With a preMergeStatus gate, confirm the status is still a pass on the exact commit being merged after both sides
# finished. A pass read early while the Linux checks were still running is not remembered as final: a later failed,
# pending, missing or unreadable status on this commit must never merge.
if [ "$PMS_GATED" = 1 ]; then
  pm_final=$(confirm_pre_merge_status "$R" "$VERIFIED_HEAD" "$PMS_CTX"); pm_final_rc=$?
  if [ "$pm_final_rc" -eq 6 ]; then api_error "$pm_final"; fi
  [ "$pm_final_rc" -eq 0 ] || fail "$pm_final"
fi
RS=$(req); rrc=$?
if [ $rrc -eq 0 ]; then
  checks_ok "$RS" || api_error "CI is no longer green on PR $PR before merging: $(checks_brief "$RS")"
else
  RS=$(cat "$CI_ERR_FILE" 2>/dev/null)
  api_error "CI is no longer green on PR $PR before merging: ${RS:-could not read checks}"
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
      CARRY_REASON="approved head is missing"
    fi
    # A transient compare/API failure is "unknown", not a mismatch: keep the approval and retry next sweep. An unreachable
    # approved head (4, force-push or rebase) is not transient: it can never be read, so treat it as a mismatch (void)
    # below, the same as the review path does, instead of retrying forever.
    [ "$prc" = 3 ] && api_error "could not read the compare diff of PR $PR after 3 attempts, approval kept, not merging"
    if [ "$prc" = 0 ] && { [ "${CARRY_CLEAN_MERGE:-0}" = 1 ] || { [ -n "$WANT_PID" ] && [ -n "$WANT_SHAPE" ] && [ "$PATCH_ID" = "$WANT_PID" ] && [ "$PATCH_SHAPE" = "$WANT_SHAPE" ]; }; }; then
      if [ "${CARRY_CLEAN_MERGE:-0}" = 1 ]; then
        log "$K" merge "approval kept: clean merge of the base branch, no new code"; echo "approval kept: clean merge of the base branch, no new code"
      else
        log "$K" merge "approval kept: only base moved"; echo "approval kept: only base moved"
      fi
    else
      if [ -z "$CARRY_REASON" ]; then
        if [ -z "$WANT_PID" ] || [ -z "$WANT_SHAPE" ]; then CARRY_REASON="recorded approval fingerprints are missing"
        elif [ "$PATCH_ID" != "$WANT_PID" ]; then CARRY_REASON="patch id differs"
        else CARRY_REASON="patch shape differs"
        fi
      fi
      ensure_label "$R" "$(awaiting_label)" FBCA04 "Software Factory: PR is green and reviewed, waiting for the owner's merge approval"
      retry cr_label_swap "$R" "$PR" "$(awaiting_label)" "$(approval_label)" >/dev/null 2>&1
      SWAP_RC=$?
      # Confirm merge-approved is gone before refreshing the approval baseline (as clear-approval.sh does): a failed swap
      # must never leave the old approval label on the PR while the claim records the new head.
      SWAP_REMOVED=0
      if gh_try cr_view "$R" "$PR" labels; then
        jq -re --arg n "$(approval_label)" '[.labels[]?] | index($n)' < "$GH_TRY_FILE" >/dev/null 2>&1 || SWAP_REMOVED=1
      fi
      [ "$SWAP_REMOVED" = 1 ] || api_error "could not clear $(approval_label) on PR $PR (exit $SWAP_RC); approval not voided, not merging"
      "$B/claimctl.sh" set-stage "$K" awaiting-approval; "$B/claimctl.sh" set-field "$K" awaitingSince "$(date -u +%FT%TZ)"; "$B/claimctl.sh" set-field "$K" awaitingDiffSha "$DIFF_SHA"; "$B/claimctl.sh" set-field "$K" awaitingHead "$CUR_HEAD"; "$B/claimctl.sh" set-field "$K" awaitingPatchId "$PATCH_ID"; "$B/claimctl.sh" set-field "$K" awaitingPatchShape "$PATCH_SHAPE"
      retry cr_comment "$R" "$PR" --body "The code of this PR changed after it entered the approval queue, so the earlier approval is void (reason: $CARRY_REASON). Approve again with the label $(approval_label) or a comment that is exactly $(approval_cmd). Authored by AI" >/dev/null 2>&1
      log "$K" merge "approval voided: PR diff changed ($CARRY_REASON)"; echo "approval voided, awaiting again"; exit 5
    fi
  fi
fi
if [ "$DRY_MERGE" = 1 ]; then clear_review_wait; echo "DRY_MERGE: would squash merge PR $PR now (mode $MODE, approval ${APPROVED_HOW:-n/a})"; log "$K" merge "DRY_MERGE reached final step for PR $PR"; exit 0; fi
# Pin the merge to VERIFIED_HEAD on both forges: review, conflicts, CI and any preMergeStatus gate have all been
# confirmed on exactly this head (GitLab's merge sha, GitHub's --match-head-commit). A fresh read here, right before
# merging, would reopen the gap the pin closes, since a push landing in between would never be re-verified.
[ -n "$VERIFIED_HEAD" ] || api_error "no verified head sha was recorded before merging PR $PR"
# Keep the merge call's stdout, stderr and exit code: a push between the final recheck above (including the onApproval
# re-verification) and this call is refused by the forge's expected-head pin, and that refusal must be logged with its
# reason instead of being dropped into a generic "merge did not complete" poll. On GitHub a failed call is retried by
# the next sweep through api_error (exit 6) only when the head moved or could not be read: a permanent refusal on an
# unchanged head (branch protection, missing permission, required approvals) falls through to the poll and ends as
# needs human instead of retrying forever. GitLab keeps its existing behavior: its merge call exit code is ignored and
# the poll decides, as before this change.
MERGE_OUT=$(cr_squash_merge "$R" "$PR" "$SUBJ" "Authored by AI" "$VERIFIED_HEAD" 2>&1); MERGE_RC=$?
if [ -n "$MERGE_OUT" ]; then printf '%s\n' "$MERGE_OUT"; fi
MERGE_FAIL_DETAIL=""
if [ "$FORGE" != gitlab ] && [ $MERGE_RC -ne 0 ]; then
  gh_try cr_view "$R" "$PR" headSha || api_error "squash merge of PR $PR failed (exit $MERGE_RC): ${MERGE_OUT:-no output}; could not re-read the PR head to check whether it moved"
  MERGE_HEAD=$(jq -r .headSha < "$GH_TRY_FILE")
  [ -n "$MERGE_HEAD" ] && [ "$MERGE_HEAD" != null ] || api_error "squash merge of PR $PR failed (exit $MERGE_RC): ${MERGE_OUT:-no output}; could not read the PR head to check whether it moved"
  if [ "$MERGE_HEAD" != "$VERIFIED_HEAD" ]; then
    api_error "squash merge of PR $PR failed (exit $MERGE_RC): ${MERGE_OUT:-no output}; PR head moved from ${VERIFIED_HEAD:0:12} to ${MERGE_HEAD:0:12}, will re-verify on next sweep"
  fi
  MERGE_FAIL_DETAIL=" (merge call exit $MERGE_RC: ${MERGE_OUT:-no output})"
fi
for _ in 1 2 3 4 5 6; do out=$(cr_view "$R" "$PR" state,mergeCommitSha 2>/dev/null | jq -r '.state+" "+(.mergeCommitSha//"")'); case "$out" in merged*) break;; esac; sleep 5; done
echo "$out"
case "$out" in merged*) clear_review_wait; log "$K" merge "PR $PR squash merged ${out#merged } (mode $MODE ${APPROVED_HOW:+approval: $APPROVED_HOW})"; exit 0;; *) fail "merge did not complete: $out$MERGE_FAIL_DETAIL";; esac
