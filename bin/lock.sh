#!/bin/bash
# lock.sh acquire NAME OWNER [MAX_AGE_MIN]   exit 0 if acquired, 1 if held by someone else
# lock.sh release NAME [OWNER]   with OWNER, only release when owner.json still names OWNER
# lock.sh refresh NAME OWNER   update the lock's since time when OWNER still holds it, exit 0 refreshed, 1 otherwise
# lock.sh show NAME [MAX_AGE_MIN]   print owner, exit 0 if held and not stale, 1 otherwise
# lock.sh show-dir NAME [MAX_AGE_MIN]   judge the on-disk lock directory state/locks/NAME itself, with no project needed
# lock.sh with NAME MAX_WAIT_MIN -- COMMAND...   run COMMAND while holding the lock (waits up to MAX_WAIT_MIN in arrival order)
# Lock waiters publish ordered tickets under state/locks/.wait-<name> and print their position and limit while they wait.
# Locks are directories under state/locks; a lock older than MAX_AGE_MIN (default 90) is stale and is taken over,
# except a lock taken by lock.sh with while its recorded holder pid or process group is still alive.
# The logical merge-queue lock is per repository (state/locks/merge-queue-<slug>), so each repository merges on its own
# while one merge at a time still holds within a repository. An upgrade keeps honouring an old shared
# state/locks/merge-queue directory: a held one refuses every repository, and an in-flight old holder can still refresh and release it.
# While the install lock is held, acquiring a pr-<N>, merge-queue or merge-queue-<slug>, e2e, settings, start-<slug>-<KEY> or capacity lock refuses
# and re-checks after creating its directory, releasing it if an install started in between, so no new lock holder starts during an installation.
# show and show-dir are read-only queries: they answer with their normal exit codes during file replacement, write no running record and never
# wait on state/replacing.json. Decide this from the first argument before sourcing lib.sh; they are the only queries that skip the marker.
case "${1:-}" in
  show|show-dir)
    FACTORY_READONLY=1
    export FACTORY_READONLY
    _FACTORY_QUERY_ONLY=1;;
