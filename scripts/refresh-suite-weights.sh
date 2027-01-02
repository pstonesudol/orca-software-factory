#!/bin/bash
# scripts/refresh-suite-weights.sh: rebuild a suite weights file from one finished CI run.
# Usage:
#   scripts/refresh-suite-weights.sh --run RUN_ID [--repo OWNER/REPO] [--branch NAME]
#                                    [--workflow linux|macos] [--dir DIR] [--out FILE]
#                                    [--logs DIR] [--shards N] [--dry-run]
# Reads one completed successful CI run on --branch (default main for linux, required for macos),
# requires every "suites <n>" or "macOS suites <n>" job to have succeeded, times each
# tests/<name>-suite.sh from the runner completion lines or the extracted log markers, and writes
# the weights file atomically. --logs DIR times an already extracted log directory instead of
# downloading it. --dry-run prints the unified diff and writes nothing.
# Exit 0 written (or dry run), 1 usage error, 2 the named run is not usable,
# 3 the run's data is incomplete (nothing written).
# Bash 3.2 safe (macOS /bin/bash).
set -eo pipefail
export LC_ALL=C

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEFAULT_WEIGHT=60
SHARDS=8
SHARDS_SET=0
WORKFLOW=linux
DIR="$ROOT/tests"
OUT=""
LOGS=""
REPO=""
BRANCH="main"
BRANCH_SET=0
RUN_ID=""
DRY_RUN=0
TAB=$'\t'
WORK=""

usage() {
  sed -n '3,13p' "$0" | sed 's/^# \{0,1\}//'
}

die() {
  echo "refresh-suite-weights: $*" >&2
  exit 1
}

fail_run() {
  echo "refresh-suite-weights: $*" >&2
  exit 2
}

fail_data() {
  echo "refresh-suite-weights: $*" >&2
  exit 3
}

cleanup() {
  [ -n "$WORK" ] && rm -rf "$WORK"
}
trap cleanup EXIT

while [ $# -gt 0 ]; do
  case "$1" in
    --run)
      [ $# -ge 2 ] || die "--run needs a value"
      RUN_ID="$2"
      shift 2
      ;;
    --run=*)
      RUN_ID="${1#*=}"
      shift
      ;;
    --repo)
      [ $# -ge 2 ] || die "--repo needs a value"
      REPO="$2"
      shift 2
      ;;
    --repo=*)
      REPO="${1#*=}"
      shift
      ;;
    --branch)
      [ $# -ge 2 ] || die "--branch needs a value"
      BRANCH="$2"
      BRANCH_SET=1
      shift 2
      ;;
    --branch=*)
      BRANCH="${1#*=}"
      BRANCH_SET=1
      shift
      ;;
    --workflow)
      [ $# -ge 2 ] || die "--workflow needs a value"
      WORKFLOW="$2"
      shift 2
      ;;
    --workflow=*)
      WORKFLOW="${1#*=}"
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
    --out)
      [ $# -ge 2 ] || die "--out needs a value"
      OUT="$2"
      shift 2
      ;;
    --out=*)
      OUT="${1#*=}"
      shift
      ;;
    --logs)
      [ $# -ge 2 ] || die "--logs needs a value"
      LOGS="$2"
      shift 2
      ;;
    --logs=*)
      LOGS="${1#*=}"
      shift
      ;;
    --shards)
      [ $# -ge 2 ] || die "--shards needs a value"
      SHARDS="$2"
      SHARDS_SET=1
      shift 2
      ;;
    --shards=*)
      SHARDS="${1#*=}"
      SHARDS_SET=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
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
      die "unexpected argument: $1"
      ;;
  esac
done
[ $# -eq 0 ] || die "unexpected argument: $1"

[ -n "$RUN_ID" ] || die "missing --run RUN_ID"
case "$RUN_ID" in
  *[!0-9]*) die "--run must be a numeric run id: $RUN_ID" ;;
esac
case "$WORKFLOW" in
  linux|macos) ;;
  *) die "--workflow must be linux or macos: $WORKFLOW" ;;
esac
if [ "$WORKFLOW" = macos ] && [ "$SHARDS_SET" -eq 0 ]; then
  SHARDS=5
fi
case "$SHARDS" in
  ''|*[!0-9]*) die "--shards must be a positive integer: $SHARDS" ;;
