#!/bin/bash
# intake-pause.sh set OWNER REASON MINUTES   pause new intake work until now plus MINUTES
# intake-pause.sh clear [OWNER]               clear any pause, or only one owned by OWNER
# intake-pause.sh show                        print owner reason expiresAt for a live pause (0 live, 1 none, 2 error)
# intake-pause.sh active                      exit 0 live pause, 1 no pause, 2 lock or read failure
# The pause lives in state/intake-pause.json with an owner, reason and expiry, separate from
# intake-policy.json, so running stages, reviews, fixes and approved merges keep working.
# The flag is global, so load lib.sh without requiring a single-project selection or reading the policy.
# shellcheck disable=SC2034 # read by bin/lib.sh when sourced
FACTORY_DEFER_PROJECT=1
. "$(dirname "$0")/lib.sh"
PAUSE_FILE="$SF/state/intake-pause.json"
PAUSE_LOCK_NAME="intake-pause"
PAUSE_LOCK_OWNER="intake-pause-$$"
PAUSE_LOCK_HELD=0
pause_lock_acquire() { # serialize ownership checks and writes across processes
  local i=0 d="$SF/state/locks/$PAUSE_LOCK_NAME" since ep now
  mkdir -p "$SF/state/locks" || return 1
  while [ "$i" -lt 100 ]; do
    if [ -x "$SF/bin/lock.sh" ]; then
      if "$SF/bin/lock.sh" acquire "$PAUSE_LOCK_NAME" "$PAUSE_LOCK_OWNER" 5 >/dev/null 2>&1; then
        PAUSE_LOCK_HELD=1
        return 0
      fi
    elif mkdir "$d" 2>/dev/null; then
      printf '{"owner":"%s","since":"%s"}\n' "$PAUSE_LOCK_OWNER" "$(date -u +%FT%TZ)" > "$d/owner.json" 2>/dev/null || true
      PAUSE_LOCK_HELD=1
      return 0
    elif [ -f "$d/owner.json" ]; then
      since=$(jq -r '.since // empty' "$d/owner.json" 2>/dev/null) || since=""
      ep=""
      if [ -n "$since" ]; then ep=$(iso_to_epoch "$since" 2>/dev/null) || ep=""; fi
      now=$(now_epoch)
      if [ -n "$ep" ] && [ $((now - ep)) -ge 300 ]; then
        rm -rf "$d"
        continue
      fi
    fi
    i=$((i+1))
    sleep 0.1 2>/dev/null || sleep 1
  done
  return 1
}
pause_lock_release() {
  [ "$PAUSE_LOCK_HELD" = 1 ] || return 0
  if [ -x "$SF/bin/lock.sh" ]; then
    "$SF/bin/lock.sh" release "$PAUSE_LOCK_NAME" "$PAUSE_LOCK_OWNER" >/dev/null 2>&1 || true
  else
    rm -rf "$SF/state/locks/$PAUSE_LOCK_NAME" 2>/dev/null || true
  fi
  PAUSE_LOCK_HELD=0
}
trap pause_lock_release EXIT

usage() { sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; }
epoch_to_iso() { date -u -r "$1" +%FT%TZ 2>/dev/null || date -u -d "@$1" +%FT%TZ; }
pause_clear_expired() {
  rm -f "$PAUSE_FILE" 2>/dev/null || true
  log "" intake-pause "intake pause expired and cleared"
}
# Sets PAUSE_OWNER, PAUSE_REASON and PAUSE_EXPIRES for a live pause and returns 0.
# A passed expiry, missing owner or expiresAt, or invalid JSON is removed and logged.
pause_read_error() {
  echo "intake-pause: cannot read pause state: $PAUSE_FILE" >&2
  return 2
}
pause_live_fields() {
  local owner reason expires_at now exp rc
  if [ ! -e "$PAUSE_FILE" ]; then return 1; fi
  if [ ! -f "$PAUSE_FILE" ] || [ ! -r "$PAUSE_FILE" ]; then
    pause_read_error
    return 2
  fi
  if ! command -v jq >/dev/null 2>&1; then
    pause_read_error
    return 2
  fi
  jq -e . "$PAUSE_FILE" >/dev/null 2>&1; rc=$?
  case "$rc" in
    0) ;;
    1|4|5) pause_clear_expired; return 1;;
    *) pause_read_error; return 2;;
  esac
  if ! jq -e 'type == "object"' "$PAUSE_FILE" >/dev/null 2>&1; then
    pause_clear_expired
    return 1
  fi
  owner=$(jq -r 'if (.owner|type)=="string" then .owner else "" end' "$PAUSE_FILE" 2>/dev/null) || { pause_read_error; return 2; }
  expires_at=$(jq -r 'if (.expiresAt|type)=="string" then .expiresAt else "" end' "$PAUSE_FILE" 2>/dev/null) || { pause_read_error; return 2; }
  reason=$(jq -r 'if (.reason|type)=="string" then .reason else "" end' "$PAUSE_FILE" 2>/dev/null) || { pause_read_error; return 2; }
  if [ -z "$owner" ] || [ -z "$expires_at" ]; then
    pause_clear_expired
    return 1
  fi
  exp=$(iso_to_epoch "$expires_at" 2>/dev/null) || { pause_clear_expired; return 1; }
  now=$(now_epoch)
  if [ "$now" -ge "$exp" ]; then
    pause_clear_expired
    return 1
  fi
  PAUSE_OWNER=$owner
  PAUSE_REASON=$reason
  PAUSE_EXPIRES=$expires_at
  return 0
}

