#!/bin/bash
# run.sh ISSUE STAGE MODEL [extra-file]   start one stage worker in the issue's existing worktree and record dispatch and stage start time
. "$(dirname "$0")/lib.sh"
K=$1; S=$2; M=$3; X=$4
"$SF/bin/claimctl.sh" lock "$K"; rc=$?
if [ $rc -ne 0 ]; then
  [ $rc -eq 1 ] || exit $rc
  echo "claim busy: $K"; log "$K" "$S" "claim busy"; exit 0
fi
trap '"$SF/bin/claimctl.sh" unlock "$K"' EXIT
W=$(worktree_of "$K"); [ -n "$W" ] || { echo "no worktree for $K" >&2; exit 1; }
F=$("$SF/bin/stage.sh" "$K" "$S" "$X") || exit 1
OUT=$(orca orchestration worker-start --worktree "path:$W" --agent opencode --model "$M" --spec-file "$F" --for exit --timeout-ms 1800000 --json 2>&1)
D=$(echo "$OUT" | jq -r '.result.dispatchId // empty' 2>/dev/null)
if [ -z "$D" ]; then echo "$OUT" | jq -r '.error.message // .' 2>/dev/null | head -3; log "$K" "$S" "worker start FAILED"; exit 1; fi
"$SF/bin/claimctl.sh" set-stage "$K" "$S" "$D"
log "$K" "$S" "worker started $M dispatch $D"
echo "{\"k\":\"$K\",\"s\":\"$S\",\"d\":\"$D\"}"
