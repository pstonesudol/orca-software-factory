#!/bin/bash
# finish.sh ISSUE PR   after a verified merge: Linear Done + comment, claim done, worktree removed
# Exit 0 finished; exit 5 the per-ticket claim lock is busy (nothing was marked Done, retry next sweep); other nonzero = failure.
# A branch tip or workspace HEAD accepted only by content identity (an identical tree to the merged PR head, not
# ancestry) is removed only when, checked right before removal, no worker is running for the ticket and no change
# request is open on factory/<ISSUE>.
# A running or unreadable worker, or an open or unreadable change request list, keeps the worktree and both
# branches, logged with a clear reason and no needs-human flag.
# When the worktree still exists, a later bin/cleanup.sh sweep retries it under its own gates and then removes
# the workspace and the local branch, never the remote branch.
# When no worktree exists and only the branches were kept, no sweep retries them, and they stay with the
# logged reason until removed by hand.
. "$(dirname "$0")/lib.sh"
K=$1; PR=$2
"$SF/bin/claimctl.sh" lock "$K"; rc=$?
if [ $rc -ne 0 ]; then
  [ $rc -eq 1 ] || exit $rc
  echo "claim busy: $K"; exit 5
fi
trap '"$SF/bin/claimctl.sh" unlock "$K"' EXIT
S=$(retry cr_view "$REPO_GH" "$PR" state | jq -r .state); [ "$S" = "merged" ] || { echo "PR $PR is $S, not merged"; exit 1; }
short_review_prune_scopes "$PR" >/dev/null 2>&1 || true
for _ in 1 2 3 4; do orca linear status set "$K" --to Done 2>&1 | grep -q -E "Set $K to Done" && break; sleep 5; done
LINEAR_ISSUE=$(orca linear issue "$K" --json)
CUR=$(printf '%s' "$LINEAR_ISSUE" | jq -r .result.issue.state.name); [ "$CUR" = "Done" ] || { echo "Linear status is $CUR"; exit 1; }
ISSUE_TITLE=$(printf '%s' "$LINEAR_ISSUE" | jq -r 'if (.result.issue.title | type) == "string" then .result.issue.title else "" end' 2>/dev/null) || ISSUE_TITLE=""
retry orca linear comment add "$K" --body "Merged: $(change_request_url "$PR") (squash, CI green, reviewer approved). Authored by AI" >/dev/null
"$SF/bin/claimctl.sh" release "$K" "done"
if jq -e '.scoring.enabled==true' "$POL" >/dev/null 2>&1 \
   && jq -e --arg k "$REPOSITORY_KEY" '((.scoring.repositories // []) | index($k)!=null)' "$POL" >/dev/null 2>&1; then
  # Detach fully: setsid puts the scorer in its own session so a caller's SIGHUP or process-group kill does not take it down;
  # plain nohup is the fallback where setsid is unavailable. The launch runs in a subshell with job control enabled because
  # a background job of a shell without job control inherits SIGINT ignored, which would make the scorer's INT trap a silent
  # no-op. The wrapper stays alive to log failures, including SIGKILL (exit 137). score-pr.sh logs a structured score_failed
  # event for SIGTERM (143) and, with SIGINT deliverable, SIGINT (130), so only add a fallback line when the interrupted child
  # left no such event.
  # Each child's output is also captured in its own temp file for cause extraction and teed to the shared logs/score-pr.log,
  # so another overlapping scorer's output can never be mistaken for this run's failure reason.
  # On an unexpected exit the scorer's EXIT trap did not run, so release its lock here; safe because the child has exited.
  # A unique owner token identifies this run, so the release only removes the lock if owner.json still names this run.
  score_failed_count() { # PR
    local n
    [ -f "$SF/logs/factory.jsonl" ] || { echo 0; return 0; }
    n=$(jq -Rs --arg p "$1" '[split("\n")[] | (fromjson? // empty) | select(type=="object" and .event=="score_failed" and ((.pr // "")|tostring)==$p)] | length' "$SF/logs/factory.jsonl" 2>/dev/null) || n=0
    case "$n" in ''|*[!0-9]*) n=0;; esac
    echo "$n"
  }
  score_bg() {
    local rc=0 token runlog cause reason x before after
    token="score-pr-$$-$(date -u +%s)-${RANDOM:-0}"
    export SCORE_LOCK_TOKEN="$token"
    before=$(score_failed_count "$PR")
    runlog=$(mktemp "$SF/tmp/score-pr-$PR.XXXXXX" 2>/dev/null) || runlog=""
    if [ -n "$runlog" ]; then
      "$SF/bin/score-pr.sh" "$PR" 2>&1 | tee "$runlog" >> "$SF/logs/score-pr.log"
      rc=${PIPESTATUS[0]}
    else
      "$SF/bin/score-pr.sh" "$PR" || rc=$?
    fi
    case "$rc" in
      0) ;;
      130|143)
        after=$(score_failed_count "$PR")
        if [ "$after" -le "$before" ]; then
          reason="scorer interrupted with exit $rc for PR $PR"
          x=$(jq -nc --arg p "$PR" --arg r "$reason" '{event:"score_failed",pr:($p|tonumber? // $p),scorer:null,reason:$r}')
          log "$K" score "FAILED: $reason" "$x"
        fi
        "$SF/bin/lock.sh" release "score-$PROJECT_SLUG-$PR" "$token"
        ;;
      *)
        cause=""
        if [ -n "$runlog" ] && [ -f "$runlog" ]; then
          cause=$(awk 'NF{last=$0} END{print last}' "$runlog" | tr -d '\r' | cut -c1-300)
        fi
        reason="scorer exited $rc for PR $PR"
        [ -z "$cause" ] || reason="$reason: $cause"
        x=$(jq -nc --arg p "$PR" --arg r "$reason" '{event:"score_failed",pr:($p|tonumber? // $p),scorer:null,reason:$r}')
        log "$K" score "FAILED: $reason" "$x"
        "$SF/bin/lock.sh" release "score-$PROJECT_SLUG-$PR" "$token"
        ;;
    esac
    [ -z "$runlog" ] || rm -f "$runlog"
  }
  export -f score_bg score_failed_count log
  export SF PR K PROJECT_SLUG
  if command -v setsid >/dev/null 2>&1; then
    ( set -m; setsid nohup bash -c score_bg </dev/null >> "$SF/logs/score-pr.log" 2>&1 & )
  else
    ( set -m; nohup bash -c score_bg </dev/null >> "$SF/logs/score-pr.log" 2>&1 & )
  fi
  log "$K" finish "scorer started in background for PR $PR"
