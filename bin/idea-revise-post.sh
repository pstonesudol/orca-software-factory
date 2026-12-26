#!/bin/bash
# idea-revise-post.sh KEY ROUND SPEC_FILE SPLIT_FILE CHANGES_FILE [PLAN_FILE]
# Post one revised spec comment for an idea (marker factory-idea-revision:v1, heading Revised spec (round N), what changed,
# full spec, checklist and a valid plan in the same shape as idea-post.sh when the plan passes idea-plan-check.sh).
# Posts once through the issue_comment_present guard; when a different revision comment already exists for this round it
# posts nothing and still finishes the label and claim steps. Records a pending label removal before removing only
# needs-revision, never touches spec-ready or approval labels, never edits or deletes an earlier comment, creates nothing,
# and releases the idea claim when one exists. Reads the posted comment back and adds needs-human with a plain comment when
# it is truncated or does not match. When an owner comment arrived after the one last read by bin/idea-revise.sh, it keeps
# needs-revision on for another round and says so in the comment.
. "$(dirname "$0")/lib.sh"
set -o pipefail
K=$1; ROUND=$2; SPEC=$3; SPLIT=$4; CHANGES=$5; PLANC=${6:-}
[[ "$K" =~ ^[A-Za-z0-9]+-[0-9]+$ ]] || exit 2
MAXR=$(policy '.ideas.maxRevisions // 3')
case "$MAXR" in ''|*[!0-9]*|0) MAXR=3;; esac
[[ "$ROUND" =~ ^[0-9]+$ ]] && [ "$ROUND" -ge 1 ] && [ "$ROUND" -le "$MAXR" ] || { echo "$K: revision round must be a whole number from 1 to $MAXR" >&2; exit 1; }
[ -s "$SPEC" ] || { echo "$K: spec file must exist and not be empty" >&2; exit 1; }
CHECKLIST_ANY=$(grep -E '^- \[ \]' "$SPLIT" 2>/dev/null || true)
[ -n "$CHECKLIST_ANY" ] || { echo "$K: split has no valid checklist lines (- [ ] Title (size: S) :: what is done)" >&2; exit 1; }
BAD_LINE=""
while IFS= read -r line; do
  [ -n "$line" ] || continue
  if ! printf '%s\n' "$line" | grep -qE '^- \[ \] .+ \(size: (XS|S|M|L)\)'; then BAD_LINE=$line; break; fi
done <<< "$CHECKLIST_ANY"
[ -z "$BAD_LINE" ] || { echo "$K: split has an invalid checklist line: $BAD_LINE (- [ ] Title (size: S) :: what is done)" >&2; exit 1; }
grep -q '^- ' "$CHANGES" 2>/dev/null || { echo "$K: changes file has no - bullet" >&2; exit 1; }
NR=$(policy '.ideas.labels.needsRevision // "needs-revision"')
PLAN="$TMP/$K-project.json"; [ -z "$PLANC" ] || PLAN=$PLANC
PLAN_OK=0
if [ -s "$PLAN" ] && "$SF/bin/idea-plan-check.sh" "$PLAN" >/dev/null 2>&1; then PLAN_OK=1; fi
SEEN_FILE="$TMP/$K-revision-seen.txt"; SEEN=""
[ -f "$SEEN_FILE" ] && SEEN=$(head -n 1 "$SEEN_FILE" 2>/dev/null || true)
NEWER=0
if [ -n "$SEEN" ]; then
  J=$(retry orca linear issue "$K" --comments --json) || { echo "$K: cannot read complete idea comments; stopping" >&2; exit 1; }
  idea_comments_complete "$J" || { echo "$K: cannot read complete idea comments; stopping" >&2; exit 1; }
  AFTER=$(idea_owner_comment_after "$J" "$SEEN")
  [ -n "$AFTER" ] || { echo "$K: cannot read complete idea comments; stopping" >&2; exit 1; }
  [ "$AFTER" != true ] || NEWER=1
