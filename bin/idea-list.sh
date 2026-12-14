#!/bin/bash
# idea-list.sh   prints work for the idea sweep, one per line:  "IDEA KEY" (idea ticket to turn into a spec, up to ideas.maxPerSweep)
# and "SPLIT KEY" or "PROJECT KEY" for approved specs.
# Idea ticket: selected team and project, label idea, assigned to the owner, without agent-ready, needs-human or spec-ready,
# state not Done or Canceled, no active claim. Never prints anything unless ideas.enabled is true.
. "$(dirname "$0")/lib.sh"
[ "$(policy '.enabled')" = "true" ] && [ "$(policy '.ideas.enabled')" = "true" ] || exit 0
MAX=$(policy '.ideas.maxPerSweep // 2'); IDEA=$(policy '.ideas.labels.idea // "idea"'); SR=$(policy '.ideas.labels.specReady // "spec-ready"'); AS=$(policy '.ideas.labels.approveSplit // "approve-split"')
PROJ="$FACTORY_PROJECT"
AP=$(policy '.ideas.labels.approveProject // "approve-project"')
q() { orca linear list-issues --team "$TEAM" --project "$PROJ" --label "$1" --assignee me --json 2>/dev/null || orca linear list-issues --team "$TEAM" --project "$PROJ" --label "$1" --assignee me --json 2>/dev/null; }
lines() { jq -r '.result.issues[]|[.identifier,((.state|if type=="object" then .name else . end)//""),([.labels|(if type=="array" then map(.name) else .nodes|map(.name) end)[]]|join(","))]|@tsv'; }
q "$IDEA" | lines | while IFS=$'\t' read -r k st labels; do
  case "$st" in Done|Canceled|Cancelled|Duplicate) continue;; esac
  case ",$labels," in *",agent-ready,"*|*",needs-human,"*|*",$SR,"*) continue;; esac
  [ -d "$(claim_dir "$k")" ] && [ "$(jq -r .stage "$(claim_dir "$k")/state.json")" != "released" ] && [ "$(jq -r .stage "$(claim_dir "$k")/state.json")" != "done" ] && continue
  echo "IDEA $k"
done | head -n "$MAX"
q "$SR" | lines | while IFS=$'\t' read -r k st labels; do
  case "$st" in Done|Canceled|Cancelled|Duplicate) continue;; esac
  case ",$labels," in *",$SR,"*) ;; *) continue;; esac
  case ",$labels," in *",agent-ready,"*|*",needs-human,"*) continue;; esac
  case ",$labels," in
    *",$AP,"*)
      case ",$labels," in *",$AS,"*)
        retry orca linear comment add "$k" --body "Choose only one of $AS and $AP, then remove needs-human. Authored by AI" >/dev/null || log "$k" idea-list "conflict comment failed"
        retry orca linear label add "$k" --label needs-human >/dev/null || log "$k" idea-list "needs-human label failed"
        log "$k" idea-list "conflicting approvals"; continue;;
      esac
      kind=PROJECT;;
    *",$AS,"*) kind=SPLIT;;
    *) # An interrupted finalization leaves a verified idea without its approval.
      jq -e --arg p "$PROJ" '.source==$p and .posted==true and .complete==false and .finalizing' \
        "$SF/state/ideas/$k.project.json" >/dev/null 2>&1 || continue
      kind=PROJECT;;
  esac
  jq -e '.complete==true' "$SF/state/ideas/$k.split.json" >/dev/null 2>&1 && continue
  jq -e '.complete==true' "$SF/state/ideas/$k.project.json" >/dev/null 2>&1 && continue
  echo "$kind $k"
done
