#!/bin/bash
# Exercise the installed idea lane with local connector receipts and stub Linear data.
set -eo pipefail
D="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-ideas.XXXXXX")
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
export T HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
unset FACTORY_POLICY FACTORY_REPO_GH FACTORY_PROJECT SF_TARGET
mkdir -p "$T/stub" "$HOME" "$T/co"
printf '#!/bin/bash\nexit 0\n' > "$T/stub/gh"
printf '#!/bin/bash\nexit 0\n' > "$T/stub/sleep"
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "$*" >> "$T/calls"
list_issues() {
  jq '.result |= (. + {truncated:false,meta:{limit:null,returned:(.issues|length),hasMore:false,partial:false,workspaceErrors:[]}})' "$@"
}
case "$*" in
  "linear list-issues "*"--label idea "*) echo '{"result":{"issues":[]}}' | list_issues;;
  "linear list-issues "*"--label spec-ready "*) list_issues "$T/list";;
  "linear list-issues "*"--label agent-ready "*) list_issues "$T/ready";;
  "linear list-issues "*) cat "$T/inventory";;
  "linear issue "*"--relations "*) cat "$T/$3";;
  "linear issue ENG-1 --json")
    if [ -n "$INTERRUPT_FINALIZE" ] && [ -f "$T/approval-removed" ]; then exit 1; fi
    cat "$T/ENG-1";;
  "linear issue "*"--json") jq 'if .result.relations then {result:{issue:.result.issue}} else . end' "$T/$3";;
  "linear create "*) echo '{"result":{"issue":{"identifier":"ENG-6"}}}';;
  "linear comment add "*"--body-file "*|"linear comment add "*"--body "*)
    if [ "$5" = --body-file ]; then body=$(cat "$6"); else body=$6; fi
    if [ -n "$FAIL_PROJECT" ] && [[ "$body" == '<!-- factory-idea-project:v1 -->'* ]]; then exit 1; fi
    printf '%s\n' "$body" >> "$T/comments-$4"
    if [ -f "$T/$4" ]; then
      jq --arg body "$body" '.result.comments += [{body:$body}]' "$T/$4" > "$T/$4.tmp" && mv "$T/$4.tmp" "$T/$4"
    fi
    if [ -n "$LOSE_PROJECT_REPLY" ] && [[ "$body" == '<!-- factory-idea-project:v1 -->'* ]]; then
      touch "$T/lost-project-reply"
      exit 1
    fi
    if [ -n "$LOSE_SUMMARY_REPLY" ] && [[ "$body" == 'Registered ['* ]]; then
      touch "$T/lost-summary-reply"
      exit 1
    fi;;
  "linear label remove ENG-1 --label approve-project")
    jq '.result.issue.labels |= map(select(.name!="approve-project"))' "$T/ENG-1" > "$T/new" && mv "$T/new" "$T/ENG-1"
    jq '(.result.issues[]|select(.identifier=="ENG-1").labels) |= map(select(.name!="approve-project"))' "$T/list" > "$T/new" && mv "$T/new" "$T/list"
    touch "$T/approval-removed"
    [ -z "$INTERRUPT_FINALIZE" ];;
  "linear label add ENG-9 --label needs-human")
    jq '(.result.issues[]|select(.identifier=="ENG-9").labels)+=[{name:"needs-human"}]' "$T/list" > "$T/new" && mv "$T/new" "$T/list";;
  "linear label add ENG-3 "*) [ -z "$FAIL_LABEL" ];;
  "linear comment "*|"linear label "*) exit 0;;
  "orchestration worker-start "*) echo '{"ok":true,"result":{"dispatchId":"disp-criteria"}}';;
  "orchestration worker-show "*)
    d=""; shift 2
    while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
    if [ "$d" = disp-idea-12 ]; then
      printf '{"ok":true,"result":{"dispatch":{"id":"%s","status":"completed","completedAt":"2026-01-01T00:00:00Z","progressUpdatedAt":null},"worker":{"dispatchId":"%s","state":"succeeded","stage":"settled","updatedAt":"2026-01-01T00:00:00Z"},"projection":{"stage":{"worker":"succeeded","dispatch":"completed","detail":"settled","activity":"unknown"},"liveness":{"verdict":"exited","source":"execution_host"},"resource":{"releaseState":"not_requested","terminalState":"reclaimable"},"nextAction":{"kind":"release","argv":["orchestration","worker-release","--dispatch","%s"]}},"terminalResource":{"releaseState":"not_requested"}}}' "$d" "$d" "$d"
    else
      printf '{"ok":true,"result":{"dispatch":{"id":"%s","status":"dispatched","completedAt":null,"progressUpdatedAt":null},"worker":{"dispatchId":"%s","state":"ready","stage":"input_accepted","updatedAt":"2026-01-01T00:00:00Z"},"projection":{"stage":{"worker":"ready","dispatch":"dispatched","detail":"input_accepted","activity":"working"},"liveness":{"verdict":"live","source":"execution_host"},"resource":{"releaseState":"not_requested","terminalState":"active"},"nextAction":{"kind":"none","argv":[]}}}}' "$d" "$d"
    fi;;
  "orchestration worker-stop "*)
    d=""; shift 2
    while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
    printf '{"ok":true,"result":{"dispatchId":"%s","state":"stopped","alreadySettled":false,"processAction":"closed_agent_terminal"}}\n' "$d";;
  "orchestration worker-release "*)
    d=""; shift 2
    while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
    printf '{"ok":true,"result":{"dispatchId":"%s","state":"released","processAction":"none"}}\n' "$d";;
  *) exit 99;;
