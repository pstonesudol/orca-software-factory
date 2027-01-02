#!/bin/bash
# merge-queue.sh: advisory ordering for the merge queue, shared by bin/merge.sh and unit-tested directly.
# The per-repository merge-queue-<slug> lock is still the only thing that grants a merge: entries here only tell waiting
# processes in the same repository which waiter should try that lock next. Every function is side-effect free at source time.
#
# Rule 2: the front one is the holder of the merge-queue lock. Before a turn begins the next pull request is chosen by
# the order alone (forced entries, then groups 1, 2 and 3). Once a pull request holds the lock, nobody goes ahead of it
# until it releases the lock or the existing stale-lock takeover applies; waiters only try the lock when the order picks
# them, and the lock refuses them while a fresh holder has it.
# Selection is scoped to this repository by each entry's repo field compared with REPO_GH; an entry with no repo at
# all counts as a peer for every repository, and the turns log stays shared while only same-repository turns count.

# mq_lock_holder [SLUG]: read the holder of a merge-queue lock.
# With SLUG it reads that repository's lock directory state/locks/merge-queue-<SLUG>, falling back to the
# legacy shared state/locks/merge-queue directory only while the per-repository directory is absent, the
# same rule bin/lock.sh show uses. With no SLUG it reads the legacy shared directory.
# Prints one compact JSON object {"issue":"...","pr":N,"pid":N} and returns 0 when the owner parses.
# Returns 1 when there is no lock directory, when the lock is ownerless and older than the acquisition grace
# period, or when the owner is the cleanup owner cleanup-orphan-<PID>, which means nobody is merging. Returns 2
# when the state cannot be determined: unreadable lock directory, owner missing or unreadable inside the grace
# window, or an owner that matches neither merge-<KEY>-pr<PR>-<PID> nor cleanup-orphan-<PID>.
mq_lock_holder() {
  local slug=${1:-} legacy="$SF/state/locks/merge-queue" d f owner grace mtime now
  if [ -n "$slug" ]; then
    [[ "$slug" =~ ^[A-Za-z0-9_][A-Za-z0-9_.-]*$ ]] || return 2
    d="$SF/state/locks/merge-queue-$slug"
    if [ ! -d "$d" ] && [ -d "$legacy" ]; then d="$legacy"; fi
  else
    d="$legacy"
  fi
  if [ -e "$SF/state" ] && { [ ! -d "$SF/state" ] || [ ! -r "$SF/state" ] || [ ! -x "$SF/state" ]; }; then
    return 2
  fi
  if [ -e "$SF/state/locks" ] && { [ ! -d "$SF/state/locks" ] || [ ! -r "$SF/state/locks" ] || [ ! -x "$SF/state/locks" ]; }; then
    return 2
  fi
  [ -e "$d" ] || return 1
  if [ ! -d "$d" ] || [ ! -r "$d" ] || [ ! -x "$d" ]; then return 2; fi
  grace=${ACQUIRE_GRACE_SEC:-10}
  [[ "$grace" =~ ^[0-9]+$ ]] || grace=10
  f="$d/owner.json"
  if [ -f "$f" ] && [ -r "$f" ]; then
    owner=$(jq -r 'if type == "object" and has("owner") then
        (if (.owner | type) == "string" and length > 0 then .owner else "__invalid_owner__" end)
      else "" end' "$f" 2>/dev/null) || owner=""
    if [ -n "$owner" ]; then
      if [[ "$owner" =~ ^merge-([A-Za-z0-9]+-[0-9]+)-pr([0-9]+)-([0-9]+)$ ]]; then
        jq -cn --arg issue "${BASH_REMATCH[1]}" --arg pr "${BASH_REMATCH[2]}" --arg pid "${BASH_REMATCH[3]}" \
          '{issue:$issue, pr:($pr|tonumber), pid:($pid|tonumber)}'
        return 0
      fi
      if [[ "$owner" =~ ^cleanup-orphan-[0-9]+$ ]] || [[ "$owner" =~ ^early-batch-[0-9]+$ ]]; then
        return 1
      fi
      return 2
    fi
  fi
  mtime=$(date -r "$d" +%s 2>/dev/null) || return 2
  now=$(_mq_now)
  [[ "$now" =~ ^[0-9]+$ ]] || now=$(date -u +%s)
  if [ $(( now - mtime )) -lt "$grace" ]; then return 2; fi
  return 1
}

# _mq_process_alive PID KEY PR: 0 when PID is alive and its command line contains merge.sh KEY PR
# followed by a space or the end of the line, or when its command line is a running merge-batch.sh
# (the batch holds the merge queue lock and publishes entries for all its members under its own PID),
# 1 when the process is gone or another process owns the PID, and 2 when the process exists but its
# command line could not be read after one retry. Never prints the command line, because it carries
# the pull request title.
_mq_process_alive() {
  local pid=$1 key=$2 pr=$3 cmd
  [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 2
  [[ "$key" =~ ^[A-Za-z0-9]+-[0-9]+$ ]] || return 2
  [[ "$pr" =~ ^[0-9]+$ ]] || return 2
  kill -0 "$pid" 2>/dev/null || return 1
  cmd=$(ps -p "$pid" -o command= 2>/dev/null) || cmd=""
  if [ -z "$cmd" ]; then
    cmd=$(ps -p "$pid" -o command= 2>/dev/null) || cmd=""
    if [ -z "$cmd" ]; then return 2; fi
  fi
  case "$cmd" in
    *"merge.sh $key $pr "*|*"merge.sh $key $pr") return 0;;
    merge-batch.sh|merge-batch.sh" "*|*" merge-batch.sh"|*" merge-batch.sh "*|*"/merge-batch.sh"|*"/merge-batch.sh "*) return 0;;
    *) return 1;;
  esac
}