esac
[ "$SHARDS" -ge 1 ] || die "--shards must be at least 1"
[ -n "$BRANCH" ] || die "--branch needs a non-empty value"
if [ "$WORKFLOW" = macos ] && [ "$BRANCH_SET" -eq 0 ]; then
  die "--workflow macos needs an explicit --branch NAME"
fi
[ -d "$DIR" ] || die "suite directory not found: $DIR"
DIR_ABS="$(cd "$DIR" && pwd)"
if [ -z "$OUT" ]; then
  if [ "$WORKFLOW" = macos ]; then
    OUT="$DIR_ABS/suite-weights-macos.tsv"
  else
    OUT="$DIR_ABS/suite-weights.tsv"
  fi
fi
OUT_DIR="$(dirname "$OUT")"
[ -d "$OUT_DIR" ] || die "output directory not found: $OUT_DIR"
if [ -n "$REPO" ]; then
  case "$REPO" in
    */*/*|/*|*/|"") die "--repo must be OWNER/REPO: $REPO" ;;
    ?*/?*) ;;
    *) die "--repo must be OWNER/REPO: $REPO" ;;
  esac
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/ofs-refresh-suite-weights.XXXXXX")" || die "could not create a temp directory"

if [ -z "$REPO" ]; then
  REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null)" || fail_run "could not resolve the repository for run $RUN_ID; pass --repo OWNER/REPO"
fi
case "$REPO" in
  */*/*|/*|*/|"") fail_run "could not resolve the repository for run $RUN_ID; pass --repo OWNER/REPO" ;;
  ?*/?*) ;;
  *) fail_run "could not resolve the repository for run $RUN_ID; pass --repo OWNER/REPO" ;;
esac

# 1. Read the named run metadata and refuse a run that is not a finished successful CI run on BRANCH.
RUN_JSON="$(gh api "repos/$REPO/actions/runs/$RUN_ID" 2>/dev/null)" \
  || fail_run "could not read run $RUN_ID of $REPO"
printf '%s' "$RUN_JSON" | jq -e 'type == "object"' >/dev/null 2>&1 \
  || fail_run "run $RUN_ID metadata is not valid JSON"

run_field() { # JQ_FILTER
  printf '%s' "$RUN_JSON" | jq -r "$1 // empty" 2>/dev/null || true
}
RUN_STATUS="$(run_field '.status')"
RUN_CONCLUSION="$(run_field '.conclusion')"
RUN_BRANCH="$(run_field '.head_branch')"
RUN_EVENT="$(run_field '.event')"
RUN_HEAD_REPO="$(run_field '.head_repository.full_name')"
RUN_PATH="$(run_field '.path')"
RUN_URL="$(run_field '.html_url')"
RUN_UPDATED="$(run_field '.updated_at')"
RUN_CREATED="$(run_field '.created_at')"

if [ "$WORKFLOW" = macos ]; then
  JOB_PREFIX="macOS suites "
  EXPECTED_PATH=".github/workflows/ci-macos.yml"
else
  JOB_PREFIX="suites "
  EXPECTED_PATH=".github/workflows/ci.yml"
fi

[ "$RUN_STATUS" = "completed" ] || fail_run "run $RUN_ID status is '${RUN_STATUS:-unknown}', expected completed"
[ "$RUN_CONCLUSION" = "success" ] || fail_run "run $RUN_ID conclusion is '${RUN_CONCLUSION:-unknown}', expected success"
[ "$RUN_BRANCH" = "$BRANCH" ] || fail_run "run $RUN_ID ran on branch '${RUN_BRANCH:-unknown}', expected $BRANCH"
if [ "$WORKFLOW" = macos ]; then
  case "$RUN_EVENT" in
    pull_request|push) ;;
    *) fail_run "run $RUN_ID event is '${RUN_EVENT:-unknown}', expected pull_request or push" ;;
  esac
else
  [ "$RUN_EVENT" = "push" ] || fail_run "run $RUN_ID event is '${RUN_EVENT:-unknown}', expected push"
fi
[ "$RUN_HEAD_REPO" = "$REPO" ] || fail_run "run $RUN_ID head repository is '${RUN_HEAD_REPO:-unknown}', expected $REPO"
[ "$RUN_PATH" = "$EXPECTED_PATH" ] || fail_run "run $RUN_ID workflow path is '${RUN_PATH:-unknown}', expected $EXPECTED_PATH"
[ -n "$RUN_URL" ] || RUN_URL="https://github.com/$REPO/actions/runs/$RUN_ID"
[ -n "$RUN_UPDATED" ] || RUN_UPDATED="$RUN_CREATED"
COMPLETED_DATE="${RUN_UPDATED%%T*}"
case "$COMPLETED_DATE" in
  [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]) ;;
  *) fail_run "run $RUN_ID has no usable UTC completion date" ;;
