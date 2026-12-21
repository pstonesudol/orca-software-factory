#!/bin/bash
# skip.sh [KEY]   print the effective skip list for the current project, one stage per line.
# With KEY, also record the list on that claim (bin/claimctl.sh skip KEY).
. "$(dirname "$0")/lib.sh"
if [ -n "${1:-}" ]; then
  resolve_skip_list "$1"
  F="$(claim_dir "$1")/state.json"
  if [ -f "$F" ]; then merge_recorded_skip_list "$F" || exit 1; fi
  printf '%s' "$SF_SKIP_LIST"
  # Hand the resolved list and reasons to claimctl so one command reads Linear once and logs once.
  SF_SKIP_READY=1 SF_SKIP_KEY="$1" SF_SKIP_LIST="$SF_SKIP_LIST" SF_SKIP_REASONS="$SF_SKIP_REASONS" "$(dirname "$0")/claimctl.sh" skip "$1"
else
  skip_list
fi
