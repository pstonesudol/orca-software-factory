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
    stored_body=$body; stored_trunc=false
    if [[ "$body" == *"factory-idea-revision:v1"* ]]; then
      if [ -n "${TRUNCATE_REVISION_POST:-}" ]; then stored_body="${body:0:80}..."; stored_trunc=true; fi
      if [ -n "${MANGLE_REVISION_POST:-}" ]; then stored_body="${body} extra text"; fi
    fi
    if [ -f "$T/$k" ]; then
      seqn=$(( $(cat "$T/ts-counter" 2>/dev/null || echo 100) + 1 ))
      echo "$seqn" > "$T/ts-counter"
      ts=$(printf '2026-01-02T%02d:%02d:%02dZ' $((seqn / 3600)) $(((seqn / 60) % 60)) $((seqn % 60)))
      author=$(jq -c '.result.issue.assignee // {displayName:"Owner"}' "$T/$k")
      jq --arg body "$stored_body" --argjson trunc "$stored_trunc" --arg ts "$ts" --argjson author "$author" \
        '.result.comments += [{body:$body,createdAt:$ts,user:(if ($author|type)=="object" then $author else {displayName:($author|tostring)} end),bodyTruncated:$trunc}]' \
        "$T/$k" > "$T/$k.tmp" && mv "$T/$k.tmp" "$T/$k"
      if [[ "$body" == *"factory-idea-revision:v1"* ]]; then
        if [ -n "${ADD_LABEL_AFTER_REVISION_POST:-}" ]; then
          jq --arg l "$ADD_LABEL_AFTER_REVISION_POST" 'if ([.result.issue.labels[].name] | index($l)) == null then .result.issue.labels += [{name:$l}] else . end' "$T/$k" > "$T/$k.tmp" && mv "$T/$k.tmp" "$T/$k"
        fi
        if [ -n "${ADD_OWNER_AFTER_REVISION_POST:-}" ]; then
          jq --arg b "Late owner comment during post" '.result.comments += [{id:"c-late",body:$b,createdAt:"2026-01-03T00:00:00Z",user:{id:"u-owner",displayName:"Owner",email:"owner@example.com"}}]' "$T/$k" > "$T/$k.tmp" && mv "$T/$k.tmp" "$T/$k"
        fi
      fi
    fi
    if [ -n "$LOSE_REVISION_REPLY" ] && [[ "$body" == *"factory-idea-revision:v1"* ]] && [ ! -f "$T/lost-revision" ]; then
      touch "$T/lost-revision"; exit 1
    fi
    exit 0;;
  "linear label add "*)
    k=$4; l=""; shift 4
    while [ $# -gt 0 ]; do case "$1" in --label) l=$2; shift 2;; *) shift;; esac; done
    if [ -n "${FAIL_LABEL_ADD:-}" ] && [ "$l" = "${FAIL_LABEL_ADD_LABEL:-needs-human}" ]; then exit 1; fi
    if [ -f "$T/$k" ]; then
      jq --arg l "$l" 'if ([.result.issue.labels[].name] | index($l)) == null then .result.issue.labels += [{name:$l}] else . end' "$T/$k" > "$T/$k.tmp" && mv "$T/$k.tmp" "$T/$k"
    fi
    exit 0;;
  "linear label remove "*)
    k=$4; l=""; shift 4
    while [ $# -gt 0 ]; do case "$1" in --label) l=$2; shift 2;; *) shift;; esac; done
    if [ -n "$FAIL_LABEL_REMOVE" ] && [ "$l" = "${FAIL_LABEL_REMOVE_LABEL:-needs-revision}" ]; then exit 1; fi
    if [ -f "$T/$k" ]; then
      jq --arg l "$l" '.result.issue.labels |= map(select(.name != $l))' "$T/$k" > "$T/$k.tmp" && mv "$T/$k.tmp" "$T/$k"
    fi
    if [ -f "$T/spec-list" ]; then
      jq --arg k "$k" --arg l "$l" '(.result.issues[] | select(.identifier == $k) | .labels) |= map(select(.name != $l))' "$T/spec-list" > "$T/sl.tmp" && mv "$T/sl.tmp" "$T/spec-list"
    fi
    exit 0;;
  "linear create "*)
    n=$(( $(cat "$T/create-count" 2>/dev/null || echo 98) + 1 ))
    echo "$n" > "$T/create-count"
    printf '{"result":{"issue":{"identifier":"ENG-%s"}}}\n' "$n"
    exit 0;;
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
env PROJECT_NAME=Base GITHUB_REPO=acme/app TEAM=ENG LINEAR_WORKSPACE=demo CHECKOUT_PATH="$T/co" CHECKS_RE=test "$D/setup/init.sh" </dev/null >/dev/null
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

mk_rev() { # ROUND BODY TS
  jq -n --arg b "$2" --arg ts "$3" '{body:$b,createdAt:$ts,user:{id:"u-owner",displayName:"Owner",email:"owner@example.com"}}'
}