esac

# 2. Require every "suites <n>" job to exist and have concluded success.
JOBS_JSON="$(gh api "repos/$REPO/actions/runs/$RUN_ID/jobs" 2>/dev/null)" \
  || fail_data "could not read the jobs of run $RUN_ID"
printf '%s' "$JOBS_JSON" | jq -e '.jobs | type == "array"' >/dev/null 2>&1 \
  || fail_data "the jobs of run $RUN_ID are not valid JSON"
: > "$WORK/jobs"
printf '%s' "$JOBS_JSON" | jq -r '.jobs[] | [.name, (.conclusion // "null")] | @tsv' > "$WORK/jobs" 2>/dev/null \
  || fail_data "could not parse the jobs of run $RUN_ID"

# Refuse a run with a group job above --shards, so no group's timings are silently dropped.
while IFS="$TAB" read -r jname jconcl; do
  case "$jname" in
    "$JOB_PREFIX"*)
      extra_num="${jname#$JOB_PREFIX}"
      case "$extra_num" in
        ''|*[!0-9]*) ;;
        *)
          extra_num=$((10#$extra_num))
          if [ "$extra_num" -gt "$SHARDS" ]; then
            fail_data "run $RUN_ID has job '$jname' but --shards $SHARDS was given; use --shards $extra_num"
          fi
          ;;
      esac
      ;;
  esac
done < "$WORK/jobs"

n=1
while [ "$n" -le "$SHARDS" ]; do
  job_name="${JOB_PREFIX}$n"
  found=0
  conclusion=""
  while IFS="$TAB" read -r jname jconcl; do
    if [ "$jname" = "$job_name" ]; then
      found=1
      conclusion="$jconcl"
    fi
  done < "$WORK/jobs"
  if [ "$found" -eq 0 ]; then
    fail_data "run $RUN_ID is missing the job '$job_name'"
  fi
  if [ "$conclusion" != "success" ]; then
    fail_data "run $RUN_ID job '$job_name' concluded '$conclusion', expected success"
  fi
  n=$((n + 1))
done

# 3. Use the supplied extracted logs or download the run's logs and unzip them.
if [ -n "$LOGS" ]; then
  [ -d "$LOGS" ] || die "logs directory not found: $LOGS"
  LOGDIR="$(cd "$LOGS" && pwd)"
else
  mkdir -p "$WORK/logs"
  gh api "repos/$REPO/actions/runs/$RUN_ID/logs" > "$WORK/run.zip" 2>/dev/null \
    || fail_data "could not download the logs of run $RUN_ID"
  unzip -q -o "$WORK/run.zip" -d "$WORK/logs" >/dev/null 2>&1 \
    || fail_data "could not extract the logs of run $RUN_ID"
  LOGDIR="$WORK/logs"
fi

ts_to_ms() { # ISO8601_UTC -> epoch milliseconds on stdout
  local ts="$1" datepart base frac ms epoch
  case "$ts" in
    *Z) ;;
    *) return 1 ;;
  esac
  datepart="${ts%Z}"
  base="${datepart%%.*}"
  if [ "$datepart" != "$base" ]; then
    frac="${datepart#*.}"
    case "$frac" in
      *[!0-9]*) return 1 ;;
    esac
  fi
  case "$base" in
    ????-??-??T??:??:??) ;;
    *) return 1 ;;
  esac
  case "$base" in
    *[!0-9T:-]*) return 1 ;;
  esac
  if epoch=$(date -j -u -f "%Y-%m-%dT%H:%M:%S" "$base" +%s 2>/dev/null); then
    :
  elif epoch=$(date -u -d "$base" +%s 2>/dev/null); then
    :
  else
    return 1
  fi
  case "$epoch" in
    ''|*[!0-9]*) return 1 ;;
  esac
  ms="${frac}000"
  ms="${ms:0:3}"
  printf '%s\n' "$((epoch * 1000 + 10#$ms))"
}

