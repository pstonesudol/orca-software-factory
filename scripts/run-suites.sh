#!/bin/bash
# scripts/run-suites.sh: run one shard's planned suites, two at a time, with per-suite time limits.
# Usage:
#   scripts/run-suites.sh [--shards N] [--jobs N] [--weights FILE] [--dir DIR] [--timeout SECONDS] INDEX
# Defaults: --shards 4, --jobs 2, --timeout 1500. Weights and directory are left to shard-suites.sh.
# Reads the shard plan from scripts/shard-suites.sh in the order it gives (heaviest first), runs at most
# --jobs suites at once, each with its own TMPDIR and log file under one temporary work directory, and
# fails unless every planned suite finished exactly once without error or timeout.
# Bash 3.2 safe (macOS /bin/bash).
set -eo pipefail
export LC_ALL=C

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SHARDS=4
JOBS=2
TIMEOUT=1500
WEIGHTS=""
DIR=""
INDEX=""
WORK=""

usage() {
  cat <<'EOF'
Usage: run-suites.sh [--shards N] [--jobs N] [--weights FILE] [--dir DIR] [--timeout SECONDS] INDEX

Runs the suites planned for shard INDEX, at most --jobs at a time, each in its own TMPDIR and log.
Defaults: --shards 4, --jobs 2, --timeout 1500. Weights and directory are left to shard-suites.sh.
EOF
}

die() {
  echo "run-suites: $*" >&2
  exit 1
}

# Work from the repository root so repo-relative plan paths from shard-suites.sh resolve in this
# checkout, not in whichever directory the caller started from.
cd "$ROOT" || die "could not change to repository root: $ROOT"

while [ $# -gt 0 ]; do
  case "$1" in
    --shards)
      [ $# -ge 2 ] || die "--shards needs a value"
      SHARDS="$2"
      shift 2
      ;;
    --shards=*)
      SHARDS="${1#*=}"
      shift
      ;;
    --jobs)
      [ $# -ge 2 ] || die "--jobs needs a value"
      JOBS="$2"
      shift 2
      ;;
    --jobs=*)
      JOBS="${1#*=}"
      shift
      ;;
    --weights)
      [ $# -ge 2 ] || die "--weights needs a value"
      WEIGHTS="$2"
      shift 2
      ;;
    --weights=*)
      WEIGHTS="${1#*=}"
      shift
      ;;
    --dir)
      [ $# -ge 2 ] || die "--dir needs a value"
      DIR="$2"
      shift 2
      ;;
    --dir=*)
      DIR="${1#*=}"
      shift
      ;;
    --timeout)
      [ $# -ge 2 ] || die "--timeout needs a value"
      TIMEOUT="$2"
      shift 2
      ;;
    --timeout=*)
      TIMEOUT="${1#*=}"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      break
      ;;
    -*)
      die "unknown option: $1"
      ;;
    *)
      [ -z "$INDEX" ] || die "unexpected argument: $1"
      INDEX="$1"
      shift
      ;;
  esac
done
[ $# -eq 0 ] || die "unexpected argument: $1"

case "$SHARDS" in
  ''|*[!0-9]*) die "--shards must be a positive integer: $SHARDS" ;;
esac
[ "$SHARDS" -ge 1 ] || die "--shards must be at least 1"
case "$JOBS" in
  ''|*[!0-9]*) die "--jobs must be a positive integer: $JOBS" ;;
esac
[ "$JOBS" -ge 1 ] || die "--jobs must be at least 1"
case "$TIMEOUT" in
  ''|*[!0-9]*) die "--timeout must be a positive integer: $TIMEOUT" ;;
esac
[ "$TIMEOUT" -ge 1 ] || die "--timeout must be at least 1 second"
[ -n "$INDEX" ] || die "missing shard index"
case "$INDEX" in
  *[!0-9]*) die "shard index must be a number: $INDEX" ;;
esac

planner=(bash "$ROOT/scripts/shard-suites.sh" --shards "$SHARDS")
[ -n "$WEIGHTS" ] && planner+=(--weights "$WEIGHTS")
[ -n "$DIR" ] && planner+=(--dir "$DIR")
planner+=("$INDEX")
PLAN="$("${planner[@]}")" || die "could not read the shard plan for shard $INDEX"
[ -n "$PLAN" ] || die "no test suites planned for shard $INDEX"

PLAN_PATHS=()
PLAN_LABELS=()
while IFS= read -r p; do
  [ -n "$p" ] || continue
  if [ ! -f "$p" ] || [ ! -r "$p" ]; then
    die "planned suite is not a readable file: $p"
  fi
  base="${p##*/}"
  PLAN_PATHS+=("$p")
  PLAN_LABELS+=("tests/$base")