esac
EOF
chmod +x "$T/stub/"*
PROJECT_NAME=Base GITHUB_REPO=acme/app TEAM=ENG LINEAR_WORKSPACE=demo CHECKOUT_PATH="$T/co" CHECKS_RE=test "$D/setup/init.sh" </dev/null >/dev/null
SF="$HOME/.orca/software-factory"; B="$SF/bin"; P="$SF/intake-policy.json"
update() { jq "$2" "$1" > "$T/edit" && mv "$T/edit" "$1"; }
reject() { if "$@" >/dev/null 2>&1; then echo "unexpected success: $*" >&2; exit 1; fi; }
update "$P" '.enabled=true | .ideas.enabled=true'
plan="$SF/tmp/ENG-1-project.json"
cat > "$plan" <<'EOF'
{"project":{"name":"New App","summary":"Show results"},
"milestones":[{"name":"Start","goal":"Collect","exitCriteria":"Data saved"},{"name":"Finish","goal":"Display","exitCriteria":"Visible"}],
"tickets":[
{"ref":"a","title":"Collect","milestone":"Start","size":"S","opsOnly":true,"summary":"Get data","scope":"Import","outOfScope":"UI","acceptanceCriteria":["Rows saved"],"likelyFiles":[],"blockedBy":[]},
{"ref":"b","title":"Show","milestone":"Finish","size":"M","opsOnly":false,"summary":"View data","scope":"UI","outOfScope":"Import","acceptanceCriteria":["Rows visible"],"likelyFiles":["app.js"],"blockedBy":["a"]}]}
EOF
"$B/idea-plan-check.sh" "$plan"
for change in 'del(.tickets[0].scope)' '.tickets[0].blockedBy=["b"]' '.tickets[0].blockedBy=["z"]' \
  '.tickets[0].milestone="Unknown"' '.tickets[1].acceptanceCriteria=[]' '.tickets[1].ref="a"' \
  '.milestones|=.[0:1]' 'del(.tickets[0].opsOnly)'; do
  jq "$change" "$plan" > "$T/bad"
  reject "$B/idea-plan-check.sh" "$T/bad"
done
if "$B/idea-plan-check.sh" "$T/bad" 2>"$T/reason"; then exit 1; fi
grep -q 'ticket a: invalid opsOnly' "$T/reason"
echo "PASS  groomed fields, milestones, refs and blocker graph"
jq -n '{result:{issues:[["approve-project"],["approve-split"],["approve-project","approve-split"]] |
  to_entries|map({identifier:"ENG-\(.key+1)",state:"Todo",project:{name:"Base"},team:{key:"ENG"},
    labels:(.value+["spec-ready"]|map({name:.}))})}}' > "$T/list"
