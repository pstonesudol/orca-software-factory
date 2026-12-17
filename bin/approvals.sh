#!/bin/bash
# approvals.sh [--dry]   run by the intake sweep, the health sweep and the review_comment event.
# For every claim in stage awaiting-approval: if the PR was merged elsewhere, finish it; if it was closed, release with needs-human;
# if the owner approved (label merge-approved or a PR comment that is exactly /merge), rerun merge.sh in the background
# (it re-verifies every merge.requires condition on the latest head, updates the branch, re-tests, squash merges) and then finish.sh.
. "$(dirname "$0")/lib.sh"
DRY=0; [ "$1" = "--dry" ] && DRY=1
FOUND=0
for K in $("$SF/bin/claimctl.sh" active); do
  F="$(claim_dir "$K")/state.json"; [ "$(jq -r .stage "$F")" = "awaiting-approval" ] || continue
  FOUND=1; PR=$(jq -r '.prNumber // empty' "$F"); SUBJ=$(jq -r '.mergeSubject // empty' "$F"); SINCE=$(jq -r '.awaitingSince // "?"' "$F")
  [ -n "$PR" ] || { echo "$K: no prNumber on the claim"; continue; }
  CR=$(jq -r '.repo // empty' "$F"); if [ -n "$CR" ] && [ "$CR" != "$REPO_GH" ]; then echo "skip $K: claim is for repo $CR, not $REPO_GH"; continue; fi
  PS=$(retry cr_view "$REPO_GH" "$PR" state | jq -r .state)
  case "$PS" in
   merged) if [ $DRY = 1 ]; then echo "WOULD finish $K: PR $PR already merged"; else "$SF/bin/finish.sh" "$K" "$PR"; fi; continue;;
   closed) if [ $DRY = 1 ]; then echo "WOULD release $K: PR $PR closed"; else
       retry orca linear label add "$K" --label needs-human >/dev/null 2>&1
       retry orca linear comment add "$K" --body "Factory: PR $PR was closed without merging while waiting for approval. The claim is released. Authored by AI" >/dev/null 2>&1
       retry orca linear status set "$K" --to "$RESET_STATE" >/dev/null 2>&1; "$SF/bin/claimctl.sh" release "$K" released; log "$K" approvals "PR $PR closed, released"; fi; continue;;
  esac
  if [ $DRY = 1 ]; then "$SF/bin/clear-approval.sh" --dry "$K" "$PR"; else "$SF/bin/clear-approval.sh" "$K" "$PR"; fi
  if ! jq -e '.merge.allowBotMerge==true' "$POL" >/dev/null; then
    echo "waiting for manual merge $K PR $PR since $SINCE"
    continue
  fi
  if HOW=$("$SF/bin/approval.sh" "$K" "$PR"); then
    if [ $DRY = 1 ]; then echo "WOULD merge $K PR $PR: approved via $HOW"; continue; fi
    echo "approved $K PR $PR via $HOW"; log "$K" approvals "approval signal ($HOW) on PR $PR, merging"
    "$SF/bin/claimctl.sh" set-stage "$K" merge-queue
    nohup bash -c "'$SF/bin/merge.sh' '$K' '$PR' '$SUBJ' && '$SF/bin/finish.sh' '$K' '$PR'" > "$SF/logs/approve-$K.log" 2>&1 &
  else echo "waiting $K PR $PR since $SINCE"; fi
done
[ $FOUND = 0 ] && echo "no claims awaiting approval"
exit 0
