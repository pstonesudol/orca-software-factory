#!/bin/bash
# setup/update.sh: pause intake, wait for running work, upgrade the live factory, run doctor and resume intake.
# Run from the template checkout; the target defaults to ~/.orca/software-factory and SF_TARGET overrides it.
# Options:
#   --dry-run              show what it would wait for and what the upgrade would change, then exit
#   --timeout-minutes N    give up after N minutes and change nothing (default 120)
#   --poll-seconds N       seconds between running work checks (default 30)
#   --reason TEXT          reason recorded in the intake pause (default: orca-factory update)
#   --yes                  confirm the install without a terminal (required for a non-interactive real run)
#   --offline              pass --offline to setup/doctor.sh
# The command pauses intake with its own owner and expiry, tests that a running record can be written in
# state/running, holds the install lock for the upgrade, owns the replacement marker across the upgrade and any
# restore, restores the backup on a failed upgrade, retries when the child refused before replacing anything,
# and clears its own pause on exit, interruption or failure. A failed restore keeps the marker, says scripts
# ignore it after 10 minutes and prints the rollback command, which removes the marker as its last step. A dry
# run writes and deletes nothing.
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
. "$HERE/setup/lib-running.sh" || { echo "missing setup/lib-running.sh next to setup/update.sh" >&2; exit 1; }
TARGET="${SF_TARGET:-$HOME/.orca/software-factory}"
DRY=0; TIMEOUT_MIN=120; POLL_SECONDS=30; REASON="orca-factory update"; YES=0; OFFLINE=0
LOCK_BIN="$TARGET/bin/lock.sh"
OWNER="orca-factory-update:$$"
MARKER_OWNER="$OWNER"
MARKER_SET=0
LOCK_HELD=0; LOCK_FALLBACK=0; PAUSE_SET=0
UPGRADE_STARTED=0; UPGRADE_OK=0; RESTORE_DONE=0; UPGRADE_PID=""; UP_OUT_FILE=""

usage() { sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; }
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run) DRY=1; shift;;
    --timeout-minutes)
      [ $# -ge 2 ] || { echo "update: --timeout-minutes needs a value" >&2; exit 2; }
      TIMEOUT_MIN=$2; shift 2;;
    --timeout-minutes=*) TIMEOUT_MIN=${1#*=}; shift;;
    --poll-seconds)
      [ $# -ge 2 ] || { echo "update: --poll-seconds needs a value" >&2; exit 2; }
      POLL_SECONDS=$2; shift 2;;
    --poll-seconds=*) POLL_SECONDS=${1#*=}; shift;;
    --reason)
      [ $# -ge 2 ] || { echo "update: --reason needs a value" >&2; exit 2; }
      REASON=$2; shift 2;;
    --reason=*) REASON=${1#*=}; shift;;
    --yes) YES=1; shift;;
    --offline) OFFLINE=1; shift;;
    -h|--help) usage; exit 0;;
    *) echo "unknown option: $1" >&2; usage >&2; exit 2;;
  esac
done
[[ "$TIMEOUT_MIN" =~ ^[0-9]+([.][0-9]+)?$ ]] || { echo "update: --timeout-minutes must be a number: $TIMEOUT_MIN" >&2; exit 2; }
[[ "$POLL_SECONDS" =~ ^[0-9]+([.][0-9]+)?$ ]] || { echo "update: --poll-seconds must be a number: $POLL_SECONDS" >&2; exit 2; }
TIMEOUT_SECONDS=$(awk -v m="$TIMEOUT_MIN" 'BEGIN { printf "%.0f", m * 60 }')
PAUSE_MINUTES=$(awk -v m="$TIMEOUT_MIN" 'BEGIN { printf "%.0f", m + 30 }')

# ---- 1. Target and owner presence ----
[ -f "$TARGET/intake-policy.json" ] || { echo "update: refusing: no install at $TARGET (missing intake-policy.json)" >&2; exit 1; }
[ -f "$TARGET/snapshot/manifest.json" ] || { echo "update: refusing: no install snapshot at $TARGET/snapshot/manifest.json" >&2; exit 1; }
if [ "$DRY" = 0 ] && [ "$YES" = 0 ] && [ ! -t 0 ]; then
  echo "update: refusing: run in a terminal or pass --yes to confirm this install" >&2
  exit 1
