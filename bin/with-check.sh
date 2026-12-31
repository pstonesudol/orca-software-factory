#!/bin/bash
# with-check.sh [--exclusive NAME] -- COMMAND [ARGS...]
# Run one local check through the shared queue under state/checks. The queue caps checks at
# limits.maxConcurrentChecks (default 4), keeps arrival order, prints waiting lines with the
# queue position and limit, and removes a ticket only when its runner is dead and its recorded
# child process group is gone. A ticket marked starting before the fork is kept alive for a few
# seconds while the runner records its child's group, and the child waits for the ticket to be
# recorded before it executes so a reclaimed ticket can never run an unrecorded child. A nested
# call inside a live ticket in the same queue directory runs directly so it never waits for a
# second slot.
main() {
if [ "${_FACTORY_WITH_CHECK_SNAPSHOT+x}" = x ]; then
  CALLER_PATH=$_FACTORY_WITH_CHECK_CALLER_PATH
  CALLER_READONLY_SET=$_FACTORY_WITH_CHECK_CALLER_READONLY_SET
  CALLER_READONLY=$_FACTORY_WITH_CHECK_CALLER_READONLY
  CALLER_RESTART_SET=$_FACTORY_WITH_CHECK_CALLER_RESTART_SET
  CALLER_RESTART=$_FACTORY_WITH_CHECK_CALLER_RESTART
else
  CALLER_PATH=$PATH
  CALLER_READONLY_SET=0
  CALLER_RESTART_SET=0
  CALLER_READONLY=""
  CALLER_RESTART=""
  if [ "${FACTORY_READONLY+x}" = x ]; then CALLER_READONLY_SET=1; CALLER_READONLY=$FACTORY_READONLY; fi
  if [ "${FACTORY_RESTART_COUNT+x}" = x ]; then CALLER_RESTART_SET=1; CALLER_RESTART=$FACTORY_RESTART_COUNT; fi
  # Keep the caller's original environment across the marker restart exec in lib.sh.
  _FACTORY_WITH_CHECK_SNAPSHOT=1
  _FACTORY_WITH_CHECK_CALLER_PATH=$CALLER_PATH
  _FACTORY_WITH_CHECK_CALLER_READONLY_SET=$CALLER_READONLY_SET
  _FACTORY_WITH_CHECK_CALLER_READONLY=$CALLER_READONLY
  _FACTORY_WITH_CHECK_CALLER_RESTART_SET=$CALLER_RESTART_SET
  _FACTORY_WITH_CHECK_CALLER_RESTART=$CALLER_RESTART
  export _FACTORY_WITH_CHECK_SNAPSHOT _FACTORY_WITH_CHECK_CALLER_PATH
  export _FACTORY_WITH_CHECK_CALLER_READONLY_SET _FACTORY_WITH_CHECK_CALLER_READONLY
  export _FACTORY_WITH_CHECK_CALLER_RESTART_SET _FACTORY_WITH_CHECK_CALLER_RESTART
fi
FACTORY_READONLY=1
. "$(dirname "$0")/lib.sh" || exit 2

usage() { echo "usage: with-check.sh [--exclusive NAME] -- COMMAND [ARGS...]" >&2; }
EXCLUSIVE=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --exclusive)
      [ "$#" -ge 2 ] || { usage; exit 2; }
      EXCLUSIVE=$2; shift 2;;
    --exclusive=*) EXCLUSIVE=${1#*=}; shift;;
    --) shift; break;;
    -h|--help) usage; exit 0;;
    *) usage; exit 2;;
  esac
done
[ "$#" -gt 0 ] || { usage; exit 2; }

CHECKS_DIR="$SF/state/checks"
TICKET=""
CHILD_PID=""
CHILD_GROUP=""
CHILD_START=""
TRACKED_GROUPS=""
MARKER_FILE=""
STOPPING_LEFTOVER=0
RUNNER_PID=$$
RUNNER_START=$(_factory_process_start "$$")

restore_caller_env() {
  PATH=$CALLER_PATH
  export PATH
  if [ "$CALLER_READONLY_SET" = 1 ]; then FACTORY_READONLY=$CALLER_READONLY; export FACTORY_READONLY; else unset FACTORY_READONLY; fi
  if [ "$CALLER_RESTART_SET" = 1 ]; then FACTORY_RESTART_COUNT=$CALLER_RESTART; export FACTORY_RESTART_COUNT; else unset FACTORY_RESTART_COUNT; fi
  unset _FACTORY_WITH_CHECK_SNAPSHOT _FACTORY_WITH_CHECK_CALLER_PATH
  unset _FACTORY_WITH_CHECK_CALLER_READONLY_SET _FACTORY_WITH_CHECK_CALLER_READONLY
  unset _FACTORY_WITH_CHECK_CALLER_RESTART_SET _FACTORY_WITH_CHECK_CALLER_RESTART
  unset _FACTORY_CHECK_LOCK_DIR _FACTORY_CHECK_LOCK_OWNER
}

