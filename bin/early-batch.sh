#!/bin/bash
# early-batch.sh: one short tick that tests ready reviewed changes together while they wait for owner approval.
# Sources the same files as bin/merge-batch.sh, takes this repository's merge-queue lock without waiting and never
# waits for CI runs. Always exits 0 on a skip or API error and logs one line on a real trial state change, so an
# idle minute never wakes a session. The tick never adds a label, comments, changes a claim or merges.
. "$(dirname "$0")/lib.sh"
. "$(dirname "$0")/diff-checks.sh" || exit 2
. "$(dirname "$0")/approval-diff.sh" || exit 2
. "$(dirname "$0")/merge-queue.sh" || exit 2
. "$(dirname "$0")/merge-verify.sh" || exit 2
. "$(dirname "$0")/early-batch-lib.sh" || exit 2

B="$SF/bin"; R="$REPO_GH"
LOCK_OWNER="early-batch-$$"
LOCK_HELD=0
SIGNALED=0
BUILD_BRANCH=""; TEST_BRANCH=""; BUILD_TIP=""
BUILD_CREATED=0; TEST_CREATED=0
RECORD_WRITTEN_SHA=""; TRIAL_BRANCH=""
CANCEL_LEFT=0

early_cleanup() {
  local rc=$?
  trap - EXIT INT TERM HUP
  if [ "$SIGNALED" = 1 ]; then
    if [ -n "$RECORD_WRITTEN_SHA" ]; then
      early_void "$RECORD_WRITTEN_SHA" "$TRIAL_BRANCH" "$R" >/dev/null 2>&1 || true
      rm -f "$(early_record_file)" 2>/dev/null || true
    fi
    if [ "$TEST_CREATED" = 1 ] && [ -n "$TEST_BRANCH" ]; then
      if [ -n "$BUILD_TIP" ]; then
        early_void "$BUILD_TIP" "$TEST_BRANCH" "$R" >/dev/null 2>&1 || true
      else
        cr_delete_branch "$R" "$TEST_BRANCH" >/dev/null 2>&1 || true
      fi
    fi
    if [ "$BUILD_CREATED" = 1 ] && [ -n "$BUILD_BRANCH" ]; then
      cr_delete_branch "$R" "$BUILD_BRANCH" >/dev/null 2>&1 || true
    fi
  fi
  rm -f "$GH_TRY_FILE" "$TMP/ghtry-$$.err" "$TMP/cmp-old-$$.diff" "$TMP/cmp-new-$$.diff" "$TMP/cmp-base-$$.txt" "$TMP/cmp-base-$$.diff" 2>/dev/null || true
  if [ "$LOCK_HELD" = 1 ]; then
    "$B/lock.sh" release merge-queue "$LOCK_OWNER" >/dev/null 2>&1 || true
    LOCK_HELD=0
  fi
  exit "$rc"
}
trap early_cleanup EXIT
trap 'SIGNALED=1; exit 130' INT
trap 'SIGNALED=1; exit 143' TERM
trap 'SIGNALED=1; exit 129' HUP

early_write_tick() { # EPOCH
  local dir tmp
  dir=$(early_dir)
  mkdir -p "$dir" 2>/dev/null || return 1
  tmp=$(mktemp "$dir/.tick.XXXXXX" 2>/dev/null) || return 1
  if printf '%s\n' "$1" > "$tmp" 2>/dev/null && mv -f "$tmp" "$(early_tick_file)" 2>/dev/null; then
    return 0
  fi
  rm -f "$tmp" 2>/dev/null || true
  return 1
}

early_cancel_files_exist() {
  local dir
  dir=$(early_cancel_dir)
  [ -d "$dir" ] && [ -n "$(find "$dir" -maxdepth 1 -type f -name '*.json' 2>/dev/null | head -n 1)" ]
}

