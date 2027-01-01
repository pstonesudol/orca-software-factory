#!/bin/bash
# tests/run-parts.sh WRAPPER [REPO_DIR]
# Runs each part named by the wrapper's "# suite-parts:" line in order, passes REPO_DIR on
# to each part, keeps going after a failing part, prints the failed part names and a summed
# RESULT line, and exits 0 only when every part passed.
# Exits 2 when the wrapper has no parts, a part is missing, or a part is itself a wrapper.
# Bash 3.2 safe (macOS /bin/bash).
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
WRAPPER="${1:-}"
[ -n "$WRAPPER" ] || { echo "run-parts: usage: run-parts.sh WRAPPER [REPO_DIR]" >&2; exit 2; }
shift
REPO="${1:-}"
[ -f "$WRAPPER" ] || { echo "run-parts: wrapper not found: $WRAPPER" >&2; exit 2; }

MARKER=""
while IFS= read -r line; do
  case "$line" in
    '# suite-parts:'*) MARKER="$line"; break;;
  esac
done < "$WRAPPER"
[ -n "$MARKER" ] || { echo "run-parts: no suite-parts line in $WRAPPER" >&2; exit 2; }

LIST="${MARKER#*suite-parts:}"
set -f
# Split the space-separated part list without globbing.
PARTS=()
# shellcheck disable=SC2086
for p in $LIST; do
  PARTS+=("$p")
done
set +f
[ "${#PARTS[@]}" -gt 0 ] || { echo "run-parts: empty suite-parts line in $WRAPPER" >&2; exit 2; }

DIR="$(cd "$(dirname "$WRAPPER")" && pwd)"
for p in "${PARTS[@]}"; do
  file="$DIR/$p"
  if [ ! -f "$file" ]; then
    echo "run-parts: missing part: $p" >&2
    exit 2
  fi
  if grep -q '^# suite-parts:' "$file"; then
    echo "run-parts: part is itself a wrapper: $p" >&2
    exit 2
  fi
done

TMP="$(mktemp -d "${TMPDIR:-/tmp}/ofs-run-parts.XXXXXX")" || exit 2
trap 'rm -rf "$TMP"' EXIT

total_pass=0
total_fail=0
failed=""
i=0
for p in "${PARTS[@]}"; do
  i=$((i + 1))
  out="$TMP/part-$i.out"
  rc=0
  if [ -n "$REPO" ]; then
    bash "$DIR/$p" "$REPO" > "$out" 2>&1 || rc=$?
  else
    bash "$DIR/$p" > "$out" 2>&1 || rc=$?
  fi
  cat "$out"
  line="$(grep -E '^RESULT: [0-9]+ passed, [0-9]+ failed$' "$out" | tail -n 1 || true)"
  parsed=0
  if [ -n "$line" ]; then
    nums="${line#RESULT: }"
    pnum="${nums%% passed*}"
    fnum="${nums#* passed, }"
    fnum="${fnum%% failed*}"
    total_pass=$((total_pass + pnum))
    total_fail=$((total_fail + fnum))
    parsed=1
  fi
  if [ "$rc" -ne 0 ] || [ "$parsed" -eq 0 ]; then
    failed="$failed $p"
    if [ "$parsed" -eq 0 ]; then
      total_fail=$((total_fail + 1))
    elif [ "$rc" -ne 0 ] && [ "$fnum" -eq 0 ]; then
      total_fail=$((total_fail + 1))
    fi
  fi
done

for p in $failed; do
  echo "run-parts: failed part: $p"
done
echo
echo "RESULT: $total_pass passed, $total_fail failed"
if [ -n "$failed" ] || [ "$total_fail" -ne 0 ]; then
  exit 1
fi
exit 0