# 4. Parse the top-level extracted log of each required group job for suite timings.
: > "$WORK/suite-logs"
n=1
while [ "$n" -le "$SHARDS" ]; do
  job_name="${JOB_PREFIX}$n"
  found=0
  if [ "$WORKFLOW" = macos ]; then
    log_glob="*macOS suites $n.txt"
  else
    log_glob="*suites $n.txt"
  fi
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    base="${f##*/}"
    if [ "$WORKFLOW" = macos ]; then
      case "$base" in
        "macOS suites $n.txt"|*"_macOS suites $n.txt")
          printf '%s\n' "$f" >> "$WORK/suite-logs"
          found=$((found + 1))
          ;;
      esac
    else
      case "$base" in
        "suites $n.txt"|*"_suites $n.txt")
          printf '%s\n' "$f" >> "$WORK/suite-logs"
          found=$((found + 1))
          ;;
      esac
    fi
  done < <(find "$LOGDIR" -maxdepth 1 -type f -name "$log_glob" | sort)
  if [ "$found" -eq 0 ]; then
    fail_data "run $RUN_ID is missing the extracted log for job '$job_name'"
  fi
  n=$((n + 1))
done

: > "$WORK/rows"
seen_names=()
logs_with_timing=0
total_timings=0

close_re='^<==[[:space:]]+tests/([^/[:space:]]+)-suite\.sh[[:space:]]+exit=([0-9]+)[[:space:]]+seconds=([0-9]+)[[:space:]]*$'

record_row() { # NAME SECS FILE
  local name="$1" secs="$2" seen
  for seen in "${seen_names[@]}"; do
    if [ "$seen" = "$name" ]; then
      fail_data "suite $name is timed more than once across the shard logs"
    fi
  done
  seen_names+=("$name")
  printf '%s\t%s\n' "$name" "$secs" >> "$WORK/rows"
}

