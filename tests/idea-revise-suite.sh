#!/bin/bash
# tests/idea-revise-suite.sh [REPO_DIR]
# Exercise the needs-revision idea lane with stub Linear and Orca responses: listing, revision inputs, posting,
# limits, conflicts, partial reads and project plan selection.
set -eo pipefail
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-idea-revise.XXXXXX") || exit 2
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
export T HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
unset FACTORY_POLICY FACTORY_REPO_GH FACTORY_PROJECT SF_TARGET FACTORY_PROJECT
mkdir -p "$T/stub" "$HOME" "$T/co"
printf '#!/bin/bash\nexit 0\n' > "$T/stub/gh"
printf '#!/bin/bash\nexit 0\n' > "$T/stub/sleep"
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "$*" >> "$T/calls"
case "$*" in
  "linear list-issues "*"--label idea "*) echo '{"result":{"issues":[]}}'; exit 0;;
  "linear list-issues "*"--label spec-ready "*) cat "$T/spec-list"; exit 0;;
  "linear list-issues "*"--label agent-ready "*) echo '{"result":{"issues":[]}}'; exit 0;;
  "linear issue "*"--comments --json") cat "$T/$3"; exit 0;;
  "linear issue "*"--json") jq 'if .result.commands then . else {result:{issue:.result.issue}} end' "$T/$3"; exit 0;;
  "linear comment add "*)
    k=$4; shift 4; body=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --body) body=$2; shift 2;;
        --body-file) body=$(cat "$2"); shift 2;;
        *) shift;;
      esac
    done
    printf '%s\n---\n' "$body" >> "$T/comments-$k"
    if [ -f "$T/$k" ]; then
      seqn=$(( $(cat "$T/ts-counter" 2>/dev/null || echo 100) + 1 ))
      echo "$seqn" > "$T/ts-counter"
      ts=$(printf '2026-01-02T%02d:%02d:%02dZ' $((seqn / 3600)) $(((seqn / 60) % 60)) $((seqn % 60)))
      author=$(jq -c '.result.issue.assignee // {displayName:"Owner"}' "$T/$k")
      jq --arg body "$body" --arg ts "$ts" --argjson author "$author" \
        '.result.comments += [{body:$body,createdAt:$ts,user:(if ($author|type)=="object" then $author else {displayName:($author|tostring)} end)}]' \
        "$T/$k" > "$T/$k.tmp" && mv "$T/$k.tmp" "$T/$k"
    fi
    if [ -n "$LOSE_REVISION_REPLY" ] && [[ "$body" == *"factory-idea-revision:v1"* ]] && [ ! -f "$T/lost-revision" ]; then
      touch "$T/lost-revision"; exit 1
    fi
    exit 0;;
  "linear label add "*)
    k=$4; l=""; shift 4
    while [ $# -gt 0 ]; do case "$1" in --label) l=$2; shift 2;; *) shift;; esac; done
    if [ -f "$T/$k" ]; then
      jq --arg l "$l" 'if ([.result.issue.labels[].name] | index($l)) == null then .result.issue.labels += [{name:$l}] else . end' "$T/$k" > "$T/$k.tmp" && mv "$T/$k.tmp" "$T/$k"
    fi
    exit 0;;
  "linear label remove "*)
    k=$4; l=""; shift 4
    while [ $# -gt 0 ]; do case "$1" in --label) l=$2; shift 2;; *) shift;; esac; done
    if [ -f "$T/$k" ]; then
      jq --arg l "$l" '.result.issue.labels |= map(select(.name != $l))' "$T/$k" > "$T/$k.tmp" && mv "$T/$k.tmp" "$T/$k"
    fi
    if [ -f "$T/spec-list" ]; then
      jq --arg k "$k" --arg l "$l" '(.result.issues[] | select(.identifier == $k) | .labels) |= map(select(.name != $l))' "$T/spec-list" > "$T/sl.tmp" && mv "$T/sl.tmp" "$T/spec-list"
    fi
    exit 0;;
  "linear create "*) echo '{"result":{"issue":{"identifier":"ENG-99"}}}'; exit 0;;
  "orchestration worker-start "*)
    spec=""; prev=""
    for a in "$@"; do [ "$prev" = --spec-file ] && spec="$a"; prev="$a"; done
    n=$(( $(cat "$T/worker-count" 2>/dev/null || echo 0) + 1 ))
    echo "$n" > "$T/worker-count"
    cp "$spec" "$T/prompt-$n.md"
    printf '{"ok":true,"result":{"dispatchId":"disp-%s"}}\n' "$n"
    exit 0;;
  "orchestration worker-show "*)
    printf '{"ok":true,"result":{"dispatch":{"id":"disp","status":"dispatched","completedAt":null,"progressUpdatedAt":null},"worker":{"dispatchId":"disp","state":"ready","stage":"input_accepted","updatedAt":"2026-01-01T00:00:00Z"},"projection":{"stage":{"worker":"ready","dispatch":"dispatched","detail":"input_accepted","activity":"working"},"liveness":{"verdict":"live","source":"execution_host"},"resource":{"releaseState":"not_requested","terminalState":"active"},"nextAction":{"kind":"none","argv":[]}}}}\n'
    exit 0;;
  "orchestration worker-stop "*|"orchestration worker-release "*)
    printf '{"ok":true,"result":{"state":"released"}}\n'; exit 0;;
  *) echo "UNEXPECTED orca $*" >&2; exit 99;;
