#!/bin/bash
# shellcheck disable=SC2034
# Shared helpers for the Software Factory scripts. Source this file.
# Compatibility numbers for the running work scan in setup/lib-running.sh (DEV-773).
# FACTORY_COMPAT_CHAT covers chat commands and playbook wording; FACTORY_COMPAT_RECORDS covers
# shared record formats. The installer waits only for running scripts and locks when these numbers
# match the template, and falls back to the full wait when they differ or are missing.
FACTORY_COMPAT_CHAT=1
FACTORY_COMPAT_RECORDS=1
SF="${FACTORY_SF:-$HOME/.orca/software-factory}"
POL="${FACTORY_POLICY:-$SF/intake-policy.json}"
# gh and orca run through shims that rewrite em dashes and en dashes in posted text (comments, PRs, tickets, bot messages).
case ":$PATH:" in *":$SF/shim:"*) ;; *) export PATH="$SF/shim:$PATH";; esac
CLAIM_ROOT="$SF/state/claims"
LOCKS="$SF/state/locks"
TMP="$SF/tmp"
RUNNING_DIR="$SF/state/running"
REPLACING_FILE="$SF/state/replacing.json"
REPLACING_GENERATION_FILE="$SF/state/replacing-generation"
# Capture the replacement generation before any startup work, including startup pruning, so a
# replacement that finishes before this script publishes its running record is still detected.
_factory_generation_token() {
  local v
  if [ -r "$REPLACING_GENERATION_FILE" ]; then
    IFS= read -r v < "$REPLACING_GENERATION_FILE" || v=""
    printf 'value:%s' "$v"
  elif [ -e "$REPLACING_GENERATION_FILE" ]; then
    printf 'unreadable'
  else
    printf 'missing'
  fi
}
_FACTORY_GENERATION_START=$(_factory_generation_token)
# FACTORY_READONLY=1 skips folder creation so read-only checks (setup/doctor.sh) can source this file.
[ "${FACTORY_READONLY:-0}" = 1 ] || mkdir -p "$LOCKS" "$TMP" "$RUNNING_DIR" "$SF/logs"
log() { # log ISSUE STAGE RESULT [EXTRA_JSON_OBJECT]
  jq -nc --arg t "$(date -u +%FT%TZ)" --arg i "$1" --arg s "$2" --arg r "$3" --arg p "${FACTORY_PROJECT:-}" --arg x "${4:-}" \
    '{time:$t,project:$p,issue:(if $i=="" then null else $i end),stage:$s,result:$r} + (if $x=="" then {} else ($x|fromjson? // {}) end)' >> "$SF/logs/factory.jsonl"
}
# log_worker ISSUE STAGE MODEL DISPATCH [COST]  one machine readable line per worker start; cost only when numeric
log_worker() {
  local x
  x=$(jq -nc --arg m "$3" --arg d "$4" --arg c "${5:-}" \
    '{event:"worker_start",model:$m,dispatch:$d} + (if ($c|test("^[0-9]+(\\.[0-9]+)?$")) then {cost:($c|tonumber)} else {} end)')
  log "$1" "$2" "worker started $3 dispatch $4" "$x"
}
now_epoch() { date -u +%s; }
# BSD date (macOS) first, then GNU date (Linux). GNU date -d also accepts "" and words like "now", so only the exact
# timestamp form reaches it: anything else stays an error on both systems.
iso_to_epoch() {
  date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "$1" +%s 2>/dev/null && return 0
  [[ "$1" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || return 1
  date -u -d "$1" +%s 2>/dev/null
}
# Running script record and replacement marker (DEV-773). Every script that sources lib.sh records
# itself in state/running/<pid>.json before its body runs, so setup/init.sh upgrade can wait for
# running factory scripts instead of for worker claims. Only FACTORY_READONLY=1 and lock.sh show/show-dir
# write no record. A shell whose $0 is not a readable script file also writes none. A script still checks
# the replacement marker and the replacement generation it captured before starting its record work; if
# either changed it removes its record, waits for the marker and restarts, so a replacement that finishes
# while the script was still preparing its record is not missed. It prints one warning when its record
# cannot be written but still runs. The liveness check in setup/lib-running.sh uses the recorded process start
# time read with fixed LC_ALL=C and TZ=UTC0, so a dead process or a reused pid does not block even when
# the record file is left behind; a pid missing from a partial ps reply, a failed or empty ps, a refused
# kill -0 and any unclear answer count as alive. An EXIT trap removes the record when the script has no
# EXIT trap of its own; scripts with their own trap are best effort and never relied on. When more than
# 200 records are present on start, the script lists them first and then removes those whose process is
# proven gone using one ps call.
_FACTORY_RUNNING_FILE=""
_FACTORY_UPDATE_RUNNING=0
_FACTORY_SCRIPT_PATH=""
_FACTORY_SKIP_PRUNE=0
_FACTORY_PS_LOADED=0
_FACTORY_PS_OK=0
_FACTORY_PS_RAW=""
case " $* " in
  *" --dry "*|*" --dry-run "*|*" --pending "*) _FACTORY_SKIP_PRUNE=1;;
esac
_factory_script_path_init() {
  local p=${0:-} d b
  _FACTORY_SCRIPT_PATH=""
  [ -n "$p" ] || return 0
  case "$p" in
    /*) _FACTORY_SCRIPT_PATH="$p";;
    */*)
      d=${p%/*}; b=${p##*/}
      [ -n "$d" ] || d=/
      d=$(CDPATH='' cd -- "$d" 2>/dev/null && pwd) || return 0
      _FACTORY_SCRIPT_PATH="${d%/}/$b";;
    *)
      [ -f "./$p" ] || return 0
      _FACTORY_SCRIPT_PATH="${PWD%/}/$p";;
  esac
}
_factory_script_path_init
_factory_running_cleanup() {
  [ -n "${_FACTORY_RUNNING_FILE:-}" ] || return 0
  rm -f "$_FACTORY_RUNNING_FILE" 2>/dev/null || true
  _FACTORY_RUNNING_FILE=""
}
_factory_process_start() { # PID: one fixed format for writer and scanner regardless of caller TZ or locale
  LC_ALL=C TZ=UTC0 ps -o lstart= -p "$1" 2>/dev/null | sed 's/^[[:space:]]*//; s/[[:space:]]*$//'
}
_factory_record_warning() {
  [ "${FACTORY_RESTART_COUNT:-0}" = 0 ] || return 0
  echo "warning: factory script ${0##*/} could not write its running record in $RUNNING_DIR; an install may not wait for it" >&2
}
# Shared liveness rule for running script records, kept word for word identical in bin/lib.sh and setup/lib-running.sh.
# A record is proven dead only when ps succeeded and either ps clearly lists the pid with another start
# time (a reused pid), or ps has no row for the pid and kill -0 clearly reports no such process; a record
# written without a start time is proven dead only when kill -0 clearly reports no such process. A pid
# missing from a partial ps reply, a failed or empty ps, a refused kill -0 and any unclear answer all
# count as alive so a record is never deleted without proof. Accept only plain digits as a pid before
# using it in a variable name.
_factory_running_pid_plain() { # VALUE: 0 when VALUE is plain digits only
  case "$1" in ''|*[!0-9]*) return 1;; esac
  return 0
}
_factory_running_pid_gone() { # PID: 0 only when kill -0 clearly says there is no such process
  local err rc=0
  _factory_running_pid_plain "$1" || return 1
  err=$(LC_ALL=C kill -0 "$1" 2>&1) || rc=$?
  [ "$rc" = 0 ] && return 1
  case "$err" in
    *"No such process"*|*"no such process"*) return 0;;
  esac
  return 1
}
_factory_running_record_dead() { # PID REC_START PS_OK LIVE_START: 0 only when proven dead; empty REC_START uses kill -0 only
  _factory_running_pid_plain "$1" || return 1
  if [ -z "${2:-}" ]; then
    _factory_running_pid_gone "$1"
    return $?
  fi
  [ "${3:-0}" = 1 ] || return 1
  if [ -n "$4" ]; then
    [ "$4" != "$2" ] && return 0
    return 1
  fi
  _factory_running_pid_gone "$1"
}
# Shared local check liveness helpers (DEV-819). A pid is dead only when _factory_running_pid_gone
# proves it gone or ps shows another start time for it. A process group is gone only when kill -0
# -- -pgid clearly reports no such process, its leader pid has another start time, or ps proves
# every process in the group is a zombie. Any unclear answer counts as alive.
_factory_check_pid_dead() { # PID [START]
  local pid=$1 start=${2:-} live
  _factory_running_pid_plain "$pid" || return 1
  if _factory_running_pid_gone "$pid"; then return 0; fi
  [ -n "$start" ] || return 1
  live=$(_factory_process_start "$pid") || live=""
  [ -n "$live" ] || return 1
  [ "$live" != "$start" ] && return 0
  return 1
}
_factory_check_group_gone() { # PGID [LEADER_START]
  local pgid=$1 start=${2:-} live err rc=0 raw ps_rc=0 line pg stat found=0
  _factory_running_pid_plain "$pgid" || return 1
  if [ -n "$start" ]; then
    live=$(_factory_process_start "$pgid") || live=""
    if [ -n "$live" ] && [ "$live" != "$start" ]; then return 0; fi
  fi
  err=$(LC_ALL=C kill -0 -- -"$pgid" 2>&1) || rc=$?
  if [ "$rc" != 0 ]; then
    case "$err" in
      *"No such process"*|*"no such process"*) return 0;;
    esac
    # On macOS kill -0 fails with "Operation not permitted" for a group whose only member is an
    # unreaped zombie, so an unclear failure still needs the ps check below.
  fi
  # kill -0 succeeds for zombies on Linux and can fail with "Operation not permitted" on macOS. A
  # group is gone only when ps succeeds and every member of that group has a zombie state. Live,
  # missing, unreadable or unclear answers count as alive.
  raw=$(LC_ALL=C ps -eo pgid=,stat= 2>/dev/null) || ps_rc=$?
  [ "$ps_rc" = 0 ] && [ -n "$raw" ] || return 1
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    line=${line#"${line%%[![:space:]]*}"}
    pg=${line%%[[:space:]]*}
    [ "$pg" = "$pgid" ] || continue
    stat=${line#"$pg"}
    stat=${stat#"${stat%%[![:space:]]*}"}
    case "$stat" in
      Z*) found=1;;
      *) return 1;;
    esac
  done <<< "$raw"
  [ "$found" = 1 ] || return 1
  return 0
}
# An e2e nested check request marker (DEV-819): a check already inside a live check ticket writes one
# under state/locks/.wait-e2e/ while it asks for the e2e lock. A plain e2e run waiting for a check slot
# yields the lock and retries instead of blocking the nested request, so the lock/slot order cannot cycle.
_factory_e2e_nested_pending() { # LOCK_DIR
  local dir f pid start
  dir="${1%/*}/.wait-${1##*/}"
  [ -d "$dir" ] || return 1
  for f in "$dir"/.nested-*.json; do
    [ -f "$f" ] || continue
    pid=$(jq -r 'if (.pid|type)=="number" and .pid==(.pid|floor) and .pid>0 then (.pid|tostring) else empty end' "$f" 2>/dev/null)
    start=$(jq -r 'if (.start|type)=="string" then .start else empty end' "$f" 2>/dev/null)
    if [ -n "$pid" ] && [ -n "$start" ] && ! _factory_check_pid_dead "$pid" "$start"; then
      return 0
    fi
    rm -f "$f" 2>/dev/null || true
  done
  return 1
}
_factory_ps_load() { # one ps call for every running process; sets _FACTORY_PS_OK and _FACTORY_PSTART_<pid>
  local raw rc=0 line pid start v
  [ "${_FACTORY_PS_LOADED:-0}" = 1 ] && return 0
  _FACTORY_PS_LOADED=1
  # Clear the previous load's start times before the ps call, even when this ps call fails or is empty.
  for v in "${!_FACTORY_PSTART_@}"; do unset "$v"; done
  _FACTORY_PS_OK=0
  _FACTORY_PS_RAW=""
  raw=$(LC_ALL=C TZ=UTC0 ps -eo pid=,lstart= 2>/dev/null) || rc=$?
  [ "$rc" = 0 ] && [ -n "$raw" ] || return 0
  _FACTORY_PS_OK=1
  _FACTORY_PS_RAW="$raw"
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    line=${line#"${line%%[![:space:]]*}"}
    pid=${line%%[[:space:]]*}
    start=${line#"$pid"}
    start=${start#"${start%%[![:space:]]*}"}
    while :; do
      case "$start" in *[[:space:]]) start=${start%[[:space:]]};; *) break;; esac
    done
    _factory_running_pid_plain "$pid" || continue
    [ -n "$start" ] || continue
    eval "_FACTORY_PSTART_${pid}=\$start"
  done <<< "$raw"
  return 0
}
_factory_running_many() { # 0 when more than 200 record files exist
  local f n=0
  for f in "$RUNNING_DIR"/*.json; do
    [ -e "$f" ] || continue
    n=$((n+1))
    [ "$n" -gt 200 ] && return 0
  done
  return 1
}
_factory_prune_running() {
  local f parsed rec_pid rec_start live ndead=0 nfiles=0
  local dead=() files=()
  # List the records before calling ps: a script that starts in between is not in this list and keeps
  # its record, and ps is called after listing so a live recorded pid is in the reply when ps sees it.
  for f in "$RUNNING_DIR"/*.json; do
    [ -f "$f" ] && [ -r "$f" ] || continue
    files[$nfiles]="$f"
    nfiles=$((nfiles+1))
  done
  [ "$nfiles" -gt 0 ] || return 0
  _factory_ps_load
  for f in "${files[@]}"; do
    parsed=$(jq -r '
      select(type == "object"
        and (.pid | type) == "number" and .pid == (.pid | floor) and .pid > 0
        and (((.startedAt | type) == "string" and (.startedAt | length) > 0) or (has("startedAt") | not))
        and (.script | type) == "string" and (.script | length) > 0
        and (.at | type) == "string")
      | [.pid, (if (.startedAt | type) == "string" then .startedAt else "-" end)] | @tsv
    ' "$f" 2>/dev/null) || continue
    [ -n "$parsed" ] || continue
    rec_pid=${parsed%%$'\t'*}
    rec_start=${parsed#*$'\t'}
    if [ "$rec_start" = "-" ]; then rec_start=""; fi
    _factory_running_pid_plain "$rec_pid" || continue
    eval "live=\${_FACTORY_PSTART_${rec_pid}:-}"
    if _factory_running_record_dead "$rec_pid" "$rec_start" "${_FACTORY_PS_OK:-0}" "$live"; then
      dead[$ndead]="$f"
      ndead=$((ndead+1))
    fi
  done
  if [ "$ndead" -gt 0 ]; then rm -f "${dead[@]}" 2>/dev/null || true; fi
}
_factory_running_record() {
  local started tmp script_f
  [ "${FACTORY_READONLY:-0}" = 1 ] && return 0
  [ -n "${_FACTORY_SCRIPT_PATH:-}" ] && [ -f "$_FACTORY_SCRIPT_PATH" ] && [ -r "$_FACTORY_SCRIPT_PATH" ] || return 0
  if [ "${_FACTORY_SKIP_PRUNE:-0}" != 1 ] && _factory_running_many; then
    _factory_prune_running
  fi
  started=""
  if [ "${_FACTORY_PS_LOADED:-0}" = 1 ]; then
    if [ "${_FACTORY_PS_OK:-0}" = 1 ]; then
      eval "started=\${_FACTORY_PSTART_$$:-}"
    fi
  else
    started=$(_factory_process_start "$$")
  fi
  mkdir -p "$RUNNING_DIR" 2>/dev/null || { _factory_record_warning; return 0; }
  tmp="$RUNNING_DIR/.$$.json.$$"
  script_f=${0##*/}
  if [ -n "$started" ]; then
    if { jq -nc --argjson pid "$$" --arg startedAt "$started" --arg script "$script_f" --arg at "$(date -u +%FT%TZ)" \
      '{pid:$pid,startedAt:$startedAt,script:$script,at:$at}' > "$tmp"; } 2>/dev/null \
      && mv -f "$tmp" "$RUNNING_DIR/$$.json" 2>/dev/null; then
      _FACTORY_RUNNING_FILE="$RUNNING_DIR/$$.json"
    else
      rm -f "$tmp" 2>/dev/null || true
      _factory_record_warning
    fi
  else
    # Without the process start time the record still blocks while its pid is alive, and the scan
    # removes it once kill -0 clearly reports the pid is gone.
    if { jq -nc --argjson pid "$$" --arg script "$script_f" --arg at "$(date -u +%FT%TZ)" \
      '{pid:$pid,script:$script,at:$at}' > "$tmp"; } 2>/dev/null \
      && mv -f "$tmp" "$RUNNING_DIR/$$.json" 2>/dev/null; then
      _FACTORY_RUNNING_FILE="$RUNNING_DIR/$$.json"
    else
      rm -f "$tmp" 2>/dev/null || true
      _factory_record_warning
    fi
  fi
  if [ -z "$(trap -p EXIT 2>/dev/null)" ]; then
    trap '_factory_running_cleanup' EXIT
  fi
}
_factory_skip_marker() { # ARG1: only the read-only lock queries answer during file replacement
  [ "${_FACTORY_QUERY_ONLY:-0}" = 1 ] && return 0
  case "${0##*/}:${1:-}" in
    lock.sh:show|lock.sh:show-dir) return 0;;
  esac
  return 1
}
_factory_marker_live() { # 0 when state/replacing.json is a live replacement marker
  local set_at ep now age
  [ -f "$REPLACING_FILE" ] && [ -r "$REPLACING_FILE" ] || return 1
  set_at=$(jq -r 'if (.setAt | type) == "string" then .setAt else "" end' "$REPLACING_FILE" 2>/dev/null) || return 1
  [ -n "$set_at" ] || return 1
  ep=$(iso_to_epoch "$set_at" 2>/dev/null) || return 1
  case "$ep" in ''|*[!0-9]*) return 1;; esac
  now=$(now_epoch)
  age=$(( now - ep ))
  [ "$age" -le 600 ]
}
_factory_marker_wait() {
  local deadline now restart_path generation_now
  if _factory_skip_marker "${1:-}"; then return 0; fi
  generation_now=$(_factory_generation_token)
  if ! _factory_marker_live && [ "$generation_now" = "${_FACTORY_GENERATION_START:-}" ]; then return 0; fi
  _factory_running_cleanup
  # record-only (bin/owner-approve.sh and bin/settings.sh) checks the marker and generation once and
  # reports a normal JSON error instead of waiting, restarting or exiting 75: it already owes the caller
  # a JSON contract in docs/OWNER-APPROVE-JSON.md or docs/SETTINGS-JSON.md.
  if [ "${FACTORY_RUNNING_RECORD:-record}" = record-only ]; then
    _FACTORY_UPDATE_RUNNING=1
    return 0
  fi
  if [ "${FACTORY_RESTART_COUNT:-0}" -ge 2 ]; then
    echo "factory script ${0##*/} cannot start: files at $SF are still being replaced after two restarts; retry after the install finishes" >&2
    exit 75
  fi
  deadline=$(( $(now_epoch) + 60 ))
  while _factory_marker_live; do
    now=$(now_epoch)
    if [ "$now" -ge "$deadline" ]; then
      echo "factory script ${0##*/} cannot start: files at $SF are being replaced (state/replacing.json); retry after the install finishes" >&2
      exit 75
    fi
    sleep 0.2 2>/dev/null || sleep 1
  done
  # Restart through a path with a slash, even when the script was started by its bare name. When no
  # restart is possible, exit 75 instead of continuing or returning success.
  restart_path="$_FACTORY_SCRIPT_PATH"
  if [ -z "$restart_path" ] || [ ! -f "$restart_path" ] || [ ! -r "$restart_path" ]; then
    echo "factory script ${0##*/} cannot start: files at $SF are being replaced and the script cannot restart itself; retry after the install finishes" >&2
    exit 75
  fi
  export FACTORY_RESTART_COUNT=$(( ${FACTORY_RESTART_COUNT:-0} + 1 ))
  if [ -x "$restart_path" ]; then
    exec "$restart_path" "$@" || { echo "factory script ${0##*/} cannot restart after files were replaced; retry after the install finishes" >&2; exit 75; }
  fi
  exec /bin/bash "$restart_path" "$@" || { echo "factory script ${0##*/} cannot restart after files were replaced; retry after the install finishes" >&2; exit 75; }
}
_factory_running_record
_factory_marker_wait "$@"
# Newest of heartbeatAt, stageStartedAt, updatedAt, startedAt. A stage change is progress
# by itself, and merge.sh writes heartbeatAt while it waits on CI, so count from whichever
# is newer. ISO-8601 UTC timestamps sort chronologically as strings.
progress_since() { jq -r '[.heartbeatAt, .stageStartedAt, .updatedAt, .startedAt] | map(select(. != null)) | sort | last // empty' "$1"; }
# Newest of stageStartedAt, updatedAt, startedAt: progress that is not a heartbeat.
progress_since_no_heartbeat() { jq -r '[.stageStartedAt, .updatedAt, .startedAt] | map(select(. != null)) | sort | last // empty' "$1"; }
# local_branch_head REPO_DIR BRANCH: print the commit id of refs/heads/BRANCH in REPO_DIR when readable, else nothing.
local_branch_head() {
  local repo=$1 branch=$2 head
  [ -n "$repo" ] && [ -d "$repo" ] || return 1
  head=$(git -C "$repo" rev-parse --verify -q "refs/heads/$branch^{commit}" 2>/dev/null) || return 1
  [ -n "$head" ] || return 1
  printf '%s\n' "$head"
}
# Kind of hold on a claim: none, overlap-pr, overlap-issue, blocker, waiting-pr, waiting-issue, or owner.
hold_kind() {
  local k
  k=$(jq -r 'if .onHold != true then "none"
    elif (.overlapPr // null) != null then "overlap-pr"
    elif (.overlapIssue // null) != null then "overlap-issue"
    elif (.blockerIssue // null) != null then "blocker"
    elif (.waitingForPr // null) != null then "waiting-pr"
    elif (.waitingForIssue // null) != null then "waiting-issue"
    else "owner" end' "$1" 2>/dev/null) || k=""
  case "$k" in
    none|overlap-pr|overlap-issue|blocker|waiting-pr|waiting-issue|owner) printf '%s\n' "$k";;
    *) printf 'none\n';;
  esac
}
# Human label for a hold in sweep summaries: PR <n>, <KEY>, or an owner decision.
hold_label() {
  jq -r 'if (.overlapPr // null) != null then "PR \(.overlapPr)"
    elif (.overlapIssue // null) != null then (.overlapIssue|tostring)
    elif (.blockerIssue // null) != null then (.blockerIssue|tostring)
    elif (.waitingForPr // null) != null then "PR \(.waitingForPr)"
    elif (.waitingForIssue // null) != null then (.waitingForIssue|tostring)
    else "an owner decision" end' "$1" 2>/dev/null
}
# True when a claim shows it was left with the owner: ownerAskedAt is set, the
# needs-human label was delivered (ownerAskLabelPending false), or a factory
# release recorded its reason (factoryReleaseReason).
owner_ask_signal() { # FILE -> 0 when the claim had been left with the owner
  jq -e '((.ownerAskedAt // "") != "")
    or (.ownerAskLabelPending == false)
    or ((.factoryReleaseReason // "") != "")' "$1" >/dev/null 2>&1
}
# fold_pending_updates DIR FILE: fold journaled post-start updates (attemptsDelta, clashRoundsDelta,
# extraReviewRoundsDelta, set fields and del field names) from DIR/*.json into FILE, then remove the
# journal files. Caller holds the claim lock.
fold_pending_updates() { # DIR FILE
  local dir=$1 file=$2
  [ -d "$dir" ] || return 0
  local -a files=("$dir"/*.json)
  [ -e "${files[0]}" ] || return 0
  if jq -s '
      .[0] as $s
      | (.[1:] | map(.attemptsDelta // 0) | add // 0) as $delta
      | (.[1:] | map(.clashRoundsDelta // 0) | add // 0) as $clash_delta
      | (.[1:] | map(.extraReviewRoundsDelta // 0) | add // 0) as $review_delta
      | (.[1:] | map(.set // {}) | add // {}) as $sets
      | (.[1:] | map(.del // []) | add // []) as $dels
      | (($s | .attempts = ((.attempts // 0) + $delta)
            | .clashRounds = ((.clashRounds // 0) + $clash_delta)
            | .extraReviewRounds = ((.extraReviewRounds // 0) + $review_delta)) + $sets)
      | reduce $dels[] as $k (.; del(.[$k]))
    ' "$file" "${files[@]}" > "$file.tmp.$$" && mv "$file.tmp.$$" "$file"; then
    rm -f "${files[@]}"
    return 0
  fi
  rm -f "$file.tmp.$$"
  return 1
}
# linear_issue_labels JSON: validate a Linear issue response and print its label names, one per line.
# Fails for invalid JSON, a missing or empty issue identifier, or a missing, non-array or malformed
# labels field; callers must treat that as unreadable, never as a ticket with no labels.
linear_issue_labels() { # JSON
  printf '%s' "$1" | jq -r '
    if ((.result.issue? | type) != "object") then error("issue")
    elif (((.result.issue.identifier? // "") | (type == "string" and length > 0)) | not) then error("identifier")
    elif (.result.issue | has("labels") | not) then error("labels")
    elif ((.result.issue.labels | type) != "array") then error("labels")
    else
      .result.issue.labels[]
      | if type == "object" then (.name // "") else . end
      | select(type == "string" and length > 0)
    end
  ' 2>/dev/null
}
# handback_check KEY FILE DRY: check whether an owner-asked claim was handed back
# by the owner removing the needs-human label from the Linear ticket. The caller
# holds the per-ticket claim lock. Returns 0 = handed back, 1 = still with the
# owner (or no owner ask), 2 = labels or state unreadable. Reads Linear only for
# an owner ask whose label delivery is not still pending, and caches the labels
# in SF_HANDBACK_LABELS / SF_HANDBACK_LABELS_KEY for the caller. With DRY=1 it
# only prints the WOULD line and changes nothing. Otherwise it clears the five
# owner ask fields and resets attempts, clashRounds and extraReviewRounds to 0 in one write.
handback_check() { # KEY FILE DRY
  local key=$1 file=$2 dry=${3:-0} out labels state
  if jq -e '.ownerAskLabelPending == true' "$file" >/dev/null 2>&1; then return 1; fi
  if ! jq -e '((.ownerAskedAt // "") != "") or (.ownerAskCommentPending == true)' "$file" >/dev/null 2>&1; then
    return 1
  fi
  out=$(retry orca linear issue "$key" --json 2>/dev/null) || return 2
  labels=$(linear_issue_labels "$out") || return 2
  state=$(printf '%s' "$out" | jq -r '(.result.issue.state | if type=="object" then .name else . end) // empty' 2>/dev/null)
  # An empty or missing state is treated the same as a failed read (return 2), before any write and
  # before the labels/state are cached, so a claim whose ticket state cannot be confirmed is never
  # changed here, even under DRY=1: the caller's own finished-ticket gate needs a state it can trust.
  [ -n "$state" ] || return 2
  SF_HANDBACK_LABELS="$labels"
  SF_HANDBACK_LABELS_KEY="$key"
  SF_HANDBACK_STATE="$state"
  export SF_HANDBACK_LABELS SF_HANDBACK_LABELS_KEY SF_HANDBACK_STATE
  # A finished ticket is never handed back: leave its claim fields untouched for
  # the caller's finished-ticket gate (remediate.sh reports it and skips).
  case "$state" in
    Done|Canceled) return 1;;
  esac
  if printf '%s\n' "$labels" | grep -qx 'needs-human'; then return 1; fi
  if [ "$dry" = 1 ]; then
    echo "WOULD resume $key: handed back by the owner (needs-human removed)"
    return 0
  fi
  if ! fold_pending_updates "$(dirname "$file")/pending-updates" "$file"; then
    return 1
  fi
  if jq '.attempts=0 | .clashRounds=0 | .draftQaRestarts=0 | .extraReviewRounds=0 | .extraReviewRetries=0
      | del(.clashCountedHead, .lastFixRoundKind, .lastFixRoundDispatch, .ownerAskedAt, .ownerAskBlocker, .ownerAskLabelPending, .ownerAskCommentPending, .ownerAskLimitKey, .ownerAskKind, .factoryReleaseReason, .fixRounds, .rootCause)
    ' "$file" > "$file.tmp.$$"; then
    if mv "$file.tmp.$$" "$file"; then
      rm -rf "$(dirname "$file")/pending-updates"
      rm -f "$(dirname "$file")/root-cause.md"
      log "$key" handback "resumed: handed back by the owner (needs-human removed), attempts reset to 0"
      return 0
    fi
  fi
  rm -f "$file.tmp.$$"
  return 1
}
policy() { jq -r "$1" "$POL"; }
# Minutes to wait for the Code Reviewer bot: stageRouting.botReplyTimeoutMinutes when it is a whole
# number from 3 to 30, otherwise 10 (missing, non-numeric or out of range).
bot_reply_timeout() { policy '(.stageRouting.botReplyTimeoutMinutes // 10) as $t | if ($t|type)=="number" and $t==($t|floor) and $t>=3 and $t<=30 then $t else 10 end'; }
# Prompt cache time for ROLE: prints the chosen policy value, 5m only when ROLE is one of the
# seven promptCache.ttl keys and its value is exactly 5m, otherwise 1h (missing key, invalid
# value, wrong object type, unknown role, no argument or unreadable policy). This is the policy
# choice, not the cache time in use: no launcher calls it yet, because orca orchestration
# worker-start has no per-worker environment option and a computer-wide setting is not allowed.
# Always prints one line and returns 0.
prompt_cache_ttl() { # ROLE
  local role=${1:-} out
  out=$(jq -r --arg role "$role" '
    if (.promptCache|type) != "object" then "1h"
    elif (.promptCache|has("ttl")|not) or (.promptCache.ttl|type) != "object" then "1h"
    elif ($role == "architect" or $role == "idea-design" or $role == "spec-validator"
      or $role == "idea-criteria" or $role == "scoring-judge"
      or $role == "code-reviewer-bot" or $role == "architect-bot")
      and (.promptCache.ttl[$role] == "5m") then "5m"
    else "1h" end' "$POL" 2>/dev/null) || out=""
  case "$out" in 5m) printf '5m\n';; *) printf '1h\n';; esac
  return 0
}
# Real-problem fix round limit: limits.maxRemediationAttempts when it is a whole number of at least 1,
# otherwise 3 (missing, non-numeric, fractional or below 1).
max_remediation_attempts() { policy '(.limits.maxRemediationAttempts // 3) as $m | if ($m|type)=="number" and $m==($m|floor) and $m>=1 then $m else 3 end'; }
# Base branch clash repair limit: limits.maxClashRounds when it is a whole number of at least 1,
# otherwise 10 (missing, non-numeric, fractional or below 1).
max_clash_rounds() { policy '(.limits.maxClashRounds // 10) as $m | if ($m|type)=="number" and $m==($m|floor) and $m>=1 then $m else 10 end'; }
# Shared local check limit: limits.maxConcurrentChecks when it is a whole number of at least 1,
# otherwise 4 (missing, invalid or unreadable policy).
max_concurrent_checks() {
  local m
  m=$(policy '(.limits.maxConcurrentChecks // 4) as $m | if ($m|type)=="number" and $m==($m|floor) and $m>=1 then $m else 4 end' 2>/dev/null) || m=4
  case "$m" in ''|*[!0-9]*) m=4;; esac
  [ "$m" -ge 1 ] || m=4
  printf '%s\n' "$m"
}
# Extra review round limit: limits.autoExtraReviewRounds when it is a whole number of at least 0,
# otherwise 0 (missing, negative, fractional, non-numeric, boolean or null).
max_auto_extra_review_rounds() { policy '(.limits.autoExtraReviewRounds // 0) as $m | if ($m|type)=="number" and $m==($m|floor) and $m>=0 then $m else 0 end'; }
# Short review policy helpers (DEV-866). The keys are global only.
short_review_enabled() {
  jq -e '(.review.shortReview.enabled // false) == true' "$POL" >/dev/null 2>&1
}
short_review_max_lines() {
  local n
  n=$(policy '(.review.shortReview.maxChangedLines // 100) as $n | if ($n|type)=="number" and $n==($n|floor) and $n>=1 then $n else 100 end' 2>/dev/null) || n=100
  [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -ge 1 ] || n=100
  printf '%s\n' "$n"
}
short_review_trial_count() {
  local n
  n=$(policy '(.review.shortReview.trialCount // 10) as $n | if ($n|type)=="number" and $n==($n|floor) and $n>=0 then $n else 10 end' 2>/dev/null) || n=10
  [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -ge 0 ] || n=10
  printf '%s\n' "$n"
}
# short_review_state_read prints the factory-wide short review state as one JSON line and returns 0.
# A missing state file is fresh zero state. A state file that exists but cannot be read, is empty,
# is not valid JSON, is not an object, or has a field of the wrong type returns 1 with
# SHORT_REVIEW_STATE_ERROR set, and leaves the file bytes unchanged. The state folder and file are
# never repaired here.
SHORT_REVIEW_STATE_ERROR=""
short_review_state_read() {
  SHORT_REVIEW_STATE_ERROR=""
  local dir="$SF/state" file="$SF/state/short-review.json"
  if [ ! -d "$dir" ] || [ ! -r "$dir" ] || [ ! -x "$dir" ]; then
    SHORT_REVIEW_STATE_ERROR="state folder unreadable"
    return 1
  fi
  if [ ! -e "$file" ]; then
    printf '%s\n' '{"shortReviewsUsed":0,"missesTotal":0,"sameMisses":{},"stopped":false,"stoppedReason":null,"stoppedAt":null,"scopes":[]}'
    return 0
  fi
  if [ ! -f "$file" ] || [ ! -r "$file" ] || [ ! -s "$file" ]; then
    SHORT_REVIEW_STATE_ERROR="state file unreadable or empty"
    return 1
  fi
  if ! jq -e 'type=="object"
    and ((.shortReviewsUsed|type)=="number") and .shortReviewsUsed==(.shortReviewsUsed|floor) and .shortReviewsUsed>=0
    and ((.missesTotal|type)=="number") and .missesTotal==(.missesTotal|floor) and .missesTotal>=0
    and ((.sameMisses|type)=="object")
    and ((.stopped|type)=="boolean")
    and ((.scopes|type)=="array")
    and ((has("pendingReports")|not) or ((.pendingReports|type)=="array"
      and all(.pendingReports[]; (type=="object")
        and ((.key|type)=="string") and ((.kind|type)=="string") and ((.file|type)=="string"))))' "$file" >/dev/null 2>&1; then
    SHORT_REVIEW_STATE_ERROR="state file malformed"
    return 1
  fi
  if ! jq -c '.' "$file" 2>/dev/null; then
    SHORT_REVIEW_STATE_ERROR="state file unreadable"
    return 1
  fi
}
short_review_state_write() {
  local json=$1 dir="$SF/state" tmp
  mkdir -p "$dir" 2>/dev/null || return 1
  [ -d "$dir" ] && [ -r "$dir" ] && [ -w "$dir" ] || return 1
  tmp=$(mktemp "$dir/.short-review.json.XXXXXX" 2>/dev/null) || return 1
  if printf '%s\n' "$json" > "$tmp" && mv -f "$tmp" "$dir/short-review.json"; then
    return 0
  fi
  rm -f "$tmp" 2>/dev/null || true
  return 1
}
SHORT_REVIEW_LOCK_OWNER=""
short_review_lock() {
  local d="$SF/state/short-review.lock" i=0 tries=${SHORT_REVIEW_LOCK_TRIES:-100} pid since ep now mtime
  case "$tries" in ''|*[!0-9]*|0) tries=100;; esac
  if [ -n "$SHORT_REVIEW_LOCK_OWNER" ] && [ -f "$d/owner.json" ] \
    && [ "$(jq -r '.owner // empty' "$d/owner.json" 2>/dev/null)" = "$SHORT_REVIEW_LOCK_OWNER" ]; then
    return 0
  fi
  mkdir -p "$SF/state" 2>/dev/null || return 1
  [ -d "$SF/state" ] && [ -r "$SF/state" ] && [ -w "$SF/state" ] && [ -x "$SF/state" ] || return 1
  SHORT_REVIEW_LOCK_OWNER="short-review-$$-$(now_epoch)-${RANDOM:-0}"
  while [ "$i" -lt "$tries" ]; do
    if mkdir "$d" 2>/dev/null; then
      if printf '{"owner":"%s","since":"%s","pid":%s}\n' "$SHORT_REVIEW_LOCK_OWNER" "$(date -u +%FT%TZ)" "$$" > "$d/owner.json" 2>/dev/null; then
        return 0
      fi
      rm -rf "$d" 2>/dev/null || true
      SHORT_REVIEW_LOCK_OWNER=""
      return 1
    fi
    if [ -d "$d" ]; then
      pid=$(jq -r 'if (.pid|type)=="number" and .pid==(.pid|floor) and .pid>0 then (.pid|tostring) elif (.holderPid|type)=="number" and .holderPid==(.holderPid|floor) and .holderPid>0 then (.holderPid|tostring) else empty end' "$d/owner.json" 2>/dev/null) || pid=""
      since=$(jq -r 'if (.since|type)=="string" then .since else "" end' "$d/owner.json" 2>/dev/null) || since=""
      if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then
        rm -rf "$d" 2>/dev/null || true
        continue
      fi
      ep=""
      if [ -n "$since" ]; then ep=$(iso_to_epoch "$since" 2>/dev/null) || ep=""; fi
      if [ -n "$ep" ]; then
        now=$(now_epoch)
        if [ $((now - ep)) -ge 300 ]; then
          rm -rf "$d" 2>/dev/null || true
          continue
        fi
      else
        mtime=$(date -r "$d" +%s 2>/dev/null) || mtime=""
        if [ -n "$mtime" ] && [ $(( $(now_epoch) - mtime )) -ge 10 ]; then
          rm -rf "$d" 2>/dev/null || true
          continue
        fi
      fi
    fi
    sleep 0.1 2>/dev/null || sleep 1
    i=$((i+1))
  done
  SHORT_REVIEW_LOCK_OWNER=""
  return 1
}
short_review_unlock() {
  local d="$SF/state/short-review.lock"
  [ -n "$SHORT_REVIEW_LOCK_OWNER" ] || return 0
  if [ -f "$d/owner.json" ] && [ "$(jq -r '.owner // empty' "$d/owner.json" 2>/dev/null)" = "$SHORT_REVIEW_LOCK_OWNER" ]; then
    rm -rf "$d" 2>/dev/null || true
  fi
  SHORT_REVIEW_LOCK_OWNER=""
}
# Journal for short review state changes that could not take the state lock. Entries live
# outside the lock in $SF/state/short-review-journal and are applied when the lock is free;
# while any entry is pending, short reviews stay full.
short_review_journal_dir() { printf '%s/short-review-journal' "$SF/state"; }
short_review_journal_pending() {
  local d f
  d=$(short_review_journal_dir)
  [ -d "$d" ] || return 1
  for f in "$d"/*.json; do
    [ -f "$f" ] && return 0
  done
  return 1
}
short_review_journal_add() { # JSON -> prints the entry path
  local json=$1 d tmp seq lockdir pid mtime i=0 entry withseq
  d=$(short_review_journal_dir)
  mkdir -p "$d" 2>/dev/null || return 1
  lockdir="$d/.seq.lock"
  while ! mkdir "$lockdir" 2>/dev/null; do
    pid=$(cat "$lockdir/pid" 2>/dev/null) || pid=""
    if [ -n "$pid" ] && ! kill -0 "$pid" 2>/dev/null; then
      rm -rf "$lockdir" 2>/dev/null || true
      continue
    fi
    mtime=$(date -r "$lockdir" +%s 2>/dev/null) || mtime=""
    if [ -n "$mtime" ] && [ $(( $(now_epoch) - mtime )) -ge 10 ]; then
      rm -rf "$lockdir" 2>/dev/null || true
      continue
    fi
    i=$((i + 1))
    if [ "$i" -ge 100 ]; then return 1; fi
    sleep 0.05 2>/dev/null || sleep 1
  done
  printf '%s\n' "$$" > "$lockdir/pid" 2>/dev/null || true
  seq=$(cat "$d/.seq" 2>/dev/null) || seq=0
  case "$seq" in ''|*[!0-9]*) seq=0;; esac
  seq=$((seq + 1))
  if ! printf '%s\n' "$seq" > "$d/.seq.tmp.$$" || ! mv -f "$d/.seq.tmp.$$" "$d/.seq"; then
    rm -f "$d/.seq.tmp.$$" 2>/dev/null || true
    rm -rf "$lockdir" 2>/dev/null || true
    return 1
  fi
  # Persist the creation sequence on the entry and in its zero-padded name so replay is in creation order.
  withseq=$(printf '%s' "$json" | jq -c --argjson seq "$seq" 'if type=="object" then .seq=$seq else error("entry must be an object") end' 2>/dev/null) || withseq=""
  if [ -z "$withseq" ]; then
    rm -rf "$lockdir" 2>/dev/null || true
    return 1
  fi
  entry=$(printf '%s/entry.%020d.json' "$d" "$seq")
  tmp=$(mktemp "$d/.entry.XXXXXX" 2>/dev/null) || { rm -rf "$lockdir" 2>/dev/null || true; return 1; }
  if printf '%s\n' "$withseq" > "$tmp" && mv -f "$tmp" "$entry"; then
    rm -rf "$lockdir" 2>/dev/null || true
    printf '%s\n' "$entry"
    return 0
  fi
  rm -f "$tmp" "$entry" 2>/dev/null || true
  rm -rf "$lockdir" 2>/dev/null || true
  return 1
}
short_review_stopped() {
  local st
  if ! st=$(short_review_state_read 2>/dev/null); then return 0; fi
  printf '%s' "$st" | jq -e '.stopped == true' >/dev/null 2>&1
}
# short_review_record_scope PR HEAD APPROVED_BASE PATHS_JSON [REPO]: append a scope the short review
# approved to the state file (the caller holds the lock when it already has one). A scope is keyed
# by repository and pull request so the same pull request number in another repository never collides.
short_review_record_scope() {
  local pr=$1 head=$2 base=$3 paths_json=${4:-[]} repo=${5:-${REPO_GH:-}} st new entry rc locked=0 now
  [ -n "$pr" ] && [ -n "$head" ] && [ -n "$base" ] || return 1
  if ! printf '%s' "$paths_json" | jq -e 'type=="array"' >/dev/null 2>&1; then paths_json='[]'; fi
  if [ -z "$SHORT_REVIEW_LOCK_OWNER" ]; then short_review_lock || return 1; locked=1; fi
  if ! st=$(short_review_state_read); then [ "$locked" = 1 ] && short_review_unlock; return 1; fi
  now=$(date -u +%FT%TZ)
  entry=$(jq -nc --arg repo "$repo" --arg pr "$pr" --arg head "$head" --arg base "$base" --argjson paths "$paths_json" --arg at "$now" \
    '{repo:$repo,pr:($pr|tonumber? // $pr),head:$head,approvedBase:$base,paths:$paths,at:$at}')
  new=$(printf '%s' "$st" | jq -c --argjson e "$entry" --arg repo "$repo" --arg pr "$pr" '
    .scopes = (((.scopes // []) | map(select(((.repo // "") != $repo) or (((.pr // "")|tostring) != $pr) or (.head // "") != $e.head or (.approvedBase // "") != $e.approvedBase))) + [$e])')
  if short_review_state_write "$new"; then rc=0; else rc=1; fi
  [ "$locked" = 1 ] && short_review_unlock
  return "$rc"
}
short_review_prune_scopes() { # PR [REPO]
  local pr=$1 repo=${2:-${REPO_GH:-}} st new rc locked=0
  [ -n "$pr" ] || return 0
  if [ -z "$SHORT_REVIEW_LOCK_OWNER" ]; then short_review_lock || return 1; locked=1; fi
  if [ ! -e "$SF/state/short-review.json" ]; then
    [ "$locked" = 1 ] && short_review_unlock
    return 0
  fi
  if ! st=$(short_review_state_read); then [ "$locked" = 1 ] && short_review_unlock; return 1; fi
  new=$(printf '%s' "$st" | jq -c --arg repo "$repo" --arg pr "$pr" '
    .scopes = [ (.scopes // [])[] | select(((.repo // "") != $repo) or (((.pr // "")|tostring) != $pr)) ]')
  if short_review_state_write "$new"; then rc=0; else rc=1; fi
  [ "$locked" = 1 ] && short_review_unlock
  return "$rc"
}
SHORT_REVIEW_LAST_STOPPED=0
# short_review_record_miss [NORMALIZED_FINDING_HASH...]: count one factory-wide miss event and
# each missed blocking finding hash. The second miss total, or the same finding twice, stops short reviews.
short_review_record_miss() {
  local st hashes_json new locked=0 now
  SHORT_REVIEW_LAST_STOPPED=0
  if [ -z "$SHORT_REVIEW_LOCK_OWNER" ]; then short_review_lock || return 1; locked=1; fi
  if ! st=$(short_review_state_read); then [ "$locked" = 1 ] && short_review_unlock; return 1; fi
  now=$(date -u +%FT%TZ)
  if [ "$#" -gt 0 ]; then
    hashes_json=$(printf '%s\n' "$@" | jq -R 'select(length>0)' | jq -sc 'unique')
  else
    hashes_json='[]'
  fi
  new=$(printf '%s' "$st" | jq -c --arg now "$now" --argjson hashes "$hashes_json" '
    .missesTotal = ((.missesTotal // 0) + 1)
    | .sameMisses = ((.sameMisses // {}) as $sm | reduce $hashes[] as $h ($sm; .[$h] = ((.[$h] // 0) + 1)))
    | (if (.stopped != true) and ((.missesTotal >= 2) or ([.sameMisses[] | select(. >= 2)] | length > 0)) then
         .stopped = true
         | .stoppedReason = (if ([.sameMisses[] | select(. >= 2)] | length > 0) then "same-finding-twice" else "two-misses" end)
         | .stoppedAt = $now
       else . end)')
  if short_review_state_write "$new"; then
    printf '%s' "$new" | jq -e '.stopped == true' >/dev/null 2>&1 && SHORT_REVIEW_LAST_STOPPED=1
    [ "$locked" = 1 ] && short_review_unlock
    return 0
  fi
  [ "$locked" = 1 ] && short_review_unlock
  return 1
}
# claim_pr_number FILE: the claim's pull request number, from .prNumber and then .reviewRounds.pr
# when the value is digits only; prints nothing when neither holds digits so callers keep their
# own fallback. bin/merge.sh writes .prNumber, while bin/findings.sh record writes .reviewRounds.pr
# at review, before any merge stage has run.
claim_pr_number() { # FILE
  local file=$1 pr
  pr=$(jq -r '
    def digits: if type == "number" and . >= 0 and . == floor then tostring
                elif type == "string" and test("^[0-9]+$") then .
                else "" end;
    ((.prNumber // null) | digits) as $a
    | if $a != "" then $a else (((.reviewRounds.pr // null) | digits)) end
  ' "$file" 2>/dev/null) || pr=""
  printf '%s\n' "$pr"
}
# fix_pr_number KEY FILE: the pull request a fix or root-cause step should use for KEY. Uses
# .prNumber when digits, otherwise the single open pull request for branch factory/KEY when the
# forge returns exactly one, and falls back to claim_pr_number when no single open pull request is
# found or the lookup fails, so a new open pull request is never shadowed by a closed one recorded
# in reviewRounds.pr.
fix_pr_number() { # KEY FILE
  local key=$1 file=$2 pr="" list rc count
  if [ -f "$file" ]; then
    pr=$(jq -r '
      def digits: if type == "number" and . >= 0 and . == floor then tostring
                  elif type == "string" and test("^[0-9]+$") then .
                  else "" end;
      (.prNumber // null) | digits' "$file" 2>/dev/null) || pr=""
  fi
  if [ -n "$pr" ]; then printf '%s\n' "$pr"; return 0; fi
  list=$(retry cr_list "$REPO_GH" number --head "factory/$key" --state open 2>/dev/null); rc=$?
  if [ "$rc" -eq 0 ] && printf '%s' "$list" | jq -e 'type=="array"' >/dev/null 2>&1; then
    count=$(printf '%s' "$list" | jq 'length' 2>/dev/null) || count=0
    if [ "$count" = 1 ]; then
      pr=$(printf '%s' "$list" | jq -r '.[0].number // empty' 2>/dev/null) || pr=""
      if [[ "$pr" =~ ^[0-9]+$ ]]; then printf '%s\n' "$pr"; return 0; fi
    fi
  fi
  if [ -f "$file" ]; then pr=$(claim_pr_number "$file" 2>/dev/null || true); fi
  printf '%s\n' "$pr"
}
# early_owner_choice_stop FILE: 0 when the claim stopped on an owner choice or a finding that is not
# converging below limits.maxReviewRounds while limits.autoExtraReviewRounds is above 0, so the owner
# question and STOP line use neutral wording.
early_owner_choice_stop() { # FILE
  local file=$1 reason cr limit auto
  reason=$(jq -r '.reviewRounds.stopReason // empty' "$file" 2>/dev/null) || return 1
  [ "$reason" = owner-choice ] || [ "$reason" = not-converging ] || return 1
  auto=$(max_auto_extra_review_rounds 2>/dev/null) || auto=0
  [[ "$auto" =~ ^[0-9]+$ ]] || auto=0
  [ "$auto" -gt 0 ] || return 1
  cr=$(jq -r '[.reviewRounds.rounds[]? | select(.verdict == "CHANGES_REQUESTED")] | length' "$file" 2>/dev/null) || return 1
  [[ "$cr" =~ ^[0-9]+$ ]] || return 1
  limit=$(policy '(.limits.maxReviewRounds // 3) as $n | if ($n|type)=="number" and $n==($n|floor) then (if $n < 1 then 1 else $n end) else 3 end' 2>/dev/null) || limit=3
  [[ "$limit" =~ ^[0-9]+$ ]] && [ "$limit" -ge 1 ] || limit=3
  [ "$cr" -lt "$limit" ]
}
# review_extra_round_record_ok FILE PR [LIMIT]: 0 when the claim's review record for PR allows
# an extra review round: readable, stop false, at least LIMIT changes-requested rounds, latest
# round changes-requested and an open finding from that latest round (LIMIT defaults to
# limits.maxReviewRounds). Reads the claim only, never the forge.
review_extra_round_record_ok() { # FILE PR [LIMIT]
  local file=$1 pr=$2 limit=${3:-}
  if [ -z "$limit" ]; then
    limit=$(policy '(.limits.maxReviewRounds // 3) as $n | if ($n|type)=="number" and $n==($n|floor) then (if $n < 1 then 1 else $n end) else 3 end' 2>/dev/null) || limit=3
    [[ "$limit" =~ ^[0-9]+$ ]] && [ "$limit" -ge 1 ] || limit=3
  fi
  jq -e --arg pr "$pr" --argjson limit "$limit" '
    (.reviewRounds|type)=="object"
    and ((.reviewRounds.pr // "")|tostring) == $pr
    and (.reviewRounds.stop == false)
    and ((.reviewRounds.rounds|type)=="array")
    and (.reviewRounds.rounds | length > 0)
    and (.reviewRounds.rounds | all(type == "object" and (.verdict|type) == "string"))
    and ([.reviewRounds.rounds[] | select(.verdict == "CHANGES_REQUESTED")] | length >= $limit)
    and (.reviewRounds.rounds[-1].verdict == "CHANGES_REQUESTED")
    and ((.reviewRounds.findings|type)=="array")
    and (([.reviewRounds.rounds[] | select(.verdict == "CHANGES_REQUESTED")] | last | .round) as $latest
         | any(.reviewRounds.findings[]; type == "object" and .status == "open"
               and (if (((.rounds // []) | type) == "array") and (((.rounds // []) | length) > 0) then
                      (((.rounds // []) | index($latest)) != null) or .lastRound == $latest
                    elif .lastRound != null then .lastRound == $latest
                    elif .firstRound != null then .firstRound == $latest
                    else true end)))
  ' "$file" >/dev/null 2>&1
}
# review_extra_round_eligible FILE PR [LIMIT] [HANDLED_CR]: 0 when an extra review round may
# start: limits.autoExtraReviewRounds is above 0, the claim's review record for PR allows it,
# and no non-review blocker is present: no unresolved review thread, no outstanding
# changes-requested review from someone other than the factory account, no conflict with the
# base branch, no stale factory review or owner approval, and no failing or unreadable required
# checks. Any blocker read that cannot be read counts as a non-review blocker. With the key
# missing or 0 this makes no forge calls. bin/remediate.sh and bin/run.sh both call this
# judgement so they always agree.
review_extra_round_eligible() { # FILE PR [LIMIT] [HANDLED_CR]
  local file=$1 pr=$2 limit=${3:-} handled=${4:-} auto key raw rc lines mergeable ca_out ca_rc
  auto=$(max_auto_extra_review_rounds 2>/dev/null) || auto=0
  [[ "$auto" =~ ^[0-9]+$ ]] || auto=0
  [ "$auto" -gt 0 ] || return 1
  review_extra_round_record_ok "$file" "$pr" "$limit" || return 1
  key=$(basename "$(dirname "$file")")
  jq -e '.staleReviewPending != true' "$file" >/dev/null 2>&1 || return 1
  review_blockers_read "$file" "$pr" "$handled" || return 1
  [ "$REVIEW_THREADS" -eq 0 ] || return 1
  [ "$CR_UNHANDLED" -eq 0 ] || return 1
  raw=$(retry cr_view "$REPO_GH" "$pr" mergeable 2>/dev/null) || return 1
  mergeable=$(printf '%s' "$raw" | jq -r '.mergeable // empty' 2>/dev/null) || return 1
  case "$mergeable" in ''|unknown|conflict) return 1;; esac
  [ -n "$CHECKS_RE" ] && [[ "$REQUIRED_COUNT" =~ ^[1-9][0-9]*$ ]] || return 1
  raw=$(retry cr_checks "$REPO_GH" "$pr" 2>/dev/null); rc=$?
  [ "$rc" -eq 0 ] || return 1
  printf '%s' "$raw" | jq -e 'type=="array"' >/dev/null 2>&1 || return 1
  lines=$(printf '%s' "$raw" | checks_by_name 2>/dev/null) || return 1
  if printf '%s\n' "$lines" | grep -q $'^fail\t'; then return 1; fi
  ca_out=$("$SF/bin/clear-approval.sh" --dry "$key" "$pr" 2>&1); ca_rc=$?
  [ "$ca_rc" -eq 0 ] || return 1
  if printf '%s\n' "$ca_out" | grep -qE '^WOULD (void|clear) '; then return 1; fi
  return 0
}
# round_counter_field KIND: claim field holding the count for a round kind (real, clash or review).
round_counter_field() {
  case "$1" in
    clash) echo clashRounds;;
    review) echo extraReviewRounds;;
    *) echo attempts;;
  esac
}
# round_delta_field KIND: journal field for a round of this kind.
round_delta_field() {
  case "$1" in
    clash) echo clashRoundsDelta;;
    review) echo extraReviewRoundsDelta;;
    *) echo attemptsDelta;;
  esac
}
# rounds_used FILE KIND: used rounds of that kind, reading a missing field as 0.
rounds_used() {
  local file=$1 kind=${2:-real} field value
  field=$(round_counter_field "$kind")
  value=$(jq -r --arg f "$field" '.[$f] // 0' "$file" 2>/dev/null) || value=0
  case "$value" in ''|*[!0-9]*) value=0;; esac
  printf '%s\n' "$value"
}
# last_fix_round_kind FILE: the kind recorded for the last applied fix start (lastFixRoundKind),
# reading a missing or unknown record as real. bin/run.sh clears the record on every new fix
# start and bin/claimctl.sh and handback_check clear it where the counters reset, so a record
# left from an earlier start never stands for a later one.
last_fix_round_kind() {
  local file=$1 kind
  kind=$(jq -r 'if (.lastFixRoundKind // "") == "clash" then "clash" elif (.lastFixRoundKind // "") == "review" then "review" else "real" end' "$file" 2>/dev/null) || kind=real
  printf '%s\n' "$kind"
}
# finished_fix_round_kind FILE: clash or review only when the claim records that lastFixRoundKind for
# the fix dispatch currently recorded on it (lastFixRoundDispatch equals dispatchId and
# dispatchStage is fix); otherwise real, so a fix started another way or an older claim without
# the record counts as real.
finished_fix_round_kind() {
  local file=$1 kind
  kind=$(last_fix_round_kind "$file")
  if { [ "$kind" = clash ] || [ "$kind" = review ]; } && jq -e '(.dispatchId // "") != "" and (.dispatchStage // "") == "fix" and (.lastFixRoundDispatch // "") == .dispatchId' "$file" >/dev/null 2>&1; then
    printf '%s\n' "$kind"
  else
    printf 'real\n'
  fi
}
# hand_clash_round FILE REPO HEAD: 0 only for a hand-started fix after a proven clash, that is a claim
# whose dispatchStage is fix with neither lastFixRoundKind nor lastFixRoundDispatch recorded, a
# non-empty string clashCountedHead, and a current head that is clashCountedHead or descends from it
# (one read-only merge-base compare). Any other dispatchStage (a finished root-cause step, say), an
# unreadable or mismatching read returns 1, so an unproven case stays a real-problem round.
hand_clash_round() { # FILE REPO HEAD
  local file=$1 repo=$2 head=${3:-} counted mb
  [ -n "$head" ] || return 1
  jq -e '((.dispatchStage // "") == "fix") and ((.lastFixRoundKind // "") == "") and ((.lastFixRoundDispatch // "") == "")' "$file" >/dev/null 2>&1 || return 1
  counted=$(jq -r 'if (.clashCountedHead | type) == "string" then .clashCountedHead else "" end' "$file" 2>/dev/null) || return 1
  [ -n "$counted" ] || return 1
  mb=$(retry cr_merge_base "$repo" "$counted" "$head" 2>/dev/null) || return 1
  [ -n "$mb" ] && [ "$mb" = "$counted" ]
}
# count_round FILE KIND [CLEAR_CLASH_HEAD] [CLASH_HEAD] [SPEND_RECORD] [CURRENT_HEAD]: count one
# round of KIND in the claim's matching counter in one atomic write. Unless SPEND_RECORD=0, spend the
# finished round record (lastFixRoundKind and lastFixRoundDispatch) in that same write, so no later
# sweep can count that finished round again; a failed-start retry charge keeps the record so the same
# finished round still knows its kind on the next sweep. When CLASH_HEAD is non-empty on a clash
# round, record it in clashCountedHead. CLEAR_CLASH_HEAD=1 removes clashCountedHead; a real round
# keeps it only when CURRENT_HEAD is non-empty and equals the recorded head, so a transient read
# failure on the same proven head does not drop the proof, and removes it on any other or unreadable
# head so an old proof never covers a later unrelated fix.
count_round() { # FILE KIND [CLEAR_CLASH_HEAD] [CLASH_HEAD] [SPEND_RECORD] [CURRENT_HEAD]
  local file=$1 kind=${2:-real} clear=${3:-0} head=${4:-} spend=${5:-1} cur=${6:-} field
  field=$(round_counter_field "$kind")
  [[ "$clear" =~ ^[01]$ ]] || clear=0
  [[ "$spend" =~ ^[01]$ ]] || spend=1
  jq --arg f "$field" --arg k "$kind" --arg h "$head" --argjson clear "$clear" --argjson spend "$spend" --arg cur "$cur" '
    .[$f]=((.[$f]//0)+1)
    | (if $spend == 1 then del(.lastFixRoundKind, .lastFixRoundDispatch) else . end)
    | (if $k == "clash" and $h != "" then .clashCountedHead=$h
       elif $clear == 1 then del(.clashCountedHead)
       elif $k == "real" then
         (if $cur != "" and ((.clashCountedHead | type) == "string") and .clashCountedHead == $cur
          then . else del(.clashCountedHead) end)
       else . end)
  ' "$file" > "$file.tmp.$$" && mv "$file.tmp.$$" "$file"
}
# round_budget_ok FILE KIND [EXTRA_USED]: 0 when a round of KIND may start, 1 when its own limit is
# reached. A real round is gated only by limits.maxRemediationAttempts, a clash round only by
# limits.maxClashRounds, a review round only by limits.autoExtraReviewRounds. Sets ROUND_LIMIT_KEY,
# ROUND_USED and ROUND_MAX for the caller.
round_budget_ok() { # FILE KIND [EXTRA_USED]
  local file=$1 kind=${2:-real} extra=${3:-0} used max key
  [[ "$extra" =~ ^[0-9]+$ ]] || extra=0
  used=$(rounds_used "$file" "$kind")
  used=$((used + extra))
  if [ "$kind" = clash ]; then
    key=limits.maxClashRounds
    max=$(max_clash_rounds)
  elif [ "$kind" = review ]; then
    key=limits.autoExtraReviewRounds
    max=$(max_auto_extra_review_rounds)
  else
    key=limits.maxRemediationAttempts
    max=$(max_remediation_attempts)
  fi
  # shellcheck disable=SC2034 # read by callers for the owner question, log line and dry run text
  ROUND_LIMIT_KEY=$key
  # shellcheck disable=SC2034 # read by callers for the owner question, log line and dry run text
  ROUND_USED=$used
  # shellcheck disable=SC2034 # read by callers for the owner question, log line and dry run text
  ROUND_MAX=$max
  [ "$used" -lt "$max" ]
}
# review_rounds_real FILE PR [HEAD]: 0 when the claim's review record makes a base branch conflict
# count as a real-problem round, 1 when the conflict can be a clash-only round. For PR, a malformed
# or unreadable review record stays real, and another pull request's record stays a clash. An empty
# rounds list with an open blocking finding stays real; when the last recorded round is APPROVED,
# earlier open findings are superseded and the round is a clash. Otherwise a finding with status
# open and blocking true makes the round real; closed findings and open non-blocking findings do
# not. A claim without reviewRounds keeps the earlier behaviour, except that a recorded factory
# CHANGES_REQUESTED verdict on the current HEAD (reviewApproved false and reviewPostedHead equal to
# HEAD) counts as real when HEAD is known.
review_rounds_real() { # FILE PR [HEAD]
  local file=$1 pr=$2 head=${3:-} verdict
  verdict=$(jq -r --arg pr "$pr" --arg head "$head" '
    def valid_finding: type == "object" and (.status | type) == "string" and (.blocking | type) == "boolean";
    def valid_round: type == "object" and (.verdict | type) == "string";
    if (has("reviewRounds") | not) or (.reviewRounds == null) then
      (if $head != "" and (.reviewApproved == false) and ((.reviewPostedHead // "") == $head)
       then "real" else "clash" end)
    elif (.reviewRounds | type) != "object" then "real"
    elif ((.reviewRounds.pr // "") | tostring) != $pr then "clash"
    elif ((.reviewRounds.rounds | type) != "array") then "real"
    elif ((.reviewRounds.findings | type) != "array") then "real"
    elif ((.reviewRounds.findings | all(valid_finding)) | not) then "real"
    elif ((.reviewRounds.rounds | all(valid_round)) | not) then "real"
    elif ((.reviewRounds.rounds | length) == 0) and (.reviewRounds.findings | any(.status == "open" and .blocking == true)) then "real"
    elif ((.reviewRounds.rounds | length) > 0) and (.reviewRounds.rounds[-1].verdict == "APPROVED") then "clash"
    elif (.reviewRounds.findings | any(.status == "open" and .blocking == true)) then "real"
    else "clash" end
  ' "$file" 2>/dev/null) || verdict=real
  [ "$verdict" = "real" ]
}
# review_blockers_read FILE PR [HANDLED_CR_OVERRIDE]: read the forge blockers bin/remediate.sh acts on for PR:
# unresolved review threads and an outstanding changes-requested review from someone other than the factory account.
# Sets REVIEW_THREADS, CR_UNHANDLED, CR_BLOCKED_BY and CR_TOKENS. HANDLED_CR_OVERRIDE, when non-empty, replaces the
# claim's handledChangesRequested list. Returns 0 when both reads succeed, 2 when the unresolved threads cannot be
# read and 3 when the latest reviews or the signed-in account cannot be read.
review_blockers_read() { # FILE PR [HANDLED_CR_OVERRIDE]
  local file=$1 pr=$2 handled_override=${3:-} thr thrrc revs revrc me cr_json handled_cr cr_rev cr_token
  REVIEW_THREADS=0; CR_UNHANDLED=0; CR_BLOCKED_BY=""; CR_TOKENS=""
  thr=$(retry cr_unresolved_threads "$REPO_GH" "$pr" 2>/dev/null); thrrc=$?
  if [ "$thrrc" -ne 0 ] || ! [[ "$thr" =~ ^[0-9]+$ ]]; then return 2; fi
  REVIEW_THREADS=$thr
  revs=$(retry cr_latest_reviews "$REPO_GH" "$pr" 2>/dev/null); revrc=$?
  [ "$revrc" -eq 0 ] || return 3
  [ -z "$revs" ] && return 0
  if ! printf '%s' "$revs" | jq -e 'type=="array"' >/dev/null 2>&1; then return 3; fi
  if [ "$(printf '%s' "$revs" | jq 'length' 2>/dev/null)" = 0 ]; then return 0; fi
  me=$(retry cr_whoami "$REPO_GH" 2>/dev/null) || return 3
  [ -n "$me" ] || return 3
  cr_json=$(printf '%s' "$revs" | jq -c --arg me "$me" '[.[] | select(.state=="CHANGES_REQUESTED" and .login!=$me)] | sort_by(.login, (.at // ""), (.id // ""))' 2>/dev/null) || return 3
  CR_BLOCKED_BY=$(printf '%s' "$cr_json" | jq -r 'map(.login) | unique | join(", ")' 2>/dev/null) || return 3
  if [ -n "$CR_BLOCKED_BY" ]; then
    if [ -n "$handled_override" ]; then handled_cr="$handled_override"; else handled_cr=$(jq -r '.handledChangesRequested // empty' "$file" 2>/dev/null); fi
    while IFS= read -r cr_rev; do
      [ -n "$cr_rev" ] || continue
      cr_token=$(printf '%s' "$cr_rev" | jq -c '{login, state, at: (.at // ""), id: (.id // "")}' | shasum -a 256 | cut -c1-16)
      CR_TOKENS="$CR_TOKENS $cr_token"
      case " $handled_cr " in *" $cr_token "*) ;; *) CR_UNHANDLED=1;; esac
    done < <(printf '%s' "$cr_json" | jq -c '.[]')
  fi
  return 0
}
# True (0) when worker-show JSON says the dispatch no longer exists: ok false with error.code
# dispatch_not_found, the response real worker-show writes before exiting 1 for a gone worker.
worker_show_missing() { # JSON
  [ -n "$1" ] || return 1
  printf '%s' "$1" | jq -e '.ok == false and .error.code == "dispatch_not_found"' >/dev/null 2>&1
}
# One-shot reuse slot for worker_show_fields, filled by worker_probe_chain when the watchdog has
# already read the latest dispatch in a handover chain, so a release that follows does not spend
# one more worker-show call on the same dispatch. Cleared between claims and once the gate reuses
# the chain probe, so refreshed reads on the stop path still reach Orca as they did before.
SF_WS_REUSE_DISPATCH=""
SF_WS_REUSE_JSON=""
SF_WS_REUSE_RC=0
SF_WS_REUSE_LEFT=0
worker_show_reuse_clear() {
  SF_WS_REUSE_DISPATCH=""
  SF_WS_REUSE_JSON=""
  SF_WS_REUSE_RC=0
  SF_WS_REUSE_LEFT=0
}
# Read one worker through worker-show --json --full and fill the WORKER_* variables from both
# the full shape (worker.state/stage, projection.stage.detail/activity, projection.resource.terminalState)
# and the concise shape. Succeeds (0) only when worker-show returns JSON with .ok true; a failed,
# empty or unreadable status query never reports a worker state. Sets WORKER_GONE=1 when
# worker_show_missing recognises a confirmed gone worker, so callers can tell gone from unreadable.
worker_show_fields() { # DISPATCH
  local o line rc=0
  WORKER_STATE=""; WORKER_STAGE=""; WORKER_DETAIL=""; WORKER_ACTIVITY=""
  WORKER_TERMINAL=""; WORKER_LIVENESS=""; WORKER_UPDATED=""; WORKER_COMPLETED=""; WORKER_PROGRESS=""
  WORKER_HANDED_ON=""
  WORKER_GONE=0
  [ -n "$1" ] || return 1
  if [ "$SF_WS_REUSE_LEFT" = 1 ] && [ "$SF_WS_REUSE_DISPATCH" = "$1" ]; then
    SF_WS_REUSE_LEFT=0
    o=$SF_WS_REUSE_JSON
    rc=$SF_WS_REUSE_RC
  else
    o=$(orca orchestration worker-show --dispatch "$1" --json --full 2>/dev/null) || rc=$?
  fi
  if [ -n "$o" ] && worker_show_missing "$o"; then
    WORKER_GONE=1
    return 1
  fi
  [ "$rc" -eq 0 ] || return 1
  [ -n "$o" ] || return 1
  printf '%s' "$o" | jq -e '.ok == true and (.result | type == "object")' >/dev/null 2>&1 || return 1
  line=$(printf '%s' "$o" | jq -r '
    [ (.result.worker.state // .result.state // ""),
      (.result.worker.stage // .result.stage // ""),
      (.result.projection.stage.detail // .result.stage // ""),
      (.result.projection.stage.activity // .result.activity // ""),
      (.result.projection.resource.terminalState // .result.terminalResource.releaseState // .result.terminalState // ""),
      (.result.projection.liveness.verdict // .result.liveness // ""),
      (.result.worker.updatedAt // ""),
      (.result.dispatch.completedAt // ""),
      (.result.dispatch.progressUpdatedAt // ""),
      (.result.handedOnTo // "")
    ] | map(if . == null then "" else tostring end) | join("|")' 2>/dev/null) || return 1
  IFS='|' read -r WORKER_STATE WORKER_STAGE WORKER_DETAIL WORKER_ACTIVITY WORKER_TERMINAL WORKER_LIVENESS WORKER_UPDATED WORKER_COMPLETED WORKER_PROGRESS WORKER_HANDED_ON <<< "$line"
  return 0
}
# True when the values from worker_show_fields describe a settled worker. Real Orca reports
# succeeded/failed as worker state succeeded/failed with worker stage settled and detail settled,
# and a stopped worker as state stopped with stage/detail process_stopped.
worker_state_settled() {
  case "$WORKER_STATE" in succeeded|failed|stopped|abandoned) return 0;; esac
  case "$WORKER_STAGE" in settled|process_stopped|released) return 0;; esac
  case "$WORKER_DETAIL" in settled|process_stopped|released) return 0;; esac
  return 1
}
# True when DISPATCH names a worker that has not settled yet.
worker_live() { # DISPATCH -> 0 if worker is still running
  worker_show_fields "$1" || return 1
  ! worker_state_settled
}
# Cap on handedOnTo hops a chain reader follows, so a loop cannot hang a sweep.
SF_HANDOVER_MAX_STEPS=${SF_HANDOVER_MAX_STEPS:-5}
# Follow result.handedOnTo from DISPATCH to the latest dispatch, using worker_show_fields for each
# hop and keeping a space-separated list of ids already visited. Sets SF_CHAIN_DISPATCH to the
# last id read and leaves the WORKER_* variables describing it. Returns 0 when the latest dispatch
# was read (a confirmed-gone dispatch ends the walk as a terminal one), 1 when a read failed, and
# 2 when an id repeats or the hop cap is passed. Never exits.
worker_chain_fields() { # DISPATCH
  local D=$1 VISITED="" HOPS=0
  SF_CHAIN_DISPATCH=$1
  SF_CHAIN_HOPS=0
  while [ -n "$D" ]; do
    case " $VISITED " in *" $D "*) return 2;; esac
    VISITED="$VISITED $D"
    SF_CHAIN_DISPATCH=$D
    if ! worker_show_fields "$D"; then
      if [ "$WORKER_GONE" = 1 ]; then return 0; fi
      return 1
    fi
    [ -n "$WORKER_HANDED_ON" ] || return 0
    HOPS=$((HOPS + 1))
    SF_CHAIN_HOPS=$HOPS
    [ "$HOPS" -le "$SF_HANDOVER_MAX_STEPS" ] || return 2
    D=$WORKER_HANDED_ON
  done
  return 0
}
# True (0) when TARGET appears after DISPATCH in its handedOnTo chain, so TARGET is a later step
# of a recorded chain rather than a new worker. Returns 1 otherwise, including when the chain
# cannot be read, loops or reaches the hop cap before TARGET. Never exits.
worker_chain_has_later() { # DISPATCH TARGET
  local D=$1 TARGET=$2 VISITED="" HOPS=0
  [ -n "$D" ] && [ -n "$TARGET" ] && [ "$D" != "$TARGET" ] || return 1
  while [ -n "$D" ]; do
    case " $VISITED " in *" $D "*) return 1;; esac
    VISITED="$VISITED $D"
    worker_show_fields "$D" || return 1
    [ -n "$WORKER_HANDED_ON" ] || return 1
    HOPS=$((HOPS + 1))
    [ "$HOPS" -le "$SF_HANDOVER_MAX_STEPS" ] || return 1
    D=$WORKER_HANDED_ON
    [ "$D" = "$TARGET" ] && return 0
  done
  return 1
}
# Follow result.handedOnTo from DISPATCH using worker_probe for each hop, leaving WORKER_STATUS,
# WORKER_ACTIVITY, WORKER_SILENT_MIN, WORKER_BG_WAIT and WORKER_DISPATCH_STATUS for the latest
# dispatch and SF_CHAIN_DISPATCH set to it. Returns 0 when the latest reply was readable (live,
# exited, or ok true with unknown liveness), 1 when a call failed or its reply could not be
# parsed, and 2 when an id repeats or the hop cap is passed. A readable reply whose liveness is
# unknown still follows handedOnTo when present; on the latest dispatch the unknown status is
# left to the caller's existing workerProbeFails path. Never exits.
worker_probe_chain() { # DISPATCH
  local D=$1 VISITED="" HOPS=0 RC=0 PRC=0
  SF_CHAIN_DISPATCH=$1
  SF_CHAIN_HOPS=0
  while [ -n "$D" ]; do
    case " $VISITED " in *" $D "*) RC=2; break;; esac
    VISITED="$VISITED $D"
    SF_CHAIN_DISPATCH=$D
    worker_probe "$D"; PRC=$?
    if [ "$PRC" != 0 ] && [ "${WORKER_PROBE_READABLE:-0}" != 1 ]; then RC=1; break; fi
    [ -n "$WORKER_HANDED_ON" ] || break
    HOPS=$((HOPS + 1))
    SF_CHAIN_HOPS=$HOPS
    if [ "$HOPS" -gt "$SF_HANDOVER_MAX_STEPS" ]; then RC=2; break; fi
    D=$WORKER_HANDED_ON
  done
  SF_WS_REUSE_DISPATCH=$SF_CHAIN_DISPATCH
  SF_WS_REUSE_JSON=$WORKER_RAW_JSON
  SF_WS_REUSE_RC=$WORKER_RAW_RC
  SF_WS_REUSE_LEFT=1
  return "$RC"
}
# Judge the latest dispatch in DISPATCH's handover chain. Returns 0 when the latest worker is
# live, 1 when it is confirmed settled (or there is no dispatch), and 2 when the chain could not
# be read (a failed read, a loop or the hop cap). Never exits.
worker_live_chain() { # DISPATCH
  local rc
  [ -n "$1" ] || return 1
  worker_chain_fields "$1"; rc=$?
  [ "$rc" = 0 ] || return 2
  if [ "$WORKER_GONE" = 1 ]; then return 1; fi
  if worker_state_settled; then return 1; fi
  return 0
}
# Record the latest dispatch id NEW on the claim when it still records OLD, under the caller's
# per-ticket claim lock. Writes dispatchId and, in the same write, moves lastFixRoundDispatch and
# fixStartPending.priorDispatchId from OLD to NEW when either still names OLD, so a handed-on fix
# round is not later read as real and a pending fix start is not charged when the claim has
# already moved to the handed-on dispatch; pending-updates journal entries that name OLD as
# lastFixRoundDispatch move too. Prints and logs one line, or prints a WOULD line and writes
# nothing when DRY is 1. Deliberately does not use set-stage: a handed-on dispatch owns no
# terminal of its own, and the stage the worker was started for does not change across a
# handover. Never exits.
claim_follow_dispatch() { # KEY OLD NEW DRY
  local K=$1 OLD=$2 NEW=$3 DRY=${4:-0} F CUR STAGE TMP PDIR J TMPJ
  [ -n "$NEW" ] || return 0
  [ "$NEW" != "$OLD" ] || return 0
  F="$(claim_dir "$K")/state.json"
  [ -f "$F" ] || return 1
  CUR=$(jq -r '.dispatchId // empty' "$F" 2>/dev/null) || return 1
  [ "$CUR" = "$OLD" ] || return 0
  STAGE=$(jq -r '.stage // ""' "$F" 2>/dev/null)
  if [ "$DRY" = 1 ]; then
    echo "WOULD record dispatch $NEW on $K for stage $STAGE (worker $OLD handed on)"
    return 0
  fi
  TMP="$F.tmp.$$"
  if ! jq --arg old "$OLD" --arg new "$NEW" '
    .dispatchId = $new
    | (if (.leadPending // "") == $old then .leadPending = $new | del(.leadReadyAt, .leadTakenAt, .leadTakenFor) else . end)
    | (if (.lastFixRoundDispatch // "") == $old then .lastFixRoundDispatch = $new else . end)
    | (if (.fixStartPending | type) == "object" and ((.fixStartPending.priorDispatchId // "") == $old)
       then .fixStartPending.priorDispatchId = $new else . end)
  ' "$F" > "$TMP" 2>/dev/null || ! mv "$TMP" "$F"; then
    rm -f "$TMP"
    return 1
  fi
  PDIR="$(claim_dir "$K")/pending-updates"
  if [ -d "$PDIR" ]; then
    for J in "$PDIR"/*.json; do
      [ -f "$J" ] || continue
      jq -e --arg old "$OLD" '(.set | type) == "object" and ((.set.lastFixRoundDispatch // "") == $old)' "$J" >/dev/null 2>&1 || continue
      TMPJ="$J.tmp.$$"
      if jq --arg old "$OLD" --arg new "$NEW" '
        if (.set | type) == "object" and ((.set.lastFixRoundDispatch // "") == $old)
        then .set.lastFixRoundDispatch = $new else . end
      ' "$J" > "$TMPJ" 2>/dev/null && mv "$TMPJ" "$J"; then
        :
      else
        rm -f "$TMPJ"
      fi
    done
  fi
  echo "followed $K: worker $OLD handed on to $NEW, recorded dispatch $NEW for stage $STAGE"
  log "$K" worker "followed handover from $OLD to $NEW, recorded dispatch $NEW for stage $STAGE"
  return 0
}
# start_mark_probe KEY: resolve a claim's startInProgress mark against Orca. Sets
# SF_START_PROBE to live, none or unreadable, SF_START_PROBE_DISPATCH to the live
# dispatch found in the claim's worktree, SF_START_PROBE_STAGE to the stage the mark names
# (the stage to adopt a live worker under, read here so every caller shares one place that
# reads it), and SF_START_PROBE_MARK to 1 when the claim carried a usable mark. Never exits.
# Every dispatch the claim already names (dispatchId, stoppedDispatchId, staleDispatchIds, and the
# legacy single-value staleDispatchId) is left out of the worker-list rows considered here:
# claimctl.sh set-stage always deletes the mark in the same write that records a dispatch, so a
# dispatch already named on the claim cannot be the one this mark is waiting for, however its own
# liveness reads right now. That matters because Orca's liveness verdict tracks the terminal, not
# the task: a worker whose turn ended keeps reading "live" while its terminal stays open, so the
# claim's already-recorded dispatch can still show up as a live row here even though it is done.
# Without this exclusion a live, already-recorded, merely-idle-with-an-open-terminal dispatch could
# be mistaken for the mark's own worker (dropping track of whichever other worker the mark is
# really for), or simply be the one live row found, in which case it would wrongly be adopted in
# the mark's stage instead of left alone. A known dispatch's own liveness or readability is never
# itself a reason to call the probe unreadable, exactly because it is excluded regardless of what
# it reads: only an unknown row's unreadable liveness, or a wholly unreadable list, does that.
start_mark_probe() { # KEY
  local key=$1 f w at st known out rc res verdict disp
  SF_START_PROBE=none
  SF_START_PROBE_DISPATCH=""
  SF_START_PROBE_STAGE=""
  SF_START_PROBE_MARK=0
  f="$(claim_dir "$key")/state.json"
  [ -f "$f" ] || return 0
  w=$(jq -r 'if (.startInProgress | type) == "object" and (.startInProgress.worktree | type) == "string" then .startInProgress.worktree else "" end' "$f" 2>/dev/null) || w=""
  at=$(jq -r 'if (.startInProgress | type) == "object" and (.startInProgress.at | type) == "string" then .startInProgress.at else "" end' "$f" 2>/dev/null) || at=""
  [ -n "$w" ] && [ -n "$at" ] || return 0
  SF_START_PROBE_MARK=1
  st=$(jq -r 'if (.startInProgress | type) == "object" and (.startInProgress.stage | type) == "string" and (.startInProgress.stage != "") then .startInProgress.stage else "" end' "$f" 2>/dev/null) || st=""
  if [ -z "$st" ]; then
    # No stage name to adopt a live worker under: treat exactly like an unreadable probe
    # (start nothing, keep the mark) instead of guessing from the claim's own stage.
    SF_START_PROBE=unreadable
    return 0
  fi
  SF_START_PROBE_STAGE=$st
  known=$(jq -c '((.staleDispatchIds // []) + (if (.staleDispatchId? // "") != "" then [.staleDispatchId] else [] end) + (if ((.dispatchId? // "") != "") then [.dispatchId] else [] end) + (if ((.stoppedDispatchId? // "") != "") then [.stoppedDispatchId] else [] end)) | unique' "$f" 2>/dev/null) || known=""
  case "$known" in ''|null) known="[]";; esac
  # Unset the caller chat session and caller terminal for this one read so Orca returns every Run instead of
  # only the Run bound to the calling terminal; a narrowed list can hide the worker.
  out=$(env -u ORCA_AGENT_SESSION_ID -u ORCA_TERMINAL_HANDLE orca orchestration worker-list --terminal-state active --json --limit 100 2>/dev/null); rc=$?
  if [ "$rc" -ne 0 ] || [ -z "$out" ]; then
    SF_START_PROBE=unreadable
    return 0
  fi
  res=$(printf '%s' "$out" | jq -r --arg w "$w" --argjson known "$known" '
    def ws_path:
      if type != "string" then ""
      elif index("::") != null then (split("::") | .[1:] | join("::"))
      else . end;
    if (type != "object") or (.ok != true) or ((.result | type) != "object") then "unreadable\t"
    elif (.result.scope.source // "") != "all" then "unreadable\t"
    elif .result.nextCursor != null then "unreadable\t"
    elif (.result.workers | type) != "array" then "unreadable\t"
    else
      (.result.workers | map(select((.workspace | ws_path) == $w))) as $own
      | ($own | map(select((.dispatchId // "") as $d | ($known | index($d)) == null))) as $other
      | if ($other | any((.liveness // "") != "live" and (.liveness // "") != "exited")) then "unreadable\t"
        elif ($other | any(.liveness == "live")) then
          ($other | map(select(.liveness == "live")) | .[0]) as $new
          | if (($new.dispatchId // "") | type) == "string" and ($new.dispatchId // "") != ""
            then "live\t\($new.dispatchId)"
            else "unreadable\t" end
        else "none\t" end
    end
  ' 2>/dev/null) || res=""
  case "$res" in
    *$'\t'*) ;;
    *) res="unreadable"$'\t';;
  esac
  verdict=${res%%$'\t'*}
  disp=${res#*$'\t'}
  case "$verdict" in
    live)
      SF_START_PROBE=live
      SF_START_PROBE_DISPATCH=$disp;;
    none)
      SF_START_PROBE=none;;
    *)
      SF_START_PROBE=unreadable;;
  esac
  return 0
}
# Shared guard for a caller whose own claimctl.sh set-stage or release would otherwise drop a
# startInProgress mark unconditionally (the same gap bin/merge.sh and bin/review-stage.sh start
# already guard against on their own): probe the mark first and print and log one line when it is
# live or unreadable, leaving SF_START_PROBE (and SF_START_PROBE_DISPATCH/STAGE on live) set for the
# caller same as a direct start_mark_probe call. Returns 0 clear to proceed, 1 live, 2 unreadable;
# the caller decides what "not touching the claim" means for it (exit, or continue a claim loop).
start_mark_guard() { # KEY CALLER_STAGE
  local key=$1 caller=$2
  start_mark_probe "$key"
  case "$SF_START_PROBE" in
    live)
      echo "start in progress for $key (live dispatch $SF_START_PROBE_DISPATCH for stage $SF_START_PROBE_STAGE); not touching the claim, retry next sweep"
      log "$key" "$caller" "start in progress (live dispatch $SF_START_PROBE_DISPATCH for stage $SF_START_PROBE_STAGE); not touching the claim"
      return 1;;
    unreadable)
      echo "start in progress for $key and Orca could not be read; not touching the claim, retry next sweep"
      log "$key" "$caller" "start in progress and Orca could not be read; not touching the claim"
      return 2;;
  esac
  return 0
}
# True only when worker-show succeeds and reports a settled worker. A failed, timed-out or
# unreadable status query is not confirmation that the worker stopped.
worker_settled() { # DISPATCH -> 0 only if confirmed settled
  worker_show_fields "$1" || return 1
  worker_state_settled
}
# 0 a worker is running for KEY, 1 none, 2 unreadable. Check the current dispatch and every
# stranded dispatch id (staleDispatchIds and the legacy single staleDispatchId); an id equal to
# stoppedDispatchId is skipped only when its read succeeded with a settled or confirmed-gone
# worker and it did not hand on, so a failed read fails closed instead of hiding the chain.
# Follows result.handedOnTo from each recorded dispatch to the latest dispatch with the shared
# worker_live_chain hop cap and loop check, so a worker that was given more to do still counts as
# running while its latest dispatch is live. Any unreadable status or chain fails closed, and sets
# SF_CLAIM_WORKER_CHAIN_UNREADABLE to 1 and SF_CLAIM_WORKER_CHAIN_DISPATCH to the recorded id
# whose chain failed when the unreadable verdict came from a chain rather than a plain
# single-dispatch read. Shared by bin/cleanup.sh and bin/finish.sh so both scripts gate a
# workspace or branch removal that rests on tree identity rather than ancestry on the same
# running-worker check.
SF_CLAIM_WORKER_CHAIN_UNREADABLE=0
SF_CLAIM_WORKER_CHAIN_DISPATCH=""
claim_worker_running() { # KEY
  local F STOPPED IDS D RC STOPPED_ID
  SF_CLAIM_WORKER_CHAIN_UNREADABLE=0
  SF_CLAIM_WORKER_CHAIN_DISPATCH=""
  F="$(claim_dir "$1")/state.json"
  [ -e "$F" ] || return 1
  [ -f "$F" ] || return 2
  STOPPED=$(jq -r '.stoppedDispatchId // empty' "$F" 2>/dev/null) || return 2
  IDS=$(jq -r '
    [(.dispatchId // ""), (.staleDispatchId // "")]
    + (if (.staleDispatchIds // null) == null then []
       elif (.staleDispatchIds | type) == "array" then .staleDispatchIds
       else error("malformed staleDispatchIds") end)
    | map(select(type == "string" and . != "")) | unique | .[]' "$F" 2>/dev/null) || return 2
  while IFS= read -r D; do
    [ -n "$D" ] || continue
    STOPPED_ID=0
    if [ "$STOPPED" = "$D" ]; then STOPPED_ID=1; fi
    worker_live_chain "$D"; RC=$?
    if [ "$STOPPED_ID" = 1 ]; then
      # An id equal to stoppedDispatchId is already stopped unless it handed on to a later
      # dispatch: claim release records the old settled dispatch as stopped right before
      # finish and cleanup run this gate, and the latest dispatch may still be live. A failed
      # read (RC 2) is not confirmation that it stopped and must fail closed with its chain.
      if [ "$RC" -eq 1 ] && [ "${SF_CHAIN_HOPS:-0}" -eq 0 ] && [ "${SF_CHAIN_DISPATCH:-}" = "$D" ]; then
        continue
      fi
    fi
    if [ "$RC" -eq 0 ]; then return 0; fi
    if [ "$RC" -eq 2 ] || [ "${WORKER_GONE:-0}" = 1 ]; then
      if [ "${SF_CHAIN_HOPS:-0}" -gt 0 ] || [ "${SF_CHAIN_DISPATCH:-}" != "$D" ]; then
        SF_CLAIM_WORKER_CHAIN_UNREADABLE=1
        SF_CLAIM_WORKER_CHAIN_DISPATCH=$D
      fi
      return 2
    fi
  done <<< "$IDS"
  return 1
}
# 0 an open change request exists on factory/KEY, 1 none, 2 the change request list for that
# branch could not be read or parsed. Same read and open-state test bin/cleanup.sh uses for its
# own change request check, shared here so bin/finish.sh can reuse it for a removal that rests
# on tree identity rather than ancestry.
change_request_open() { # KEY
  local key=$1 crs rc open
  crs=$(cr_list "$REPO_GH" number,state --head "factory/$key" --state all 2>/dev/null); rc=$?
  if [ $rc -ne 0 ] || ! printf '%s\n' "$crs" | jq -e 'type == "array"' >/dev/null 2>&1; then
    return 2
  fi
  open=$(printf '%s\n' "$crs" | jq -r '[.[] | select(((.state // "") | ascii_downcase) == "open")] | length' 2>/dev/null)
  [ -n "$open" ] || return 2
  [ "$open" = "0" ] && return 1
  return 0
}
# Normalize the timestamp shapes Orca returns (a space or T separator, optional fractional
# seconds and trailing Z) to %Y-%m-%dT%H:%M:%SZ and parse it as UTC epoch seconds.
ts_to_epoch() { # TIMESTAMP
  local t=${1// /T}
  [ -n "$t" ] || return 1
  t=$(printf '%s' "$t" | sed -E 's/\.[0-9]+(Z?)$/\1/')
  case "$t" in *Z) ;; *) t="${t}Z";; esac
  iso_to_epoch "$t"
}
# Return code from the close helpers when an idle-only check aborts because the refreshed
# worker is no longer idle (or its status can no longer be read). Callers skip it quietly.
SF_STOP_ABORTED=10
# True when worker_show_fields reports a live worker whose turn is finished.
worker_activity_idle() {
  case "$WORKER_ACTIVITY" in done|idle) return 0;; esac
  return 1
}
# Optional idle observation guard for the cleanup idle-only close path. When
# SF_IDLE_GUARD_MARKER names the claim's idle marker file for DISPATCH, a fresh worker-show
# whose WORKER_PROGRESS is newer than the marker resets the marker to that progress time and
# aborts the close with SF_STOP_ABORTED, so a worker that did more work after the observation
# is not stopped before a full idle interval from that work. Missing or unreadable progress is
# ignored. SF_IDLE_GUARD_RESET is 1 when a reset happened.
SF_IDLE_GUARD_MARKER=""
SF_IDLE_GUARD_RESET=0
idle_progress_guard() { # DISPATCH
  local D=$1 M=$SF_IDLE_GUARD_MARKER since prog tmp
  SF_IDLE_GUARD_RESET=0
  [ -n "$M" ] || return 0
  [ -f "$M" ] || return 0
  since=$(jq -r '.firstIdleAt // empty' "$M" 2>/dev/null) || return 0
  case "$since" in ''|*[!0-9]*) return 0;; esac
  [ -n "${WORKER_PROGRESS:-}" ] || return 0
  prog=$(ts_to_epoch "$WORKER_PROGRESS" 2>/dev/null) || return 0
  case "$prog" in ''|*[!0-9]*) return 0;; esac
  [ "$prog" -gt "$since" ] || return 0
  tmp="$M.tmp.$$"
  if printf '{"dispatchId":"%s","firstIdleAt":%s}\n' "$D" "$prog" > "$tmp" && mv "$tmp" "$M"; then
    SF_IDLE_GUARD_RESET=1
  else
    rm -f "$tmp"
  fi
  return "$SF_STOP_ABORTED"
}
# Call worker-release without a status precheck. Used by worker_release_terminal and by the
# watchdog fail-safe when worker-show is unreadable. A retained terminal means the user chose
# to keep it open: it is not an error to retry, so it is accepted as handled and recorded on
# the claim so later sweeps do not warn about it forever.
worker_release_call() { # DISPATCH
  local D=$1 OUT RC STATE
  OUT=$(orca orchestration worker-release --dispatch "$D" --json 2>/dev/null); RC=$?
  [ $RC -eq 0 ] || return 1
  [ -n "$OUT" ] || return 1
  printf '%s' "$OUT" | jq -e '.ok == true' >/dev/null 2>&1 || return 1
  STATE=$(printf '%s' "$OUT" | jq -r '.result.state // .state // empty' 2>/dev/null)
  case "$STATE" in released|already_released|retained) return 0;; *) return 1;; esac
}
# Release the terminal of a settled worker with worker-release, or confirm it is already
# released. A settled worker can still own a reclaimable terminal, and worker-stop on a
# settled dispatch only fences it (alreadySettled, processAction none) without closing that
# terminal, so release is the accurate action for a finished worker. Returns 0 when Orca
# confirms the terminal is released or retained by the user; release_pending, release_unknown
# or a failed call are not confirmation. With FAILSAFE=1 (the watchdog path), an unreadable
# refreshed status still tries the fail-safe stop; once STOPPED=1 reports worker-stop already
# ran, it only retries worker-release so a worker is never stopped twice.
worker_release_terminal() { # DISPATCH [FAILSAFE] [STOPPED]
  local D=$1 FAILSAFE=${2:-0} STOPPED=${3:-0}
  if ! worker_show_fields "$D"; then
    [ "$FAILSAFE" = 1 ] || return 1
    if [ "$STOPPED" = 1 ]; then worker_release_call "$D"; return $?; fi
    worker_stop_unstatused "$D"
    return $?
  fi
  if [ "$WORKER_TERMINAL" = released ]; then return 0; fi
  worker_state_settled || return 1
  worker_release_call "$D"
}
# Stop a live worker with worker-stop. If the worker settled while the stop ran, Orca reports
# alreadySettled without closing its terminal, so fall through to releasing that terminal.
# With IDLE_ONLY=1, re-read the status before stopping and abort (SF_STOP_ABORTED) when a worker
# that is still live is not idle; the watchdog (IDLE_ONLY=0) may still stop a working worker.
# With FAILSAFE=1 (watchdog only), a refreshed worker-show that becomes unreadable falls back
# to the fail-safe stop or, after worker-stop already ran, a direct release. Returns 0 only
# when Orca confirms the worker stopped or its terminal was released.
worker_stop_running() { # DISPATCH [IDLE_ONLY] [FAILSAFE]
  local D=$1 IDLE_ONLY=${2:-0} FAILSAFE=${3:-0} OUT RC STATE ALREADY PROC
  if ! worker_show_fields "$D"; then
    if [ "$IDLE_ONLY" = 1 ]; then return "$SF_STOP_ABORTED"; fi
    if [ "$FAILSAFE" = 1 ]; then worker_stop_unstatused "$D"; return $?; fi
    return 1
  fi
  if worker_state_settled; then
    if [ "$WORKER_TERMINAL" = released ]; then return 0; fi
    worker_release_terminal "$D" "$FAILSAFE" 0
    return $?
  fi
  if [ "$IDLE_ONLY" = 1 ]; then
    if ! worker_activity_idle; then return "$SF_STOP_ABORTED"; fi
    idle_progress_guard "$D" || return "$SF_STOP_ABORTED"
  fi
  OUT=$(orca orchestration worker-stop --dispatch "$D" --json 2>/dev/null); RC=$?
  [ $RC -eq 0 ] || return 1
  [ -n "$OUT" ] || return 1
  printf '%s' "$OUT" | jq -e '.ok == true' >/dev/null 2>&1 || return 1
  STATE=$(printf '%s' "$OUT" | jq -r '.result.state // .state // empty' 2>/dev/null)
  ALREADY=$(printf '%s' "$OUT" | jq -r '.result.alreadySettled // false' 2>/dev/null)
  if [ "$ALREADY" = true ]; then
    worker_release_terminal "$D" "$FAILSAFE" 1
    return $?
  fi
  PROC=$(printf '%s' "$OUT" | jq -r '.result.processAction // empty' 2>/dev/null)
  case "$STATE:$PROC" in
    stopped:closed_agent_terminal|stopped:closed_exited_terminal) return 0;;
    stopped:*)
      if ! worker_show_fields "$D"; then
        if [ "$IDLE_ONLY" = 1 ]; then return "$SF_STOP_ABORTED"; fi
        if [ "$FAILSAFE" = 1 ]; then worker_release_call "$D"; return $?; fi
        return 1
      fi
      if [ "$WORKER_TERMINAL" = released ]; then return 0; fi
      worker_state_settled || return 1
      worker_release_terminal "$D" "$FAILSAFE" 1;;
    *) return 1;;
  esac
}
# Close the worker of DISPATCH according to its real shape: release a settled worker's open
# terminal, or stop a live worker. With IDLE_ONLY=1, abort with SF_STOP_ABORTED when the
# refreshed worker is live and no longer reports done/idle activity. With FAILSAFE=1 (watchdog
# only), an unreadable refreshed status attempts the fail-safe stop. Returns 0 only when Orca
# confirms the terminal is released or retained.
worker_close_dispatch() { # DISPATCH [IDLE_ONLY] [FAILSAFE]
  local D=$1 IDLE_ONLY=${2:-0} FAILSAFE=${3:-0}
  SF_IDLE_GUARD_RESET=0
  if ! worker_show_fields "$D"; then
    if [ "$IDLE_ONLY" = 1 ]; then return "$SF_STOP_ABORTED"; fi
    if [ "$FAILSAFE" = 1 ]; then worker_stop_unstatused "$D"; return $?; fi
    return 1
  fi
  if worker_state_settled; then
    if [ "$WORKER_TERMINAL" = released ]; then return 0; fi
    worker_release_terminal "$D" "$FAILSAFE" 0
  else
    if [ "$IDLE_ONLY" = 1 ]; then
      if ! worker_activity_idle; then return "$SF_STOP_ABORTED"; fi
      idle_progress_guard "$D" || return "$SF_STOP_ABORTED"
    fi
    worker_stop_running "$D" "$IDLE_ONLY" "$FAILSAFE"
  fi
}
# Backwards-compatible name for callers that only need a confirmed closed worker.
stop_dispatch() { # DISPATCH [IDLE_ONLY]
  worker_close_dispatch "$1" "${2:-0}"
}
# Stop a worker when worker-show is unreadable. The watchdog releases a claim after this
# attempt, so it fails safe by still asking Orca to worker-stop instead of leaving a possibly
# working worker alive. If Orca reports the worker already settled, try a direct release.
worker_stop_unstatused() { # DISPATCH
  local D=$1 OUT RC STATE ALREADY PROC
  OUT=$(orca orchestration worker-stop --dispatch "$D" --json 2>/dev/null); RC=$?
  [ $RC -eq 0 ] || return 1
  [ -n "$OUT" ] || return 1
  printf '%s' "$OUT" | jq -e '.ok == true' >/dev/null 2>&1 || return 1
  STATE=$(printf '%s' "$OUT" | jq -r '.result.state // .state // empty' 2>/dev/null)
  ALREADY=$(printf '%s' "$OUT" | jq -r '.result.alreadySettled // false' 2>/dev/null)
  if [ "$ALREADY" = true ]; then
    worker_release_call "$D"
    return $?
  fi
  PROC=$(printf '%s' "$OUT" | jq -r '.result.processAction // empty' 2>/dev/null)
  case "$STATE:$PROC" in
    stopped:closed_agent_terminal|stopped:closed_exited_terminal) return 0;;
    stopped:*) worker_release_call "$D";;
    *) return 1;;
  esac
}
# Stop the stage worker recorded on a claim, at most once per dispatch. A settled worker is
# released through worker-release; a worker that has not reported stays alone at claim
# transitions unless ALLOW_LIVE is 1 (the idle sweep and watchdog). IDLE_ONLY=1 (the idle
# sweep and stranded-dispatch retry) also aborts quietly if a refreshed status shows the worker
# is live and no longer idle or unreadable; the watchdog uses ALLOW_LIVE=1 without IDLE_ONLY so
# it can still stop a working worker, and falls back to worker_stop_unstatused when either the
# first or a refreshed worker-show is unreadable (without stopping a worker twice). With
# EXPECTED_DISPATCH, only that dispatch is closed: when the claim names a
# different dispatch the call skips without touching it. On a confirmed stop or release
# (including a user-retained terminal) the claim records stoppedDispatchId and workerStoppedAt
# and one line is logged; a failed action logs a warning and records nothing so a later sweep
# can retry. Never fails its caller: stopping a worker must not break a release, a stage change
# or a merge.
stop_stage_worker() { # KEY REASON [ALLOW_LIVE] [IDLE_ONLY] [EXPECTED_DISPATCH]
  local K=$1 REASON=$2 ALLOW_LIVE=${3:-0} IDLE_ONLY=${4:-0} EXPECTED_D=${5:-} F D STOPPED NOW RC FAILSAFE=0
  STOP_STAGE_OUTCOME=""
  SF_IDLE_GUARD_RESET=0
  if [ "$ALLOW_LIVE" = 1 ] && [ "$IDLE_ONLY" != 1 ]; then FAILSAFE=1; fi
  F="$(claim_dir "$K")/state.json"
  [ -f "$F" ] || { STOP_STAGE_OUTCOME=skipped; return 0; }
  D=$(jq -r '.dispatchId // empty' "$F" 2>/dev/null) || { STOP_STAGE_OUTCOME=skipped; return 0; }
  [ -n "$D" ] || { STOP_STAGE_OUTCOME=skipped; return 0; }
  if [ -n "$EXPECTED_D" ] && [ "$D" != "$EXPECTED_D" ]; then
    STOP_STAGE_OUTCOME=skipped
    return 0
  fi
  STOPPED=$(jq -r '.stoppedDispatchId // empty' "$F" 2>/dev/null)
  [ "$STOPPED" != "$D" ] || { STOP_STAGE_OUTCOME=skipped; return 0; }
  if ! worker_show_fields "$D"; then
    if [ "$ALLOW_LIVE" = 1 ] && [ "$IDLE_ONLY" != 1 ]; then
      # Watchdog fail-safe: claim is about to be released, so still attempt the stop.
      if ! worker_stop_unstatused "$D"; then
        echo "WARNING: worker stop failed for $D ($REASON): status unreadable" >&2
        log "$K" worker "WARNING: worker stop failed for $D ($REASON): status unreadable"
        STOP_STAGE_OUTCOME=failed
        return 0
      fi
    elif [ "$ALLOW_LIVE" = 1 ]; then
      echo "WARNING: worker stop failed for $D ($REASON): status unreadable" >&2
      log "$K" worker "WARNING: worker stop failed for $D ($REASON): status unreadable"
      STOP_STAGE_OUTCOME=failed
      return 0
    else
      STOP_STAGE_OUTCOME=skipped
      return 0
    fi
  else
    if ! worker_state_settled; then
      if [ "$ALLOW_LIVE" != 1 ]; then STOP_STAGE_OUTCOME=skipped; return 0; fi
      if [ "$IDLE_ONLY" = 1 ]; then
        if ! worker_activity_idle; then STOP_STAGE_OUTCOME=aborted; return 0; fi
        if ! idle_progress_guard "$D"; then STOP_STAGE_OUTCOME=aborted; return 0; fi
      fi
    fi
    worker_close_dispatch "$D" "$IDLE_ONLY" "$FAILSAFE"; RC=$?
    if [ $RC -eq "$SF_STOP_ABORTED" ]; then STOP_STAGE_OUTCOME=aborted; return 0; fi
    if [ $RC -ne 0 ]; then
      echo "WARNING: worker stop failed for $D ($REASON)" >&2
      log "$K" worker "WARNING: worker stop failed for $D ($REASON)"
      STOP_STAGE_OUTCOME=failed
      return 0
    fi
  fi
  NOW=$(date -u +%FT%TZ)
  if ! { jq --arg d "$D" --arg t "$NOW" \
    'if (.dispatchId // "") == $d then .stoppedDispatchId=$d | .workerStoppedAt=$t else . end' "$F" > "$F.tmp.$$" \
    && mv "$F.tmp.$$" "$F"; }; then
    rm -f "$F.tmp.$$"
  fi
  log "$K" worker "stopped worker $D ($REASON)"
  STOP_STAGE_OUTCOME=stopped
  return 0
}
# Adds DISPATCH to the claim's staleDispatchIds array for a later retry, migrating any
# earlier single-value staleDispatchId field (written before this array existed) into the
# array at the same time. No-op when DISPATCH is empty or the claim file is missing.
add_stale_dispatch() { # KEY DISPATCH
  local K=$1 D=$2 F
  [ -n "$D" ] || return 0
  F="$(claim_dir "$K")/state.json"
  [ -f "$F" ] || return 0
  jq --arg d "$D" \
    '(((.staleDispatchIds // []) + (if (.staleDispatchId? // "") != "" then [.staleDispatchId] else [] end) + [$d]) | unique) as $ids
     | .staleDispatchIds = $ids | del(.staleDispatchId)' "$F" > "$F.tmp.$$" 2>/dev/null && mv "$F.tmp.$$" "$F"
}
# fix_open_snapshot KEY PR: read only. Print one JSON object with everything open on PR when a fix
# round starts: open finding ids, open thread count, unhandled change requests, base branch conflict,
# failed and still running required checks, the current head, and unreadable, the list of reads that
# failed (never reported as an empty list). A failed read is null for that field.
fix_open_snapshot() { # KEY PR
  local key=$1 pr=$2 file findings="[]" unread="" threads="null" change_requests="null"
  local mergeable="" conflict="null" head="" failed="null" running="null" pr_json="null"
  local raw rc lines cr_by=""
  file="$(claim_dir "$key")/state.json"
  if [ -f "$file" ]; then
    if jq -e 'type == "object"' "$file" >/dev/null 2>&1; then
      findings=$(jq -c --arg pr "$pr" '
        if $pr != "" and (.reviewRounds|type)=="object" and (((.reviewRounds.pr // "")|tostring)==$pr)
        then [.reviewRounds.findings[]? | select(type=="object" and .status=="open" and ((.id // "") | tostring | length) > 0) | (.id | tostring)]
        else [] end' "$file" 2>/dev/null) || { findings="null"; unread="$unread findings"; }
    else
      findings="null"
      unread="$unread findings"
    fi
  fi
  if [ -z "$pr" ]; then
    unread="$unread pull_request"
  else
    if [[ "$pr" =~ ^[0-9]+$ ]]; then pr_json=$pr; fi
    review_blockers_read "$file" "$pr"; rc=$?
    if [ "$rc" -eq 2 ]; then
      unread="$unread threads change_requests"
    else
      threads="$REVIEW_THREADS"
      cr_by="$CR_BLOCKED_BY"
      if [ "$rc" -ne 0 ]; then
        change_requests="null"
        unread="$unread change_requests"
      else
        change_requests="$CR_UNHANDLED"
      fi
    fi
    raw=$(retry cr_view "$REPO_GH" "$pr" mergeable 2>/dev/null); rc=$?
    if [ "$rc" -eq 0 ]; then
      mergeable=$(printf '%s' "$raw" | jq -r 'if (.mergeable|type)=="string" and (.mergeable|length)>0 then .mergeable else empty end' 2>/dev/null) || mergeable=""
    else
      mergeable=""
    fi
    if [ -n "$mergeable" ] && [ "$mergeable" != unknown ]; then
      if [ "$mergeable" = conflict ]; then conflict=true; else conflict=false; fi
    else
      mergeable=""
      conflict="null"
      unread="$unread mergeable"
    fi
    raw=$(retry cr_view "$REPO_GH" "$pr" headSha 2>/dev/null); rc=$?
    if [ "$rc" -eq 0 ]; then
      head=$(printf '%s' "$raw" | jq -r 'if (.headSha|type)=="string" and (.headSha|length)>0 then .headSha else empty end' 2>/dev/null) || head=""
    else
      head=""
    fi
    [ -n "$head" ] || unread="$unread head"
    if [ -z "$CHECKS_RE" ] || [[ ! "$REQUIRED_COUNT" =~ ^[1-9][0-9]*$ ]]; then
      unread="$unread checks"
    else
      raw=$(retry cr_checks "$REPO_GH" "$pr" 2>/dev/null); rc=$?
      if [ "$rc" -eq 3 ]; then
        failed='["the pipeline ended with no required check able to make progress"]'
        running="[]"
      elif [ "$rc" -ne 0 ] || ! printf '%s' "$raw" | jq -e 'type=="array"' >/dev/null 2>&1; then
        unread="$unread checks"
      elif ! lines=$(printf '%s' "$raw" | checks_by_name 2>/dev/null); then
        unread="$unread checks"
      else
        failed=$(printf '%s\n' "$lines" | jq -Rsc 'split("\n") | map(select(length > 0) | split("\t") | select(.[0] == "fail") | (.[1:] | join("\t")))' 2>/dev/null) || failed=""
        running=$(printf '%s\n' "$lines" | jq -Rsc 'split("\n") | map(select(length > 0) | split("\t") | select(.[0] == "pending" or .[0] == "queued") | (.[1:] | join("\t")))' 2>/dev/null) || running=""
        if [ -z "$failed" ] || [ -z "$running" ]; then
          failed="null"; running="null"; unread="$unread checks"
        fi
      fi
    fi
  fi
  jq -nc --argjson pr "$pr_json" --argjson findings "$findings" --argjson threads "$threads" \
    --argjson change_requests "$change_requests" --arg cr_by "$cr_by" --arg mergeable "$mergeable" --argjson conflict "$conflict" \
    --argjson failed_checks "$failed" --argjson running_checks "$running" --arg head "$head" --arg unread "$unread" '
    {pr:$pr, findings:$findings, threads:$threads, change_requests:$change_requests,
     change_requests_blocked_by:(if $cr_by == "" then null else $cr_by end),
     mergeable:(if $mergeable == "" then null else $mergeable end),
     conflict:$conflict,
     failed_checks:$failed_checks, running_checks:$running_checks,
     head:(if $head == "" then null else $head end),
     unreadable:($unread | split(" ") | map(select(length > 0)))}
  ' 2>/dev/null
}
# fix_round_cause FILE PR SNAPSHOT_FILE: print the one cause of this fix round, first match wins:
# conflict when fixStartPending.roundKind is clash; restart when the last recorded round for this PR
# has the same head and its dispatch is gone or settled without success; failed_check; review_finding;
# conflict; unknown when a snapshot read failed; restart otherwise.
fix_round_cause() { # FILE PR SNAPSHOT_FILE
  local file=$1 pr=$2 snap=$3 rk last lhead ldisp head rc chain_unread=0
  rk=$(jq -r 'if (.fixStartPending|type)=="object" then (.fixStartPending.roundKind // "") else "" end' "$file" 2>/dev/null) || rk=""
  if [ "$rk" = clash ]; then echo conflict; return 0; fi
  head=$(jq -r 'if (.head|type)=="string" then .head else empty end' "$snap" 2>/dev/null) || head=""
  last=$(jq -c --arg pr "$pr" '[.fixRounds[]? | select(type=="object" and (((.pr // "")|tostring) == $pr))] | last // empty' "$file" 2>/dev/null) || last=""
  if [ -n "$last" ] && [ -n "$head" ]; then
    lhead=$(printf '%s' "$last" | jq -r '.head // empty' 2>/dev/null) || lhead=""
    ldisp=$(printf '%s' "$last" | jq -r '.dispatch // empty' 2>/dev/null) || ldisp=""
    if [ -n "$ldisp" ] && [ "$lhead" = "$head" ]; then
      worker_chain_fields "$ldisp"; rc=$?
      if [ "$rc" -eq 0 ]; then
        if [ "${WORKER_GONE:-0}" = 1 ]; then echo restart; return 0; fi
        if worker_state_settled && [ "$WORKER_STATE" != succeeded ]; then echo restart; return 0; fi
      else
        chain_unread=1
      fi
    fi
  fi
  if ! jq -e 'type == "object"' "$snap" >/dev/null 2>&1; then echo unknown; return 0; fi
  if jq -e '((.failed_checks // []) | length) > 0' "$snap" >/dev/null 2>&1; then echo failed_check; return 0; fi
  if jq -e '((.findings // []) | length) > 0 or ((.threads // 0) > 0) or ((.change_requests // 0) > 0)' "$snap" >/dev/null 2>&1; then echo review_finding; return 0; fi
  if jq -e '.conflict == true' "$snap" >/dev/null 2>&1; then echo conflict; return 0; fi
  if [ "$chain_unread" = 1 ] || jq -e '((.unreadable // []) | length) > 0' "$snap" >/dev/null 2>&1; then echo unknown; return 0; fi
  echo restart
}
# record_round_start KEY STAGE DISPATCH: the caller holds the claim lock. It reads the values carried
# on startInProgress and does nothing when the dispatch is already recorded. Stage fix appends the
# round to fixRounds and logs one fix_round line; stage root-cause sets rootCause and logs one
# root_cause line.
record_round_start() { # KEY STAGE DISPATCH
  local key=$1 stage=$2 disp=${3:-} f pr cause head at
  [ -n "$disp" ] || return 0
  case "$stage" in fix|root-cause) ;; *) return 0;; esac
  f="$(claim_dir "$key")/state.json"
  [ -f "$f" ] || return 0
  jq -e '(.startInProgress | type) == "object"' "$f" >/dev/null 2>&1 || return 0
  pr=$(jq -r 'if (.startInProgress.pr // null) == null then "" else (.startInProgress.pr | tostring) end' "$f" 2>/dev/null) || pr=""
  cause=$(jq -r 'if (.startInProgress.cause | type) == "string" then .startInProgress.cause else "" end' "$f" 2>/dev/null) || cause=""
  head=$(jq -r 'if (.startInProgress.head | type) == "string" then .startInProgress.head else "" end' "$f" 2>/dev/null) || head=""
  at=$(date -u +%FT%TZ)
  if [ "$stage" = fix ]; then
    [ -n "$cause" ] || cause=unknown
    if jq -e --arg d "$disp" '(.fixRounds | type) == "array" and any(.fixRounds[]?; type=="object" and (.dispatch // "") == $d)' "$f" >/dev/null 2>&1; then
      return 0
    fi
    if jq --arg d "$disp" --arg c "$cause" --arg h "$head" --arg p "$pr" --arg at "$at" '
      (if (.fixRounds|type)=="array" then .fixRounds else [] end) as $rounds
      | (if ($p|test("^[0-9]+$")) then ($p|tonumber) else null end) as $prn
      | .fixRounds = ($rounds + [{pr:$prn, cause:$c, head:$h, dispatch:$d, at:$at}])
      | .updatedAt = $at' "$f" > "$f.tmp.$$" 2>/dev/null && mv "$f.tmp.$$" "$f"; then
      log "$key" fix "fix round recorded for PR ${pr:-unknown}" "$(jq -nc --arg cause "$cause" --arg pr "$pr" --arg dispatch "$disp" '{event:"fix_round",cause:$cause,pr:(if ($pr|test("^[0-9]+$")) then ($pr|tonumber) else null end),dispatch:$dispatch}')"
    else
      rm -f "$f.tmp.$$"
      return 1
    fi
    return 0
  fi
  if jq -e --arg d "$disp" '(.rootCause | type) == "object" and (.rootCause.dispatch // "") == $d' "$f" >/dev/null 2>&1; then
    return 0
  fi
  if jq --arg d "$disp" --arg p "$pr" --arg at "$at" '
    (if ($p|test("^[0-9]+$")) then ($p|tonumber) else null end) as $prn
    | (if (.rootCause|type)=="object" and (((.rootCause.pr // null)|tostring) == ($prn|tostring))
       then ((.rootCause.tries // 0) + 1) else 1 end) as $tries
    | .rootCause = {pr:$prn, tries:$tries, dispatch:$d, startedAt:$at}
    | .updatedAt = $at' "$f" > "$f.tmp.$$" 2>/dev/null && mv "$f.tmp.$$" "$f"; then
    log "$key" root-cause "root-cause step recorded for PR ${pr:-unknown}" "$(jq -nc --arg pr "$pr" --arg dispatch "$disp" '{event:"root_cause",pr:(if ($pr|test("^[0-9]+$")) then ($pr|tonumber) else null end),dispatch:$dispatch}')"
  else
    rm -f "$f.tmp.$$"
    return 1
  fi
}
# round_start_record_update WRITE_CLASH FIX_DISPATCH REVIEW_HEAD PR: print the journal update JSON
# for a started review round, shared by bin/remediate.sh and bin/review-stage.sh.
round_start_record_update() { # WRITE_CLASH FIX_DISPATCH REVIEW_HEAD PR
  local write_clash=${1:-0} disp=${2:-} head=${3:-} pr=${4:-}
  if [ "$write_clash" = 1 ]; then
    if [ -n "$disp" ]; then
      jq -nc --arg disp "$disp" --arg sh "$head" --arg spr "$pr" '
        {set: ({lastFixRoundKind:"clash", lastFixRoundDispatch:$disp}
               + (if $sh != "" then {staleReviewStartedHead:$sh, staleReviewStartedPr:$spr} else {} end)),
         del: ["clashCountedHead"]}'
    else
      jq -nc --arg sh "$head" --arg spr "$pr" '
        {set: ({lastFixRoundKind:"clash"}
               + (if $sh != "" then {staleReviewStartedHead:$sh, staleReviewStartedPr:$spr} else {} end)),
         del: ["clashCountedHead", "lastFixRoundDispatch"]}'
    fi
  else
    jq -nc --arg sh "$head" --arg spr "$pr" '
      {set: (if $sh != "" then {staleReviewStartedHead:$sh, staleReviewStartedPr:$spr} else {} end),
       del: ["clashCountedHead"]}'
  fi
}
# apply_round_start_record KEY [WRITE_CLASH] [FIX_DISPATCH] [REVIEW_HEAD] [PR]: the caller holds the
# per-ticket claim lock. Spends clashCountedHead once the review really started, records the head the
# review started for, and for a clash round keeps the clash kind and its dispatch on the claim.
apply_round_start_record() { # KEY [WRITE_CLASH] [FIX_DISPATCH] [REVIEW_HEAD] [PR]
  local k=$1 write_clash=${2:-0} disp=${3:-} head=${4:-} pr=${5:-} f
  f="$(claim_dir "$k")/state.json"
  [ -f "$f" ] || return 1
  if [ "$write_clash" = 1 ]; then
    jq --arg disp "$disp" --arg sh "$head" --arg spr "$pr" '
      del(.clashCountedHead)
      | .lastFixRoundKind="clash"
      | (if $disp != "" then .lastFixRoundDispatch=$disp else del(.lastFixRoundDispatch) end)
      | (if $sh != "" then .staleReviewStartedHead=$sh | .staleReviewStartedPr=(if $spr != "" then $spr else null end) else . end)
    ' "$f" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f"
  else
    jq --arg sh "$head" --arg spr "$pr" '
      del(.clashCountedHead)
      | (if $sh != "" then .staleReviewStartedHead=$sh | .staleReviewStartedPr=(if $spr != "" then $spr else null end) else . end)
    ' "$f" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f"
  fi
}
# set_round_start_pending KEY WRITE_CLASH FIX_DISPATCH REVIEW_HEAD PR: the caller holds the claim lock.
# Records the round start a session must apply after it starts a review-stage request, so a
# script-started bot review request leaves the same record as an in-sweep call.
set_round_start_pending() { # KEY WRITE_CLASH FIX_DISPATCH REVIEW_HEAD PR
  local k=$1 write_clash=${2:-0} disp=${3:-} head=${4:-} pr=${5:-} f at
  f="$(claim_dir "$k")/state.json"
  [ -f "$f" ] || return 1
  at=$(date -u +%FT%TZ)
  jq --arg wc "$write_clash" --arg disp "$disp" --arg sh "$head" --arg spr "$pr" --arg at "$at" '
    .roundStartPending = {
      head: $sh,
      pr: $spr,
      writeClash: ($wc == "1"),
      clashDispatch: $disp,
      at: $at
    }
  ' "$f" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f"
}
# apply_pending_round_start_record KEY PR ACTUAL_HEAD: the caller holds the claim lock. Applies the
# pending round start record when this review start matches its head and pull request, and drops it
# when the head moved or the record belongs to another pull request, leaving the clash proof untouched.
apply_pending_round_start_record() { # KEY PR ACTUAL_HEAD
  local k=$1 pr=$2 head=$3 f phead ppr pwc pdisp
  f="$(claim_dir "$k")/state.json"
  [ -f "$f" ] || return 0
  jq -e '(.roundStartPending | type) == "object"' "$f" >/dev/null 2>&1 || return 0
  phead=$(jq -r '.roundStartPending.head // empty' "$f" 2>/dev/null) || phead=""
  ppr=$(jq -r '.roundStartPending.pr // empty' "$f" 2>/dev/null) || ppr=""
  pwc=$(jq -r 'if .roundStartPending.writeClash == true then "1" else "0" end' "$f" 2>/dev/null) || pwc=0
  pdisp=$(jq -r '.roundStartPending.clashDispatch // empty' "$f" 2>/dev/null) || pdisp=""
  if [ -n "$phead" ] && [ "$phead" = "$head" ] && { [ -z "$ppr" ] || [ "$ppr" = "$pr" ]; }; then
    apply_round_start_record "$k" "$pwc" "$pdisp" "$phead" "$pr" || return 1
  fi
  jq 'del(.roundStartPending)' "$f" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f"
}
# root_cause_note_valid FILE: 0 when FILE is readable and has non-blank text under both
# "## Root cause" and "## Changed approach".
root_cause_note_valid() { # FILE
  local f=$1
  [ -f "$f" ] && [ -r "$f" ] || return 1
  awk '
    function trim(s) { gsub(/^[ \t\r]+|[ \t\r]+$/, "", s); return s }
    /^##[ \t]+Root cause[ \t]*\r?$/ { sec="root"; next }
    /^##[ \t]+Changed approach[ \t]*\r?$/ { sec="approach"; next }
    /^##[ \t]+/ { sec=""; next }
    { if (sec=="root" && trim($0) != "") root=1
      if (sec=="approach" && trim($0) != "") appr=1 }
    END { exit !(root && appr) }
  ' "$f"
}
# root_cause_state FILE PR CAUSE: print one word for the root-cause step on PR.
root_cause_state() { # FILE PR CAUSE
  local file=$1 pr=$2 cause=$3 dir key accepted candidate count disp rc tries
  if [ "$cause" = conflict ]; then echo not-due; return 0; fi
  count=$(jq -r --arg pr "$pr" '[.fixRounds[]? | select(type=="object" and (((.pr // "")|tostring) == $pr) and ((.cause // "") != "conflict"))] | length' "$file" 2>/dev/null) || count=0
  case "$count" in ''|*[!0-9]*) count=0;; esac
  if [ "$count" -lt 2 ]; then echo not-due; return 0; fi
  dir=$(dirname "$file"); key=$(basename "$dir")
  accepted="$dir/root-cause.md"
  if root_cause_note_valid "$accepted" && jq -e --arg pr "$pr" '(.rootCause|type)=="object" and (((.rootCause.pr // "")|tostring)==$pr)' "$file" >/dev/null 2>&1; then
    echo ready; return 0
  fi
  if ! jq -e --arg pr "$pr" '(.rootCause|type)=="object" and (((.rootCause.pr // "")|tostring)==$pr) and ((.rootCause.dispatch // "") != "")' "$file" >/dev/null 2>&1; then
    echo due; return 0
  fi
  disp=$(jq -r '.rootCause.dispatch' "$file" 2>/dev/null) || disp=""
  worker_chain_fields "$disp"; rc=$?
  if [ "$rc" -ne 0 ]; then echo busy; return 0; fi
  if [ "${WORKER_GONE:-0}" != 1 ] && ! worker_state_settled; then echo busy; return 0; fi
  candidate="$TMP/$key-root-cause.md"
  if root_cause_note_valid "$candidate"; then echo ready; return 0; fi
  tries=$(jq -r '.rootCause.tries // 0' "$file" 2>/dev/null) || tries=0
  case "$tries" in ''|*[!0-9]*) tries=0;; esac
  if [ "$tries" -ge 2 ]; then echo failed; return 0; fi
  echo due
}
# apply_fix_start_update KEY STAGE [DISPATCH]: apply, once, the round and review bookkeeping a confirmed fix
# start would have recorded (one clashRounds round for a clash start, one extraReviewRounds round for
# a review start, one attempts round for a real one, and the stale-review and changes-requested
# fields), read from the claim's fixStartPending field, but only when STAGE (the stage actually being
# confirmed or adopted) is fix: that field is bin/remediate.sh's own bookkeeping for a fix start, and
# applying it to an adopted dev, qa or review start instead would charge a round and write review
# records that belong to a different, unrelated fix attempt. fixStartPending.roundKind says whether
# the start is a clash, review or real round; it adds to clashRounds for a clash, to
# extraReviewRounds for a review round and to attempts for a real one, never more than one counter. A
# pending record without a round kind (an older claim) counts as a real round, so it adds to
# attempts. The applied start also records its kind in lastFixRoundKind, with lastFixRoundDispatch
# set to the dispatch recorded for this start (DISPATCH when given, the claim's current dispatchId
# otherwise), so a finished clash or review round can use its own limit and counter. bin/run.sh clears that record on every new fix start so
# a kind left from an earlier start never stands for a later one, and a fix started another way or
# an older claim without the record counts as real. For any other STAGE a leftover field is dropped
# instead, never applied. bin/remediate.sh writes fixStartPending before calling bin/run.sh for a
# fix worker, so the same bookkeeping can be applied here too when recover.sh, remediate.sh,
# watchdog.sh or run.sh later adopts a live fix-stage worker found for a startInProgress mark
# instead of bin/remediate.sh's own confirmed-start path; either way an adopted start ends with the
# same claim as a normal one. A no-op (returns 0) when there is nothing pending. Deletes the field
# once applied (or dropped), so it is never applied twice. The caller must already hold the
# per-ticket claim lock. Never exits.
apply_fix_start_update() { # KEY STAGE [DISPATCH]
  local key=$1 stage=$2 disp=${3:-} f
  f="$(claim_dir "$key")/state.json"
  [ -f "$f" ] || return 0
  record_round_start "$key" "$stage" "$disp" || true
  jq -e '(.fixStartPending | type) == "object"' "$f" >/dev/null 2>&1 || return 0
  if [ "$stage" != fix ]; then
    jq 'del(.fixStartPending)' "$f" > "$f.tmp.$$" 2>/dev/null && mv "$f.tmp.$$" "$f"
    return 0
  fi
  if [ -z "$disp" ]; then
    disp=$(jq -r '.dispatchId // empty' "$f" 2>/dev/null) || disp=""
  fi
  jq --arg disp "$disp" '
    .fixStartPending as $p
    | (($p.roundKind // $p.kind // "real")) as $rk
    | (if $rk == "clash" then "clash" elif $rk == "review" then "review" else "real" end) as $kind
    | (if $kind == "clash"
       then .clashRounds = ((.clashRounds // 0) + ($p.attemptsDelta // $p.clashRoundsDelta // 1))
       elif $kind == "review"
       then .extraReviewRounds = ((.extraReviewRounds // 0) + ($p.attemptsDelta // $p.extraReviewRoundsDelta // 1))
       else .attempts = ((.attempts // 0) + ($p.attemptsDelta // 1)) end)
    | .lastFixRoundKind = $kind
    | (if $kind == "review" then .extraReviewRetries = 0 else . end)
    | (if $disp != "" then .lastFixRoundDispatch = $disp else del(.lastFixRoundDispatch) end)
    | (if $kind == "real" then del(.clashCountedHead) else . end)
    | (if ($p.staleReviewPending // false) == true
       then .staleReviewPending = true
          | .pendingStaleReviewHead = ($p.pendingStaleReviewHead // null)
          | .pendingStaleReviewPr = ($p.pendingStaleReviewPr // null)
       else .staleReviewPending = false end)
    | del(.factoryReleaseReason)
    | (if (($p.pendingChangesRequested // "") != "")
       then .pendingChangesRequested = $p.pendingChangesRequested
          | .pendingChangesRequestedHead = ($p.pendingChangesRequestedHead // null)
          | .pendingChangesRequestedPr = ($p.pendingChangesRequestedPr // null)
       else . end)
    | del(.fixStartPending)
  ' "$f" > "$f.tmp.$$" 2>/dev/null && mv "$f.tmp.$$" "$f"
}
# clear_fix_start_update KEY: drop a pending fixStartPending without applying it, for a fix start
# that clearly failed, was never found live, or is handed off with no worker started. The caller
# must already hold the per-ticket claim lock. Never exits.
clear_fix_start_update() { # KEY
  local key=$1 f
  f="$(claim_dir "$key")/state.json"
  [ -f "$f" ] || return 0
  jq -e 'has("fixStartPending")' "$f" >/dev/null 2>&1 || return 0
  jq 'del(.fixStartPending)' "$f" > "$f.tmp.$$" 2>/dev/null && mv "$f.tmp.$$" "$f"
}
# Probe a worker for the watchdog gate. One worker-show --json --full call sets:
#   WORKER_STATUS          live, exited, unknown, or gone when DISPATCH is empty
#   WORKER_ACTIVITY        the reported activity word, or unknown
#   WORKER_SILENT_MIN      whole minutes since evidence.lastObservedAt, or empty when absent/unreadable
#   WORKER_BG_WAIT         1 when projection.stage.backgroundWait is a well formed non-empty wait, 0 otherwise
#   WORKER_DISPATCH_STATUS the dispatch status word (dispatched, completed, failed), or empty when absent/unreadable
#   WORKER_HANDED_ON       result.handedOnTo, or empty when null or absent
#   WORKER_PROBE_READABLE  1 when worker-show returned parseable JSON with ok true (live, exited or
#                          unknown liveness), 0 when the call failed or its reply could not be parsed
# Returns 0 only when the probe was readable (live or exited), 1 otherwise. Never exits.
worker_probe() { # DISPATCH
  WORKER_STATUS=gone; WORKER_ACTIVITY=unknown; WORKER_SILENT_MIN=; WORKER_BG_WAIT=0; WORKER_DISPATCH_STATUS=
  WORKER_HANDED_ON=""
  WORKER_PROBE_READABLE=0
  WORKER_RAW_JSON=""; WORKER_RAW_RC=0
  [ -n "$1" ] || return 1
  local o rc=0 parsed status activity silent dstatus bgwait handed readable now_ms
  o=$(orca orchestration worker-show --dispatch "$1" --json --full 2>/dev/null) || rc=$?
  WORKER_RAW_JSON=$o; WORKER_RAW_RC=$rc
  # worker-show exits 1 for a missing dispatch, with error.code dispatch_not_found in the JSON.
  # Read that response before rejecting a non-zero exit: a missing worker is gone, not unreadable.
  if [ "$rc" -ne 0 ] && worker_show_missing "$o"; then
    WORKER_STATUS=exited
    WORKER_PROBE_READABLE=1
    return 0
  fi
  if [ "$rc" -ne 0 ]; then WORKER_STATUS=unknown; return 1; fi
  now_ms=$(( $(now_epoch) * 1000 ))
  parsed=$(printf '%s' "$o" | jq -r --argjson now "$now_ms" '
    if .ok == false and .error.code == "dispatch_not_found" then "exited\tunknown\t-\t-\t-\t-\t1"
    elif .ok != true then "unknown\tunknown\t-\t-\t-\t-\t0"
    else
      ((.result.projection.liveness.verdict // (if (.result.liveness|type)=="object" then .result.liveness.verdict else .result.liveness end) // "") | if type=="string" then . else "" end) as $v
      | ((.result.projection.stage.activity // .result.activity // "") | if type=="string" then . else "" end) as $a
      | (.result.projection.evidence.lastObservedAt) as $obs
      | ((.result.dispatch.status // "") | if type=="string" then . else "" end) as $ds
      | (.result.projection.stage.backgroundWait) as $bw
      | ((.result.handedOnTo // "") | if type=="string" then . else "" end) as $ho
      | (if $v == "live" then "live"
         elif ($v == "exited" or $v == "stopped" or $v == "settled" or $v == "dead" or $v == "gone") then "exited"
         else "unknown" end) as $st
      | (if $a == "" then "unknown" else $a end) as $act
      | (if ($obs|type) == "number" then (((($now - $obs) / 60000) | floor) | if . < 0 then 0 else . end) else "" end) as $sil
      | (if (($bw|type) == "object"
            and (((($bw.commands|type) == "array")
                  and (($bw.commands | map(select((type == "string") and (length > 0))) | length) > 0))
                 or ((($bw.since|type) == "number") and ($bw.since > 0))))
           then "1" else "0" end) as $bg
      | [$st, $act, (if $sil == "" then "-" else ($sil|tostring) end), (if $ds == "" then "-" else $ds end), $bg, (if $ho == "" then "-" else $ho end), "1"] | @tsv
    end' 2>/dev/null) || { WORKER_STATUS=unknown; return 1; }
  [ -n "$parsed" ] || { WORKER_STATUS=unknown; return 1; }
  # Empty fields carry "-" because bash read with a whitespace IFS collapses consecutive tabs.
  IFS=$'\t' read -r status activity silent dstatus bgwait handed readable <<< "$parsed"
  [ "$silent" = "-" ] && silent=""
  [ "$dstatus" = "-" ] && dstatus=""
  [ "$handed" = "-" ] && handed=""
  WORKER_STATUS=${status:-unknown}
  WORKER_ACTIVITY=${activity:-unknown}
  WORKER_SILENT_MIN=$silent
  WORKER_BG_WAIT=${bgwait:-0}
  WORKER_DISPATCH_STATUS=$dstatus
  WORKER_HANDED_ON=$handed
  WORKER_PROBE_READABLE=${readable:-0}
  case "$WORKER_STATUS" in
    live|exited) return 0;;
    *) WORKER_STATUS=unknown; return 1;;
  esac
}
# stage_role STAGE: the models.<role> key for a stage name (empty for an unknown stage).
stage_role() {
  case $1 in
    claimed|triage) echo triage;;
    architect) echo architect;;
    spec) echo spec-validator;;
    dev) echo developer;;
    qa) echo qa-validator;;
    review) echo code-reviewer;;
    fix) echo pr-maintenance;;
    root-cause) echo escalation;;
  esac
}
# stage_model_field STAGE: claim field that records the model a stage worker started with (empty for other stages).
stage_model_field() {
  case $1 in
    dev) echo devModel;;
    qa) echo qaModel;;
    architect) echo architectModel;;
  esac
}
# builtin_model_family MODEL: built-in scoring model family (empty when unknown; never guessed).
builtin_model_family() {
  case $1 in
    claude-agent/*|claude/*|claude-*) echo claude;;
    opencode-go/deepseek*|deepseek*) echo deepseek;;
  esac
}
# builtin_judge_for FAMILY: built-in default judge model for a builder family (empty when none).
builtin_judge_for() {
  case $1 in
    deepseek) echo claude-agent/claude-sonnet-5;;
    claude) echo opencode-go/deepseek-v4.1-flash;;
  esac
}
# worker_agent_args MODEL: worker-start agent and model flags, one word per line.
# claude/<model> runs in Claude Code with the prefix stripped; every other id uses OpenCode.
worker_agent_args() {
  case $1 in
    claude/?*) printf '%s\n' --agent claude --model "${1#claude/}";;
    *) printf '%s\n' --agent opencode --model "$1";;
  esac
}
# model_candidates ROLE MODEL: models to try, in order, one per line, de-duplicated.
# The whole role list is used only when MODEL is its first entry; otherwise only MODEL.
model_candidates() {
  local role=$1 model=$2 first
  first=$(jq -r --arg r "$role" '.models[$r][0] // empty' "$POL" 2>/dev/null)
  if [ -n "$first" ] && [ "$first" = "$model" ]; then
    jq -r --arg r "$role" '.models[$r] // [] | .[] | select(type=="string" and length>0)' "$POL" 2>/dev/null | awk '!seen[$0]++'
  elif [ -n "$model" ]; then
    printf '%s\n' "$model"
  fi
}
# worker_start_kind OUTPUT RC: classify a worker-start response as started, error (a clear
# start failure safe to try the next model) or unknown (start nothing else). OUTPUT is the
# worker-start stdout only; stderr is kept separate for diagnostics.
# A .result.state receipt is read first. ready and starting are a live worker; failed is a
# clear start failure unless lastError reports a timeout; outcome_unknown and any other state
# are unknown. Without a receipt state, ok:true with a dispatchId is started, and a parseable
# ok:false response with a non-empty error code or message is a clear error unless it reports
# a timeout, outcome_unknown or runtime_unavailable. A model-id or agent error that contains
# the word unknown stays a clear error. Signal exits (128 or above) and empty, truncated or
# non-JSON output are unknown.
worker_start_kind() {
  local out=$1 rc=${2:-0}
  [ "$rc" -ge 128 ] && { echo unknown; return 0; }
  printf '%s' "$out" | jq -r '
    def low: if type == "string" then ascii_downcase else "" end;
    def tmo: test("timed out|timeout|outcome_unknown|turn_start_unobserved|runtime_unavailable");
    def tokens: [ .. | objects | to_entries[]
        | select(.key == "code" or .key == "state" or .key == "status" or .key == "outcome")
        | .value | low ] | any(. == "timeout" or . == "timed_out" or . == "outcome_unknown" or . == "runtime_unavailable"
          or test("(^|[_-])(timeout|timed_out|outcome_unknown|runtime_unavailable)($|[_-])"));
    def messages: [ .. | objects | .message? | low ] | any(test("timed out|timeout"));
    if type != "object" then "unknown"
    elif (.result | type) == "object" and (.result.state | type) == "string" then
      (.result.state | low) as $s
      | if $s == "ready" or $s == "starting" then
          (if (.result.dispatchId | type) == "string" and (.result.dispatchId | length) > 0 then "started" else "unknown" end)
        elif $s == "failed" then
          (if ((.result.lastError // "") | low | tmo) then "unknown" else "error" end)
        else "unknown" end
    elif .ok == true and (.result | type) == "object"
         and (.result.dispatchId | type) == "string" and (.result.dispatchId | length) > 0 then "started"
    elif .ok == false and (.error | type) == "object"
         and ((((.error.message? // "") | type) == "string" and ((.error.message? // "") | length) > 0)
              or (((.error.code? // "") | type) == "string" and ((.error.code? // "") | length) > 0)) then
      (if (tokens or messages) then "unknown" else "error" end)
    else "unknown" end
  ' 2>/dev/null || echo unknown
}
# start_rc_unknown RC: true when a bin/run.sh exit code means the start result is unknown and a
# worker may already be running: exit 7, or an exit by signal (128 or higher), where run.sh was
# killed before it could report or record anything. The caller must keep the claim active at its
# stage and start nothing else.
start_rc_unknown() {
  case $1 in ''|*[!0-9]*) return 1;; esac
  [ "$1" = 7 ] || [ "$1" -ge 128 ]
}
# start_failure_kind OUTPUT RC: error or unknown for a start that did not begin (started
# responses map to unknown here; bin/run.sh uses worker_start_kind to detect a started worker).
start_failure_kind() {
  local k
  k=$(worker_start_kind "$1" "${2:-0}")
  case $k in error|unknown) printf '%s\n' "$k";; *) echo unknown;; esac
}
# start_dispatch_id OUTPUT: .result.dispatchId when the response carries one.
start_dispatch_id() {
  printf '%s' "$1" | jq -r 'if type == "object" and (.result | type) == "object"
    and (.result.dispatchId | type) == "string" and (.result.dispatchId | length) > 0
    then .result.dispatchId else empty end' 2>/dev/null
}
# start_error_reason OUTPUT [STDERR]: first line of .result.lastError (a state receipt),
# .error.message or .error.code, falling back to the first non-empty line of stdout and then
# stderr, whitespace collapsed and cut to 200 characters, for the failure log line.
start_error_reason() {
  local out=$1 err=${2:-} msg
  msg=$(printf '%s' "$out" | jq -r '
    def firststr: if type == "string" and length > 0 then . else empty end;
    if type != "object" then empty
    elif (.result | type) == "object" and (.result.state | type) == "string" then
      ([(.result.lastError?), (.result.failedStage?), (.result.state?)] | map(firststr) | .[0] // empty)
    elif (.error | type) == "object" then
      ([(.error.message?), (.error.code?)] | map(firststr) | .[0] // empty)
    else empty end' 2>/dev/null | head -n 1 | tr -s '[:space:]' ' ' | sed -E 's/^ //; s/ $//')
  if [ -z "$msg" ]; then
    msg=$(printf '%s\n' "$out" | awk 'NF {print; exit}' | tr -s '[:space:]' ' ' | sed -E 's/^ //; s/ $//')
  fi
  if [ -z "$msg" ]; then
    msg=$(printf '%s\n' "$err" | awk 'NF {print; exit}' | tr -s '[:space:]' ' ' | sed -E 's/^ //; s/ $//')
  fi
  printf '%s' "$msg" | cut -c1-200
}
# start_outcome_note OUTPUT: recovery guidance or residual resources Orca reports for a
# session that may be left open, as one compact line for the log; empty when none.
start_outcome_note() {
  local out=$1 rec res note=""
  rec=$(printf '%s' "$out" | jq -r '
    if type == "object" and (.result | type) == "object" then
      ((.result.recovery // .result.next // "") | if type == "string" then . elif . == null then "" else tojson end)
    else "" end' 2>/dev/null | tr '\n' ' ' | tr -s '[:space:]' ' ' | sed -E 's/^ //; s/ $//' | cut -c1-240)
  res=$(printf '%s' "$out" | jq -r '
    if type == "object" and (.result | type) == "object" then
      ((.result.residualResources // []) | if type == "array" then map(if type == "string" then . else tojson end) | join(", ") else tojson end)
    else "" end' 2>/dev/null | tr '\n' ' ' | tr -s '[:space:]' ' ' | sed -E 's/^ //; s/ $//' | cut -c1-240)
  [ -n "$rec" ] && note="recovery: $rec"
  if [ -n "$res" ]; then note="${note:+$note; }residual resources: $res"; fi
  printf '%s' "$note"
}
lock_dir() {
  if [[ "$1" =~ ^pr-[0-9]+$ ]]; then
    printf '%s/pr-%s-%s\n' "$LOCKS" "$PROJECT_SLUG" "${1#pr-}"
  elif [ "$1" = merge-queue ]; then
    if [ -z "${PROJECT_SLUG:-}" ]; then
      echo "Set FACTORY_PROJECT to select the repository for the merge-queue lock" >&2
      return 2
    fi
    printf '%s/merge-queue-%s\n' "$LOCKS" "$PROJECT_SLUG"
  else
    printf '%s/%s\n' "$LOCKS" "$1"
  fi
}
# mkdir_lock DIR
# Create DIR, then decide the one winner with an exclusive create of DIR/token. On Linux a
# system mkdir can exit 0 for two processes creating the same directory at once, so the
# noclobber token is the lock. Returns 1 on failure and removes nothing, leaving any lock
# another process holds untouched.
mkdir_lock() {
  local d=$1
  mkdir "$d" 2>/dev/null || return 1
  ( set -C; : > "$d/token" ) 2>/dev/null || return 1
  return 0
}

. "$(dirname "${BASH_SOURCE[0]}")/projects.sh" || exit 2
# shellcheck source=bin/checks.sh
. "$(dirname "${BASH_SOURCE[0]}")/checks.sh" || exit 2
# claimctl.sh active --summary with no project selector sums each repository's summary
# into one global line: implementation slots and limits.maxHeldClaims are shared.
# With FACTORY_PROJECT set the single-project line is unchanged.
claim_summary_sweep() {
  local names project rc=0 out counts active held total_active=0 total_held=0 seen=0
  names=$(policy_projects) || exit 2
  [ -n "$names" ] || exit 0
  if [ "$names" = "${names%%$'\n'*}" ]; then
    FACTORY_PROJECT="$names"
    return 0
  fi
  while IFS= read -r project; do
    out=$(FACTORY_PROJECT="$project" bash "$0" "$@" </dev/null) || rc=$?
    counts=$(printf '%s\n' "$out" | awk -F'[ ,]+' '/^[0-9]+ active, [0-9]+ held$/{print $1, $3; exit}')
    [ -n "$counts" ] || continue
    seen=1
    read -r active held <<< "$counts"
    total_active=$((total_active + active))
    total_held=$((total_held + held))
  done < <(printf '%s\n' "$names")
  if [ "$seen" = 1 ] || [ "$rc" = 0 ]; then
    printf '%s active, %s held\n' "$total_active" "$total_held"
  fi
  exit "$rc"
}
case "${0##*/}" in
  lock.sh)
    # Only per-repository logical names need a project; show-dir judges an on-disk directory name directly.
    [ "${1:-}" = show-dir ] && return 0
    [[ "${2:-}" =~ ^(pr-[0-9]+|merge-queue)$ ]] || return 0;;
  with-check.sh) return 0;;
  approvals.sh|release-holds.sh|recover.sh|watchdog.sh|remediate.sh|idea-list.sh) sweep_projects "$@";;
  cleanup.sh)
    for _sf_arg in "$@"; do
      if [ "$_sf_arg" = "--pending" ]; then FACTORY_DEFER_PROJECT=1; break; fi
    done
    [ "${FACTORY_DEFER_PROJECT:-0}" = 1 ] || sweep_projects "$@"
    ;;
  claimctl.sh)
    if [ "${1:-}" = active ] && [ -z "${FACTORY_PROJECT:-}" ]; then
      _sf_summary=0
      for _sf_arg in "$@"; do [ "$_sf_arg" = --summary ] && _sf_summary=1; done
      [ "$_sf_summary" = 0 ] || claim_summary_sweep "$@"
    fi
    case "${1:-}" in active|held) sweep_projects "$@";; esac
    ;;
esac

sf_load_project() {
  if [ -z "${FACTORY_PROJECT:-}" ]; then
    FACTORY_PROJECT=$(jq -r '.repositories | select(length==1) | keys[0]' "$POL")
  fi
  export FACTORY_PROJECT
  if ! REPOSITORY_KEY=$(repository_key) || ! jq -e --arg p "$REPOSITORY_KEY" \
    '.repositories[$p]|type=="object"' "$POL" >/dev/null; then
    echo "Set FACTORY_PROJECT to an eligible Linear project name in the policy" >&2
    return 2
  fi
  # Test hooks (never set in production): FACTORY_REPO_GH, FACTORY_CHECKS_RE, FACTORY_ALLOW_NO_CHECKS, DRY_MERGE, FACTORY_POLICY.
  # Forge layer (bin/forge.sh): "forge" is optional per repository and defaults to "github", so existing policies are unchanged.
  FORGE="${FACTORY_FORGE:-$(repo_value '.forge // "github"')}"
  . "$(dirname "${BASH_SOURCE[0]}")/forge.sh" || return 2
  # REPO_GH is the forge-neutral repository identifier every cr_* call takes: an "owner/repo" slug for github, or the full
  # "https://<host>/<group[/sub]/project>" URL for gitlab (host strictly validated, since it is used in commands and URLs).
  if [ "$FORGE" = gitlab ]; then
    GITLAB_HOST=$(repo_value '.host // "gitlab.com"')
    GITLAB_PROJECT=$(repo_value '.project // empty')
    [[ "$GITLAB_HOST" =~ ^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$ ]] || { echo "Invalid GitLab host: $GITLAB_HOST" >&2; return 2; }
    [[ "$GITLAB_PROJECT" =~ ^[A-Za-z0-9_.-]+(/[A-Za-z0-9_.-]+)*$ ]] || { echo "Invalid GitLab project path: $GITLAB_PROJECT" >&2; return 2; }
    REPO_GH="${FACTORY_REPO_GH:-https://$GITLAB_HOST/$GITLAB_PROJECT}"
  else
    REPO_GH="${FACTORY_REPO_GH:-$(repo_value '.github')}"
  fi
  REPO_NAME=${REPO_GH##*/}
  # shellcheck disable=SC2034 # read by other scripts that source lib.sh
  CHECKS_RE="${FACTORY_CHECKS_RE:-$(repo_value '.checksRe // empty')}"
  # shellcheck disable=SC2034 # read by other scripts that source lib.sh
  REQUIRED_COUNT=$(repo_value '.requiredCheckCount // $policy.merge.requiredCheckCount // 2')
  # shellcheck disable=SC2034 # read by other scripts that source lib.sh
  BASE_BRANCH=$(repo_value '.baseBranch')
  CHECKOUT=$(repo_value '.path')
  CHECKOUT="${CHECKOUT/#\~/$HOME}"
  # shellcheck disable=SC2034 # read by other scripts that source lib.sh
  TEAM=$(repo_value '.team // $policy.linear.teams[0]')
  PROJECT_SLUG=$(repo_value '.slug // (if (.forge//"github")=="gitlab" then (.project|split("/")[-1]|ascii_downcase) else (.github|split("/")[-1]|ascii_downcase) end)')
  [[ "$PROJECT_SLUG" =~ ^[a-z0-9_][a-z0-9_.-]*$ ]] || { echo "Invalid project slug" >&2; return 2; }
  CLAIMS="$CLAIM_ROOT/$PROJECT_SLUG"
}
# The web URL for a change request: free for GitHub (always github.com, so no call is needed), fetched from the forge
# for GitLab (self-hosted hosts cannot be hardcoded). Never build a github.com or /pull/ URL by hand elsewhere.
change_request_url() { # NUMBER
  case "$FORGE" in
    github) echo "https://github.com/$REPO_GH/pull/$1";;
    *) cr_view "$REPO_GH" "$1" url | jq -r .url;;
  esac
}
if [ "${FACTORY_DEFER_PROJECT:-0}" != 1 ]; then
  sf_load_project || exit 2
fi

# A pre-upgrade claim belongs to its recorded repo, or to the original
# project if it predates the repo field. Never copy or count it twice.
claim_dir() {
  local old="$CLAIM_ROOT/$1" new="$CLAIMS/$1" owner
  if [ ! -d "$new" ] && [ -f "$old/state.json" ]; then
    owner=$(jq -r '.repo // empty' "$old/state.json")
    if [ "$owner" = "$REPO_GH" ] || { [ -z "$owner" ] && [ "$FACTORY_PROJECT" = "$(policy '.linear.projects[0]')" ]; }; then
      printf '%s\n' "$old"; return
    fi
  fi
  printf '%s\n' "$new"
}
# State an issue returns to when a claim is reset or released (first eligible state, Todo).
# shellcheck disable=SC2034 # read by other scripts that source lib.sh
RESET_STATE="$(jq -r '.linear.eligibleStates[0] // "Todo"' "$POL")"
[ "${FACTORY_DEFER_PROJECT:-0}" = 1 ] || [ "${FACTORY_READONLY:-0}" = 1 ] || mkdir -p "$CLAIMS" || exit 2
# Retry a command a few times, for transient GitHub or Linear network errors. Exit code 3 is never retried: it is
# cr_checks's own code (bin/forge-gitlab.sh's FG_CHECKS_FATAL) for a GitLab pipeline that has definitively ended with
# no jobs at all (most commonly, the account is not verified), a permanent result no amount of retrying will change;
# every other nonzero exit is retried exactly as before. Test hook: GH_TRY_FAST=1 (bin/merge.sh's own name for this,
# reused here) skips the sleeps.
retry() { local n=0 rc; until "$@"; do rc=$?; [ $rc -eq 3 ] && return 3; n=$((n+1)); [ $n -ge 4 ] && return 1; [ "${GH_TRY_FAST:-0}" = 1 ] || sleep 5; done; }
# merge_state_local WORKTREE BASE prints conflict|behind|clean|unknown from plain git, never a forge call,
# and never exits nonzero: the caller branches on the printed word only. Conflict wins over behind, matching
# GitHub reporting DIRTY over BEHIND. Any failed fetch, unresolvable ref or missing merge base is unknown; a
# merge-tree exit 2 or higher (including a git older than 2.38 without --write-tree) is unknown too.
merge_state_local() {
  local W=$1 B=$2 BASE_TIP HEAD_TIP MB rc
  retry git -C "$W" fetch -q origin "$B" >/dev/null 2>&1 || { printf 'unknown\n'; return 0; }
  BASE_TIP=$(git -C "$W" rev-parse --verify -q 'FETCH_HEAD^{commit}' 2>/dev/null) || { printf 'unknown\n'; return 0; }
  HEAD_TIP=$(git -C "$W" rev-parse --verify -q 'HEAD^{commit}' 2>/dev/null) || { printf 'unknown\n'; return 0; }
  MB=$(git -C "$W" merge-base "$BASE_TIP" "$HEAD_TIP" 2>/dev/null) || { printf 'unknown\n'; return 0; }
  [ -n "$MB" ] || { printf 'unknown\n'; return 0; }
  rc=0
  git -C "$W" merge-tree --write-tree "$BASE_TIP" "$HEAD_TIP" >/dev/null 2>&1 || rc=$?
  case "$rc" in
    0) if [ "$MB" != "$BASE_TIP" ]; then printf 'behind\n'; else printf 'clean\n'; fi;;
    1) printf 'conflict\n';;
    *) printf 'unknown\n';;
  esac
  return 0
}
# merge_state_pr_detail REPO NUMBER prints "<state> <source>", where state is the normalised forge mergeability
# (conflict|behind|clean|..., or unknown) and source is reported (the forge's own state), diff_base (GitLab behind
# derived from its diff base), ancestry (GitHub behind derived from the base branch tip) or unknown. merge_state_pr
# REPO NUMBER prints just the state. Both re-read up to three times with a 5 second pause while the value is unknown
# or unreadable. GH_TRY_FAST=1 skips the sleep. Never exits nonzero. Every reported state except conflict, behind and
# unknown is confirmed independently against the base branch on both forges: on GitLab a merge request using the merge
# commit method can report detailed_merge_status mergeable (or another single reason, such as draft_status) while its
# source branch is behind the target branch, so its diff base is compared with the target branch's current head (the
# same comparison forge_gitlab_update_from_base makes); on GitHub the current base branch tip must be contained in the
# pull request head (the merge base of the two equals the base branch tip). Conflict and reported behind keep priority
# and are returned without an ancestry read, so a failing supplemental read can never downgrade a definitive behind to
# unknown; an up to date ancestry returns other reported states unchanged except unstable and blocked, which become
# clean once ancestry confirms the branch is up to date (so a pull request whose required tests passed is not ranked as
# unknown just because an optional check is pending); an unreadable ancestry check for such a state becomes unknown,
# retried and then logged by the caller the same way as any other unreadable state.
merge_state_pr_detail() {
  local REPO=$1 NUM=$2 i=0 OUT ST ORIG FIELDS DB BASE TIP HEAD MB SRC=reported
  FIELDS=mergeable
  [ "$FORGE" = gitlab ] && FIELDS="mergeable,diffBaseSha,baseBranch"
  [ "$FORGE" = github ] && FIELDS="mergeable,baseBranch,headSha"
  while [ "$i" -lt 3 ]; do
    i=$((i+1))
    SRC=reported
    OUT=$(retry cr_view "$REPO" "$NUM" "$FIELDS" 2>/dev/null) || OUT=""
    ST=$(printf '%s\n' "$OUT" | jq -r '.mergeable // empty' 2>/dev/null) || ST=""
    case "$ST" in
      conflict|behind) printf '%s %s\n' "$ST" "$SRC"; return 0;;
      unknown|"")
        if [ "$i" -lt 3 ]; then [ "${GH_TRY_FAST:-0}" = 1 ] || sleep 5; fi
        continue;;
    esac
    ORIG=$ST
    BASE=$(printf '%s\n' "$OUT" | jq -r '.baseBranch // empty' 2>/dev/null) || BASE=""
    BASE=${BASE:-$BASE_BRANCH}
    if [ "$FORGE" = gitlab ]; then
      DB=$(printf '%s\n' "$OUT" | jq -r '.diffBaseSha // empty' 2>/dev/null) || DB=""
      TIP=""
      if [ -n "$DB" ] && [ -n "$BASE" ]; then
        TIP=$(cr_branch_tip "$REPO" "$BASE" 2>/dev/null) || TIP=""
      fi
      if [ -z "$DB" ] || [ -z "$BASE" ] || [ -z "$TIP" ]; then
        ST=unknown; SRC=unknown
      elif [ "$DB" != "$TIP" ]; then
        ST=behind; SRC=diff_base
      elif [ "$ORIG" = unstable ] || [ "$ORIG" = blocked ]; then
        ST=clean
      fi
    elif [ "$FORGE" = github ]; then
      HEAD=$(printf '%s\n' "$OUT" | jq -r '.headSha // empty' 2>/dev/null) || HEAD=""
      TIP=""
      if [ -n "$HEAD" ] && [ -n "$BASE" ]; then
        TIP=$(cr_branch_tip "$REPO" "$BASE" 2>/dev/null) || TIP=""
      fi
      MB=""
      if [ -n "$TIP" ] && [ -n "$HEAD" ]; then
        MB=$(cr_merge_base "$REPO" "$TIP" "$HEAD" 2>/dev/null) || MB=""
      fi
      if [ -z "$HEAD" ] || [ -z "$BASE" ] || [ -z "$TIP" ] || [ -z "$MB" ]; then
        ST=unknown; SRC=unknown
      elif [ "$MB" != "$TIP" ]; then
        ST=behind; SRC=ancestry
      elif [ "$ORIG" = unstable ] || [ "$ORIG" = blocked ]; then
        ST=clean
      fi
    fi
    case "$ST" in
      unknown|"")
        if [ "$i" -lt 3 ]; then [ "${GH_TRY_FAST:-0}" = 1 ] || sleep 5; fi;;
      *) printf '%s %s\n' "$ST" "$SRC"; return 0;;
    esac
  done
  printf 'unknown unknown\n'
  return 0
}
merge_state_pr() {
  local out
  out=$(merge_state_pr_detail "$@") || true
  printf '%s\n' "${out%% *}"
}
# refuse_if_unmergeable KEY STATE WHAT REMEDY [BEHIND_LOG] is the single mergeability decision point. Only a conflict
# refuses: it prints the remedy line, logs it and exits 2. behind prints its line, logs BEHIND_LOG when given or that
# it merges cleanly, and proceeds; unknown prints its line, logs it and proceeds. Every other state (clean, blocked,
# unstable, draft, has_hooks, ...) proceeds silently. REMEDY is the full one line message for the state.
refuse_if_unmergeable() {
  local K=$1 ST=$2 WHAT=$3 REMEDY=$4 BEHIND_LOG
  BEHIND_LOG=${5:-"behind the base but merges cleanly; proceeding to $WHAT"}
  case "$ST" in
    conflict)
      printf '%s\n' "$REMEDY"
      log "$K" mergeability "refused to $WHAT (state: conflict)"
      exit 2;;
    behind)
      printf '%s\n' "$REMEDY"
      log "$K" mergeability "$BEHIND_LOG";;
    unknown)
      printf '%s\n' "$REMEDY"
      log "$K" mergeability "mergeability unknown; proceeding to $WHAT";;
  esac
  return 0
}
# True when a Linear issue --comments response is a complete comment read: valid result and issue,
# an array of comments with string bodies, no partial or include errors, and no more pages or cap.
idea_comments_complete() { # JSON
  printf '%s' "$1" | jq -e '
    ((.result | type) == "object") and ((.result.issue | type) == "object")
    and ((.result.comments | type) == "array") and all(.result.comments[]; (.body | type) == "string")
    and ((.result.meta.partial // false) == false)
    and (((.result.meta.includeErrors // []) | length) == 0)
    and ((.result.meta.sections.comments.hasMore // false) == false)
    and ((.result.meta.sections.comments.capReached // false) == false)
  ' >/dev/null 2>&1
}
# Pick the newest factory-idea-revision:v1 comment in one shared place for approve-split,
# approve-project and revise: highest round first, then newest createdAt, then later index.
# Prints INDEX<TAB>ROUND<TAB>PLAN<TAB>TRUNCATED and returns 1 when no revision comment exists.
idea_newest_revision() { # JSON
  local out
  out=$(printf '%s' "$1" | jq -r '
    [.result.comments | to_entries[] | .key as $i | .value as $c
     | select((($c.body // "") | type) == "string")
     | select($c.body | startswith("<!-- factory-idea-revision:v1 "))
     | {i:$i,
        round: ((($c.body | split("\n")[0] | capture("round=(?<r>[0-9]+)").r)? // "0" | tonumber)),
        ts: (($c.createdAt // "") | tostring),
        plan: (if (($c.body | split("\n")[0]) | contains(" plan=ok ")) then "ok" else "none" end),
        truncated: (($c.bodyTruncated // false) == true)}]
    | sort_by([.round, .ts, .i]) | last // empty
    | [.i, .round, .plan, (if .truncated then "true" else "false" end)] | map(tostring) | join("\t")
  ' 2>/dev/null) || return 1
  [ -n "$out" ] || return 1
  printf '%s\n' "$out"
}
# Print true when an owner comment that is not factory text comes after the
# comment with id SEEN_ID in a Linear issue --comments response. Prints false
# when there is no newer owner comment or the seen comment cannot be found.
idea_owner_comment_after() { # JSON SEEN_ID
  printf '%s' "$1" | jq -r --arg seen "$2" '
    def authorof($c): ($c.user // $c.author // $c.creator // null);
    def is_factory($b):
      (($b | contains("<!-- factory-")) or
       ($b | startswith("Claimed by Software Factory (idea lane)")) or
       (($b | split("\n") | map(sub("\r$"; "") | sub("^[ \t]+|[ \t]+$"; "")) | map(select(length > 0)) | last // "") == "Authored by AI"));
    def owner_fields:
      .result.issue.assignee as $a
      | if ($a | type) == "object" then
          {id:(($a.id // "") | tostring), nm:(($a.displayName // $a.name // $a.login // "") | tostring), em:(($a.email // "") | tostring)}
        elif ($a | type) == "string" then {id:$a, nm:$a, em:$a}
        else {id:"", nm:"", em:""} end;
    def is_owner($c; $o):
      authorof($c) as $a
      | if $a == null then false
        elif ($a | type) == "object" then
          (($a.id? // "") | tostring) as $aid
          | (($a.displayName? // $a.name? // $a.login? // "") | tostring) as $anm
          | (($a.email? // "") | tostring) as $aem
          | if ($o.id | length) > 0 and ($aid | length) > 0 then $aid == $o.id
            elif ($o.nm | length) > 0 and ($anm | length) > 0 then $anm == $o.nm
            elif ($o.em | length) > 0 and ($aem | length) > 0 then $aem == $o.em
            else false end
        elif ($a | type) == "string" and ($a | length) > 0 then
          (($o.id | length) > 0 and $a == $o.id) or (($o.nm | length) > 0 and $a == $o.nm) or (($o.em | length) > 0 and $a == $o.em)
        else false end;
    owner_fields as $o
    | if ($o.id + $o.nm + $o.em) == "" then "false"
      else
        [.result.comments | to_entries[] | {c:.value, i:.key, ts:((.value.createdAt // "") | tostring)}] as $cs
        | ([$cs[] | select(((.c.id // "") | tostring) == $seen)] | last) as $sc
        | if $sc == null then "false"
          else (any($cs[]; ([.ts, .i] > [$sc.ts, $sc.i]) and is_owner(.c; $o) and (is_factory(.c.body) | not)) | tostring)
          end
      end
  ' 2>/dev/null
}
# True when a checklist line has the exact shape "- [ ] Title (size: XS|S|M|L) :: text"
# with a nonempty title and nonempty text after "::"; text that is only "[ops only]" is invalid.
idea_checklist_line_valid() { # LINE
  local line=$1 title text
  printf '%s\n' "$line" | grep -qE '^- \[ \] .+ \(size: (XS|S|M|L)\) :: .+' || return 1
  title=$(printf '%s\n' "$line" | sed -E 's/^- \[ \] (.*) \(size: (XS|S|M|L)\) :: .*/\1/')
  text=$(printf '%s\n' "$line" | sed -nE 's/^- \[ \] .+ \(size: (XS|S|M|L)\) :: (.*)$/\2/p')
  title=$(printf '%s' "$title" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
  text=$(printf '%s' "$text" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
  [ -n "$title" ] || return 1
  [ -n "$text" ] || return 1
  [ "$text" != "[ops only]" ] || return 1
  return 0
}
# Print true or false before each issue comment write, including retries after
# a lost response. An incomplete read must never be treated as a missing comment.
# A comment with bodyTruncated true only blocks when its returned body, dash
# normalized and without a trailing ellipsis, could be a prefix of the text to post.
issue_comment_present() {
  local issue found
  issue=$(retry orca linear issue "$1" --comments --json) || return 1
  idea_comments_complete "$issue" || return 1
  found=$(jq -r --arg body "$2" '
    def dash: gsub("[\u2013\u2014]"; "-");
    def cutellipsis:
      if endswith("...") then .[0:-3]
      elif endswith("\u2026") then .[0:-1]
      else . end;
    ($body | dash) as $sent
    | .result
    | if any(.comments[];
        ((.bodyTruncated // false) == true)
        and (((.body // "") | dash | cutellipsis) as $prefix | ($sent | startswith($prefix))))
      then error("truncated prefix")
      else any(.comments[];
        ((.bodyTruncated // false) != true)
        and ((.body | dash) == $sent or (.body | dash) == ($sent + "\n")))
      end' <<< "$issue") || return 1
  case "$found" in true|false) echo "$found";; *) return 1;; esac
}
# Backwards-compatible name for the idea lane callers.
idea_comment_present() { issue_comment_present "$@"; }
# Print the repo-relative paths listed in FACTORY_PLAN.md under the "## Files to change"
# heading, one per line inside a fenced code block. An unreadable file returns 1; a
# missing or empty block prints nothing and returns 0.
plan_files() { # [PLAN_FILE]
  local f="${1:-${FACTORY_PLAN_PATH:-FACTORY_PLAN.md}}"
  [ -f "$f" ] && [ -r "$f" ] || return 1
  awk '
    BEGIN { in_section = 0; in_fence = 0 }
    {
      line = $0
      sub(/\r$/, "", line)
      if (!in_fence && line ~ /^##[ \t]+Files to change[ \t]*$/) { in_section = 1; next }
      if (!in_fence && in_section && line ~ /^##[ \t]/) { in_section = 0; next }
      if (!in_section) next
      if (line ~ /^[ \t]*```/) { in_fence = !in_fence; next }
      if (in_fence) {
        gsub(/^[ \t]+|[ \t]+$/, "", line)
        if (line != "") print line
      }
    }
  ' "$f"
}
worktree_of() { ls -d "$HOME"/orca/workspaces/"$REPO_NAME"/"$(echo "$1" | tr A-Z a-z)"-* 2>/dev/null | head -1; }
# Never treat a branch tip as merged while it has commits that are not in the merged PR. Only the PR's
# recorded head (or the claim's last recorded head) proves those commits were merged. A missing or
# unreadable head fails safe by keeping the branch. READ_ONLY=1 proves a missing head in a throwaway bare
# git dir that alternates to the checkout's objects, so the checkout's object database and fetch metadata
# stay untouched; real runs keep fetching the head into the checkout.
branch_is_merged() { # TIP HEAD_SHA [READ_ONLY]
  local tip=$1 head=$2 read_only=${3:-0}
  [ -n "$tip" ] && [ -n "$head" ] || return 1
  [ "$tip" = "$head" ] && return 0
  if git -C "$CHECKOUT" cat-file -e "$head^{commit}" 2>/dev/null; then
    git -C "$CHECKOUT" merge-base --is-ancestor "$tip" "$head" >/dev/null 2>&1
    return $?
  fi
  if [ "$read_only" = 1 ]; then
    branch_is_merged_readonly "$tip" "$head"
    return $?
  fi
  git -C "$CHECKOUT" fetch -q origin "$head" >/dev/null 2>&1 || true
  git -C "$CHECKOUT" merge-base --is-ancestor "$tip" "$head" >/dev/null 2>&1
}
# Create a throwaway bare git dir that alternates to the checkout's objects, carry over the
# same transport and credential config keys, fetch HEAD_SHA, and print the directory path.
# The caller removes the directory. Returns 1 without printing on setup failure.
proof_fetch_gitdir() { # HEAD_SHA
  local head=$1 tmp objects url base entry key val
  [ -n "$head" ] || return 1
  base=${TMP:-${TMPDIR:-/tmp}}; base=${base%/}
  if [ ! -d "$base" ] || [ ! -w "$base" ]; then base=${TMPDIR:-/tmp}; base=${base%/}; fi
  tmp=$(mktemp -d "$base/ofs-merge-proof.XXXXXX") || return 1
  objects=$(git -C "$CHECKOUT" rev-parse --path-format=absolute --git-path objects 2>/dev/null) || { rm -rf "$tmp"; return 1; }
  url=$(git -C "$CHECKOUT" remote get-url origin 2>/dev/null) || { rm -rf "$tmp"; return 1; }
  if ! { git init -q --bare "$tmp" >/dev/null 2>&1 \
     && printf '%s\n' "$objects" > "$tmp/objects/info/alternates" 2>/dev/null \
     && git -C "$CHECKOUT" config --local --null --list > "$tmp/local-config" 2>/dev/null; }; then
    rm -rf "$tmp"
    return 1
  fi
  # The throwaway --git-dir does not read the checkout's local config, so carry over the
  # transport and authentication settings the fetch would otherwise lose.
  while IFS= read -r -d '' entry; do
    case "$entry" in
      *$'\n'*) key=${entry%%$'\n'*}; val=${entry#*$'\n'};;
      *) key=$entry; val=;;
    esac
    case "$key" in
      core.sshcommand|core.askpass|core.gitproxy|core.sshvariant|credential.*|http.*|url.*|remote.*.proxy|remote.*.proxyauthmethod|protocol.*)
        git --git-dir="$tmp" config --local --add "$key" "$val" >/dev/null 2>&1 || true;;
    esac
  done < "$tmp/local-config"
  rm -f "$tmp/local-config"
  ( cd "$CHECKOUT" 2>/dev/null && git --git-dir="$tmp" fetch -q "$url" "$head" >/dev/null 2>&1 ) || true
  printf '%s\n' "$tmp"
  return 0
}
branch_is_merged_readonly() { # TIP HEAD_SHA
  local tip=$1 head=$2 tmp rc
  tmp=$(proof_fetch_gitdir "$head") || return 1
  git --git-dir="$tmp" merge-base --is-ancestor "$tip" "$head" >/dev/null 2>&1
  rc=$?
  rm -rf "$tmp"
  return $rc
}
# True when TIP and HEAD_SHA resolve to the same tree object id in the checkout's object
# store, so their committed files are byte-identical even when HEAD_SHA is missing locally.
# READ_ONLY=1 proves a missing head through proof_fetch_gitdir without touching the
# checkout; a real run fetches the head. Any unresolved object returns 1, so callers hold.
trees_identical() { # TIP HEAD_SHA [READ_ONLY]
  local tip=$1 head=$2 read_only=${3:-0} tip_tree head_tree tmp
  [ -n "$tip" ] && [ -n "$head" ] || return 1
  tip_tree=$(git -C "$CHECKOUT" rev-parse --verify -q "$tip^{tree}" 2>/dev/null) || return 1
  [ -n "$tip_tree" ] || return 1
  if git -C "$CHECKOUT" cat-file -e "$head^{commit}" 2>/dev/null; then
    head_tree=$(git -C "$CHECKOUT" rev-parse --verify -q "$head^{tree}" 2>/dev/null) || return 1
  elif [ "$read_only" = 1 ]; then
    tmp=$(proof_fetch_gitdir "$head") || return 1
    head_tree=$(git --git-dir="$tmp" rev-parse --verify -q "$head^{tree}" 2>/dev/null) || head_tree=""
    rm -rf "$tmp"
    [ -n "$head_tree" ] || return 1
  else
    git -C "$CHECKOUT" fetch -q origin "$head" >/dev/null 2>&1 || true
    head_tree=$(git -C "$CHECKOUT" rev-parse --verify -q "$head^{tree}" 2>/dev/null) || return 1
  fi
  [ -n "$head_tree" ] && [ "$tip_tree" = "$head_tree" ]
}

# Merge mode for one ticket: policy merge.mode (auto or onApproval, default auto), overridden per ticket by the Linear
# labels merge.approval.ticketLabels.forceApproval (wins on conflict) and .forceAuto. If the labels cannot be read, fail safe to onApproval.
effective_mode() { # KEY
  local labels fa fo
  fa=$(jq -r '.merge.approval.ticketLabels.forceApproval // "merge-approval-required"' "$POL"); fo=$(jq -r '.merge.approval.ticketLabels.forceAuto // "auto-merge-ok"' "$POL")
  local out; out=$(retry orca linear issue "$1" --json 2>/dev/null)
  echo "$out" | jq -e '.result.issue.identifier' >/dev/null 2>&1 || { echo onApproval; return; }   # unreadable: fail safe
  labels=$(echo "$out" | jq -r '[.result.issue.labels[].name]|join(",")')
  case ",$labels," in *",$fa,"*) echo onApproval; return;; esac
  case ",$labels," in *",$fo,"*) echo auto; return;; esac
  repo_value '.mergeMode // $policy.merge.mode // "auto"'
}
# True only when the global switch AND this repository allow bot merges. A missing repository
# value follows the global switch; any unreadable or non-boolean value means no merge.
allow_bot_merge() {
  jq -e --arg p "$REPOSITORY_KEY" '
    .merge.allowBotMerge == true and
    (.repositories[$p] | type == "object" and ((has("allowBotMerge") | not) or .allowBotMerge == true))
  ' "$POL" >/dev/null 2>&1
}
# True when the global switch alone allows bot merges, ignoring a repository override (used to word the
# manual-merge message when a repository is set to false).
global_allow_bot_merge() { jq -e '.merge.allowBotMerge == true' "$POL" >/dev/null 2>&1; }
ensure_label() { # REPO NAME COLOR DESCRIPTION
  cr_label_list "$1" 2>/dev/null | grep -qx "$2" || cr_label_create "$1" "$2" "$3" "$4" >/dev/null 2>&1
}
approval_label() { jq -r '.merge.approval.approvedLabel // "merge-approved"' "$POL"; }
awaiting_label() { jq -r '.merge.approval.awaitingLabel // "awaiting-merge-approval"' "$POL"; }
# Effective merge.batch configuration for the current repository as JSON (repository override wins whole object), or empty.
batch_config() { repo_value '.batch // $policy.merge.batch // empty'; }
# True only when the effective merge.batch object has enabled true.
batch_enabled() {
  local cfg
  cfg=$(batch_config 2>/dev/null) || return 1
  [ -n "$cfg" ] && [ "$cfg" != null ] || return 1
  printf '%s' "$cfg" | jq -e 'type=="object" and .enabled==true' >/dev/null 2>&1
}
# batch_max_size CONFIG_JSON: print "<size> <status>" for a merge.batch object, the effective limit used by
# bin/merge-batch.sh: a valid integer maxSize at least 2 is "<n> set"; a missing maxSize is "5 missing"; any
# present but invalid value is "5 invalid". Both missing and invalid use the fallback of 5.
batch_max_size() {
  local cfg=${1:-} size status
  size=$(printf '%s' "$cfg" | jq -r 'if (.maxSize|type)=="number" and .maxSize>=2 and .maxSize==(.maxSize|floor) then (.maxSize|floor|tostring) else empty end' 2>/dev/null)
  if [ -n "$size" ]; then printf '%s set\n' "$size"; return 0; fi
  status=$(printf '%s' "$cfg" | jq -r 'if type=="object" and has("maxSize") then "invalid" else "missing" end' 2>/dev/null) || status="missing"
  printf '5 %s\n' "${status:-missing}"
}
# single_merge_command KEY PR SUBJECT: prints the shell command that runs merge.sh and then finish.sh, safely quoted.
single_merge_command() {
  local cmd
  cmd="$(printf '%q ' "$SF/bin/merge.sh" "$1" "$2" "$3")&& $(printf '%q ' "$SF/bin/finish.sh" "$1" "$2")"
  printf '%s\n' "$cmd"
}
# launch_single_merge KEY PR SUBJECT [LOG]: starts the normal single-path merge and finish in the background, as approvals.sh does.
launch_single_merge() {
  local k=$1 pr=$2 subj=$3 log=${4:-}
  [ -n "$log" ] || log="$SF/logs/approve-$k.log"
  # Pass the title (and every other value) as an argument to a fixed command string, never inside it: the title is
  # untrusted text and may hold quotes, dollar signs or shell syntax, so it must never be parsed as code.
  nohup bash -c '"$1/bin/merge.sh" "$2" "$3" "$4" && "$1/bin/finish.sh" "$2" "$3"' sf-merge-then-finish "$SF" "$k" "$pr" "$subj" > "$log" 2>&1 &
}
# Watch settings (DEV-197). Every key is optional and an unusable value falls back
# to the documented default, recorded in logs/factory.jsonl. validate-policy.sh is
# the loud gate for a bad value; lib.sh never exits on one because every script
# sources it.
watch_enabled() { jq -e '.watch.enabled == true' "$POL" >/dev/null 2>&1; }
watch_label() {
  local v present ok
  present=$(jq -r '(.watch|type=="object") and (.watch|has("label")) and (.watch.label != null)' "$POL" 2>/dev/null)
  if [ "$present" != true ]; then printf 'factory-watch\n'; return 0; fi
  v=$(jq -r '.watch.label | if type=="string" then . else tostring end' "$POL" 2>/dev/null)
  ok=$(jq -r '.watch.label | type=="string" and length>0 and test("[^[:space:]]") and (test(",")|not) and (test("[[:cntrl:]]")|not)' "$POL" 2>/dev/null)
  if [ "$ok" != true ]; then
    log "" watch "ignored watch.label: $v"
    printf 'factory-watch\n'
    return 0
  fi
  printf '%s\n' "$v"
}
watch_state_dir() {
  local v present
  present=$(jq -r '(.watch|type=="object") and (.watch|has("stateDir")) and (.watch.stateDir != null)' "$POL" 2>/dev/null)
  v="state/watch"
  if [ "$present" = true ]; then
    local raw
    raw=$(jq -r '.watch.stateDir | if type=="string" then . else tostring end' "$POL" 2>/dev/null)
    if [ -n "$raw" ] && jq -e '.watch.stateDir|type=="string"' "$POL" >/dev/null 2>&1 && [[ "$raw" != /* && "$raw" != *..* ]]; then
      v="$raw"
    else
      log "" watch "ignored watch.stateDir: $raw"
    fi
  fi
  printf '%s/%s/%s\n' "$SF" "$v" "$PROJECT_SLUG"
}
watch_state_file() { # PR_NUMBER
  printf '%s/pr-%s.json\n' "$(watch_state_dir)" "$1"
}
ensure_watch_label() {
  ensure_label "$REPO_GH" "$(watch_label)" 1D76DB "Software Factory: keep this pull request up to date with the base branch"
}
# Effective merge.reviewWait object for the current repository, or empty when unset (per-repository override wins).
review_wait() { repo_value '.reviewWait // $policy.merge.reviewWait // empty'; }
# Per-repository switch for opening a draft pull request when the developer stage finishes: GitHub only,
# false unless repositories.<project>.draftDuringQa is the JSON boolean true.
draft_during_qa() {
  [ "$FORGE" = github ] && [ "$(repo_value '.draftDuringQa // false' 2>/dev/null)" = true ]
}
# Check whether the change request REPO NUMBER is a draft. Returns 0 when it is a draft, 1 when it is
# not, and 2 when the value could not be read (after retries) or was not a boolean isDraft, so every
# caller can stop on unknown instead of treating a failed forge read as a ready pull request.
is_draft() { # REPO NUMBER
  local out rc
  out=$(retry cr_view "$1" "$2" isDraft 2>/dev/null); rc=$?
  [ "$rc" -eq 0 ] || return 2
  printf '%s\n' "$out" | jq -e 'type == "object" and (.isDraft | type) == "boolean"' >/dev/null 2>&1 || return 2
  printf '%s\n' "$out" | jq -e '.isDraft == true' >/dev/null 2>&1
}
# Optional pre-merge commit status gate: the context that must pass on the exact commit being merged (absent or empty
# means no gate), the pull request label that starts that run (default ci: macos), and the total wait in minutes for the
# status to pass (default 180, covering a one hour macOS queue plus the run). All are per repository, so a repository
# without the gate keeps merging unchanged.
pre_merge_status() { repo_value '.preMergeStatus // empty'; }
pre_merge_status_label() { repo_value '.preMergeStatusLabel | if type=="string" and length>0 then . else "ci: macos" end'; }
pre_merge_status_wait_minutes() { repo_value '.preMergeStatusWaitMinutes | if type=="number" and .>=1 and .==floor then . else 180 end'; }
# pre_merge_run_id URL: print the numeric workflow run id from an actions run target url, return 1 for anything else.
pre_merge_run_id() { # URL
  local url=$1 run_id
  case "$url" in
    */actions/runs/*) run_id=${url##*/actions/runs/}; run_id=${run_id%%[/?#]*};;
    *) return 1;;
  esac
  [[ "$run_id" =~ ^[0-9]+$ ]] || return 1
  printf '%s\n' "$run_id"
}
# confirm_pre_merge_status REPO SHA CONTEXT: re-read the configured commit status on the exact SHA about to be merged
# after both the Linux checks and the macOS side finished, and require a pass. A failed, pending or missing status
# prints a message naming the macOS context and returns 1; an unreadable or unexpected status prints a message and
# returns 6; only pass returns 0. Both bin/merge.sh and bin/merge-batch.sh call this so an early pass remembered while
# the Linux checks were still running cannot hide a later pending or failed status on that same commit.
confirm_pre_merge_status() { # REPO SHA CONTEXT
  local repo=$1 sha=$2 ctx=$3 st rc
  st=$(retry cr_commit_status "$repo" "$sha" "$ctx" 2>/dev/null); rc=$?
  if [ "$rc" -ne 0 ]; then
    echo "preMergeStatus $ctx: could not read commit status on ${sha:0:12} before merging"
    return 6
  fi
  case "$st" in
    pass) return 0;;
    fail) echo "preMergeStatus $ctx failed on ${sha:0:12} before merging"; return 1;;
    pending) echo "preMergeStatus $ctx is still pending on ${sha:0:12} before merging"; return 1;;
    none) echo "preMergeStatus $ctx is missing on ${sha:0:12} before merging"; return 1;;
    *) echo "preMergeStatus $ctx: unexpected commit status state $st on ${sha:0:12} before merging"; return 6;;
  esac
}
# cancel_pre_merge_run KEY REPO SHA CONTEXT [REFRESH_FN] [IGNORE_RUN_ID] [OWNED_RUN_ID]: cancel a macOS run this merge
# started for CONTEXT on the exact SHA. OWNED_RUN_ID is the run id recorded from the status target url as soon as it
# could be tied to this merge's own request; when it is set, only that run is cancelled, and when the newest status
# names another run, no run url or an unparseable one, ownership cannot be proven and one log line is emitted leaving
# the run alone. When OWNED_RUN_ID is not known yet, it waits a short bounded time for the pending job to post a new run
# url that is not IGNORE_RUN_ID (the cancelled run a new label replaced), calling REFRESH_FN before each wait round so
# the locks and claim stay renewed, and treats that first new run as the one tied to this merge's request. Every
# missing url, unparseable url or failed call is logged in one line and echoed without changing the exit code, so the
# merge still ends as needs human for the failed Linux checks.
cancel_pre_merge_run() { # KEY REPO SHA CONTEXT [REFRESH_FN] [IGNORE_RUN_ID] [OWNED_RUN_ID]
  local key=$1 repo=$2 sha=$3 ctx=$4 refresh=${5:-} ignore_id=${6:-} owned_id=${7:-} url run_id msg wait_rounds=12 wait_seconds=5 attempt=0
  [[ "${FACTORY_CANCEL_URL_WAIT_ROUNDS:-}" =~ ^[1-9][0-9]*$ ]] && wait_rounds=$FACTORY_CANCEL_URL_WAIT_ROUNDS
  [[ "${FACTORY_CANCEL_URL_POLL_SECONDS:-}" =~ ^[1-9][0-9]*$ ]] && wait_seconds=$FACTORY_CANCEL_URL_POLL_SECONDS
  if [ -n "$owned_id" ]; then
    if ! url=$(retry cr_commit_status_url "$repo" "$sha" "$ctx" 2>/dev/null); then
      msg="preMergeStatus $ctx: could not read the status target url to cancel a run on ${sha:0:12}, leaving it alone"
      log "$key" merge "$msg"; echo "$msg"; return 0
    fi
    run_id=""
    if [ -n "$url" ]; then
      run_id=$(pre_merge_run_id "$url") || run_id=""
    fi
    if ! [[ "$run_id" =~ ^[0-9]+$ ]]; then
      msg="preMergeStatus $ctx: status on ${sha:0:12} does not name the run $owned_id this merge started, leaving it alone"
      log "$key" merge "$msg"; echo "$msg"; return 0
    fi
    if [ "$run_id" != "$owned_id" ]; then
      msg="preMergeStatus $ctx: run $run_id on ${sha:0:12} is not the run $owned_id this merge started, leaving it alone"
      log "$key" merge "$msg"; echo "$msg"; return 0
    fi
  else
    while :; do
      if ! url=$(retry cr_commit_status_url "$repo" "$sha" "$ctx" 2>/dev/null); then
        msg="preMergeStatus $ctx: could not read the status target url to cancel a run on ${sha:0:12}, leaving it alone"
        log "$key" merge "$msg"; echo "$msg"; return 0
      fi
      run_id=""
      if [ -n "$url" ]; then
        run_id=$(pre_merge_run_id "$url") || run_id=""
        if ! [[ "$run_id" =~ ^[0-9]+$ ]]; then
          msg="preMergeStatus $ctx: could not parse a run id from $url on ${sha:0:12}, leaving it alone"
          log "$key" merge "$msg"; echo "$msg"; return 0
        fi
        if [ -z "$ignore_id" ] || [ "$run_id" != "$ignore_id" ]; then break; fi
      fi
      if [ "$attempt" -ge "$wait_rounds" ]; then
        msg="preMergeStatus $ctx: no run url posted yet on ${sha:0:12}, leaving any run alone"
        log "$key" merge "$msg"; echo "$msg"; return 0
      fi
      attempt=$((attempt + 1))
      [ -z "$refresh" ] || "$refresh"
      [ "${GH_TRY_FAST:-0}" = 1 ] || sleep "$wait_seconds"
    done
  fi
  if cr_cancel_run "$repo" "$run_id" >/dev/null 2>&1; then
    msg="preMergeStatus $ctx: cancelled run $run_id on ${sha:0:12}"
  else
    msg="preMergeStatus $ctx: could not cancel run $run_id on ${sha:0:12}, leaving it alone"
  fi
  log "$key" merge "$msg"; echo "$msg"; return 0
}
# The default approval command is per forge: GitLab's "/merge" note is a built-in quick action that merges on its own,
# so a GitLab repository without an explicit command falls back to a plain word instead of GitHub's "/merge" default.
# The command can be overridden per repository (repositories[name].approval.command), per forge
# (merge.approval.commandByForge.<forge>), or globally (merge.approval.command, checked last, so a policy written
# before this layer existed keeps behaving the same way). Whichever source wins, a GitLab repository's command can
# never actually be a quick action (a line starting with "/"): this is enforced here, in code, not only by
# setup/validate-policy.sh, so a misconfigured policy cannot reach this far either.
approval_cmd() {
  local d="/merge"; [ "$FORGE" = gitlab ] && d="factory-approve"
  local cmd
  cmd=$(repo_value '.approval.command // empty')
  [ -n "$cmd" ] || cmd=$(jq -r --arg f "$FORGE" '.merge.approval.commandByForge[$f] // empty' "$POL")
  [ -n "$cmd" ] || cmd=$(jq -r --arg d "$d" '.merge.approval.command // $d' "$POL")
  if [ "$FORGE" = gitlab ]; then case "$cmd" in /*) cmd="$d";; esac; fi
  printf '%s\n' "$cmd"
}

# Single source of the implementation pipeline order. Only triage and spec are skippable;
# architect, dev, qa, review and fix are protected and can never be skipped.
STAGES=(triage architect spec dev qa review fix)
# The label a ticket carries to skip triage and spec. An empty string turns the rule off and
# matches no label.
docs_only_label() { jq -r '.stages.docsOnlyLabel // "docs-only"' "$POL"; }
# True only when the ticket carries the docs-only label. Fail safe: an unreadable issue, a
# read error, an empty label name or an invalid shape means not docs-only, so the ticket
# runs every stage. Cached per key so one script run reads Linear at most once per ticket.
docs_only() { # KEY
  local key=$1 label out
  if [ "${SF_DOCS_ONLY_KEY:-}" = "$key" ]; then [ "${SF_DOCS_ONLY:-0}" = 1 ]; return; fi
  SF_DOCS_ONLY_KEY=$key
  SF_DOCS_ONLY=0
  label=$(docs_only_label)
  [ -n "$label" ] || return 1
  out=$(retry orca linear issue "$key" --json 2>/dev/null) || return 1
  if printf '%s' "$out" | jq -e --arg l "$label" '
    (.result.issue.identifier? | type=="string" and length>0) and
    (.result.issue.labels? // [] |
      (if type=="array" then map(if type=="object" then (.name // "") else . end)
       elif type=="object" then ((.nodes // []) | map(if type=="object" then (.name // "") else . end))
       else [] end) | index($l) != null)
  ' >/dev/null 2>&1; then
    SF_DOCS_ONLY=1
    return 0
  fi
  return 1
}
# The label that opts a qualifying ticket into the short plan. An empty string turns the opt-in off.
# A non-empty value must be a label name with no comma or control character, which validate-policy.sh enforces.
short_plan_label() { jq -r '.stages.shortPlanLabel // "short-plan"' "$POL"; }
# The label that always forces normal planning. An empty string turns the force off.
# A non-empty value must be a label name with no comma or control character, which validate-policy.sh enforces.
normal_plan_label() { jq -r '.stages.normalPlanLabel // "normal-plan"' "$POL"; }
# Which Architect prompt a ticket gets: short or normal. Short needs the short-plan label AND
# shortPlan true on the claim; the normal-plan label always wins. Fail safe: an unreadable ticket
# or claim, an empty label name or an invalid shape means normal. Cached per key so one script
# run reads Linear at most once per ticket.
plan_kind_for() { # KEY
  local key=$1 short normal out labels claim
  if [ "${SF_PLAN_KIND_KEY:-}" = "$key" ]; then printf '%s\n' "${SF_PLAN_KIND:-normal}"; return 0; fi
  SF_PLAN_KIND_KEY=$key
  SF_PLAN_KIND=normal
  short=$(short_plan_label) || { printf 'normal\n'; return 0; }
  normal=$(normal_plan_label) || { printf 'normal\n'; return 0; }
  [ -n "$short" ] || [ -n "$normal" ] || { printf 'normal\n'; return 0; }
  out=$(retry orca linear issue "$key" --json 2>/dev/null) || { printf 'normal\n'; return 0; }
  labels=$(linear_issue_labels "$out") || { printf 'normal\n'; return 0; }
  if [ -n "$normal" ] && printf '%s\n' "$labels" | grep -qxF -- "$normal"; then
    printf 'normal\n'; return 0
  fi
  [ -n "$short" ] || { printf 'normal\n'; return 0; }
  if ! printf '%s\n' "$labels" | grep -qxF -- "$short"; then
    printf 'normal\n'; return 0
  fi
  claim="$(claim_dir "$key")/state.json"
  if [ -r "$claim" ] && jq -e 'type=="object" and .shortPlan == true' "$claim" >/dev/null 2>&1; then
    SF_PLAN_KIND=short
    printf 'short\n'
    return 0
  fi
  printf 'normal\n'
  return 0
}
# Wording shared by logs and the PR skip line.
skip_reason_text() { # TOKEN
  case "${1:-}" in
    docs-only) printf '%s\n' "docs-only label";;
    *) printf '%s\n' "the policy asked for it";;
  esac
}
skip_log_reason() { # TOKEN
  local text
  text=$(skip_reason_text "${1:-}")
  case "$text" in
    the\ *) printf '%s\n' "${text#the }";;
    *) printf '%s\n' "$text";;
  esac
}
# Effective skip list [KEY]: the project stages.skip when present, otherwise the global
# stages.skip, defaulting to none. Any name other than triage or spec is dropped and logged,
# so a hand-edited policy cannot skip a protected stage. With KEY, a ticket carrying the
# docs-only label also skips triage and spec (a union that never removes a policy skip).
# Resolved in STAGES order and cached per script run and key so repeated calls do not
# duplicate the ignored-name log lines. skip.sh passes its resolved list to the claimctl
# child so one user command still logs once.
resolve_skip_list() {
  local key=${1:-}
  # A seeded list (no KEY) is honoured as is; a keyed call only reuses a matching key's cache.
  if [ "${SF_SKIP_READY:-0}" = 1 ] && { [ -z "$key" ] || [ "${SF_SKIP_KEY:-}" = "$key" ]; }; then return 0; fi
  local raw name stage token p_triage=0 p_spec=0 d=0
  # shellcheck disable=SC2034 # read by callers that source lib.sh
  SF_SKIP_LIST=""
  # shellcheck disable=SC2034 # read by callers that source lib.sh
  SF_SKIP_REASONS=""
  # shellcheck disable=SC2034 # read by callers that source lib.sh
  SF_SKIP_KEY=$key
  if jq -e --arg p "$REPOSITORY_KEY" '(.repositories[$p].stages // {})|has("skip")' "$POL" >/dev/null 2>&1; then
    raw=$(jq -r --arg p "$REPOSITORY_KEY" '.repositories[$p].stages.skip[]?' "$POL")
  else
    raw=$(jq -r '.stages.skip[]?' "$POL")
  fi
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    case "$name" in
      triage) p_triage=1;;
      spec) p_spec=1;;
      *) if [ "${SF_SKIP_IGNORED_LOGGED:-0}" != 1 ]; then log "" skip "ignored skip name: $name"; SF_SKIP_IGNORED_LOGGED=1; fi;;
    esac
  done <<< "$raw"
  [ -n "$key" ] && docs_only "$key" && d=1
  for stage in "${STAGES[@]}"; do
    token=""
    case "$stage" in
      triage) if [ "$p_triage" = 1 ]; then token=policy; elif [ "$d" = 1 ]; then token=docs-only; fi;;
      spec) if [ "$p_spec" = 1 ]; then token=policy; elif [ "$d" = 1 ]; then token=docs-only; fi;;
      *) continue;;
    esac
    [ -n "$token" ] || continue
    SF_SKIP_LIST+="$stage"$'\n'
    SF_SKIP_REASONS+="$stage $token"$'\n'
  done
  SF_SKIP_READY=1
  return 0
}
skip_list() { # [KEY]
  resolve_skip_list "${1:-}"
  printf '%s' "$SF_SKIP_LIST"
}
skip_reasons() { # [KEY]
  resolve_skip_list "${1:-}"
  printf '%s' "$SF_SKIP_REASONS"
}
skip_reason_for() { # STAGE
  local stage token
  while read -r stage token; do
    [ "$stage" = "$1" ] && { printf '%s\n' "$token"; return; }
  done <<< "$SF_SKIP_REASONS"
  printf '%s\n' policy
}
# Load the decision recorded on a claim so recovery honours the reason and adds no Linear
# read. A claim with no readable .skipped array falls back to a fresh policy-only list.
claim_skip_list() { # KEY FILE
  local key=$1 file=$2 list stage token reason r
  if jq -e '.skipped | type=="array" and all(.[]; type=="string")' "$file" >/dev/null 2>&1; then
    list=$(jq -r '.skipped[]' "$file" 2>/dev/null) || list=""
    # shellcheck disable=SC2034 # read by callers that source lib.sh
    SF_SKIP_LIST=""
    # shellcheck disable=SC2034 # read by callers that source lib.sh
    SF_SKIP_REASONS=""
    for stage in "${STAGES[@]}"; do
      case "$stage" in triage|spec) ;; *) continue;; esac
      grep -qx "$stage" <<< "$list" || continue
      reason=$(jq -r --arg s "$stage" '(.skipReasons // {})[$s] // "policy"' "$file" 2>/dev/null)
      case "$reason" in docs-only) r=docs-only;; *) r=policy;; esac
      SF_SKIP_LIST+="$stage"$'\n'
      SF_SKIP_REASONS+="$stage $r"$'\n'
    done
    SF_SKIP_KEY=$key
    SF_SKIP_READY=1
  else
    # No recorded decision: force a fresh policy-only list and keep it for this claim.
    SF_SKIP_READY=0
    resolve_skip_list
    SF_SKIP_KEY=$key
  fi
}
# checks_queued_wait LINES: true only when every unfinished required check is waiting for a machine: at least one line
# is queued and no line is pending (actively running) or other (stuck terminal). A pure queue wait freezes wait_ci's
# active CI timeout clock; a running or stuck check keeps it running.
checks_queued_wait() { # LINES
  local lines=${1:-}
  printf '%s\n' "$lines" | grep -q $'^queued\t' || return 1
  printf '%s\n' "$lines" | grep -qE $'^(pending|other)\t' && return 1
  return 0
}
# Minutes for the whole wait_ci wait, including time jobs spend queued: merge.ciTotalWaitMaxMinutes when it is a whole
# number of at least 1, otherwise 60 (missing, null, non-numeric, fractional or below 1).
ci_total_wait_minutes() { policy '(.merge.ciTotalWaitMaxMinutes // 60) as $m | if ($m|type)=="number" and $m==($m|floor) and $m>=1 then ($m|floor) else 60 end'; }
# checks_re_names: prints the literal required check names when CHECKS_RE is a fully anchored literal alternation
# ("^(a|b)$" or "^a$"), one per line. Prints nothing for an unanchored or metacharacter bearing regex such as
# "^(build|test)", because a prefix regex cannot tell which real check names are required.
checks_re_names() {
  local re=${CHECKS_RE:-} body part grouped=0
  local -a parts=()
  case "$re" in
    '^('*')$') grouped=1; body=${re#^\(}; body=${body%\)$};;
    '^'*'$') body=${re#^}; body=${body%$};;
    *) return 0;;
  esac
  [ -n "$body" ] || return 0
  if [ "$grouped" = 0 ]; then
    case "$body" in *'|'*) return 0;; esac
  fi
  case "$body" in '|'*|*'|'|*'||'*) return 0;; esac
  local IFS='|'
  read -r -a parts <<< "$body"
  # Validate every part before printing any, so a mixed pattern such as "^(lint|tests-.*)$" prints nothing instead of
  # a partial list ending at the first metacharacter bearing part.
  for part in "${parts[@]}"; do
    case "$part" in
      *'['*|*']'*|*'('*|*')'*|*'{'*|*'}'*|*'.'*|*'*'*|*'+'*|*'?'*|*'^'*|*'$'*|*'\'*|*'|'*)
        return 0;;
    esac
  done
  for part in "${parts[@]}"; do
    printf '%s\n' "$part"
  done
  return 0
}
# checks_brief LINES: one-line human readable form of per-name lines for messages and logs: "name=state" per known
# check, then the missing required names when checks_re_names can name them, otherwise "N of M required checks reported".
checks_brief() {
  local lines=${1:-} known="" known_names="" missing="" state name req reqs reported=0
  local need=${REQUIRED_COUNT:-?}
  while IFS=$'\t' read -r state name; do
    [ -n "$name" ] || continue
    known="${known:+$known, }$name=$state"
    known_names="${known_names}${name}"$'\n'
    reported=$((reported+1))
  done <<< "$lines"
  reqs=$(checks_re_names)
  if [ -n "$reqs" ]; then
    while IFS= read -r req; do
      [ -n "$req" ] || continue
      printf '%s' "$known_names" | grep -qxF -- "$req" || missing="${missing:+$missing, }$req"
    done <<< "$reqs"
    if [ -n "$missing" ]; then
      printf '%s\n' "${known:+$known; }missing: $missing"
    else
      printf '%s\n' "${known:-no checks reported}"
    fi
  else
    printf '%s\n' "${known:+$known; }$reported of $need required checks reported"
  fi
}
# ci_wait_info KEY FILE PR DRY: read the PR head push time and checks, and manage the claim's CI wait timer.
# Sets CI_PUSH_AGE (empty when the push time cannot be read), CI_RUNNING, CI_AGE and CI_WAIT_DIRTY (1 when a dry
# run skipped a ciWaitStartedAt or ciWaitHead write, so the caller can wake a real sweep to record the timer). Returns:
#   0  checks are pending and within limits.ciWaitMaxMinutes
#   10 checks are pending but the CI wait is past limits.ciWaitMaxMinutes
#   11 cr_checks returned its permanent exit code 3 (no check can make progress)
#   12 no check is pending
#   13 the check list could not be read (transient failure)
#   14 the PR head could not be read (transient failure)
# ciWaitStartedAt is the fallback timer when the push time cannot be read; ciWaitHead ties that timer to the PR head,
# so a different head starts a fresh CI wait cycle. Terminal or permanent results clear both fields.
ci_wait_info() {
  local K=$1 F=$2 PR=$3 DRY=$4 PUSHED PUSHED_EPOCH CHECKS CHECKS_RC RUNNING NOW HEADJSON HEAD PSTART PHEAD
  local NEW_CYCLE WAIT_EPOCH ORIG_START PUSH_AGE
  CI_RUNNING=0; CI_AGE=""; CI_PUSH_AGE=""; CI_PUSHED_EPOCH=""; CI_WAIT_DIRTY=0
  PUSHED=$(retry cr_head_pushed "$REPO_GH" "$PR" 2>/dev/null) || PUSHED=""
  if [ -n "$PUSHED" ]; then
    PUSHED_EPOCH=$(iso_to_epoch "$(printf '%s\n' "$PUSHED" | head -n1 | tr -d '\r')")
    if [ -n "$PUSHED_EPOCH" ]; then
      CI_PUSHED_EPOCH=$PUSHED_EPOCH
      PUSH_AGE=$(( ( $(now_epoch) - PUSHED_EPOCH ) / 60 ))
      CI_PUSH_AGE=$PUSH_AGE
    fi
  fi
  CHECKS_RC=0
  CHECKS=$(retry cr_checks "$REPO_GH" "$PR" 2>/dev/null) || CHECKS_RC=$?
  if [ "$CHECKS_RC" -eq 3 ]; then
    [ "$DRY" = 1 ] || "$SF/bin/claimctl.sh" set-field "$K" ciWaitStartedAt null
    [ "$DRY" = 1 ] || "$SF/bin/claimctl.sh" set-field "$K" ciWaitHead null
    return 11
  fi
  if [ "$CHECKS_RC" -ne 0 ] || ! printf '%s' "$CHECKS" | jq -e 'type=="array"' >/dev/null 2>&1; then
    return 13
  fi
  RUNNING=$(printf '%s' "$CHECKS" | jq '[.[] | select(.state=="pending")] | length' 2>/dev/null)
  [[ "$RUNNING" =~ ^[0-9]+$ ]] || return 13
  if [ "$RUNNING" -eq 0 ]; then
    [ "$DRY" = 1 ] || "$SF/bin/claimctl.sh" set-field "$K" ciWaitStartedAt null
    [ "$DRY" = 1 ] || "$SF/bin/claimctl.sh" set-field "$K" ciWaitHead null
    return 12
  fi
  CI_RUNNING=$RUNNING
  NOW=$(now_epoch)
  HEADJSON=$(retry cr_view "$REPO_GH" "$PR" headSha 2>/dev/null) || return 14
  HEAD=$(printf '%s' "$HEADJSON" | jq -r '.headSha // empty' 2>/dev/null) || return 14
  [ -n "$HEAD" ] || return 14
  PSTART=$(jq -r '.ciWaitStartedAt // empty' "$F" 2>/dev/null)
  PHEAD=$(jq -r '.ciWaitHead // empty' "$F" 2>/dev/null)
  ORIG_START=$PSTART
  NEW_CYCLE=0
  if [ -n "$HEAD" ] && [ -n "$PHEAD" ] && [ "$HEAD" != "$PHEAD" ]; then NEW_CYCLE=1; fi
  if [ "$NEW_CYCLE" = 1 ] || [ -z "$PSTART" ]; then
    PSTART=$(date -u +%FT%TZ)
    if [ "$DRY" = 1 ]; then CI_WAIT_DIRTY=1; else "$SF/bin/claimctl.sh" set-field "$K" ciWaitStartedAt "$PSTART"; fi
  fi
  if [ -n "$HEAD" ] && [ "$HEAD" != "$PHEAD" ]; then
    if [ "$DRY" = 1 ]; then CI_WAIT_DIRTY=1; else "$SF/bin/claimctl.sh" set-field "$K" ciWaitHead "$HEAD"; fi
  fi
  if [ -n "$CI_PUSHED_EPOCH" ]; then
    WAIT_EPOCH=$CI_PUSHED_EPOCH
  elif [ "$NEW_CYCLE" = 1 ] || [ -z "$ORIG_START" ]; then
    WAIT_EPOCH=$NOW
  else
    WAIT_EPOCH=$(iso_to_epoch "$ORIG_START")
    [ -n "$WAIT_EPOCH" ] || WAIT_EPOCH=$NOW
  fi
  CI_AGE=$(( ( NOW - WAIT_EPOCH ) / 60 ))
  if [ "$CI_AGE" -le "$CI_WAIT_MAX" ]; then return 0; fi
  return 10
}
# pending_questions_json DISPATCH -> matching unanswered question messages as a JSON array
pending_questions_json() { # DISPATCH
  local d=$1 out
  out=$(orca orchestration inbox --pending-questions --json 2>/dev/null) || return 1
  printf '%s' "$out" | jq -c --arg d "$d" '
    if (.result.messages? | type) != "array" then error("unreadable") else
      [.result.messages[] | select(type == "object" and ((.questionStatus // "pending") == "pending") and (
        ((.from // "") | type) == "string" and (((.from // "") == $d) or ((.from // "") == ("dispatch:" + $d)) or ((.from // "") | endswith(":" + $d)) or ((.from // "") | contains($d)))
        or ((.dispatchId // "") == $d)
        or ((.fromDispatch // "") == $d)
        or ((.fromDispatchId // "") == $d)
        or ((.fromHandle // "") == $d)
        or ((.from_handle // "") == $d)
        or ((.dispatch // "") == $d)
      ))]
    end
  ' 2>/dev/null
}
question_signal() { # DISPATCH -> question:<count>:<message ids or fallbacks>
  local arr
  arr=$(pending_questions_json "$1") || return 1
  printf '%s' "$arr" | jq -r 'map((.id // .messageId // .createdAt // .body // "") | tostring) | "question:" + (length | tostring) + ":" + join(",")'
}
is_question_signal() { case "${1:-}" in question:0:) return 1;; question:*) return 0;; *) return 1;; esac; }
# current_handoff_signal DISPATCH -> gone|settled|live|question:<count>:<ids>
# One handoff signal for a script-started worker, shared by bin/handoffs.sh and bin/watchdog.sh.
current_handoff_signal() { # DISPATCH
  local d=$1 crc sig
  worker_chain_fields "$d"; crc=$?
  [ "$crc" = 0 ] || return 1
  if [ "$WORKER_GONE" = 1 ]; then printf 'gone\n'; return 0; fi
  if worker_state_settled; then printf 'settled\n'; return 0; fi
  sig=$(question_signal "$d" 2>/dev/null) || return 1
  if is_question_signal "$sig"; then printf '%s\n' "$sig"; else printf 'live\n'; fi
}
# lead_handoff_ready DISPATCH: 0 when the script-started worker, following a handover chain, has
# settled, is gone or has an unanswered question matched to its dispatch, so a session handoff is
# what the claim waits for. A live worker with no pending question is not ready.
lead_handoff_ready() { # DISPATCH
  local d=$1 crc sig
  [ -n "$d" ] || return 1
  worker_chain_fields "$d"; crc=$?
  [ "$crc" = 0 ] || return 1
  if [ "$WORKER_GONE" = 1 ]; then return 0; fi
  if worker_state_settled; then return 0; fi
  sig=$(question_signal "$d" 2>/dev/null) || return 1
  is_question_signal "$sig"
}
# lead_handoff_waiting FILE_OR_KEY: 0 when a script-started worker's result is waiting for a
# Factory Lead session on this claim. A claim with leadPending equal to its current dispatchId
# was started by bin/sweep.sh through the caller terminal; its worker_done or question is
# delivered by bin/handoffs.sh and the session clears leadPending by moving the stage on with
# a normal set-stage, releasing the claim or re-claiming it.
lead_handoff_waiting() { # FILE_OR_KEY
  local f=$1
  [ -f "$f" ] || f="$(claim_dir "$1")/state.json"
  [ -f "$f" ] || return 1
  jq -e '((.leadPending // "") != "") and ((.leadPending // "") == (.dispatchId // ""))' "$f" >/dev/null 2>&1
}
# The first STAGES entry that is not skipped.
first_stage() { # [KEY]
  local stage
  resolve_skip_list "${1:-}"
  for stage in "${STAGES[@]}"; do
    grep -qx "$stage" <<< "$SF_SKIP_LIST" || { echo "$stage"; return; }
  done
}
# The STAGES entry after CUR, skipping any name in the effective skip list. Empty after fix.
next_stage() { # CUR [KEY]
  local cur=$1 stage after=0
  resolve_skip_list "${2:-}"
  for stage in "${STAGES[@]}"; do
    if [ "$after" = 1 ]; then
      grep -qx "$stage" <<< "$SF_SKIP_LIST" || { echo "$stage"; return; }
    elif [ "$stage" = "$cur" ]; then
      after=1
    fi
  done
}
