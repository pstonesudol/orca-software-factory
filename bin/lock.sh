#!/bin/bash
# lock.sh acquire NAME OWNER [MAX_AGE_MIN]   exit 0 if acquired, 1 if held by someone else
# lock.sh release NAME [OWNER]   with OWNER, only release when owner.json still names OWNER
# lock.sh show NAME [MAX_AGE_MIN]   print owner, exit 0 if held and not stale, 1 otherwise
# lock.sh with NAME MAX_WAIT_MIN -- COMMAND...   run COMMAND while holding the lock (waits up to MAX_WAIT_MIN)
# Locks are directories under state/locks; a lock older than MAX_AGE_MIN (default 90) is stale and is taken over.
. "$(dirname "$0")/lib.sh"
LOCK_DIR=$(lock_dir "$2")
ACQUIRE_GRACE_SEC=${ACQUIRE_GRACE_SEC:-10}
# Write owner.json via a temp file in the same directory and mv it into place, so a
# concurrent reader only ever sees it missing or complete, never truncated/empty.
write_owner() { # DIR OWNER
  local tmp; tmp=$(mktemp "$1/owner.json.XXXXXX") || return 1
  echo "{\"owner\":\"$2\",\"since\":\"$(date -u +%FT%TZ)\"}" > "$tmp"
  mv -f "$tmp" "$1/owner.json"
}
# acquire creates the directory before writing owner.json, so a directory without owner.json,
# or with an owner.json whose since is empty or unparsable (the write landed but the content
# did not, or never completed), is held only during the short acquisition grace period. Returns
# 0 while the lock directory's mtime age is still under ACQUIRE_GRACE_SEC, 1 once it is an
# abandoned acquisition. Used by both acquire and show so they agree on when an ownerless
# directory stops blocking.
ownerless_within_grace() { # DIR
  local mtime; mtime=$(date -r "$1" +%s 2>/dev/null) || return 1
  [ $(( $(now_epoch) - mtime )) -lt "$ACQUIRE_GRACE_SEC" ]
}
acquire() { # NAME OWNER MAXAGE
  local d="$LOCK_DIR" max=${3:-90}
  if mkdir "$d" 2>/dev/null; then write_owner "$d" "$2"; return 0; fi
  local since; since=$(jq -r .since "$d/owner.json" 2>/dev/null)
  if [ -n "$since" ] && [ "$since" != null ]; then
    local age=$(( ( $(now_epoch) - $(iso_to_epoch "$since") ) / 60 ))
    if [ "$age" -ge "$max" ]; then rm -rf "$d"; log "" lock "stale lock $1 (age ${age}m) taken over by $2"; mkdir "$d" 2>/dev/null && write_owner "$d" "$2" && return 0; fi
    return 1
  fi
  # owner.json missing or since unreadable: apply the same ownerless grace period show() uses,
  # instead of falling back to the 1970 epoch (which would compute a huge age and let a second
  # acquire steal the lock while the first acquirer is still mid-write).
  ownerless_within_grace "$d" && return 1
  rm -rf "$d"; log "" lock "stale ownerless lock $1 taken over by $2"; mkdir "$d" 2>/dev/null && write_owner "$d" "$2" && return 0
}
show() { # NAME MAX_AGE_MIN  print owner, exit 0 if held and not stale
  local d="$LOCK_DIR" max=${2:-90} since age
  [ -d "$d" ] || return 1
  if [ -f "$d/owner.json" ]; then
    since=$(jq -r .since "$d/owner.json" 2>/dev/null)
    if [ -n "$since" ] && [ "$since" != null ]; then
      age=$(( ( $(now_epoch) - $(iso_to_epoch "$since") ) / 60 ))
      [ "$age" -lt "$max" ] || return 1
      jq -r .owner "$d/owner.json"; return 0
    fi
    # owner.json exists but since is empty or unparsable. Fall through to the ownerless
    # mtime grace check below, the same one acquire uses.
  fi
  ownerless_within_grace "$d" || return 1
  echo "unknown"; return 0
}
release() { # NAME [OWNER]
  [ -d "$LOCK_DIR" ] || return 0
  if [ -n "${2:-}" ]; then
    [ "$(jq -r .owner "$LOCK_DIR/owner.json" 2>/dev/null)" = "$2" ] || return 1
  fi
  rm -rf "$LOCK_DIR"
}
case $1 in
 acquire) acquire "$2" "$3" "$4";;
 release) release "$2" "${3:-}";;
 show) show "$2" "$3";;
 with) NAME=$2; WAIT=$3; shift 4
   end=$(( $(now_epoch) + WAIT*60 ))
   until acquire "$NAME" "pid$$" 90; do [ "$(now_epoch)" -ge "$end" ] && { echo "lock $NAME wait timeout" >&2; exit 75; }; sleep 15; done
   trap 'rm -rf "$LOCK_DIR"' EXIT
   "$@";;
esac
