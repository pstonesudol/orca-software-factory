#!/bin/bash
# scripts/shard-suites.sh: deterministic longest-processing-time sharding of tests/*-suite.sh.
# Usage:
#   shard-suites.sh [--shards N] [--dir DIR] [--weights FILE] INDEX
#   shard-suites.sh [--shards N] [--dir DIR] [--weights FILE] --plan
#   shard-suites.sh [--shards N] [--dir DIR] [--weights FILE] --verify
# Prints suite paths for one shard, or the full plan, or verifies that all shards cover the
# suite glob exactly once. A suite with no row in the weights file gets DEFAULT_WEIGHT seconds.
# Bash 3.2 safe (macOS /bin/bash).
set -eo pipefail
export LC_ALL=C

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DEFAULT_WEIGHT=60
SHARDS=8
DIR="$ROOT/tests"
WEIGHTS=""
MODE=index
INDEX=""
TAB=$'\t'

usage() {
  cat <<'EOF'
Usage: shard-suites.sh [--shards N] [--dir DIR] [--weights FILE] INDEX
       shard-suites.sh [--shards N] [--dir DIR] [--weights FILE] --plan
       shard-suites.sh [--shards N] [--dir DIR] [--weights FILE] --verify

Defaults: --shards 8, --dir <repo root>/tests, --weights <dir>/suite-weights.tsv.
A suite with no row in the weights file gets a default weight of 60 seconds.
EOF
}

die() {
  echo "shard-suites: $*" >&2
  exit 1
}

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
    --dir)
      [ $# -ge 2 ] || die "--dir needs a value"
      DIR="$2"
      shift 2
      ;;
    --dir=*)
      DIR="${1#*=}"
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
    --plan)
      [ "$MODE" = index ] || die "--plan and --verify are mutually exclusive"
      MODE=plan
      shift
      ;;
    --verify)
      [ "$MODE" = index ] || die "--plan and --verify are mutually exclusive"
      MODE=verify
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

