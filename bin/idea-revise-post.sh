#!/bin/bash
# idea-revise-post.sh KEY ROUND SPEC_FILE SPLIT_FILE CHANGES_FILE [PLAN_FILE]
# Post one revised spec comment for an idea (marker factory-idea-revision:v1, heading Revised spec (round N), what changed,
# full spec, checklist and a valid plan in the same shape as idea-post.sh when the plan passes idea-plan-check.sh).
# Posts once through the issue_comment_present guard; when a different revision comment already exists for this round it
# posts nothing and still finishes the label and claim steps. Rereads the ticket just before posting and again after
# posting; stops without writes when spec-ready or needs-revision is off or needs-human or agent-ready is on, and turns
# an approve-split or approve-project label into needs-human with a choose-one comment and keeps needs-revision.
# Records a pending label removal before removing only needs-revision, never touches spec-ready or approval labels, never
# edits or deletes an earlier comment, creates nothing, and releases the idea claim when one exists. Reads the posted
# comment back and adds needs-human with a plain comment when it is truncated or does not match. When an owner comment
# arrived after the one last read by bin/idea-revise.sh, it keeps needs-revision on and says so in the comment.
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
  if ! idea_checklist_line_valid "$line"; then BAD_LINE=$line; break; fi
done <<< "$CHECKLIST_ANY"
[ -z "$BAD_LINE" ] || { echo "$K: split has an invalid checklist line: $BAD_LINE (- [ ] Title (size: S) :: what is done)" >&2; exit 1; }
grep -q '^- ' "$CHANGES" 2>/dev/null || { echo "$K: changes file has no - bullet" >&2; exit 1; }
NR=$(policy '.ideas.labels.needsRevision // "needs-revision"')
SR=$(policy '.ideas.labels.specReady // "spec-ready"')
AS=$(policy '.ideas.labels.approveSplit // "approve-split"')
AP=$(policy '.ideas.labels.approveProject // "approve-project"')
PENDING="$SF/state/ideas/$K.revision-pending.json"
PLAN="$TMP/$K-project.json"; [ -z "$PLANC" ] || PLAN=$PLANC
PLAN_OK=0
if [ -s "$PLAN" ] && "$SF/bin/idea-plan-check.sh" "$PLAN" >/dev/null 2>&1; then PLAN_OK=1; fi
SEEN_FILE="$TMP/$K-revision-seen.txt"; SEEN=""
[ -f "$SEEN_FILE" ] && SEEN=$(head -n 1 "$SEEN_FILE" 2>/dev/null || true)
refresh_ticket() {
  FRESH_J=$(retry orca linear issue "$K" --comments --json) || return 1
  idea_comments_complete "$FRESH_J" || return 1
  return 0
}
label_bits_from() { # JSON
  printf '%s' "$1" | jq -r --arg sr "$SR" --arg nr "$NR" --arg as "$AS" --arg ap "$AP" '
    (if (.result.issue.labels | type) == "array" then .result.issue.labels
     elif ((.result.issue.labels.nodes? // null) | type) == "array" then .result.issue.labels.nodes
     else [] end)
    | map(if type == "object" then (.name // "") else . end)
    | [ (index($sr) != null), (index($nr) != null), (index("needs-human") != null),
        (index("agent-ready") != null), (index($as) != null), (index($ap) != null) ]
    | map(if . then "1" else "0" end) | join("")' 2>/dev/null
}
release_claim_done() {
  if [ -f "$(claim_dir "$K")/state.json" ]; then
    "$SF/bin/claimctl.sh" release "$K" "done" || { echo "$K: cannot release claim" >&2; return 1; }
  fi
  return 0
}
NEWER=0
if [ -n "$SEEN" ]; then
  refresh_ticket || { echo "$K: cannot read complete idea comments; stopping" >&2; exit 1; }
  AFTER=$(idea_owner_comment_after "$FRESH_J" "$SEEN")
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
    if [ "$ROUND" -ge "$MAXR" ]; then
      echo "A new owner comment arrived while this revision was prepared. It was not read in this round, and no further automatic revision runs, so the owner can approve this version or take over the spec."
    else
      echo "A new owner comment arrived while this revision was prepared. It was not read in this round, so needs-revision stays on for another round."
    fi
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
    none|same|different) STATUS=$status; CHECK_J=$J;;
    *) echo "$K: cannot read complete idea comments; stopping" >&2; exit 1;;
  esac
}
readback_ok_from() { # JSON
  local found
  found=$(printf '%s' "$1" | jq -r --argjson r "$ROUND" --arg body "$(cat "$BODY")" '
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
  rm -f "$PENDING" "$BODY" "$SEEN_FILE"
  release_claim_done || exit 1
  log "$K" idea-post "revision round $ROUND readback failed; needs-human added; claim released"
  exit 1
}
stop_silently() { # REASON LOG_SUFFIX
  rm -f "$PENDING" "$BODY" "$SEEN_FILE"
  release_claim_done || exit 1
  log "$K" idea-post "revision round $ROUND stopped without posting: $1"
  echo "$K: stopped revision without posting: $1"
  exit 0
}
conflict_stop() { # AS_ON AP_ON STAGE
  local as_on=$1 ap_on=$2 stage=$3 msg
  rm -f "$PENDING"
  if ! retry orca linear label add "$K" --label needs-human >/dev/null; then
    log "$K" idea-post "revision round $ROUND approval conflict ($stage) needs-human label failed"
    echo "$K: could not add needs-human label" >&2
    exit 1
  fi
  if [ "$as_on" = 1 ] && [ "$ap_on" = 1 ]; then
    msg="This ticket has $NR with both $AS and $AP. Choose only one of $AS and $AP, then remove needs-human. Authored by AI"
  elif [ "$as_on" = 1 ]; then
    msg="This ticket has both $NR and $AS. Choose one: remove $NR to keep the approval, or remove $AS to ask for a revision, then remove needs-human. Authored by AI"
  else
    msg="This ticket has both $NR and $AP. Choose one: remove $NR to keep the approval, or remove $AP to ask for a revision, then remove needs-human. Authored by AI"
  fi
  if ! retry orca linear comment add "$K" --body "$msg" >/dev/null; then
    log "$K" idea-post "revision round $ROUND approval conflict ($stage) comment failed"
    echo "$K: could not add conflict comment" >&2
    exit 1
  fi
  rm -f "$BODY" "$SEEN_FILE"
  release_claim_done || exit 1
  log "$K" idea-post "revision round $ROUND approval conflict ($stage); needs-human added; label $NR kept; claim released"
  echo "$K: approval conflict; needs-human added"
  exit 0
}
check_labels_or_stop() { # BITS STAGE
  local bits=$1 stage=$2 as_on=0 ap_on=0
  [ "${#bits}" = 6 ] || { echo "$K: cannot read ticket labels" >&2; exit 1; }
  if [ "${bits:0:1}" != 1 ] || [ "${bits:1:1}" != 1 ] || [ "${bits:2:1}" = 1 ] || [ "${bits:3:1}" = 1 ]; then
    stop_silently "$stage blocking labels"
  fi
  [ "${bits:4:1}" = 1 ] && as_on=1
  [ "${bits:5:1}" = 1 ] && ap_on=1
  if [ "$as_on" = 1 ] || [ "$ap_on" = 1 ]; then conflict_stop "$as_on" "$ap_on" "$stage"; fi
}
write_pending() {
  mkdir -p "$SF/state/ideas" || return 1
  jq -n --arg k "$K" --argjson r "$ROUND" --arg t "$(date -u +%FT%TZ)" \
    '{issue:$k,round:$r,postedAt:$t}' > "$PENDING.tmp.$$" && mv "$PENDING.tmp.$$" "$PENDING"
}
check_round_comment || exit 1
check_labels_or_stop "$(label_bits_from "$CHECK_J")" before-post
case "$STATUS" in
  none) post "$BODY" || exit 1;;
  different)
    echo "$K: revision round $ROUND already exists with a different body; not posting" >&2
    log "$K" idea-post "revision round $ROUND already exists with a different body; not posting";;