fi
clean() { sed -e 's/\xe2\x80\x94/-/g' -e 's/\xe2\x80\x93/-/g' "$@"; }
RAW="$TMP/$K-revision-raw.md"; BODY="$TMP/$K-idea-revision-comment.md"
MARKER="<!-- factory-idea-revision:v1 round=$ROUND plan=$([ "$PLAN_OK" = 1 ] && echo ok || echo none)"
[ -z "$SEEN" ] || MARKER="$MARKER seen=$SEEN"
MARKER="$MARKER -->"
{
  echo "$MARKER"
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
  if [ "$NEWER" = 1 ]; then
    echo
    echo "A new owner comment arrived while this revision was prepared. It was not read in this round, so needs-revision stays on for another round."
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
check_round_comment() {
  local J status TRUNC
  J=$(retry orca linear issue "$K" --comments --json) || { echo "$K: cannot read complete idea comments; stopping" >&2; exit 1; }
  idea_comments_complete "$J" || { echo "$K: cannot read complete idea comments; stopping" >&2; exit 1; }
  TRUNC=$(printf '%s' "$J" | jq -r --argjson r "$ROUND" '
    [.result.comments[] | select(((.body // "") | startswith("<!-- factory-idea-revision:v1 round=\($r) ")))
     | select((.bodyTruncated // false) == true)] | length') || { echo "$K: cannot read complete idea comments; stopping" >&2; exit 1; }
  [ "$TRUNC" = 0 ] || { echo "$K: cannot read complete idea comments (revision comment is truncated); stopping" >&2; exit 1; }
  status=$(printf '%s' "$J" | jq -r --argjson r "$ROUND" --arg body "$(cat "$BODY")" '
    ($body | gsub("[\u2013\u2014]";"-")) as $sent
    | [.result.comments[] | select(((.body // "") | startswith("<!-- factory-idea-revision:v1 round=\($r) ")))]
    | if length == 0 then "none"
      elif any(.[]; ((.body | gsub("[\u2013\u2014]";"-")) == $sent) or ((.body | gsub("[\u2013\u2014]";"-")) == ($sent + "\n"))) then "same"
      else "different" end') || status=""
  case "$status" in
    none|same|different) printf '%s\n' "$status";;
    *) echo "$K: cannot read complete idea comments; stopping" >&2; exit 1;;
  esac
}
readback_ok() {
  local J found
  J=$(retry orca linear issue "$K" --comments --json) || return 1
  idea_comments_complete "$J" || return 1
  found=$(printf '%s' "$J" | jq -r --argjson r "$ROUND" --arg body "$(cat "$BODY")" '
    ($body | gsub("[\u2013\u2014]";"-")) as $sent
    | [.result.comments[] | select(((.body // "") | startswith("<!-- factory-idea-revision:v1 round=\($r) ")))] as $cs
    | (($cs | length) == 1)
      and (($cs[0].bodyTruncated // false) == false)
      and ((($cs[0].body // "") | gsub("[\u2013\u2014]";"-")) == $sent
           or (($cs[0].body // "") | gsub("[\u2013\u2014]";"-")) == ($sent + "\n"))' 2>/dev/null) || return 1
  [ "$found" = true ]
}
readback_failed() {
  echo "$K: revision round $ROUND posted comment could not be read back completely; adding needs-human" >&2
  if ! retry orca linear label add "$K" --label needs-human >/dev/null; then
    log "$K" idea-post "revision round $ROUND readback failed and needs-human label failed"
    echo "$K: could not add needs-human label" >&2
    exit 1
  fi
  local msg="The revised spec comment posted for $K round $ROUND could not be read back completely or was cut off. Please review the ticket and take over the spec. Authored by AI"
  if ! retry orca linear comment add "$K" --body "$msg" >/dev/null; then
    log "$K" idea-post "revision round $ROUND readback warning comment failed"
    echo "$K: could not add readback warning comment" >&2
    exit 1
  fi
  if [ -f "$(claim_dir "$K")/state.json" ]; then
    "$SF/bin/claimctl.sh" release "$K" "done" || { echo "$K: cannot release claim" >&2; exit 1; }
  fi
  rm -f "$PENDING" "$BODY" "$SEEN_FILE"
  log "$K" idea-post "revision round $ROUND readback failed; needs-human added; claim released"
  exit 1
}
PENDING="$SF/state/ideas/$K.revision-pending.json"
write_pending() {
  mkdir -p "$SF/state/ideas" || return 1
  jq -n --arg k "$K" --argjson r "$ROUND" --arg t "$(date -u +%FT%TZ)" \
    '{issue:$k,round:$r,postedAt:$t}' > "$PENDING.tmp.$$" && mv "$PENDING.tmp.$$" "$PENDING"
}
STATUS=$(check_round_comment) || exit 1
case "$STATUS" in
  none) post "$BODY" || exit 1;;
  different)
    echo "$K: revision round $ROUND already exists with a different body; not posting" >&2
    log "$K" idea-post "revision round $ROUND already exists with a different body; not posting";;
esac
if [ "$STATUS" != different ]; then
  readback_ok || readback_failed
fi
if [ "$NEWER" = 1 ]; then
  rm -f "$PENDING"
  if [ -f "$(claim_dir "$K")/state.json" ]; then
    "$SF/bin/claimctl.sh" release "$K" "done" || exit 1
  fi
  rm -f "$BODY" "$SEEN_FILE"
  log "$K" idea-post "revision round $ROUND posted; newer owner comment found; label $NR kept; claim released"
  echo "revised $K round $ROUND (newer owner comment; label $NR kept)"
  exit 0
fi
write_pending || { echo "$K: cannot record pending revision label removal" >&2; exit 1; }
LR_OK=0
retry orca linear label remove "$K" --label "$NR" >/dev/null && LR_OK=1
if [ "$LR_OK" = 1 ]; then rm -f "$PENDING"; fi
if [ -f "$(claim_dir "$K")/state.json" ]; then
  "$SF/bin/claimctl.sh" release "$K" "done" || exit 1
fi
if [ "$LR_OK" != 1 ]; then
  echo "$K: failed to remove $NR; the next sweep will finish removing it" >&2
  exit 1
fi
rm -f "$BODY" "$SEEN_FILE"
log "$K" idea-post "revision round $ROUND posted; label $NR removed; claim released"
echo "revised $K round $ROUND"