ticket_dead() { # FILE
  local f=$1 base pid parsed rpid rstart cstate cpgid cstart sat sepoch sage grace extra egpg egs
  base=${f##*/}
  pid=${base#*-}
  pid=${pid%%-*}
  if [ ! -r "$f" ]; then
    _factory_running_pid_gone "$pid" && return 0
    return 1
  fi
  parsed=$(jq -r 'if (type=="object") and (((.runnerPid // .pid) | type)=="number") and ((.runnerPid // .pid) == ((.runnerPid // .pid)|floor)) and ((.runnerPid // .pid) > 0) and (((.runnerStart // .start // .startedAt) | type)=="string") then "ok" else empty end' "$f" 2>/dev/null) || parsed=""
  if [ "$parsed" != ok ]; then
    _factory_running_pid_gone "$pid" && return 0
    return 1
  fi
  rpid=$(jq -r '(.runnerPid // .pid)|tostring' "$f" 2>/dev/null)
  rstart=$(jq -r '.runnerStart // .start // .startedAt' "$f" 2>/dev/null)
  _factory_check_pid_dead "$rpid" "$rstart" || return 1
  cstate=$(jq -r 'if (type!="object") then "none" elif ((has("childPgid")|not) and (has("pgid")|not)) or ((.childPgid // .pgid) == null) then "none" elif (((.childPgid // .pgid)|type)=="number") and ((.childPgid // .pgid) == ((.childPgid // .pgid)|floor)) and ((.childPgid // .pgid) > 0) then "ok" else "bad" end' "$f" 2>/dev/null) || cstate=bad
  case "$cstate" in
    none)
      sat=$(jq -r 'if (.startingAt|type)=="string" then .startingAt else "" end' "$f" 2>/dev/null) || sat=""
      if [ -n "$sat" ]; then
        if ! sepoch=$(iso_to_epoch "$sat" 2>/dev/null); then return 1; fi
        grace=${FACTORY_CHECK_START_GRACE_SECONDS:-5}
        case "$grace" in ''|*[!0-9]*) grace=5;; esac
        sage=$(( $(now_epoch) - sepoch ))
        [ "$sage" -lt "$grace" ] && return 1
      fi
      return 0;;
    bad) return 1;;
  esac
  cpgid=$(jq -r '(.childPgid // .pgid)|tostring' "$f" 2>/dev/null)
  cstart=$(jq -r 'if (.childStart|type)=="string" then .childStart elif (.pgidStart|type)=="string" then .pgidStart else "" end' "$f" 2>/dev/null)
  _factory_check_group_gone "$cpgid" "$cstart" || return 1
  extra=$(jq -r 'if (.extraGroups|type)=="array" then (.extraGroups[]? | if (type=="object") and ((.pgid|type)=="number") and (.pgid==(.pgid|floor)) and (.pgid>0) then ((.pgid|tostring) + "\t" + (if (.start|type)=="string" then .start else "" end)) else empty end) else empty end' "$f" 2>/dev/null) || extra=""
  while IFS=$'\t' read -r egpg egs; do
    [ -n "$egpg" ] || continue
    _factory_check_group_gone "$egpg" "$egs" || return 1
  done <<< "$extra"
  return 0
}

list_live_tickets() {
  local sorted f
  sorted=$( (for f in "$CHECKS_DIR"/[0-9]*-*.json; do [ -f "$f" ] && printf '%s\n' "$f"; done) | LC_ALL=C sort )
  [ -n "$sorted" ] || return 0
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    if ticket_dead "$f"; then
      rm -f "$f" 2>/dev/null || true
    else
      printf '%s\n' "$f"
    fi
  done <<< "$sorted"
}

