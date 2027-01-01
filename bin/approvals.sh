#!/bin/bash
# approvals.sh [--dry]   run by the intake sweep, the health sweep and the review_comment event.
# For every claim in stage awaiting-approval: if the PR was merged elsewhere, finish it; if it was closed, release with needs-human;
# if the owner approved (label merge-approved or a PR comment that is exactly /merge), collect it for the merge queue and then
# launch either one background bin/merge-batch.sh for the repository's approved set (when merge.batch is on for this repository
# and there are two or more candidates) or today's per pull request background merge.sh (which re-verifies every merge.requires
# condition on the latest head, updates the branch, re-tests, squash merges) and then finish.sh. A batch that exits 8 (not
# applicable: no enabled batch, GitLab, one candidate left, or the base branch still requires up to date branches) falls back
# to today's single path for every candidate in the set.
. "$(dirname "$0")/lib.sh"
DRY=0; [ "$1" = "--dry" ] && DRY=1
# The later DEV-197 scripts call ensure_watch_label too, so this is not the only caller forever.
if [ $DRY = 1 ]; then
  watch_enabled && echo "WOULD ensure the watch label $(watch_label) on $REPO_GH"
elif watch_enabled; then
  ensure_watch_label
fi
FOUND=0
LOCK_HELD=0
APP_N=0
APP_K=(); APP_PR=(); APP_SUBJ=(); APP_HOW=(); APP_LAUNCHED=()
BATCH_LAUNCHED=0
DRY_PRINTED=0
# True only when batching could apply to this repository at all: GitHub and a valid enabled batch switch. When it cannot,
# every approved claim is launched at once inside the loop exactly as before batching existed.
BATCH_POSSIBLE=0
if [ "$FORGE" = github ] && batch_enabled; then BATCH_POSSIBLE=1; fi
launch_collected() {
  local i
  [ "$DRY" = 1 ] && return 0
  i=0
  while [ $i -lt $APP_N ]; do
    if [ "${APP_LAUNCHED[$i]:-0}" != 1 ]; then
      APP_LAUNCHED[$i]=1
      launch_single_merge "${APP_K[$i]}" "${APP_PR[$i]}" "${APP_SUBJ[$i]}"
    fi
    i=$((i+1))
  done
  return 0
}
# dry_print_collected: in a dry run print one WOULD merge line per collected approved claim, at most once. Used after
# the loop for the final plan and by the EXIT trap so a later read failure still prints what was found before it.
dry_print_collected() {
  local i
  [ "$DRY" = 1 ] && [ "$DRY_PRINTED" = 0 ] || return 0
  [ "$APP_N" -gt 0 ] || return 0
  i=0
  while [ $i -lt $APP_N ]; do
    echo "WOULD merge ${APP_K[$i]} PR ${APP_PR[$i]}: approved via ${APP_HOW[$i]}"
    i=$((i+1))
  done
  DRY_PRINTED=1
  return 0
}
approvals_on_exit() {
  local rc=$?
  if [ "$DRY" = 1 ]; then dry_print_collected
  elif [ "$BATCH_LAUNCHED" = 0 ]; then launch_collected
  fi
  return "$rc"
}
# Every exit after a claim was collected, including an error exit or a signal, starts what was collected on the single
# path; when the batch was launched it owns those candidates, so nothing is launched twice. In a dry run the same exit
# prints what was collected before the failure instead of losing it.
trap approvals_on_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP
unlock_claim() { # release the per-ticket lock held for the current claim, once
  [ "$LOCK_HELD" = 1 ] || return 0
  "$SF/bin/claimctl.sh" unlock "$K"
  LOCK_HELD=0
}
for K in $("$SF/bin/claimctl.sh" active); do
  "$SF/bin/claimctl.sh" lock "$K"; rc=$?
  if [ $rc -ne 0 ]; then
    [ $rc -eq 1 ] && echo "skip $K: claim busy (lock held)"
    continue
  fi
  LOCK_HELD=1
  F="$(claim_dir "$K")/state.json"; [ "$(jq -r .stage "$F")" = "awaiting-approval" ] || { unlock_claim; continue; }
  FOUND=1; PR=$(jq -r '.prNumber // empty' "$F"); SUBJ=$(jq -r '.mergeSubject // empty' "$F"); SINCE=$(jq -r '.awaitingSince // "?"' "$F")
  [ -n "$PR" ] || { echo "$K: no prNumber on the claim"; unlock_claim; continue; }
  CR=$(jq -r '.repo // empty' "$F"); if [ -n "$CR" ] && [ "$CR" != "$REPO_GH" ]; then echo "skip $K: claim is for repo $CR, not $REPO_GH"; unlock_claim; continue; fi
  PS_JSON=$(retry cr_view "$REPO_GH" "$PR" state) || { unlock_claim; echo "approvals.sh: cannot read state for PR $PR" >&2; exit 2; }
  PS=$(printf '%s\n' "$PS_JSON" | jq -r '.state // empty') || { unlock_claim; echo "approvals.sh: cannot parse state for PR $PR" >&2; exit 2; }
  case "$PS" in
   merged|closed|open) ;;
   *) unlock_claim; echo "approvals.sh: cannot read state for PR $PR (empty or unknown state)" >&2; exit 2;;
  esac
  case "$PS" in
   merged) if [ $DRY = 1 ]; then echo "WOULD finish $K: PR $PR already merged"; unlock_claim; else
       unlock_claim; "$SF/bin/finish.sh" "$K" "$PR"; FRC=$?
       [ "$FRC" = 5 ] && echo "skip $K: finish busy (per-ticket claim lock held); retry next sweep"
     fi; continue;;
   closed) if [ $DRY = 1 ]; then echo "WOULD release $K: PR $PR closed"; unlock_claim; else
       # Same race as the merge-approved branch below (bin/remediate.sh starting a fix worker without
       # moving this claim off awaiting-approval first, or a manual bin/run.sh retry): probe before the
       # release call drops a live or unreadable mark blind.
       start_mark_guard "$K" approvals || { unlock_claim; continue; }
       REASON="PR $PR was closed without merging while waiting for approval"
       short_review_prune_scopes "$PR" >/dev/null 2>&1 || true
       retry orca linear label add "$K" --label needs-human >/dev/null 2>&1
       retry orca linear comment add "$K" --body "Factory: $REASON. The claim is released. Authored by AI" >/dev/null 2>&1
       retry orca linear status set "$K" --to "$RESET_STATE" >/dev/null 2>&1; "$SF/bin/claimctl.sh" release "$K" released "$REASON"; log "$K" approvals "PR $PR closed, released"; unlock_claim; fi; continue;;
  esac
  if [ $DRY = 1 ]; then
    "$SF/bin/clear-approval.sh" --dry "$K" "$PR"; CRC=$?
    if [ "$CRC" -ne 0 ]; then
      unlock_claim
      echo "approvals.sh: approval cleanup failed for $K PR $PR (exit $CRC)" >&2
      exit "$CRC"
    fi
  else "$SF/bin/clear-approval.sh" "$K" "$PR"; fi
  if ! allow_bot_merge; then
    echo "waiting for manual merge $K PR $PR since $SINCE"
    unlock_claim
    continue
  fi
  HOW=$("$SF/bin/approval.sh" "$K" "$PR"); ARC=$?
  if [ "$ARC" -eq 0 ]; then
    if [ $DRY = 1 ]; then
      if [ "$BATCH_POSSIBLE" = 0 ]; then
        echo "WOULD merge $K PR $PR: approved via $HOW"
      else
        APP_K[$APP_N]=$K; APP_PR[$APP_N]=$PR; APP_SUBJ[$APP_N]=$SUBJ; APP_HOW[$APP_N]=$HOW; APP_LAUNCHED[$APP_N]=0; APP_N=$((APP_N+1))
      fi
      unlock_claim; continue
    fi
    # bin/remediate.sh can start a fix worker for this claim without moving it off awaiting-approval first (its
    # blocker scan runs for any open pull request regardless of claim stage), and a manual or Factory Lead retry of
    # bin/run.sh can land on it too; the set-stage call below drops a startInProgress mark unconditionally, the same
    # release-without-a-probe gap bin/merge.sh and bin/review-stage.sh start already guard against, so probe it
    # first and leave the claim untouched while the mark is live or unreadable instead of dropping it blind.
    start_mark_guard "$K" approvals || { unlock_claim; continue; }
    echo "approved $K PR $PR via $HOW"; log "$K" approvals "approval signal ($HOW) on PR $PR, merging"
    "$SF/bin/claimctl.sh" set-stage "$K" merge-queue
    unlock_claim
    if [ "$BATCH_POSSIBLE" = 0 ]; then
      launch_single_merge "$K" "$PR" "$SUBJ"
    else
      APP_K[$APP_N]=$K; APP_PR[$APP_N]=$PR; APP_SUBJ[$APP_N]=$SUBJ; APP_HOW[$APP_N]=$HOW; APP_LAUNCHED[$APP_N]=0; APP_N=$((APP_N+1))
    fi
  elif [ "$ARC" -eq 1 ]; then
    echo "waiting $K PR $PR since $SINCE"; unlock_claim
  else
    unlock_claim
    echo "approvals.sh: approval check failed for $K PR $PR (exit $ARC)" >&2
    exit "$ARC"
  fi
