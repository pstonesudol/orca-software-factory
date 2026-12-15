#!/bin/bash
# pr.sh ISSUE "conventional title (KEY)" bodyfile   push branch factory/KEY and open the PR
. "$(dirname "$0")/lib.sh"
K=$1; T=$2; B=$3
W=$(worktree_of "$K"); [ -n "$W" ] || { echo "no worktree" >&2; exit 1; }
STATE=$("$SF/bin/claimctl.sh" show "$K") || { echo "cannot read claim $K" >&2; exit 1; }
SKIPPED=$(printf '%s' "$STATE" | jq -r '(.skipped // []) | join(", ")') || { echo "cannot parse claim $K" >&2; exit 1; }
if [ -n "$SKIPPED" ]; then
  NF=$(mktemp "${TMPDIR:-/tmp}/pr-body.XXXXXX")
  trap '[ -n "${NF:-}" ] && rm -f "$NF"' EXIT
  awk -v line="Skipped stages: $SKIPPED (the policy asked for it)." '
    { lines[NR]=$0 }
    $0 ~ /Authored by AI/ { last=NR }
    END {
      if (last == 0) last = NR + 1
      for (i=1; i<=NR; i++) {
        if (i == last) print line
        print lines[i]
      }
      if (last == NR + 1) print line
    }' "$B" > "$NF"
  B="$NF"
fi
git -C "$W" push -u origin "factory/$K" 2>&1 | tail -1
URL=$(gh pr create -R "$REPO_GH" --base "$BASE_BRANCH" --head "factory/$K" --title "$T" --body-file "$B" 2>&1 | tail -1)
echo "$URL"
"$SF/bin/claimctl.sh" set-stage "$K" ci-wait
log "$K" pr "PR opened $URL"
