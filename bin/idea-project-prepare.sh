#!/bin/bash
# idea-project-prepare.sh KEY   snapshot the approved plan; never reset recorded ids.
. "$(dirname "$0")/lib.sh"
set -eo pipefail
K=$1
refuse() { echo "$K: $1" >&2; exit 1; }
[[ "$K" =~ ^[A-Za-z0-9]+-[0-9]+$ ]] || refuse "invalid issue key"
[ "$(policy '.enabled and .ideas.enabled')" = true ] || refuse "idea lane disabled"
F="$SF/state/ideas/$K.project.json"; PLAN="$TMP/$K-project.json"
trap 'rm -f "$PLAN.$$" "$F.$$"' EXIT
if [ -f "$SF/state/ideas/$K.split.json" ]; then
  jq -e '.children==[] and .complete==false' "$SF/state/ideas/$K.split.json" >/dev/null || refuse "split already started"
fi
J=$(retry orca linear issue "$K" --comments --json) || refuse "cannot read ticket"
idea_comments_complete "$J" || refuse "cannot read complete idea comments"
NR=$(policy '.ideas.labels.needsRevision // "needs-revision"')
LABELS=$(printf '%s' "$J" | jq -r '[.result.issue.labels? // [] | if type=="array" then .[] else (.nodes // [])[] end | if type=="object" then (.name // "") else . end] | join(",")' 2>/dev/null) || refuse "cannot read ticket labels"
case ",$LABELS," in *",$NR,"*) refuse "has $NR with approve-project; resolve the approval conflict before preparing the project";; esac
mkdir -p "$SF/state/ideas"
REV_IDX=""; REV_PLAN=""
REV_META=$(idea_newest_revision "$J") || REV_META=""
if [ -n "$REV_META" ]; then
  IFS=$'\t' read -r REV_IDX REV_ROUND REV_PLAN REV_TRUNC <<< "$REV_META"
  : "$REV_ROUND"
  [ "$REV_TRUNC" != true ] || refuse "cannot read complete idea comments (newest revision comment is truncated)"
fi
if [ -z "$REV_IDX" ]; then
  TRUNC=$(printf '%s' "$J" | jq -r '[.result.comments[] | select(((.body // "") | startswith("<!-- factory-idea-project:v1 -->")) and ((.bodyTruncated // false) == true))] | length')
  [ "$TRUNC" = 0 ] || refuse "cannot read complete idea comments (project plan comment is truncated)"
fi
printf '%s' "$J" | jq -er --arg k "$K" --arg p "$FACTORY_PROJECT" \
  --arg team "$TEAM" --arg ridx "$REV_IDX" --arg rplan "$REV_PLAN" --slurpfile policy "$POL" '
  $policy[0].ideas.labels as $l | .result | .issue as $i
  | select($i.identifier==$k and (($i.project.name? // $i.project)==$p) and
      ($i.team|if type=="object" then .key==$team or .name==$team else .==$team end))
  | select(($i.state|if type=="object" then .name else . end)|IN("Done","Canceled","Cancelled","Duplicate")|not)
  | ($i.labels|.nodes? // .|map(.name)) as $labels
  | select(($labels|index($l.specReady // "spec-ready")) and ($labels|index($l.approveProject // "approve-project"))
      and ($labels|index($l.approveSplit // "approve-split") or index("agent-ready") or index("needs-human") or index($l.needsRevision // "needs-revision")|not))
  | . as $root
  | if $ridx != "" then
      if $rplan == "ok" then
        ($root.comments[$ridx | tonumber].body | split("```json\n") | last | split("\n```")[0] | fromjson)
      else "missing" end
    else
      [$root.comments[] | .body | select(startswith("<!-- factory-idea-project:v1 -->"))] | unique
      | if length==1 then .[0] | split("```json\n") | last | split("\n```")[0] | fromjson
        elif length==0 then "missing" else "conflict" end
    end' > "$PLAN.$$" 2>/dev/null ||
  refuse "check team, project, approval labels, state and plan comments"
if grep -qxE 'missing|conflict' "$PLAN.$$"; then
  if grep -qx conflict "$PLAN.$$"; then
    reason="Conflicting project plans were posted. Keep one approved plan and remove needs-human to retry."
  else
    reason="No project plan was posted. Please request a checked plan or choose the split instead."
  fi
  retry orca linear comment add "$K" --body "$reason Authored by AI" >/dev/null ||
    log "$K" idea-project "plan warning comment failed"
  retry orca linear label add "$K" --label needs-human >/dev/null || refuse "needs-human label failed"
  refuse "$reason"
fi
"$SF/bin/idea-plan-check.sh" "$PLAN.$$"
name=$(jq -r .project.name "$PLAN.$$")
jq -e --arg name "$name" '(.repositories|has($name)|not) and
  (.linear.excludedProjects // [] | index($name)==null)' "$POL" >/dev/null || refuse "project name already configured or excluded"
if [ -f "$F" ]; then
  jq -e --slurpfile plan "$PLAN.$$" --arg repo "$REPOSITORY_KEY" --arg gh "$REPO_GH" --arg source "$FACTORY_PROJECT" --arg team "$TEAM" \
    '.plan==$plan[0] and .repository==$repo and .github==$gh and .source==$source and .team==$team and .complete==false' "$F" >/dev/null ||
    refuse "saved project is complete or differs from the approved plan or repository"
else
  if projects | grep -Fxq -- "$name"; then echo "project already registered" >&2; exit 1; fi
  jq --arg repo "$REPOSITORY_KEY" --arg gh "$REPO_GH" --arg source "$FACTORY_PROJECT" --arg team "$TEAM" \
    '{plan:.,source:$source,repository:$repo,github:$gh,team:$team,complete:false,
      projectId:null,url:null,milestones:(.milestones|map({key:.name,value:null})|from_entries),
      tickets:(.tickets|map({key:.ref,value:{key:null,confirmed:false}})|from_entries)}' "$PLAN.$$" > "$F.$$"
  mv "$F.$$" "$F"
fi
mv "$PLAN.$$" "$PLAN"
log "$K" idea-project "approved plan prepared"
jq 'del(.plan)' "$F"