done
[ $FOUND = 0 ] && echo "no claims awaiting approval"

# Decide between one batch and today's single path for the collected approved candidates of this repository.
BATCH_LAUNCH=0
if [ $APP_N -ge 2 ] && [ "$FORGE" = github ] && batch_enabled; then
  BATCH_LAUNCH=1
fi
if [ $DRY = 1 ]; then
  if [ $BATCH_LAUNCH = 1 ]; then
    ST=$(retry cr_base_strict "$REPO_GH" "$BASE_BRANCH" 2>/dev/null) || ST=unknown
    case "$ST" in
      loose) ;;
      strict) echo "batching off: $BASE_BRANCH still requires branches to be up to date"; BATCH_LAUNCH=0;;
      *) echo "batching off: $BASE_BRANCH could not be read"; BATCH_LAUNCH=0;;
    esac
  fi
  if [ "$BATCH_LAUNCH" = 1 ]; then
    NAMES=""
    i=0
    while [ $i -lt $APP_N ]; do
      NAMES="${NAMES:+$NAMES, }${APP_K[$i]} PR ${APP_PR[$i]}"
      i=$((i+1))
    done
    echo "WOULD batch merge $APP_N candidates via $SF/bin/merge-batch.sh: $NAMES"
    DRY_PRINTED=1
  else
    dry_print_collected
  fi
  exit 0