fi
# Cleanup after the merge. The ticket is already Done, so a failed step is logged and flagged needs-human, never fatal.
FAILED=""
post_finish_comment() { # BODY
  local found
  found=$(issue_comment_present "$K" "$1") || return 1
  [ "$found" != true ] || return 0
  orca linear comment add "$K" --body "$1" >/dev/null 2>&1
}
finish_fail() { # REASON
  log "$K" finish "REMOVAL FAILED: $1"
  FAILED="${FAILED:+$FAILED; }$1"
  if ! retry orca linear label add "$K" --label needs-human >/dev/null 2>&1; then
    log "$K" finish "WARNING: could not add needs-human label for $K"
  fi
  local body="Factory finish: $1. The merge is Done but cleanup needs a human. Authored by AI"
  if ! retry post_finish_comment "$body"; then
    log "$K" finish "WARNING: could not add needs-human comment for $K"
  fi
}
# The shared branch_is_merged helper in lib.sh proves a branch tip is contained in the merged PR head.
PR_HEAD=""
BRANCH_UNSAFE=0
BRANCH_EXISTS=0
if git -C "$CHECKOUT" show-ref --verify --quiet "refs/heads/factory/$K"; then
  BRANCH_EXISTS=1
  BRANCH_TIPS=("$(git -C "$CHECKOUT" rev-parse --verify "refs/heads/factory/$K")")
else
  BRANCH_TIPS=()
fi
HAS_ORIGIN=0
REMOTE_CHECK_OK=1
REMOTE_TIP=""
if git -C "$CHECKOUT" remote get-url origin >/dev/null 2>&1; then
  HAS_ORIGIN=1
  ROUT=$(git -C "$CHECKOUT" ls-remote --heads origin "refs/heads/factory/$K" 2>/dev/null); rls=$?
  if [ $rls -ne 0 ]; then
    REMOTE_CHECK_OK=0
  elif [ -n "$ROUT" ]; then
    REMOTE_TIP="${ROUT%%[[:space:]]*}"
    BRANCH_TIPS+=("$REMOTE_TIP")
  fi
fi
if [ "$BRANCH_EXISTS" = 1 ] || [ "${#BRANCH_TIPS[@]}" -gt 0 ] || [ "$REMOTE_CHECK_OK" = 0 ]; then
  if [ "$REMOTE_CHECK_OK" = 1 ]; then
    PR_HEAD=$(retry cr_view "$REPO_GH" "$PR" headSha 2>/dev/null | jq -r '.headSha // empty' 2>/dev/null)
    if [ -z "$PR_HEAD" ]; then
      PR_HEAD=$(jq -r '.awaitingHead // .reviewWaitHead // .botHead // empty' \
        "$SF/state/claims/$PROJECT_SLUG/$K/state.json" 2>/dev/null)
    fi
  fi
  UNSAFE_TIP=""
  CONTENT_IDENTITY=0
  if [ "$REMOTE_CHECK_OK" = 0 ]; then
    UNSAFE_TIP="remote branch factory/$K tip could not be read"
  else
    for tip in "${BRANCH_TIPS[@]}"; do
      if branch_is_merged "$tip" "$PR_HEAD"; then continue; fi
      if trees_identical "$tip" "$PR_HEAD"; then
        CONTENT_IDENTITY=1
        continue
      fi
      UNSAFE_TIP="$tip"; break
    done
  fi
  if [ -z "$UNSAFE_TIP" ] && [ "$CONTENT_IDENTITY" = 1 ]; then
    log "$K" finish "branch accepted by content identity: identical tree to merged PR #$PR"
  fi
  if [ -n "$UNSAFE_TIP" ]; then
    BRANCH_UNSAFE=1
    finish_fail "factory/$K has commits not in the merged PR"
    log "$K" finish "branch factory/$K kept ($UNSAFE_TIP)"
  fi
