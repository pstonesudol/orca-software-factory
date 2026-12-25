#!/bin/bash
# idea-revise-post.sh KEY ROUND SPEC_FILE SPLIT_FILE CHANGES_FILE [PLAN_FILE]
# Post one revised spec comment for an idea (marker factory-idea-revision:v1, heading Revised spec (round N), what changed,
# full spec, checklist and a valid plan in the same shape as idea-post.sh when the plan passes idea-plan-check.sh).
# Posts once through the issue_comment_present guard, removes only needs-revision, never touches spec-ready or approval labels,
# never edits or deletes an earlier comment, creates nothing, and releases the idea claim when one exists.
. "$(dirname "$0")/lib.sh"
set -o pipefail
K=$1; ROUND=$2; SPEC=$3; SPLIT=$4; CHANGES=$5; PLANC=${6:-}
[[ "$K" =~ ^[A-Za-z0-9]+-[0-9]+$ ]] || exit 2
MAXR=$(policy '.ideas.maxRevisions // 3')
case "$MAXR" in ''|*[!0-9]*|0) MAXR=3;; esac
[[ "$ROUND" =~ ^[0-9]+$ ]] && [ "$ROUND" -ge 1 ] && [ "$ROUND" -le "$MAXR" ] || { echo "$K: revision round must be a whole number from 1 to $MAXR" >&2; exit 1; }
[ -s "$SPEC" ] || { echo "$K: spec file must exist and not be empty" >&2; exit 1; }
grep -qE '^- \[ \] .+ \(size: (XS|S|M|L)\)' "$SPLIT" 2>/dev/null || { echo "$K: split has no valid checklist lines (- [ ] Title (size: S) :: what is done)" >&2; exit 1; }
grep -q '^- ' "$CHANGES" 2>/dev/null || { echo "$K: changes file has no - bullet" >&2; exit 1; }
NR=$(policy '.ideas.labels.needsRevision // "needs-revision"')
PLAN="$TMP/$K-project.json"; [ -z "$PLANC" ] || PLAN=$PLANC
PLAN_OK=0
if [ -s "$PLAN" ] && "$SF/bin/idea-plan-check.sh" "$PLAN" >/dev/null 2>&1; then PLAN_OK=1; fi
clean() { sed -e 's/\xe2\x80\x94/-/g' -e 's/\xe2\x80\x93/-/g' "$@"; }
RAW="$TMP/$K-revision-raw.md"; BODY="$TMP/$K-idea-revision-comment.md"
{
  echo "<!-- factory-idea-revision:v1 round=$ROUND plan=$([ "$PLAN_OK" = 1 ] && echo ok || echo none) -->"
  echo "## Revised spec (round $ROUND)"
  echo
  echo "### What changed"
  grep '^- ' "$CHANGES"
  echo
  clean "$SPEC"
  echo
  echo "### Proposed split"
  grep -E '^- \[ \] ' "$SPLIT" | clean
  if [ "$PLAN_OK" = 1 ]; then
    echo
    jq -r '"## \(.project.name)\n\(.project.summary)", (.milestones[] as $m |
      "### \($m.name)\n\($m.goal)\n\nExit: \($m.exitCriteria)",
      (.tickets[] | select(.milestone==$m.name) |
        "**\(.ref): \(.title)** (\(.size)\(if .opsOnly then ", ops only" else "" end))\n\n\(.summary)\n\nScope: \(.scope)\n\nOut of scope: \(.outOfScope)\n\nFiles: \(.likelyFiles|join(", "))\n\nBlocked by: \(.blockedBy|join(", "))\n",
        (.acceptanceCriteria[] | "- "+.)))' "$PLAN"
    echo '```json'
    jq -c . "$PLAN"
    echo '```'
  fi
  echo
  echo "Authored by AI"
} > "$RAW" || exit 1
clean "$RAW" > "$BODY" || exit 1
rm -f "$RAW"
post_once() {
  local found body
  body=$(cat "$1") || exit 1
  found=$(issue_comment_present "$K" "$body") || { echo "$K: cannot read complete idea comments; stopping" >&2; exit 1; }
  [ "$found" != true ] || return 0
  if [ "$use_body" = false ]; then
    use_body=true
    orca linear comment add "$K" --body-file "$1" >/dev/null
  else
    orca linear comment add "$K" --body "$body" >/dev/null
  fi
}
post() {
  local use_body=false
  retry post_once "$1" || { echo "$K: failed to post ${1##*/}" >&2; exit 1; }
}
post "$BODY" || exit 1
retry orca linear label remove "$K" --label "$NR" >/dev/null || exit 1
if [ -f "$(claim_dir "$K")/state.json" ]; then
  "$SF/bin/claimctl.sh" release "$K" "done" || exit 1
fi
rm -f "$BODY"
log "$K" idea-post "revision round $ROUND posted; label $NR removed; claim released"
echo "revised $K round $ROUND"