"$B/idea-list.sh" | sort > "$T/work"
printf 'PROJECT ENG-1\nSPLIT ENG-2\n' | diff - "$T/work"
grep -q 'label add ENG-3 --label needs-human' "$T/calls"
grep -q 'comment add ENG-3' "$T/calls"
update "$T/list" '.result.issues |= reverse'
FAIL_LABEL=1 "$B/idea-list.sh" | sort | diff - "$T/work"
grep -q 'needs-human label failed' "$SF/logs/factory.jsonl"
update "$T/list" '.result.issues |= reverse'
echo "PASS  approval routing and conflict escalation"
echo 'Spec' > "$T/spec"
echo '- [ ] Collect (size: S) :: [ops only] Import data' > "$T/split"
jq '{result:{issue:.result.issues[0],comments:[],meta:{partial:true}}}' "$T/list" > "$T/ENG-1"
if "$B/idea-post.sh" ENG-1 "$T/spec" "$T/split" 2>"$T/reason"; then exit 1; fi
grep -q 'cannot read complete idea comments' "$T/reason"
[ ! -e "$T/comments-ENG-1" ]
update "$T/ENG-1" '.result.meta.partial=false | .result.comments=[{body:"<!-- factory-idea-spec:v1 -->\nEarlier spec"}]'
mkdir -p "$SF/state/claims/app/ENG-1"
echo '{"kind":"idea","stage":"idea-criteria"}' > "$SF/state/claims/app/ENG-1/state.json"
reject env FAIL_PROJECT=1 "$B/idea-post.sh" ENG-1 "$T/spec" "$T/split"
[ -s "$plan" ]
grep -q 'factory-idea-spec:v1' "$T/comments-ENG-1"
reject grep -E 'factory-idea-project|factory-idea-split' "$T/comments-ENG-1"
reject grep -q 'linear label add ENG-1 ' "$T/calls"
jq -e '.stage=="idea-criteria"' "$SF/state/claims/app/ENG-1/state.json" >/dev/null
update "$P" '.stages.skip=["spec"]'
update "$T/ENG-1" '.result.issue.title="Idea title" | .result.issue.description="A description long enough for the idea-run.sh stub to accept."'
echo 'Design' > "$T/design"
: > "$T/calls"
"$B/idea-run.sh" ENG-1 criteria "$T/design" >/dev/null
jq -e '.stage=="idea-criteria"' "$SF/state/claims/app/ENG-1/state.json" >/dev/null
jq -e '.dispatchId=="disp-criteria"' "$SF/state/claims/app/ENG-1/state.json" >/dev/null
grep -q '^orchestration worker-start ' "$T/calls"
jq -se 'map(select(.event=="worker_start" and .issue=="ENG-1" and .stage=="idea-criteria")) | length==1 and (.[0] | .model != "" and .dispatch=="disp-criteria" and (has("cost")|not))' "$SF/logs/factory.jsonl" >/dev/null
grep -q "factory's tools" "$SF/tmp/ENG-1-idea-criteria.md"
grep -q 'Gaps and open questions' "$SF/tmp/ENG-1-idea-criteria.md"
echo "PASS  the idea lane criteria step still runs with spec switched off and logs a structured worker_start line"
echo "--- idea-run exits 5 when the per-ticket claim lock is busy"
: > "$T/calls"
"$B/claimctl.sh" lock ENG-1
rc=0; "$B/idea-run.sh" ENG-1 criteria "$T/design" > "$T/idea-busy.out" 2>&1 || rc=$?
"$B/claimctl.sh" unlock ENG-1
[ "$rc" = 5 ] || { echo "idea-run busy exit was $rc, want 5" >&2; exit 1; }
grep -q 'claim busy' "$T/idea-busy.out"
! grep -q '^orchestration worker-start ' "$T/calls"
echo "PASS  idea-run exits 5 and starts no worker when the claim lock is busy"
"$SF/bin/lock.sh" acquire install blocker 90 || exit 2
: > "$T/calls"
rc=0; "$B/idea-run.sh" ENG-1 criteria "$T/design" > "$T/idea-install.out" 2>&1 || rc=$?
"$SF/bin/lock.sh" release install blocker
[ "$rc" = 5 ] || { echo "idea-run install-busy exit was $rc, want 5" >&2; exit 1; }
grep -q 'claim busy' "$T/idea-install.out"
! grep -q '^orchestration worker-start ' "$T/calls"
[ ! -d "$SF/state/locks/claim-app-ENG-1" ] && [ ! -d "$SF/state/locks/start-app-ENG-1" ]
echo "PASS  idea-run exits 5 and starts no worker while the install lock is held"
update "$P" '.stages.skip=[]'
# Lose the response after the shim has normalized and stored the project comment.
update "$plan" '.project.summary="Show\u2014results\u2013now"'
LOSE_PROJECT_REPLY=1 "$B/idea-post.sh" ENG-1 "$T/spec" "$T/split"
[ -f "$T/lost-project-reply" ]
grep -Fxq 'Show-results-now' "$T/comments-ENG-1"
grep -Fq '"summary":"Show-results-now"' "$T/comments-ENG-1"
for marker in spec project split; do
  [ "$(grep -c "^<!-- factory-idea-$marker:v1 -->" "$T/comments-ENG-1")" = 1 ]