while IFS= read -r f; do
  [ -n "$f" ] || continue
  close_names=()
  close_secs=()
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    body="$line"
    if [[ "$line" =~ ^([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?Z)[[:space:]](.*)$ ]]; then
      body="${BASH_REMATCH[3]}"
    fi
    if [[ "$body" =~ $close_re ]]; then
      close_name="${BASH_REMATCH[1]}-suite"
      close_sec=$((10#${BASH_REMATCH[3]}))
      [ "$close_sec" -lt 1 ] && close_sec=1
      close_names+=("$close_name")
      close_secs+=("$close_sec")
    elif [[ "$body" == "<== tests/"* ]]; then
      fail_data "malformed suite completion line in $f: $line"
    fi
  done < "$f"

  if [ "${#close_names[@]}" -gt 0 ]; then
    logs_with_timing=$((logs_with_timing + 1))
    i=0
    while [ "$i" -lt "${#close_names[@]}" ]; do
      record_row "${close_names[$i]}" "${close_secs[$i]}" "$f"
      total_timings=$((total_timings + 1))
      i=$((i + 1))
    done
    continue
  fi

  marker_names=()
  marker_starts=()
  last_ts=""
  while IFS= read -r line || [ -n "$line" ]; do
    line="${line%$'\r'}"
    ts=""
    body="$line"
    if [[ "$line" =~ ^([0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?Z)[[:space:]](.*)$ ]]; then
      ts="${BASH_REMATCH[1]}"
      body="${BASH_REMATCH[3]}"
      last_ts="$ts"
    fi
    if [[ "$body" =~ ^==\>[[:space:]]+tests/([^/[:space:]]+)-suite\.sh[[:space:]]*$ ]]; then
      if [ -z "$ts" ]; then
        fail_data "marker line with no parseable timestamp in $f: $line"
      fi
      marker_name="${BASH_REMATCH[1]}-suite"
      start_ms="$(ts_to_ms "$ts")" || fail_data "marker line with no parseable timestamp in $f: $line"
      marker_names+=("$marker_name")
      marker_starts+=("$start_ms")
    elif [[ "$body" == "==> tests/"* ]]; then
      fail_data "malformed suite marker line in $f: $line"
    elif [[ "$line" == *"==> tests/"*"-suite.sh"* ]]; then
      fail_data "marker line with no parseable timestamp in $f: $line"
    fi
  done < "$f"

  count="${#marker_names[@]}"
  [ "$count" -gt 0 ] || continue
  logs_with_timing=$((logs_with_timing + 1))
  [ -n "$last_ts" ] || fail_data "log $f has a suite marker but no timestamped end line"
  last_ms="$(ts_to_ms "$last_ts")" || fail_data "log $f ends with an unparseable timestamp: $last_ts"

  i=0
  while [ "$i" -lt "$count" ]; do
    if [ $((i + 1)) -lt "$count" ]; then
      end_ms="${marker_starts[$((i + 1))]}"
    else
      end_ms="$last_ms"
    fi
    start_ms="${marker_starts[$i]}"
    name="${marker_names[$i]}"
    if [ "$end_ms" -le "$start_ms" ]; then
      fail_data "suite $name in $f has no end timestamp after its start"
    fi
    dur_ms=$((end_ms - start_ms))
    secs=$(((dur_ms + 500) / 1000))
    [ "$secs" -lt 1 ] && secs=1
    record_row "$name" "$secs" "$f"
    total_timings=$((total_timings + 1))
    i=$((i + 1))
  done
done < "$WORK/suite-logs"

if [ "$total_timings" -eq 0 ]; then
  fail_data "no suite marker lines or completion lines found in the logs of run $RUN_ID"
fi
if [ "$logs_with_timing" -lt "$SHARDS" ]; then
  fail_data "expected $SHARDS shard logs with suite markers or timings, found $logs_with_timing"
fi

# 5. A suite in DIR without timing in this run keeps the default weight.
shopt -s nullglob
for s in "$DIR_ABS"/*-suite.sh; do
  base="${s##*/}"
  stem="${base%.sh}"
  if grep -q '^# suite-parts:' "$s"; then
    continue
  fi
  timed=0
  for seen in "${seen_names[@]}"; do
    if [ "$seen" = "$stem" ]; then
      timed=1
    fi
  done
  if [ "$timed" -eq 0 ]; then
    echo "refresh-suite-weights: $stem: no timing in run $RUN_ID, keeping the default weight" >&2
  fi
done
shopt -u nullglob

# 6. Build the generated file in the work directory, then diff it or stage it beside the target and rename it into place.
sort -t "$TAB" -k1,1 "$WORK/rows" > "$WORK/rows.sorted"
NEW="$WORK/suite-weights.tsv"
if [ "$WORKFLOW" = macos ]; then
  {
    printf '# Suite weights in seconds, used by scripts/shard-suites.sh to balance CI shards.\n'
    printf '# Generated by scripts/refresh-suite-weights.sh from macOS workflow run %s on %s.\n' "$RUN_ID" "$BRANCH"
    printf '# Run URL: %s\n' "$RUN_URL"
    printf '# Run completed (UTC): %s\n' "$COMPLETED_DATE"
    printf '# Format: <suite-name><TAB><seconds>. A suite with no row gets the default weight of %s.\n' "$DEFAULT_WEIGHT"
    printf '# Regenerate: scripts/refresh-suite-weights.sh --workflow macos --run %s --branch %s --shards %s\n' "$RUN_ID" "$BRANCH" "$SHARDS"
    cat "$WORK/rows.sorted" || true
  } > "$NEW"
else
  {
    printf '# Suite weights in seconds, used by scripts/shard-suites.sh to balance CI shards.\n'
    printf '# Generated by scripts/refresh-suite-weights.sh from CI run %s on %s.\n' "$RUN_ID" "$BRANCH"
    printf '# Run URL: %s\n' "$RUN_URL"
    printf '# Run completed (UTC): %s\n' "$COMPLETED_DATE"
    printf '# Format: <suite-name><TAB><seconds>. A suite with no row gets the default weight of %s.\n' "$DEFAULT_WEIGHT"
    printf '# Regenerate: scripts/refresh-suite-weights.sh --run %s --shards %s\n' "$RUN_ID" "$SHARDS"
    cat "$WORK/rows.sorted" || true
  } > "$NEW"
fi

if [ "$DRY_RUN" -eq 1 ]; then
  rc=0
  if [ -f "$OUT" ]; then
    diff -u "$OUT" "$NEW" || rc=$?
  else
    diff -u /dev/null "$NEW" || rc=$?
  fi
  [ "$rc" -le 1 ] || die "could not diff $OUT against the generated file"
  exit 0
fi

tmp_out="$(mktemp "$OUT_DIR/.suite-weights.XXXXXX")" || die "could not stage $OUT"
if ! cp "$NEW" "$tmp_out"; then
  rm -f "$tmp_out"
  die "could not stage $OUT"
fi
if ! mv -f "$tmp_out" "$OUT"; then
  rm -f "$tmp_out"
  die "could not replace $OUT"
fi
exit 0
