#!/bin/bash
# recover.sh [--dry]   restart recovery. For every active claim with no live worker (no dispatch, or the dispatch is settled):
#   A start killed before it recorded its dispatch leaves a startInProgress mark on the claim; every branch below
#   (including the merge stages and fix) resolves it first: a live worker found in the claim's worktree is adopted
#   under the stage the mark names, with no attempt charged and nothing reset or rerun; an unreadable Orca list
#   starts nothing and changes nothing; no mark, or a worker gone with no trace, clears the mark and acts as below.
#   stage claimed..review : relaunch that stage's worker (idempotent stages), attempts+1, except a draft
#     pull request in stage qa, which is relaunched like any other QA stage without counting an attempt, while
#     its draft QA restarts count separately and release with needs-human at limits.maxRemediationAttempts
#   stage ci-wait/pr-maintenance/merge-queue/merging : PR merged -> finish.sh; PR open -> rerun merge.sh in background; no PR -> reset
#   stage fix : PR merged -> finish.sh; PR readable and open -> hand to bin/remediate.sh before any round limit
#     is applied, whatever its mergeable state (bin/remediate.sh applies the limits; it decides the next step: restarts
#     the fix worker, waits on CI, continues the merge queue or starts a review, or reports a blocker it cannot fix;
#     no attempt is charged here and no merge is rerun); closed or no PR -> reset
#   stage review, reviewRoute bot, no botReplyAt : skip and use no attempt inside stageRouting.botReplyTimeoutMinutes,
#     and past it while the bot chat is still working or cannot be read, bounded by limits.workerHardCapMinutes; once
#     the chat is stopped or silent, or at the hard limit -> fall back to the worker route once. Working means the
#     chat's last turn state is open (running is also accepted because the owner answer names it), stopped means the
#     chat is closed or missing, and silent means the chat is not closed and has no active turn (owner answer 4).
#     Decided before the
#     ordinary idle deferral and the attempt cap. The route change records reviewRouteAt, which counts as progress
#     like a stage change, so a fallback that starts no worker gets the ordinary stage timeout to retry instead of
#     being skipped as idle at once.
#   stage review with reviewApproved true for the current PR head, or with no PR at all : finished review,
#     handled like ci-wait/merge-queue (never relaunched; no PR resets the claim)
#   stage review with a stale reviewApproved for an earlier head : unapproved, the review is relaunched
#     unless a live merge or remediation still holds the pr-<N> lock (a recorded approval with a PR always
#     defers to a held lock, matching head or not)
#   attempts >= limits.maxRemediationAttempts : released with needs-human, naming that limit and round count, recording
#     the owner ask fields once the comment is posted so a later remediate.sh sweep does not ask again (a stage fix
#     claim with a readable open PR is handed to bin/remediate.sh before this limit)
#   base branch clash repair rounds >= limits.maxClashRounds : released with needs-human, naming that limit and round count,
#     recording the owner ask fields the same way
#   extra review round continuation retries at limits.maxRemediationAttempts : released with needs-human, naming retries and
#     that limit, recording the owner ask fields the same way; extraReviewRounds counts only fix rounds really started
#   a handed-back owner ask (needs-human removed from the Linear ticket) : owner ask fields cleared, attempts, clashRounds,
#     draftQaRestarts, extraReviewRounds and extraReviewRetries reset to 0, the last fix round record cleared, resume as today
# Reset = comment, issue back to $RESET_STATE, claim released (intake may claim it again and reuses the worktree).
# The chat that relaunches a stage receives its worker_done mail and continues the pipeline per PLAYBOOK.md.
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/diff-checks.sh" || exit 2
. "$(dirname "$0")/approval-diff.sh" || exit 2
DRY=0; [ "$1" = "--dry" ] && DRY=1
# Remove the temporary files approval-diff.sh writes for every exit path. recover.sh registers no other EXIT trap.
cleanup_tmp() { rm -f "$GH_TRY_FILE" "$TMP/ghtry-$$.err" "$TMP/cmp-old-$$.diff" "$TMP/cmp-new-$$.diff" "$TMP/cmp-base-$$.txt" "$TMP/cmp-base-$$.diff"; }
trap cleanup_tmp EXIT
LIMIT=$(policy '.limits.stageTimeoutMinutes // 45')
# shellcheck disable=SC2034 # read by ci_wait_info in lib.sh
CI_WAIT_MAX=$(policy '.limits.ciWaitMaxMinutes // 60')
role_of() { stage_role "$1"; }
stage_of_role() { case $1 in claimed|triage) echo triage;; *) echo $1;; esac; }
# live DISPATCH: judge the latest dispatch in the handover chain. 0 live, 1 settled or none,
# 2 the chain could not be read (failed read, loop or hop cap). SF_CHAIN_DISPATCH names the latest.
live() { worker_live_chain "$1"; }
pr_locked() { # PR -> 0 if a live merge/remediation holds the pr-PR lock
  "$SF/bin/lock.sh" show "pr-$1" >/dev/null 2>&1
}
reset_claim() { # KEY REASON [needs-human] [ASK_LIMIT_KEY] [ASK_KIND]
  local K=$1 REL="" ASK_LIMIT_KEY=${4:-} ASK_KIND=${5:-} LABEL_OK=0 COMMENT_OK=0
  if [ "$3" = "needs-human" ]; then
    if retry orca linear label add "$K" --label needs-human >/dev/null 2>&1; then LABEL_OK=1; fi
    REL=$2
  fi
  if retry orca linear comment add "$K" --body "Factory recovery: $2. The claim is released and the issue is back in $RESET_STATE. Authored by AI" >/dev/null 2>&1; then COMMENT_OK=1; fi
  retry orca linear status set "$K" --to "$RESET_STATE" >/dev/null 2>&1
  if [ -n "$REL" ]; then "$SF/bin/claimctl.sh" release "$K" released "$REL"
  else "$SF/bin/claimctl.sh" release "$K" released; fi
  log "$K" recover "reset: $2"
  if [ -n "$ASK_LIMIT_KEY" ] && [ -z "$ASK_KIND" ]; then
    case "$ASK_LIMIT_KEY" in
      limits.maxClashRounds) ASK_KIND=clash;;
      limits.autoExtraReviewRounds) ASK_KIND=review;;
      *) ASK_KIND=real;;
    esac
  fi
  # A release at a round limit is an owner ask: record the same fields ask_owner sets in bin/remediate.sh,
  # but only once the needs-human comment was really posted, so a later sweep does not ask for the same limit
  # and a failed notification still lets a later sweep ask. The hand-back check clears these fields.
  if [ -n "$REL" ] && [ -n "$ASK_LIMIT_KEY" ] && [ "$COMMENT_OK" = 1 ]; then
    "$SF/bin/claimctl.sh" set-field "$K" ownerAskBlocker "$2"
    "$SF/bin/claimctl.sh" set-field "$K" ownerAskLimitKey "$ASK_LIMIT_KEY"
    "$SF/bin/claimctl.sh" set-field "$K" ownerAskKind "$ASK_KIND"
    "$SF/bin/claimctl.sh" set-field "$K" ownerAskCommentPending false
    if [ "$LABEL_OK" = 1 ]; then
      "$SF/bin/claimctl.sh" set-field "$K" ownerAskLabelPending false
      "$SF/bin/claimctl.sh" set-field "$K" ownerAskedAt "$(date -u +%FT%TZ)"
    else
      "$SF/bin/claimctl.sh" set-field "$K" ownerAskLabelPending true
    fi
  fi
}
LOCK_HELD=0
READ_FAILED=0
unlock_claim() { # release the per-ticket lock held for the current claim, once
  [ "$LOCK_HELD" = 1 ] || return 0
  "$SF/bin/claimctl.sh" unlock "$K"
  LOCK_HELD=0
}
restore_ci_snapshot() { # put the claim back exactly as it was before ci_wait_info wrote any CI wait fields
  [ -n "$CI_CLAIM_SNAPSHOT" ] || return 0
  printf '%s' "${CI_CLAIM_SNAPSHOT%x}" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  CI_CLAIM_SNAPSHOT=""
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
relaunch_worker() { # KEY STAGE ATTEMPTS (claim lock held; released before run.sh)
  local K=$1 STAGE=$2 A=$3 F ROLE M NS W RC
  F="$(claim_dir "$K")/state.json"
  # The main loop below already resolved any startInProgress mark before the attempt cap, once per
  # claim: live was adopted and unreadable kept the claim there already, so only a none verdict (the
  # worker is gone with no trace, or there was no mark at all) ever reaches this function.
  if [ "$SF_START_PROBE_MARK" = 1 ] && { [ "$SF_START_PROBE_STAGE" = fix ] || [ "$SF_START_PROBE_STAGE" = root-cause ]; }; then
    # Stage fix (and its root-cause step) is owned by bin/remediate.sh (the blocker file, the
    # pr-<N> lock and the review records it keeps), never by this function's own relaunch: a start
    # killed with no trace just hands the claim to bin/remediate.sh instead of starting it here.
    if [ $DRY = 1 ]; then
      echo "WOULD clear $K: stage $SF_START_PROBE_STAGE start in progress found no worker; bin/remediate.sh decides the next step"
      return 0
    fi
    clear_fix_start_update "$K"
    if "$SF/bin/claimctl.sh" set-stage "$K" fix; then
      log "$K" recover "stage $SF_START_PROBE_STAGE start in progress found no worker; cleared the mark and left the claim at stage fix for bin/remediate.sh to decide the next step"
      echo "skip $K: stage $SF_START_PROBE_STAGE start in progress found no worker; bin/remediate.sh decides the next step"
    else
      log "$K" recover "could not move $K to stage fix after a stage $SF_START_PROBE_STAGE start in progress found no worker"
      echo "skip $K: could not move $K to stage fix after a stage $SF_START_PROBE_STAGE start in progress found no worker"
    fi
    return 0
  fi
  if [ "$SF_START_PROBE_MARK" = 1 ]; then
    # The worker is gone with no trace: relaunch the stage the mark names (what the killed start
    # was actually for), not the claim's own, possibly older, stage field. set-stage with no
    # dispatch records that stage on the claim and clears the mark in the same write, so a relaunch
    # that is blocked or fails below still starts from the marked stage on the next sweep instead
    # of reverting to the claim's older stage.
    STAGE=$SF_START_PROBE_STAGE
    if [ $DRY = 0 ]; then
      "$SF/bin/claimctl.sh" set-stage "$K" "$STAGE"
      clear_fix_start_update "$K"
    fi
  fi
  # The claim itself is already counted as active, so allow the relaunch at the cap but never above it.
  if ! read_capacity; then
    echo "skip $K: cannot read global implementation capacity"
    return 0
  fi
  if [ "$CAP_ACTIVE" -gt "$CAP_MAX" ]; then
    echo "skip $K: over global implementation cap ($CAP_ACTIVE active, limit $CAP_MAX)"
    return 0
  fi
  ROLE=$(role_of "$STAGE"); M=$(jq -r --arg r "$ROLE" '.models[$r][0]' "$POL"); NS=$(stage_of_role "$STAGE"); W=$(worktree_of "$K")
  if [ $DRY = 1 ]; then echo "WOULD resume $K: relaunch stage $NS with $M (worktree ${W:-none, would create})"; return 0; fi
  if [ -z "$W" ]; then
    git -C "$CHECKOUT" fetch -q origin "$BASE_BRANCH"
    orca worktree create --repo "name:$REPO_NAME" --name "$(echo "$K" | tr A-Z a-z)-recovered" --base-branch "origin/$BASE_BRANCH" --branch "factory/$K" --setup skip --json >/dev/null 2>&1
    W=$(worktree_of "$K"); [ -n "$W" ] || { reset_claim "$K" "worktree missing and could not be created"; return 1; }
    orca worktree set --worktree "path:$W" --no-parent >/dev/null 2>&1
  fi
  unlock_claim
  "$SF/bin/run.sh" "$K" "$NS" "$M"; RC=$?
  if [ "$RC" = 5 ]; then
    echo "skip $K: stage $NS busy (per-ticket claim lock held); retry next sweep"
    return 0
  fi
  if [ "$RC" = 6 ]; then
    echo "skip $K: stage $NS at the review round limit (owner question open); retry after bin/findings.sh resume $K"
    return 0
  fi
  if [ "$RC" = 10 ]; then
    echo "skip $K: stage $NS handled by the plan size check (no worker started); no attempt counted"
    log "$K" recover "skip: stage $NS handled by the plan size check (no worker started), no attempt counted"
    return 0
  fi
  if start_rc_unknown "$RC"; then
    # The start result is unknown and a worker may be running (with any recorded dispatch kept at its stage).
    # Do not report the pause as resumed or as a clean failure; keep the claim active for the next sweep.
    if [ "$RC" = 7 ]; then
      UNKNOWN_DETAIL="worker may be running"
      UNKNOWN_SHORT=""
    else
      UNKNOWN_DETAIL="killed by signal, exit $RC; worker may be running"
      UNKNOWN_SHORT=" (killed by signal, exit $RC; worker may be running)"
    fi
    if [ "$ROUND_KIND" = review ]; then
      jq '.extraReviewRetries=((.extraReviewRetries//0)+1)' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
    elif [ "$DRAFT_QA" = 1 ]; then
      jq '.draftQaRestarts=((.draftQaRestarts//0)+1)' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
    else
      jq '.attempts=((.attempts//0)+1)' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
    fi
    if [ "$DRAFT_QA" = 1 ]; then
      DQ_RESTARTS=$(jq -r '.draftQaRestarts // 0' "$F" 2>/dev/null) || DQ_RESTARTS=0
      ATTEMPT_LOG="no attempt counted for the draft; draft QA restart $DQ_RESTARTS of $(max_remediation_attempts)"
    else
      ATTEMPT_LOG="attempt $((A+1))"
    fi
    log "$K" recover "stage $NS worker start result unknown$UNKNOWN_SHORT ($ATTEMPT_LOG); leaving the claim active for the next sweep"
    echo "skip $K: stage $NS start result unknown ($UNKNOWN_DETAIL); leaving the claim active for the next sweep"
    return 0
  fi
  if [ "$ROUND_KIND" = review ]; then
    jq '.extraReviewRetries=((.extraReviewRetries//0)+1)' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  elif [ "$DRAFT_QA" = 1 ]; then
    jq '.draftQaRestarts=((.draftQaRestarts//0)+1)' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  else
    jq '.attempts=((.attempts//0)+1)' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  fi
  if [ "$DRAFT_QA" = 1 ]; then
    DQ_RESTARTS=$(jq -r '.draftQaRestarts // 0' "$F" 2>/dev/null) || DQ_RESTARTS=0
    log "$K" recover "resuming stage $NS (draft in QA, no attempt counted); draft QA restart $DQ_RESTARTS of $(max_remediation_attempts)"
  else
    log "$K" recover "resuming stage $NS (attempt $((A+1)))"
  fi
  [ "$RC" = 0 ] && echo "resumed $K at $NS" || echo "resume of $K failed"
}
for K in $("$SF/bin/claimctl.sh" active); do
  "$SF/bin/claimctl.sh" lock "$K"; rc=$?
  if [ $rc -ne 0 ]; then
    [ $rc -eq 1 ] && { echo "skip $K: claim busy (lock held)"; continue; }
    continue
  fi
  LOCK_HELD=1
  MERGED_EXCEPTION=0
  STALE_REVIEW_IGNORED=0
  CHAIN_UNREADABLE=0
  DRAFT_QA=0
  DRAFT_QA_UNKNOWN=0
  CI_CLAIM_SNAPSHOT=""
  F="$(claim_dir "$K")/state.json"; STAGE=$(jq -r .stage "$F"); D=$(jq -r '.dispatchId // empty' "$F"); A=$(jq -r '.attempts // 0' "$F")
  if lead_handoff_waiting "$F"; then
    echo "skip $K: script-started worker $D is waiting for a session handoff"
    [ "$DRY" = 1 ] || log "$K" recover "skip: script-started worker $D is waiting for a session handoff, no attempt charged"
    unlock_claim; continue
  fi
  LAST_FIX_KIND=$(last_fix_round_kind "$F")
  SINCE=$(progress_since "$F"); AGE=$(( ( $(now_epoch) - $(iso_to_epoch "$SINCE") ) / 60 ))
  SINCE_NOHB=$(progress_since_no_heartbeat "$F"); SINCE_NOHB=${SINCE_NOHB:-$SINCE}
  AGE_NOHB=$(( ( $(now_epoch) - $(iso_to_epoch "$SINCE_NOHB") ) / 60 ))
  if [ "$STAGE" = "awaiting-approval" ]; then echo "skip $K: awaiting owner merge approval (bin/approvals.sh handles it)"; unlock_claim; continue; fi
  HK=$(hold_kind "$F")
  if [ "$HK" != "none" ]; then
    if [ "$HK" = "owner" ]; then echo "skip $K: parked on owner decision (no recovery)"
    elif [ "$HK" = "waiting-pr" ] || [ "$HK" = "waiting-issue" ]; then echo "skip $K: parked waiting for $(hold_label "$F") (no recovery, no automatic release)"
    else echo "skip $K: waiting for $(hold_label "$F") (bin/release-holds.sh handles it)"; fi
    unlock_claim; continue
  fi
  # A claim waiting for automated reviews is owned by watchdog.sh (it reruns merge.sh on each sweep to recheck whether
  # the reviews settled, or to park on timeout, with the deadline pinned per head); recover must not rerun merge.sh,
  # burn an attempt or release it as needs-human.
  if [ -n "$(jq -r '.reviewWaitUntil // empty' "$F")" ]; then echo "skip $K: waiting for automated reviews (the watchdog handles it)"; unlock_claim; continue; fi
  live "$D"; LIVE_RC=$?
  if [ "$LIVE_RC" = 2 ]; then
    # An unreadable chain is a kept claim, not a failed read of the run: print and log the keep and
    # continue with the other claims. It still reaches the ticket-state gate below, so a Done or
    # Canceled ticket is handled by its own rule (including the merged exception) rather than kept here.
    echo "skip $K: worker $D chain could not be read, not released"
    log "$K" recover "worker $D chain could not be read (failed read, loop or hop cap), not released"
    CHAIN_UNREADABLE=1
  fi
  if [ "$LIVE_RC" = 0 ]; then
    LATEST_D=${SF_CHAIN_DISPATCH:-$D}
    claim_follow_dispatch "$K" "$D" "$LATEST_D" "$DRY"
    if [ "$LATEST_D" != "$D" ]; then
      echo "skip $K: worker $LATEST_D alive in stage $STAGE (dispatch $D handed on)"
    else
      echo "skip $K: worker $D alive in stage $STAGE"
    fi
    unlock_claim; continue
  fi
  # A bot review still inside its reply window, or past it with a chat that is still working or unreadable, is
  # healthy work in flight: no worker will start for it, so this is decided before the ordinary idle deferral and
  # before the attempt cap. Watchdog.sh keeps a waiting bot review for up to the worker hard cap plus the stage
  # limit and leaves the fallback to recover.sh, so a review that outlives the ordinary stage timeout must still be
  # checked here and fall back at the hard limit instead of being skipped as idle. Otherwise a claim whose earlier
  # stages used up the attempts is released as needs-human in the middle of a good review.
  BOTWAIT=0 # 1 = bot review still waiting (window, working or unreadable), 2 = fallback due, 0 = not the bot-wait case
  if [ "$CHAIN_UNREADABLE" = 0 ] && bot_review_waiting "$F"; then
    bot_wait_state "$K" "$F"
    case "$BOT_WAIT" in
      window|working|unreadable) BOTWAIT=1;;
      *) BOTWAIT=2;;
    esac
  fi
  if [ "$CHAIN_UNREADABLE" = 0 ] && [ "$BOTWAIT" = 1 ] \
    && [ "$(jq -r '.reviewApproved // false' "$F" 2>/dev/null)" != true ]; then
    case "$BOT_WAIT" in
      window) echo "skip $K: bot review running (${BOTAGE} of ${BOTTO} minutes) [repo=$REPO_GH]";;
      working)
        [ "$DRY" = 1 ] || "$SF/bin/claimctl.sh" set-field "$K" botWorkingAt "$(date -u +%FT%TZ)"
        echo "skip $K: bot review chat still working (${BOTAGE} minutes, hard limit ${BOTCAP}) [repo=$REPO_GH]";;
      unreadable) echo "skip $K: bot review chat could not be read (${BOTAGE} minutes, hard limit ${BOTCAP}) [repo=$REPO_GH]";;
    esac
    unlock_claim; continue
  fi
  # A draft pull request open while QA runs is still QA work: remember whether this claim is one so
  # the pending-CI exemption below never treats it as a merge-stage PR, and relaunch its dead QA
  # worker without counting an attempt after the start mark probe. This read never skips the claim
  # before that probe; an unreadable value is handled as unknown after the probe.
  if [ "$STAGE" = "qa" ] && draft_during_qa; then
    DQ_PR=$(claim_pr_number "$F")
    if ! [[ "$DQ_PR" =~ ^[0-9]+$ ]]; then
      DQ_LIST=$(retry cr_list "$REPO_GH" number,state --head "factory/$K" --state open 2>/dev/null); DQ_LRC=$?
      if [ "$DQ_LRC" -ne 0 ] || { [ -n "$DQ_LIST" ] && ! printf '%s' "$DQ_LIST" | jq -e 'type=="array"' >/dev/null 2>&1; }; then
        DRAFT_QA_UNKNOWN=1
      else
        DQ_PR=$(printf '%s\n' "$DQ_LIST" | jq -r 'if type=="array" then (.[0].number // empty) else empty end' 2>/dev/null) || DQ_PR=""
      fi
    fi
    if [ "$DRAFT_QA_UNKNOWN" = 0 ] && [[ "$DQ_PR" =~ ^[0-9]+$ ]]; then
      is_draft "$REPO_GH" "$DQ_PR"; DQ_RC=$?
      case "$DQ_RC" in
        0) DRAFT_QA=1;;
        1) DRAFT_QA=0;;
        *) DRAFT_QA_UNKNOWN=1;;
      esac
    fi
  fi
  if [ "$CHAIN_UNREADABLE" = 0 ] && [ "$BOTWAIT" = 0 ] && [ "$AGE" -gt "$LIMIT" ]; then echo "skip $K: idle ${AGE}m, the watchdog handles it"; unlock_claim; continue; fi
  # A fresh heartbeat can hide a stale stage from the deferral above. Keep the same bounded pending-CI and fresh-push
  # exemptions watchdog.sh applies, so recovery does not release or relaunch a claim that is only waiting on CI.
  # A draft in QA is never such a merge-stage wait.
  if [ "$CHAIN_UNREADABLE" = 0 ] && [ "$BOTWAIT" = 0 ] && [ "$AGE_NOHB" -gt "$LIMIT" ] && [ "$DRAFT_QA" = 0 ] && [ "$DRAFT_QA_UNKNOWN" = 0 ]; then
    CPR=$(claim_pr_number "$F")
    if ! [[ "$CPR" =~ ^[0-9]+$ ]]; then
      CLRC=0
      CPL=$(retry cr_list "$REPO_GH" number,state --head "factory/$K" --state open 2>/dev/null) || CLRC=$?
      if [ "$CLRC" -ne 0 ] || { [ -n "$CPL" ] && ! printf '%s' "$CPL" | jq -e 'type=="array"' >/dev/null 2>&1; }; then
        echo "skip $K: stage $STAGE idle ${AGE_NOHB}m but open PR list for factory/$K could not be read, not released"
        READ_FAILED=1
        unlock_claim; continue
      fi
      CPR=$(printf '%s' "$CPL" | jq -r '.[0].number // empty' 2>/dev/null) || CPR=""
    fi
    if [[ "$CPR" =~ ^[0-9]+$ ]]; then
      [ "$DRY" = 1 ] || CI_CLAIM_SNAPSHOT=$(cat "$F"; printf x)
      ci_wait_info "$K" "$F" "$CPR" "$DRY"; CI_RC=$?
      if [ "$CI_RC" = 13 ] || [ "$CI_RC" = 14 ]; then
        if [ "$CI_RC" = 13 ]; then echo "skip $K: stage $STAGE idle ${AGE_NOHB}m but PR $CPR checks could not be read, not released"
        else echo "skip $K: stage $STAGE idle ${AGE_NOHB}m but PR $CPR head could not be read, not released"; fi
        READ_FAILED=1
        unlock_claim; continue
      fi
      if [ -n "$CI_PUSH_AGE" ] && [ "$CI_PUSH_AGE" -le "$LIMIT" ]; then
        echo "skip $K: stage $STAGE, PR $CPR pushed ${CI_PUSH_AGE}m ago, not released"; unlock_claim; continue
      fi
      case "$CI_RC" in
        0) echo "skip $K: waiting on CI for PR $CPR ($CI_RUNNING checks running), not released"; unlock_claim; continue;;
        13|14) ;; # read failure handled above
      esac
    fi
  fi
  # A review whose recorded approval is for the current PR head is finished work: bin/merge.sh owns the PR from
  # here (it stays at stage review until its first wait_ci returns, and as a plain background job live() cannot see
  # it). A stale approval for an earlier head is ignored so the needed review is relaunched instead. The PR list
  # (with headSha) is read once here for the merge-queue stages and for a recorded review approval.
  MSTAGE=$STAGE; REVIEW_APPROVED=0; MPRJ=""; MPR=""; NEED_LIST=0; REVIEW_APPROVAL_RECORDED=0
  case $MSTAGE in ci-wait|pr-maintenance|merge-queue|merging|fix) NEED_LIST=1;; esac
  if [ "$STAGE" = "review" ] && [ "$(jq -r '.reviewApproved // false' "$F")" = "true" ]; then
    NEED_LIST=1; REVIEW_APPROVAL_RECORDED=1
  fi
  # A live background merge.sh or other remediation holding the per-PR lock is healthy work in
  # flight: it is not a dispatch, so live() cannot see it. Decided before the attempt cap so a
  # claim whose earlier stages used up the attempts is never released mid-merge.
  if [ "$NEED_LIST" = 1 ]; then
    MPRC=0
    MPRAW=$(cr_list "$REPO_GH" number,state,title,headSha,mergeable --head "factory/$K" --state all) || MPRC=$?
    if [ "$MPRC" -ne 0 ]; then
      echo "skip $K: cannot read pull requests for factory/$K"
      log "$K" recover "cannot read pull requests for factory/$K"
      READ_FAILED=1
      unlock_claim; continue
    fi
    if ! MPRJ=$(printf '%s\n' "$MPRAW" | jq -c 'if type=="array" then (.[0]//empty) else error("not an array") end'); then
      echo "skip $K: cannot parse pull requests for factory/$K"
      log "$K" recover "cannot parse pull requests for factory/$K"
      READ_FAILED=1
      unlock_claim; continue
    fi
    if [ -n "$MPRJ" ] && ! printf '%s\n' "$MPRJ" | jq -e 'type=="object" and (.number|type)=="number" and (.state|type)=="string" and (.title|type)=="string"' >/dev/null 2>&1; then
      echo "skip $K: cannot parse pull requests for factory/$K"
      log "$K" recover "cannot parse pull requests for factory/$K"
      READ_FAILED=1
      unlock_claim; continue
    fi
    MPR=$(printf '%s\n' "$MPRJ" | jq -r '.number // empty' 2>/dev/null) || MPR=""
    if [ "$REVIEW_APPROVAL_RECORDED" = 1 ]; then
      RPHEAD=$(jq -r '.reviewPostedHead // empty' "$F" 2>/dev/null) || RPHEAD=""
      CUR_HEAD=""
      if [ -n "$MPRJ" ]; then CUR_HEAD=$(printf '%s\n' "$MPRJ" | jq -r '.headSha // empty' 2>/dev/null) || CUR_HEAD=""; fi
      if [ -n "$MPRJ" ] && [ -z "$CUR_HEAD" ]; then
        echo "skip $K: cannot read the PR head for factory/$K"
        log "$K" recover "cannot read the PR head for factory/$K"
        READ_FAILED=1
        unlock_claim; continue
      fi
      if [ -z "$MPRJ" ]; then
        REVIEW_APPROVED=1; MSTAGE=ci-wait
        echo "$K: review approved but no PR exists, stage review handled as the merge queue"
      elif [ -n "$RPHEAD" ] && [ "$RPHEAD" = "$CUR_HEAD" ]; then
        REVIEW_APPROVED=1; MSTAGE=ci-wait
        echo "$K: review approved for current head, stage review handled as the merge queue"
      else
        echo "$K: stale review approval ignored (reviewed head ${RPHEAD:-none}, current head ${CUR_HEAD:0:7}); stage review handled normally"
        STALE_REVIEW_IGNORED=1
      fi
    fi
  fi
  LOCKCHECK=0
  case $MSTAGE in
   ci-wait|pr-maintenance|merge-queue|merging|fix) LOCKCHECK=1;;
   *) [ "$REVIEW_APPROVAL_RECORDED" = 1 ] && LOCKCHECK=1;;
  esac
  if [ "$LOCKCHECK" = 1 ] && [ -n "$MPR" ] && pr_locked "$MPR"; then
    echo "skip $K: PR $MPR is held by a live merge or remediation (stage $STAGE)"; unlock_claim; continue
  fi
  # The bot wait was decided before the idle deferral. Skip a waiting chat here once the approval check above has
  # ruled out a recorded approval for the current head; a stale approval is ignored and takes the same wait.
  if [ "$CHAIN_UNREADABLE" = 0 ] && [ "$REVIEW_APPROVED" = 0 ] && [ "$BOTWAIT" = 1 ]; then
    case "$BOT_WAIT" in
      window) echo "skip $K: bot review running (${BOTAGE} of ${BOTTO} minutes) [repo=$REPO_GH]";;
      working)
        [ "$DRY" = 1 ] || "$SF/bin/claimctl.sh" set-field "$K" botWorkingAt "$(date -u +%FT%TZ)"
        echo "skip $K: bot review chat still working (${BOTAGE} minutes, hard limit ${BOTCAP}) [repo=$REPO_GH]";;
      unreadable) echo "skip $K: bot review chat could not be read (${BOTAGE} minutes, hard limit ${BOTCAP}) [repo=$REPO_GH]";;
    esac
    unlock_claim; continue
  fi
  HANDBACK_RC=1
  if [ "$CHAIN_UNREADABLE" = 0 ]; then
    handback_check "$K" "$F" "$DRY"
    HANDBACK_RC=$?
  fi
  if [ "$HANDBACK_RC" = 2 ]; then
    echo "skip $K: could not read the Linear labels or state of $K"
    log "$K" recover "could not read the Linear labels or state of $K, skipping"
    unlock_claim; continue
  fi
  # Never relaunch, reset or release a claim whose Linear ticket is already Done or Canceled, and fail closed when its
  # state cannot be read (the same gate as bin/remediate.sh). The one exception is a Done ticket at a merge-queue stage
  # whose PR is already merged: bin/finish.sh sets the ticket Done itself, so a half-finished merge is still completed.
  if [ "${SF_HANDBACK_LABELS_KEY:-}" = "$K" ]; then
    TSTATE="${SF_HANDBACK_STATE:-}"
  else
    LJ=$(retry orca linear issue "$K" --json 2>/dev/null) || LJ=""
    TSTATE=$(printf '%s' "$LJ" | jq -r '(.result.issue.state | if type=="object" then .name else . end) // empty' 2>/dev/null)
  fi
  case "$TSTATE" in
    Done|Canceled)
      case $MSTAGE in
        ci-wait|pr-maintenance|merge-queue|merging|fix)
          if [ "$TSTATE" = "Done" ] && [ -n "$MPRJ" ] && [ "$(printf '%s\n' "$MPRJ" | jq -r '.state // empty' 2>/dev/null)" = "merged" ]; then
            MERGED_EXCEPTION=1
          fi;;
      esac
      if [ "$MERGED_EXCEPTION" = 0 ]; then
        restore_ci_snapshot
        echo "skip $K: ticket is $TSTATE, leaving the claim for cleanup/finish"
        [ "$DRY" = 1 ] || log "$K" recover "skip: ticket is $TSTATE, leaving the claim for cleanup/finish"
        unlock_claim; continue
      fi;;
    ""|null)
      restore_ci_snapshot
      echo "skip $K: could not read the Linear state of $K"
      [ "$DRY" = 1 ] || log "$K" recover "could not read the Linear state of $K, skipping"
      unlock_claim; continue;;
  esac
  if [ "$CHAIN_UNREADABLE" = 1 ] && [ "$MERGED_EXCEPTION" = 0 ]; then
    # The chain keep was already printed and logged above; a finished ticket has now had its own
    # say, and a Done merge-stage ticket with a merged pull request still falls through to finish.
    unlock_claim; continue
  fi
  if [ "$STALE_REVIEW_IGNORED" = 1 ]; then
    log "$K" recover "stale review approval ignored: reviewed head ${RPHEAD:-none}, current head ${CUR_HEAD:0:7}"
  fi
  if [ "$HANDBACK_RC" = 0 ]; then
    if [ "$DRY" = 1 ]; then unlock_claim; continue; fi
    A=$(jq -r '.attempts // 0' "$F")
  fi
  # Reconcile journaled claim updates under the held claim lock before reading the round record or
  # counters below, so a write journaled while another process held the lock (a busy clear, a busy
  # round-record spend) still decides this sweep's round kind. The dry run never changes the claim.
  if [ "$DRY" = 0 ]; then
    if ! fold_pending_updates "$(dirname "$F")/pending-updates" "$F"; then
      echo "skip $K: could not reconcile journaled claim updates"
      log "$K" recover "could not reconcile journaled claim updates, skipping"
      unlock_claim; continue
    fi
    LAST_FIX_KIND=$(last_fix_round_kind "$F")
    A=$(jq -r '.attempts // 0' "$F")
  fi
  # A start killed before it recorded its dispatch leaves startInProgress on the claim. Resolve it
  # once here, before any conflict skip or round limit can release or skip the claim: a skip or
  # release drops the mark, which would lose track of a worker that may still be running. This
  # single probe replaces the ones relaunch_worker and the merge-stage branch below used to make
  # on their own, both of which ran only after this same limit check had already passed.
  start_mark_probe "$K"
  case "$SF_START_PROBE" in
    live)
      if [ $DRY = 1 ]; then echo "WOULD adopt $K at $SF_START_PROBE_STAGE: live dispatch $SF_START_PROBE_DISPATCH found for a start in progress"; unlock_claim; continue; fi
      ADOPT_RELEASE_REASON=$(jq -r '.factoryReleaseReason // empty' "$F" 2>/dev/null) || ADOPT_RELEASE_REASON=""
      apply_fix_start_update "$K" "$SF_START_PROBE_STAGE" "$SF_START_PROBE_DISPATCH"
      if "$SF/bin/claimctl.sh" set-stage "$K" "$SF_START_PROBE_STAGE" "$SF_START_PROBE_DISPATCH"; then
        if [ "$SF_START_PROBE_STAGE" = root-cause ] && [ -n "$ADOPT_RELEASE_REASON" ]; then
          "$SF/bin/claimctl.sh" set-field "$K" factoryReleaseReason "$ADOPT_RELEASE_REASON"
        fi
        log "$K" recover "adopted dispatch $SF_START_PROBE_DISPATCH for stage $SF_START_PROBE_STAGE start in progress; no second worker started"
        echo "skip $K: adopted dispatch $SF_START_PROBE_DISPATCH for stage $SF_START_PROBE_STAGE start in progress; no second worker started"
      else
        log "$K" recover "could not adopt live dispatch $SF_START_PROBE_DISPATCH for stage $SF_START_PROBE_STAGE, skipping"
        echo "skip $K: could not adopt live dispatch $SF_START_PROBE_DISPATCH for stage $SF_START_PROBE_STAGE"
      fi
      unlock_claim; continue;;
    unreadable)
      if [ $DRY = 1 ]; then echo "WOULD keep $K at $STAGE: start in progress and Orca could not be read"; unlock_claim; continue; fi
      log "$K" recover "start in progress at stage $STAGE and Orca could not be read; starting nothing"
      echo "skip $K: start in progress at stage $STAGE and Orca could not be read; starting nothing"
      unlock_claim; continue;;
  esac
  if [ "$DRAFT_QA_UNKNOWN" = 1 ]; then
    echo "skip $K: stage qa but could not read whether the pull request is a draft"
    [ "$DRY" = 1 ] || log "$K" recover "stage qa and could not read whether the pull request is a draft, skipping"
    READ_FAILED=1
    unlock_claim; continue
  fi
  # A claim at stage fix with a readable open pull request goes to bin/remediate.sh before any round limit is
  # applied, whatever its mergeable state: bin/remediate.sh applies the limits. The start mark probe above runs
  # first. A merged, closed, missing or unreadable pull request keeps the path below; the dry run prints the
  # same hand-over and changes nothing.
  if [ "$MERGED_EXCEPTION" = 0 ] && [ "$STAGE" = "fix" ] && [ -n "$MPR" ] && [ -n "$MPRJ" ] \
    && [ "$(printf '%s\n' "$MPRJ" | jq -r '.state // empty' 2>/dev/null)" = open ]; then
    if [ $DRY = 1 ]; then echo "WOULD hand $K at stage fix to bin/remediate.sh (PR $MPR)"; else
      log "$K" recover "stage fix, PR $MPR handed to bin/remediate.sh (it decides the next step)"
      echo "skip $K: stage fix, PR $MPR is owned by bin/remediate.sh (it decides the next step: restart the fix worker, wait on CI, continue the merge queue, start a review, or report a blocker it cannot fix)"
    fi
    unlock_claim; continue
  fi
  # An open pull request that conflicts with the base branch is repaired by bin/remediate.sh, which applies the
  # clash round limit and asks the owner. recover.sh must not spend a round, rerun merge.sh or release the claim
  # for it, even when its counters are used up. A claim at stage fix with a readable open pull request was handed
  # over above, whatever its mergeable state. An unknown or unreadable mergeable state keeps the path below.
  if [ "$MERGED_EXCEPTION" = 0 ] && [ -n "$MPR" ] && [ -n "$MPRJ" ] \
    && [ "$(printf '%s\n' "$MPRJ" | jq -r '.state // empty' 2>/dev/null)" = open ] \
    && [ "$(printf '%s\n' "$MPRJ" | jq -r '.mergeable // empty' 2>/dev/null)" = conflict ]; then
    case "$MSTAGE" in
      ci-wait|pr-maintenance|merge-queue|merging)
        echo "skip $K: PR $MPR conflicts with the base branch, remediate.sh handles the conflict"
        [ "$DRY" = 1 ] || log "$K" recover "PR $MPR conflicts with the base branch, remediate.sh handles the conflict"
        unlock_claim; continue;;
    esac
  fi
  # Only the merge stage rerun for an open pull request can be a base branch clash round, and only when
  # base_clash_proof proves the failed check came from a base-only update, the claim's review record
  # leaves the round clash-only (review_rounds_real, as bin/remediate.sh reads it), and the forge review
  # blockers bin/remediate.sh acts on (review_blockers_read) find no unresolved review thread and no
  # outstanding changes-requested review. Everything else is a real round; an unreadable blocker read
  # skips this claim for the sweep without changing it.
  ROUND_KIND=real
  PROOF_HEAD=""
  if [ "$MERGED_EXCEPTION" = 0 ]; then
    case "$MSTAGE" in
      ci-wait|pr-maintenance|merge-queue|merging)
        if [ -n "$MPR" ] && [ -n "$MPRJ" ] && [ "$(printf '%s\n' "$MPRJ" | jq -r '.state // empty' 2>/dev/null)" = open ] && base_clash_proof "$K" "$MPR"; then
          PROOF_HEAD=${BASE_CLASH_HEAD:-}
          CUR_HEAD=$(printf '%s\n' "$MPRJ" | jq -r '.headSha // empty' 2>/dev/null) || CUR_HEAD=""
          [ -n "$CUR_HEAD" ] || CUR_HEAD=$PROOF_HEAD
          if ! review_rounds_real "$F" "$MPR" "$CUR_HEAD"; then
            RB_RC=0
            review_blockers_read "$F" "$MPR" || RB_RC=$?
            if [ "$RB_RC" -ne 0 ]; then
              if [ "$RB_RC" = 2 ]; then RB_WHAT="the unresolved review threads"; else RB_WHAT="the changes-requested reviews"; fi
              echo "skip $K: could not read $RB_WHAT of PR $MPR"
              [ "$DRY" = 1 ] || log "$K" recover "could not read $RB_WHAT of PR $MPR, skipping"
              unlock_claim; continue
            fi
            if [ "$REVIEW_THREADS" -gt 0 ] || [ "$CR_UNHANDLED" = 1 ]; then
              ROUND_KIND=real
            else
              ROUND_KIND=clash
            fi
          fi
        fi;;
    esac
  fi
  # A merge rerun that continues a finished clash fix (an approved review, or a merge retry) uses the
  # same clash counter and limit while the required checks are readable and none is failing. A red or
  # unreadable check stays a real-problem round, and so does a claim without the recorded kind.
  if [ "$MERGED_EXCEPTION" = 0 ] && [ "$ROUND_KIND" = real ] && [ "$LAST_FIX_KIND" = clash ] \
    && [ -n "$MPR" ] && [ -n "$MPRJ" ] && [ "$(printf '%s\n' "$MPRJ" | jq -r '.state // empty' 2>/dev/null)" = open ]; then
    case "$MSTAGE" in
      ci-wait|pr-maintenance|merge-queue|merging)
        CONT_RC=0
        review_blockers_read "$F" "$MPR" || CONT_RC=$?
        if [ "$CONT_RC" -ne 0 ]; then
          if [ "$CONT_RC" = 2 ]; then CONT_WHAT="the unresolved review threads"; else CONT_WHAT="the changes-requested reviews"; fi
          echo "skip $K: could not read $CONT_WHAT of PR $MPR"
          [ "$DRY" = 1 ] || log "$K" recover "could not read $CONT_WHAT of PR $MPR, skipping"
          unlock_claim; continue
        fi
        if [ "$REVIEW_THREADS" -eq 0 ] && [ "$CR_UNHANDLED" = 0 ]; then
          CUR_HEAD=$(printf '%s\n' "$MPRJ" | jq -r '.headSha // empty' 2>/dev/null) || CUR_HEAD=""
          if ! review_rounds_real "$F" "$MPR" "$CUR_HEAD"; then
            CONT_RAW=$(retry cr_checks "$REPO_GH" "$MPR" 2>/dev/null); CONT_CHK_RC=$?
            if [ "$CONT_CHK_RC" -eq 0 ] && printf '%s' "$CONT_RAW" | jq -e 'type=="array"' >/dev/null 2>&1 \
              && CONT_LINES=$(printf '%s' "$CONT_RAW" | checks_by_name 2>/dev/null) \
              && ! printf '%s\n' "$CONT_LINES" | grep -q $'^fail\t'; then
              ROUND_KIND=clash
            fi
          fi
        fi;;
    esac
  fi
  # A finished extra review round that reached the review or merge queue continues its review or merge
  # step on the review counter and limit, never the real-problem attempts limit (F3), while the
  # required checks are readable and none is failing (a red or unreadable read is never a review round).
  if [ "$MERGED_EXCEPTION" = 0 ] && [ "$ROUND_KIND" = real ] && [ "$LAST_FIX_KIND" = review ]; then
    RV_PR=""
    RV_STAGE_OK=0
    case "$MSTAGE" in
      ci-wait|pr-maintenance|merge-queue|merging)
        if [ -n "$MPR" ] && [ -n "$MPRJ" ] && [ "$(printf '%s\n' "$MPRJ" | jq -r '.state // empty' 2>/dev/null)" = open ]; then
          RV_PR=$MPR; RV_STAGE_OK=1
        fi;;
      review)
        RV_PR=$(claim_pr_number "$F")
        [[ "$RV_PR" =~ ^[0-9]+$ ]] && RV_STAGE_OK=1;;
    esac
    if [ "$RV_STAGE_OK" = 1 ]; then
      RV_RAW=$(retry cr_checks "$REPO_GH" "$RV_PR" 2>/dev/null); RV_RC=$?
      if [ "$RV_RC" -eq 0 ] && printf '%s' "$RV_RAW" | jq -e 'type=="array"' >/dev/null 2>&1 \
        && RV_LINES=$(printf '%s' "$RV_RAW" | checks_by_name 2>/dev/null) \
        && ! printf '%s\n' "$RV_LINES" | grep -q $'^fail\t'; then
        ROUND_KIND=review
      fi
    fi
  fi
  # A proven red check head is counted as a clash round at most once: the same head still red on a later sweep
  # needs a fix round, so recover.sh neither counts again nor reruns merge.sh for it. That skip applies only when
  # this sweep proved the red check through base_clash_proof (PROOF_HEAD): a merge rerun that continues a finished
  # clash fix with checks not failing has no proof head and counts one clash round and restarts merge.sh.
  if [ "$ROUND_KIND" = clash ] && [ -n "$PROOF_HEAD" ]; then
    CUR_HEAD=$PROOF_HEAD
    COUNTED_HEAD=$(jq -r '.clashCountedHead // empty' "$F" 2>/dev/null) || COUNTED_HEAD=""
    if [ "$COUNTED_HEAD" = "$CUR_HEAD" ]; then
      echo "skip $K: PR $MPR head ${CUR_HEAD:0:7} is still red after a base branch clash round, this head needs a fix round with bin/run.sh $K fix"
      [ "$DRY" = 1 ] || log "$K" recover "PR $MPR head ${CUR_HEAD:0:7} is still red after a base branch clash round, this head needs a fix round with bin/run.sh $K fix"
      unlock_claim; continue
    fi
  fi
  # A draft in QA is an idempotent check relaunch, not a repair round, so its attempts budget is not spent or
  # capped; its own draft QA restart counter still stops a QA worker that dies on every start from looping and
  # asks the owner at limits.maxRemediationAttempts.
  if [ "$MERGED_EXCEPTION" = 0 ] && [ "$DRAFT_QA" = 1 ]; then
    DRAFT_QA_MAX=$(max_remediation_attempts)
    DRAFT_QA_USED=$(jq -r '.draftQaRestarts // 0' "$F" 2>/dev/null) || DRAFT_QA_USED=0
    case "$DRAFT_QA_USED" in ''|*[!0-9]*) DRAFT_QA_USED=0;; esac
    if [ "$DRAFT_QA_USED" -ge "$DRAFT_QA_MAX" ]; then
      if [ $DRY = 1 ]; then
        echo "WOULD release $K with needs-human: $DRAFT_QA_USED of $DRAFT_QA_MAX draft QA restarts used (limits.maxRemediationAttempts)"
        unlock_claim
      else
        reset_claim "$K" "no live worker after $DRAFT_QA_USED of $DRAFT_QA_MAX draft QA restarts used (limits.maxRemediationAttempts)" needs-human limits.maxRemediationAttempts
        unlock_claim
        echo "released $K (needs-human)"
      fi
      continue
    fi
  fi
  ROUND_BUDGET_OK=1
  # A draft in QA is an idempotent check relaunch, not a repair round, so its attempts budget is not spent or capped.
  if [ "$MERGED_EXCEPTION" = 0 ] && [ "$DRAFT_QA" != 1 ]; then
    if [ "$ROUND_KIND" = review ]; then
      # A finished extra review round always goes on to its review or merge step, also the last one of
      # the budget; continuation retries (lost review worker, merge rerun) have their own claim field
      # extraReviewRetries and stop at limits.maxRemediationAttempts, never charging extraReviewRounds
      # or releasing as if the extra review round budget were used up.
      ROUND_USED=$(jq -r '.extraReviewRetries // 0' "$F" 2>/dev/null) || ROUND_USED=0
      case "$ROUND_USED" in ''|*[!0-9]*) ROUND_USED=0;; esac
      ROUND_MAX=$(max_remediation_attempts)
      ROUND_LIMIT_KEY=limits.maxRemediationAttempts
      [ "$ROUND_USED" -lt "$ROUND_MAX" ] || ROUND_BUDGET_OK=0
    else
      round_budget_ok "$F" "$ROUND_KIND" || ROUND_BUDGET_OK=0
    fi
  fi
  # GitHub sometimes has not worked out yet whether an open pull request can be merged. Never release a
  # merge-stage claim at a round limit while its merge state is unknown: skip this sweep, changing nothing,
  # and log the skip on every sweep so a state that stays unknown is visible. Only the literal unknown value
  # qualifies; an empty or missing field keeps the existing release path.
  if [ "$MERGED_EXCEPTION" = 0 ] && [ "$ROUND_BUDGET_OK" != 1 ] && [ -n "$MPR" ] && [ -n "$MPRJ" ] \
    && [ "$(printf '%s\n' "$MPRJ" | jq -r '.state // empty' 2>/dev/null)" = open ] \
    && [ "$(printf '%s\n' "$MPRJ" | jq -r '.mergeable // empty' 2>/dev/null)" = unknown ]; then
    case "$MSTAGE" in
      ci-wait|pr-maintenance|merge-queue|merging)
        echo "skip $K: PR $MPR merge state is not known yet, not released at $ROUND_USED of $ROUND_MAX rounds ($ROUND_LIMIT_KEY); retry next sweep"
        [ "$DRY" = 1 ] || log "$K" recover "PR $MPR merge state is not known yet, not released at $ROUND_USED of $ROUND_MAX rounds ($ROUND_LIMIT_KEY); retry next sweep"
        unlock_claim; continue;;
    esac
  fi
  if [ "$MERGED_EXCEPTION" = 0 ] && [ "$ROUND_BUDGET_OK" != 1 ]; then
    if [ "$ROUND_KIND" = clash ]; then
      if [ $DRY = 1 ]; then
        echo "WOULD release $K with needs-human: $ROUND_USED of $ROUND_MAX base branch repair rounds used ($ROUND_LIMIT_KEY)"
        unlock_claim
      else
        reset_claim "$K" "no live worker after $ROUND_USED of $ROUND_MAX base branch repair rounds used ($ROUND_LIMIT_KEY)" needs-human "$ROUND_LIMIT_KEY"
        unlock_claim
        echo "released $K (needs-human)"
      fi
      continue
    fi
    if [ "$ROUND_KIND" = review ]; then
      if [ $DRY = 1 ]; then
        echo "WOULD release $K with needs-human: $ROUND_USED of $ROUND_MAX extra review round retries used ($ROUND_LIMIT_KEY)"
        unlock_claim
      else
        reset_claim "$K" "no live worker after $ROUND_USED of $ROUND_MAX extra review round retries used ($ROUND_LIMIT_KEY)" needs-human "$ROUND_LIMIT_KEY" review-retry
        unlock_claim
        echo "released $K (needs-human)"
      fi
      continue
    fi
    if [ $DRY = 1 ]; then echo "WOULD release $K with needs-human: $ROUND_USED of $ROUND_MAX repair rounds for real problems used ($ROUND_LIMIT_KEY)"; unlock_claim
    else reset_claim "$K" "no live worker after $ROUND_USED of $ROUND_MAX repair rounds for real problems used ($ROUND_LIMIT_KEY)" needs-human "$ROUND_LIMIT_KEY"; unlock_claim; echo "released $K (needs-human)"; fi; continue; fi
  case $MSTAGE in
   claimed|triage|architect|spec|dev|qa)
     NS=$(stage_of_role "$STAGE")
     claim_skip_list "$K" "$F"
     if grep -qx "$NS" <<< "$SF_SKIP_LIST"; then
       OLD=$NS; NS=$(next_stage "$OLD" "$K")
       if [ $DRY = 1 ]; then echo "WOULD advance $K past skipped stage $OLD to ${NS:-none}"; unlock_claim; continue; fi
       "$SF/bin/claimctl.sh" set-stage "$K" "$NS"
       log "$K" "$OLD" "skipped: $(skip_log_reason "$(skip_reason_for "$OLD")"), resuming at $NS"
     fi
     relaunch_worker "$K" "$NS" "$A";;
   review)
     if [ "$BOTWAIT" = 2 ]; then
       if [ $DRY = 1 ]; then echo "WOULD fall back $K: no bot reply in ${BOTAGE} minutes (limit $BOTTO, reason: ${BOT_WAIT_REASON:-no request time})"
       else
         "$SF/bin/claimctl.sh" set-field "$K" reviewRoute worker-fallback
         log "$K" review "bot review got no reply in ${BOTAGE} minutes (limit $BOTTO, reason: ${BOT_WAIT_REASON:-no request time}), falling back to the worker route"
       fi
     fi
     relaunch_worker "$K" "$STAGE" "$A";;
   ci-wait|pr-maintenance|merge-queue|merging|fix)
     # A start killed before it recorded its dispatch can leave a mark here too (bin/remediate.sh
     # starts fix workers for claims at these stages without moving the claim to fix first); the
     # main loop above already resolved it before the attempt cap, so only a none verdict (the
     # worker is gone with no trace, or there was no mark) ever reaches here.
     if [ "$SF_START_PROBE_MARK" = 1 ] && [ $DRY = 0 ]; then
       "$SF/bin/claimctl.sh" set-field "$K" startInProgress null
       clear_fix_start_update "$K"
     fi
     PRJ="$MPRJ"
     if [ -z "$PRJ" ]; then
       if [ $DRY = 1 ]; then echo "WOULD reset $K: stage $STAGE but no PR exists"; unlock_claim; else reset_claim "$K" "stage $STAGE but no pull request exists"; unlock_claim; echo "reset $K"; fi; continue; fi
     PR=$MPR; PS=$(echo "$PRJ" | jq -r .state); PT=$(echo "$PRJ" | jq -r '.title // empty')
     if [ "$PS" = "merged" ]; then
       if [ $DRY = 1 ]; then echo "WOULD finish $K: PR $PR already merged";
       else
         unlock_claim
         "$SF/bin/finish.sh" "$K" "$PR"; FRC=$?
         [ "$FRC" = 5 ] && echo "skip $K: finish busy (per-ticket claim lock held); retry next sweep"
       fi
     elif [ "$PS" = "open" ]; then
       if [ "$STAGE" = "fix" ]; then
         if [ $DRY = 1 ]; then echo "WOULD hand $K at stage fix to bin/remediate.sh (PR $PR)"; else
           log "$K" recover "stage fix, PR $PR handed to bin/remediate.sh (it decides the next step)"
           echo "skip $K: stage fix, PR $PR is owned by bin/remediate.sh (it decides the next step: restart the fix worker, wait on CI, continue the merge queue, start a review, or report a blocker it cannot fix)"
         fi
       elif [ -z "$PT" ]; then
         if [ $DRY = 1 ]; then echo "WOULD skip $K: could not read the title of PR $PR, not continuing the merge queue"; else
           echo "skip $K: could not read the title of PR $PR, not continuing the merge queue"
           log "$K" recover "could not read the title of PR $PR to continue the merge queue, skipping"
         fi
       elif [ $DRY = 1 ]; then echo "WOULD rerun merge queue for $K PR $PR"; else
         if [ "$ROUND_KIND" = review ]; then
           jq '.extraReviewRetries=((.extraReviewRetries//0)+1)' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
         else
           CUR_HEAD=$(printf '%s\n' "$PRJ" | jq -r '.headSha // empty' 2>/dev/null) || CUR_HEAD=""
           count_round "$F" "$ROUND_KIND" 0 "${PROOF_HEAD:-}" 1 "$CUR_HEAD"
         fi
         unlock_claim
         nohup "$SF/bin/merge.sh" "$K" "$PR" "$PT (#$PR)" > "$SF/logs/merge-$K.log" 2>&1 &
         log "$K" recover "merge queue restarted for PR $PR (log logs/merge-$K.log)"; echo "restarted merge for $K PR $PR"; fi
     elif [ $DRY = 1 ]; then echo "WOULD reset $K: PR $PR is $PS"; else reset_claim "$K" "PR $PR was closed without merging" needs-human; fi;;
   *) echo "unknown stage $STAGE for $K";;
  esac
  unlock_claim
done
[ "$READ_FAILED" = 0 ] || exit 2
