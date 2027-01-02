#!/bin/bash
# claimctl.sh unblocked KEY | claim KEY | lock KEY | unlock KEY [OWNER] | set-stage KEY STAGE [DISPATCH_ID] | heartbeat KEY | set-field KEY NAME VALUE | set-json KEY NAME JSON | release KEY STAGE [FACTORY_RELEASE_REASON] | active [impl|idea|all] [--summary] | held [impl|idea|all] | show KEY | skip KEY
. "$(dirname "$0")/lib.sh"
. "$SF/bin/blockers.sh"
cmd=$1; K=$2
if [ "$cmd" != active ] && [ "$cmd" != held ] && ! [[ "$K" =~ ^[A-Za-z0-9]+-[0-9]+$ ]]; then echo "invalid issue key" >&2; exit 2; fi
# One line per live claim: <key> <kind> <held>, where kind is impl or idea and held is 1 when onHold is true.
claim_rows() {
  local f d k row kd held
  for f in "$CLAIMS"/*/state.json "$CLAIM_ROOT"/*/state.json; do
    [ -f "$f" ] || continue
    d=${f%/*}; k=${d##*/}
    [ "$d" = "$(claim_dir "$k")" ] || continue
    row=$(jq -r 'select((.stage // "") != "done" and (.stage // "") != "released" and (.stage // "") != "")
      | [(if .kind == "idea" then "idea" else "impl" end), (if .onHold == true then "1" else "0" end)] | @tsv' "$d/state.json" 2>/dev/null) || continue
    [ -n "$row" ] || continue
    IFS=$'\t' read -r kd held <<< "$row"
    printf '%s %s %s\n' "$k" "$kd" "$held"
  done
}
kind_matches() { # KIND FILTER
  case "$2" in
    all) return 0;;
    idea) [ "$1" = idea ];;
    *) [ "$1" != idea ];;
  esac
}
clear_journaled_ticket_label_removal() { # DIR [BACKUP_DIR]: drop a stale journaled ticket label removal left by an earlier claim
  local pd="$1/pending-updates" backup=${2:-} f sf tmp out
  [ -d "$pd" ] || return 0
  local -a files
  if [ -n "$backup" ]; then
    files=("$backup"/*.json)
  else
    files=("$pd"/*.json)
  fi
  for sf in "${files[@]}"; do
    [ -f "$sf" ] || continue
    if [ -n "$backup" ]; then f="$pd/${sf##*/}"; else f=$sf; fi
    [ -f "$f" ] || continue
    tmp="$f.tmp.$$"
    out=$(jq -c '
      (if (.set | type) == "object" then .set |= del(.factoryLabelRemovalTicketPending) else . end)
      | if (.set | type) == "object" and (.set | length) == 0 then del(.set) else . end
      | select(length > 0)
    ' "$f" 2>/dev/null) || { rm -f "$tmp"; return 1; }
    if [ -z "$out" ]; then
      rm -f "$f" || return 1
    elif printf '%s\n' "$out" > "$tmp" && mv "$tmp" "$f"; then
      :
    else
      rm -f "$tmp"
      return 1
    fi
  done
  return 0
}
restore_journal_backup() { # BACKUP_DIR TARGET_DIR: put the backed-up journal files back without dropping files another process journaled meanwhile
  local backup=$1 target=$2 f
  mkdir -p "$target" || return 1
  for f in "$backup"/*; do
    [ -e "$f" ] || continue
    mv -f "$f" "$target/${f##*/}" || return 1
  done
  rm -rf "$backup"
}