esac
. "$(dirname "$0")/lib.sh"
if [ "${1:-}" = show-dir ]; then
  case "${2:-}" in
    ""|*/*) echo "lock.sh show-dir needs an on-disk lock name" >&2; exit 2;;
  esac
  LOCK_DIR="$LOCKS/$2"
else
  LOCK_DIR=$(lock_dir "$2") || exit 2
fi
LEGACY_MERGE_DIR="$LOCKS/merge-queue"
ACQUIRE_GRACE_SEC=${ACQUIRE_GRACE_SEC:-10}
# Write owner.json via a temp file in the same directory and mv it into place, so a
# concurrent reader only ever sees it missing or complete, never truncated/empty.
# Locks taken by lock.sh with record the holder pid and start time at once, before any command starts,
# and the command's own process group once it is forked. A dead holder with no recorded group therefore
# never keeps the lock, and no caller process group is ever recorded.
write_owner() { # DIR OWNER [PID START PGID GROUP_START]
  local tmp; tmp=$(mktemp "$1/owner.json.XXXXXX") || return 1
  if [ "$#" -ge 5 ] && [ -n "${5:-}" ]; then
    if ! jq -nc --arg owner "$2" --arg since "$(date -u +%FT%TZ)" --argjson holderPid "$3" \
      --arg holderStart "$4" --argjson holderPgid "$5" --arg groupStart "${6:-}" \
      '{owner:$owner,since:$since,holderPid:$holderPid,holderStart:$holderStart,holderPgid:$holderPgid}
       + (if $groupStart != "" then {groupStart:$groupStart} else {} end)' > "$tmp"; then
      rm -f "$tmp"; return 1
    fi
  elif [ "$#" -ge 4 ]; then
    if ! jq -nc --arg owner "$2" --arg since "$(date -u +%FT%TZ)" --argjson holderPid "$3" \
      --arg holderStart "$4" \
      '{owner:$owner,since:$since,holderPid:$holderPid,holderStart:$holderStart}' > "$tmp"; then
      rm -f "$tmp"; return 1
    fi
  else
    echo "{\"owner\":\"$2\",\"since\":\"$(date -u +%FT%TZ)\"}" > "$tmp"
  fi
  mv -f "$tmp" "$1/owner.json"
}
lock_write_owner() { # DIR OWNER [PID START PGID GROUP_START]
  if [ -n "${3:-}" ]; then
    if [ -n "${5:-}" ]; then write_owner "$1" "$2" "$3" "$4" "$5" "${6:-}"; else write_owner "$1" "$2" "$3" "$4"; fi
  else
    write_owner "$1" "$2"
  fi
}
# acquire creates the directory before writing owner.json, so a directory without owner.json,
# or with an owner.json whose since is empty or unparsable JSON (the write landed but the content
# did not, or never completed), is held only during the short acquisition grace period. Returns
# 0 while the lock directory's mtime age is still under ACQUIRE_GRACE_SEC, 1 once it is an
# abandoned acquisition. Used by both acquire and show so they agree on when an ownerless
# directory stops blocking.
ownerless_within_grace() { # DIR
  local mtime; mtime=$(date -r "$1" +%s 2>/dev/null) || return 1
  [ $(( $(now_epoch) - mtime )) -lt "$ACQUIRE_GRACE_SEC" ]
}
# dir_mtime_age_min DIR: minutes since the lock directory's own mtime. Used by lock_check when
# owner.json has a since value present but unparsable (garbage, not a timestamp), so that
# unreadable state counts as held for the same MAX_AGE_MIN as a normal lock rather than the short
# acquisition grace period, and is still taken over once the directory is that old. Returns 1
# only when the directory's own mtime cannot be read.
dir_mtime_age_min() { # DIR
  local mtime; mtime=$(date -r "$1" +%s 2>/dev/null) || return 1
  printf '%s\n' $(( ( $(now_epoch) - mtime ) / 60 ))
}
# lock_check DIR MAX_AGE_MIN: classify a lock directory with the same rules as show. Returns 0 when held and
# fresh, 2 when stale (LOCK_CHECK_AGE minutes old, by owner since or by directory mtime), 3 when ownerless
# after the grace period, 4 when a lock.sh with holder pid is dead and its recorded process group is gone
# or no group was recorded yet, and 1 when the directory is absent. A lock with a holder pid stays held
# while its holder pid is alive or its recorded command group is alive, regardless of age, so a long queue
# wait cannot make a live e2e holder stale. acquire and show both call this, so they never disagree on
# whether a lock, including one whose since cannot be parsed, is held or stale.
lock_check() { # DIR MAX_AGE_MIN
  local d=$1 max=${2:-90} since epoch age hp hg hs gs
  LOCK_CHECK_AGE=""
  [ -d "$d" ] || return 1
  if [ -f "$d/owner.json" ]; then
    hp=$(jq -r 'if (.holderPid|type)=="number" and .holderPid==(.holderPid|floor) and .holderPid>0 then (.holderPid|tostring) elif (.pid|type)=="number" and .pid==(.pid|floor) and .pid>0 then (.pid|tostring) else empty end' "$d/owner.json" 2>/dev/null)
    hg=$(jq -r 'if (.holderPgid|type)=="number" and .holderPgid==(.holderPgid|floor) and .holderPgid>0 then (.holderPgid|tostring) elif (.pgid|type)=="number" and .pgid==(.pgid|floor) and .pgid>0 then (.pgid|tostring) else empty end' "$d/owner.json" 2>/dev/null)
    if [ -n "$hp" ]; then
      hs=$(jq -r 'if (.holderStart|type)=="string" then .holderStart elif (.start|type)=="string" then .start else "" end' "$d/owner.json" 2>/dev/null)
      if _factory_check_pid_dead "$hp" "$hs"; then
        if [ -n "$hg" ]; then
          gs=$(jq -r 'if (.groupStart|type)=="string" then .groupStart else "" end' "$d/owner.json" 2>/dev/null)
          if [ -z "$gs" ] && [ "$hp" = "$hg" ]; then gs=$hs; fi
          if _factory_check_group_gone "$hg" "$gs"; then return 4; fi
          return 0
        fi
        # The command only starts after its group is recorded, so a dead holder without one never started it.
        return 4
      fi
      # The holder pid is still alive, so age never expires this lock.
      return 0
    fi
    since=$(jq -r .since "$d/owner.json" 2>/dev/null)
    if [ -n "$since" ] && [ "$since" != null ]; then
      if epoch=$(iso_to_epoch "$since" 2>/dev/null); then
        age=$(( ( $(now_epoch) - epoch ) / 60 ))
      else
        # since is present but cannot be parsed (and owner.json is written atomically, so this is
        # corruption, not a mid-write read): a lock state that cannot be read counts as held, judged
        # by the lock directory's own mtime instead of crashing on an empty arithmetic operand.
        age=$(dir_mtime_age_min "$d") || age=""
      fi
      if [ -n "$age" ]; then
        if [ "$age" -lt "$max" ]; then return 0; fi
        LOCK_CHECK_AGE=$age
        return 2
      fi
    fi
  fi
  ownerless_within_grace "$d" && return 0
  return 3
}
# The install lock excludes new pr-<N>, merge-queue and merge-queue-<slug>, e2e, settings, worker start and capacity holders for its whole critical section, not only at a scan.
blocked_by_install() { # NAME
  case "$1" in
    install) return 1;;
    pr-*|merge-queue|merge-queue-*|e2e|settings|start-*|capacity) ;;
    *) return 1;;
  esac
  local LOCK_DIR
  LOCK_DIR=$(lock_dir install)
  show install >/dev/null 2>&1
}
acquire() { # NAME OWNER MAXAGE [HOLDER_PID HOLDER_START HOLDER_PGID [GROUP_START]]
  local d="$LOCK_DIR" max=${3:-90} name="$1" owner="$2"
  local hp=${4:-} hs=${5:-} hg=${6:-} gs=${7:-}
  blocked_by_install "$name" && return 1
  if [ "$name" = merge-queue ]; then
    lock_check "$LEGACY_MERGE_DIR" "$max"
    case $? in
      0) return 1;;
      2) rm -rf "$LEGACY_MERGE_DIR"; log "" lock "stale lock merge-queue (age ${LOCK_CHECK_AGE}m) taken over by $owner";;
      3) rm -rf "$LEGACY_MERGE_DIR"; log "" lock "stale ownerless lock merge-queue taken over by $owner";;
      4) rm -rf "$LEGACY_MERGE_DIR"; log "" lock "dead lock merge-queue: holder was dead, taken over by $owner";;
    esac
  fi
  if mkdir_lock "$d"; then
    lock_write_owner "$d" "$owner" "$hp" "$hs" "$hg" "$gs" || return 1
  else
    # Classify the existing directory with the same lock_check show() uses, so acquire never
    # disagrees with it, including an owner.json whose since cannot be parsed (judged by the
    # directory's own mtime there, instead of crashing on an empty arithmetic operand here).
    lock_check "$d" "$max"
    case $? in
      0) return 1;;
      2) rm -rf "$d"; log "" lock "stale lock $name (age ${LOCK_CHECK_AGE}m) taken over by $owner"
         mkdir_lock "$d" && lock_write_owner "$d" "$owner" "$hp" "$hs" "$hg" "$gs" || return 1;;
      4) rm -rf "$d"; log "" lock "dead lock $name: holder was dead, taken over by $owner"
         mkdir_lock "$d" && lock_write_owner "$d" "$owner" "$hp" "$hs" "$hg" "$gs" || return 1;;
      *) rm -rf "$d"; log "" lock "stale ownerless lock $name taken over by $owner"
         mkdir_lock "$d" && lock_write_owner "$d" "$owner" "$hp" "$hs" "$hg" "$gs" || return 1;;
    esac
  fi
  # An install may have taken the install lock while this lock was being created. Yield to it and remove only
  # the lock this call just wrote, so the installer's safety scan and this acquisition cannot both think they won.
  if blocked_by_install "$name"; then
    [ "$(jq -r .owner "$d/owner.json" 2>/dev/null)" = "$owner" ] && rm -rf "$d"
    return 1
  fi
  return 0
}
show() { # NAME MAX_AGE_MIN  print owner, exit 0 if held and not stale
  local d="$LOCK_DIR" max=${2:-90} owner
  if [ "$1" = merge-queue ] && [ ! -d "$d" ] && [ -d "$LEGACY_MERGE_DIR" ]; then d="$LEGACY_MERGE_DIR"; fi
  lock_check "$d" "$max" || return 1
  # lock_check held it (fresh by since, or by the lock directory's mtime when since could not be
  # parsed, or ownerless within the acquisition grace period). Print the real owner when owner.json
  # names one readably, "unknown" otherwise, the same as the ownerless case always has.
  owner=$(jq -r '.owner // empty' "$d/owner.json" 2>/dev/null)
  [ -n "$owner" ] && [ "$owner" != null ] || owner=unknown
  printf '%s\n' "$owner"
}
release() { # NAME [OWNER]
  local d="$LOCK_DIR"
  if [ "$1" = merge-queue ] && [ ! -d "$d" ] && [ -d "$LEGACY_MERGE_DIR" ]; then d="$LEGACY_MERGE_DIR"; fi
  [ -d "$d" ] || return 0
  if [ -n "${2:-}" ]; then
    [ "$(jq -r .owner "$d/owner.json" 2>/dev/null)" = "$2" ] || return 1
  fi
  rm -rf "$d"
}
refresh() { # NAME OWNER
  local d="$LOCK_DIR"
  [ -n "${2:-}" ] || return 1
  if [ "$1" = merge-queue ] && [ ! -d "$d" ] && [ -d "$LEGACY_MERGE_DIR" ]; then d="$LEGACY_MERGE_DIR"; fi
  [ -d "$d" ] || return 1
  [ "$(jq -r .owner "$d/owner.json" 2>/dev/null)" = "$2" ] || return 1
  write_owner "$d" "$2"
}
case $1 in
 acquire) acquire "$2" "$3" "$4";;
 release) release "$2" "${3:-}";;
 refresh) refresh "$2" "${3:-}";;
 show) show "$2" "$3";;
 show-dir) show "$2" "$3";;
 with) NAME=$2; WAIT=$3; shift 4
   case "${1##*/}" in
     with-check.sh)
       # with-check updates these to the actual command group once its child starts,
       # so the lock stays held while that group lives even if both wrappers are killed.
       export _FACTORY_CHECK_LOCK_DIR="$LOCK_DIR"
       export _FACTORY_CHECK_LOCK_OWNER="pid$$";;
   esac
   HOLDER_START=$(_factory_process_start "$$")
   end=$(( $(now_epoch) + WAIT*60 ))
   WAITED=0
   LAST_WAIT_MSG=0
   WAIT_SLEEP="${FACTORY_LOCK_WAIT_SLEEP:-1}"
   case "$WAIT_SLEEP" in ''|*[!0-9.]*) WAIT_SLEEP=1;; esac
   CHILD_PID=""
   LOCK_RELEASED=0
   WAIT_TICKET=""
   NESTED_MARKER=""
   WAIT_QUEUE="$LOCKS/.wait-${LOCK_DIR##*/}"
   cleanup_wait_ticket() {
     if [ -n "${WAIT_TICKET:-}" ]; then rm -f "$WAIT_TICKET" 2>/dev/null || true; WAIT_TICKET=""; fi
   }
   cleanup_nested_marker() {
     if [ -n "${NESTED_MARKER:-}" ]; then rm -f "$NESTED_MARKER" 2>/dev/null || true; NESTED_MARKER=""; fi
   }
   release_own_lock() {
     [ "$LOCK_RELEASED" = 0 ] || return 0
     LOCK_RELEASED=1
     release "$NAME" "pid$$" || true
   }
   is_nested_check() {
     local t=${FACTORY_CHECK_TICKET:-} tdir qdir
     [ -n "$t" ] && [ -f "$t" ] || return 1
     tdir=${t%/*}
     [ -n "$tdir" ] || tdir=/
     tdir=$(CDPATH='' cd -- "$tdir" 2>/dev/null && pwd -P) || return 1
     qdir=$(CDPATH='' cd -- "$SF/state/checks" 2>/dev/null && pwd -P) || return 1
     [ "$tdir" = "$qdir" ]
   }
   publish_nested_marker() {
     local tmp rnd
     mkdir -p "$WAIT_QUEUE" 2>/dev/null || return 0
     rnd=$(od -An -N4 -tx1 /dev/urandom 2>/dev/null | tr -d ' \t\n')
     [ -n "$rnd" ] || rnd=$(printf '%04x%04x' "$RANDOM" "$RANDOM")
     NESTED_MARKER="$WAIT_QUEUE/.nested-$$-$rnd.json"
     tmp=$(mktemp "$WAIT_QUEUE/.nesttmp.XXXXXX" 2>/dev/null) || { NESTED_MARKER=""; return 0; }
     if jq -nc --argjson pid "$$" --arg start "$HOLDER_START" '{pid:$pid,start:$start}' > "$tmp" 2>/dev/null \
        && mv -f "$tmp" "$NESTED_MARKER" 2>/dev/null; then
       return 0
     fi
     rm -f "$tmp" 2>/dev/null || true
     NESTED_MARKER=""
   }
   wait_ticket_dead() { # FILE
     local f=$1 base pid parsed rpid rstart
     base=${f##*/}
     pid=${base#*-}
     pid=${pid%%-*}
     if [ ! -r "$f" ]; then
       _factory_running_pid_gone "$pid" && return 0
       return 1
     fi
     parsed=$(jq -r 'if (type=="object") and ((.pid|type)=="number") and (.pid==(.pid|floor)) and (.pid>0) and ((.start|type)=="string") then "ok" else empty end' "$f" 2>/dev/null) || parsed=""
     if [ "$parsed" != ok ]; then
       _factory_running_pid_gone "$pid" && return 0
       return 1
     fi
     rpid=$(jq -r '.pid|tostring' "$f" 2>/dev/null)
     rstart=$(jq -r '.start' "$f" 2>/dev/null)
     _factory_check_pid_dead "$rpid" "$rstart"
   }
   list_live_wait_tickets() {
     local sorted f
     sorted=$( (for f in "$WAIT_QUEUE"/[0-9]*-*.json; do [ -f "$f" ] && printf '%s\n' "$f"; done) | LC_ALL=C sort )
     [ -n "$sorted" ] || return 0
     while IFS= read -r f; do
       [ -n "$f" ] || continue
       if wait_ticket_dead "$f"; then
         rm -f "$f" 2>/dev/null || true
       else
         printf '%s\n' "$f"
       fi
     done <<< "$sorted"
   }
   highest_wait_number() {
     local f base n max=0
     for f in "$WAIT_QUEUE"/[0-9]*-*.json; do
       [ -f "$f" ] || continue
       base=${f##*/}
       n=${base%%-*}
       _factory_running_pid_plain "$n" || continue
       n=$((10#$n))
       [ "$n" -gt "$max" ] && max=$n
     done
     printf '%s\n' "$max"
   }
   publish_wait_ticket() {
     local n f tmp g gb seen higher rnd
     if ! mkdir -p "$WAIT_QUEUE" 2>/dev/null; then
       echo "lock: cannot create wait queue $WAIT_QUEUE" >&2
       exit 75
     fi
     while :; do
       n=$(( $(highest_wait_number) + 1 ))
       rnd=$(od -An -N4 -tx1 /dev/urandom 2>/dev/null | tr -d ' \t\n')
       [ -n "$rnd" ] || rnd=$(printf '%04x%04x' "$RANDOM" "$RANDOM")
       f=$(printf '%s/%010d-%s-%s.json' "$WAIT_QUEUE" "$n" "$$" "$rnd")
       if ! tmp=$(mktemp "$WAIT_QUEUE/.ticket.XXXXXX" 2>/dev/null); then
         echo "lock: cannot write a wait ticket in $WAIT_QUEUE" >&2
         exit 75
       fi
       if ! jq -nc --argjson pid "$$" --arg start "$HOLDER_START" '{pid:$pid,start:$start}' > "$tmp" 2>/dev/null; then
         rm -f "$tmp"
         echo "lock: cannot write a wait ticket in $WAIT_QUEUE" >&2
         exit 75
       fi
       if ! mv -f "$tmp" "$f" 2>/dev/null; then
         rm -f "$tmp"
         echo "lock: cannot write a wait ticket in $WAIT_QUEUE" >&2
         exit 75
       fi
       WAIT_TICKET=$f
       fb=${f##*/}
       higher=0
       seen=0
       while IFS= read -r g; do
         [ -n "$g" ] || continue
         gb=${g##*/}
         if [ "$gb" = "$fb" ]; then seen=1; continue; fi
         if [ "$seen" = 1 ]; then higher=1; break; fi
       done <<< "$( (for g in "$WAIT_QUEUE"/[0-9]*-*.json; do [ -f "$g" ] && printf '%s\n' "$g"; done) | LC_ALL=C sort )"
       if [ "$higher" = 1 ]; then
         rm -f "$WAIT_TICKET" 2>/dev/null || true
         WAIT_TICKET=""
         continue
       fi
       break
     done
   }
   wait_ticket_is_front() {
     local own_base=${WAIT_TICKET##*/} f first=""
     while IFS= read -r f; do
       [ -n "$f" ] || continue
       first=${f##*/}
       break
     done <<< "$(list_live_wait_tickets)"
     [ "$first" = "$own_base" ]
   }
   wait_position() {
     local own_base=${WAIT_TICKET##*/} f base ahead=0 held=0
     while IFS= read -r f; do
       [ -n "$f" ] || continue
       base=${f##*/}
       [ "$base" = "$own_base" ] && break
       ahead=$((ahead + 1))
     done <<< "$(list_live_wait_tickets)"
     [ -d "$LOCK_DIR" ] && held=1
     printf '%s\n' $((ahead + held + 1))
   }
   owner_group() { # PGID when owner.json still names pid$$
     local f="$LOCK_DIR/owner.json" owner pg
     [ -f "$f" ] || return 0
     owner=$(jq -r '.owner // empty' "$f" 2>/dev/null) || return 0
     [ "$owner" = "pid$$" ] || return 0
     pg=$(jq -r 'if (.holderPgid|type)=="number" and .holderPgid>0 then (.holderPgid|tostring) else empty end' "$f" 2>/dev/null) || return 0
     [ -n "$pg" ] && printf '%s\n' "$pg"
   }
   stop_leftover_groups() {
     # After the command exits on its own, do not wait forever for a background child left in its
     # process group: stop what remains with TERM, then KILL after a grace period, and release.
     local grace=${FACTORY_LOCK_GROUP_GRACE_SECONDS:-5} max_ticks groups="" g alive=0 n=0 pg
     case "$grace" in ''|*[!0-9]*) grace=5;; esac
     if [ -n "${CHILD_PGID:-}" ]; then groups="$CHILD_PGID"
     elif [ -n "${CHILD_PID:-}" ]; then groups="$CHILD_PID"
     fi
     pg=$(owner_group)
     if [ -n "$pg" ]; then
       case " $groups " in
         *" $pg "*) ;;
         *) groups="${groups:+$groups }$pg";;
       esac
     fi
     [ -n "$groups" ] || return 0
     for g in $groups; do
       if ! _factory_check_group_gone "$g"; then alive=1; break; fi
     done
     [ "$alive" = 0 ] && return 0
     for g in $groups; do
       _factory_check_group_gone "$g" || kill -TERM -- -"$g" 2>/dev/null || true
     done
     max_ticks=$((grace * 10))
     while [ "$n" -lt "$max_ticks" ]; do
       alive=0
       for g in $groups; do
         _factory_check_group_gone "$g" || { alive=1; break; }
       done
       [ "$alive" = 0 ] && return 0
       sleep 0.1
       n=$((n + 1))
     done
     for g in $groups; do
       _factory_check_group_gone "$g" || kill -KILL -- -"$g" 2>/dev/null || true
     done
     n=0
     while [ "$n" -lt 10 ]; do
       alive=0
       for g in $groups; do
         _factory_check_group_gone "$g" || { alive=1; break; }
       done
       [ "$alive" = 0 ] && return 0
       sleep 0.1
       n=$((n + 1))
     done
     echo "lock: leftover process group still running after KILL for $NAME" >&2
     return 1
   }
   on_lock_signal() { # SIGNAL EXIT_CODE
     # Wait longer than a wrapped with-check.sh (10 seconds) before KILL, so with-check can
     # KILL its own command group instead of being killed first and leaving the command running.
     local signal=$1 code=$2 n=0 wait_s=${FACTORY_LOCK_SIGNAL_WAIT_SECONDS:-15} max_ticks groups="" g alive=0 pg
     case "$wait_s" in ''|*[!0-9]*) wait_s=15;; esac
     max_ticks=$((wait_s * 10))
     trap '' TERM INT HUP
     cleanup_wait_ticket
     if [ -n "${CHILD_PID:-}" ]; then groups="$CHILD_PID"; fi
     pg=$(owner_group)
     if [ -n "$pg" ] && [ "$pg" != "${CHILD_PID:-}" ]; then groups="$groups $pg"; fi
     if [ -n "$groups" ]; then
       for g in $groups; do
         kill -"$signal" -- -"$g" 2>/dev/null || kill -"$signal" "$g" 2>/dev/null || true
       done
       while [ "$n" -lt "$max_ticks" ]; do
         alive=0
         for g in $groups; do
           if kill -0 -- -"$g" 2>/dev/null; then alive=1; break; fi
         done
         [ "$alive" = 0 ] && break
         sleep 0.1
         n=$((n + 1))
       done
       for g in $groups; do
         kill -KILL -- -"$g" 2>/dev/null || kill -KILL "$g" 2>/dev/null || true
       done
       if [ -n "${CHILD_PID:-}" ]; then wait "$CHILD_PID" 2>/dev/null || true; fi
       CHILD_PID=""
     fi
     release_own_lock
     exit "$code"
   }
   trap 'cleanup_wait_ticket; release_own_lock; cleanup_nested_marker' EXIT
   trap 'on_lock_signal TERM 143' TERM
   trap 'on_lock_signal INT 130' INT
   trap 'on_lock_signal HUP 129' HUP
   if [ "$NAME" = e2e ] && is_nested_check; then publish_nested_marker; fi
   START_STAMP="$LOCK_DIR/.start-$$"
   start_command() {
     while [ ! -e "$START_STAMP" ]; do
       kill -0 "$$" 2>/dev/null || exit 0
       sleep 0.01
     done
     rm -f "$START_STAMP" 2>/dev/null || true
     exec "$@"
   }
   while :; do
     WAIT_TICKET=""
     publish_wait_ticket
     while :; do
       if wait_ticket_is_front && acquire "$NAME" "pid$$" 90 "$$" "$HOLDER_START"; then
         break
       fi
       now=$(now_epoch)
       if [ "$now" -ge "$end" ]; then
         cleanup_wait_ticket
         echo "lock $NAME wait timeout" >&2
         exit 75
       fi
       if [ "$WAITED" = 0 ] || [ $((now - LAST_WAIT_MSG)) -ge 60 ]; then
         pos=$(wait_position)
         echo "lock: waiting for $NAME: position $pos in the queue, limit 1" >&2
         WAITED=1
         LAST_WAIT_MSG=$now
       fi
       sleep "$WAIT_SLEEP"
     done
     cleanup_wait_ticket
     rm -f "$START_STAMP"
     if [ -t 0 ]; then
       set -m
       start_command "$@" </dev/null &
       CHILD_PID=$!
       set +m
     else
       set -m
       start_command "$@" &
       CHILD_PID=$!
       set +m
     fi
     CHILD_PGID=$(LC_ALL=C ps -o pgid= -p "$CHILD_PID" 2>/dev/null | tr -d '[:space:]')
     _factory_running_pid_plain "$CHILD_PGID" || CHILD_PGID=$CHILD_PID
     CHILD_START=$(_factory_process_start "$CHILD_PGID")
     if [ "$(jq -r .owner "$LOCK_DIR/owner.json" 2>/dev/null)" = "pid$$" ]; then
       if ! lock_write_owner "$LOCK_DIR" "pid$$" "$$" "$HOLDER_START" "$CHILD_PGID" "$CHILD_START"; then
         kill -KILL -- -"$CHILD_PGID" 2>/dev/null || kill -KILL "$CHILD_PID" 2>/dev/null || true
         wait "$CHILD_PID" 2>/dev/null || true
         CHILD_PID=""
         rm -f "$START_STAMP" 2>/dev/null || true
         release_own_lock
         echo "lock: cannot record the command group in $LOCK_DIR" >&2
         exit 1
       fi
     fi
     : > "$START_STAMP"
     rc=0
     wait "$CHILD_PID" || rc=$?
     yielded=0
     if [ -f "$LOCK_DIR/.yield-$CHILD_PID" ]; then
       yielded=1
       rm -f "$LOCK_DIR/.yield-$CHILD_PID" 2>/dev/null || true
     fi
     if [ "$yielded" = 1 ]; then
       rm -f "$START_STAMP" 2>/dev/null || true
       CHILD_PID=""
       release_own_lock
       LOCK_RELEASED=0
       WAITED=0
       LAST_WAIT_MSG=0
       while _factory_e2e_nested_pending "$LOCK_DIR"; do
         now=$(now_epoch)
         if [ "$now" -ge "$end" ]; then
           echo "lock $NAME wait timeout" >&2
           exit 75
         fi
         sleep "$WAIT_SLEEP"
       done
       continue
     fi
     stop_leftover_groups
     rm -f "$START_STAMP" 2>/dev/null || true
     CHILD_PID=""
     exit "$rc"
   done;;
esac
