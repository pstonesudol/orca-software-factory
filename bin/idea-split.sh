#!/bin/bash
# idea-split.sh KEY   the owner added approve-split on a spec-ready idea: create the children from the proposed split checklist.
# When the idea has a revised spec, the checklist comes only from the newest revision comment's "### Proposed split" section.
# Children: team and project of the idea, state ideas.childState (Todo), label plan-approval-required, assigned to the owner, sub-issue of the idea.
# Never adds agent-ready. Idempotent: state/ideas/KEY.split.json records created children; reruns only create the missing ones.
# Refuses needs-revision, an incomplete comment read, a truncated newest revision comment, a revision checklist with any
# invalid line, or existing children created from an older checklist, before writing split.json or creating anything.
. "$(dirname "$0")/lib.sh"
K=$1
AP=$(policy '.ideas.labels.approveProject // "approve-project"')
[ ! -f "$SF/state/ideas/$K.project.json" ] || { echo "project already prepared"; exit 1; }
AS=$(policy '.ideas.labels.approveSplit // "approve-split"'); SR=$(policy '.ideas.labels.specReady // "spec-ready"'); PL=$(policy '.ideas.labels.childPlanLabel // "plan-approval-required"')
NR=$(policy '.ideas.labels.needsRevision // "needs-revision"')
CS=$(policy '.ideas.childState // "Todo"'); PROJ="$FACTORY_PROJECT"
SF_FILE="$SF/state/ideas/$K.split.json"
J=$(retry orca linear issue "$K" --comments --json) || exit 1
idea_comments_complete "$J" || { echo "$K: cannot read complete idea comments" >&2; exit 1; }
LABELS=$(echo "$J" | jq -r '[.result.issue.labels[].name]|join(",")')
case ",$LABELS," in *",$NR,"*) echo "$K has $NR with an approval label; resolve the conflict before splitting" >&2; exit 1;; esac
case ",$LABELS," in *",$AP,"*|*",needs-human,"*) echo "resolve approval before splitting"; exit 1;; esac
case ",$LABELS," in *",$AS,"*) ;; *) echo "$K has no $AS label"; exit 1;; esac
case ",$LABELS," in *",$SR,"*) ;; *) echo "$K is not $SR"; exit 1;; esac
case ",$LABELS," in *",agent-ready,"*) echo "$K has agent-ready, refusing"; exit 1;; esac
REV_ROUND=0
REV_META=$(idea_newest_revision "$J") || REV_META=""
if [ -n "$REV_META" ]; then
  IFS=$'\t' read -r REV_IDX REV_ROUND REV_PLAN REV_TRUNC <<< "$REV_META"
  : "$REV_PLAN"
  [ "$REV_TRUNC" != true ] || { echo "$K: cannot read complete idea comments (newest revision comment is truncated)" >&2; exit 1; }
  SECTION=$(echo "$J" | jq -r --argjson i "$REV_IDX" '
    .result.comments[$i].body
    | split("### Proposed split")
    | if length > 1 then .[-1] | split("\n## ")[0] else "" end')
  CHECKLIST=$(printf '%s\n' "$SECTION" | grep -E '^- \[ \]' || true)
  [ -n "$CHECKLIST" ] || { echo "$K: newest revision comment (round $REV_ROUND) has no valid checklist line in its ### Proposed split section" >&2; exit 1; }
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    if ! idea_checklist_line_valid "$line"; then
      echo "$K: newest revision comment (round $REV_ROUND) has an invalid checklist line in its ### Proposed split section (no valid checklist line): $line" >&2
      exit 1
    fi
  done <<< "$CHECKLIST"
  mkdir -p "$SF/state/ideas"; [ -f "$SF_FILE" ] || echo '{"children":[],"complete":false}' > "$SF_FILE"
  HAVE=$(jq '.children|length' "$SF_FILE")
  if [ "$HAVE" -gt 0 ]; then
    SAME=$(jq -r --argjson r "$REV_ROUND" --arg cl "$CHECKLIST" '((.revisionRound // null) == $r) and ((.checklist // null) == $cl)' "$SF_FILE")
    if [ "$SAME" != true ]; then
      echo "$K: child tickets were already created from an older checklist; refusing to mix them with revision round $REV_ROUND" >&2
      exit 1
    fi
  fi
  jq --argjson r "$REV_ROUND" --arg cl "$CHECKLIST" '.revisionRound=$r | .checklist=$cl' "$SF_FILE" > "$SF_FILE.tmp" && mv "$SF_FILE.tmp" "$SF_FILE"
else
  mkdir -p "$SF/state/ideas"; [ -f "$SF_FILE" ] || echo '{"children":[],"complete":false}' > "$SF_FILE"
  SPLIT_IDX=$(echo "$J" | jq -r '[.result.comments | to_entries[] | select((.value.body // "") | contains("<!-- factory-idea-split:v1 -->")) | .key] | last // empty')
  [ -n "$SPLIT_IDX" ] || { echo "no proposed split comment on $K"; exit 1; }
  TRUNC=$(echo "$J" | jq -r --argjson i "$SPLIT_IDX" '.result.comments[$i].bodyTruncated // false')
  [ "$TRUNC" != true ] || { echo "$K: cannot read complete idea comments (proposed split comment is truncated)" >&2; exit 1; }
  BODY=$(echo "$J" | jq -r --argjson i "$SPLIT_IDX" '.result.comments[$i].body // empty')
  [ -n "$BODY" ] || { echo "no proposed split comment on $K"; exit 1; }
  CHECKLIST=$(printf '%s\n' "$BODY" | grep -E '^- \[ \] ' || true)
fi
printf '%s\n' "$CHECKLIST" | while IFS= read -r line; do
  [ -n "$line" ] || continue
  TITLE=$(echo "$line" | sed -E 's/^- \[ \] (.*) \(size: (XS|S|M|L)\).*/\1/'); SIZE=$(echo "$line" | sed -E 's/.*\(size: (XS|S|M|L)\).*/\1/'); DESC=$(echo "$line" | sed -nE 's/.*\) :: (.*)$/\1/p')
  jq -e --arg t "$TITLE" '.children|map(.title)|index($t)' "$SF_FILE" >/dev/null 2>&1 && { echo "exists: $TITLE"; continue; }
  LABELS=(--label "$PL"); case "$DESC" in "[ops only]"*) DESC="${DESC#\[ops only\]}"; DESC="${DESC# }"; LABELS+=(--label needs-human);; esac   # ops only tickets (no code change) get needs-human so intake never claims them
  CB="$TMP/$K-child-body.md"; printf '%s\n\nSize estimate: %s.\n\nPart of the idea %s. The owner approved the split; this ticket still needs plan approval and the agent-ready label before the factory builds it.\n\nCreated by the Software Factory idea lane. Authored by AI\n' "$DESC" "$SIZE" "$K" > "$CB"
  OUT=$(orca linear create --title "$TITLE" --body-file "$CB" --team "$TEAM" --project "$PROJ" --state "$CS" --assignee me "${LABELS[@]}" --parent "$K" --json 2>&1)
  CK=$(echo "$OUT" | jq -r '.result.issue.identifier // empty')
  [ -n "$CK" ] || { echo "create failed for: $TITLE: $(echo "$OUT" | head -c 200)"; continue; }
  jq --arg t "$TITLE" --arg k "$CK" --arg s "$SIZE" '.children+=[{title:$t,key:$k,size:$s}]' "$SF_FILE" > "$SF_FILE.tmp" && mv "$SF_FILE.tmp" "$SF_FILE"
  log "$CK" idea-split "created from idea $K ($SIZE): $TITLE"; echo "created $CK ($SIZE): $TITLE"
done
WANT=$(printf '%s\n' "$CHECKLIST" | grep -cE '^- \[ \] ')
HAVE=$(jq '.children|length' "$SF_FILE")
if [ "$HAVE" -ge "$WANT" ]; then
  jq '.complete=true' "$SF_FILE" > "$SF_FILE.tmp" && mv "$SF_FILE.tmp" "$SF_FILE"
  retry orca linear label remove "$K" --label "$AS" >/dev/null 2>&1
  LIST=$(jq -r '.children[]|"- \(.key) (\(.size)): \(.title)"' "$SF_FILE")
  retry orca linear comment add "$K" --body "Created $HAVE child tickets in $CS with $PL, linked to this idea:
$LIST

None has agent-ready. Review each one, and add agent-ready to let the factory build it. Authored by AI" >/dev/null 2>&1
  log "$K" idea-split "children created: $HAVE of $WANT; label $AS removed"
else echo "only $HAVE of $WANT children created, will retry"; fi