done
grep -q 'label add ENG-1 --label spec-ready' "$T/calls"
grep -q 'label remove ENG-1 --label idea' "$T/calls"
jq -e '.stage=="done"' "$SF/state/claims/app/ENG-1/state.json" >/dev/null
[ ! -e "$plan" ] && [ -s "$SF/tmp/ENG-1-project.previous.json" ] || exit 1
echo "PASS  unreadable comments stop posting; a failed second comment resumes without duplicates"
grep -Fq 'Choose one: **approve-split** for the checklist in this project or **approve-project**' "$T/comments-ENG-1"
grep -Fq 'or **approve-project** for the project plan' "$T/comments-ENG-1"
cp "$T/bad" "$SF/tmp/ENG-7-project.json"
for k in ENG-7 ENG-8; do
  jq -n --arg k "$k" '{result:{issue:{identifier:$k,title:"Short",description:""},comments:[]}}' > "$T/$k"
done
cp "$SF/tmp/ENG-1-project.previous.json" "$SF/tmp/ENG-8-project.json"
# Even a design that stops before dispatch must invalidate the old plan.
reject "$B/idea-run.sh" ENG-8 design
[ ! -e "$SF/tmp/ENG-8-project.json" ]
for k in ENG-7 ENG-8; do
  "$B/idea-post.sh" "$k" "$T/spec" "$T/split" 2>"$T/reason"
  grep -q 'factory-idea-spec:v1' "$T/comments-$k"
  grep -q 'factory-idea-split:v1' "$T/comments-$k"
  grep -q 'approve-split' "$T/comments-$k"
  reject grep -E 'approve-project|factory-idea-project' "$T/comments-$k"
  grep -q "label add $k --label spec-ready" "$T/calls"
done
[ "$(grep -c 'project plan skipped' "$SF/logs/factory.jsonl")" = 2 ]
jq '{result:{issue:(.result.issues[0]|.identifier="ENG-8"),comments:[]}}' "$T/list" > "$T/ENG-8"
reject "$B/idea-project-prepare.sh" ENG-8
grep -q 'comment add ENG-8 --body No project plan' "$T/calls"
grep -q 'label add ENG-8 --label needs-human' "$T/calls"
echo "PASS  posted choices, split fallback and missing plan escalation"
for i in 1 2; do
  jq --argjson i "$i" --rawfile pc "$SF/tmp/ENG-1-idea-project-comment.md" --rawfile sc "$SF/tmp/ENG-1-idea-split-comment.md" \
    '{result:{issue:.result.issues[$i-1],comments:[{body:$pc},{body:$sc}]}}' "$T/list" > "$T/ENG-$i"