# mq_entry_alive ID: 0 when the entry's process is alive and its command line is merge.sh KEY PR
# or a running merge-batch.sh under the entry's own PID, 1 when the process is dead or the PID was
# reused by another command, 2 when liveness cannot be determined. updatedAt is deliberately not used.
mq_entry_alive() {
  local id=$1 f fields pid key pr
  f=$(_mq_entry_file "$id")
  [ -f "$f" ] && [ -r "$f" ] || return 2
  fields=$(jq -r '
    if type != "object" then error("bad") else
      [
        (if (.pid | type) == "number" and (.pid == (.pid | floor)) and (.pid > 0) then (.pid | tostring) else "" end),
        (if (.key | type) == "string" then .key else "" end),
        (if (.pr | type) == "number" and (.pr == (.pr | floor)) and (.pr >= 1) then (.pr | tostring) else "" end)
      ] | @tsv
    end
  ' "$f" 2>/dev/null) || return 2
  IFS=$'\t' read -r pid key pr <<< "$fields"
  [ -n "$pid" ] && [ -n "$key" ] && [ -n "$pr" ] || return 2
  _mq_process_alive "$pid" "$key" "$pr"
}

# mq_dir: print the queue state directory and create it unless FACTORY_READONLY=1.
mq_dir() {
  local d="$SF/state/merge-queue"
  [ "${FACTORY_READONLY:-0}" = 1 ] || mkdir -p "$d" 2>/dev/null
  printf '%s\n' "$d"
}

# mq_id KEY PR: the stable entry id (<slug>-<PR>) used as the JSON file name.
mq_id() {
  local key=$1 pr=$2 slug=${PROJECT_SLUG:-}
  [ -n "$slug" ] || slug=$(printf '%s' "$key" | tr '[:upper:]' '[:lower:]')
  printf '%s-%s\n' "$slug" "$pr"
}

# _mq_file KEY PR: the entry file path for this waiter.
_mq_file() {
  printf '%s/%s.json\n' "$(mq_dir)" "$(mq_id "$1" "$2")"
}

# _mq_entry_file ID: the entry file path for an entry id.
_mq_entry_file() {
  printf '%s/%s.json\n' "$(mq_dir)" "$1"
}

# _mq_write ID JSON: replace this waiter's entry atomically.
_mq_write() {
  local id=$1 json=$2 dir tmp
  dir=$(mq_dir)
  tmp=$(mktemp "$dir/.$id.XXXXXX") || return 1
  if printf '%s\n' "$json" > "$tmp" && mv -f "$tmp" "$dir/$id.json"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}

_mq_now() {
  if declare -F now_epoch >/dev/null 2>&1; then now_epoch; else date -u +%s; fi
}

_mq_iso_epoch() {
  local e
  if declare -F ts_to_epoch >/dev/null 2>&1; then
    e=$(ts_to_epoch "$1" 2>/dev/null) && { printf '%s\n' "$e"; return 0; }
  elif declare -F iso_to_epoch >/dev/null 2>&1; then
    e=$(iso_to_epoch "$1" 2>/dev/null) && { printf '%s\n' "$e"; return 0; }
  fi
  date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "$1" +%s 2>/dev/null || date -u -d "$1" +%s 2>/dev/null
}

_mq_iso_from_epoch() {
  local e=$1
  date -u -r "$e" +%FT%TZ 2>/dev/null || date -u -d "@$e" +%FT%TZ 2>/dev/null
}

# _mq_norm_time TIMESTAMP: print TIMESTAMP in one UTC format (YYYY-MM-DDTHH:MM:SSZ), or return 1 when unusable.
_mq_norm_time() {
  local t=$1 e
  [ -n "$t" ] || return 1
  e=$(_mq_iso_epoch "$t" 2>/dev/null) || return 1
  [[ "$e" =~ ^[0-9]+$ ]] || return 1
  _mq_iso_from_epoch "$e"
}

_mq_stale_minutes() {
  local m=${FACTORY_MERGE_QUEUE_ENTRY_STALE_MINUTES:-5}
  [[ "$m" =~ ^[1-9][0-9]*$ ]] || m=5
  printf '%s\n' "$m"
}

# _mq_wake_grace_seconds: seconds a waiter that wakes after a gap holds off pruning and lock attempts, default 60.
_mq_wake_grace_seconds() {
  local s=${FACTORY_MERGE_QUEUE_WAKE_GRACE_SECONDS:-60}
  [[ "$s" =~ ^[1-9][0-9]*$ ]] || s=60
  printf '%s\n' "$s"
}

# mq_wake_grace_seconds: public accessor for _mq_wake_grace_seconds, for callers outside this file such as
# bin/merge.sh, which must not read a private helper directly.
mq_wake_grace_seconds() { _mq_wake_grace_seconds; }

# _mq_max_wake_windows: maximum number of wake windows this waiter arms in a row, default 3. A non positive or non
# numeric value falls back to 3, the same shape as FACTORY_MERGE_QUEUE_WAKE_GRACE_SECONDS.
_mq_max_wake_windows() {
  local m=${FACTORY_MERGE_QUEUE_MAX_WAKE_WINDOWS:-3}
  [[ "$m" =~ ^[1-9][0-9]*$ ]] || m=3
  printf '%s\n' "$m"
}

# mq_max_wake_windows: public accessor for _mq_max_wake_windows.
mq_max_wake_windows() { _mq_max_wake_windows; }

# _mq_gap_seconds: gap threshold in seconds, half the stale limit (150 with the default 5 minutes).
# The worst case waiting round is the 20 second sleep plus a refresh that makes up to 20 forge calls (merge_state_pr
# 3 rounds of retry cr_view, so 12 calls; retry cr_checks 4; retry cr_view headSha 4) plus 85 seconds of retry pauses
# (55 + 15 + 15), which is about 105 seconds plus the time those calls take. No forge call has a hard timeout, so the
# round time is not bounded by this threshold: once the calls themselves average more than about 2 to 3 seconds the
# round passes 150 seconds, which is why mq_wake_check caps the number of windows armed in a row.
_mq_gap_seconds() {
  local s
  s=$(( $(_mq_stale_minutes) * 30 ))
  [ "$s" -ge 1 ] || s=1
  printf '%s\n' "$s"
}

# mq_gap_seconds: public accessor for _mq_gap_seconds, so bin/merge.sh can size the deadline extension without reading
# a private helper directly.
mq_gap_seconds() { _mq_gap_seconds; }

# _mq_wake_file: path of the shared one-line UTC wake marker. No .json suffix, so the entry loops ignore it.
_mq_wake_file() {
  printf '%s/wake\n' "$(mq_dir)"
}

# _mq_write_wake NOW: replace the shared wake marker with NOW in UTC, atomically, skipped when read only.
_mq_write_wake() {
  local now=$1 iso dir tmp
  [ "${FACTORY_READONLY:-0}" != 1 ] || return 1
  iso=$(_mq_iso_from_epoch "$now" 2>/dev/null) || iso=$(date -u +%FT%TZ)
  dir=$(mq_dir)
  tmp=$(mktemp "$dir/.wake.XXXXXX" 2>/dev/null) || return 1
  if printf '%s\n' "$iso" > "$tmp" 2>/dev/null && mv -f "$tmp" "$dir/wake" 2>/dev/null; then
    return 0
  fi
  rm -f "$tmp" 2>/dev/null
  return 1
}

# _mq_arm_grace NOW: start this process's grace window at NOW and write the shared wake marker once. Even when the
# marker cannot be written (read only or unwritable directory), the process-local window still holds.
_mq_arm_grace() {
  local now=$1 grace
  grace=$(_mq_wake_grace_seconds)
  _MQ_GRACE_UNTIL=$(( now + grace ))
  _mq_write_wake "$now" || true
  return 0
}

# _mq_repo_of FILE: print the entry's repo, or nothing when missing or unreadable.
_mq_repo_of() {
  local r
  r=$(jq -r '.repo // empty' "$1" 2>/dev/null) || r=""
  printf '%s\n' "$r"
}

# _mq_live FILE: true while the entry's updatedAt is younger than the stale limit and readable.
_mq_live() {
  local f=$1 upd epoch now stale
  [ -f "$f" ] || return 1
  upd=$(jq -r '.updatedAt // empty' "$f" 2>/dev/null) || return 1
  [ -n "$upd" ] || return 1
  epoch=$(_mq_iso_epoch "$upd") || return 1
  [[ "$epoch" =~ ^[0-9]+$ ]] || return 1
  stale=$(_mq_stale_minutes)
  now=$(_mq_now)
  [ $(( now - epoch )) -lt $(( stale * 60 )) ]
}

# Process-local memory for this waiter's own registration, so a pruned entry can be recreated with the readySince and
# seqAtWait it first registered with. Keyed by entry id and never written to disk.
_mq_mem_var() { # ID KIND
  local id=$1 kind=$2 safe
  safe=$(printf '%s' "$id" | tr -c 'a-zA-Z0-9_' '_')
  printf '_MQ_MEM_%s_%s\n' "$safe" "$kind"
}

_mq_mem_set() { # ID KIND VALUE
  local v
  v=$(_mq_mem_var "$1" "$2")
  printf -v "$v" '%s' "$3"
}

_mq_mem_get() { # ID KIND
  local v
  v=$(_mq_mem_var "$1" "$2")
  printf '%s' "${!v:-}"
}

# mq_wake_check KEY PR [RESET]: the only place that advances this process's last-seen time. It reads the clock,
# compares it with the last-seen time, stores the new time and, when the difference is at least the gap threshold
# (half the stale limit), records the wake in the shared marker and arms this process's grace window once, returning
# 0, as long as fewer than _mq_max_wake_windows windows have been armed in a row. Repeated gaps in every round are our
# own slow forge calls, so once the cap is reached it arms nothing, writes no marker, touches the count in no way and
# returns 1, letting the waiter prune and take a free lock again. Reaching the cap this way never resets it either:
# only a bin/merge.sh caller that passes RESET 1 (the default, used only at the one check made right before the wait
# loop's deadline test) may reset the count back to 0 on a gap free check, and only once the grace window has ended
# and no earlier RESET 0 check in the same round already absorbed a capped gap (CAPCONSUMED): such a check returns 1
# after consuming the gap, so the final RESET 1 then sees no gap and must not mistake that for a quiet round. A caller
# mid round that merely wants to know whether to hold off, including every check inside take_queue_lock and the two
# earlier checks in the wait loop, passes RESET 0 so that a gap free moment early in a round (before this round's own
# refresh, which may still turn out slow, has even run) cannot erase a cap reached on an earlier round and let a lock
# attempt be held off by the same pattern again. A gap always arms (or, once capped, leaves the count alone) regardless
# of RESET; only the no gap branch reads it, and RESET 1 clears CAPCONSUMED whether it saw the gap itself or not.
# Otherwise it writes no marker and returns 1. A time is never stored without being compared first, so a stall inside
# a round cannot be hidden.
# The first call after mq_register has no earlier time to compare. The entry file is advisory and may be missing or
# unwritable, so gap detection never reads it and its absence never counts as a gap by itself.
mq_wake_check() {
  local key=$1 pr=$2 reset=${3:-1} id last now gap windows max
  id=$(mq_id "$key" "$pr")
  now=$(_mq_now)
  last=$(_mq_mem_get "$id" LASTROUND)
  _mq_mem_set "$id" LASTROUND "$now"
  if ! [[ "$last" =~ ^[0-9]+$ ]]; then
    return 1
  fi
  gap=$(_mq_gap_seconds)
  if [ $(( now - last )) -lt "$gap" ]; then
    # While this process's own grace window is still active, a gap free check is part of the same wake round (or
    # the short sleep between rounds) and must not erase the count of windows armed in a row. Once the window has
    # ended, a gap free check resets the count only when this is the round's authoritative check (RESET 1) and no
    # earlier RESET 0 check in the same round already absorbed a capped gap, so a later real sleep still gets its
    # window without an earlier, mid round check undoing a reached cap first.
    if [[ "${_MQ_GRACE_UNTIL:-}" =~ ^[0-9]+$ ]] && [ "$now" -lt "$_MQ_GRACE_UNTIL" ]; then
      return 1
    fi
    if [ "$reset" = 1 ]; then
      if [ "$(_mq_mem_get "$id" CAPCONSUMED)" = 1 ]; then
        _mq_mem_set "$id" CAPCONSUMED 0
      else
        _mq_mem_set "$id" WINDOWS 0
      fi
    fi
    return 1
  fi
  windows=$(_mq_mem_get "$id" WINDOWS)
  [[ "$windows" =~ ^[0-9]+$ ]] || windows=0
  max=$(_mq_max_wake_windows)
  if [ "$windows" -ge "$max" ]; then
    if [ "$reset" = 1 ]; then
      _mq_mem_set "$id" CAPCONSUMED 0
    else
      _mq_mem_set "$id" CAPCONSUMED 1
    fi
    return 1
  fi
  _mq_mem_set "$id" CAPCONSUMED 0
  _mq_mem_set "$id" WINDOWS "$(( windows + 1 ))"
  _mq_arm_grace "$now"
  return 0
}

# mq_in_grace: true while the shared wake marker is a valid timestamp between 0 and the grace window old, or while this
# process's own grace window is still in the future. A missing, empty, unreadable, damaged or future-dated marker counts
# as no grace, leaving the normal path untouched.
mq_in_grace() {
  local now f raw epoch age grace
  now=$(_mq_now)
  if [[ "${_MQ_GRACE_UNTIL:-}" =~ ^[0-9]+$ ]] && [ "$now" -lt "$_MQ_GRACE_UNTIL" ]; then
    return 0
  fi
  f=$(_mq_wake_file)
  [ -f "$f" ] && [ -r "$f" ] || return 1
  raw=$(head -n 1 "$f" 2>/dev/null) || return 1
  [ -n "$raw" ] || return 1
  raw=$(_mq_norm_time "$raw" 2>/dev/null) || return 1
  epoch=$(_mq_iso_epoch "$raw" 2>/dev/null) || return 1
  [[ "$epoch" =~ ^[0-9]+$ ]] || return 1
  age=$(( now - epoch ))
  grace=$(_mq_wake_grace_seconds)
  [ "$age" -ge 0 ] && [ "$age" -lt "$grace" ]
}

# mq_prune: delete entries whose waiter is gone (updatedAt older than the stale limit or unreadable). Holds off while a
# wake grace window is active so a sleeping peer gets one full waiting round to refresh.
mq_prune() {
  local dir f
  mq_in_grace && return 0
  dir=$(mq_dir)
  for f in "$dir"/*.json; do
    [ -e "$f" ] || continue
    _mq_live "$f" || rm -f "$f"
  done
  return 0
}

# mq_seq: print the shared turn sequence: the seq of the last line in state/merge-queue/turns, or 0 when absent,
# unreadable or damaged.
mq_seq() {
  local dir f line v
  dir=$(mq_dir)
  f="$dir/turns"
  [ -f "$f" ] || { printf '0\n'; return 0; }
  line=$(tail -n 1 "$f" 2>/dev/null) || line=""
  v=$(printf '%s' "$line" | jq -r 'if type=="object" and (.seq|type)=="number" then .seq else empty end' 2>/dev/null) || v=""
  [[ "$v" =~ ^[0-9]+$ ]] || v=0
  printf '%s\n' "$v"
}

# mq_record_turn ID PR READY_SINCE: called once by the waiter that has just taken the merge-queue lock. Appends one
# JSON line {seq, id, pr, readySince, repo} with the last seq plus 1, through a temp file and mv, keeping the newest 500 lines.
mq_record_turn() {
  local id=$1 pr=$2 ready=$3 dir f v line tmp repo
  dir=$(mq_dir)
  f="$dir/turns"
  [ ! -e "$f" ] || [ -f "$f" ] || return 1
  ready=$(_mq_norm_time "$ready") || ready=""
  [ -n "$ready" ] || ready=$(date -u +%FT%TZ)
  repo=${REPO_GH:-}
  v=$(mq_seq)
  v=$((v + 1))
  line=$(jq -cn --argjson seq "$v" --arg id "$id" --arg pr "$pr" --arg ready "$ready" --arg repo "$repo" \
    '{seq:$seq,id:$id,pr:($pr|tonumber? // $pr),readySince:$ready,repo:$repo}') || return 1
  tmp=$(mktemp "$dir/.turns.XXXXXX") || return 1
  if [ -f "$f" ]; then
    { jq -R -c 'fromjson? // empty
        | select(type=="object" and (.seq|type)=="number" and (.id|type)=="string"
            and (.pr|type)=="number" and (.readySince|type)=="string")' "$f" 2>/dev/null
      printf '%s\n' "$line"; } | tail -n 500 > "$tmp" || { rm -f "$tmp"; return 1; }
  else
    printf '%s\n' "$line" > "$tmp" || { rm -f "$tmp"; return 1; }
  fi
  if mv -f "$tmp" "$f"; then
    return 0
  fi
  rm -f "$tmp"
  return 1
}

# mq_max_pass_overs: effective merge.queue.maxPassOvers, default 3. A present but unusable value falls back to 3
# with one logged line per process; an absent key silently uses the default.
mq_max_pass_overs() {
  local present raw ok val
  present=$(jq -r 'if ((.merge|type)=="object") and (.merge|has("queue")) and ((.merge.queue|type)=="object") and (.merge.queue|has("maxPassOvers")) then "yes" else "no" end' "$POL" 2>/dev/null) || present=no
  if [ "$present" != yes ]; then _MQ_MAX_PASS_OVERS_VALUE=3; printf '3\n'; return 0; fi
  raw=$(jq -r '.merge.queue.maxPassOvers | if type=="string" then . else tojson end' "$POL" 2>/dev/null)
  ok=$(jq -r '.merge.queue.maxPassOvers | (type=="number") and (.>=1) and (.==floor)' "$POL" 2>/dev/null)
  if [ "$ok" != true ]; then
    if [ "${_MQ_MAX_PASS_OVERS_LOGGED:-0}" != 1 ]; then
      declare -F log >/dev/null 2>&1 && log "" merge "ignored merge.queue.maxPassOvers: $raw"
      _MQ_MAX_PASS_OVERS_LOGGED=1
    fi
    _MQ_MAX_PASS_OVERS_VALUE=3
    printf '3\n'
    return 0
  fi
  val=$(jq -r '.merge.queue.maxPassOvers' "$POL" 2>/dev/null)
  [[ "$val" =~ ^[1-9][0-9]*$ ]] || val=3
  _MQ_MAX_PASS_OVERS_VALUE=$val
  printf '%s\n' "$val"
}

# _mq_live_sleeping_peer DIR: true when any entry in DIR is stale but records a pid that is still alive on this
# computer. An entry with status merging is the merge queue lock holder, not a sleeping waiter: the lock itself keeps
# new waiters out, so its staleness never arms a window. Only mq_register calls this, so a reused pid can cost one
# grace window at most.
_mq_live_sleeping_peer() {
  local dir=$1 f pid status
  for f in "$dir"/*.json; do
    [ -e "$f" ] || continue
    _mq_live "$f" && continue
    status=$(jq -r '.status // empty' "$f" 2>/dev/null) || status=""
    [ "$status" = merging ] && continue
    pid=$(jq -r '.pid // empty' "$f" 2>/dev/null) || pid=""
    [[ "$pid" =~ ^[1-9][0-9]*$ ]] || continue
    kill -0 "$pid" 2>/dev/null && return 0
  done
  return 1
}

# mq_register KEY PR READY_SINCE: publish this waiter's entry, then clear stale entries. readySince is normalised to
# UTC and never empty: an unusable or absent claim time falls back to the registration time. Sets MQ_REGISTERED_READY
# in this process to the stored readySince. When a stale entry belongs to a process still alive on this computer, it
# writes the wake marker once and starts in grace instead of pruning a sleeping peer. It also sets this process's first
# last-seen time for gap detection.
mq_register() {
  local key=$1 pr=$2 ready_since=$3 id seq now ready json
  id=$(mq_id "$key" "$pr")
  seq=$(mq_seq)
  now=$(date -u +%FT%TZ)
  ready=$(_mq_norm_time "$ready_since") || ready=""
  [ -n "$ready" ] || ready=$now
  _mq_mem_set "$id" READY "$ready"
  _mq_mem_set "$id" SEQAT "$seq"
  _mq_mem_set "$id" LASTROUND "$(_mq_now)"
  _mq_mem_set "$id" WINDOWS 0
  _mq_mem_set "$id" CAPCONSUMED 0
  # shellcheck disable=SC2034 # read by bin/merge.sh after mq_register returns
  MQ_REGISTERED_READY="$ready"
  json=$(jq -cn --arg id "$id" --arg repo "${REPO_GH:-}" --arg project "${FACTORY_PROJECT:-}" \
    --arg key "$key" --arg pr "$pr" --arg pid "$$" --arg ready "$ready" \
    --argjson seqat "$seq" --arg now "$now" '
    {id:$id, status:"waiting", repo:$repo, project:$project, key:$key,
     pr:($pr|tonumber? // $pr), pid:($pid|tonumber? // $pid), readySince:$ready,
     seqAtWait:$seqat, updatedAt:$now,
     testState:"unknown", mergeState:"unknown", head:""}')
  _mq_write "$id" "$json" || return 1
  if _mq_live_sleeping_peer "$(mq_dir)"; then
    _mq_arm_grace "$(_mq_now)"
  fi
  mq_prune
}

# _mq_facts KEY PR: gather read-only readiness facts into _MQ_TEST_STATE, _MQ_MERGE_STATE, _MQ_HEAD. Heartbeats the
# entry with mq_touch between each slow forge read (never with mq_wake_check's clock, see its comment), so a real
# sleep that lands between two reads still leaves the entry fresh even when every remaining read then fails.
_mq_facts() {
  local key=$1 pr=$2 out rc lines
  _MQ_MERGE_STATE=$(merge_state_pr "$REPO_GH" "$pr" 2>/dev/null) || _MQ_MERGE_STATE=unknown
  case "$_MQ_MERGE_STATE" in clean|behind|conflict) ;; *) _MQ_MERGE_STATE=unknown;; esac
  mq_touch "$key" "$pr"

  _MQ_TEST_STATE=unknown
  out=$(retry cr_checks "$REPO_GH" "$pr" 2>/dev/null); rc=$?
  if [ $rc -eq 0 ] && printf '%s' "$out" | jq -e 'type=="array"' >/dev/null 2>&1; then
    lines=$(printf '%s' "$out" | checks_by_name)
    if printf '%s\n' "$lines" | grep -q $'^fail\t'; then
      _MQ_TEST_STATE=fail
    elif checks_ok "$lines"; then
      _MQ_TEST_STATE=pass
    else
      _MQ_TEST_STATE=pending
    fi
  fi
  mq_touch "$key" "$pr"

  _MQ_HEAD=""
  out=$(retry cr_view "$REPO_GH" "$pr" headSha 2>/dev/null) || out=""
  _MQ_HEAD=$(printf '%s' "$out" | jq -r '.headSha // empty' 2>/dev/null) || _MQ_HEAD=""
}

# mq_refresh KEY PR: re-read readiness facts from the forge and rewrite this waiter's entry, keeping readySince and
# seqAtWait from the existing entry. When the entry was pruned, recreate it with the readySince and seqAtWait this
# process first registered with.
mq_refresh() {
  local key=$1 pr=$2 id f base obj seq now ready seq_at status repo project json mem_ready mem_seq_at pre_json
  id=$(mq_id "$key" "$pr")
  f=$(_mq_file "$key" "$pr")
  base=""
  [ -f "$f" ] && base=$(cat "$f" 2>/dev/null)
  if [ -n "$base" ] && ! printf '%s' "$base" | jq -e . >/dev/null 2>&1; then base=""; fi
  obj=${base:-'{}'}
  seq=$(mq_seq)
  now=$(date -u +%FT%TZ)
  ready=$(printf '%s' "$obj" | jq -r '.readySince // empty' 2>/dev/null)
  if [ -n "$ready" ]; then ready=$(_mq_norm_time "$ready") || ready=""; fi
  mem_ready=$(_mq_mem_get "$id" READY)
  [ -n "$ready" ] || ready=$mem_ready
  [ -n "$ready" ] || ready=$now
  seq_at=$(printf '%s' "$obj" | jq -r 'if (.seqAtWait|type)=="number" then .seqAtWait else empty end' 2>/dev/null)
  mem_seq_at=$(_mq_mem_get "$id" SEQAT)
  [[ "$seq_at" =~ ^[0-9]+$ ]] || seq_at=$mem_seq_at
  [[ "$seq_at" =~ ^[0-9]+$ ]] || seq_at=$seq
  _mq_mem_set "$id" READY "$ready"
  _mq_mem_set "$id" SEQAT "$seq_at"
  status=$(printf '%s' "$obj" | jq -r '.status // "waiting"' 2>/dev/null)
  [ -n "$status" ] || status=waiting
  repo=$(printf '%s' "$obj" | jq -r '.repo // empty' 2>/dev/null)
  [ -n "$repo" ] || repo=${REPO_GH:-}
  project=$(printf '%s' "$obj" | jq -r '.project // empty' 2>/dev/null)
  [ -n "$project" ] || project=${FACTORY_PROJECT:-}

  # Heartbeat before the slow forge reads, so a woken peer keeps its place for the full stale limit measured from the
  # refresh start. A pruned entry is still recreated after the facts below, as before.
  if [ -n "$base" ]; then
    pre_json=$(printf '%s' "$obj" | jq -c --arg now "$now" --arg pid "$$" \
      '.updatedAt=$now | .pid=($pid|tonumber? // $pid)' 2>/dev/null) || pre_json=""
    [ -n "$pre_json" ] && _mq_write "$id" "$pre_json"
  fi

  _mq_facts "$key" "$pr"

  # A fresh clock reading here, never the now captured before the reads above, so a real sleep that landed during
  # this refresh (the pre-reads heartbeat, a read between two heartbeats, or a read after the last one) is reflected
  # in this final write too, instead of leaving the entry dated to before the sleep.
  now=$(date -u +%FT%TZ)
  json=$(jq -cn --arg id "$id" --arg repo "$repo" --arg project "$project" \
    --arg key "$key" --arg pr "$pr" --arg pid "$$" --arg ready "$ready" --arg status "$status" \
    --argjson seq_at "$seq_at" --arg now "$now" \
    --arg test_state "$_MQ_TEST_STATE" --arg merge_state "$_MQ_MERGE_STATE" \
    --arg head "$_MQ_HEAD" '
    {id:$id, status:$status, repo:$repo, project:$project, key:$key,
     pr:($pr|tonumber? // $pr), pid:($pid|tonumber? // $pid), readySince:$ready,
     seqAtWait:$seq_at, updatedAt:$now,
     testState:$test_state, mergeState:$merge_state, head:$head}')
  _mq_write "$id" "$json"
}

# mq_touch KEY PR: cheap heartbeat for the entry's updatedAt, no forge calls. A missing entry is left alone here, is
# not a gap for mq_wake_check, and is recreated by mq_refresh.
mq_touch() {
  local key=$1 pr=$2 id f now json
  id=$(mq_id "$key" "$pr")
  f=$(_mq_file "$key" "$pr")
  [ -f "$f" ] || return 0
  now=$(date -u +%FT%TZ)
  json=$(jq -c --arg now "$now" '.updatedAt=$now' "$f" 2>/dev/null) || return 0
  _mq_write "$id" "$json"
}

# mq_status_merging KEY PR: mark the entry as the lock holder, not a waiting candidate.
mq_status_merging() {
  local key=$1 pr=$2 id f now json
  id=$(mq_id "$key" "$pr")
  f=$(_mq_file "$key" "$pr")
  [ -f "$f" ] || return 0
  now=$(date -u +%FT%TZ)
  json=$(jq -c --arg now "$now" '.status="merging" | .updatedAt=$now' "$f" 2>/dev/null) || return 0
  _mq_write "$id" "$json"
}

# mq_remove KEY PR: delete only this waiter's entry.
mq_remove() {
  rm -f "$(_mq_file "$1" "$2")" 2>/dev/null || true
}

# mq_live_others KEY PR: ids of other live entries in this repository, one per line. An entry with no repo counts as
# a peer of every repository.
mq_live_others() {
  local key=$1 pr=$2 self dir f id repo
  self=$(mq_id "$key" "$pr")
  dir=$(mq_dir)
  for f in "$dir"/*.json; do
    [ -e "$f" ] || continue
    id=${f##*/}
    id=${id%.json}
    [ "$id" = "$self" ] && continue
    _mq_live "$f" || continue
    repo=$(_mq_repo_of "$f")
    if [ -n "$repo" ] && [ "$repo" != "${REPO_GH:-}" ]; then continue; fi
    printf '%s\n' "$id"
  done
  return 0
}

