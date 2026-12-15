#!/bin/bash
# lock.sh acquire NAME OWNER [MAX_AGE_MIN]   exit 0 if acquired, 1 if held by someone else
# lock.sh release NAME
# lock.sh show NAME [MAX_AGE_MIN]   print owner, exit 0 if held and not stale, 1 otherwise
# lock.sh with NAME MAX_WAIT_MIN -- COMMAND...   run COMMAND while holding the lock (waits up to MAX_WAIT_MIN)
# Locks are directories under state/locks; a lock older than MAX_AGE_MIN (default 90) is stale and is taken over.
. "$(dirname "$0")/lib.sh"
LOCK_DIR=$(lock_dir "$2")
ACQUIRE_GRACE_SEC=${ACQUIRE_GRACE_SEC:-10}
acquire() { # NAME OWNER MAXAGE
  local d="$LOCK_DIR" max=${3:-90}
  if mkdir "$d" 2>/dev/null; then echo "{\"owner\":\"$2\",\"since\":\"$(date -u +%FT%TZ)\"}" > "$d/owner.json"; return 0; fi
  local since age; since=$(jq -r .since "$d/owner.json" 2>/dev/null); age=$(( ( $(now_epoch) - $(iso_to_epoch "${since:-1970-01-01T00:00:00Z}") ) / 60 ))
  if [ "$age" -ge "$max" ]; then rm -rf "$d"; log "" lock "stale lock $1 (age ${age}m) taken over by $2"; mkdir "$d" 2>/dev/null && echo "{\"owner\":\"$2\",\"since\":\"$(date -u +%FT%TZ)\"}" > "$d/owner.json" && return 0; fi
  return 1
}
show() { # NAME MAX_AGE_MIN  print owner, exit 0 if held and not stale
  local d="$LOCK_DIR" max=${2:-90} since age mtime
  [ -d "$d" ] || return 1
  if [ -f "$d/owner.json" ]; then
    since=$(jq -r .since "$d/owner.json" 2>/dev/null)
    age=$(( ( $(now_epoch) - $(iso_to_epoch "${since:-1970-01-01T00:00:00Z}") ) / 60 ))
    [ "$age" -lt "$max" ] || return 1
    jq -r .owner "$d/owner.json"; return 0
  fi
  # acquire creates the directory before writing owner.json. A directory without
  # owner.json is held only during the short acquisition grace period; after that
  # it is an abandoned acquisition and must not block recovery.
  mtime=$(date -r "$d" +%s 2>/dev/null) || return 1
  [ $(( $(now_epoch) - mtime )) -lt "$ACQUIRE_GRACE_SEC" ] || return 1
  echo "unknown"; return 0
}
case $1 in
 acquire) acquire "$2" "$3" "$4";;
 release) rm -rf "$LOCK_DIR";;
 show) show "$2" "$3";;
 with) NAME=$2; WAIT=$3; shift 4
   end=$(( $(now_epoch) + WAIT*60 ))
   until acquire "$NAME" "pid$$" 90; do [ "$(now_epoch)" -ge "$end" ] && { echo "lock $NAME wait timeout" >&2; exit 75; }; sleep 15; done
   trap 'rm -rf "$LOCK_DIR"' EXIT
   "$@";;
esac