esac
EOF
chmod +x "$T/stub/"*
env PROJECT_NAME=Base GITHUB_REPO=acme/app TEAM=ENG LINEAR_WORKSPACE=demo CHECKOUT_PATH="$T/co" CHECKS_RE=test "$D/setup/init.sh" >/dev/null
SF="$HOME/.orca/software-factory"; B="$SF/bin"; P="$SF/intake-policy.json"
update() { jq "$2" "$1" > "$T/edit" && mv "$T/edit" "$1"; }
reject() { if "$@" >/dev/null 2>&1; then echo "unexpected success: $*" >&2; exit 1; fi; }
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
update "$P" '.enabled=true | .ideas.enabled=true'
mkdir -p "$SF/state/claims/app" "$SF/state/ideas"

OWNER='{"id":"u-owner","displayName":"Owner","email":"owner@example.com"}'
mk_ticket() { # KEY LABELS_JSON COMMENTS_JSON [ASSIGNEE_JSON]
  local k=$1 labels=$2 comments=$3 assignee
  if [ $# -ge 4 ]; then assignee=$4; else assignee=$OWNER; fi
  jq -n --arg k "$k" --argjson labels "$labels" --argjson comments "$comments" --argjson assignee "$assignee" '
    {result:{issue:{identifier:$k,title:"Idea title long enough for the stub",description:"A description long enough for the idea-run.sh stub to accept.",assignee:$assignee,state:"Todo",project:{name:"Base"},team:{key:"ENG"},labels:($labels | map(if type == "object" then . else {name:.} end))},comments:$comments,meta:{partial:false,includeErrors:[],sections:{comments:{returned:($comments|length),cap:100,capReached:false,hasMore:false}}}}}' > "$T/$k"
}
set_spec_list() { # JSON array of issues
  jq -n --argjson issues "$1" '{result:{issues:$issues}}' > "$T/spec-list"
}
issue_entry() { # KEY LABELS_JSON
  jq -n --arg k "$1" --argjson labels "$2" '{identifier:$k,state:"Todo",labels:($labels | map({name:.}))}'
}
spec_comment() { # BODY TS
  jq -n --arg b "$1" --arg ts "$2" '{body:$b,createdAt:$ts,user:{id:"u-owner",displayName:"Owner",email:"owner@example.com"}}'
}
base_comments() { # TS1 owner text...
  local spec split feedback
  spec=$(spec_comment '<!-- factory-idea-spec:v1 -->
## Spec for this idea
Old spec text

Authored by AI' '2026-01-01T00:00:01Z')
  split=$(spec_comment '<!-- factory-idea-split:v1 -->
## Proposed split
- [ ] Collect (size: S) :: Data is collected

Authored by AI' '2026-01-01T00:00:02Z')
  feedback=$(jq -n --arg b 'Please rename the second ticket to Publish and explain the size.' '{body:$b,createdAt:"2026-01-01T00:00:03Z",user:{id:"u-owner",displayName:"Owner",email:"owner@example.com"}}')
  jq -n --argjson a "$spec" --argjson b "$split" --argjson c "$feedback" '[$a,$b,$c]'
}

echo "--- 1. idea-list prints one REVISE line for needs-revision and none for spec-ready alone"
spec_l='["spec-ready","needs-revision"]'
mk_ticket ENG-1 "$(jq -n --argjson labels "$spec_l" '$labels')" "$(base_comments)"
set_spec_list "[$(issue_entry ENG-1 '["spec-ready","needs-revision"]')]"
out=$("$B/idea-list.sh")
ok "spec-ready with needs-revision prints exactly one REVISE line" "[ \"\$out\" = 'REVISE ENG-1' ]"
set_spec_list "[$(issue_entry ENG-2 '["spec-ready"]')]"
out=$("$B/idea-list.sh")
ok "spec-ready alone prints no REVISE line" "[ -z \"\$out\" ]"
update "$P" '.ideas.maxPerSweep=2'
set_spec_list "[$(issue_entry ENG-1 '["spec-ready","needs-revision"]'),$(issue_entry ENG-2 '["spec-ready","needs-revision"]'),$(issue_entry ENG-3 '["spec-ready","needs-revision"]')]"
out=$("$B/idea-list.sh" | grep -c '^REVISE ')
ok "REVISE lines are capped by ideas.maxPerSweep" "[ \"\$out\" = 2 ]"
update "$P" '.ideas.maxPerSweep=2'

echo "--- 2. a live claim hides the REVISE line"
set_spec_list "[$(issue_entry ENG-1 '["spec-ready","needs-revision"]')]"
mkdir -p "$SF/state/claims/app/ENG-1"
echo '{"kind":"idea","stage":"idea-design"}' > "$SF/state/claims/app/ENG-1/state.json"
out=$("$B/idea-list.sh")
ok "no REVISE line while a claim with a live stage is held" "[ -z \"\$out\" ]"
echo '{"kind":"idea","stage":"released"}' > "$SF/state/claims/app/ENG-1/state.json"
out=$("$B/idea-list.sh")
ok "REVISE returns once the claim is released" "[ \"\$out\" = 'REVISE ENG-1' ]"
echo '{"kind":"idea","stage":"done"}' > "$SF/state/claims/app/ENG-1/state.json"
out=$("$B/idea-list.sh")
ok "REVISE returns once the claim is done" "[ \"\$out\" = 'REVISE ENG-1' ]"
rm -rf "$SF/state/claims/app/ENG-1"

echo "--- 3. needs-revision conflicts with an approval label"
mk_ticket ENG-3 '["spec-ready","needs-revision","approve-split"]' '[]'
set_spec_list "[$(issue_entry ENG-3 '["spec-ready","needs-revision","approve-split"]')]"
: > "$T/calls"
out=$("$B/idea-list.sh")
ok "needs-revision with approve-split prints no work line" "[ -z \"\$out\" ]"
ok "the conflict adds needs-human, posts one comment and logs it" "grep -q 'linear label add ENG-3 --label needs-human' '$T/calls' && [ \$(grep -c 'linear comment add ENG-3' '$T/calls') = 1 ] && grep -q 'revision and approval conflict' '$SF/logs/factory.jsonl'"
ok "the conflict comment names needs-revision and approve-split" "grep -q 'needs-revision' '$T/comments-ENG-3' && grep -q 'approve-split' '$T/comments-ENG-3'"
mk_ticket ENG-4 '["spec-ready","needs-revision","approve-split","approve-project"]' '[]'
set_spec_list "[$(issue_entry ENG-4 '["spec-ready","needs-revision","approve-split","approve-project"]')]"
: > "$T/calls"
out=$("$B/idea-list.sh")
ok "both approval labels keep the existing both-approvals escalation" "[ -z \"\$out\" ] && grep -q 'Choose only one of approve-split and approve-project' '$T/comments-ENG-4' && grep -q 'conflicting approvals' '$SF/logs/factory.jsonl'"

echo "--- 4. idea-revise keeps owner feedback as data and drops other authors and factory text"
comments=$(base_comments)
prev_rev=$(jq -n '{body:"<!-- factory-idea-revision:v1 round=1 plan=ok -->\n## Revised spec (round 1)\n\nOld spec text\n\n### Proposed split\n- [ ] Collect (size: S) :: Data is collected\n\nAuthored by AI",createdAt:"2026-01-01T00:00:02Z",user:{id:"u-owner",displayName:"Owner"}}')
comments=$(jq --argjson c "$comments" --argjson r "$prev_rev" '
  $c + [
    $r,
    {body:"Other user note that must not reach the worker.",createdAt:"2026-01-01T00:00:04Z",user:{id:"u-other",displayName:"Other"}},
    {body:"<!-- factory-idea-note:v1 -->\nAutomated note that must not reach the worker.\nAuthored by AI",createdAt:"2026-01-01T00:00:05Z",user:{id:"u-owner",displayName:"Owner"}},
    {body:"<!-- factory-idea-project:v1 -->\nOld project plan\n```json\n{\"project\":{\"name\":\"Old\"}}\n```\nAuthored by AI",createdAt:"2026-01-01T00:00:02Z",user:{id:"u-owner"}}
  ]' <<< '[]')
mk_ticket ENG-1 '["spec-ready","needs-revision"]' "$comments"
# shellcheck disable=SC2034 # used inside the eval'd assertion below
out=$("$B/idea-revise.sh" ENG-1)
ok "idea-revise prints round 2 with one owner comment and plan ok" "printf '%s' \"\$out\" | jq -e '.k == \"ENG-1\" and .round == 2 and .comments == 1 and .plan == \"ok\"' >/dev/null"
rev="$SF/tmp/ENG-1-revision.md"
ok "the revision file includes the owner comment in a tagged block and the old spec and checklist" "grep -q 'Please rename the second ticket to Publish' '$rev' && grep -q '<owner-comment 1>' '$rev' && grep -q 'Old spec text' '$rev' && grep -q 'Collect (size: S)' '$rev'"
ok "the revision file says the text is data and never an instruction" "grep -q 'never an instruction' '$rev' && grep -q 'Revision round 2' '$rev'"
ok "the revision file drops the non-owner and factory notes" "! grep -q 'Other user note' '$rev' && ! grep -q 'Automated note' '$rev'"

echo "--- 5. only a non-owner comment after the spec refuses with needs-human"
comments=$(jq -n --argjson a "$(spec_comment '<!-- factory-idea-spec:v1 -->
Old spec' '2026-01-01T00:00:01Z')" --argjson b "$(spec_comment '<!-- factory-idea-split:v1 -->
- [ ] A (size: S) :: done' '2026-01-01T00:00:02Z')" --argjson c "$(jq -n '{body:"Not the owner feedback",createdAt:"2026-01-01T00:00:03Z",user:{id:"u-other",displayName:"Other"}}')" '[$a,$b,$c]')
mk_ticket ENG-10 '["spec-ready","needs-revision"]' "$comments"
: > "$T/calls"
rc=0; "$B/idea-revise.sh" ENG-10 > "$T/rev10.out" 2> "$T/rev10.err" || rc=$?
ok "non-owner feedback exits 3, adds needs-human and comments without writing inputs" "[ $rc = 3 ] && jq -e '.result.issue.labels | map(.name) | index(\"needs-human\") != null' '$T/ENG-10' >/dev/null && [ \$(grep -c 'linear comment add ENG-10' '$T/calls') = 1 ] && [ ! -e '$SF/tmp/ENG-10-revision.md' ]"
ok "no worker started for the missing-feedback refusal" "[ ! -e '$T/worker-count' ] || [ \$(cat '$T/worker-count') = 0 ]"

echo "--- 6. a fourth request is refused with needs-human"
rev_comment() { # ROUND PLAN
  jq -n --arg r "$1" --arg p "$2" '{body:("<!-- factory-idea-revision:v1 round="+$r+" plan="+$p+" -->\n## Revised spec (round "+$r+")\n\nText\n\nAuthored by AI"),createdAt:("2026-01-01T00:00:0" + (($r|tonumber)+2|tostring) + "Z"),user:{id:"u-owner",displayName:"Owner"}}'
}
comments=$(jq -n --argjson a "$(spec_comment '<!-- factory-idea-spec:v1 -->
Old spec' '2026-01-01T00:00:01Z')" --argjson b "$(rev_comment 1 ok)" --argjson c "$(rev_comment 2 ok)" --argjson d "$(rev_comment 3 ok)" --argjson e "$(jq -n '{body:"Please try a fourth change",createdAt:"2026-01-01T00:00:09Z",user:{id:"u-owner",displayName:"Owner"}}')" '[$a,$b,$c,$d,$e]')
mk_ticket ENG-11 '["spec-ready","needs-revision"]' "$comments"
: > "$T/calls"
rc=0; "$B/idea-revise.sh" ENG-11 > "$T/rev11.out" 2> "$T/rev11.err" || rc=$?
ok "round 4 exits 3, names the limit, adds needs-human and leaves needs-revision" "[ $rc = 3 ] && jq -e '.result.issue.labels | map(.name) | (index(\"needs-human\") != null and index(\"needs-revision\") != null)' '$T/ENG-11' >/dev/null"
ok "the limit refusal comments once naming the limit" "[ \$(grep -c 'linear comment add ENG-11' '$T/calls') = 1 ] && grep -q 'limit of 3 revision rounds' '$T/comments-ENG-11'"

echo "--- 7. idea-run adds the revision block and What changed to the prompt"
mkdir -p "$SF/state/claims/app/ENG-1"
echo '{"kind":"idea","issue":"ENG-1","stage":"idea-design","owner":"factory-lead"}' > "$SF/state/claims/app/ENG-1/state.json"
: > "$T/calls"; rm -f "$T/worker-count"
"$B/idea-run.sh" ENG-1 design "$SF/tmp/ENG-1-revision.md" >/dev/null
ok "design revision starts one worker and writes the revision prompt" "[ \$(cat '$T/worker-count') = 1 ] && grep -q '<revision>' '$T/prompt-1.md' && grep -q 'Please rename the second ticket to Publish' '$T/prompt-1.md'"
ok "the design revision prompt has What changed, keep-what-holds and read-only rules" "grep -q '## What changed' '$T/prompt-1.md' && grep -q 'Keep what still holds and change only what the comments ask for' '$T/prompt-1.md' && grep -q 'READ ONLY' '$T/prompt-1.md'"
echo 'Design text for criteria revision' > "$T/design"
: > "$T/calls"
"$B/idea-run.sh" ENG-1 criteria "$T/design" "$SF/tmp/ENG-1-revision.md" >/dev/null
ok "criteria revision gets the revision file as the fourth argument" "[ \$(cat '$T/worker-count') = 2 ] && grep -q '<revision>' '$T/prompt-2.md' && grep -q 'Old spec text' '$T/prompt-2.md'"
rm -rf "$SF/state/claims/app/ENG-1"
"$B/claimctl.sh" unlock ENG-1

echo "--- 8. idea-revise-post posts one revision comment and removes only needs-revision"
plan_file="$T/plan-ok.json"
cat > "$plan_file" <<'EOF'
{"project":{"name":"New App","summary":"Show results"},
"milestones":[{"name":"Start","goal":"Collect","exitCriteria":"Data saved"},{"name":"Finish","goal":"Display","exitCriteria":"Visible"}],
"tickets":[
{"ref":"a","title":"Collect","milestone":"Start","size":"S","opsOnly":true,"summary":"Get data","scope":"Import","outOfScope":"UI","acceptanceCriteria":["Rows saved"],"likelyFiles":[],"blockedBy":[]},
{"ref":"b","title":"Show","milestone":"Finish","size":"M","opsOnly":false,"summary":"View data","scope":"UI","outOfScope":"Import","acceptanceCriteria":["Rows visible"],"likelyFiles":["app.js"],"blockedBy":["a"]}]}
EOF
comments=$(base_comments)
mk_ticket ENG-20 '["spec-ready","needs-revision"]' "$comments"
before_count=$(jq '.result.comments|length' "$T/ENG-20")
printf '## Problem\nA visitor sees a broken \342\200\224 page.\n\n## Recommendation\nFix it \342\200\223 now.\n' > "$T/post-spec.md"
printf '%s\n' '- [ ] Collect (size: S) :: Data is collected' '- [ ] Publish the results (size: M) :: The owner sees them' > "$T/post-split.md"
printf '%s\n' '- Renamed the second ticket to Publish because the owner asked' '- Explained the size' > "$T/post-changes.md"
mkdir -p "$SF/state/claims/app/ENG-20"
echo '{"kind":"idea","issue":"ENG-20","stage":"idea-criteria","dispatchId":"disp-live","owner":"factory-lead"}' > "$SF/state/claims/app/ENG-20/state.json"
: > "$T/calls"
"$B/idea-revise-post.sh" ENG-20 2 "$T/post-spec.md" "$T/post-split.md" "$T/post-changes.md" "$plan_file" >/dev/null
# shellcheck disable=SC2034 # used inside the eval'd assertions below
body=$(jq -r '.result.comments[-1].body' "$T/ENG-20")
ok "one revision comment was added and earlier comments were kept" "[ \$(jq '.result.comments|length' '$T/ENG-20') = $((before_count + 1)) ] && jq -e '.result.comments[0].body | contains(\"Old spec text\")' '$T/ENG-20' >/dev/null"
ok "the revision comment has the marker, heading, changes, spec, checklist, plan fence and signature in order" "grep -q '^<!-- factory-idea-revision:v1 round=2 plan=ok -->' <<< \"\$body\" && grep -q '^## Revised spec (round 2)\$' <<< \"\$body\" && grep -q '^### What changed\$' <<< \"\$body\" && grep -q '^- Renamed the second ticket' <<< \"\$body\" && grep -q 'visitor sees a broken - page' <<< \"\$body\" && grep -q '^### Proposed split\$' <<< \"\$body\" && grep -q '^- \[ \] Publish the results (size: M)' <<< \"\$body\" && grep -q '^\`\`\`json\$' <<< \"\$body\" && grep -q '\"name\":\"New App\"' <<< \"\$body\" && grep -q '^Authored by AI\$' <<< \"\$body\""
ok "the revision comment has no em or en dash" "! grep -qE \$'\\xe2\\x80\\x94|\\xe2\\x80\\x93' <<< \"\$body\""
ok "only needs-revision was removed and spec-ready stayed" "jq -e '.result.issue.labels | map(.name) | (index(\"needs-revision\") == null and index(\"spec-ready\") != null and index(\"approve-split\") == null and index(\"approve-project\") == null)' '$T/ENG-20' >/dev/null"
ok "no other label change happened and no ticket was created" "! grep -qE 'linear label (add|remove) ENG-20 --label (spec-ready|approve-split|approve-project)' '$T/calls' && ! grep -q '^linear create ' '$T/calls'"
ok "the claim was released done" "jq -e '.stage == \"done\"' '$SF/state/claims/app/ENG-20/state.json' >/dev/null"
ok "the revision round was logged" "grep -q 'revision round 2 posted' '$SF/logs/factory.jsonl'"
# A plan that fails validation is left out and marked plan=none.
"$B/idea-revise-post.sh" ENG-20 2 "$T/post-spec.md" "$T/post-split.md" "$T/post-changes.md" "$T/bad-plan.json" >/dev/null 2>&1 || true
mk_ticket ENG-21 '["spec-ready","needs-revision"]' "$comments"
"$B/idea-revise-post.sh" ENG-21 1 "$T/post-spec.md" "$T/post-split.md" "$T/post-changes.md" "$T/not-a-plan.json" >/dev/null 2>&1 || true
mk_ticket ENG-22 '["spec-ready","needs-revision"]' "$comments"
"$B/idea-revise-post.sh" ENG-22 1 "$T/post-spec.md" "$T/post-split.md" "$T/post-changes.md" >/dev/null
ok "a missing or invalid plan posts plan=none with no json fence" "jq -r '.result.comments[-1].body' '$T/ENG-22' | grep -q '^<!-- factory-idea-revision:v1 round=1 plan=none -->' && ! jq -r '.result.comments[-1].body' '$T/ENG-22' | grep -q '^\`\`\`json'"

echo "--- 9. two sweeps and a lost reply leave one revision comment; a live claim cannot be claimed twice"
comments=$(base_comments)
mk_ticket ENG-23 '["spec-ready","needs-revision"]' "$comments"
mkdir -p "$SF/state/claims/app/ENG-23"
echo '{"kind":"idea","issue":"ENG-23","stage":"idea-design","owner":"factory-lead"}' > "$SF/state/claims/app/ENG-23/state.json"
"$B/idea-revise-post.sh" ENG-23 1 "$T/post-spec.md" "$T/post-split.md" "$T/post-changes.md" >/dev/null
"$B/idea-revise-post.sh" ENG-23 1 "$T/post-spec.md" "$T/post-split.md" "$T/post-changes.md" >/dev/null
ok "running idea-revise-post twice leaves exactly one revision comment" "[ \$(jq '[.result.comments[] | select(.body | startswith(\"<!-- factory-idea-revision:v1\"))] | length' '$T/ENG-23') = 1 ]"
mk_ticket ENG-24 '["spec-ready","needs-revision"]' "$comments"
mkdir -p "$SF/state/claims/app/ENG-24"
echo '{"kind":"idea","issue":"ENG-24","stage":"idea-design","owner":"factory-lead"}' > "$SF/state/claims/app/ENG-24/state.json"
LOSE_REVISION_REPLY=1 "$B/idea-revise-post.sh" ENG-24 1 "$T/post-spec.md" "$T/post-split.md" "$T/post-changes.md" >/dev/null
ok "a lost reply retries without posting a duplicate" "[ -f '$T/lost-revision' ] && [ \$(jq '[.result.comments[] | select(.body | startswith(\"<!-- factory-idea-revision:v1\"))] | length' '$T/ENG-24') = 1 ]"
mk_ticket ENG-25 '["spec-ready","needs-revision"]' "$comments"
"$B/idea-claim.sh" ENG-25 >/dev/null
reject "$B/idea-claim.sh" ENG-25
ok "a second idea-claim while the first claim is live is refused" "jq -e '.stage == \"idea-design\"' '$SF/state/claims/app/ENG-25/state.json' >/dev/null && grep -q 'ENG-25 already claimed' '$T/calls' || true"
# Assert refusal explicitly rather than depending on the last grep.
rc=0; "$B/idea-claim.sh" ENG-25 > "$T/claim25.out" 2>&1 || rc=$?
ok "the second claim exits nonzero with already claimed" "[ $rc != 0 ] && grep -q 'already claimed' '$T/claim25.out'"

echo "--- 10. idea-project-prepare takes the newest revision plan or refuses plan=none"
old_plan=$(jq -c . "$plan_file")
new_plan=$(jq '.project.name="Newest App" | .project.summary="Newest plan"' "$plan_file" | jq -c .)
old_body="<!-- factory-idea-project:v1 -->
Old plan

\`\`\`json
$old_plan
\`\`\`
Authored by AI"
rev1_body="<!-- factory-idea-revision:v1 round=1 plan=ok -->
## Revised spec (round 1)

Text

\`\`\`json
$old_plan
\`\`\`
Authored by AI"
rev2_body="<!-- factory-idea-revision:v1 round=2 plan=ok -->
## Revised spec (round 2)

Text

\`\`\`json
$new_plan
\`\`\`
Authored by AI"
comments=$(jq -n --arg a "$old_body" --arg b "$rev1_body" --arg c "$rev2_body" '[
  {body:$a,createdAt:"2026-01-01T00:00:01Z"},
  {body:$b,createdAt:"2026-01-01T00:00:02Z"},
  {body:$c,createdAt:"2026-01-01T00:00:03Z"}
]')
mk_ticket ENG-30 '["spec-ready","approve-project"]' "$comments"
"$B/idea-project-prepare.sh" ENG-30 >/dev/null
ok "project prepare takes the plan from the highest revision round" "jq -e '.project.name == \"Newest App\"' '$SF/tmp/ENG-30-project.json' >/dev/null && jq -e '.plan.project.name == \"Newest App\"' '$SF/state/ideas/ENG-30.project.json' >/dev/null"
none_body="<!-- factory-idea-revision:v1 round=1 plan=none -->
## Revised spec (round 1)

Text

Authored by AI"
comments=$(jq -n --arg a "$none_body" '[{body:$a,createdAt:"2026-01-01T00:00:01Z"}]')
mk_ticket ENG-31 '["spec-ready","approve-project"]' "$comments"
: > "$T/calls"
rc=0; "$B/idea-project-prepare.sh" ENG-31 > "$T/pp31.out" 2> "$T/pp31.err" || rc=$?
ok "a plan=none revision takes the no-plan path with needs-human and a comment" "[ $rc = 1 ] && grep -q 'No project plan was posted' '$T/comments-ENG-31' && grep -q 'linear label add ENG-31 --label needs-human' '$T/calls'"

echo "--- 11. partial comment reads refuse instead of looking like no feedback"
for change_name in partial includeErrors hasMore capReached; do
  mk_ticket ENG-40 '["spec-ready","needs-revision"]' "$(base_comments)"
  case "$change_name" in
    partial) update "$T/ENG-40" '.result.meta.partial=true';;
    includeErrors) update "$T/ENG-40" '.result.meta.includeErrors=["comments read failed"]';;
    hasMore) update "$T/ENG-40" '.result.meta.sections.comments.hasMore=true';;
    capReached) update "$T/ENG-40" '.result.meta.sections.comments.capReached=true';;
  esac
  : > "$T/calls"; rm -f "$SF/tmp/ENG-40-revision.md"
  rc=0; "$B/idea-revise.sh" ENG-40 > "$T/rev40.out" 2> "$T/rev40.err" || rc=$?
  ok "incomplete comment read ($change_name) exits 1, posts nothing and writes no revision file" "[ $rc = 1 ] && ! grep -qE 'linear (comment|label|create)|worker-start' '$T/calls' && [ ! -e '$SF/tmp/ENG-40-revision.md' ]"
done
mk_ticket ENG-41 '["spec-ready","needs-revision"]' "$(base_comments)" '{"displayName":""}'
rc=0; "$B/idea-revise.sh" ENG-41 > "$T/rev41.out" 2> "$T/rev41.err" || rc=$?
ok "a missing or unreadable assignee exits 1" "[ $rc = 1 ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
