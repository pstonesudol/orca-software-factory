#!/bin/bash
# idea-create.sh "title" BODY_FILE   create an idea ticket from an Architect chat (handled by Factory Lead after the owner says "file this idea").
# Team <TEAM>, project <Project Name>, label idea, assigned to the owner, state Backlog, no agent-ready. Prints the new key. Skips a duplicate title.
. "$(dirname "$0")/lib.sh"
T=$1; BF=$2; TEAM=$(policy '.linear.teams[0]'); PROJ=$(policy '.linear.projects[0]'); IDEA=$(policy '.ideas.labels.idea // "idea"')
EX=$(orca linear list-issues --team "$TEAM" --project "$PROJ" --label "$IDEA" --assignee me --json 2>/dev/null | jq -r --arg t "$T" '.result.issues[]|select(.title==$t)|.identifier' | head -1)
[ -n "$EX" ] && { echo "exists $EX"; exit 0; }
printf '\n\nFiled from a chat with the Architect bot at the owner'"'"'s request. Authored by AI\n' >> "$BF"
OUT=$(orca linear create --title "$T" --body-file "$BF" --team "$TEAM" --project "$PROJ" --state Backlog --assignee me --label "$IDEA" --json 2>&1)
K=$(echo "$OUT" | jq -r '.result.issue.identifier // empty'); [ -n "$K" ] || { echo "create failed: $(echo "$OUT" | head -c 300)"; exit 1; }
log "$K" idea-create "idea ticket filed from the Architect chat"; echo "$K"