CMD="${1:-}"
[ $# -gt 0 ] && shift
case "$CMD" in
  set)
    [ $# -ge 3 ] || { usage >&2; exit 2; }
    OWNER=$1; REASON=$2; MINUTES=$3
    if [ -z "$OWNER" ]; then
      echo "intake-pause: refusing: owner must not be empty" >&2
      exit 1
    fi
    case "$MINUTES" in
      ''|*[!0-9]*)
        echo "intake-pause: refusing: minutes must be a number: $MINUTES" >&2
        exit 1;;
    esac
    pause_lock_acquire || { echo "intake-pause: could not acquire the pause lock" >&2; exit 2; }
    pause_live_fields; LRC=$?
    if [ "$LRC" = 0 ]; then
      if [ "$PAUSE_OWNER" != "$OWNER" ]; then
        echo "intake-pause: refusing: intake is paused by $PAUSE_OWNER until $PAUSE_EXPIRES ($PAUSE_REASON)" >&2
        exit 1
      fi
    elif [ "$LRC" != 1 ]; then
      echo "intake-pause: refusing: cannot read existing pause state" >&2
      exit 2
    fi
    NOW=$(now_epoch)
    EXP=$((NOW + MINUTES * 60))
    SET_AT=$(epoch_to_iso "$NOW")
    EXPIRES_AT=$(epoch_to_iso "$EXP")
    mkdir -p "$SF/state" || exit 1
    TMP=$(mktemp "$SF/state/.intake-pause.json.XXXXXX") || exit 1
    if jq -nc --arg owner "$OWNER" --arg reason "$REASON" --arg setAt "$SET_AT" --arg expiresAt "$EXPIRES_AT" \
      '{owner:$owner,reason:$reason,setAt:$setAt,expiresAt:$expiresAt}' > "$TMP" && mv -f "$TMP" "$PAUSE_FILE"; then
      exit 0
    fi
    rm -f "$TMP"
    echo "intake-pause: failed to write $PAUSE_FILE" >&2
    exit 1;;
  clear)
    OWNER="${1:-}"
    pause_lock_acquire || { echo "intake-pause: could not acquire the pause lock" >&2; exit 2; }
    if [ ! -f "$PAUSE_FILE" ]; then
      exit 0
    fi
    if [ -n "$OWNER" ]; then
      CUR=$(jq -r 'if (.owner|type)=="string" then .owner else "" end' "$PAUSE_FILE" 2>/dev/null)
      if [ "$CUR" != "$OWNER" ]; then
        exit 1
      fi
    fi
    rm -f "$PAUSE_FILE"
    exit 0;;
  show)
    pause_lock_acquire || { echo "intake-pause: could not acquire the pause lock" >&2; exit 2; }
    pause_live_fields; rc=$?
    if [ "$rc" = 0 ]; then
      printf '%s %s %s\n' "$PAUSE_OWNER" "$PAUSE_REASON" "$PAUSE_EXPIRES"
    fi
    exit "$rc";;
  active)
    pause_lock_acquire || { echo "intake-pause: could not acquire the pause lock" >&2; exit 2; }
    pause_live_fields
    exit $?;;
  ""|-h|--help)
    usage
    [ -n "$CMD" ] && exit 0
    exit 2;;
  *)
    echo "intake-pause: unknown command: $CMD" >&2
    usage >&2
    exit 2;;
esac
