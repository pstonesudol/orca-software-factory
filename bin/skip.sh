#!/bin/bash
# skip.sh [KEY]   print the effective skip list for the current project, one stage per line.
# With KEY, also record the list on that claim (bin/claimctl.sh skip KEY).
. "$(dirname "$0")/lib.sh"
skip_list
[ -z "${1:-}" ] || SF_SKIP_READY=1 SF_SKIP_LIST="$SF_SKIP_LIST" "$(dirname "$0")/claimctl.sh" skip "$1"