early_live_queue_entry() { # returns 0 when a live or unreadable merge-queue entry exists in any repository
  local d f
  d="$SF/state/merge-queue"
  [ -e "$d" ] || return 1
  if [ ! -d "$d" ] || [ ! -r "$d" ] || [ ! -x "$d" ]; then return 0; fi
  for f in "$d"/*.json; do
    [ -e "$f" ] || continue
    if [ ! -r "$f" ] || ! jq -e 'type=="object"' "$f" >/dev/null 2>&1; then return 0; fi
    if _mq_live "$f"; then return 0; fi
  done
  return 1
}

# early_local_idle: local start conditions only. Returns 1 with EARLY_NOT_IDLE_REASON set when not idle.
# self_record_sha (optional) is the sha of this tick's own testing record, which is not an "other trial".
early_local_idle() { # [self_record_sha]
  local self_sha=${1:-} l name owner d f st files occ_state rec_sha
  EARLY_NOT_IDLE_REASON=""
  if early_live_queue_entry; then EARLY_NOT_IDLE_REASON="live merge queue entry"; return 1; fi
  for l in "$SF"/state/locks/merge-queue*; do
    [ -e "$l" ] || continue
    [ -d "$l" ] || { EARLY_NOT_IDLE_REASON="unreadable merge queue lock"; return 1; }
    name=${l##*/}
    if [ "$name" = "merge-queue-$PROJECT_SLUG" ]; then
      owner=$(jq -r '.owner // empty' "$l/owner.json" 2>/dev/null) || owner=""
      [ "$owner" = "$LOCK_OWNER" ] && continue
    fi
    if "$B/lock.sh" show-dir "$name" >/dev/null 2>&1; then
      EARLY_NOT_IDLE_REASON="held merge queue lock $name"
      return 1
    fi
  done
  if [ -e "$CLAIM_ROOT" ]; then
    [ -d "$CLAIM_ROOT" ] && [ -r "$CLAIM_ROOT" ] && [ -x "$CLAIM_ROOT" ] || { EARLY_NOT_IDLE_REASON="unreadable claims"; return 1; }
    files=$(find "$CLAIM_ROOT" -type f -name state.json 2>/dev/null) || { EARLY_NOT_IDLE_REASON="unreadable claims"; return 1; }
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      if [ ! -r "$f" ]; then EARLY_NOT_IDLE_REASON="unreadable claim $f"; return 1; fi
      st=$(jq -r 'if type=="object" and (.stage|type)=="string" then .stage else "__bad__" end' "$f" 2>/dev/null) || { EARLY_NOT_IDLE_REASON="unreadable claim $f"; return 1; }
      case "$st" in
        ci-wait|merge-queue|merging) EARLY_NOT_IDLE_REASON="claim in stage $st"; return 1;;
        __bad__) EARLY_NOT_IDLE_REASON="malformed claim $f"; return 1;;
      esac
    done <<< "$files"
  fi
  d=$(early_dir)
  if [ -e "$d" ]; then
    [ -d "$d" ] && [ -r "$d" ] && [ -x "$d" ] || { EARLY_NOT_IDLE_REASON="unreadable early-batch state"; return 1; }
    for f in "$d"/*.json; do
      [ -e "$f" ] || continue
      if ! early_record_valid "$f"; then EARLY_NOT_IDLE_REASON="unreadable trial record $f"; return 1; fi
      rec_sha=$(jq -r '.sha' "$f" 2>/dev/null) || { EARLY_NOT_IDLE_REASON="unreadable trial record $f"; return 1; }
      if [ -n "$self_sha" ] && [ "$f" = "$(early_record_file)" ] && [ "$rec_sha" = "$self_sha" ]; then continue; fi
      occ_state=$(jq -r '.state' "$f" 2>/dev/null) || { EARLY_NOT_IDLE_REASON="unreadable trial record $f"; return 1; }
      if [ "$occ_state" = testing ]; then EARLY_NOT_IDLE_REASON="another trial is testing"; return 1; fi
    done
  fi
  return 0
}

# early_active_runs_zero: every GitHub repository in the policy reports zero active workflow runs.
early_active_runs_zero() {
  local repos repo out rc
  repos=$(jq -r '.repositories // {} | to_entries[] | select((.value.forge // "github") == "github") | (.value.github // empty)' "$POL" 2>/dev/null) || return 1
  while IFS= read -r repo; do
    [ -n "$repo" ] || continue
    out=$(retry cr_active_runs "$repo" 2>/dev/null); rc=$?
    [ $rc -eq 0 ] || return 1
    [[ "$out" =~ ^[0-9]+$ ]] || return 1
    [ "$out" = 0 ] || return 1
  done <<< "$repos"
  return 0
}

# early_merge_pending: true when a claim of this repository is in stage merge-queue or merging. An approved merge is
# then on its way and early_take or early_yield settles the record, so a tick must leave it unchanged. An unreadable or
# malformed claim file also counts as pending so a failed read changes nothing.
early_merge_pending() {
  local f rec st
  for f in "$CLAIMS"/*/state.json "$CLAIM_ROOT"/*/state.json; do
    [ -e "$f" ] || continue
    [ -f "$f" ] && [ -r "$f" ] || return 0
    rec=$(cat "$f" 2>/dev/null) || return 0
    st=$(printf '%s' "$rec" | jq -r --arg repo "$R" '
      if type!="object" then error("malformed claim")
      elif .repo==$repo and (.stage=="merge-queue" or .stage=="merging") then "yes"
      else "no" end
    ' 2>/dev/null) || return 0
    [ "$st" = yes ] && return 0
  done
  return 1
}

# build_candidates: read local claims in awaiting-approval with this repo, a prNumber and reviewApproved true,
# ordered by awaitingSince then PR. Sets CAND_KEYS, CAND_PRS, CAND_N. Returns 1 on an unreadable or unparsable claim
# file so a failed read is never mistaken for a removed candidate.
CAND_KEYS=(); CAND_PRS=(); CAND_N=0
build_candidates() {
  local f key rec line since pr tmp sorted
  CAND_KEYS=(); CAND_PRS=(); CAND_N=0
  tmp=$(mktemp "$TMP/early-cand.XXXXXX" 2>/dev/null) || return 1
  for f in "$CLAIMS"/*/state.json "$CLAIM_ROOT"/*/state.json; do
    [ -e "$f" ] || continue
    if [ ! -f "$f" ] || [ ! -r "$f" ]; then rm -f "$tmp"; return 1; fi
    key=${f%/state.json}; key=${key##*/}
    if ! rec=$(cat "$f" 2>/dev/null); then rm -f "$tmp"; return 1; fi
    if ! line=$(printf '%s' "$rec" | jq -r --arg repo "$R" '
      if type!="object" then error("malformed claim")
      else select(.stage=="awaiting-approval" and .repo==$repo and .reviewApproved==true
        and (.prNumber|type)=="number" and .prNumber>=1 and .prNumber==(.prNumber|floor))
      | [((.awaitingSince // "9999-12-31T23:59:59Z")|tostring), (.prNumber|tostring), ((.awaitingHead // "")|tostring)] | @tsv
      end
    ' 2>/dev/null); then rm -f "$tmp"; return 1; fi
    [ -n "$line" ] || continue
    IFS=$'\t' read -r since pr _ <<< "$line"
    [ -n "$since" ] || since="9999-12-31T23:59:59Z"
    printf '%s\t%s\t%s\n' "$since" "$pr" "$key" >> "$tmp"
  done
  sorted=$(LC_ALL=C sort -t$'\t' -k1,1 -k2,2n "$tmp" 2>/dev/null) || { rm -f "$tmp"; return 1; }
  rm -f "$tmp"
  while IFS=$'\t' read -r since pr key; do
    [ -n "$key" ] || continue
    CAND_KEYS+=("$key"); CAND_PRS+=("$pr"); CAND_N=$((CAND_N + 1))
  done <<< "$sorted"
  return 0
}

entries_json() { # stdin KEY<TAB>PR<TAB>HEAD lines -> JSON array of {key,pr,head}
  jq -R -s 'split("\n") | map(select(length>0) | split("\t") | {key:.[0], pr:(.[1]|tonumber), head:.[2]})'
}

early_abort_unrecorded() {
  if [ "$TEST_CREATED" = 1 ] && [ -n "$TEST_BRANCH" ]; then
    if [ -n "$BUILD_TIP" ]; then
      early_void "$BUILD_TIP" "$TEST_BRANCH" "$R" >/dev/null 2>&1 || true
    else
      retry cr_delete_branch "$R" "$TEST_BRANCH" >/dev/null 2>&1 || true
    fi
    TEST_CREATED=0
  fi
  if [ "$BUILD_CREATED" = 1 ] && [ -n "$BUILD_BRANCH" ]; then
    retry cr_delete_branch "$R" "$BUILD_BRANCH" >/dev/null 2>&1 || true
    BUILD_CREATED=0
  fi
  TEST_BRANCH=""; BUILD_BRANCH=""
}

SWITCH_ON=0
early_batch_enabled && SWITCH_ON=1
MAX_SIZE=5
if [ "$SWITCH_ON" = 1 ]; then
  BATCH_JSON=$(batch_config 2>/dev/null) || BATCH_JSON=""
  BATCH_MAX_INFO=$(batch_max_size "$BATCH_JSON" 2>/dev/null) || BATCH_MAX_INFO="5 missing"
  MAX_SIZE=${BATCH_MAX_INFO%% *}
  if ! [[ "$MAX_SIZE" =~ ^[0-9]+$ ]] || [ "$MAX_SIZE" -lt 2 ]; then MAX_SIZE=5; fi
fi

# 1. Exit when the switch is off and no state exists. Process leftovers even when the switch is off.
if [ "$SWITCH_ON" != 1 ]; then
  STATE_EXISTS=0
  [ -f "$(early_record_file)" ] && STATE_EXISTS=1
  if [ -d "$(early_cancel_dir)" ]; then
    for cf in "$(early_cancel_dir)"/*.json; do
      [ -e "$cf" ] && STATE_EXISTS=1 && break
    done
  fi
  if [ "$STATE_EXISTS" = 0 ]; then
    rm -f "$(early_tick_file)" 2>/dev/null || true
    rmdir "$(early_cancel_dir)" 2>/dev/null || true
    rmdir "$(early_dir)" 2>/dev/null || true
    exit 0
  fi
fi

# 2. Throttle to one full poll per 5 minutes, except while a cancel file exists or leftovers are processed with the switch off.
if early_cancel_files_exist; then
  CANCEL_LEFT=1
elif [ "$SWITCH_ON" = 1 ]; then
  LAST_POLL=$(cat "$(early_tick_file)" 2>/dev/null) || LAST_POLL=""
  POLL_SEC=${FACTORY_EARLY_BATCH_POLL_SECONDS:-300}
  [[ "$POLL_SEC" =~ ^[0-9]+$ ]] || POLL_SEC=300
  NOW=$(now_epoch)
  if [[ "$LAST_POLL" =~ ^[0-9]+$ ]] && [ $(( NOW - LAST_POLL )) -lt "$POLL_SEC" ]; then
    exit 0
  fi
fi

# 3. Take this repository's merge-queue lock without waiting and release it on every exit.
"$B/lock.sh" acquire merge-queue "$LOCK_OWNER" 90 >/dev/null 2>&1 || exit 0
LOCK_HELD=1
early_write_tick "$(now_epoch)" || true

# 4. Cancel files: retry cancelling unfinished runs and deleting the branch, and remove a matching record.
cdir=$(early_cancel_dir)
if [ -d "$cdir" ]; then
  for cf in "$cdir"/*.json; do
    [ -e "$cf" ] || continue
    if [ ! -r "$cf" ]; then CANCEL_LEFT=1; continue; fi
    crec=$(cat "$cf" 2>/dev/null) || { CANCEL_LEFT=1; continue; }
    crepo=$(printf '%s' "$crec" | jq -r 'if (.repo|type)=="string" then .repo else empty end' 2>/dev/null) || crepo=""
    csha=$(printf '%s' "$crec" | jq -r 'if (.sha|type)=="string" then .sha else empty end' 2>/dev/null) || csha=""
    cbranch=$(printf '%s' "$crec" | jq -r 'if (.branch|type)=="string" then .branch else empty end' 2>/dev/null) || cbranch=""
    cat_iso=$(printf '%s' "$crec" | jq -r 'if (.at|type)=="string" then .at else empty end' 2>/dev/null) || cat_iso=""
    if [ -z "$crepo" ] || [ -z "$csha" ]; then
      NOW=$(now_epoch)
      cm=$(date -r "$cf" +%s 2>/dev/null) || cm=""
      if [[ "$cm" =~ ^[0-9]+$ ]] && [ $(( NOW - cm )) -ge 600 ]; then rm -f "$cf" 2>/dev/null || true; else CANCEL_LEFT=1; fi
      continue
    fi
    if [ "$crepo" != "$R" ]; then
      CANCEL_LEFT=1
      continue
    fi
    rf=$(early_record_file)
    if [ -f "$rf" ]; then
      rsha=$(jq -r 'if type=="object" and (.sha|type)=="string" then .sha else empty end' "$rf" 2>/dev/null) || rsha=""
      rstate=$(jq -r 'if type=="object" and (.state|type)=="string" then .state else empty end' "$rf" 2>/dev/null) || rstate=""
      if [ -n "$rsha" ] && [ "$rsha" = "$csha" ] && { [ "$rstate" = testing ] || [ "$rstate" = passed ]; }; then rm -f "$rf" 2>/dev/null || true; fi
    fi
    early_cancel_tick "$crepo" "$csha" "$cbranch"
    tick_rc=$?
    run_count=$EARLY_CANCEL_RUN_COUNT
    NOW=$(now_epoch)
    cm=$(date -r "$cf" +%s 2>/dev/null) || cm=""
    [[ "$cm" =~ ^[0-9]+$ ]] || cm=$NOW
    age_m=$(( NOW - cm ))
    age_at=-1
    at_epoch=$(iso_to_epoch "$cat_iso" 2>/dev/null) || at_epoch=""
    if [[ "$at_epoch" =~ ^[0-9]+$ ]]; then age_at=$(( NOW - at_epoch )); fi
    age=$age_m
    [ "$age_at" -gt "$age" ] && age=$age_at
    if [ "$tick_rc" -eq 0 ] && { { [[ "$run_count" =~ ^[0-9]+$ ]] && [ "$run_count" -ge 1 ]; } || [ "$age" -ge 600 ]; }; then
      rm -f "$cf" 2>/dev/null || true
      early_log_change "cancel marker for ${csha:0:12} finished"
    else
      CANCEL_LEFT=1
    fi
  done
fi

RECORD_PRESENT=0
rf=$(early_record_file)
if [ -f "$rf" ]; then
  if ! early_record_valid "$rf"; then
    mal=$(cat "$rf" 2>/dev/null) || mal=""
    _early_take_fail "$mal" "" "" "" "$rf" >/dev/null 2>&1 || true
    rm -f "$rf" 2>/dev/null || true
    early_log_change "removed malformed trial record"
  else
    rec=$(cat "$rf" 2>/dev/null) || rec=""
    repo=$(printf '%s' "$rec" | jq -r '.repo' 2>/dev/null) || repo=""
    base=$(printf '%s' "$rec" | jq -r '.base' 2>/dev/null) || base=""
    rbase_tip=$(printf '%s' "$rec" | jq -r '.baseTip' 2>/dev/null) || rbase_tip=""
    rstate=$(printf '%s' "$rec" | jq -r '.state' 2>/dev/null) || rstate=""
    rbranch=$(printf '%s' "$rec" | jq -r '.branch' 2>/dev/null) || rbranch=""
    rsha=$(printf '%s' "$rec" | jq -r '.sha' 2>/dev/null) || rsha=""
    rcapped=$(printf '%s' "$rec" | jq -r 'if (.capped|type)=="boolean" then (.capped|tostring) else empty end' 2>/dev/null) || rcapped=""
    if [ "$SWITCH_ON" != 1 ]; then
      early_void "$rsha" "$rbranch" "$repo" >/dev/null 2>&1 || true
      rm -f "$rf" 2>/dev/null || true
      early_log_change "voided trial ${rsha:0:12}: testWhileWaiting is off"
    elif early_merge_pending; then
      # An approved claim of this repository is already in the merge queue or merging. merge-batch verifies before
      # taking the lock and then runs early_take, and merge.sh runs early_yield, so leave the record untouched here.
      RECORD_PRESENT=1
    else
      # 5. Validate the existing record. A failed read changes nothing.
      KEEP_RECORD=0
      INVALID_REASON=""
      bt=$(retry cr_branch_tip "$R" "$BASE_BRANCH" 2>/dev/null) || bt=""
      if [[ ! "$bt" =~ ^[0-9a-f]+$ ]]; then
        KEEP_RECORD=1
      elif [ "$bt" != "$rbase_tip" ]; then
        INVALID_REASON="base branch $BASE_BRANCH moved"
      elif [ "$repo" != "$R" ] || [ "$base" != "$BASE_BRANCH" ]; then
        INVALID_REASON="repository or base branch changed"
      else
        CONS_KEYS=(); CONS_PRS=(); CONS_HEADS=()
        cons_tmp=$(mktemp "$TMP/early-cons.XXXXXX" 2>/dev/null) || cons_tmp=""
        [ -n "$cons_tmp" ] || { KEEP_RECORD=1; }
        if [ -n "$cons_tmp" ]; then
          printf '%s' "$rec" | jq -r '.considered[] | [.key, (.pr|tostring), .head] | @tsv' > "$cons_tmp" 2>/dev/null || KEEP_RECORD=1
        fi
        if [ "$KEEP_RECORD" = 0 ]; then
          read_fail=0
          while IFS=$'\t' read -r ck cpr chead; do
            [ -n "$ck" ] || continue
            CONS_KEYS+=("$ck"); CONS_PRS+=("$cpr"); CONS_HEADS+=("$chead")
            hout=$(retry cr_view "$R" "$cpr" headSha 2>/dev/null); hrc=$?
            if [ $hrc -ne 0 ] || ! printf '%s' "$hout" | jq -e 'type=="object" and (.headSha|type)=="string" and (.headSha|length)>0' >/dev/null 2>&1; then
              read_fail=1; break
            fi
            cur=$(printf '%s' "$hout" | jq -r '.headSha' 2>/dev/null) || cur=""
            if [ "$cur" != "$chead" ]; then
              INVALID_REASON="PR $cpr head moved"
              break
            fi
          done < "$cons_tmp"
          rm -f "$cons_tmp" 2>/dev/null || true
          if [ "$read_fail" = 1 ]; then
            KEEP_RECORD=1
            INVALID_REASON=""
          elif [ -z "$INVALID_REASON" ]; then
            if ! build_candidates; then
              KEEP_RECORD=1
            else
              if ! [[ "$MAX_SIZE" =~ ^[0-9]+$ ]] || [ "$MAX_SIZE" -lt 2 ]; then MAX_SIZE=5; fi
              CAP=$(( MAX_SIZE < 5 ? MAX_SIZE : 5 ))
              MEMBERS_N=$(printf '%s' "$rec" | jq '.members | length' 2>/dev/null) || MEMBERS_N=0
              [[ "$MEMBERS_N" =~ ^[0-9]+$ ]] || MEMBERS_N=0
              CONS_N=${#CONS_KEYS[@]}
              mismatch=0
              # A capped record examined only as many candidates as its considered list holds, so compare only that
              # leading prefix; later ready changes could not join a full group. Old records without the flag fall
              # back to the member count test.
              if [ "$rcapped" = true ] || { [ -z "$rcapped" ] && [ "$MEMBERS_N" -ge "$CAP" ]; }; then
                if [ "$CAND_N" -lt "$CONS_N" ]; then
                  mismatch=1
                else
                  for ((ci=0; ci<CONS_N; ci++)); do
                    [ "${CAND_KEYS[$ci]}" = "${CONS_KEYS[$ci]}" ] && [ "${CAND_PRS[$ci]}" = "${CONS_PRS[$ci]}" ] || { mismatch=1; break; }
                  done
                fi
              else
                if [ "$CAND_N" -ne "$CONS_N" ]; then
                  mismatch=1
                else
                  for ((ci=0; ci<CONS_N; ci++)); do
                    [ "${CAND_KEYS[$ci]}" = "${CONS_KEYS[$ci]}" ] && [ "${CAND_PRS[$ci]}" = "${CONS_PRS[$ci]}" ] || { mismatch=1; break; }
                  done
                fi
              fi
              [ "$mismatch" = 1 ] && INVALID_REASON="candidate list changed"
            fi
          fi
        fi
      fi
      if [ "$KEEP_RECORD" = 0 ] && [ -z "$INVALID_REASON" ] && [ "$rstate" = skipped ]; then
        skip_epoch=$(iso_to_epoch "$(printf '%s' "$rec" | jq -r '.startedAt' 2>/dev/null)" 2>/dev/null) || skip_epoch=""
        if [ -z "$skip_epoch" ] || [ $(( $(now_epoch) - skip_epoch )) -ge 1800 ]; then
          INVALID_REASON="skipped record expired"
        fi
      fi
      if [ "$KEEP_RECORD" = 0 ] && [ -n "$INVALID_REASON" ]; then
        early_void "$rsha" "$rbranch" "$repo" >/dev/null 2>&1 || true
        rm -f "$rf" 2>/dev/null || true
        if [ "$rstate" = skipped ]; then
          early_log_change "voided skipped trial: $INVALID_REASON"
        else
          early_log_change "voided trial ${rsha:0:12}: $INVALID_REASON"
        fi
      fi
      if [ "$KEEP_RECORD" = 1 ] || { [ -z "$INVALID_REASON" ] && [ -f "$rf" ]; }; then
        RECORD_PRESENT=1
        if [ "$KEEP_RECORD" = 0 ] && [ "$rstate" = testing ]; then
          # 6. Check a valid testing record.
          judged=$(early_judge_sha "$rsha" retry)
          jkind=${judged%%:*}
          jrest=""
          case "$judged" in *:*) jrest=${judged#*:};; esac
          start_epoch=$(iso_to_epoch "$(printf '%s' "$rec" | jq -r '.startedAt' 2>/dev/null)" 2>/dev/null) || start_epoch=""
          if [ -z "$start_epoch" ]; then
            # Unreadable start time: void the trial, then remove the record.
            early_void "$rsha" "$rbranch" "$repo" >/dev/null 2>&1 || true
            rm -f "$rf" 2>/dev/null || true
            early_log_change "removed trial record with unreadable start time for ${rsha:0:12}"
            RECORD_PRESENT=0
          elif [ "$jkind" = pending ] || [ "$jkind" = error ]; then
            limit_min=$(( $(ci_total_wait_minutes) + $(pre_merge_status_wait_minutes) ))
            age=$(( $(now_epoch) - start_epoch ))
            if [ "$age" -ge $(( limit_min * 60 )) ]; then
              updated=$(printf '%s' "$rec" | jq -c --arg st failed '.state=$st')
              if early_write_record "$updated"; then
                early_void "$rsha" "$rbranch" "$R" >/dev/null 2>&1 || true
                early_log_change "trial ${rsha:0:12} timed out after $limit_min minutes"
              fi
            fi
          elif [ "$jkind" = fail ]; then
            updated=$(printf '%s' "$rec" | jq -c --arg st failed '.state=$st')
            if early_write_record "$updated"; then
              early_void "$rsha" "$rbranch" "$R" >/dev/null 2>&1 || true
              early_log_change "trial ${rsha:0:12} failed: $jrest"
            fi
          elif [ "$jkind" = pass ]; then
            updated=$(printf '%s' "$rec" | jq -c --arg st passed '.state=$st')
            if early_write_record "$updated"; then
              early_log_change "trial ${rsha:0:12} passed"
            fi
          fi
        fi
      fi
    fi
  fi
fi

# 7. No record: start one only when every start condition holds.
if [ "$RECORD_PRESENT" = 0 ] && [ "$SWITCH_ON" = 1 ] && [ "$CANCEL_LEFT" = 0 ] && ! early_cancel_files_exist; then
  build_candidates || exit 0
  [ "$CAND_N" -ge 2 ] || exit 0
  early_local_idle || exit 0
  bs=$(retry cr_base_strict "$R" "$BASE_BRANCH" 2>/dev/null) || bs=unknown
  [ "$bs" = loose ] || exit 0
  early_active_runs_zero || exit 0
  BASE_TIP=$(retry cr_branch_tip "$R" "$BASE_BRANCH" 2>/dev/null) || BASE_TIP=""
  [[ "$BASE_TIP" =~ ^[0-9a-f]+$ ]] || exit 0

  CAP=$(( MAX_SIZE < 5 ? MAX_SIZE : 5 ))
  CONS_KEYS=(); CONS_PRS=(); CONS_HEADS=()
  MEM_KEYS=(); MEM_PRS=(); MEM_HEADS=()
  PASS_N=0
  for ((ci=0; ci<CAND_N; ci++)); do
    [ "$PASS_N" -ge "$CAP" ] && break
    ck=${CAND_KEYS[$ci]}; cpr=${CAND_PRS[$ci]}
    hout=$(retry cr_view "$R" "$cpr" headSha 2>/dev/null); hrc=$?
    if [ $hrc -ne 0 ] || ! printf '%s' "$hout" | jq -e 'type=="object" and (.headSha|type)=="string" and (.headSha|length)>0' >/dev/null 2>&1; then
      exit 0
    fi
    chead=$(printf '%s' "$hout" | jq -r '.headSha' 2>/dev/null) || chead=""
    [[ "$chead" =~ ^[0-9a-f]+$ ]] || exit 0
    CONS_KEYS+=("$ck"); CONS_PRS+=("$cpr"); CONS_HEADS+=("$chead")
    vout=$( (
      fail() { echo "$1"; exit 2; }
      api_error() { echo "$1"; exit 6; }
      start_mark_guard "$ck" early-batch || fail "start in progress for PR $cpr"
      verify_candidate "$ck" "$cpr" waiting
    ) 2>&1 ); vrc=$?
    if [ "$vrc" -eq 6 ]; then exit 0; fi
    vlast=$(printf '%s\n' "$vout" | tail -n 1 | tr -d '\r')
    if [ "$vrc" -eq 0 ] && [[ "$vlast" =~ ^[0-9a-f]+$ ]]; then
      MEM_KEYS+=("$ck"); MEM_PRS+=("$cpr"); MEM_HEADS+=("$vlast")
      PASS_N=$((PASS_N + 1))
    fi
  done

  # Helper to write a skipped record with the examined set.
  CAPPED=false
  [ "$PASS_N" -ge "$CAP" ] && CAPPED=true
  write_skipped_record() { # MESSAGE
    local cons_json mem_json srec
    cons_json=$(for ((ci=0; ci<${#CONS_KEYS[@]}; ci++)); do printf '%s\t%s\t%s\n' "${CONS_KEYS[$ci]}" "${CONS_PRS[$ci]}" "${CONS_HEADS[$ci]}"; done | entries_json)
    mem_json=$(for ((ci=0; ci<${#MEM_KEYS[@]}; ci++)); do printf '%s\t%s\t%s\n' "${MEM_KEYS[$ci]}" "${MEM_PRS[$ci]}" "${MEM_HEADS[$ci]}"; done | entries_json)
    srec=$(jq -cn --arg repo "$R" --arg base "$BASE_BRANCH" --arg baseTip "$BASE_TIP" \
      --arg branch "" --arg sha "" --arg startedAt "$(date -u +%FT%TZ)" \
      --argjson considered "$cons_json" --argjson members "$mem_json" \
      --argjson capped "$CAPPED" \
      '{repo:$repo,base:$base,baseTip:$baseTip,state:"skipped",branch:$branch,sha:$sha,startedAt:$startedAt,considered:$considered,members:$members,capped:$capped}')
    if early_write_record "$srec"; then
      early_log_change "skipped trial: $1"
    fi
  }

  if [ "$PASS_N" -lt 2 ]; then
    write_skipped_record "fewer than two candidates passed verification"
    exit 0
  fi

  EPOCH=$(now_epoch)
  BUILD_BRANCH="factory/batch-build/early-$PROJECT_SLUG-$EPOCH-$$"
  TEST_BRANCH="factory/batch/early-$PROJECT_SLUG-$EPOCH-$$"
  BUILD_CREATED=1
  if ! retry cr_create_branch "$R" "$BUILD_BRANCH" "$BASE_TIP" >/dev/null 2>&1; then
    early_abort_unrecorded
    exit 0
  fi
  MERGED_KEYS=(); MERGED_PRS=(); MERGED_HEADS=()
  for ((mi=0; mi<${#MEM_KEYS[@]}; mi++)); do
    if early_live_queue_entry; then
      early_abort_unrecorded
      exit 0
    fi
    mk=${MEM_KEYS[$mi]}; mpr=${MEM_PRS[$mi]}; mhead=${MEM_HEADS[$mi]}
    mout=$(retry cr_merge_into "$R" "$BUILD_BRANCH" "$mhead" "Early batch build: merge PR $mpr ($mk)" 2>/dev/null); mrc=$?
    if [ "$mrc" -ne 0 ]; then
      early_abort_unrecorded
      exit 0
    fi
    case "$mout" in
      merged|uptodate)
        MERGED_KEYS+=("$mk"); MERGED_PRS+=("$mpr"); MERGED_HEADS+=("$mhead")
        ;;
      conflict) ;;
      *) early_abort_unrecorded; exit 0;;
    esac
  done
  if [ "${#MERGED_KEYS[@]}" -lt 2 ]; then
    MEM_KEYS=("${MERGED_KEYS[@]}"); MEM_PRS=("${MERGED_PRS[@]}"); MEM_HEADS=("${MERGED_HEADS[@]}")
    early_abort_unrecorded
    write_skipped_record "fewer than two candidates remained after conflicts"
    exit 0
  fi
  BUILD_TIP=$(retry cr_branch_tip "$R" "$BUILD_BRANCH" 2>/dev/null) || BUILD_TIP=""
  if [[ ! "$BUILD_TIP" =~ ^[0-9a-f]+$ ]]; then
    early_abort_unrecorded
    exit 0
  fi
  TEST_CREATED=1
  if ! retry cr_create_branch "$R" "$TEST_BRANCH" "$BUILD_TIP" >/dev/null 2>&1; then
    early_abort_unrecorded
    exit 0
  fi
  cons_json=$(for ((ci=0; ci<${#CONS_KEYS[@]}; ci++)); do printf '%s\t%s\t%s\n' "${CONS_KEYS[$ci]}" "${CONS_PRS[$ci]}" "${CONS_HEADS[$ci]}"; done | entries_json)
  mem_json=$(for ((ci=0; ci<${#MERGED_KEYS[@]}; ci++)); do printf '%s\t%s\t%s\n' "${MERGED_KEYS[$ci]}" "${MERGED_PRS[$ci]}" "${MERGED_HEADS[$ci]}"; done | entries_json)
  nrec=$(jq -cn --arg repo "$R" --arg base "$BASE_BRANCH" --arg baseTip "$BASE_TIP" \
    --arg branch "$TEST_BRANCH" --arg sha "$BUILD_TIP" --arg startedAt "$(date -u +%FT%TZ)" \
    --argjson considered "$cons_json" --argjson members "$mem_json" \
    --argjson capped "$CAPPED" \
    '{repo:$repo,base:$base,baseTip:$baseTip,state:"testing",branch:$branch,sha:$sha,startedAt:$startedAt,considered:$considered,members:$members,capped:$capped}')
  if ! early_write_record "$nrec"; then
    early_abort_unrecorded
    exit 0
  fi
  RECORD_WRITTEN_SHA=$BUILD_TIP
  TRIAL_BRANCH=$TEST_BRANCH
  if retry cr_delete_branch "$R" "$BUILD_BRANCH" >/dev/null 2>&1; then
    BUILD_CREATED=0
  fi
  if ! early_local_idle "$BUILD_TIP"; then
    early_void "$BUILD_TIP" "$TEST_BRANCH" "$R" >/dev/null 2>&1 || true
    rm -f "$(early_record_file)" 2>/dev/null || true
    RECORD_WRITTEN_SHA=""; TEST_CREATED=0
    early_log_change "voided trial ${BUILD_TIP:0:12}: $EARLY_NOT_IDLE_REASON"
    exit 0
  fi
  RECORD_WRITTEN_SHA=""; TEST_CREATED=0; TEST_BRANCH=""
  early_log_change "started trial on ${BUILD_TIP:0:12} with ${#MERGED_KEYS[@]} pull requests"
fi
exit 0
