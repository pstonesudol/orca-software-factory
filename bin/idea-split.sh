#!/bin/bash
# idea-split.sh KEY   the owner added approve-split on a spec-ready idea: create the children from the proposed split checklist.
# Children: team and project of the idea, state ideas.childState (Todo), label plan-approval-required, assigned to the owner, sub-issue of the idea.
# Never adds agent-ready. Idempotent: state/ideas/KEY.split.json records created children; reruns only create the missing ones.
. "$(dirname "$0")/lib.sh"
K=$1
AP=$(policy '.ideas.labels.approveProject // "approve-project"')
[ ! -f "$SF/state/ideas/$K.project.json" ] || { echo "project already prepared"; exit 1; }
AS=$(policy '.ideas.labels.approveSplit // "approve-split"'); SR=$(policy '.ideas.labels.specReady // "spec-ready"'); PL=$(policy '.ideas.labels.childPlanLabel // "plan-approval-required"')
CS=$(policy '.ideas.childState // "Todo"'); PROJ="$FACTORY_PROJECT"
mkdir -p "$SF/state/ideas"; SF_FILE="$SF/state/ideas/$K.split.json"; [ -f "$SF_FILE" ] || echo '{"children":[],"complete":false}' > "$SF_FILE"
J=$(retry orca linear issue "$K" --comments --json) || exit 1
LABELS=$(echo "$J" | jq -r '[.result.issue.labels[].name]|join(",")')
case ",$LABELS," in *",$AP,"*|*",needs-human,"*) echo "resolve approval before splitting"; exit 1;; esac
case ",$LABELS," in *",$AS,"*) ;; *) echo "$K has no $AS label"; exit 1;; esac
case ",$LABELS," in *",$SR,"*) ;; *) echo "$K is not $SR"; exit 1;; esac
case ",$LABELS," in *",agent-ready,"*) echo "$K has agent-ready, refusing"; exit 1;; esac
BODY=$(echo "$J" | jq -r '[.result.comments[]?|select(.body|contains("<!-- factory-idea-split:v1 -->"))]|last|.body // empty')
[ -n "$BODY" ] || { echo "no proposed split comment on $K"; exit 1; }
echo "$BODY" | grep -E '^- \[ \] ' | while IFS= read -r line; do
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
WANT=$(echo "$BODY" | grep -cE '^- \[ \] '); HAVE=$(jq '.children|length' "$SF_FILE")
if [ "$HAVE" -ge "$WANT" ]; then
  jq '.complete=true' "$SF_FILE" > "$SF_FILE.tmp" && mv "$SF_FILE.tmp" "$SF_FILE"
  retry orca linear label remove "$K" --label "$AS" >/dev/null 2>&1
  LIST=$(jq -r '.children[]|"- \(.key) (\(.size)): \(.title)"' "$SF_FILE")
  retry orca linear comment add "$K" --body "Created $HAVE child tickets in $CS with $PL, linked to this idea:
$LIST

None has agent-ready. Review each one, and add agent-ready to let the factory build it. Authored by AI" >/dev/null 2>&1
  log "$K" idea-split "children created: $HAVE of $WANT; label $AS removed"
else echo "only $HAVE of $WANT children created, will retry"; fi