fi
if [ $APP_N -eq 0 ]; then
  exit 0
fi
if [ "$BATCH_LAUNCH" = 1 ]; then
  BATCH_LIST=$(mktemp "$TMP/batch-list.XXXXXX") || { echo "approvals.sh: cannot create the batch candidate list" >&2; exit 2; }
  BATCH_FALLBACK=$(mktemp "$TMP/batch-fallback.XXXXXX") || { rm -f "$BATCH_LIST"; echo "approvals.sh: cannot create the batch fallback script" >&2; exit 2; }
  : > "$BATCH_LIST"
  echo '#!/bin/bash' > "$BATCH_FALLBACK"
  NAMES=""
  i=0
  while [ $i -lt $APP_N ]; do
    k=${APP_K[$i]}; pr=${APP_PR[$i]}; subj=${APP_SUBJ[$i]}
    printf '%s\t%s\t%s\n' "$k" "$pr" "$subj" >> "$BATCH_LIST"
    cmd=$(single_merge_command "$k" "$pr" "$subj")
    printf 'nohup bash -c %q > %q 2>&1 &\n' "$cmd" "$SF/logs/approve-$k.log" >> "$BATCH_FALLBACK"
    NAMES="${NAMES:+$NAMES, }$k PR $pr"
    i=$((i+1))
  done
  chmod +x "$BATCH_FALLBACK"
  BATCH_LOG="$SF/logs/batch-$PROJECT_SLUG-$(date -u +%s)-$$.log"
  echo "batch merge started for $APP_N candidates: $NAMES (log logs/${BATCH_LOG##*/})"
  OFS_BATCH_LIST="$BATCH_LIST" OFS_BATCH_FALLBACK="$BATCH_FALLBACK" OFS_BATCH_BIN="$SF/bin/merge-batch.sh" \
    nohup bash -c '
      rc=0
      "$OFS_BATCH_BIN" < "$OFS_BATCH_LIST" || rc=$?
      if [ "$rc" = 8 ]; then bash "$OFS_BATCH_FALLBACK"; fi
      rm -f "$OFS_BATCH_LIST" "$OFS_BATCH_FALLBACK"
      exit "$rc"
    ' > "$BATCH_LOG" 2>&1 &
  BATCH_LAUNCHED=1
  exit 0
fi
launch_collected
exit 0