if [ "$MODE" = index ]; then
  [ -n "$INDEX" ] || die "missing shard index"
  case "$INDEX" in
    ''|*[!0-9]*) die "shard index must be a number: $INDEX" ;;
  esac
  INDEX=$((10#$INDEX))
  if [ "$INDEX" -lt 1 ] || [ "$INDEX" -gt "$SHARDS" ]; then
    die "shard index $INDEX is outside 1..$SHARDS"
  fi
else
  [ -z "$INDEX" ] || die "unexpected argument: $INDEX"
fi

[ -d "$DIR" ] || die "suite directory not found: $DIR"
DIR_ABS="$(cd "$DIR" && pwd)"
[ -n "$WEIGHTS" ] || WEIGHTS="$DIR_ABS/suite-weights.tsv"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/ofs-shard-suites.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

shopt -s nullglob
all_suites=("$DIR_ABS"/*-suite.sh)
shopt -u nullglob
# Wrappers are left out of every mode. Their parts are the shardable suites, so a wrapper
# is never planned twice beside the parts it runs. Refuse a wrapper with no parts or a
# missing part instead of quietly dropping coverage.
suites=()
for s in "${all_suites[@]}"; do
  base="${s##*/}"
  marker=""
  while IFS= read -r line; do
    case "$line" in
      '# suite-parts:'*) marker="$line"; break;;
    esac
  done < "$s"
  if [ -n "$marker" ]; then
    list="${marker#*suite-parts:}"
    set -f
    parts=()
        # shellcheck disable=SC2086
for p in $list; do
      parts+=("$p")
    done
    set +f
    if [ "${#parts[@]}" -eq 0 ]; then
      die "wrapper $base has an empty suite-parts line"
    fi
    for p in "${parts[@]}"; do
      if [ ! -f "$DIR_ABS/$p" ]; then
        die "wrapper $base names a missing part: $p"
      fi
    done
    continue
  fi
  suites+=("$s")
done
if [ "${#suites[@]}" -eq 0 ]; then
  die "no *-suite.sh files in $DIR_ABS"
fi

# Normalize the weights file: drop CR, comments, blank lines and unknown/malformed rows.
: > "$TMP/weights"
if [ -f "$WEIGHTS" ]; then
  sed 's/\r$//' "$WEIGHTS" | awk -F "$TAB" '
    /^[[:space:]]*(#|$)/ { next }
    {
      key = $1
      val = $2
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", val)
      if (key != "" && val ~ /^[0-9]+$/) print key "\t" val
    }
  ' > "$TMP/weights"
fi

weights_keys=()
weights_vals=()
while IFS="$TAB" read -r k v; do
  [ -n "$k" ] || continue
  weights_keys+=("$k")
  weights_vals+=("$v")
done < "$TMP/weights"

# Build one weight/name/path row per suite, then sort by weight descending, name ascending.
: > "$TMP/weighted"
for s in "${suites[@]}"; do
  base="${s##*/}"
  stem="${base%.sh}"
  weight="$DEFAULT_WEIGHT"
  i=0
  while [ "$i" -lt "${#weights_keys[@]}" ]; do
    key="${weights_keys[$i]}"
    if [ "$key" = "$base" ] || [ "$key" = "$stem" ]; then
      weight="${weights_vals[$i]}"
    fi
    i=$((i + 1))
  done
  printf '%s\t%s\t%s\n' "$weight" "$base" "$s" >> "$TMP/weighted"
done
sort -t "$TAB" -k1,1nr -k2,2 "$TMP/weighted" > "$TMP/sorted"

# Assign each suite to the shard with the smallest running total, ties to the lowest index.
shard_totals=()
j=1
while [ "$j" -le "$SHARDS" ]; do
  : > "$TMP/shard.$j"
  shard_totals[$j]=0
  j=$((j + 1))
done
while IFS="$TAB" read -r weight base full; do
  best=1
  j=2
  while [ "$j" -le "$SHARDS" ]; do
    if [ "${shard_totals[$j]}" -lt "${shard_totals[$best]}" ]; then
      best="$j"
    fi
    j=$((j + 1))
  done
  shard_totals[$best]=$((shard_totals[$best] + weight))
  printf '%s\n' "$full" >> "$TMP/shard.$best"
done < "$TMP/sorted"

display_path() { # FULL_PATH
  case "$1" in
    "$ROOT"/*) printf '%s\n' "${1#"$ROOT"/}" ;;
    *) printf '%s\n' "$1" ;;
  esac
}

case "$MODE" in
  plan)
    j=1
    while [ "$j" -le "$SHARDS" ]; do
      printf 'shard %s: total %ss\n' "$j" "${shard_totals[$j]}"
      while IFS= read -r full; do
        [ -n "$full" ] || continue
        printf '  %s\n' "$(display_path "$full")"
      done < "$TMP/shard.$j"
      j=$((j + 1))
    done
    ;;
  index)
    while IFS= read -r full; do
      [ -n "$full" ] || continue
      display_path "$full"
    done < "$TMP/shard.$INDEX"
    ;;
  verify)
    : > "$TMP/expected"
    for s in "${suites[@]}"; do
      display_path "$s" >> "$TMP/expected"
    done
    : > "$TMP/actual"
    j=1
    while [ "$j" -le "$SHARDS" ]; do
      if [ -s "$TMP/shard.$j" ]; then
        while IFS= read -r full; do
          [ -n "$full" ] || continue
          display_path "$full" >> "$TMP/actual"
        done < "$TMP/shard.$j"
      fi
      j=$((j + 1))
    done
    sort -o "$TMP/expected.sorted" "$TMP/expected"
    sort -o "$TMP/actual.sorted" "$TMP/actual"
    if diff -u -L expected -L actual "$TMP/expected.sorted" "$TMP/actual.sorted" > "$TMP/verify.diff"; then
      echo "verified: ${#suites[@]} suites across $SHARDS shards"
    else
      echo "shard coverage mismatch:" >&2
      cat "$TMP/verify.diff" >&2
      exit 1
    fi
    ;;
esac