done
"$B/idea-split.sh" ENG-2
"$B/idea-split.sh" ENG-2
[ "$(grep -c '^linear create ' "$T/calls")" = 1 ]
grep -q -- '--team ENG --project Base --state Todo --assignee me --label plan-approval-required --label needs-human --parent ENG-2' "$T/calls"
jq -e '.complete and .children[0].key=="ENG-6"' "$SF/state/ideas/ENG-2.split.json" >/dev/null
echo "PASS  approve-split creates the same gated sub-issue once"
update "$T/ENG-1" '.result.comments+=[.result.comments[0]]'
jq '.result.issue.identifier="ENG-9" | .result.comments[0].body |= sub("New App";"Different App";"g")' "$T/ENG-1" > "$T/ENG-9"
update "$T/list" '.result.issues+=[(.result.issues[0]|.identifier="ENG-9")]'
reject "$B/idea-project-prepare.sh" ENG-9
[ "$(grep -c 'comment add ENG-9 --body Conflicting project plans' "$T/calls")" = 1 ]
grep -q 'label add ENG-9 --label needs-human' "$T/calls"
"$B/idea-list.sh" > "$T/after-conflict"
reject grep -q ENG-9 "$T/after-conflict"
[ ! -e "$SF/state/ideas/ENG-9.project.json" ]
prepare() { "$B/idea-project-prepare.sh" ENG-1 >/dev/null; }
record() { "$B/idea-project-record.sh" ENG-1 "$@"; }
verify() { "$B/idea-project-verify.sh" ENG-1; }
if verify 2>"$T/reason"; then exit 1; fi
grep -q 'missing project state' "$T/reason"
prepare
echo "PASS  conflicting plan comments stop the sweep for that idea; identical duplicates prepare once"
record project project pid
cp "$SF/state/ideas/ENG-1.project.json" "$T/before"
record project project pid
cmp "$T/before" "$SF/state/ideas/ENG-1.project.json"
prepare
reject record project project other
record url project https://linear.app/demo/project/new
record milestone Start first
record milestone Finish last
record ticket a ENG-4
record ticket b ENG-5
reject record confirm a last
record confirm a first
if verify 2>"$T/reason"; then exit 1; fi
grep -q 'milestone confirmations' "$T/reason"
record confirm b last
cat > "$T/ENG-4" <<'EOF'
{"result":{"issue":{"identifier":"ENG-4","title":"Collect","project":{"name":"New App","id":"pid"},"state":"Todo","labels":[{"name":"plan-approval-required"},{"name":"needs-human"}]},
"relations":[
{"id":"r1","type":"blocks","direction":"outbound","relationship":"blocks","relatedIssue":{"id":"i5","identifier":"ENG-5","title":"Show","url":"u"}},
{"id":"r2","type":"related","direction":"inbound","relationship":"relatedTo","relatedIssue":{"id":"i6","identifier":"ENG-6","title":"Related","url":"u"}},
{"id":"r3","type":"similar","direction":"outbound","relationship":"similar","relatedIssue":{"id":"i7","identifier":"ENG-7","title":"Similar","url":"u"}}],
"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":3,"cap":100,"capReached":false,"hasMore":false}}}}}
EOF
cat > "$T/ENG-5" <<'EOF'
{"result":{"issue":{"identifier":"ENG-5","title":"Show","project":{"name":"New App","id":"pid"},"state":"Todo","labels":[{"name":"plan-approval-required"}]},"relations":[],
"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}
EOF
echo '{"result":{"issues":[{"identifier":"ENG-4"},{"identifier":"ENG-5"}],"truncated":false,"meta":{"limit":null,"returned":2,"hasMore":false,"partial":false,"workspaceErrors":[]}}}' > "$T/inventory"
reject verify
[ ! -f "$SF/state/projects.json" ]
update "$T/ENG-5" '.result.relations=[{id:"r1",type:"blocks",direction:"inbound",relationship:"blockedBy",relatedIssue:{id:"i4",identifier:"ENG-4",title:"Collect",url:"u"}}] | .result.meta.sections.relations.returned=1'
cp "$T/ENG-5" "$T/valid"
for change in 'del(.meta.sections.relations)' '.meta.partial=true' '.meta.includeErrors=["failed"]' '.meta.sections.relations.hasMore=true' \
  '.meta.sections.relations.capReached=true' '.relations[0].relationship="unknown"' '.relations[0].direction="unknown"'; do
  jq ".result |= ($change)" "$T/valid" > "$T/ENG-5"
  reject verify
  rc=0; "$B/claimctl.sh" claim ENG-5 2>"$T/reason" || rc=$?
  [ "$rc" = 2 ]
done
cp "$T/valid" "$T/ENG-5"
cp "$T/inventory" "$T/full"
for change in '.truncated=true' '.meta.hasMore=true' '.meta.partial=true' '.meta.workspaceErrors=["failed"]'; do
  jq ".result |= ($change)" "$T/full" > "$T/inventory"
  if verify 2>"$T/reason"; then echo "accepted incomplete inventory: $change" >&2; exit 1; fi
  grep -q 'incomplete or mismatched project inventory' "$T/reason"
  [ ! -f "$SF/state/projects.json" ]
done
cp "$T/full" "$T/inventory"
echo "PASS  missing relation metadata and all four incomplete inventory signals refused"
update "$T/ENG-4" '.result.relations += [
  (.result.relations[1] | .type="duplicate" | .relationship="duplicateOf"),
  (.result.relations[2] | .type="duplicate" | .relationship="duplicatedBy")
] | .result.meta.sections.relations.returned=5'
"$B/lock.sh" acquire project-registry test
if verify 2>"$T/reason"; then exit 1; fi
grep -q 'registry busy' "$T/reason"
update "$SF/state/locks/project-registry/owner.json" '.since="2000-01-01T00:00:00Z"'
echo '[{"name":"New App","idea":"ENG-9"}]' > "$SF/state/projects.json"
if verify 2>"$T/reason"; then exit 1; fi
grep -qx 'ENG-1: conflicting project registration' "$T/reason"
rm "$SF/state/projects.json"
LOSE_SUMMARY_REPLY=1 INTERRUPT_FINALIZE=1 reject verify
[ -f "$T/lost-summary-reply" ]
[ -f "$T/approval-removed" ]
jq -e '.posted and .finalizing=="approve-project" and .complete==false' "$SF/state/ideas/ENG-1.project.json" >/dev/null
FACTORY_PROJECT=Base "$B/idea-list.sh" > "$T/pending"
grep -qx 'PROJECT ENG-1' "$T/pending"
[ ! -d "$SF/state/locks/project-registry" ]
cp "$SF/state/ideas/ENG-1.project.json" "$T/finalizing"
jq '.registration.name="Other"' "$T/finalizing" > "$SF/state/ideas/ENG-1.project.json"
if verify 2>"$T/reason"; then exit 1; fi
grep -qx 'ENG-1: invalid finalization receipt' "$T/reason"
cp "$T/finalizing" "$SF/state/ideas/ENG-1.project.json"
verify
verify
[ "$(grep -c '^linear label remove ENG-1 --label approve-project' "$T/calls")" = 1 ]
[ "$(grep -c '^linear create ' "$T/calls")" = 1 ]
FACTORY_PROJECT=Base "$B/idea-list.sh" > "$T/finished"
reject grep -qx 'PROJECT ENG-1' "$T/finished"
[ "$(grep -c '^Registered \[' "$T/comments-ENG-1")" = 1 ]
jq -e '.posted and .complete and (.finalizing|not)' "$SF/state/ideas/ENG-1.project.json" >/dev/null
[ "$("$B/projects.sh")" = $'Base\nNew App' ]
FACTORY_PROJECT="New App" "$B/claimctl.sh" active
echo "PASS  plan round trip, immutable ids, milestone and relation verification"
update "$SF/state/projects.json" '.+[{name:"Unknown",repository:"Base",idea:"ENG-8",createdAt:"today"}]'
reject env FACTORY_PROJECT=Unknown "$B/claimctl.sh" active
update "$P" '.linear.excludedProjects=["New App"]'
[ "$("$B/projects.sh")" = Base ]
reject env FACTORY_PROJECT="New App" "$B/claimctl.sh" active
update "$P" '.linear.excludedProjects=[] | .repositories.Base.github="acme/other"'
[ "$("$B/projects.sh")" = Base ]
update "$P" '.repositories.Base.github="acme/app"'
echo "PASS  unverified rows, excluded projects and changed repositories ignored"
echo '{"result":{"issues":[{"identifier":"ENG-5","title":"Show","labels":[]}]}}' > "$T/ready"
rc=0; "$SF/precheck-intake.sh" || rc=$?
[ "$rc" = 1 ]
reject "$B/claimctl.sh" claim ENG-5
grep -q 'blocked by ENG-4 (Todo)' "$SF/logs/factory.jsonl"
grep -q 'linear issue ENG-4 --json' "$T/calls"
update "$T/ENG-4" '.result.issue.state={name:"Canceled"}'
"$SF/precheck-intake.sh"
update "$T/ENG-5" '.result.relations+=[(.result.relations[0]|.id="r4"|.relatedIssue.identifier="ENG-6")] | .result.meta.sections.relations.returned=2'
echo '{"result":{"issue":{"identifier":"ENG-6","state":"In Progress"}}}' > "$T/ENG-6"
reject "$B/claimctl.sh" claim ENG-5
update "$T/ENG-6" '.result.issue.state="Canceled"'
update "$T/ENG-4" '.result.issue.state.name="Done"'
cp "$T/ENG-5" "$T/terminal"
update "$T/ENG-5" 'del(.result.relations)'
rc=0; "$SF/precheck-intake.sh" 2>"$T/reason" || rc=$?
[ "$rc" = 2 ]
grep -q 'cannot check blockers for ENG-5' "$T/reason"
update "$T/ready" '.result.issues+=[{identifier:"ENG-4",title:"Other",labels:[]}]'
"$SF/precheck-intake.sh"
grep -q 'skip: cannot read relations' "$SF/logs/factory.jsonl"
reject "$B/claimctl.sh" claim ENG-5
[ -z "$("$B/claimctl.sh" active)" ]
cp "$T/terminal" "$T/ENG-5"
FACTORY_PROJECT="New App" "$B/claimctl.sh" claim ENG-5
[ "$("$B/claimctl.sh" active)" = ENG-5 ]
echo "PASS  intake gates, terminal blockers, shared slots and unreadable relations"
jq '{result:{issue:{identifier:"ENG-12",title:.result.issue.title,description:.result.issue.description},comments:[],meta:{partial:false,includeErrors:[],sections:{comments:{hasMore:false,capReached:false}}}}}' "$T/ENG-1" > "$T/ENG-12"
mkdir -p "$SF/state/claims/app/ENG-12"
echo '{"kind":"idea","stage":"idea-criteria","dispatchId":"disp-idea-12"}' > "$SF/state/claims/app/ENG-12/state.json"
: > "$T/calls"
"$B/idea-post.sh" ENG-12 "$T/spec" "$T/split" >/dev/null
grep -q '^orchestration worker-release --dispatch disp-idea-12 ' "$T/calls"
! grep -q '^orchestration worker-stop ' "$T/calls"
jq -e '.stage=="done" and .stoppedDispatchId=="disp-idea-12"' "$SF/state/claims/app/ENG-12/state.json" >/dev/null
echo "PASS  idea-post releases the idea-lane stage worker terminal before releasing"
jq '{result:{issue:{identifier:"ENG-13",title:.result.issue.title,description:.result.issue.description},comments:[],meta:{partial:false,includeErrors:[],sections:{comments:{hasMore:false,capReached:false}}}}}' "$T/ENG-1" > "$T/ENG-13"
mkdir -p "$SF/state/claims/app/ENG-13"
echo '{"kind":"idea","stage":"idea-criteria","dispatchId":"disp-idea-13"}' > "$SF/state/claims/app/ENG-13/state.json"
: > "$T/calls"
"$B/idea-post.sh" ENG-13 "$T/spec" "$T/split" >/dev/null
! grep -qE '^orchestration worker-(stop|release) ' "$T/calls"
jq -e '.stage=="done" and .dispatchId=="disp-idea-13" and (has("stoppedDispatchId")|not)' "$SF/state/claims/app/ENG-13/state.json" >/dev/null
echo "PASS  idea-post leaves an unreported live idea worker alone"

# DEV-588: the idea lane obeys the intake pause.
"$B/intake-pause.sh" set suite-owner "pausing ideas" 60
if "$B/idea-claim.sh" ENG-14 > "$T/idea-pause.out" 2>&1; then echo "idea-claim unexpectedly succeeded while paused" >&2; exit 1; fi
grep -q 'idea claim ENG-14 refused: intake is paused by suite-owner until' "$T/idea-pause.out"
grep -q '(pausing ideas)' "$T/idea-pause.out"
[ ! -d "$SF/state/claims/app/ENG-14" ]
"$B/intake-pause.sh" clear suite-owner
"$B/idea-claim.sh" ENG-14 >/dev/null
jq -e '.kind=="idea" and .stage=="idea-design"' "$SF/state/claims/app/ENG-14/state.json" >/dev/null
echo "PASS  idea-claim is refused while a pause is live and succeeds once it is cleared"
rm -f "$SF/state/intake-pause.json"; mkdir "$SF/state/intake-pause.json"
if "$B/idea-claim.sh" ENG-15 > "$T/idea-pause-unreadable.out" 2>&1; then echo "idea-claim unexpectedly succeeded with unreadable pause" >&2; exit 1; fi
grep -q 'idea claim ENG-15 refused: cannot read intake pause state' "$T/idea-pause-unreadable.out"
[ ! -d "$SF/state/claims/app/ENG-15" ]
rmdir "$SF/state/intake-pause.json"
echo "PASS  idea-claim is refused when the pause state cannot be read"
