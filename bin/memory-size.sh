#!/bin/bash
# memory-size.sh [-h|--help]
# Reports the size of every Factory Lead MEMORY.md against the 20 KB limit.
# Reads ${FACTORY_BOTS_DIR:-$HOME/.orca/bots} and each */bot.json whose name is exactly Factory Lead.
# Read only: writes no file, makes no orca or network call.
# Prints one line per matching folder that has a MEMORY.md.
# Exit 0: nothing over the limit; 1: at least one over; 2: cannot check (a 2 wins over a 1).
LIMIT=20480
BOTS="${FACTORY_BOTS_DIR:-$HOME/.orca/bots}"
usage() {
  printf '%s\n' 'Usage: memory-size.sh [-h|--help]'
  printf '%s\n' 'Reports the size of every Factory Lead MEMORY.md against the 20 KB limit.'
}
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0;;
    *) echo "memory-size: unknown argument: $1" >&2; usage >&2; exit 2;;
  esac
done

if ! command -v jq >/dev/null 2>&1; then
  echo "memory-size: jq is not installed; cannot read bot.json" >&2
  exit 2
fi

if [ ! -e "$BOTS" ] && [ ! -L "$BOTS" ]; then
  echo "no Factory Lead memory file to check"
  exit 0
fi
if [ ! -d "$BOTS" ] || [ ! -r "$BOTS" ] || [ ! -x "$BOTS" ]; then
  echo "memory-size: cannot read bots folder: $BOTS" >&2
  exit 2
fi

checked=0
over=0
err=0
for bf in "$BOTS"/*/bot.json; do
  [ -e "$bf" ] || [ -L "$bf" ] || continue
  if [ ! -f "$bf" ] || [ ! -r "$bf" ]; then
    echo "memory-size: warning: cannot read bot file: $bf" >&2
    continue
  fi
  if ! name=$(jq -e -r 'if type == "object" then (if (.name | type) == "string" then .name else "" end) else error("not an object") end' "$bf" 2>/dev/null); then
    echo "memory-size: warning: invalid bot file: $bf" >&2
    continue
  fi
  [ "$name" = "Factory Lead" ] || continue
  dir=${bf%/bot.json}
  mem="$dir/MEMORY.md"
  if [ ! -e "$mem" ] && [ ! -L "$mem" ]; then
    continue
  fi
  if [ ! -f "$mem" ]; then
    echo "memory-size: not a regular file: $mem" >&2
    err=1
    continue
  fi
  if [ ! -r "$mem" ]; then
    echo "memory-size: cannot read memory file: $mem" >&2
    err=1
    continue
  fi
  size=$(wc -c < "$mem" 2>/dev/null | tr -d '[:space:]')
  case "$size" in
    ''|*[!0-9]*)
      echo "memory-size: cannot read memory file: $mem" >&2
      err=1
      continue;;
  esac
  checked=$((checked + 1))
  if [ "$size" -gt "$LIMIT" ]; then
    over=$((over + 1))
    echo "Factory Lead memory is over the 20 KB limit: $size bytes in $mem; move existing history to files under memory/ and remove lines with orca bot memory forget"
  else
    echo "Factory Lead memory is $size bytes, within the 20 KB limit: $mem"
  fi
done

if [ "$checked" -eq 0 ] && [ "$err" -eq 0 ]; then
  echo "no Factory Lead memory file to check"
fi
if [ "$err" -eq 1 ]; then
  exit 2
fi
if [ "$over" -gt 0 ]; then
  exit 1
fi
exit 0