fi
W=$(worktree_of "$K")
WS_UNSAFE=""
WS_IDENTITY=0
if [ -n "$W" ] && [ "$BRANCH_UNSAFE" = 0 ]; then
  if [ -z "$PR_HEAD" ] && [ "$REMOTE_CHECK_OK" = 1 ]; then
    PR_HEAD=$(retry cr_view "$REPO_GH" "$PR" headSha 2>/dev/null | jq -r '.headSha // empty' 2>/dev/null)
    if [ -z "$PR_HEAD" ]; then
      PR_HEAD=$(jq -r '.awaitingHead // .reviewWaitHead // .botHead // empty' \
        "$SF/state/claims/$PROJECT_SLUG/$K/state.json" 2>/dev/null)
    fi
  fi
  WS_TIP=$(git -C "$W" rev-parse --verify HEAD 2>/dev/null) || WS_TIP=""
  if [ -z "$WS_TIP" ]; then
    WS_UNSAFE="unreadable"
  elif [ -z "$PR_HEAD" ]; then
    WS_UNSAFE="unverified"
  elif branch_is_merged "$WS_TIP" "$PR_HEAD"; then
    :
  elif trees_identical "$WS_TIP" "$PR_HEAD"; then
    WS_IDENTITY=1
    log "$K" finish "workspace HEAD accepted: identical tree to merged PR #$PR"
  else
    WS_UNSAFE="changed"
  fi
fi
if [ "$WS_UNSAFE" = unreadable ]; then
  finish_fail "worktree HEAD could not be read"
  log "$K" finish "worktree kept at $W because its HEAD could not be read"
elif [ "$WS_UNSAFE" = unverified ]; then
  finish_fail "workspace HEAD could not be checked against the merged PR"
  log "$K" finish "worktree kept at $W because the merged PR head could not be read"
elif [ "$WS_UNSAFE" = changed ]; then
  finish_fail "workspace HEAD has commits not in the merged PR"
  log "$K" finish "worktree kept at $W because workspace HEAD has commits not in the merged PR"
fi
# Acceptance by content identity (never by ancestry) is a weaker proof: nothing confirms those
# extra commits were actually reviewed and merged, only that they left no trace in the tree. So,
# right before the removal below, re-check for a running worker and an open change request one
# more time; a worker started or a change request opened after the ancestry/identity checks
# above is still caught here. This never gates a tip accepted by ancestry: branch_is_merged
# proves the merged PR itself already contains those commits, so today's live-worker behavior
# for an ancestry-accepted finish is unchanged.
IDENTITY_HOLD=""
if [ "$BRANCH_UNSAFE" = 0 ] && [ -z "$WS_UNSAFE" ] && { [ "$CONTENT_IDENTITY" = 1 ] || [ "$WS_IDENTITY" = 1 ]; }; then
  claim_worker_running "$K"; IDENTITY_WORKER=$?
  if [ "$IDENTITY_WORKER" -eq 2 ]; then
    IDENTITY_HOLD="worker status for $K could not be read"
    if [ "${SF_CLAIM_WORKER_CHAIN_UNREADABLE:-0}" = 1 ]; then
      IDENTITY_HOLD="$IDENTITY_HOLD (worker $SF_CLAIM_WORKER_CHAIN_DISPATCH chain could not be read)"
    fi
  elif [ "$IDENTITY_WORKER" -eq 0 ]; then
    IDENTITY_HOLD="a worker is still running for $K"
  else
    change_request_open "$K"; IDENTITY_CR=$?
    if [ "$IDENTITY_CR" -eq 2 ]; then
      IDENTITY_HOLD="change requests for factory/$K could not be read"
    elif [ "$IDENTITY_CR" -eq 0 ]; then
      IDENTITY_HOLD="an open change request on factory/$K"
    fi
  fi
