#!/bin/bash
# lock.sh acquire NAME OWNER [MAX_AGE_MIN]   exit 0 if acquired, 1 if held by someone else
# lock.sh release NAME [OWNER]   with OWNER, only release when owner.json still names OWNER
# lock.sh refresh NAME OWNER   update the lock's since time when OWNER still holds it, exit 0 refreshed, 1 otherwise
# lock.sh show NAME [MAX_AGE_MIN]   print owner, exit 0 if held and not stale, 1 otherwise
# lock.sh show-dir NAME [MAX_AGE_MIN]   judge the on-disk lock directory state/locks/NAME itself, with no project needed
# lock.sh with NAME MAX_WAIT_MIN -- COMMAND...   run COMMAND while holding the lock (waits up to MAX_WAIT_MIN)
# Locks are directories under state/locks; a lock older than MAX_AGE_MIN (default 90) is stale and is taken over.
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
write_owner() { # DIR OWNER
  local tmp; tmp=$(mktemp "$1/owner.json.XXXXXX") || return 1
  echo "{\"owner\":\"$2\",\"since\":\"$(date -u +%FT%TZ)\"}" > "$tmp"
  mv -f "$tmp" "$1/owner.json"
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
# after the grace period, and 1 when the directory is absent. acquire and show both call this, so they never
# disagree on whether a lock, including one whose since cannot be parsed, is held or stale.
lock_check() { # DIR MAX_AGE_MIN
  local d=$1 max=${2:-90} since epoch age
  LOCK_CHECK_AGE=""
  [ -d "$d" ] || return 1
  if [ -f "$d/owner.json" ]; then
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
acquire() { # NAME OWNER MAXAGE
  local d="$LOCK_DIR" max=${3:-90} name="$1" owner="$2"
  blocked_by_install "$name" && return 1
  if [ "$name" = merge-queue ]; then
    lock_check "$LEGACY_MERGE_DIR" "$max"
    case $? in
      0) return 1;;
      2) rm -rf "$LEGACY_MERGE_DIR"; log "" lock "stale lock merge-queue (age ${LOCK_CHECK_AGE}m) taken over by $owner";;
      3) rm -rf "$LEGACY_MERGE_DIR"; log "" lock "stale ownerless lock merge-queue taken over by $owner";;
    esac
  fi
  if mkdir_lock "$d"; then
    write_owner "$d" "$owner" || return 1
  else
    # Classify the existing directory with the same lock_check show() uses, so acquire never
    # disagrees with it, including an owner.json whose since cannot be parsed (judged by the
    # directory's own mtime there, instead of crashing on an empty arithmetic operand here).
    lock_check "$d" "$max"
    case $? in
      0) return 1;;
      2) rm -rf "$d"; log "" lock "stale lock $name (age ${LOCK_CHECK_AGE}m) taken over by $owner"
         mkdir_lock "$d" && write_owner "$d" "$owner" || return 1;;
      *) rm -rf "$d"; log "" lock "stale ownerless lock $name taken over by $owner"
         mkdir_lock "$d" && write_owner "$d" "$owner" || return 1;;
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
   end=$(( $(now_epoch) + WAIT*60 ))
   until acquire "$NAME" "pid$$" 90; do [ "$(now_epoch)" -ge "$end" ] && { echo "lock $NAME wait timeout" >&2; exit 75; }; sleep 15; done
   trap 'rm -rf "$LOCK_DIR"' EXIT
   "$@";;
esac