# mq_pass_overs ID: number of turns in state/merge-queue/turns from this repository that took place after this entry
# registered (seq greater than its seqAtWait), by another entry, and by a pull request that comes after it sorted by
# (readySince, pr). Turns without a repo do not count. Missing, unreadable or damaged turns give 0. mq_next uses this
# same function for every entry.
mq_pass_overs() {
  local id=$1 f dir tf at ready pr out repo
  f=$(_mq_entry_file "$id")
  dir=$(mq_dir)
  tf="$dir/turns"
  repo=${REPO_GH:-}
  at=$(jq -r 'if (.seqAtWait|type)=="number" then .seqAtWait else 0 end' "$f" 2>/dev/null) || at=0
  [[ "$at" =~ ^[0-9]+$ ]] || at=0
  ready=$(jq -r 'if (.readySince|type)=="string" then .readySince else "" end' "$f" 2>/dev/null) || ready=""
  if [ -n "$ready" ]; then ready=$(_mq_norm_time "$ready") || ready=""; fi
  pr=$(jq -r 'if (.pr|type)=="number" then .pr else ((.pr|tostring|tonumber?) // 0) end' "$f" 2>/dev/null) || pr=0
  [[ "$pr" =~ ^[0-9]+$ ]] || pr=0
  [ -f "$tf" ] || { printf '0\n'; return 0; }
  out=$(jq -R -s -r --argjson at "$at" --arg id "$id" --arg ready "$ready" --argjson pr "$pr" --arg repo "$repo" '
    split("\n") | map(select(length > 0)) as $ls
    | if ($ls | all(. as $l | try ((fromjson) as $t
        | ($t|type)=="object" and ($t.seq|type)=="number" and ($t.id|type)=="string"
          and ($t.pr|type)=="number" and ($t.readySince|type)=="string") catch false) | not)
      then 0
      else
        [ $ls[] | fromjson
          | select(.seq > $at and .id != $id and .repo == $repo
              and ((.readySince > $ready)
                   or (.readySince == $ready and .pr > $pr))) ]
        | length
      end
  ' "$tf" 2>/dev/null) || out=""
  [[ "$out" =~ ^[0-9]+$ ]] || out=0
  printf '%s\n' "$out"
}

# mq_order ID...: print the given entry ids in merge queue line order, one per line.
# Forced entries first (pass-overs at or above merge.queue.maxPassOvers), by oldest readySince then lowest PR;
# then the rest by group (1: tests pass and clean, 2: tests pass and behind, 3: everything else), then
# oldest readySince then lowest PR. Returns non-zero when an entry cannot be read or parsed.
# The caller chooses the repository and its entry ids; mq_pass_overs uses REPO_GH for the turns log.
mq_order() {
  [ $# -gt 0 ] || return 0
  local max_overs id f entry entries=()
  max_overs=${MQ_MAX_PASS_OVERS:-}
  if ! [[ "$max_overs" =~ ^[1-9][0-9]*$ ]]; then
    mq_max_pass_overs >/dev/null
    max_overs=${_MQ_MAX_PASS_OVERS_VALUE:-3}
  fi
  for id in "$@"; do
    f=$(_mq_entry_file "$id")
    [ -f "$f" ] && [ -r "$f" ] || return 1
    entry=$(jq -c --arg id "$id" --argjson overs "$(mq_pass_overs "$id")" '
      if type != "object" then error("bad entry") else
        . + {
          id: $id,
          _group: (if .testState=="pass" and .mergeState=="clean" then 1
                   elif .testState=="pass" and .mergeState=="behind" then 2
                   else 3 end),
          _passOvers: $overs,
          _ready: ((if (.readySince|type)=="string" and length>0 then .readySince else "9999-12-31T23:59:59Z" end)),
          _pr: ((.pr // 999999999) | (if type=="number" then . else (tostring|tonumber? // 999999999) end))
        }
      end
    ' "$f" 2>/dev/null) || return 1
    entries+=("$entry")
  done
  printf '%s\n' "${entries[@]}" | jq -s -r --argjson max "$max_overs" '
    def by_group_age_pr: sort_by([._group, ._ready, ._pr]);
    def by_forced: sort_by([._ready, ._pr]);
    . as $all
    | (($all | map(select(._passOvers >= $max)) | by_forced)
       + ($all | map(select(._passOvers < $max)) | by_group_age_pr))
    | .[].id
  '
}

# _mq_order_ready ID...: like mq_order, but skips any entry that cannot be read or parsed, for example
# one that disappeared between listing and ordering. Prints the readable ids in mq_order order.
_mq_order_ready() {
  local id ids=("$@") kept=() ordered dropped
  while [ ${#ids[@]} -gt 0 ]; do
    if ordered=$(mq_order "${ids[@]}" 2>/dev/null); then
      printf '%s\n' "$ordered"
      return 0
    fi
    kept=()
    dropped=0
    for id in "${ids[@]}"; do
      if mq_order "$id" >/dev/null 2>&1; then
        kept+=("$id")
      else
        dropped=1
      fi
    done
    [ "$dropped" = 1 ] || return 1
    ids=("${kept[@]}")
  done
  return 0
}

# mq_next: print the id of the live waiting entry that should try the merge-queue lock next: the first
# line of mq_order over the live waiting entry ids, skipping an entry that cannot be read or parsed so
# one damaged or vanished entry never stalls the rest. There is no jump: once a pull request holds the
# lock, nobody goes ahead of it until it releases the lock or the existing stale-lock takeover applies.
mq_next() {
  local dir f id ids=() ordered max_overs repo
  max_overs=${MQ_MAX_PASS_OVERS:-}
  if ! [[ "$max_overs" =~ ^[1-9][0-9]*$ ]]; then
    mq_max_pass_overs >/dev/null
  fi
  dir=$(mq_dir)
  for f in "$dir"/*.json; do
    [ -e "$f" ] || continue
    _mq_live "$f" || continue
    repo=$(_mq_repo_of "$f")
    if [ -n "$repo" ] && [ "$repo" != "${REPO_GH:-}" ]; then continue; fi
    id=${f##*/}
    id=${id%.json}
    if jq -e 'type == "object" and .status == "waiting"' "$f" >/dev/null 2>&1; then
      ids+=("$id")
    fi
  done
  [ ${#ids[@]} -gt 0 ] || return 0
  ordered=$(_mq_order_ready "${ids[@]}" 2>/dev/null) || return 0
  [ -n "$ordered" ] || return 0
  printf '%s\n' "${ordered%%$'\n'*}"
}