fi
REMOVED="no worktree found"; KEEP=0
if [ -n "$W" ]; then
  if [ "$BRANCH_UNSAFE" = 1 ]; then
    log "$K" finish "worktree kept at $W because branch factory/$K has commits not in the merged PR"
    KEEP=1; REMOVED="worktree kept; branch kept"
  elif [ -n "$WS_UNSAFE" ]; then
    KEEP=1; REMOVED="worktree kept; branch kept"
  elif [ -n "$IDENTITY_HOLD" ]; then
    log "$K" finish "worktree kept at $W because $IDENTITY_HOLD"
    KEEP=1; REMOVED="worktree kept; branch kept"
  elif "$SF/bin/backup-worktree.sh" "$W" "$K"; then
    rm -f "$W/FACTORY_PLAN.md"
    orca worktree rm --worktree "path:$W" --force --json >/dev/null 2>&1; wrc=$?
    if [ $wrc -ne 0 ] || [ -d "$W" ]; then finish_fail "workspace removal failed for $W"; REMOVED="worktree removal failed"; else REMOVED="worktree removed"; fi
  else
    log "$K" finish "backup failed; worktree kept at $W"
    KEEP=1; REMOVED="backup failed; worktree kept"
    finish_fail "backup of $W failed, workspace and branch left in place"
  fi
elif [ "$BRANCH_UNSAFE" = 1 ]; then
  REMOVED="branch kept"
elif [ -n "$IDENTITY_HOLD" ]; then
  log "$K" finish "branch factory/$K kept because $IDENTITY_HOLD"
  REMOVED="branch kept"
fi
if [ "$KEEP" = 0 ] && [ "$BRANCH_UNSAFE" = 0 ] && [ -z "$IDENTITY_HOLD" ]; then
  if git -C "$CHECKOUT" show-ref --verify --quiet "refs/heads/factory/$K"; then
    if ! git -C "$CHECKOUT" branch -D "factory/$K" >/dev/null 2>&1 \
       && git -C "$CHECKOUT" show-ref --verify --quiet "refs/heads/factory/$K"; then
      finish_fail "local branch factory/$K deletion failed"
    fi
  fi
  RO=""; rrc=0
  # Delete only if the remote branch still points at the verified tip, so a commit pushed after the check is never dropped.
  [ "$HAS_ORIGIN" = 1 ] && [ -n "$REMOTE_TIP" ] && { RO=$(git -C "$CHECKOUT" push --force-with-lease="refs/heads/factory/$K:$REMOTE_TIP" origin ":refs/heads/factory/$K" 2>&1); rrc=$?; }
  if [ $rrc -ne 0 ] && ! echo "$RO" | grep -qiE "remote ref does not exist|unable to delete .*(does not exist|not found)"; then
    finish_fail "remote branch factory/$K deletion failed"
  fi
  [ -z "$FAILED" ] && REMOVED="$REMOVED; branch removed"
fi
# Record the shipped facts once on the merged line. One best-effort forge read, never retried and never delaying the
# finish: a failed or malformed read logs nulls, and if building the richer object itself fails, fall back to the
# original {event, pr} object so usage reports still see the merge.
FACTS=$(cr_view "$REPO_GH" "$PR" url,mergedAt,additions,deletions 2>/dev/null) || FACTS=""
FACTS_JSON=$(printf '%s' "${FACTS:-null}" | jq -c 'if type == "object" then . else {} end' 2>/dev/null) || FACTS_JSON='{}'
BASE_EVENT=$(jq -nc --arg p "$PR" '{event:"merged",pr:($p|tonumber? // $p)}')
MERGED_EVENT=""
if [ -n "$FACTS_JSON" ]; then
  MERGED_EVENT=$(printf '%s' "$FACTS_JSON" | jq -c --arg p "$PR" --arg title "$ISSUE_TITLE" --arg repo "$PROJECT_SLUG" '
    def TS: "^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$";
    def count: if (type == "number") and . == floor and . >= 0 then . else null end;
    def plain_https: if (type == "string") and test("^https://[^[:space:]]+$") then . else null end;
    def strip_frac: if type == "string" then sub("\\.[0-9]+(?=Z$)"; "") else "" end;
    (.url | plain_https) as $url
    | (.mergedAt | strip_frac) as $ma
    | (.additions | count) as $add
    | (.deletions | count) as $del
    | { event: "merged",
        pr: ($p | tonumber? // $p),
        title: ($title | if length > 0 then . else null end),
        repository: ($repo | if length > 0 then . else null end),
        url: $url,
        mergedAt: (if ($ma | test(TS)) then $ma else null end),
        additions: (if $add != null and $del != null then $add else null end),
        deletions: (if $add != null and $del != null then $del else null end) }
  ' 2>/dev/null) || MERGED_EVENT=""
fi
[ -n "$MERGED_EVENT" ] || MERGED_EVENT="$BASE_EVENT"
log "$K" finish "PR $PR merged; Linear Done; claim released; $REMOVED" "$MERGED_EVENT"
echo "$K done"