claim_pause_refusal() { # 0 allowed, 1 refused (message printed)
  local info rc owner exp reason
  [ -x "$SF/bin/intake-pause.sh" ] || return 0
  info=$("$SF/bin/intake-pause.sh" show 2>/dev/null); rc=$?
  case "$rc" in
    0)
      owner=${info%% *}; exp=${info##* }; reason=${info#* }; reason=${reason% *}
      echo "claim $K refused: intake is paused by $owner until $exp ($reason)" >&2
      return 1;;
    1) return 0;;
    *)
      echo "claim $K refused: cannot read intake pause state" >&2
      return 1;;
  esac
}
case $cmd in
 unblocked) check_blockers "$K";;
 claim)
  if [ -x "$SF/bin/lock.sh" ] && "$SF/bin/lock.sh" show install >/dev/null 2>&1; then
    echo "claim $K refused: install-fix is running (lock install is held)" >&2
    exit 1
  fi
  claim_pause_refusal || exit 1
  check_blockers "$K" || exit $?
  claim_pause_refusal || exit 1
  D=$(claim_dir "$K")
  N=$(date -u +%FT%TZ)
  if mkdir_lock "$D"; then
    jq -n --arg k "$K" --arg r "$REPO_GH" --arg n "$N" \
      '{issue:$k,repo:$r,owner:"factory-lead",startedAt:$n,attempts:0,clashRounds:0,extraReviewRounds:0,extraReviewRetries:0,stage:"claimed",stageStartedAt:$n}' > "$D/state.json"
  else
    # One per-ticket lock serialises re-claims and every path that acts on a claim
    # (lock/unlock below). Leaf state writes run only under it.
    LOCK="claim-$PROJECT_SLUG-$K"
    "$(dirname "$0")/lock.sh" acquire "$LOCK" "claimctl-$$" || exit 1
    if ! claim_pause_refusal; then
      "$(dirname "$0")/lock.sh" release "$LOCK"
      exit 1
    fi
    F="$D/state.json"
    RC=1
    if [ ! -f "$F" ]; then
      echo "claim $K: no state.json in $D" >&2
    elif ! S=$(jq -r .stage "$F" 2>/dev/null); then
      echo "claim $K: $F is not valid JSON" >&2
    else
      case "$S" in
        released|done)
          RESET=0
          owner_ask_signal "$F" && RESET=1
          if [ "$RESET" = 1 ] && ! fold_pending_updates "$D/pending-updates" "$F"; then
            echo "claim $K: failed to reconcile pending updates in $D" >&2
          else
            # A re-claim keeps any pending pull request factory label removal so the stale needs-human label on a
            # reused pull request branch is still removed by the next remediation sweep; only the stale ticket
            # removal is dropped. Clear it before writing the claim, and restore the journal if either the clear or
            # the claim write fails, so a failed claim leaves the earlier released claim's data and stage untouched.
            JOURNAL_BACKUP=""
            JOURNAL_OK=1
            if [ "$RESET" = 0 ] && [ -d "$D/pending-updates" ]; then
              JOURNAL_BACKUP="$D/.pending-updates.bak.$$"
              if ! cp -R "$D/pending-updates" "$JOURNAL_BACKUP"; then
                rm -rf "$JOURNAL_BACKUP"
                echo "claim $K: failed to clear journaled factory ticket label removal in $D/pending-updates" >&2
                JOURNAL_OK=0
              elif ! clear_journaled_ticket_label_removal "$D" "$JOURNAL_BACKUP"; then
                restore_journal_backup "$JOURNAL_BACKUP" "$D/pending-updates" || true
                echo "claim $K: failed to clear journaled factory ticket label removal in $D/pending-updates" >&2
                JOURNAL_OK=0
              fi
            fi
            if [ "$JOURNAL_OK" != 1 ]; then
              :
            elif jq --arg n "$N" --argjson reset "$RESET" \
              '(((.staleDispatchIds // []) + (if (.staleDispatchId? // "") != "" then [.staleDispatchId] else [] end)
                 + (if ((.dispatchId? // "") != "") and ((.stoppedDispatchId? // "") != .dispatchId) then [.dispatchId] else [] end)) | unique) as $stale
               | (if ($stale | length) > 0 then .staleDispatchIds = $stale else del(.staleDispatchIds) end)
               | del(.staleDispatchId, .dispatchStage)
               | .kind="impl" | .stage="claimed" | .stageStartedAt=$n | .updatedAt=$n
               | del(.heartbeatAt, .dispatchId, .releasedAt, .onHold, .overlapPr, .overlapIssue, .blockerIssue, .waitingForPr, .waitingForIssue, .stoppedDispatchId, .workerStoppedAt, .ciWaitStartedAt, .ciWaitHead, .workerProbeFails, .skipped, .skipReasons, .factoryReleaseReason, .factoryLabelRemovalTicketPending, .ownerAskedAt, .ownerAskBlocker, .ownerAskLabelPending, .ownerAskCommentPending, .ownerAskLimitKey, .ownerAskKind, .startInProgress, .fixStartPending, .lastFixRoundKind, .lastFixRoundDispatch, .leadPending, .leadReadyAt, .leadTakenAt, .leadTakenFor, .planSize, .planSentBack, .shortPlan, .planKind)
               | (if $reset==1 then .attempts=0 | .clashRounds=0 | .draftQaRestarts=0 | .extraReviewRounds=0 | .extraReviewRetries=0 | del(.clashCountedHead, .fixRounds, .rootCause) else . end)' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"; then
              [ -z "$JOURNAL_BACKUP" ] || rm -rf "$JOURNAL_BACKUP"
              [ "$RESET" = 1 ] && rm -rf "$D/pending-updates"
              [ "$RESET" = 1 ] && rm -f "$D/root-cause.md"
              RC=0
            else
              rm -f "$F.tmp.$$"
              if [ -n "$JOURNAL_BACKUP" ]; then
                restore_journal_backup "$JOURNAL_BACKUP" "$D/pending-updates" || true
              fi
              echo "claim $K: failed to update $F" >&2
            fi
          fi;;
        *)
          echo "claim $K is active (stage=$S)" >&2;;
      esac
    fi
    "$(dirname "$0")/lock.sh" release "$LOCK"
    exit $RC
  fi;;
 lock)
  CLAIM_LOCK_OWNER="${CLAIM_LOCK_OWNER:-claimctl-$$}"
  "$(dirname "$0")/lock.sh" acquire "claim-$PROJECT_SLUG-$K" "$CLAIM_LOCK_OWNER" 90;;
 unlock)
  "$(dirname "$0")/lock.sh" release "claim-$PROJECT_SLUG-$K" "${3:-}";;
 set-stage)
  F="$(claim_dir "$K")/state.json"; [ -f "$F" ] || { echo "no claim $K" >&2; exit 1; }
  NEW_D="${4:-}"
  CUR_D=$(jq -r '.dispatchId // empty' "$F" 2>/dev/null)
  OLD_STAGE=$(jq -r '.stage // empty' "$F" 2>/dev/null)
  # A new dispatch takes over .dispatchId below, so a worker whose stage moved on is kept in
  # staleDispatchIds for the idle sweep when it is not stopped here (an unreported worker is
  # left alone, and a failed release or stop is retried later). Without a new dispatch the
  # current dispatchId stays put and dispatchStage keeps the stage that worker was started for,
  # so claimctl knows the claim has moved past that stage.
  if [ -n "$CUR_D" ] && [ "$CUR_D" != "$NEW_D" ]; then
    stop_stage_worker "$K" "stage moved to $3"
    if [ -n "$NEW_D" ] && [ "$(jq -r '.stoppedDispatchId // empty' "$F" 2>/dev/null)" != "$CUR_D" ]; then
      add_stale_dispatch "$K" "$CUR_D"
    fi
  fi
  CLAIM_STAGE=$3
  DISPATCH_STAGE=$3
  if [ "$3" = root-cause ]; then
    CLAIM_STAGE=fix
    DISPATCH_STAGE=root-cause
  fi
  jq --arg s "$CLAIM_STAGE" --arg ds "$DISPATCH_STAGE" --arg d "$NEW_D" --arg cur "$CUR_D" --arg old "$OLD_STAGE" --arg n "$(date -u +%FT%TZ)" --arg scriptstart "${FACTORY_SCRIPT_START:-}" \
    '.stage=$s | .stageStartedAt=$n | .updatedAt=$n | del(.heartbeatAt, .ciWaitStartedAt, .ciWaitHead, .workerProbeFails, .factoryReleaseReason, .startInProgress)
     | if $d != "" and $d != $cur then
         (del(.stoppedDispatchId, .workerStoppedAt) | .dispatchId=$d | .dispatchStage=$ds
          | if $scriptstart == "1" then .leadPending=$d | del(.leadReadyAt, .leadTakenAt, .leadTakenFor)
            else del(.leadPending, .leadReadyAt, .leadTakenAt, .leadTakenFor) end)
       elif $d != "" then
         (if $ds != $s then .dispatchStage=$ds else . end)
       elif $cur != "" then
         .dispatchStage = (if (.dispatchStage // "") != "" then .dispatchStage
                           elif $old != "" and $old != "done" and $old != "released" then $old
                           else "" end)
         | if .dispatchStage == "" then del(.dispatchStage) else . end
         | del(.leadPending, .leadReadyAt, .leadTakenAt, .leadTakenFor)
       else del(.dispatchStage) end' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F";;
 release)
  F="$(claim_dir "$K")/state.json"
  # FACTORY_RELEASE_REASON marks a release the factory itself caused while adding needs-human, so
  # bin/remediate.sh can distinguish it from an owner hold; a plain release clears any stale marker.
  stop_stage_worker "$K" "claim released ($3)"
  STOPPED_D=$(jq -r '.stoppedDispatchId // empty' "$F" 2>/dev/null)
  jq --arg s "$3" --arg r "${4:-}" --arg n "$(date -u +%FT%TZ)" --arg sd "$STOPPED_D" '
    .stage=$s | .updatedAt=$n | .releasedAt=$n
    | (if $r != "" then .factoryReleaseReason=$r else del(.factoryReleaseReason) end)
    | del(.onHold, .overlapPr, .overlapIssue, .blockerIssue, .waitingForPr, .waitingForIssue, .ciWaitStartedAt, .ciWaitHead, .workerProbeFails, .startInProgress, .fixStartPending, .leadPending, .leadReadyAt, .leadTakenAt, .leadTakenFor)
    | (if $sd!="" then .stoppedDispatchId=$sd else . end)' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F";;
 active|held) # active|held [impl|idea|all] [--summary]: default impl claims (these use the concurrency slots)
  filter=impl; summary=0
  for a in "${@:2}"; do
    case "$a" in --summary) summary=1;; *) filter=$a;; esac
  done
  if [ "$cmd" = active ] && [ "$summary" = 1 ]; then
    n_active=0; n_held=0
    while IFS=' ' read -r k kd h; do
      kind_matches "$kd" "$filter" || continue
      if [ "$h" = 1 ]; then n_held=$((n_held+1)); else n_active=$((n_active+1)); fi
    done < <(claim_rows)
    echo "$n_active active, $n_held held"
  else
    while IFS=' ' read -r k kd h; do
      kind_matches "$kd" "$filter" || continue
      if [ "$cmd" = held ] && [ "$h" != 1 ]; then continue; fi
      echo "$k"
    done < <(claim_rows)
  fi
  exit 0;;
 heartbeat)
  F="$(claim_dir "$K")/state.json"
  jq --arg n "$(date -u +%FT%TZ)" '.heartbeatAt=$n' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F";;
 set-field)
  F="$(claim_dir "$K")/state.json"
  # Clearing onHold resumes a parked claim: refresh its progress at the same time so the
  # watchdog and recover.sh do not treat the parked time as stale progress, and delete any recorded
  # wait fields so the resumed claim is not still reported as waiting on other work. Setting onHold
  # true starts a fresh hold: clear any stale overlapPr, overlapIssue, blockerIssue, waitingForPr
  # or waitingForIssue left from an earlier hold cycle first, so a genuine owner-decision hold is
  # never misread as an overlap, blocker or recorded wait by hold_kind. The caller sets its own
  # field right after.
  jq --arg k "$3" --arg v "$4" --arg n "$(date -u +%FT%TZ)" '
    ($v
      | if . == "null" then null
        elif . == "true" then true
        elif . == "false" then false
        elif test("^(0|-?[1-9][0-9]{0,14})$") then tonumber
        else . end) as $nv
    | (if $k == "reviewRoute" and .[$k] != $nv then .reviewRouteAt = $n else . end)
    | (if $k == "onHold" and $v == "false"
       then del(.waitingForPr, .waitingForIssue)
            | (if .[$k] == true
               then .stageStartedAt = $n | .updatedAt = $n | del(.heartbeatAt)
               else . end)
       elif $k == "onHold" and $v == "true"
       then del(.overlapPr, .overlapIssue, .blockerIssue, .waitingForPr, .waitingForIssue,
                .leadPending, .leadReadyAt, .leadTakenAt, .leadTakenFor)
       else . end)
    | (if $k == "startInProgress" and $v == "null" then del(.startInProgress)
       else .[$k] = $nv end)' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F";;
 set-json)
  F="$(claim_dir "$K")/state.json"
  N="${3:-}"; V="${4:-}"
  case "$N" in
    reviewApproved|botVerdict|botHead|stage)
      echo "claimctl.sh set-json refused: $N is a protected field" >&2; exit 2;;
  esac
  if [ -z "$N" ] || [ ! -f "$F" ]; then
    echo "claimctl.sh set-json: usage: set-json KEY NAME JSON, on an existing claim" >&2; exit 2
  fi
  if ! printf '%s' "$V" | jq -e 'type' >/dev/null 2>&1; then
    echo "claimctl.sh set-json refused: invalid JSON" >&2; exit 2
  fi
  if ! jq --arg k "$N" --argjson v "$V" --arg n "$(date -u +%FT%TZ)" \
    '.[$k]=$v | .updatedAt=$n' "$F" > "$F.tmp.$$" 2>/dev/null; then
    rm -f "$F.tmp.$$"
    echo "claimctl.sh set-json refused: cannot update $F" >&2; exit 2
  fi
  mv "$F.tmp.$$" "$F";;
 show) cat "$(claim_dir "$K")/state.json";;
 skip)
  F="$(claim_dir "$K")/state.json"; [ -f "$F" ] || { echo "no claim $K" >&2; exit 1; }
  resolve_skip_list "$K"
  SKIPPED="$SF_SKIP_LIST"
  S_JSON=$(printf '%s\n' "$SKIPPED" | jq -R 'select(length>0)' | jq -sc .)
  R_JSON=$(printf '%s' "$SF_SKIP_REASONS" | jq -R -s -c 'split("\n") | map(split(" ") | select(length==2) | {(.[0]): .[1]}) | add // {}')
  OLD=$(jq -c '.skipped' "$F")
  OLDR=$(jq -c '.skipReasons' "$F")
  if [ "$OLD" != "$S_JSON" ] || [ "$OLDR" != "$R_JSON" ]; then
    jq --argjson s "$S_JSON" --argjson r "$R_JSON" --arg n "$(date -u +%FT%TZ)" '.skipped=$s | .skipReasons=$r | .updatedAt=$n' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
    while IFS=' ' read -r name token; do
      [ -n "$name" ] || continue
      log "$K" "$name" "skipped: $(skip_log_reason "$token")"
    done <<< "$SF_SKIP_REASONS"
  fi;;
esac
