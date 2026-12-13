#!/bin/bash
# idea-list.sh   prints work for the idea sweep, one per line:  "IDEA KEY" (idea ticket to turn into a spec, up to ideas.maxPerSweep)
# and "SPLIT KEY" (spec-ready idea whose owner added approve-split, children not yet created).
# Idea ticket: team <TEAM>, project <Project Name>, label idea, assigned to the owner, without agent-ready, needs-human or spec-ready,
# state not Done or Canceled, no active claim. Never prints anything unless ideas.enabled is true.
. "$(dirname "$0")/lib.sh"
[ "$(policy '.enabled')" = "true" ] && [ "$(policy '.ideas.enabled')" = "true" ] || exit 0
MAX=$(policy '.ideas.maxPerSweep // 2'); IDEA=$(policy '.ideas.labels.idea // "idea"'); SR=$(policy '.ideas.labels.specReady // "spec-ready"'); AS=$(policy '.ideas.labels.approveSplit // "approve-split"')
TEAM=$(policy '.linear.teams[0]'); PROJ=$(policy '.linear.projects[0]')
q() { orca linear list-issues --team "$TEAM" --project "$PROJ" --label "$1" --assignee me --json 2>/dev/null || orca linear list-issues --team "$TEAM" --project "$PROJ" --label "$1" --assignee me --json 2>/dev/null; }
lines() { jq -r '.result.issues[]|[.identifier,((.state|if type=="object" then .name else . end)//""),([.labels|(if type=="array" then map(.name) else .nodes|map(.name) end)[]]|join(","))]|@tsv'; }
n=0
q "$IDEA" | lines | while IFS=$'\t' read -r k st labels; do
  case "$st" in Done|Canceled|Cancelled|Duplicate) continue;; esac
  case ",$labels," in *",agent-ready,"*|*",needs-human,"*|*",$SR,"*) continue;; esac
  [ -d "$CLAIMS/$k" ] && [ "$(jq -r .stage "$CLAIMS/$k/state.json")" != "released" ] && [ "$(jq -r .stage "$CLAIMS/$k/state.json")" != "done" ] && continue
  echo "IDEA $k"
done | head -n "$MAX"
q "$AS" | lines | while IFS=$'\t' read -r k st labels; do
  case "$st" in Done|Canceled|Cancelled|Duplicate) continue;; esac
  case ",$labels," in *",$SR,"*) ;; *) continue;; esac
  [ -f "$SF/state/ideas/$k.split.json" ] && jq -e '.complete==true' "$SF/state/ideas/$k.split.json" >/dev/null 2>&1 && continue
  echo "SPLIT $k"
done
