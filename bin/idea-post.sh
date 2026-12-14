#!/bin/bash
# idea-post.sh KEY SPEC_FILE SPLIT_FILE   post spec, checklist and tmp/KEY-project.json, swap idea for spec-ready, release the claim.
# SPEC_FILE: markdown for a non-engineer (problem, options and recommendation, risks, acceptance criteria). SPLIT_FILE: checklist lines
# "- [ ] Title (size: S) :: what is done". Nothing is created from the split until the owner adds approve-split.
. "$(dirname "$0")/lib.sh"
set -o pipefail
K=$1; SPEC=$2; SPLIT=$3
[[ "$K" =~ ^[A-Za-z0-9]+-[0-9]+$ ]] || exit 2
IDEA=$(policy '.ideas.labels.idea // "idea"'); SR=$(policy '.ideas.labels.specReady // "spec-ready"'); AS=$(policy '.ideas.labels.approveSplit // "approve-split"')
AP=$(policy '.ideas.labels.approveProject // "approve-project"')
PLAN="$TMP/$K-project.json"; PC="$TMP/$K-idea-project-comment.md"
post_once() {
  local issue found
  # Reconcile before every write, including retries after a lost response.
  if ! issue=$(retry orca linear issue "$K" --comments --json) ||
     ! found=$(jq -r --rawfile body "$1" '
       .result | select((.comments|type=="array" and all(.[]; .body|type=="string")) and
         ((.meta.partial or (.meta.includeErrors // [] | length>0) or
           .meta.sections.comments.hasMore or .meta.sections.comments.capReached)|not))
       | any(.comments[]; .body==$body or .body==($body|rtrimstr("\n")))' <<< "$issue"); then
    found=""
  fi
  case "$found" in
    true) return 0;;
    false) ;;
    *) echo "$K: cannot read complete idea comments; stopping" >&2; exit 1;;
  esac
  if [ "$use_body" = false ]; then
    use_body=true
    orca linear comment add "$K" --body-file "$1" >/dev/null
  else
    orca linear comment add "$K" --body "$(cat "$1")" >/dev/null
  fi
}
post() {
  local use_body=false
  retry post_once "$1" || { echo "$K: failed to post ${1##*/}" >&2; exit 1; }
}
project_comment() {
  echo '<!-- factory-idea-project:v1 -->'
  echo "Choose one: **$AS** for the checklist in this project or **$AP** for a new project with milestones and automatic intake registration. To release each ticket, remove plan-approval-required and add agent-ready."
  jq -r '"## \(.project.name)\n\(.project.summary)", (.milestones[] as $m |
    "### \($m.name)\n\($m.goal)\n\nExit: \($m.exitCriteria)",
    (.tickets[] | select(.milestone==$m.name) |
      "**\(.ref): \(.title)** (\(.size)\(if .opsOnly then ", ops only" else "" end))\n\n\(.summary)\n\nScope: \(.scope)\n\nOut of scope: \(.outOfScope)\n\nFiles: \(.likelyFiles|join(", "))\n\nBlocked by: \(.blockedBy|join(", "))\n",
      (.acceptanceCriteria[] | "- "+.)))' "$PLAN"
  echo '```json'
  jq -c . "$PLAN"
  echo '```'
  echo 'Authored by AI'
}
[ -s "$SPEC" ] && [ -s "$SPLIT" ] || { echo "spec and split files must exist" >&2; exit 1; }
grep -qE '^- \[ \] .+ \(size: (XS|S|M|L)\)' "$SPLIT" || { echo "split has no valid checklist lines (- [ ] Title (size: S) :: what is done)" >&2; exit 1; }
clean() { sed -e 's/\xe2\x80\x94/-/g' -e 's/\xe2\x80\x93/-/g' "$@"; }
SB="$TMP/$K-idea-spec-comment.md"; PB="$TMP/$K-idea-split-comment.md"
{ echo "<!-- factory-idea-spec:v1 -->"; echo "## Spec for this idea"; echo; clean "$SPEC"; echo; echo "Authored by AI"; } > "$SB"
post "$SB" || exit 1
choice="Choose **$AS** for these child tickets"
if [ -s "$PLAN" ] && "$SF/bin/idea-plan-check.sh" "$PLAN"; then
  # Compare and send the same normalized Markdown and embedded JSON as the shim.
  project_comment | clean > "$PC" || exit 1
  post "$PC"
  choice="$choice or **$AP** for the project plan"
  log "$K" idea-post "project plan posted"
else
  log "$K" idea-post "project plan skipped: missing or invalid"
fi
{ echo "<!-- factory-idea-split:v1 -->"; echo "## Proposed split"; echo; echo "$choice. Nothing is created yet. To release each ticket, remove plan-approval-required and add agent-ready."; echo; grep -E '^- \[ \] ' "$SPLIT" | clean; echo; echo "Authored by AI"; } > "$PB"
post "$PB" || exit 1
retry orca linear label add "$K" --label "$SR" >/dev/null || exit 1
retry orca linear label remove "$K" --label "$IDEA" >/dev/null || exit 1
if [ -f "$(claim_dir "$K")/state.json" ]; then
  "$SF/bin/claimctl.sh" release "$K" "done" || exit 1
fi
if [ -f "$PLAN" ]; then mv "$PLAN" "$TMP/$K-project.previous.json" || exit 1; fi
log "$K" idea-post "spec and split posted; label $IDEA swapped for $SR; claim released"
echo "posted $K"