esac
refresh_ticket || readback_failed
JPOST=$FRESH_J
if [ "$STATUS" != different ]; then
  readback_ok_from "$JPOST" || readback_failed
fi
if [ -n "$SEEN" ]; then
  AFTER2=$(idea_owner_comment_after "$JPOST" "$SEEN")
  [ -n "$AFTER2" ] || { echo "$K: cannot read complete idea comments; stopping" >&2; exit 1; }
  [ "$AFTER2" != true ] || NEWER=1
fi
POST_BITS=$(label_bits_from "$JPOST")
check_labels_or_stop "$POST_BITS" after-post
if [ "$NEWER" = 1 ]; then
  rm -f "$PENDING"
  release_claim_done || exit 1
  rm -f "$BODY" "$SEEN_FILE"
  log "$K" idea-post "revision round $ROUND posted; newer owner comment found; label $NR kept; claim released"
  echo "revised $K round $ROUND (newer owner comment; label $NR kept)"
  exit 0
fi
write_pending || { echo "$K: cannot record pending revision label removal" >&2; exit 1; }
LR_OK=0
retry orca linear label remove "$K" --label "$NR" >/dev/null && LR_OK=1
if [ "$LR_OK" = 1 ]; then rm -f "$PENDING"; fi
release_claim_done || exit 1
if [ "$LR_OK" != 1 ]; then
  echo "$K: failed to remove $NR; the next sweep will finish removing it" >&2
  exit 1
fi
rm -f "$BODY" "$SEEN_FILE"
log "$K" idea-post "revision round $ROUND posted; label $NR removed; claim released"
echo "revised $K round $ROUND"