highest_ticket_number() {
  local f base n max=0
  for f in "$CHECKS_DIR"/[0-9]*-*.json; do
    [ -f "$f" ] || continue
    base=${f##*/}
    n=${base%%-*}
    _factory_running_pid_plain "$n" || continue
    n=$((10#$n))
    [ "$n" -gt "$max" ] && max=$n
  done
  printf '%s\n' "$max"
}

ticket_exclusive() {
  jq -r 'if (type=="object") then (if (.exclusive|type)=="string" then .exclusive elif (.exclusiveName|type)=="string" then .exclusiveName else "" end) else "" end' "$1" 2>/dev/null || true
}

record_child() { # PGID
  local pgid=$1 start tmp
  [ -n "${TICKET:-}" ] && [ -f "$TICKET" ] || return 1
  _factory_running_pid_plain "$pgid" || return 1
  start=$(_factory_process_start "$pgid")
  CHILD_START=$start
  tmp=$(mktemp "$CHECKS_DIR/.child.XXXXXX" 2>/dev/null) || return 1
  if jq --argjson childPgid "$pgid" --arg childStart "$start" '.childPgid=$childPgid | .childStart=$childStart | del(.startingAt)' "$TICKET" > "$tmp" 2>/dev/null && [ -f "$TICKET" ]; then
    if ! mv -f "$tmp" "$TICKET" 2>/dev/null; then rm -f "$tmp"; return 1; fi
  else
    rm -f "$tmp"
    return 1
  fi
  return 0
}
mark_starting() {
  local tmp
  [ -n "${TICKET:-}" ] && [ -f "$TICKET" ] || return 0
  tmp=$(mktemp "$CHECKS_DIR/.starting.XXXXXX" 2>/dev/null) || return 0
  if jq --arg at "$(date -u +%FT%TZ)" '.startingAt=$at' "$TICKET" > "$tmp" 2>/dev/null; then
    mv -f "$tmp" "$TICKET" 2>/dev/null || rm -f "$tmp"
  else
    rm -f "$tmp"
  fi
}
update_lock_child() { # PGID
  local pgid=$1 dir expected start tmp
  dir=${_FACTORY_CHECK_LOCK_DIR:-}
  if [ -z "$dir" ]; then return 0; fi
  expected=${_FACTORY_CHECK_LOCK_OWNER:-}
  [ -n "$expected" ] || return 1
  [ -f "$dir/owner.json" ] || return 1
  [ "$(jq -r '.owner // empty' "$dir/owner.json" 2>/dev/null)" = "$expected" ] || return 1
  _factory_running_pid_plain "$pgid" || return 1
  start=$(_factory_process_start "$pgid")
  tmp=$(mktemp "$dir/.owner.XXXXXX" 2>/dev/null) || return 1
  if jq --argjson holderPgid "$pgid" --arg groupStart "$start" \
       '.holderPgid=$holderPgid | .groupStart=$groupStart' "$dir/owner.json" > "$tmp" 2>/dev/null; then
    if ! mv -f "$tmp" "$dir/owner.json" 2>/dev/null; then rm -f "$tmp"; return 1; fi
  else
    rm -f "$tmp"
    return 1
  fi
  return 0
}

tracked_find() { # RECORDS PGID
  local rec=$1 want=$2 g s
  while IFS=$'\t' read -r g s; do
    [ -n "$g" ] || continue
    [ "$g" = "$want" ] && return 0
  done <<< "$rec"
  return 1
}

tracked_add() { # RECORDS PGID...
  # Record each group's start time the first time it is seen and never refresh it.
  local rec=$1 g start out
  shift
  out=$rec
  for g in "$@"; do
    _factory_running_pid_plain "$g" || continue
    [ "$g" = 0 ] && continue
    tracked_find "$out" "$g" && continue
    start=$(_factory_process_start "$g" 2>/dev/null) || start=""
    start=${start//$'\t'/ }
    if [ -n "$out" ]; then
      out="${out}"$'\n'"${g}"$'\t'"${start}"
    else
      out="${g}"$'\t'"${start}"
    fi
  done
  printf '%s\n' "$out"
}

tracked_new() { # RECORDS PGID...
  local rec=$1 g
  shift
  for g in "$@"; do
    _factory_running_pid_plain "$g" || continue
    [ "$g" = 0 ] && continue
    tracked_find "$rec" "$g" && continue
    printf '%s\n' "$g"
  done | awk '!seen[$0]++'
}

tracked_start() { # RECORDS PGID
  local rec=$1 want=$2 g s
  while IFS=$'\t' read -r g s; do
    [ -n "$g" ] || continue
    if [ "$g" = "$want" ]; then
      printf '%s\n' "$s"
      return 0
    fi
  done <<< "$rec"
  return 1
}

tracked_records_for() { # RECORDS PGID...
  local rec=$1 g s out=""
  shift
  for g in "$@"; do
    s=$(tracked_start "$rec" "$g") || continue
    if [ -n "$out" ]; then out="${out}"$'\n'"${g}"$'\t'"${s}"; else out="${g}"$'\t'"${s}"; fi
  done
  printf '%s\n' "$out"
}

tracked_prune() { # RECORDS: drop every group that is gone using its recorded start time
  local rec=$1 out="" g s
  while IFS=$'\t' read -r g s; do
    [ -n "$g" ] || continue
    _factory_check_group_gone "$g" "$s" && continue
    if [ -n "$out" ]; then out="${out}"$'\n'"${g}"$'\t'"${s}"; else out="${g}"$'\t'"${s}"; fi
  done <<< "$rec"
  printf '%s\n' "$out"
}

tracked_signal() { # SIGNAL RECORDS: check each group is still the recorded one before signalling
  local sig=$1 records=$2 g s
  while IFS=$'\t' read -r g s; do
    [ -n "$g" ] || continue
    _factory_check_group_gone "$g" "$s" && continue
    if ! kill -"$sig" -- -"$g" 2>/dev/null; then
      if [ "$g" = "${CHILD_GROUP:-}" ] && [ -n "${CHILD_PID:-}" ]; then
        kill -"$sig" "$CHILD_PID" 2>/dev/null || true
      fi
    fi
  done <<< "$records"
}

holder_pids() { # MARKER_FILE: pids of processes that inherited the marker file descriptor
  local marker=$1 d p f target pids=""
  [ -n "$marker" ] && [ -f "$marker" ] || return 0
  if [ -d /proc/self/fd ]; then
    for d in /proc/[0-9]*; do
      [ -d "$d/fd" ] || continue
      p=${d#/proc/}
      _factory_running_pid_plain "$p" || continue
      for f in "$d"/fd/*; do
        [ -e "$f" ] || continue
        target=$(readlink "$f" 2>/dev/null) || continue
        if [ "$target" = "$marker" ]; then
          pids="${pids:+$pids }$p"
          break
        fi
      done
    done
  elif command -v lsof >/dev/null 2>&1; then
    pids=$(lsof -t -- "$marker" 2>/dev/null | tr '\n' ' ') || pids=""
  fi
  [ -n "$pids" ] && printf '%s\n' "$pids"
  return 0
}

holder_groups() { # MARKER_FILE: process groups of processes holding the marker file descriptor
  local marker=$1 pids p pg out=""
  pids=$(holder_pids "$marker")
  [ -n "$pids" ] || return 0
  for p in $pids; do
    _factory_running_pid_plain "$p" || continue
    pg=$(LC_ALL=C ps -o pgid= -p "$p" 2>/dev/null | tr -d '[:space:]')
    _factory_running_pid_plain "$pg" || continue
    [ "$pg" = 0 ] && continue
    out="${out:+$out }$pg"
  done
  [ -n "$out" ] && printf '%s\n' "$out"
  return 0
}

capture_groups() { # RECORDS: add groups from the live process tree and marker holders
  local rec=$1 groups root
  root=${CHILD_GROUP:-${CHILD_PID:-}}
  groups=$(signal_process_groups)
  # shellcheck disable=SC2086
  rec=$(tracked_add "$rec" $root $groups)
  if [ -n "${MARKER_FILE:-}" ]; then
    # shellcheck disable=SC2046
    rec=$(tracked_add "$rec" $(holder_groups "$MARKER_FILE"))
  fi
  printf '%s\n' "$rec"
}

stop_leftover_group() {
  # After the command exits on its own, stop any background children left in its group or in any
  # descendant group tracked while it ran before freeing the slot, using TERM then KILL. Every
  # group keeps the start time recorded when first seen, is checked before signalling, and is
  # dropped once gone so a reused group number is never signalled.
  local grace=${FACTORY_CHECK_GROUP_GRACE_SECONDS:-5} max_ticks n=0
  case "$grace" in ''|*[!0-9]*) grace=5;; esac
  TRACKED_GROUPS=$(capture_groups "$TRACKED_GROUPS")
  TRACKED_GROUPS=$(tracked_prune "$TRACKED_GROUPS")
  record_extra_groups "$TRACKED_GROUPS"
  [ -n "$TRACKED_GROUPS" ] || return 0
  tracked_signal TERM "$TRACKED_GROUPS"
  max_ticks=$((grace * 10))
  while [ "$n" -lt "$max_ticks" ]; do
    TRACKED_GROUPS=$(tracked_prune "$TRACKED_GROUPS")
    record_extra_groups "$TRACKED_GROUPS"
    [ -n "$TRACKED_GROUPS" ] || return 0
    sleep 0.1
    n=$((n + 1))
  done
  if [ -n "${MARKER_FILE:-}" ]; then
    # shellcheck disable=SC2046
    TRACKED_GROUPS=$(tracked_add "$TRACKED_GROUPS" $(holder_groups "$MARKER_FILE"))
  fi
  TRACKED_GROUPS=$(tracked_prune "$TRACKED_GROUPS")
  record_extra_groups "$TRACKED_GROUPS"
  [ -n "$TRACKED_GROUPS" ] || return 0
  tracked_signal KILL "$TRACKED_GROUPS"
  n=0
  while [ "$n" -lt 10 ]; do
    TRACKED_GROUPS=$(tracked_prune "$TRACKED_GROUPS")
    record_extra_groups "$TRACKED_GROUPS"
    [ -n "$TRACKED_GROUPS" ] || return 0
    sleep 0.1
    n=$((n + 1))
  done
  TRACKED_GROUPS=$(tracked_prune "$TRACKED_GROUPS")
  record_extra_groups "$TRACKED_GROUPS"
  [ -n "$TRACKED_GROUPS" ] || return 0
  return 1
}

signal_process_groups() {
  # Print every process group in the check's process tree: the command group and any group a child
  # created (for example lock.sh with a command in its own group). Uses ps, and prints nothing
  # when it cannot read the process table so the caller still signals the recorded child group.
  local root=${CHILD_PID:-} grp=${CHILD_GROUP:-${CHILD_PID:-}} raw
  [ -n "$root" ] || return 0
  raw=$(LC_ALL=C ps -eo pid=,ppid=,pgid= 2>/dev/null) || return 0
  [ -n "$raw" ] || return 0
  printf '%s\n' "$raw" | awk -v root="$root" -v grp="$grp" '
    { pid[NR]=$1; ppid[NR]=$2; pg[NR]=$3; if ($1==root || $3==grp) in_tree[$1]=1 }
    END {
      changed=1
      while (changed) {
        changed=0
        for (i=1;i<=NR;i++) if (!(pid[i] in in_tree) && (ppid[i] in in_tree)) { in_tree[pid[i]]=1; changed=1 }
      }
      for (i=1;i<=NR;i++) if (pid[i] in in_tree) seen[pg[i]]=1
      for (g in seen) print g
    }'
}

record_extra_groups() { # RECORDS
  # Keep the live tracked groups and their first recorded start times in the ticket, so a group that
  # outlives the wrapper still keeps the ticket and its slot until the group is gone.
  local records=$1 json="[]" g s tmp
  [ -n "${TICKET:-}" ] && [ -f "$TICKET" ] || return 0
  while IFS=$'\t' read -r g s; do
    [ -n "$g" ] || continue
    _factory_running_pid_plain "$g" || continue
    json=$(jq -nc --argjson list "$json" --argjson pgid "$g" --arg start "$s" \
      '$list + [{pgid:$pgid,start:$start}]' 2>/dev/null) || return 0
  done <<< "$records"
  tmp=$(mktemp "${CHECKS_DIR}/.groups.XXXXXX" 2>/dev/null) || return 0
  if jq --argjson groups "$json" '.extraGroups=$groups' "$TICKET" > "$tmp" 2>/dev/null && [ -f "$TICKET" ]; then
    mv -f "$tmp" "$TICKET" 2>/dev/null || rm -f "$tmp"
  else
    rm -f "$tmp"
  fi
}

on_signal() { # EXIT_CODE
  local code=$1 wait_s=${FACTORY_CHECK_SIGNAL_WAIT_SECONDS:-10} deadline keep=0
  local groups new new_records n
  case "$wait_s" in ''|*[!0-9]*) wait_s=10;; esac
  trap '' TERM INT HUP
  if [ -n "${MARKER_FILE:-}" ]; then exec 9>&- 2>/dev/null || true; fi
  if [ -n "${CHILD_PID:-}" ]; then
    TRACKED_GROUPS=$(capture_groups "$TRACKED_GROUPS")
    TRACKED_GROUPS=$(tracked_prune "$TRACKED_GROUPS")
    record_extra_groups "$TRACKED_GROUPS"
    tracked_signal TERM "$TRACKED_GROUPS"
    deadline=$(( $(now_epoch) + wait_s ))
    while [ "$(now_epoch)" -lt "$deadline" ]; do
      groups=$(signal_process_groups)
      # shellcheck disable=SC2086
      new=$(tracked_new "$TRACKED_GROUPS" $groups)
      if [ -n "$new" ]; then
        # shellcheck disable=SC2086
        TRACKED_GROUPS=$(tracked_add "$TRACKED_GROUPS" $new)
        # shellcheck disable=SC2086
        new_records=$(tracked_records_for "$TRACKED_GROUPS" $new)
        tracked_signal TERM "$new_records"
      fi
      TRACKED_GROUPS=$(tracked_prune "$TRACKED_GROUPS")
      record_extra_groups "$TRACKED_GROUPS"
      [ -n "$TRACKED_GROUPS" ] || break
      sleep 0.1
    done
    if [ -n "${MARKER_FILE:-}" ]; then
      # shellcheck disable=SC2046
      TRACKED_GROUPS=$(tracked_add "$TRACKED_GROUPS" $(holder_groups "$MARKER_FILE"))
    fi
    TRACKED_GROUPS=$(tracked_prune "$TRACKED_GROUPS")
    record_extra_groups "$TRACKED_GROUPS"
    tracked_signal KILL "$TRACKED_GROUPS"
    wait "$CHILD_PID" 2>/dev/null || true
    deadline=$(( $(now_epoch) + 1 ))
    while [ "$(now_epoch)" -lt "$deadline" ]; do
      groups=$(signal_process_groups)
      # shellcheck disable=SC2086
      new=$(tracked_new "$TRACKED_GROUPS" $groups)
      if [ -n "$new" ]; then
        # shellcheck disable=SC2086
        TRACKED_GROUPS=$(tracked_add "$TRACKED_GROUPS" $new)
        # shellcheck disable=SC2086
        new_records=$(tracked_records_for "$TRACKED_GROUPS" $new)
        tracked_signal KILL "$new_records"
      fi
      TRACKED_GROUPS=$(tracked_prune "$TRACKED_GROUPS")
      record_extra_groups "$TRACKED_GROUPS"
      [ -n "$TRACKED_GROUPS" ] || break
      sleep 0.1
    done
    groups=$(signal_process_groups)
    # shellcheck disable=SC2086
    new=$(tracked_new "$TRACKED_GROUPS" $groups)
    if [ -n "$new" ]; then
      # shellcheck disable=SC2086
      TRACKED_GROUPS=$(tracked_add "$TRACKED_GROUPS" $new)
      # shellcheck disable=SC2086
      new_records=$(tracked_records_for "$TRACKED_GROUPS" $new)
      tracked_signal KILL "$new_records"
    fi
    TRACKED_GROUPS=$(tracked_prune "$TRACKED_GROUPS")
    record_extra_groups "$TRACKED_GROUPS"
    [ -n "$TRACKED_GROUPS" ] && keep=1
  elif [ "${STOPPING_LEFTOVER:-0}" = 1 ] && [ -n "${TRACKED_GROUPS:-}" ]; then
    # A signal during the leftover grace period must still KILL every leftover group before the slot
    # can be freed; otherwise the wrapper exits leaving the leftover running.
    TRACKED_GROUPS=$(tracked_prune "$TRACKED_GROUPS")
    tracked_signal KILL "$TRACKED_GROUPS"
    n=0
    while [ "$n" -lt 10 ]; do
      TRACKED_GROUPS=$(tracked_prune "$TRACKED_GROUPS")
      [ -n "$TRACKED_GROUPS" ] || break
      sleep 0.1
      n=$((n + 1))
    done
    [ -n "${TRACKED_GROUPS:-}" ] && keep=1
    record_extra_groups "$TRACKED_GROUPS"
  fi
  if [ -n "${MARKER_FILE:-}" ]; then rm -f "$MARKER_FILE" 2>/dev/null || true; MARKER_FILE=""; fi
  if [ -n "${TICKET:-}" ] && [ "$keep" = 0 ]; then rm -f "$TICKET" 2>/dev/null || true; fi
  exit "$code"
}
trap 'on_signal 143' TERM
trap 'on_signal 130' INT
trap 'on_signal 129' HUP

# A nested call inside a live ticket in the same queue directory runs its command directly.
if [ -n "${FACTORY_CHECK_TICKET:-}" ] && [ -f "$FACTORY_CHECK_TICKET" ]; then
  tdir=${FACTORY_CHECK_TICKET%/*}
  [ -n "$tdir" ] || tdir=/
  tdir=$(CDPATH='' cd -- "$tdir" 2>/dev/null && pwd -P) || tdir=""
  qdir=$(CDPATH='' cd -- "$CHECKS_DIR" 2>/dev/null && pwd -P) || qdir=""
  if [ -n "$tdir" ] && [ -n "$qdir" ] && [ "$tdir" = "$qdir" ]; then
    if ! ticket_dead "$FACTORY_CHECK_TICKET"; then
      restore_caller_env
      exec "$@" || exit $?
    fi
  fi
fi

if ! mkdir_out=$(mkdir -p "$CHECKS_DIR" 2>&1); then
  echo "with-check: cannot create check queue directory $CHECKS_DIR${mkdir_out:+: $mkdir_out}" >&2
  exit 75
fi
CHECKS_DIR=$(CDPATH='' cd -- "$CHECKS_DIR" 2>/dev/null && pwd -P) || {
  echo "with-check: cannot read check queue directory $CHECKS_DIR" >&2
  exit 75
}

publish_ticket() {
  local n f fb tmp g gb seen higher rnd
  while :; do
    n=$(( $(highest_ticket_number) + 1 ))
    rnd=$(od -An -N4 -tx1 /dev/urandom 2>/dev/null | tr -d ' \t\n')
    [ -n "$rnd" ] || rnd=$(printf '%04x%04x' "$RANDOM" "$RANDOM")
    f=$(printf '%s/%010d-%s-%s.json' "$CHECKS_DIR" "$n" "$$" "$rnd")
    if ! tmp=$(mktemp "$CHECKS_DIR/.ticket.XXXXXX" 2>&1); then
      echo "with-check: cannot write check queue $CHECKS_DIR: $tmp" >&2
      exit 75
    fi
    if ! jq -nc --argjson pid "$$" --arg start "$RUNNER_START" --arg ex "$EXCLUSIVE" --arg at "$(date -u +%FT%TZ)" \
      '{pid:$pid,start:$start,exclusive:(if $ex=="" then null else $ex end),at:$at}' > "$tmp" 2>/dev/null; then
      rm -f "$tmp"
      echo "with-check: cannot write check ticket in $CHECKS_DIR" >&2
      exit 75
    fi
    if ! mv -f "$tmp" "$f" 2>/dev/null; then
      rm -f "$tmp"
      echo "with-check: cannot write check ticket in $CHECKS_DIR" >&2
      exit 75
    fi
    TICKET=$f
    fb=${f##*/}
    higher=0
    seen=0
    while IFS= read -r g; do
      [ -n "$g" ] || continue
      gb=${g##*/}
      if [ "$gb" = "$fb" ]; then seen=1; continue; fi
      if [ "$seen" = 1 ]; then higher=1; break; fi
    done <<< "$( (for g in "$CHECKS_DIR"/[0-9]*-*.json; do [ -f "$g" ] && printf '%s\n' "$g"; done) | LC_ALL=C sort )"
    if [ "$higher" = 1 ]; then
      rm -f "$TICKET" 2>/dev/null || true
      TICKET=""
      continue
    fi
    break
  done
}

publish_ticket
export FACTORY_CHECK_TICKET="$TICKET"

POLL="${FACTORY_CHECK_POLL_SECONDS:-${FACTORY_CHECK_POLL:-${FACTORY_CHECK_POLL_INTERVAL:-2}}}"
if ! [[ "$POLL" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then POLL=2; fi
WAIT_MAX="${FACTORY_CHECK_WAIT_MAX_MIN:-120}"
case "$WAIT_MAX" in ''|*[!0-9]*) WAIT_MAX=120;; esac
WAIT_MAX=$((10#$WAIT_MAX))
deadline=$(( $(now_epoch) + WAIT_MAX * 60 ))
waited=0
last_wait_msg=0
limit=4

while :; do
  limit=$(max_concurrent_checks)
  ahead_count=0
  ahead_individual=0
  ahead_same_excl=0
  excl_names=()
  own_base=${TICKET##*/}
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    base=${f##*/}
    [ "$base" = "$own_base" ] && break
    ahead_individual=$((ahead_individual + 1))
    texcl=$(ticket_exclusive "$f")
    if [ -n "$texcl" ]; then
      if [ -n "$EXCLUSIVE" ] && [ "$texcl" = "$EXCLUSIVE" ]; then ahead_same_excl=1; fi
      seen_excl=0
      for ename in "${excl_names[@]}"; do
        [ "$ename" = "$texcl" ] && { seen_excl=1; break; }
      done
      if [ "$seen_excl" = 0 ]; then
        excl_names+=("$texcl")
        ahead_count=$((ahead_count + 1))
      fi
    else
      ahead_count=$((ahead_count + 1))
    fi
  done <<< "$(list_live_tickets)"
  if [ "$ahead_count" -lt "$limit" ] && [ "$ahead_same_excl" = 0 ]; then
    if [ "$waited" = 1 ]; then
      echo "with-check: starting check: position $((ahead_individual + 1)) in the queue, limit $limit" >&2
    fi
    break
  fi
  # A check already holding a slot has asked for the e2e lock. Release the lock and retry after it
  # finishes instead of waiting for a slot while holding the lock that check needs (F13 deadlock).
  if [ -n "${_FACTORY_CHECK_LOCK_DIR:-}" ] && [ "${_FACTORY_CHECK_LOCK_DIR##*/}" = e2e ] \
     && _factory_e2e_nested_pending "$_FACTORY_CHECK_LOCK_DIR"; then
    rm -f "$TICKET" 2>/dev/null || true
    TICKET=""
    if : > "$_FACTORY_CHECK_LOCK_DIR/.yield-$$" 2>/dev/null; then
      exit 97
    fi
    echo "with-check: cannot yield the e2e lock to a nested check in $_FACTORY_CHECK_LOCK_DIR" >&2
    exit 1
  fi
  now=$(now_epoch)
  if [ "$now" -ge "$deadline" ]; then
    rm -f "$TICKET" 2>/dev/null || true
    echo "with-check: timeout waiting for a free check slot after $WAIT_MAX minutes" >&2
    exit 75
  fi
  if [ "$waited" = 0 ] || [ $((now - last_wait_msg)) -ge 60 ]; then
    echo "with-check: waiting for a free check slot: position $((ahead_individual + 1)) in the queue, limit $limit" >&2
    waited=1
    last_wait_msg=$now
  fi
  sleep "$POLL"
done

START_STAMP="$TICKET.go"
rm -f "$START_STAMP" 2>/dev/null || true
start_check_child() {
  local n=1 live
  trap - TERM INT HUP
  while [ ! -e "$START_STAMP" ]; do
    if ! kill -0 "$RUNNER_PID" 2>/dev/null; then exit 1; fi
    if [ "$n" = 0 ] && [ -n "$RUNNER_START" ]; then
      live=$(_factory_process_start "$RUNNER_PID" 2>/dev/null) || live=""
      if [ -n "$live" ] && [ "$live" != "$RUNNER_START" ]; then exit 1; fi
    fi
    n=$(( (n + 1) % 10 ))
    sleep 0.05
  done
  rm -f "$START_STAMP" 2>/dev/null || true
  [ -f "$TICKET" ] || exit 1
  restore_caller_env
  exec "$@"
}
mark_starting
MARKER_FILE=""
if MARKER_FILE=$(mktemp "$CHECKS_DIR/.holder.XXXXXX" 2>/dev/null); then
  exec 9>"$MARKER_FILE"
else
  MARKER_FILE=""
fi
if [ -t 0 ]; then
  set -m
  start_check_child "$@" </dev/null &
  CHILD_PID=$!
  set +m
else
  set -m
  start_check_child "$@" &
  CHILD_PID=$!
  set +m
fi
if [ -n "$MARKER_FILE" ]; then exec 9>&-; fi
CHILD_GROUP=$(LC_ALL=C ps -o pgid= -p "$CHILD_PID" 2>/dev/null | tr -d '[:space:]')
_factory_running_pid_plain "$CHILD_GROUP" || CHILD_GROUP=$CHILD_PID
if ! record_child "$CHILD_GROUP" || ! update_lock_child "$CHILD_GROUP" || ! : > "$START_STAMP" 2>/dev/null; then
  kill -KILL -- -"$CHILD_GROUP" 2>/dev/null || kill -KILL "$CHILD_PID" 2>/dev/null || true
  wait "$CHILD_PID" 2>/dev/null || true
  CHILD_PID=""
  rm -f "$TICKET" "$START_STAMP" ${MARKER_FILE:+"$MARKER_FILE"} 2>/dev/null || true
  TICKET=""
  MARKER_FILE=""
  echo "with-check: could not record the check child in $CHECKS_DIR" >&2
  exit 1
fi

rc=0
TRACKED_GROUPS="${CHILD_GROUP}"$'\t'"${CHILD_START}"
track_ticks=0
while :; do
  before=$TRACKED_GROUPS
  groups=$(signal_process_groups)
  # shellcheck disable=SC2086
  new=$(tracked_new "$TRACKED_GROUPS" $groups)
  if [ -n "$new" ]; then
    # shellcheck disable=SC2086
    TRACKED_GROUPS=$(tracked_add "$TRACKED_GROUPS" $new)
  fi
  TRACKED_GROUPS=$(tracked_prune "$TRACKED_GROUPS")
  [ "$TRACKED_GROUPS" = "$before" ] || record_extra_groups "$TRACKED_GROUPS"
  kill -0 "$CHILD_PID" 2>/dev/null || break
  if [ "$track_ticks" -lt 20 ]; then sleep 0.05; else sleep 0.25; fi
  track_ticks=$((track_ticks + 1))
done
wait "$CHILD_PID" || rc=$?
CHILD_PID=""
STOPPING_LEFTOVER=1
if stop_leftover_group; then
  STOPPING_LEFTOVER=0
  rm -f "$TICKET" "$START_STAMP" 2>/dev/null || true
  TICKET=""
else
  STOPPING_LEFTOVER=0
  echo "with-check: leftover processes in group $CHILD_GROUP did not stop; keeping its ticket" >&2
fi
if [ -n "$MARKER_FILE" ]; then rm -f "$MARKER_FILE" 2>/dev/null || true; MARKER_FILE=""; fi
rm -f "$START_STAMP" 2>/dev/null || true
exit "$rc"
}
main "$@"
