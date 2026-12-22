#!/bin/bash
# run.sh ISSUE STAGE MODEL [extra-file]   start one stage worker in the issue's existing worktree and record dispatch and stage start time
# The per-ticket claim lock is held across worker-start on purpose: that is what makes two concurrent run.sh calls
# for one ticket start exactly one worker. This is safe because worker-start does not block until the worker exits:
# it returns exit 0 as soon as the worker is "ready" (the dispatch is observed) while the worker keeps running in
# the background. --timeout-ms 1800000 is only the maximum wait for that "ready" state, not the worker's task time,
# and the --for flag is a message-id link that does not change the return timing.
# Exit 0 worker started; exit 5 the per-ticket claim lock is busy (no worker was started, retry next sweep);
# exit 6 for stage fix or review when the claim's reviewRounds.stop is true (review round limit reached, no worker
# was started, owner question at tmp/<KEY>-review-rounds-question.md); other nonzero = failure.
. "$(dirname "$0")/lib.sh"
K=$1; S=$2; M=$3; X=$4
"$SF/bin/claimctl.sh" lock "$K"; rc=$?
if [ $rc -ne 0 ]; then
  [ $rc -eq 1 ] || exit $rc
  echo "claim busy: $K"; log "$K" "$S" "claim busy"; exit 5
fi
trap '"$SF/bin/claimctl.sh" unlock "$K"' EXIT
if { [ "$S" = fix ] || [ "$S" = review ]; } && jq -e '.reviewRounds.stop == true' "$(claim_dir "$K")/state.json" >/dev/null 2>&1; then
  # A stop is an owner decision: park the claim so watchdog and recover skip it until findings.sh resume.
  if ! jq -e '.onHold == true' "$(claim_dir "$K")/state.json" >/dev/null 2>&1; then
    "$SF/bin/claimctl.sh" set-field "$K" onHold true
  fi
  QF="$TMP/$K-review-rounds-question.md"
  echo "STOP: $K is at the review round limit, no $S worker started (question: $QF)"
  log "$K" "$S" "STOP: $K is at the review round limit, no $S worker started (question: $QF)"
  exit 6
fi
W=$(worktree_of "$K"); [ -n "$W" ] || { echo "no worktree for $K" >&2; exit 1; }
F=$("$SF/bin/stage.sh" "$K" "$S" "$X") || exit 1
# A new review worker is a fresh review of the current head even when that head was already
# reviewed (for example after a fix round that changed no code), so clear the posted-review
# marker the bot start route also clears. Restore it if the worker fails to start.
RP_CLEARED=0
if [ "$S" = review ]; then
  CS="$(claim_dir "$K")/state.json"
  if [ -f "$CS" ] && [ -n "$(jq -r '.reviewPostedHead // empty' "$CS" 2>/dev/null)" ]; then
    PRIOR_RP=$(jq -c '{reviewPostedHead, reviewPostedAt} | with_entries(select(.value != null))' "$CS")
    jq 'del(.reviewPostedHead, .reviewPostedAt)' "$CS" > "$CS.tmp.$$" && mv "$CS.tmp.$$" "$CS" && RP_CLEARED=1
    log "$K" review "new review worker started: cleared reviewPostedHead so the head is reviewed again"
  fi
fi
case $S in
  qa|fix)
    st=$("$SF/bin/docker-ok.sh" 2>/dev/null) || true
    case $st in
      hung|down|missing)
        printf '%s\n' "Docker is not usable on this machine right now (the daemon is missing, stopped or hung), so do not run any docker command: it can hang and burn the whole stage. Use the local shellcheck and actionlint binaries instead, and note the docker-based checks as not run in your report." >> "$F"
        log "$K" "$S" "docker not usable, spec says skip docker";;
      usable) ;;
      "")
        log "$K" "$S" "docker-ok probe failed or is missing, docker not checked";;
      *)
        log "$K" "$S" "docker-ok probe returned unexpected status: $st";;
    esac;;
esac
OUT=$(orca orchestration worker-start --worktree "path:$W" --agent opencode --model "$M" --spec-file "$F" --for exit --timeout-ms 1800000 --json 2>&1)
D=$(echo "$OUT" | jq -r '.result.dispatchId // empty' 2>/dev/null)
if [ -z "$D" ]; then
  echo "$OUT" | jq -r '.error.message // .' 2>/dev/null | head -3; log "$K" "$S" "worker start FAILED"
  if [ "$RP_CLEARED" = 1 ]; then
    jq --argjson p "$PRIOR_RP" '. + $p' "$CS" > "$CS.tmp.$$" && mv "$CS.tmp.$$" "$CS"
  fi
  exit 1
fi
"$SF/bin/claimctl.sh" set-stage "$K" "$S" "$D"
C=$(echo "$OUT" | jq -r '(.result.cost // .result.usage.cost // empty) | tostring' 2>/dev/null)
log_worker "$K" "$S" "$M" "$D" "$C"
echo "{\"k\":\"$K\",\"s\":\"$S\",\"d\":\"$D\"}"