done <<< "$PLAN"
[ "${#PLAN_PATHS[@]}" -gt 0 ] || die "no test suites planned for shard $INDEX"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/ofs-run-suites.XXXXXX")" || die "could not create a work directory"
mkdir -p "$WORK/tmp" "$WORK/log"
cleanup() {
  [ -n "$WORK" ] && rm -rf "$WORK"
}
trap cleanup EXIT

SLOT_PID=()
SLOT_PGID=()
SLOT_PLAN=()
SLOT_START=()
j=0
while [ "$j" -lt "$JOBS" ]; do
  SLOT_PID[$j]=""
  SLOT_PGID[$j]=""
  SLOT_PLAN[$j]=""
  SLOT_START[$j]=0
  j=$((j + 1))
done

# slot_alive SLOT: true while the suite's process group (or its pid when no own group was recorded)
# still has a process. Checking the group notices a child that outlived a leader killed by TERM.
slot_alive() {
  local slot="$1" pgid="${SLOT_PGID[$1]}" pid="${SLOT_PID[$1]}"
  if [ -n "$pgid" ]; then
    kill -0 -- "-$pgid" 2>/dev/null
  else
    [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null
  fi
}

# lookup_slot_pgid SLOT: record the suite's process group id when ps confirms pgid equals pid.
# A group kill after the leader has gone can never reach a group that is not the suite's own.
lookup_slot_pgid() {
  local slot="$1" pgid pid="${SLOT_PID[$1]}"
  [ -n "$pid" ] || return 0
  pgid="$(ps -o pgid= -p "$pid" 2>/dev/null | tr -d '[:space:]')" || true
  if [ -n "$pgid" ] && [ "$pgid" = "$pid" ]; then
    SLOT_PGID[$slot]="$pgid"
  fi
}

# signal_slot SLOT SIGNAL: signal the suite's own process group when one was verified at start or
# look it up now and verify it with ps before signalling the group, else just the pid.
signal_slot() {
  local slot="$1" sig="$2" pgid pid
  if [ -z "${SLOT_PGID[$1]}" ]; then
    lookup_slot_pgid "$slot"
  fi
  pgid="${SLOT_PGID[$1]}"
  pid="${SLOT_PID[$1]}"
  if [ -n "$pgid" ]; then
    kill "-$sig" -- "-$pgid" 2>/dev/null || true
  elif [ -n "$pid" ]; then
    kill "-$sig" "$pid" 2>/dev/null || true
  fi
}

# print_log LOGFILE: print a suite's whole log in one block, ending with a newline.
print_log() {
  local logfile="$1"
  [ -s "$logfile" ] || return 0
  awk '{ print }' "$logfile"
  if [ "$(tail -c 1 "$logfile" | wc -l | tr -d ' ')" = 0 ]; then
    printf '\n'
  fi
}

on_signal() { # EXIT_CODE
  local code="$1" n any j
  trap - EXIT INT TERM
  j=0
  while [ "$j" -lt "$JOBS" ]; do
    if [ -n "${SLOT_PID[$j]}" ]; then
      signal_slot "$j" TERM
    fi
    j=$((j + 1))
  done
  n=0
  while [ "$n" -lt 20 ]; do
    any=0
    j=0
    while [ "$j" -lt "$JOBS" ]; do
      if [ -n "${SLOT_PID[$j]}" ] && slot_alive "$j"; then
        any=1
      fi
      j=$((j + 1))
    done
    [ "$any" = 0 ] && break
    sleep 0.1
    n=$((n + 1))
  done
  j=0
  while [ "$j" -lt "$JOBS" ]; do
    if [ -n "${SLOT_PID[$j]}" ]; then
      signal_slot "$j" KILL
      wait "${SLOT_PID[$j]}" 2>/dev/null || true
    fi
    j=$((j + 1))
  done
  rm -rf "$WORK"
  exit "$code"
}
trap 'on_signal 130' INT
trap 'on_signal 143' TERM

start_suite() { # SLOT PLAN_INDEX
  local slot="$1" idx="$2" p label base name tmpdir logfile pid
  p="${PLAN_PATHS[$idx]}"
  label="${PLAN_LABELS[$idx]}"
  base="${label#tests/}"
  name="${base%.sh}"
  tmpdir="$WORK/tmp/$name"
  logfile="$WORK/log/$name.log"
  mkdir -p "$tmpdir"
  : > "$logfile"
  # Job control makes the forked suite the leader of its own process group and keeps SIGINT
  # trappable inside it (a background job without job control ignores SIGINT).
  set -m
  ( TMPDIR="$tmpdir"; export TMPDIR; exec bash "$p" ) </dev/null >"$logfile" 2>&1 &
  pid="$!"
  set +m
  # Record the slot before the ps lookup so a signal arriving while ps runs still stops the suite.
  SLOT_PID[$slot]="$pid"
  SLOT_PGID[$slot]=""
  SLOT_PLAN[$slot]="$idx"
  SLOT_START[$slot]="$SECONDS"
  lookup_slot_pgid "$slot"
  printf 'started %s\n' "$label"
}

finish_slot() { # SLOT RC TIMED_OUT
  local slot="$1" rc="$2" timed_out="$3" idx label base name logfile elapsed
  idx="${SLOT_PLAN[$slot]}"
  label="${PLAN_LABELS[$idx]}"
  base="${label#tests/}"
  name="${base%.sh}"
  logfile="$WORK/log/$name.log"
  elapsed=$((SECONDS - ${SLOT_START[$slot]}))
  SLOT_PID[$slot]=""
  SLOT_PGID[$slot]=""
  SLOT_PLAN[$slot]=""
  DONE=$((DONE + 1))
  FINISHED_LABELS+=("$label")
  print_log "$logfile"
  if [ "$timed_out" = 1 ]; then
    printf 'FAILED: %s (timed out after %ss)\n' "$label" "$TIMEOUT"
    FAILED_LINES+=("FAILED: $label (timed out after ${TIMEOUT}s)")
    printf '<== %s exit=124 seconds=%s\n' "$label" "$elapsed"
    FAILURES=$((FAILURES + 1))
  else
    printf '<== %s exit=%s seconds=%s\n' "$label" "$rc" "$elapsed"
    if [ "$rc" != 0 ]; then
      printf 'FAILED: %s (exit %s)\n' "$label" "$rc"
      FAILED_LINES+=("FAILED: $label (exit $rc)")
      FAILURES=$((FAILURES + 1))
    fi
  fi
}

timeout_slot() { # SLOT
  local slot="$1" pid rc waited
  pid="${SLOT_PID[$slot]}"
  signal_slot "$slot" TERM
  waited=0
  while [ "$waited" -lt 50 ] && slot_alive "$slot"; do
    sleep 0.1
    waited=$((waited + 1))
  done
  # Always send KILL to the suite's own process group after the grace period, even when the leader
  # has exited and a child that ignores TERM is still running in that group.
  signal_slot "$slot" KILL
  rc=0
  wait "$pid" 2>/dev/null || rc=$?
  finish_slot "$slot" "$rc" 1
}

TOTAL="${#PLAN_PATHS[@]}"
NEXT=0
ACTIVE=0
DONE=0
FAILURES=0
FINISHED_LABELS=()
FAILED_LINES=()

while [ "$NEXT" -lt "$TOTAL" ] || [ "$ACTIVE" -gt 0 ]; do
  while [ "$ACTIVE" -lt "$JOBS" ] && [ "$NEXT" -lt "$TOTAL" ]; do
    slot=-1
    j=0
    while [ "$j" -lt "$JOBS" ]; do
      if [ -z "${SLOT_PID[$j]}" ]; then
        slot="$j"
        break
      fi
      j=$((j + 1))
    done
    [ "$slot" -ge 0 ] || break
    start_suite "$slot" "$NEXT"
    ACTIVE=$((ACTIVE + 1))
    NEXT=$((NEXT + 1))
  done

  progressed=0
  j=0
  while [ "$j" -lt "$JOBS" ]; do
    pid="${SLOT_PID[$j]}"
    if [ -n "$pid" ]; then
      if ! kill -0 "$pid" 2>/dev/null; then
        rc=0
        wait "$pid" 2>/dev/null || rc=$?
        finish_slot "$j" "$rc" 0
        ACTIVE=$((ACTIVE - 1))
        progressed=1
      elif [ $((SECONDS - ${SLOT_START[$j]})) -ge "$TIMEOUT" ]; then
        timeout_slot "$j"
        ACTIVE=$((ACTIVE - 1))
        progressed=1
      fi
    fi
    j=$((j + 1))
  done
  if [ "$ACTIVE" -gt 0 ] && [ "$progressed" -eq 0 ]; then
    sleep 0.2
  fi
done

printf 'planned: %s suites, finished: %s suites\n' "$TOTAL" "$DONE"
expected_sorted="$(printf '%s\n' "${PLAN_LABELS[@]}" | sort)"
finished_sorted="$(printf '%s\n' "${FINISHED_LABELS[@]}" | sort)"
unique_count="$(printf '%s\n' "${FINISHED_LABELS[@]}" | sort -u | wc -l | tr -d ' ')"
SET_OK=1
if [ "$finished_sorted" != "$expected_sorted" ] || [ "$unique_count" != "$TOTAL" ]; then
  SET_OK=0
  printf 'FAILED: finished suites are not the planned suites exactly once\n'
fi
if [ "${#FAILED_LINES[@]}" -gt 0 ]; then
  for line in "${FAILED_LINES[@]}"; do
    printf '%s\n' "$line"
  done
fi
if [ "$FAILURES" -gt 0 ] || [ "$SET_OK" -ne 1 ]; then
  exit 1
fi
exit 0