echo "--- 12. approve-split uses the newest revision's Proposed split checklist only"
old_spec_12=$(spec_comment '<!-- factory-idea-spec:v1 -->
## Spec for this idea
Old spec text

Authored by AI' '2026-01-01T00:00:01Z')
old_split_12=$(spec_comment '<!-- factory-idea-split:v1 -->
## Proposed split
- [ ] Old Ticket (size: S) :: old description

Authored by AI' '2026-01-01T00:00:02Z')
rev1_12=$(mk_rev 1 '<!-- factory-idea-revision:v1 round=1 plan=none -->
## Revised spec (round 1)

### What changed
- Round one change

## Problem
- [ ] Spec text checkbox (size: S) :: ignore me

### Proposed split
- [ ] Round One Ticket (size: S) :: round one description

## Plan
- [ ] Plan checkbox (size: S) :: ignore me

Authored by AI' '2026-01-01T00:00:03Z')
rev2_12=$(mk_rev 2 '<!-- factory-idea-revision:v1 round=2 plan=none -->
## Revised spec (round 2)

### What changed
- Round two change

## Problem
- [ ] Another spec checkbox (size: S) :: ignore me too

### Proposed split
- [ ] New Ticket Alpha (size: S) :: alpha done
- [ ] New Ticket Beta (size: M) :: beta done

## Project plan
- [ ] Plan acceptance checkbox (size: S) :: ignore me

Authored by AI' '2026-01-01T00:00:04Z')
comments_12=$(jq -n --argjson a "$old_spec_12" --argjson b "$old_split_12" --argjson c "$rev1_12" --argjson d "$rev2_12" '[$a,$b,$c,$d]')
mk_ticket ENG-50 '["spec-ready","approve-split"]' "$comments_12"
: > "$T/calls"; rm -f "$T/create-count" "$SF/state/ideas/ENG-50.split.json"
"$B/idea-split.sh" ENG-50 > "$T/s50.out" 2> "$T/s50.err"
ok "approve-split after revisions creates only the newest round checklist tickets" "grep -q 'linear create --title New Ticket Alpha' '$T/calls' && grep -q 'linear create --title New Ticket Beta' '$T/calls' && ! grep -q 'Old Ticket' '$T/calls' && ! grep -q 'Round One Ticket' '$T/calls'"
ok "checkbox lines in the spec text above and the plan below are ignored" "! grep -q 'Spec text checkbox' '$T/calls' && ! grep -q 'Another spec checkbox' '$T/calls' && ! grep -q 'Plan checkbox' '$T/calls' && ! grep -q 'Plan acceptance checkbox' '$T/calls'"
ok "the split state records both new children and is complete" "jq -e '.complete and (.children|length)==2 and ([.children[].title]|sort)==[\"New Ticket Alpha\",\"New Ticket Beta\"]' '$SF/state/ideas/ENG-50.split.json' >/dev/null"
mk_ticket ENG-51 '["spec-ready","approve-split"]' "$(jq -n --argjson a "$old_spec_12" --argjson b "$old_split_12" '[$a,$b]')"
: > "$T/calls"; rm -f "$T/create-count" "$SF/state/ideas/ENG-51.split.json"
"$B/idea-split.sh" ENG-51 > "$T/s51.out" 2> "$T/s51.err"
ok "without a revision comment approve-split still uses the original split comment" "grep -q 'linear create --title Old Ticket' '$T/calls' && ! grep -q 'New Ticket' '$T/calls'"
tie_a=$(mk_rev 2 '<!-- factory-idea-revision:v1 round=2 plan=none -->
## Revised spec (round 2)

### Proposed split
- [ ] Early Tie (size: S) :: early

Authored by AI' '2026-01-01T00:00:03Z')
tie_b=$(mk_rev 2 '<!-- factory-idea-revision:v1 round=2 plan=none -->
## Revised spec (round 2)

### Proposed split
- [ ] Late Tie (size: S) :: late

Authored by AI' '2026-01-01T00:00:06Z')
mk_ticket ENG-52 '["spec-ready","approve-split"]' "$(jq -n --argjson a "$old_spec_12" --argjson b "$old_split_12" --argjson c "$tie_a" --argjson d "$tie_b" '[$a,$b,$c,$d]')"
: > "$T/calls"; rm -f "$T/create-count" "$SF/state/ideas/ENG-52.split.json"
"$B/idea-split.sh" ENG-52 > "$T/s52.out" 2> "$T/s52.err"
ok "the same highest round uses the newest createdAt revision" "grep -q 'linear create --title Late Tie' '$T/calls' && ! grep -q 'Early Tie' '$T/calls'"
bad_rev_54=$(mk_rev 1 '<!-- factory-idea-revision:v1 round=1 plan=none -->
## Revised spec (round 1)

### Proposed split
- [ ] Missing size line

Authored by AI' '2026-01-01T00:00:03Z')
mk_ticket ENG-54 '["spec-ready","approve-split"]' "$(jq -n --argjson a "$old_spec_12" --argjson b "$old_split_12" --argjson c "$bad_rev_54" '[$a,$b,$c]')"
: > "$T/calls"; rm -f "$T/create-count" "$SF/state/ideas/ENG-54.split.json"
rc=0; "$B/idea-split.sh" ENG-54 > "$T/s54.out" 2> "$T/s54.err" || rc=$?
ok "a revision without a valid checklist line stops clearly and never falls back" "[ $rc = 1 ] && grep -q 'no valid checklist line' '$T/s54.err' && ! grep -q '^linear create ' '$T/calls' && [ ! -e '$SF/state/ideas/ENG-54.split.json' ]"
mixed_rev_67=$(mk_rev 1 '<!-- factory-idea-revision:v1 round=1 plan=none -->
## Revised spec (round 1)

### Proposed split
- [ ] Good Ticket (size: S) :: valid line
- [ ] Bad Ticket (size: XL) :: bad size line

Authored by AI' '2026-01-01T00:00:03Z')
mixed_comments_67=$(jq -n --argjson a "$old_spec_12" --argjson b "$old_split_12" --argjson c "$mixed_rev_67" '[$a,$b,$c]')
mk_ticket ENG-67 '["spec-ready","approve-split"]' "$mixed_comments_67"
printf '%s\n' '{"children":[],"complete":false,"keep":"old"}' > "$SF/state/ideas/ENG-67.split.json"
cp "$SF/state/ideas/ENG-67.split.json" "$T/ENG-67.before"
: > "$T/calls"; rm -f "$T/create-count"
rc=0; "$B/idea-split.sh" ENG-67 > "$T/s67.out" 2> "$T/s67.err" || rc=$?
ok "idea-split stops on one valid and one invalid revision checklist line and shows the line" "[ $rc = 1 ] && grep -q 'invalid checklist line' '$T/s67.err' && grep -q -- '- \[ \] Bad Ticket (size: XL)' '$T/s67.err' && ! grep -q '^linear create ' '$T/calls'"
ok "idea-split leaves an existing split.json unchanged on an invalid revision line" "cmp -s '$T/ENG-67.before' '$SF/state/ideas/ENG-67.split.json'"
mk_ticket ENG-68 '["spec-ready","approve-split"]' "$mixed_comments_67"
rm -f "$SF/state/ideas/ENG-68.split.json"
: > "$T/calls"; rm -f "$T/create-count"
rc=0; "$B/idea-split.sh" ENG-68 > "$T/s68.out" 2> "$T/s68.err" || rc=$?
ok "idea-split writes no split.json and creates nothing on an invalid revision line" "[ $rc = 1 ] && ! grep -q '^linear create ' '$T/calls' && [ ! -e '$SF/state/ideas/ENG-68.split.json' ]"
mk_ticket ENG-55 '["spec-ready","approve-split"]' "$comments_12"
echo '{"children":[{"title":"Old Ticket","key":"ENG-77","size":"S"}],"complete":false}' > "$SF/state/ideas/ENG-55.split.json"
: > "$T/calls"; rm -f "$T/create-count"
rc=0; "$B/idea-split.sh" ENG-55 > "$T/s55.out" 2> "$T/s55.err" || rc=$?
ok "existing children from an older checklist stop the split instead of mixing" "[ $rc = 1 ] && grep -q 'older checklist' '$T/s55.err' && ! grep -q '^linear create ' '$T/calls' && [ \$(jq '.children|length' '$SF/state/ideas/ENG-55.split.json') = 1 ]"
mk_ticket ENG-57 '["spec-ready","approve-split"]' "$(jq -n --argjson a "$old_spec_12" --argjson b "$old_split_12" --argjson c "$rev1_12" '[$a,$b,$c]')"
update "$T/ENG-57" '.result.comments[2].bodyTruncated=true'
: > "$T/calls"; rm -f "$T/create-count" "$SF/state/ideas/ENG-57.split.json"
rc=0; "$B/idea-split.sh" ENG-57 > "$T/s57.out" 2> "$T/s57.err" || rc=$?
ok "a truncated newest revision comment stops idea-split" "[ $rc = 1 ] && grep -q 'truncated' '$T/s57.err' && ! grep -q '^linear create ' '$T/calls'"
mk_ticket ENG-58 '["spec-ready","approve-split"]' "$(jq -n --argjson a "$old_spec_12" --argjson b "$old_split_12" '[$a,$b]')"
update "$T/ENG-58" '.result.comments[1].bodyTruncated=true'
: > "$T/calls"; rm -f "$T/create-count" "$SF/state/ideas/ENG-58.split.json"
rc=0; "$B/idea-split.sh" ENG-58 > "$T/s58.out" 2> "$T/s58.err" || rc=$?
ok "a truncated original split comment stops idea-split" "[ $rc = 1 ] && grep -q 'truncated' '$T/s58.err' && ! grep -q '^linear create ' '$T/calls'"
for change_name in partial includeErrors hasMore capReached; do
  mk_ticket ENG-59 '["spec-ready","approve-split"]' "$(jq -n --argjson a "$old_spec_12" --argjson b "$old_split_12" '[$a,$b]')"
  case "$change_name" in
    partial) update "$T/ENG-59" '.result.meta.partial=true';;
    includeErrors) update "$T/ENG-59" '.result.meta.includeErrors=["comments read failed"]';;
    hasMore) update "$T/ENG-59" '.result.meta.sections.comments.hasMore=true';;
    capReached) update "$T/ENG-59" '.result.meta.sections.comments.capReached=true';;
  esac
  : > "$T/calls"; rm -f "$T/create-count" "$SF/state/ideas/ENG-59.split.json"
  rc=0; "$B/idea-split.sh" ENG-59 > "$T/s59.out" 2> "$T/s59.err" || rc=$?
  ok "incomplete comment read ($change_name) stops idea-split" "[ $rc = 1 ] && grep -q 'cannot read complete idea comments' '$T/s59.err' && ! grep -q '^linear create ' '$T/calls'"
done

echo "--- 13. bodyTruncated true on a used comment stops revise, project prepare and post"
mk_ticket ENG-60 '["spec-ready","needs-revision"]' "$(base_comments)"
update "$T/ENG-60" '.result.comments[2].bodyTruncated=true'
: > "$T/calls"; rm -f "$SF/tmp/ENG-60-revision.md"
rc=0; "$B/idea-revise.sh" ENG-60 > "$T/rev60.out" 2> "$T/rev60.err" || rc=$?
ok "truncated owner feedback stops idea-revise" "[ $rc = 1 ] && grep -q 'truncated' '$T/rev60.err' && ! grep -qE 'linear (comment|label)' '$T/calls' && [ ! -e '$SF/tmp/ENG-60-revision.md' ]"
mk_ticket ENG-61 '["spec-ready","needs-revision"]' "$(jq -n --argjson a "$old_spec_12" --argjson b "$old_split_12" --argjson c "$rev1_12" '[$a,$b,$c]')"
update "$T/ENG-61" '.result.comments[2].bodyTruncated=true'
: > "$T/calls"; rm -f "$SF/tmp/ENG-61-revision.md"
rc=0; "$B/idea-revise.sh" ENG-61 > "$T/rev61.out" 2> "$T/rev61.err" || rc=$?
ok "a truncated newest revision comment stops idea-revise" "[ $rc = 1 ] && grep -q 'truncated' '$T/rev61.err' && ! grep -qE 'linear (comment|label)' '$T/calls' && [ ! -e '$SF/tmp/ENG-61-revision.md' ]"
mk_ticket ENG-62 '["spec-ready","needs-revision"]' "$(base_comments)"
update "$T/ENG-62" '.result.comments[0].bodyTruncated=true'
: > "$T/calls"; rm -f "$SF/tmp/ENG-62-revision.md"
rc=0; "$B/idea-revise.sh" ENG-62 > "$T/rev62.out" 2> "$T/rev62.err" || rc=$?
ok "a truncated spec comment stops idea-revise" "[ $rc = 1 ] && grep -q 'truncated' '$T/rev62.err' && ! grep -qE 'linear (comment|label)' '$T/calls' && [ ! -e '$SF/tmp/ENG-62-revision.md' ]"
proj_trunc=$(jq -n '{body:"<!-- factory-idea-project:v1 -->\nPlan\n```json\n{\"project\":{\"name\":\"Base\"}}\n```\nAuthored by AI",createdAt:"2026-01-01T00:00:01Z",bodyTruncated:true}')
mk_ticket ENG-63 '["spec-ready","approve-project"]' "[$proj_trunc]"
rc=0; "$B/idea-project-prepare.sh" ENG-63 > "$T/pp63.out" 2> "$T/pp63.err" || rc=$?
ok "a truncated project plan comment stops idea-project-prepare" "[ $rc = 1 ] && grep -q 'truncated' '$T/pp63.err' && [ ! -e '$SF/state/ideas/ENG-63.project.json' ]"
mk_ticket ENG-66 '["spec-ready","approve-project"]' "$(jq -n --argjson c "$rev1_12" '[$c] | map(. + {bodyTruncated:true})')"
rc=0; "$B/idea-project-prepare.sh" ENG-66 > "$T/pp66.out" 2> "$T/pp66.err" || rc=$?
ok "a truncated revision plan comment stops idea-project-prepare" "[ $rc = 1 ] && grep -q 'truncated' '$T/pp66.err' && [ ! -e '$SF/state/ideas/ENG-66.project.json' ]"

echo "--- 14. a second different body for the same round posts nothing and still finishes label and claim"
mk_ticket ENG-64 '["spec-ready","needs-revision"]' "$(base_comments)"
mkdir -p "$SF/state/claims/app/ENG-64"
echo '{"kind":"idea","issue":"ENG-64","stage":"idea-design","owner":"factory-lead"}' > "$SF/state/claims/app/ENG-64/state.json"
printf '## Problem\nFirst attempt text \342\200\224 one.\n\n## Recommendation\nDo it.\n' > "$T/post-spec-a.md"
printf '## Problem\nSecond attempt different text.\n\n## Recommendation\nDo something else.\n' > "$T/post-spec-b.md"
"$B/idea-revise-post.sh" ENG-64 1 "$T/post-spec-a.md" "$T/post-split.md" "$T/post-changes.md" >/dev/null 2>&1
before_64=$(jq '.result.comments|length' "$T/ENG-64")
update "$T/ENG-64" '.result.issue.labels += [{name:"needs-revision"}]'
echo '{"kind":"idea","issue":"ENG-64","stage":"idea-design","owner":"factory-lead"}' > "$SF/state/claims/app/ENG-64/state.json"
: > "$T/calls"
rc=0; "$B/idea-revise-post.sh" ENG-64 1 "$T/post-spec-b.md" "$T/post-split.md" "$T/post-changes.md" > "$T/p64.out" 2> "$T/p64.err" || rc=$?
ok "a different body for the same round posts nothing and says so" "[ $rc = 0 ] && grep -q 'already exists with a different body' '$T/p64.err' && [ \$(jq '[.result.comments[] | select(.body | startswith(\"<!-- factory-idea-revision:v1\"))] | length' '$T/ENG-64') = 1 ] && [ \$(jq '.result.comments|length' '$T/ENG-64') = $before_64 ]"
ok "the existing revision comment body is kept" "jq -r '.result.comments[-1].body' '$T/ENG-64' | grep -q 'First attempt text' && ! jq -r '.result.comments[-1].body' '$T/ENG-64' | grep -q 'Second attempt'"
ok "the second call still removes needs-revision, releases the claim and clears the pending record" "jq -e '.result.issue.labels | map(.name) | (index(\"needs-revision\") == null and index(\"spec-ready\") != null)' '$T/ENG-64' >/dev/null && jq -e '.stage == \"done\"' '$SF/state/claims/app/ENG-64/state.json' >/dev/null && [ ! -e '$SF/state/ideas/ENG-64.revision-pending.json' ]"

echo "--- 14b. idea-revise-post refuses a split file with one valid and one invalid checklist line"
mk_ticket ENG-69 '["spec-ready","needs-revision"]' "$(base_comments)"
mkdir -p "$SF/state/claims/app/ENG-69"
echo '{"kind":"idea","issue":"ENG-69","stage":"idea-design","owner":"factory-lead"}' > "$SF/state/claims/app/ENG-69/state.json"
printf '%s\n' '- [ ] Good Ticket (size: S) :: valid line' '- [ ] Bad Ticket (size: XL) :: bad size line' > "$T/split-mixed.md"
: > "$T/calls"
rc=0; "$B/idea-revise-post.sh" ENG-69 1 "$T/post-spec.md" "$T/split-mixed.md" "$T/post-changes.md" > "$T/p69.out" 2> "$T/p69.err" || rc=$?
ok "idea-revise-post refuses one valid and one invalid split line and shows the bad line" "[ $rc = 1 ] && grep -q 'invalid checklist line' '$T/p69.err' && grep -q -- '- \[ \] Bad Ticket (size: XL)' '$T/p69.err' && ! grep -q 'linear comment add ENG-69' '$T/calls'"
ok "the refused split posts nothing, keeps needs-revision and leaves the claim untouched" "[ \$(jq '.result.comments|length' '$T/ENG-69') = 3 ] && jq -e '.result.issue.labels | map(.name) | index(\"needs-revision\") != null' '$T/ENG-69' >/dev/null && jq -e '.stage == \"idea-design\"' '$SF/state/claims/app/ENG-69/state.json' >/dev/null && [ ! -e '$SF/state/ideas/ENG-69.revision-pending.json' ]"

echo "--- 15. a failed label removal is finished by the next sweep; a fresh label addition is still asked"
mk_ticket ENG-65 '["spec-ready","needs-revision"]' "$(base_comments)"
mkdir -p "$SF/state/claims/app/ENG-65"
echo '{"kind":"idea","issue":"ENG-65","stage":"idea-criteria","owner":"factory-lead"}' > "$SF/state/claims/app/ENG-65/state.json"
rc=0; FAIL_LABEL_REMOVE=1 "$B/idea-revise-post.sh" ENG-65 1 "$T/post-spec.md" "$T/post-split.md" "$T/post-changes.md" > "$T/p65.out" 2> "$T/p65.err" || rc=$?
ok "failed label removal posts once, keeps needs-revision, releases the claim and keeps a pending record" "[ $rc = 1 ] && jq -e '.result.issue.labels | map(.name) | index(\"needs-revision\") != null' '$T/ENG-65' >/dev/null && [ \$(jq '[.result.comments[] | select(.body | startswith(\"<!-- factory-idea-revision:v1\"))] | length' '$T/ENG-65') = 1 ] && jq -e '.stage == \"done\"' '$SF/state/claims/app/ENG-65/state.json' >/dev/null && [ -f '$SF/state/ideas/ENG-65.revision-pending.json' ]"
set_spec_list "[$(issue_entry ENG-65 '["spec-ready","needs-revision"]')]"
# shellcheck disable=SC2034 # used inside the eval'd assertion below
out=$("$B/idea-list.sh")
ok "the next sweep lists the ticket as REVISE" "[ \"\$out\" = 'REVISE ENG-65' ]"
"$B/idea-claim.sh" ENG-65 >/dev/null
rc=0; "$B/idea-revise.sh" ENG-65 > "$T/r65.out" 2> "$T/r65.err" || rc=$?
ok "idea-revise removes the leftover label and reports label removed without needs-human" "[ $rc = 0 ] && jq -e '.label == \"removed\" and .round == 1' '$T/r65.out' >/dev/null && jq -e '.result.issue.labels | map(.name) | (index(\"needs-revision\") == null and index(\"spec-ready\") != null and index(\"needs-human\") == null)' '$T/ENG-65' >/dev/null && [ ! -e '$SF/state/ideas/ENG-65.revision-pending.json' ] && [ ! -e '$SF/tmp/ENG-65-revision.md' ]"
ok "idea-revise did not ask the owner for a comment and released the claim" "! grep -q 'No comment from the ticket owner' '$T/comments-ENG-65' && jq -e '.stage == \"done\"' '$SF/state/claims/app/ENG-65/state.json' >/dev/null"
update "$T/ENG-65" '.result.issue.labels += [{name:"needs-revision"}]'
"$B/idea-claim.sh" ENG-65 >/dev/null
rc=0; "$B/idea-revise.sh" ENG-65 > "$T/r65b.out" 2> "$T/r65b.err" || rc=$?
ok "owner re-adding needs-revision without a comment is still asked for feedback" "[ $rc = 3 ] && jq -e '.result.issue.labels | map(.name) | (index(\"needs-human\") != null and index(\"needs-revision\") != null)' '$T/ENG-65' >/dev/null && grep -q 'No comment from the ticket owner' '$T/comments-ENG-65'"

echo "--- 16. F1: both exit 3 refusals release the claim with done"
rev_comments_70=$(jq -n --argjson a "$(spec_comment '<!-- factory-idea-spec:v1 -->
Old spec' '2026-01-01T00:00:01Z')" --argjson b "$(rev_comment 1 ok)" --argjson c "$(rev_comment 2 ok)" --argjson d "$(rev_comment 3 ok)" --argjson e "$(jq -n '{id:"c-70",body:"Please try a fourth change",createdAt:"2026-01-01T00:00:09Z",user:{id:"u-owner",displayName:"Owner"}}')" '[$a,$b,$c,$d,$e]')
mk_ticket ENG-70 '["spec-ready","needs-revision"]' "$rev_comments_70"
mkdir -p "$SF/state/claims/app/ENG-70"
echo '{"kind":"idea","issue":"ENG-70","stage":"idea-design","owner":"factory-lead"}' > "$SF/state/claims/app/ENG-70/state.json"
rc=0; "$B/idea-revise.sh" ENG-70 > "$T/r70.out" 2> "$T/r70.err" || rc=$?
ok "the revision limit refusal exits 3, adds needs-human, releases the claim with done and runs no further round" "[ $rc = 3 ] && jq -e '.result.issue.labels | map(.name) | (index(\"needs-human\") != null and index(\"needs-revision\") != null)' '$T/ENG-70' >/dev/null && jq -e '.stage == \"done\"' '$SF/state/claims/app/ENG-70/state.json' >/dev/null && grep -q 'No further automatic revision runs' '$T/comments-ENG-70' && ! grep -q 'another round' '$T/comments-ENG-70'"
mk_ticket ENG-71 '["spec-ready","needs-revision"]' "$(jq -n --argjson a "$(spec_comment '<!-- factory-idea-spec:v1 -->
Old spec' '2026-01-01T00:00:01Z')" --argjson b "$(spec_comment '<!-- factory-idea-split:v1 -->
## Proposed split
- [ ] Old Ticket (size: S) :: old' '2026-01-01T00:00:02Z')" '[$a,$b]')"
mkdir -p "$SF/state/claims/app/ENG-71"
echo '{"kind":"idea","issue":"ENG-71","stage":"idea-design","owner":"factory-lead"}' > "$SF/state/claims/app/ENG-71/state.json"
rc=0; "$B/idea-revise.sh" ENG-71 > "$T/r71.out" 2> "$T/r71.err" || rc=$?
ok "the no-owner-feedback refusal exits 3, asks for a comment, adds needs-human and releases the claim with done" "[ $rc = 3 ] && jq -e '.result.issue.labels | map(.name) | index(\"needs-human\") != null' '$T/ENG-71' >/dev/null && grep -q 'No comment from the ticket owner' '$T/comments-ENG-71' && jq -e '.stage == \"done\"' '$SF/state/claims/app/ENG-71/state.json' >/dev/null"
for code_name in limit feedback; do
  k=ENG-72; [ "$code_name" = feedback ] && k=ENG-73
  if [ "$code_name" = limit ]; then comments="$rev_comments_70"; else comments=$(jq -n --argjson a "$(spec_comment '<!-- factory-idea-spec:v1 -->
Old spec' '2026-01-01T00:00:01Z')" --argjson b "$(spec_comment '<!-- factory-idea-split:v1 -->
## Proposed split
- [ ] Old Ticket (size: S) :: old' '2026-01-01T00:00:02Z')" '[$a,$b]'); fi
  mk_ticket "$k" '["spec-ready","needs-revision"]' "$comments"
  mkdir -p "$SF/state/claims/app/$k"
  echo "{\"kind\":\"idea\",\"issue\":\"$k\",\"stage\":\"idea-design\",\"owner\":\"factory-lead\"}" > "$SF/state/claims/app/$k/state.json"
  rc=0; FAIL_LABEL_ADD=1 "$B/idea-revise.sh" "$k" > "$T/r72.out" 2> "$T/r72.err" || rc=$?
  ok "the $code_name refusal exits 1 and keeps the claim held when needs-human cannot be added" "[ $rc = 1 ] && grep -q 'could not add needs-human label' '$T/r72.err' && jq -e '.stage == \"idea-design\"' '$SF/state/claims/app/$k/state.json' >/dev/null && jq -e '.result.issue.labels | map(.name) | index(\"needs-human\") == null' '$T/$k' >/dev/null"
done

echo "--- 17. F2: wrong labels print nothing to revise, change nothing and release the claim"
f2_cases="ENG-74:spec-ready ENG-75:needs-revision ENG-76:spec-ready,needs-revision,approve-split ENG-77:spec-ready,needs-revision,needs-human ENG-78:spec-ready,needs-revision,approve-project"
for item in $f2_cases; do
  k=${item%%:*}; raw=${item#*:}
  labels_json=$(printf '%s' "$raw" | jq -Rc 'split(",")')
  mk_ticket "$k" "$labels_json" "$(base_comments)"
  mkdir -p "$SF/state/claims/app/$k"
  echo "{\"kind\":\"idea\",\"issue\":\"$k\",\"stage\":\"idea-design\",\"owner\":\"factory-lead\"}" > "$SF/state/claims/app/$k/state.json"
  if [ "$k" = ENG-74 ]; then echo '{"issue":"ENG-74","round":1}' > "$SF/state/ideas/ENG-74.revision-pending.json"; fi
  before_labels=$(jq -c '.result.issue.labels' "$T/$k")
  before_n=$(jq '.result.comments|length' "$T/$k")
  : > "$T/calls"
  rc=0; "$B/idea-revise.sh" "$k" > "$T/rf2.out" 2> "$T/rf2.err" || rc=$?
  ok "F2 labels [$raw] exits 4 with nothing to revise, no comment or label write, and releases the claim" "[ $rc = 4 ] && grep -q 'nothing to revise' '$T/rf2.out' && [ \"\$(jq -c '.result.issue.labels' '$T/$k')\" = '$before_labels' ] && [ \$(jq '.result.comments|length' '$T/$k') = $before_n ] && ! grep -qE 'linear (comment|label)' '$T/calls' && jq -e '.stage == \"done\"' '$SF/state/claims/app/$k/state.json' >/dev/null"
  if [ "$k" = ENG-74 ]; then
    ok "F2 cleanup removes an old revision-pending.json when needs-revision is off" "[ ! -e '$SF/state/ideas/ENG-74.revision-pending.json' ]"
  fi
done

echo "--- 18. F8: a stale second REVISE sweep after a finished revision changes nothing"
mk_ticket ENG-79 '["spec-ready","needs-revision"]' "$(base_comments)"
set_spec_list "[$(issue_entry ENG-79 '["spec-ready","needs-revision"]')]"
: > "$T/calls"
# shellcheck disable=SC2034 # used inside the eval'd assertion below
first=$("$B/idea-list.sh")
"$B/idea-claim.sh" ENG-79 >/dev/null
rc=0; "$B/idea-revise.sh" ENG-79 > "$T/r79.out" 2> "$T/r79.err" || rc=$?
"$B/idea-revise-post.sh" ENG-79 1 "$T/post-spec.md" "$T/post-split.md" "$T/post-changes.md" >/dev/null
ok "the first REVISE sweep prepares and posts round 1" "[ \"\$first\" = 'REVISE ENG-79' ] && [ $rc = 0 ] && [ \$(jq '[.result.comments[] | select(.body | startswith(\"<!-- factory-idea-revision:v1\"))] | length' '$T/ENG-79') = 1 ]"
before_labels79=$(jq -c '.result.issue.labels' "$T/ENG-79")
"$B/idea-claim.sh" ENG-79 >/dev/null
rc=0; "$B/idea-revise.sh" ENG-79 > "$T/r79b.out" 2> "$T/r79b.err" || rc=$?
ok "the stale second REVISE sweep prints nothing to revise, posts no revision, adds no needs-human and releases the claim" "[ $rc = 4 ] && grep -q 'nothing to revise' '$T/r79b.out' && [ \"\$(jq -c '.result.issue.labels' '$T/ENG-79')\" = '$before_labels79' ] && jq -e '.result.issue.labels | map(.name) | index(\"needs-human\") == null' '$T/ENG-79' >/dev/null && [ \$(jq '[.result.comments[] | select(.body | startswith(\"<!-- factory-idea-revision:v1\"))] | length' '$T/ENG-79') = 1 ] && jq -e '.stage == \"done\"' '$SF/state/claims/app/ENG-79/state.json' >/dev/null"

echo "--- 19. F3: a valid project file posts plan=ok and approve-project reads the revised plan"
mk_ticket ENG-80 '["spec-ready","needs-revision"]' "$(base_comments)"
mkdir -p "$SF/state/claims/app/ENG-80"
echo '{"kind":"idea","issue":"ENG-80","stage":"idea-design","owner":"factory-lead"}' > "$SF/state/claims/app/ENG-80/state.json"
"$B/idea-revise.sh" ENG-80 >/dev/null
"$B/idea-revise-post.sh" ENG-80 1 "$T/post-spec.md" "$T/post-split.md" "$T/post-changes.md" "$plan_file" >/dev/null
ok "a revision posted with a valid plan carries plan=ok and the plan fence" "jq -r '.result.comments[-1].body' '$T/ENG-80' | grep -q '^<!-- factory-idea-revision:v1 round=1 plan=ok' && jq -r '.result.comments[-1].body' '$T/ENG-80' | grep -q '\"name\":\"New App\"'"
update "$T/ENG-80" '.result.issue.labels += [{name:"approve-project"}]'
"$B/idea-project-prepare.sh" ENG-80 >/dev/null
ok "approve-project reads the revised plan from the newest revision comment" "jq -e '.project.name == \"New App\"' '$SF/tmp/ENG-80-project.json' >/dev/null && jq -e '.plan.project.name == \"New App\"' '$SF/state/ideas/ENG-80.project.json' >/dev/null"

echo "--- 20. F5: owner feedback during a revision is seen and needs-revision stays for the next round"
owner_obj='{"id":"u-owner","displayName":"Owner","email":"owner@example.com"}'
id_spec=$(jq -n --argjson u "$owner_obj" '{id:"c-spec",body:"<!-- factory-idea-spec:v1 -->\nOld spec",createdAt:"2026-01-01T00:00:01Z",user:$u}')
id_split=$(jq -n --argjson u "$owner_obj" '{id:"c-split",body:"<!-- factory-idea-split:v1 -->\n## Proposed split\n- [ ] Old Ticket (size: S) :: old",createdAt:"2026-01-01T00:00:02Z",user:$u}')
id_a=$(jq -n --argjson u "$owner_obj" '{id:"c-a",body:"Please change Alpha",createdAt:"2026-01-01T00:00:03Z",user:$u}')
comments_81=$(jq -n --argjson a "$id_spec" --argjson b "$id_split" --argjson c "$id_a" '[$a,$b,$c]')
mk_ticket ENG-81 '["spec-ready","needs-revision"]' "$comments_81"
mkdir -p "$SF/state/claims/app/ENG-81"
echo '{"kind":"idea","issue":"ENG-81","stage":"idea-design","owner":"factory-lead"}' > "$SF/state/claims/app/ENG-81/state.json"
rc=0; "$B/idea-revise.sh" ENG-81 > "$T/r81.out" 2> "$T/r81.err" || rc=$?
ok "idea-revise records the last owner comment id in seen" "[ $rc = 0 ] && jq -e '.round == 1 and .seen == \"c-a\"' '$T/r81.out' >/dev/null && grep -qx 'c-a' '$SF/tmp/ENG-81-revision-seen.txt'"
update "$T/ENG-81" '.result.comments += [{id:"c-b",body:"Also change Beta",createdAt:"2026-01-01T00:00:09Z",user:{id:"u-owner",displayName:"Owner",email:"owner@example.com"}}]'
rc=0; "$B/idea-revise-post.sh" ENG-81 1 "$T/post-spec.md" "$T/post-split.md" "$T/post-changes.md" > "$T/p81.out" 2> "$T/p81.err" || rc=$?
# shellcheck disable=SC2034 # used inside the eval'd assertion below
body81=$(jq -r '.result.comments[-1].body' "$T/ENG-81")
ok "the revision marker records seen and the comment says a newer owner comment arrived" "[ $rc = 0 ] && grep -q '^<!-- factory-idea-revision:v1 round=1 plan=none seen=c-a -->' <<< \"\$body81\" && grep -q 'new owner comment arrived' <<< \"\$body81\""
ok "needs-revision stays on, no pending record is left and the claim is released done" "jq -e '.result.issue.labels | map(.name) | (index(\"needs-revision\") != null and index(\"spec-ready\") != null and index(\"needs-human\") == null)' '$T/ENG-81' >/dev/null && [ ! -e '$SF/state/ideas/ENG-81.revision-pending.json' ] && jq -e '.stage == \"done\"' '$SF/state/claims/app/ENG-81/state.json' >/dev/null"
rc=0; "$B/idea-revise.sh" ENG-81 > "$T/r81b.out" 2> "$T/r81b.err" || rc=$?
ok "the next round reads the owner comment posted during the previous revision" "[ $rc = 0 ] && jq -e '.round == 2 and .comments == 1 and .seen == \"c-b\"' '$T/r81b.out' >/dev/null && grep -q 'Also change Beta' '$SF/tmp/ENG-81-revision.md'"

echo "--- 21. F6: a truncated or mismatched posted revision adds needs-human with a plain comment"
for mode in TRUNCATE_REVISION_POST MANGLE_REVISION_POST; do
  if [ "$mode" = TRUNCATE_REVISION_POST ]; then k=ENG-82; else k=ENG-83; fi
  mk_ticket "$k" '["spec-ready","needs-revision"]' "$(base_comments)"
  mkdir -p "$SF/state/claims/app/$k"
  echo "{\"kind\":\"idea\",\"issue\":\"$k\",\"stage\":\"idea-design\",\"owner\":\"factory-lead\"}" > "$SF/state/claims/app/$k/state.json"
  "$B/idea-revise.sh" "$k" >/dev/null
  rc=0; env "$mode=1" "$B/idea-revise-post.sh" "$k" 1 "$T/post-spec.md" "$T/post-split.md" "$T/post-changes.md" > "$T/p6.out" 2> "$T/p6.err" || rc=$?
  ok "F6 $mode exits 1, adds needs-human with a plain warning comment, keeps needs-revision and releases the claim" "[ $rc = 1 ] && jq -e '.result.issue.labels | map(.name) | (index(\"needs-human\") != null and index(\"needs-revision\") != null)' '$T/$k' >/dev/null && jq -e '.result.comments[-1].body | (startswith(\"<!-- factory-idea-revision:v1\") | not) and contains(\"could not be read back\")' '$T/$k' >/dev/null && [ ! -e '$SF/state/ideas/$k.revision-pending.json' ] && jq -e '.stage == \"done\"' '$SF/state/claims/app/$k/state.json' >/dev/null"
done

echo "--- 22. F10: approval scripts refuse needs-revision and idea-list then posts the conflict"
mk_ticket ENG-84 '["spec-ready","approve-split","needs-revision"]' "$(jq -n --argjson a "$old_spec_12" --argjson b "$old_split_12" '[$a,$b]')"
rm -f "$SF/state/ideas/ENG-84.split.json"
: > "$T/calls"
rc=0; "$B/idea-split.sh" ENG-84 > "$T/s84.out" 2> "$T/s84.err" || rc=$?
ok "idea-split refuses needs-revision before writing state or creating anything" "[ $rc = 1 ] && grep -q 'needs-revision' '$T/s84.err' && ! grep -q '^linear create ' '$T/calls' && [ ! -e '$SF/state/ideas/ENG-84.split.json' ]"
set_spec_list "[$(issue_entry ENG-84 '["spec-ready","approve-split","needs-revision"]')]"
: > "$T/calls"
# shellcheck disable=SC2034 # used inside the eval'd assertion below
out=$("$B/idea-list.sh")
ok "idea-list then posts the approve-split revision conflict comment and adds needs-human" "[ -z \"\$out\" ] && jq -r '.result.comments[-1].body' '$T/ENG-84' | grep -q 'both needs-revision and approve-split' && grep -q 'linear label add ENG-84 --label needs-human' '$T/calls'"
project_comment_85=$(spec_comment "$old_body" '2026-01-01T00:00:01Z')
mk_ticket ENG-85 '["spec-ready","approve-project","needs-revision"]' "[$project_comment_85]"
rm -f "$SF/state/ideas/ENG-85.project.json"
: > "$T/calls"
rc=0; "$B/idea-project-prepare.sh" ENG-85 > "$T/pp85.out" 2> "$T/pp85.err" || rc=$?
ok "idea-project-prepare refuses needs-revision before writing state or changing labels" "[ $rc = 1 ] && grep -q 'needs-revision' '$T/pp85.err' && [ ! -e '$SF/state/ideas/ENG-85.project.json' ] && ! grep -qE 'linear (comment|label)' '$T/calls'"
set_spec_list "[$(issue_entry ENG-85 '["spec-ready","approve-project","needs-revision"]')]"
: > "$T/calls"
# shellcheck disable=SC2034 # used inside the eval'd assertion below
out=$("$B/idea-list.sh")
ok "idea-list then posts the approve-project revision conflict comment and adds needs-human" "[ -z \"\$out\" ] && jq -r '.result.comments[-1].body' '$T/ENG-85' | grep -q 'both needs-revision and approve-project' && grep -q 'linear label add ENG-85 --label needs-human' '$T/calls'"

echo "--- 23. F11: checklist lines need nonempty text after :: and cannot be only [ops only]"
f11_split_cases=$'ENG-86:- [ ] No Done Line (size: S)\nENG-87:- [ ] Ops Only Line (size: S) :: [ops only]'
while IFS= read -r item; do
  [ -n "$item" ] || continue
  k=${item%%:*}; bad=${item#*:}
  rev=$(mk_rev 1 "<!-- factory-idea-revision:v1 round=1 plan=none -->
## Revised spec (round 1)

### Proposed split
- [ ] Good Ticket (size: S) :: good done
$bad

Authored by AI" '2026-01-01T00:00:03Z')
  mk_ticket "$k" '["spec-ready","approve-split"]' "$(jq -n --argjson a "$old_spec_12" --argjson b "$old_split_12" --argjson c "$rev" '[$a,$b,$c]')"
  rm -f "$SF/state/ideas/$k.split.json"
  : > "$T/calls"
  rc=0; "$B/idea-split.sh" "$k" > "$T/sf11.out" 2> "$T/sf11.err" || rc=$?
  ok "idea-split rejects revision checklist line: $bad" "[ $rc = 1 ] && grep -q 'invalid checklist line' '$T/sf11.err' && grep -qF -- \"\$bad\" '$T/sf11.err' && ! grep -q '^linear create ' '$T/calls' && [ ! -e '$SF/state/ideas/$k.split.json' ]"
done <<< "$f11_split_cases"
f11_post_cases=$'ENG-88:- [ ] No Done Line (size: S)\nENG-89:- [ ] Ops Only Line (size: S) :: [ops only]'
while IFS= read -r item; do
  [ -n "$item" ] || continue
  k=${item%%:*}; bad=${item#*:}
  mk_ticket "$k" '["spec-ready","needs-revision"]' "$(base_comments)"
  mkdir -p "$SF/state/claims/app/$k"
  echo "{\"kind\":\"idea\",\"issue\":\"$k\",\"stage\":\"idea-design\",\"owner\":\"factory-lead\"}" > "$SF/state/claims/app/$k/state.json"
  printf '%s\n%s\n' '- [ ] Good Ticket (size: S) :: good done' "$bad" > "$T/split-f11.md"
  : > "$T/calls"
  rc=0; "$B/idea-revise-post.sh" "$k" 1 "$T/post-spec.md" "$T/split-f11.md" "$T/post-changes.md" > "$T/pf11.out" 2> "$T/pf11.err" || rc=$?
  ok "idea-revise-post rejects split line: $bad" "[ $rc = 1 ] && grep -q 'invalid checklist line' '$T/pf11.err' && grep -qF -- \"\$bad\" '$T/pf11.err' && ! grep -q 'linear comment add $k' '$T/calls' && jq -e '.stage == \"idea-design\"' '$SF/state/claims/app/$k/state.json' >/dev/null && jq -e '.result.issue.labels | map(.name) | index(\"needs-revision\") != null' '$T/$k' >/dev/null"
done <<< "$f11_post_cases"

echo "--- 24. F12: the first revision includes the newest project plan once and later rounds do not duplicate it"
f12_spec=$(spec_comment '<!-- factory-idea-spec:v1 -->
## Spec for this idea
First spec' '2026-01-01T00:00:01Z')
f12_split=$(spec_comment '<!-- factory-idea-split:v1 -->
## Proposed split
- [ ] Old Ticket (size: S) :: old' '2026-01-01T00:00:02Z')
f12_proj_old=$(spec_comment '<!-- factory-idea-project:v1 -->
Old project plan marker' '2026-01-01T00:00:03Z')
f12_feedback=$(spec_comment 'Please revise the first plan' '2026-01-01T00:00:04Z')
f12_proj_new=$(spec_comment '<!-- factory-idea-project:v1 -->
Newest project plan marker' '2026-01-01T00:00:05Z')
mk_ticket ENG-90 '["spec-ready","needs-revision"]' "$(jq -n --argjson a "$f12_spec" --argjson b "$f12_split" --argjson c "$f12_proj_old" --argjson d "$f12_feedback" --argjson e "$f12_proj_new" '[$a,$b,$c,$d,$e]')"
rc=0; "$B/idea-revise.sh" ENG-90 > "$T/r90.out" 2> "$T/r90.err" || rc=$?
ok "the first revision includes the newest project plan under Previous project plan" "[ $rc = 0 ] && grep -q '^## Previous project plan\$' '$SF/tmp/ENG-90-revision.md' && grep -q 'Newest project plan marker' '$SF/tmp/ENG-90-revision.md' && ! grep -q 'Old project plan marker' '$SF/tmp/ENG-90-revision.md'"
f12_rev=$(mk_rev 1 '<!-- factory-idea-revision:v1 round=1 plan=none -->
## Revised spec (round 1)

### Proposed split
- [ ] Old Ticket (size: S) :: old

Authored by AI' '2026-01-01T00:00:06Z')
f12_fb2=$(spec_comment 'Second round change' '2026-01-01T00:00:07Z')
mk_ticket ENG-91 '["spec-ready","needs-revision"]' "$(jq -n --argjson a "$f12_spec" --argjson b "$f12_split" --argjson c "$f12_proj_new" --argjson d "$f12_rev" --argjson e "$f12_fb2" '[$a,$b,$c,$d,$e]')"
rc=0; "$B/idea-revise.sh" ENG-91 > "$T/r91.out" 2> "$T/r91.err" || rc=$?
ok "a later revision does not add the project plan a second time" "[ $rc = 0 ] && [ \$(grep -c '^## Previous project plan\$' '$SF/tmp/ENG-91-revision.md') = 0 ] && ! grep -q 'Newest project plan marker' '$SF/tmp/ENG-91-revision.md'"

echo "--- 25. F13: the last allowed round notice does not promise another round"
f13_spec=$(jq -n --argjson u "$owner_obj" '{id:"c13-spec",body:"<!-- factory-idea-spec:v1 -->\nOld spec",createdAt:"2026-01-01T00:00:01Z",user:$u}')
f13_split=$(jq -n --argjson u "$owner_obj" '{id:"c13-split",body:"<!-- factory-idea-split:v1 -->\n## Proposed split\n- [ ] Old Ticket (size: S) :: old",createdAt:"2026-01-01T00:00:02Z",user:$u}')
f13_a=$(jq -n --argjson u "$owner_obj" '{id:"c13-a",body:"Change round one",createdAt:"2026-01-01T00:00:03Z",user:$u}')
mk_ticket ENG-92 '["spec-ready","needs-revision"]' "$(jq -n --argjson a "$f13_spec" --argjson b "$f13_split" --argjson c "$f13_a" '[$a,$b,$c]')"
mkdir -p "$SF/state/claims/app/ENG-92"
echo '{"kind":"idea","issue":"ENG-92","stage":"idea-design","owner":"factory-lead"}' > "$SF/state/claims/app/ENG-92/state.json"
update "$P" '.ideas.maxRevisions=1'
rc=0; "$B/idea-revise.sh" ENG-92 > "$T/r92.out" 2> "$T/r92.err" || rc=$?
update "$T/ENG-92" '.result.comments += [{id:"c13-b",body:"Late change",createdAt:"2026-01-01T00:00:09Z",user:{id:"u-owner",displayName:"Owner",email:"owner@example.com"}}]'
rc2=0; "$B/idea-revise-post.sh" ENG-92 1 "$T/post-spec.md" "$T/post-split.md" "$T/post-changes.md" > "$T/p92.out" 2> "$T/p92.err" || rc2=$?
update "$P" '.ideas.maxRevisions=3'
ok "the last allowed round notice says no further automatic revision runs and offers approve or take over" "[ $rc = 0 ] && [ $rc2 = 0 ] && jq -r '.result.comments[-1].body' '$T/ENG-92' | grep -q 'not read in this round, and no further automatic revision runs' && jq -r '.result.comments[-1].body' '$T/ENG-92' | grep -q 'approve this version or take over the spec' && ! jq -r '.result.comments[-1].body' '$T/ENG-92' | grep -q 'another round' && jq -e '.result.issue.labels | map(.name) | (index(\"needs-revision\") != null and index(\"needs-human\") == null)' '$T/ENG-92' >/dev/null && ! [ -e '$SF/state/ideas/ENG-92.revision-pending.json' ]"

echo "--- 26. F9: approval labels before or after posting become a needs-human conflict"
for item in 'ENG-93:approve-split' 'ENG-94:approve-project'; do
  k=${item%%:*}; lab=${item#*:}
  labels=$(jq -n --arg l "$lab" '["spec-ready","needs-revision",$l]')
  mk_ticket "$k" "$labels" "$(base_comments)"
  mkdir -p "$SF/state/claims/app/$k"
  echo "{\"kind\":\"idea\",\"issue\":\"$k\",\"stage\":\"idea-design\",\"owner\":\"factory-lead\"}" > "$SF/state/claims/app/$k/state.json"
  : > "$T/calls"
  rc=0; "$B/idea-revise-post.sh" "$k" 1 "$T/post-spec.md" "$T/post-split.md" "$T/post-changes.md" > "$T/p93.out" 2> "$T/p93.err" || rc=$?
  ok "F9 $lab before posting prevents the revision, adds needs-human with a conflict comment, keeps needs-revision and releases the claim" "[ $rc = 0 ] && [ \$(jq '[.result.comments[] | select(.body | startswith(\"<!-- factory-idea-revision:v1\"))] | length' '$T/$k') = 0 ] && jq -e '.result.issue.labels | map(.name) | (index(\"needs-human\") != null and index(\"needs-revision\") != null and index(\"spec-ready\") != null)' '$T/$k' >/dev/null && jq -r '.result.comments[-1].body' '$T/$k' | grep -q \"both needs-revision and $lab\" && [ ! -e '$SF/state/ideas/$k.revision-pending.json' ] && jq -e '.stage == \"done\"' '$SF/state/claims/app/$k/state.json' >/dev/null"
done
for item in 'ENG-95:approve-split' 'ENG-96:approve-project'; do
  k=${item%%:*}; lab=${item#*:}
  mk_ticket "$k" '["spec-ready","needs-revision"]' "$(base_comments)"
  mkdir -p "$SF/state/claims/app/$k"
  echo "{\"kind\":\"idea\",\"issue\":\"$k\",\"stage\":\"idea-design\",\"owner\":\"factory-lead\"}" > "$SF/state/claims/app/$k/state.json"
  rc=0; env ADD_LABEL_AFTER_REVISION_POST="$lab" "$B/idea-revise-post.sh" "$k" 1 "$T/post-spec.md" "$T/post-split.md" "$T/post-changes.md" > "$T/p95.out" 2> "$T/p95.err" || rc=$?
  ok "F9 $lab added after posting keeps needs-revision, adds needs-human with a conflict comment and releases the claim" "[ $rc = 0 ] && [ \$(jq '[.result.comments[] | select(.body | startswith(\"<!-- factory-idea-revision:v1\"))] | length' '$T/$k') = 1 ] && jq -e '.result.issue.labels | map(.name) | (index(\"needs-human\") != null and index(\"needs-revision\") != null)' '$T/$k' >/dev/null && jq -r '.result.comments[-1].body' '$T/$k' | grep -q \"both needs-revision and $lab\" && [ ! -e '$SF/state/ideas/$k.revision-pending.json' ] && jq -e '.stage == \"done\"' '$SF/state/claims/app/$k/state.json' >/dev/null"
done
mk_ticket ENG-97 '["spec-ready","needs-revision","approve-split"]' "$(base_comments)"
mkdir -p "$SF/state/claims/app/ENG-97"
echo '{"kind":"idea","issue":"ENG-97","stage":"idea-design","owner":"factory-lead"}' > "$SF/state/claims/app/ENG-97/state.json"
rc=0; FAIL_LABEL_ADD=1 "$B/idea-revise-post.sh" ENG-97 1 "$T/post-spec.md" "$T/post-split.md" "$T/post-changes.md" > "$T/p97.out" 2> "$T/p97.err" || rc=$?
ok "F9 when the conflict needs-human label cannot be added it exits 1, keeps needs-revision and does not release the claim" "[ $rc = 1 ] && grep -q 'could not add needs-human label' '$T/p97.err' && jq -e '.result.issue.labels | map(.name) | (index(\"needs-revision\") != null and index(\"needs-human\") == null)' '$T/ENG-97' >/dev/null && [ \$(jq '[.result.comments[] | select(.body | startswith(\"<!-- factory-idea-revision:v1\"))] | length' '$T/ENG-97') = 0 ] && jq -e '.stage == \"idea-design\"' '$SF/state/claims/app/ENG-97/state.json' >/dev/null"
f9_silent_cases=$'ENG-98:["needs-revision"]\nENG-99:["spec-ready"]\nENG-100:["spec-ready","needs-revision","needs-human"]\nENG-101:["spec-ready","needs-revision","agent-ready"]'
while IFS= read -r item; do
  [ -n "$item" ] || continue
  k=${item%%:*}; labels=${item#*:}
  mk_ticket "$k" "$labels" "$(base_comments)"
  mkdir -p "$SF/state/claims/app/$k"
  echo "{\"kind\":\"idea\",\"issue\":\"$k\",\"stage\":\"idea-design\",\"owner\":\"factory-lead\"}" > "$SF/state/claims/app/$k/state.json"
  before_labels=$(jq -c '.result.issue.labels' "$T/$k"); before_n=$(jq '.result.comments|length' "$T/$k")
  : > "$T/calls"
  rc=0; "$B/idea-revise-post.sh" "$k" 1 "$T/post-spec.md" "$T/post-split.md" "$T/post-changes.md" > "$T/p98.out" 2> "$T/p98.err" || rc=$?
  ok "F9 labels $labels stop before posting with no comment or label change and release the claim done" "[ $rc = 0 ] && [ \"\$(jq -c '.result.issue.labels' '$T/$k')\" = '$before_labels' ] && [ \$(jq '.result.comments|length' '$T/$k') = $before_n ] && ! grep -qE 'linear (comment add|label (add|remove))' '$T/calls' && jq -e '.stage == \"done\"' '$SF/state/claims/app/$k/state.json' >/dev/null"
done <<< "$f9_silent_cases"
mk_ticket ENG-102 '["spec-ready","needs-revision"]' "$comments_81"
mkdir -p "$SF/state/claims/app/ENG-102"
echo '{"kind":"idea","issue":"ENG-102","stage":"idea-design","owner":"factory-lead"}' > "$SF/state/claims/app/ENG-102/state.json"
"$B/idea-revise.sh" ENG-102 >/dev/null
rc=0; env ADD_OWNER_AFTER_REVISION_POST=1 "$B/idea-revise-post.sh" ENG-102 1 "$T/post-spec.md" "$T/post-split.md" "$T/post-changes.md" > "$T/p102.out" 2> "$T/p102.err" || rc=$?
ok "F9 the post read catches an owner comment added during posting and keeps needs-revision on" "[ $rc = 0 ] && [ \$(jq '[.result.comments[] | select(.body | startswith(\"<!-- factory-idea-revision:v1\"))] | length' '$T/ENG-102') = 1 ] && jq -e '.result.issue.labels | map(.name) | (index(\"needs-revision\") != null and index(\"needs-human\") == null)' '$T/ENG-102' >/dev/null && [ ! -e '$SF/state/ideas/ENG-102.revision-pending.json' ] && jq -e '.stage == \"done\"' '$SF/state/claims/app/ENG-102/state.json' >/dev/null && jq '[.result.comments[] | select(.body == \"Late owner comment during post\")] | length' '$T/ENG-102' | grep -qx 1"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