fi

iso_to_epoch_local() {
  date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "$1" +%s 2>/dev/null && return 0
  [[ "$1" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || return 1
  date -u -d "$1" +%s 2>/dev/null
}
epoch_to_iso_local() { date -u -r "$1" +%FT%TZ 2>/dev/null || date -u -d "@$1" +%FT%TZ; }

fdry_plan() { # runs setup/init.sh upgrade --dry-run without the running work refusal, since update waits first
  SF_TARGET="$TARGET" SF_UPGRADE_IGNORE_RUNNING=1 bash "$HERE/setup/init.sh" upgrade --dry-run 2>&1
}
plan_files_from() { # PLAN_OUT
  printf '%s\n' "$1" | awk '
    $1=="WOULD" && $2=="UPGRADE" && NF>=3 { print $3 }
    $1=="WOULD" && $2=="ADD" && NF>=3 { print $3 }
    $1=="WOULD" && $2=="REFRESH" && $3=="SNAPSHOT" && NF>=4 { print $4 }
  ' | sort -u
}

# ---- 2. Plan ----
PLAN_OUT=$(fdry_plan) || true
if [ "$DRY" = 1 ]; then SCAN_PRUNE=0; else SCAN_PRUNE=1; fi
scan_running_work "$TARGET" "$HERE" "$SCAN_PRUNE"
INITIAL_RUNNING="$RUNNING_NAMES"
WAITED_ANY=0
WAITED_NAMES=""
if [ "$DRY" = 1 ]; then
  echo "update dry run: target $TARGET"
  echo "update dry run: running work scan mode: ${RUNNING_MODE:-strict}"
  if [ -n "${RUNNING_FALLBACK_REASON:-}" ]; then
    echo "update dry run: fallback reason: $RUNNING_FALLBACK_REASON"
  fi
  if [ -n "$RUNNING_NAMES" ]; then
    echo "update dry run: would wait for: $RUNNING_NAMES"
  else
    echo "update dry run: would wait for: nothing running"
  fi
  if [ -n "${WORKER_NAMES:-}" ]; then
    echo "update dry run: active claims not waited for: $WORKER_NAMES"
  fi
  if [ -n "$PARKED_NAMES" ]; then
    echo "update dry run: parked claims skipped: $PARKED_NAMES"
  fi
  echo "update dry run: would pause intake for $PAUSE_MINUTES minutes"
  if [ -n "$PLAN_OUT" ]; then printf '%s\n' "$PLAN_OUT"; fi
  echo "update dry run: nothing written, no pause set, no lock taken"
  exit 0
fi
if ! running_record_selftest "$TARGET"; then
  echo "update: refusing: cannot write and remove a test running record in $TARGET/state/running; running scripts could not record themselves and the install would not wait for them" >&2
  exit 1
fi
echo "update: running work scan mode: ${RUNNING_MODE:-strict}"
if [ -n "${RUNNING_FALLBACK_REASON:-}" ]; then
  echo "update: fallback reason: $RUNNING_FALLBACK_REASON"
fi
if [ -n "${WORKER_NAMES:-}" ]; then
  echo "update: active claims not waited for: $WORKER_NAMES"
fi
if [ -n "$INITIAL_RUNNING" ]; then WAITED_NAMES="$INITIAL_RUNNING"; WAITED_ANY=1; fi

# ---- 3 and 4. Pause and trap for release and resume ----
PAUSE_LOCK_NAME="intake-pause"
PAUSE_LOCK_OWNER="${OWNER}-pause"
PAUSE_LOCK_HELD=0
pause_lock_acquire() { # used only when the install predates bin/intake-pause.sh
  local i=0 d="$TARGET/state/locks/$PAUSE_LOCK_NAME" since ep now
  mkdir -p "$TARGET/state/locks" || return 1
  while [ "$i" -lt 100 ]; do
    if [ -x "$LOCK_BIN" ]; then
      if FACTORY_READONLY=1 FACTORY_SF="$TARGET" "$LOCK_BIN" acquire "$PAUSE_LOCK_NAME" "$PAUSE_LOCK_OWNER" 5 >/dev/null 2>&1; then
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
      if [ -n "$since" ]; then ep=$(iso_to_epoch_local "$since" 2>/dev/null) || ep=""; fi
      now=$(date -u +%s)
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
  if [ -x "$LOCK_BIN" ]; then
    FACTORY_READONLY=1 FACTORY_SF="$TARGET" "$LOCK_BIN" release "$PAUSE_LOCK_NAME" "$PAUSE_LOCK_OWNER" >/dev/null 2>&1 || true
  else
    rm -rf "$TARGET/state/locks/$PAUSE_LOCK_NAME" 2>/dev/null || true
  fi
  PAUSE_LOCK_HELD=0
}
pause_set() { # MINUTES
  local minutes=$1 pfile tmp now exp set_at exp_at owner exp_epoch rc=0 JRC
  if [ -x "$TARGET/bin/intake-pause.sh" ]; then
    local out
    if out=$(FACTORY_SF="$TARGET" "$TARGET/bin/intake-pause.sh" set "$OWNER" "$REASON" "$minutes" 2>&1); then
      return 0
    fi
    [ -n "$out" ] && printf '%s\n' "$out" >&2
    return 1
  fi
  pfile="$TARGET/state/intake-pause.json"
  if ! mkdir -p "$TARGET/state" || ! pause_lock_acquire; then return 1; fi
  if [ -e "$pfile" ]; then
    if [ ! -f "$pfile" ] || [ ! -r "$pfile" ] || ! command -v jq >/dev/null 2>&1; then
      echo "intake pause state cannot be read: $pfile" >&2
      pause_lock_release
      return 1
    fi
    jq -e . "$pfile" >/dev/null 2>&1; JRC=$?
    case "$JRC" in
      0)
        if jq -e 'type == "object"' "$pfile" >/dev/null 2>&1; then
          owner=$(jq -r 'if (.owner|type)=="string" then .owner else "" end' "$pfile" 2>/dev/null) || { echo "intake pause state cannot be read: $pfile" >&2; pause_lock_release; return 1; }
          exp_at=$(jq -r 'if (.expiresAt|type)=="string" then .expiresAt else "" end' "$pfile" 2>/dev/null) || { echo "intake pause state cannot be read: $pfile" >&2; pause_lock_release; return 1; }
          exp_epoch=""
          if [ -n "$exp_at" ]; then exp_epoch=$(iso_to_epoch_local "$exp_at" 2>/dev/null) || exp_epoch=""; fi
          now=$(date -u +%s)
          if [ -n "$owner" ] && [ -n "$exp_epoch" ] && [ "$now" -lt "$exp_epoch" ] && [ "$owner" != "$OWNER" ]; then
            echo "intake pause is owned by $owner until $exp_at" >&2
            pause_lock_release
            return 1
          fi
        fi;;
      1|4|5) ;;
      *)
        echo "intake pause state cannot be read: $pfile" >&2
        pause_lock_release
        return 1;;
    esac
  fi
  now=$(date -u +%s); exp=$((now + minutes * 60))
  set_at=$(epoch_to_iso_local "$now"); exp_at=$(epoch_to_iso_local "$exp")
  tmp=$(mktemp "$TARGET/state/.intake-pause.json.XXXXXX") || { pause_lock_release; return 1; }
  if jq -nc --arg owner "$OWNER" --arg reason "$REASON" --arg setAt "$set_at" --arg expiresAt "$exp_at" \
    '{owner:$owner,reason:$reason,setAt:$setAt,expiresAt:$expiresAt}' > "$tmp" && mv -f "$tmp" "$pfile"; then
    rc=0
  else
    rm -f "$tmp"
    rc=1
  fi
  pause_lock_release
  return "$rc"
}
clear_pause_own() {
  local pfile="$TARGET/state/intake-pause.json" owner
  if [ -f "$TARGET/state/replacing.json" ]; then
    # The installed scripts refuse to start while the marker is live, so clear our own pause directly.
    [ -f "$pfile" ] || return 0
    owner=$(jq -r 'if (.owner|type)=="string" then .owner else "" end' "$pfile" 2>/dev/null) || owner=""
    if [ "$owner" = "$OWNER" ]; then rm -f "$pfile" 2>/dev/null || true; fi
    return 0
  fi
  if [ -x "$TARGET/bin/intake-pause.sh" ]; then
    FACTORY_SF="$TARGET" "$TARGET/bin/intake-pause.sh" clear "$OWNER" >/dev/null 2>&1 || true
    return 0
  fi
  [ -f "$pfile" ] || return 0
  pause_lock_acquire || return 0
  if [ -f "$pfile" ]; then
    owner=$(jq -r 'if (.owner|type)=="string" then .owner else "" end' "$pfile" 2>/dev/null)
    if [ "$owner" = "$OWNER" ]; then
      rm -f "$pfile" 2>/dev/null || true
    fi
  fi
  pause_lock_release
  return 0
}
pause_is_live() { # 0 when a live pause exists (any owner), 1 none/expired, 2 unreadable
  local pfile="$TARGET/state/intake-pause.json" owner exp exp_epoch now rc
  if [ -x "$TARGET/bin/intake-pause.sh" ]; then
    FACTORY_SF="$TARGET" "$TARGET/bin/intake-pause.sh" show >/dev/null 2>&1
    return $?
  fi
  [ -e "$pfile" ] || return 1
  if [ ! -f "$pfile" ] || [ ! -r "$pfile" ]; then return 2; fi
  jq -e 'type == "object"' "$pfile" >/dev/null 2>&1; rc=$?
  case "$rc" in
    0) ;;
    1|4|5) return 1;;
    *) return 2;;
  esac
  owner=$(jq -r 'if (.owner|type)=="string" then .owner else "" end' "$pfile" 2>/dev/null) || return 2
  exp=$(jq -r 'if (.expiresAt|type)=="string" then .expiresAt else "" end' "$pfile" 2>/dev/null) || return 2
  [ -n "$owner" ] && [ -n "$exp" ] || return 1
  exp_epoch=$(iso_to_epoch_local "$exp" 2>/dev/null) || return 1
  now=$(date -u +%s)
  [ "$now" -lt "$exp_epoch" ]
}
deadline_passed() { [ "$(date -u +%s)" -ge "$DEADLINE" ]; }
give_up() { # NAMES
  if [ -n "${1:-}" ]; then
    echo "gave up after $TIMEOUT_MIN minutes; still running: $1" >&2
  else
    echo "gave up after $TIMEOUT_MIN minutes; time limit reached before the upgrade started" >&2
  fi
  exit 1
}
release_lock() {
  [ "${LOCK_HELD:-0}" = 1 ] || return 0
  if [ "${LOCK_FALLBACK:-0}" = 1 ]; then
    rm -rf "$TARGET/state/locks/install"
  elif [ -x "$LOCK_BIN" ] && [ ! -f "$TARGET/state/replacing.json" ]; then
    FACTORY_READONLY=1 FACTORY_SF="$TARGET" "$LOCK_BIN" release install "$OWNER" >/dev/null 2>&1 || true
  else
    rm -rf "$TARGET/state/locks/install" 2>/dev/null || true
  fi
  LOCK_HELD=0
  LOCK_FALLBACK=0
}
refresh_update_marker() {
  [ "${MARKER_SET:-0}" = 1 ] || return 0
  replacing_marker_refresh "$TARGET" "$MARKER_OWNER" >/dev/null 2>&1 || true
}
remove_update_marker() {
  [ "${MARKER_SET:-0}" = 1 ] || return 0
  if ! replacing_marker_remove_own "$TARGET" "$MARKER_OWNER"; then return 1; fi
  MARKER_SET=0
  return 0
}
cleanup() {
  local rc=$? i=0
  trap - EXIT INT TERM
  trap '' INT TERM HUP
  if [ "${UPGRADE_STARTED:-0}" = 1 ] && [ "${UPGRADE_OK:-0}" != 1 ] && [ "${RESTORE_DONE:-0}" != 1 ]; then
    if [ -n "${UPGRADE_PID:-}" ]; then
      if kill -0 "$UPGRADE_PID" 2>/dev/null; then
        kill -TERM "$UPGRADE_PID" 2>/dev/null || true
        while kill -0 "$UPGRADE_PID" 2>/dev/null && [ "$i" -lt 20 ]; do
          sleep 0.1 2>/dev/null || sleep 1
          i=$((i+1))
        done
        if kill -0 "$UPGRADE_PID" 2>/dev/null; then
          kill -KILL "$UPGRADE_PID" 2>/dev/null || true
        fi
      fi
      wait "$UPGRADE_PID" 2>/dev/null || true
      UPGRADE_PID=""
    fi
    # Keep the update's own marker across the whole restore, then remove it only after the files are
    # back. If the restore fails the marker stays so no script starts on the partly restored files.
    echo "update: upgrade did not finish; restoring the backup" >&2
    if [ -n "${BK:-}" ] && restore_backup; then
      echo "update: restored the live factory from $BK" >&2
      remove_update_marker || true
    else
      echo "update: automatic restore failed; run the rollback command below" >&2
      if [ "${MARKER_SET:-0}" = 1 ]; then
        echo "update: the replacement marker stays at $TARGET/state/replacing.json; scripts ignore it after 10 minutes, so run the rollback command now" >&2
      fi
    fi
    RESTORE_DONE=1
    echo "Backup: $BK"
    echo "Rollback: $ROLLBACK_CMD"
  fi
  [ -z "${UP_OUT_FILE:-}" ] || rm -f "$UP_OUT_FILE"
  release_lock
  if [ "${PAUSE_SET:-0}" = 1 ]; then
    clear_pause_own
    PAUSE_SET=0
  fi
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

PAUSE_SET=1
if ! pause_set "$PAUSE_MINUTES"; then
  echo "update: could not pause intake; nothing changed" >&2
  exit 1
fi

# ---- 5 and 6. Wait for running work, take the install lock and check again ----
DEADLINE=$(( $(date -u +%s) + TIMEOUT_SECONDS ))
LAST_NAMES=""
if [ -n "$INITIAL_RUNNING" ]; then
  echo "waiting for running work: $INITIAL_RUNNING"
  LAST_NAMES="$INITIAL_RUNNING"
fi
add_waited() {
  local n
  for n in $1; do
    case " $WAITED_NAMES " in *" $n "*) ;; *) WAITED_NAMES="${WAITED_NAMES:+$WAITED_NAMES }$n";; esac
  done
}
acquire_lock() {
  LOCK_FALLBACK=0
  if [ -x "$LOCK_BIN" ]; then
    FACTORY_READONLY=1 FACTORY_SF="$TARGET" "$LOCK_BIN" acquire install "$OWNER" >/dev/null 2>&1
    return $?
  fi
  local lockdir="$TARGET/state/locks/install"
  mkdir -p "$TARGET/state/locks" || return 1
  if mkdir "$lockdir" 2>/dev/null; then
    if ( set -C; : > "$lockdir/token" ) 2>/dev/null; then
      printf '{"owner":"%s","since":"%s"}\n' "$OWNER" "$(date -u +%FT%TZ)" > "$lockdir/owner.json" 2>/dev/null || true
      LOCK_FALLBACK=1
      return 0
    fi
    rm -rf "$lockdir"
  fi
  return 1
}
while :; do
  while :; do
    scan_running_work "$TARGET" "$HERE"
    if [ -z "$RUNNING_NAMES" ]; then
      deadline_passed && give_up ""
      break
    fi
    WAITED_ANY=1
    add_waited "$RUNNING_NAMES"
    if [ "$RUNNING_NAMES" != "$LAST_NAMES" ]; then
      echo "waiting for running work: $RUNNING_NAMES"
      LAST_NAMES=$RUNNING_NAMES
    fi
    if deadline_passed; then give_up "$RUNNING_NAMES"; fi
    NOW=$(date -u +%s)
    REMAIN=$((DEADLINE - NOW))
    [ "$REMAIN" -gt 0 ] || give_up "$RUNNING_NAMES"
    SLEEP_FOR="$POLL_SECONDS"
    if awk -v p="$POLL_SECONDS" -v r="$REMAIN" 'BEGIN { exit !(p > r) }'; then SLEEP_FOR="$REMAIN"; fi
    sleep "$SLEEP_FOR"
  done
  deadline_passed && give_up ""
  if ! acquire_lock; then
    HELD=$(FACTORY_READONLY=1 FACTORY_SF="$TARGET" "$LOCK_BIN" show install 2>/dev/null || true)
    echo "update: could not acquire the install lock (held by ${HELD:-unknown})" >&2
    exit 1
  fi
  LOCK_HELD=1
  deadline_passed && give_up ""
  scan_running_work "$TARGET" "$HERE"
  if [ -n "$RUNNING_NAMES" ]; then
    WAITED_ANY=1
    add_waited "$RUNNING_NAMES"
    echo "running work appeared before the install lock was taken: $RUNNING_NAMES; waiting"
    release_lock
    continue
  fi
  deadline_passed && give_up ""
  if ! pause_is_live; then
    echo "update: intake pause is no longer live; refusing to start the upgrade" >&2
    exit 1
  fi

  # ---- 7. Back up every file the dry run named, plus the snapshot manifest ----
  if [ "$WAITED_ANY" = 1 ]; then
    PLAN_OUT=$(fdry_plan) || true
  fi
  PLAN_FILES=$(plan_files_from "$PLAN_OUT")
  STAMP=$(date -u +%Y%m%dT%H%M%SZ)
  BK="$TARGET/backups/update-$STAMP"
  base_bk="$BK"; n=1
  while [ -e "$BK" ]; do BK="$base_bk-$n"; n=$((n+1)); done
  if ! mkdir -p "$BK"; then
    echo "update: could not create backup folder $BK" >&2
    exit 1
  fi
  : > "$BK/added.txt" || { echo "update: could not write $BK/added.txt" >&2; exit 1; }
  backup_rel() { # REL relative to TARGET
    local rel=$1
    if [ -f "$TARGET/$rel" ]; then
      mkdir -p "$BK/$(dirname "$rel")" || return 1
      cp -p "$TARGET/$rel" "$BK/$rel" || return 1
    else
      printf '%s\n' "$rel" >> "$BK/added.txt" || return 1
    fi
    return 0
  }
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    backup_rel "$rel" || { echo "update: failed to back up $rel" >&2; exit 1; }
    backup_rel "snapshot/$rel" || { echo "update: failed to back up snapshot/$rel" >&2; exit 1; }
  done <<< "$PLAN_FILES"
  sort -u "$BK/added.txt" -o "$BK/added.txt" || true
  mkdir -p "$BK/snapshot" || { echo "update: could not create backup snapshot folder" >&2; exit 1; }
  cp -p "$TARGET/snapshot/manifest.json" "$BK/snapshot/manifest.json" || {
    echo "update: failed to back up snapshot/manifest.json" >&2
    exit 1
  }
  ADDED_DELETE=""
  while IFS= read -r rel; do
    [ -n "$rel" ] || continue
    ADDED_DELETE="$ADDED_DELETE $(printf '%q' "$TARGET/$rel")"
  done < "$BK/added.txt"
  ROLLBACK_CMD="cp -pR $(printf '%q' "$BK")/. $(printf '%q' "$TARGET")/ && rm -f $(printf '%q' "$TARGET/added.txt")$ADDED_DELETE && $(replacing_generation_bump_command "$TARGET") && rm -f $(printf '%q' "$TARGET/state/replacing.json")"
  restore_backup() {
    local rel rc=0 dir tmp
    ( cd "$BK" && find . -type f ! -name added.txt -print ) | while IFS= read -r p; do
      rel=${p#./}
      refresh_update_marker
      dir=$(dirname "$TARGET/$rel")
      mkdir -p "$dir" || exit 1
      tmp=$(mktemp "$dir/.$(basename "$rel").restore.XXXXXX") || exit 1
      if cp -p "$BK/$rel" "$tmp" && cmp -s "$BK/$rel" "$tmp" && mv -f "$tmp" "$TARGET/$rel"; then :; else rm -f "$tmp"; exit 1; fi
    done || rc=1
    [ "$rc" = 0 ] || return 1
    while IFS= read -r rel; do
      [ -n "$rel" ] || continue
      refresh_update_marker
      rm -f "$TARGET/$rel" || return 1
    done < "$BK/added.txt"
    return 0
  }

  # ---- 8. Upgrade, restoring the backup on failure or interruption ----
  if deadline_passed; then give_up ""; fi
  if ! pause_is_live; then
    echo "update: intake pause is no longer live; refusing to start the upgrade" >&2
    exit 1
  fi
  UP_OUT_FILE=$(mktemp "${TMPDIR:-/tmp}/sf-update-out.XXXXXX") || { echo "update: could not create a temporary output file" >&2; exit 1; }
  if ! replacing_marker_set "$TARGET" "$MARKER_OWNER"; then
    echo "update: could not set the replacement marker at $TARGET/state/replacing.json" >&2
    exit 1
  fi
  MARKER_SET=1
  UPGRADE_STARTED=1
  SF_TARGET="$TARGET" SF_UPGRADE_INSTALL_LOCK_OWNER="$OWNER" SF_UPGRADE_MARKER_OWNER="$MARKER_OWNER" \
    bash "$HERE/setup/init.sh" upgrade > "$UP_OUT_FILE" 2>&1 &
  UPGRADE_PID=$!
  UP_RC=0
  wait "$UPGRADE_PID" || UP_RC=$?
  UPGRADE_PID=""
  UP_OUT=$(cat "$UP_OUT_FILE" 2>/dev/null)
  rm -f "$UP_OUT_FILE"; UP_OUT_FILE=""
  printf '%s\n' "$UP_OUT"
  if [ "$UP_RC" = 0 ]; then
    UPGRADE_OK=1
    if ! remove_update_marker; then
      echo "update: could not clear the replacement marker at $TARGET/state/replacing.json" >&2
      exit 1
    fi
    break
  fi
  if [ "$UP_RC" = 3 ]; then
    # init.sh refused before replacing anything: restore nothing, release the lock, wait and retry.
    remove_update_marker || exit 1
    UPGRADE_STARTED=0
    UPGRADE_OK=0
    NAMES=$(printf '%s\n' "$UP_OUT" | sed -n 's/^refusing: running work found; upgrade will not run while work is running: //p' | tail -n 1)
    if [ -n "$NAMES" ]; then
      WAITED_ANY=1
      add_waited "$NAMES"
      echo "update: upgrade refused before replacing files; waiting for: $NAMES"
      if [ "$NAMES" != "$LAST_NAMES" ]; then
        echo "waiting for running work: $NAMES"
        LAST_NAMES=$NAMES
      fi
    else
      echo "update: upgrade refused before replacing files; waiting and retrying"
    fi
    if [ -n "${BK:-}" ]; then rm -rf "$BK" 2>/dev/null || true; fi
    BK=""; ROLLBACK_CMD=""
    release_lock
    if deadline_passed; then give_up "$NAMES"; fi
    continue
  fi
  echo "update: upgrade failed (exit $UP_RC)" >&2
  exit 1
done

# ---- 9. Doctor ----
if [ "$OFFLINE" = 1 ]; then
  DOC_OUT=$(bash "$HERE/setup/doctor.sh" --sf "$TARGET" --offline 2>&1); DOC_RC=$?
else
  DOC_OUT=$(bash "$HERE/setup/doctor.sh" --sf "$TARGET" 2>&1); DOC_RC=$?
fi
printf '%s\n' "$DOC_OUT"
DOC_RESULT=$(printf '%s\n' "$DOC_OUT" | grep '^RESULT:' | tail -n 1)
[ -n "$DOC_RESULT" ] || DOC_RESULT="RESULT: unknown"

# ---- 10. Release the lock, clear the pause and summarize ----
release_lock
if [ "$PAUSE_SET" = 1 ]; then
  clear_pause_own
  PAUSE_SET=0
fi
CHANGED_LINES=$(printf '%s\n' "$UP_OUT" | grep -E '^(UPGRADED|SNAPSHOT|CONFLICT) ' || true)
echo "Update summary:"
if [ -n "$WAITED_NAMES" ]; then
  echo "  waited for: $WAITED_NAMES"
else
  echo "  waited for: nothing running"
fi
if [ -n "$CHANGED_LINES" ]; then
  printf '%s\n' "$CHANGED_LINES" | sed 's/^/  /'
else
  echo "  upgrade: no files changed"
fi
echo "  backup: $BK"
echo "  doctor: $DOC_RESULT"
echo "  intake is on again (pause cleared)"
if [ "$DOC_RC" = 0 ]; then
  exit 0
fi
exit 1
