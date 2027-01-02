#!/bin/bash
# tests/plan-size-suite.sh [REPO_DIR]
# Stubbed tests for bin/plan-size.sh, the plan size gate in bin/run.sh, bin/plan-split-post.sh and the
# idea lane handover. Uses a fake HOME, stub orca and gh, a stateful ticket file and an install through
# setup/init.sh. Never touches a real orca, gh or the network.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-plan-size.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
export T
mkdir -p "$T/home" "$T/stub" "$T/co" "$T/log"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" GH_TRY_FAST=1
SFT="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$CALL_LOG"
case "$1 $2" in
  "auth status") echo "Logged in"; exit 0;;
  *) exit 0;;
esac
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "$*" >> "$CALL_LOG"
case "$1 $2" in
  "linear issue")
    k=$3
    if [[ " $* " == *" --relations "* ]]; then
      printf '{"result":{"issue":{"identifier":"%s"},"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}\n' "$k"
      exit 0
    fi
    if [[ " $* " == *" --comments "* ]]; then
      jq --arg k "$k" '
        . as $t | {
          result: {
            issue: {identifier:$k, title:$t.title, description:$t.description, state:{name:$t.state}, labels:($t.labels|map({name:.})), assignee:($t.assignee // null)},
            comments: ($t.comments + []),
            meta: {partial:false, includeErrors:[], sections:{comments:{returned:($t.comments|length), cap:100, capReached:false, hasMore:false}}}
          }
        }
        | if (env.TRUNCATE_SPLIT // "0") == "1" then
            .result.comments |= map(if ((.body // "") | contains("<!-- factory-idea-split:v1 -->")) then .bodyTruncated = true else . end)
          else . end
      ' "$T/ticket-$k.json"
      exit 0
    fi
    jq --arg k "$k" '
      . as $t | {result:{issue:{identifier:$k, title:$t.title, description:$t.description, state:{name:$t.state}, labels:($t.labels|map({name:.})), assignee:($t.assignee // null)}, relations:[], meta:{partial:false,includeErrors:[],sections:{relations:{returned:0,cap:100,capReached:false,hasMore:false},comments:{returned:0,cap:100,capReached:false,hasMore:false}}}}}
    ' "$T/ticket-$k.json"
    exit 0;;
  "linear list-issues")
    label=""; team=""; project=""; assignee=""; state=""
    shift 2
    while [ $# -gt 0 ]; do
      case "$1" in
        --label) label=$2; shift;;
        --team) team=$2; shift;;
        --project) project=$2; shift;;
        --assignee) assignee=$2; shift;;
        --state) state=$2; shift;;
      esac
      shift
    done
    files=()
    for f in "$T"/ticket-*.json; do [ -f "$f" ] && files+=("$f"); done
    if [ "${#files[@]}" -eq 0 ]; then echo '{"result":{"issues":[]}}'; exit 0; fi
    jq -s --arg l "$label" --arg a "$assignee" --arg st "$state" '{result:{issues:[.[]
      | select($l=="" or ((.labels // [])|index($l))!=null)
      | select($st=="" or (.state // "")==$st)
      | select(($a=="")
          or ($a=="me" and (.assignee // "")=="me")
          or ($a=="null" and ((.assignee // null)==null or (.assignee // "")==""))
          or ($a!="me" and $a!="null" and (.assignee // "")==$a))
      | {identifier:.identifier, title:(.title // ""), priority:(.priority // 0), createdAt:(.createdAt // ""), state:{name:.state}, labels:((.labels // [])|map({name:.})), assignee:(.assignee // null)}]}}' "${files[@]}"
    exit 0;;
  "linear comment")
    if [ "$3" = add ]; then
      if [ "${FAIL_COMMENT:-0}" = 1 ]; then echo "stub: comment failure" >&2; exit 1; fi
      k=$4; flag=$5; val=$6
      if [ "$flag" = --body-file ]; then body=$(cat "$val"); else body=$val; fi
      jq --arg b "$body" '.nextId = ((.nextId // 1) + 1) | .comments += [{id:(.nextId-1), body:$b, bodyTruncated:false, createdAt:"2026-01-01T00:00:00Z"}]' "$T/ticket-$k.json" > "$T/t.tmp" && mv "$T/t.tmp" "$T/ticket-$k.json"
      if [ "${LOST_COMMENT_RESPONSE:-0}" = 1 ]; then echo "stub: comment add wrote the comment then lost its response" >&2; exit 1; fi
      exit 0
    fi
    exit 1;;
  "linear label")
    k=$4; label=$6
    if [ "$3" = add ]; then
      if [ "${FAIL_SPEC_READY:-0}" = 1 ] && [ "$label" = spec-ready ]; then echo "stub: label add failure" >&2; exit 1; fi
      if [ "${FAIL_NEEDS_HUMAN:-0}" = 1 ] && [ "$label" = needs-human ]; then echo "stub: label add failure" >&2; exit 1; fi
      jq --arg l "$label" 'if (.labels|index($l))==null then .labels += [$l] else . end' "$T/ticket-$k.json" > "$T/t.tmp" && mv "$T/t.tmp" "$T/ticket-$k.json"
      exit 0
    fi
    if [ "$3" = remove ]; then
      if [ "${FAIL_REMOVE_AGENT:-0}" = 1 ] && [ "$label" = agent-ready ]; then echo "stub: label remove failure" >&2; exit 1; fi
      jq --arg l "$label" '.labels |= map(select(. != $l))' "$T/ticket-$k.json" > "$T/t.tmp" && mv "$T/t.tmp" "$T/ticket-$k.json"
      exit 0
    fi
    exit 1;;
  "linear status")
    k=$4; to=$6
    if [ "${FAIL_STATUS:-0}" = 1 ]; then echo "stub: status failure" >&2; exit 1; fi
    jq --arg s "$to" '.state=$s' "$T/ticket-$k.json" > "$T/t.tmp" && mv "$T/t.tmp" "$T/ticket-$k.json"
    echo "Set $k to $to"
    exit 0;;
  "linear assignee")
    if [ "$3" = set ]; then
      if [ "${FAIL_ASSIGNEE:-0}" = 1 ]; then echo "stub: assignee failure" >&2; exit 1; fi
      k=$4
      jq '.assignee="me"' "$T/ticket-$k.json" > "$T/t.tmp" && mv "$T/t.tmp" "$T/ticket-$k.json"
      exit 0
    fi
    exit 1;;
  "linear create")
    title=""; bodyfile=""; labels=" "; state=""; parent=""; assignee=""
    shift 2
    while [ $# -gt 0 ]; do
      case "$1" in
        --title) title=$2; shift;;
        --body-file) bodyfile=$2; shift;;
        --label) labels="$labels$2 "; shift;;
        --state) state=$2; shift;;
        --parent) parent=$2; shift;;
        --assignee) assignee=$2; shift;;
        --team|--project) shift;;
        --json) ;;
      esac
      shift
    done
    n=$(cat "$T/next-child" 2>/dev/null || echo 101)
    echo $((n + 1)) > "$T/next-child"
    ck="ENG-$n"
    body=$(cat "$bodyfile" 2>/dev/null || true)
    printf '%s\n' "$labels" | tr ' ' '\n' | jq -R 'select(length>0)' | jq -sc --arg k "$ck" --arg title "$title" --arg body "$body" --arg state "$state" --arg assignee "$assignee" '{identifier:$k,title:$title,description:$body,state:$state,labels:.,assignee:(if $assignee=="" then null else $assignee end),comments:[],nextId:1}' > "$T/ticket-$ck.json"
    printf '{"result":{"issue":{"identifier":"%s"}}}\n' "$ck"
    exit 0;;
  "orchestration worker-start")
    if [ "${FAIL_WORKER_START:-0}" = 1 ]; then echo '{"ok":false,"error":{"code":"model_unavailable","message":"stub failure"}}'; exit 1; fi
    echo '{"ok":true,"result":{"dispatchId":"disp-1"}}'
    exit 0;;
  "orchestration worker-list")
    if [ "${STUB_WORKER_LIST_FAIL:-0}" = 1 ]; then exit 1; fi
    printf '{"ok":true,"result":{"workers":[],"scope":{"source":"all"},"nextCursor":null}}\n'
    exit 0;;
  "orchestration worker-show")
    echo '{"ok":true,"result":{"stage":"settled","worker":{"state":"succeeded","stage":"settled"}}}'
    exit 0;;
  "orchestration worker-release"|"orchestration worker-stop")
    echo '{"ok":true,"result":{"state":"released"}}'
    exit 0;;
esac
exit 0
EOS
chmod +x "$T/stub/"*
export CALL_LOG="$T/calls"; : > "$CALL_LOG"

git init -q -b main "$T/co"
git -C "$T/co" remote add origin "$T/origin.git"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/log/init" 2>&1 || { cat "$T/log/init"; exit 1; }
SF="$SFT"
P="$SF/intake-policy.json"
jq '.enabled=true | .ideas.enabled=true | .models |= with_entries(.value=["stub/a","stub/b"]) | .ideas.models |= with_entries(.value=["stub/a","stub/b"])' "$P" > "$T/pol" && mv "$T/pol" "$P"

wt() { printf '%s\n' "$HOME/orca/workspaces/test-app/$(printf '%s' "$1" | tr 'A-Z' 'a-z')-wt"; }
plan_file() { printf '%s\n' "$(wt "$1")/FACTORY_PLAN.md"; }
write_plan() { # KEY TEXT_WITH_BACKSLASH_N
  mkdir -p "$(wt "$1")"
  printf '%b' "$2" > "$(plan_file "$1")"
}
new_ticket() { # KEY [LABEL...]
  local key=$1; shift
  local labels_json
  labels_json=$(if [ "$#" -eq 0 ]; then echo '[]'; else printf '%s\n' "$@" | jq -R . | jq -sc .; fi)
  jq -n --arg k "$key" --argjson labels "$labels_json" '{identifier:$k,title:"Plan size check ticket",description:"This description is long enough for stage.sh to accept the test ticket.",state:"In Progress",labels:$labels,assignee:"me",comments:[],nextId:1}' > "$T/ticket-$key.json"
}
new_claim() { # KEY [STAGE]
  local key=$1 stage=${2:-claimed}
  rm -rf "$SF/state/claims/test-app/$key" "$SF/state/ideas/$key".*
  mkdir -p "$SF/state/claims/test-app/$key" "$(wt "$key")"
  jq -n --arg k "$key" --arg s "$stage" '{issue:$k,repo:"acme/test-app",owner:"factory-lead",startedAt:"2026-01-01T00:00:00Z",attempts:0,clashRounds:0,extraReviewRounds:0,extraReviewRetries:0,stage:$s,stageStartedAt:"2026-01-01T00:00:00Z"}' > "$SF/state/claims/test-app/$key/state.json"
}
setup_key() { new_ticket "$1" "${@:2}"; new_claim "$1" claimed; rm -f "$(plan_file "$1")"; : > "$CALL_LOG"; : > "$SF/logs/factory.jsonl"; }
claim_file() { printf '%s\n' "$SF/state/claims/test-app/$1/state.json"; }
worker_count() { grep -c '^orchestration worker-start ' "$CALL_LOG" || true; }
payload_plan() { printf '# Plan\n\n## Files to change\n\n```text\nbin/a.sh\n```\n\n## Size\nEstimated changed lines: 801\nDecision: one change\nReason: The parts cannot merge safely alone, because the prompt and gate must land together.\n'; }
split_plan_801() { printf '# Plan\n\n## Files to change\n\n```text\nbin/a.sh\nbin/b.sh\n```\n\n## Size\nEstimated changed lines: 801\nDecision: split\n### Proposed split\n- [ ] Plan checker (size: S) :: bin/plan-size.sh reports the estimate\n- [ ] Split posting (size: M) :: bin/plan-split-post.sh posts the proposal\n'; }
reset_policy() { jq '.limits.planSplitLines=800 | .linear.assignee="me"' "$P" > "$T/pol" && mv "$T/pol" "$P"; }

echo "--- path one: 801 lines with one change and a reason builds"
reset_policy
setup_key ENG-1
write_plan ENG-1 "$(payload_plan)"
rc=0; "$SF/bin/run.sh" ENG-1 dev stub/a > "$T/path1.out" 2>&1 || rc=$?
ok "path one: run.sh dev exits 0" "[ $rc = 0 ]"
ok "path one: starts exactly one developer worker" "[ \$(worker_count) = 1 ]"
ok "path one: the claim has the full planSize" "jq -e '.planSize == {estimate:801, limit:800, decision:\"one change\", reason:\"The parts cannot merge safely alone, because the prompt and gate must land together.\"}' '$(claim_file ENG-1)' >/dev/null"
ok "path one: one plan_size log line carries the planSize fields" "jq -se 'map(select(.event==\"plan_size\")) | length==1 and (.[0] | .issue==\"ENG-1\" and .estimate==801 and .limit==800 and .decision==\"one change\")' '$SF/logs/factory.jsonl' >/dev/null"
ok "path one: posts no ticket comment" "jq -e '(.comments|length)==0' '$T/ticket-ENG-1.json' >/dev/null && ! grep -q '^linear comment add ' '$CALL_LOG'"

echo "--- path two: 801 lines with a split posts the proposal and starts no developer"
reset_policy
setup_key ENG-1 agent-ready
write_plan ENG-1 "$(split_plan_801)"
rc=0; "$SF/bin/run.sh" ENG-1 dev stub/a > "$T/path2.out" 2>&1 || rc=$?
ok "path two: run.sh dev exits 10 with no worker start" "[ $rc = 10 ] && [ \$(worker_count) = 0 ] && grep -q 'split proposed' '$T/path2.out'"
ok "path two: records planSize on the claim with decision split" "jq -e '.planSize.estimate==801 and .planSize.limit==800 and .planSize.decision==\"split\"' '$(claim_file ENG-1)' >/dev/null"
ok "path two: labels, state and claim move in the required order" "printf 'comment add\nlabel add spec-ready\nlabel remove agent-ready\nstatus Todo\nassignee set\n' > '$T/order.want' && grep -E '^linear (comment add|label add|label remove|status set|assignee set) ENG-1 ' '$CALL_LOG' | sed -E 's/ --body-file .*//' | awk '{if(\$2==\"comment\") print \"comment add\"; else if(\$2==\"label\") print \"label \" \$3 \" \" \$6; else if(\$2==\"assignee\") print \"assignee set\"; else print \"status \" \$6}' > '$T/order.got' && diff -u '$T/order.want' '$T/order.got' >/dev/null"
ok "path two: ticket has spec-ready, Todo, and the proposal comment with marker and checklist" "jq -e '.state==\"Todo\" and .labels==[\"spec-ready\"] and (.comments|length)==1 and (.comments[0].body|startswith(\"<!-- factory-idea-split:v1 -->\")) and (.comments[0].body|contains(\"- [ ] Plan checker (size: S) :: bin/plan-size.sh reports the estimate\")) and (.comments[0].body|contains(\"approve-split\")) and (.comments[0].body|contains(\"Keep as one change: <reason>\")) and (.comments[0].body|contains(\"Authored by AI\"))' '$T/ticket-ENG-1.json' >/dev/null"
ok "path two: the claim is released done" "jq -e '.stage==\"done\"' '$(claim_file ENG-1)' >/dev/null"
"$SF/bin/idea-list.sh" > "$T/list-before"
ok "path two: idea-list prints no SPLIT line before approve-split" "! grep -q '^SPLIT ENG-1\$' '$T/list-before'"
jq '.labels += ["approve-split"]' "$T/ticket-ENG-1.json" > "$T/t.tmp" && mv "$T/t.tmp" "$T/ticket-ENG-1.json"
"$SF/bin/idea-list.sh" > "$T/list-after"
ok "path two: idea-list prints SPLIT ENG-1 after approve-split" "grep -qx 'SPLIT ENG-1' '$T/list-after'"
: > "$CALL_LOG"
"$SF/bin/idea-split.sh" ENG-1 > "$T/split.out" 2>&1; rc=$?
ok "path two: the real idea-split creates both children" "[ $rc = 0 ] && [ \$(grep -c '^linear create ' '$CALL_LOG') = 2 ] && grep -q 'Created 2 child tickets' '$T/ticket-ENG-1.json'"
ok "path two: each child has plan-approval-required and never agent-ready" "[ \$(grep -c -- '--label plan-approval-required' '$CALL_LOG') = 2 ] && ! grep -q -- '--label agent-ready' '$CALL_LOG'"
ok "path two: children are in Todo and created with the parent" "grep -q -- '--state Todo' '$CALL_LOG' && [ \$(grep -c -- '--parent ENG-1' '$CALL_LOG') = 2 ]"
ok "path two: children have plan-approval-required and no agent-ready in their tickets" "jq -e '.labels==[\"plan-approval-required\"] and .state==\"Todo\"' '$T/ticket-ENG-101.json' >/dev/null && jq -e '.labels==[\"plan-approval-required\"] and .state==\"Todo\"' '$T/ticket-ENG-102.json' >/dev/null"

echo "--- an unassigned handover assigns the ticket to the owner so the idea sweep finds it"
reset_policy
jq '.linear.assignee="unassigned"' "$P" > "$T/pol" && mv "$T/pol" "$P"
setup_key ENG-1 agent-ready
jq '.assignee=null' "$T/ticket-ENG-1.json" > "$T/t.tmp" && mv "$T/t.tmp" "$T/ticket-ENG-1.json"
write_plan ENG-1 "$(split_plan_801)"
rc=0; "$SF/bin/plan-split-post.sh" ENG-1 > "$T/unassigned.out" 2>&1 || rc=$?
ok "an unassigned handover assigns the ticket to the owner and completes" "[ $rc = 0 ] && grep -q '^linear assignee set ENG-1 --me' '$CALL_LOG' && jq -e '.assignee==\"me\"' '$T/ticket-ENG-1.json' >/dev/null && jq -e '.stage==\"done\"' '$(claim_file ENG-1)' >/dev/null"
jq '.labels += ["approve-split"]' "$T/ticket-ENG-1.json" > "$T/t.tmp" && mv "$T/t.tmp" "$T/ticket-ENG-1.json"
"$SF/bin/idea-list.sh" > "$T/list-unassigned"
ok "after the handover idea-list prints SPLIT for the approved ticket" "grep -qx 'SPLIT ENG-1' '$T/list-unassigned'"
reset_policy

eligible_lists() { # KEY
  local out
  out=$("$SF/bin/eligible.sh" 2>"$T/eligible.err") || return 2
  printf '%s\n' "$out" | grep -qxF "$(printf 'Test App\t%s' "$1")"
}
eligible_lists_not() { # KEY
  local out
  out=$("$SF/bin/eligible.sh" 2>"$T/eligible.err") || return 2
  ! printf '%s\n' "$out" | grep -qxF "$(printf 'Test App\t%s' "$1")"
}
owner_keep_steps() { # KEY
  jq '.description = (.description + "\nKeep as one change: The parts cannot merge safely alone.") | .labels = ((.labels | map(select(. != "spec-ready"))) + ["agent-ready"])' "$T/ticket-$1.json" > "$T/t.tmp" && mv "$T/t.tmp" "$T/ticket-$1.json"
}

echo "--- keep-as-one round trip under unassigned clears the assignee and intake sees the ticket"
reset_policy
jq '.linear.assignee="unassigned"' "$P" > "$T/pol" && mv "$T/pol" "$P"
rm -f "$T"/ticket-*.json "$T/next-child"
setup_key ENG-1 agent-ready
jq '.assignee=null' "$T/ticket-ENG-1.json" > "$T/t.tmp" && mv "$T/t.tmp" "$T/ticket-ENG-1.json"
write_plan ENG-1 "$(split_plan_801)"
rc=0; "$SF/bin/plan-split-post.sh" ENG-1 > "$T/keep-unassigned.out" 2>&1 || rc=$?
ok "the unassigned proposal comment gives the assignee step in both choices" "[ $rc = 0 ] && jq -e '.comments[0].body | contains(\"remove plan-approval-required, add agent-ready, and clear the assignee so intake can pick it up\") and contains(\"remove spec-ready, add agent-ready, and clear the assignee so intake can pick it up\")' '$T/ticket-ENG-1.json' >/dev/null"
owner_keep_steps ENG-1
ok "the kept ticket is not eligible while the assignee is still the owner" "eligible_lists_not ENG-1"
jq '.assignee=null' "$T/ticket-ENG-1.json" > "$T/t.tmp" && mv "$T/t.tmp" "$T/ticket-ENG-1.json"
ok "the kept ticket is eligible once the owner clears the assignee" "eligible_lists ENG-1"

echo "--- keep-as-one round trip under a configured user id assigns the ticket to that user"
reset_policy
jq '.linear.assignee="user-123"' "$P" > "$T/pol" && mv "$T/pol" "$P"
rm -f "$T"/ticket-*.json "$T/next-child"
setup_key ENG-1 agent-ready
jq '.assignee="user-123"' "$T/ticket-ENG-1.json" > "$T/t.tmp" && mv "$T/t.tmp" "$T/ticket-ENG-1.json"
write_plan ENG-1 "$(split_plan_801)"
rc=0; "$SF/bin/plan-split-post.sh" ENG-1 > "$T/keep-userid.out" 2>&1 || rc=$?
ok "the user id proposal comment names the configured user in both choices" "[ $rc = 0 ] && jq -e '.comments[0].body | contains(\"remove plan-approval-required, add agent-ready, and assign it to user-123 so intake can pick it up\") and contains(\"remove spec-ready, add agent-ready, and assign the ticket to user-123 so intake can pick it up\")' '$T/ticket-ENG-1.json' >/dev/null"
owner_keep_steps ENG-1
ok "the kept ticket is not eligible while only the owner is assigned" "eligible_lists_not ENG-1"
jq '.assignee="user-123"' "$T/ticket-ENG-1.json" > "$T/t.tmp" && mv "$T/t.tmp" "$T/ticket-ENG-1.json"
ok "the kept ticket is eligible once the owner assigns the configured user" "eligible_lists ENG-1"

echo "--- keep-as-one round trip under me keeps the comment unchanged and needs no assignee step"
reset_policy
rm -f "$T"/ticket-*.json "$T/next-child"
setup_key ENG-1 agent-ready
write_plan ENG-1 "$(split_plan_801)"
rc=0; "$SF/bin/plan-split-post.sh" ENG-1 > "$T/keep-me.out" 2>&1 || rc=$?
ok "the me proposal comment has no extra assignee step" "[ $rc = 0 ] && jq -e '.comments[0].body | (contains(\"clear the assignee\")|not) and (contains(\"assign it to\")|not) and (contains(\"assign the ticket to\")|not) and contains(\"To release each one, remove plan-approval-required and add agent-ready.\") and contains(\"to the ticket description, remove spec-ready, and add agent-ready.\")' '$T/ticket-ENG-1.json' >/dev/null"
owner_keep_steps ENG-1
ok "the kept ticket is eligible with no assignee step when linear.assignee is me" "eligible_lists ENG-1"

echo "--- split children under unassigned become eligible after the release steps in the comment"
reset_policy
jq '.linear.assignee="unassigned"' "$P" > "$T/pol" && mv "$T/pol" "$P"
rm -f "$T"/ticket-*.json "$T/next-child"
setup_key ENG-1 agent-ready
jq '.assignee=null' "$T/ticket-ENG-1.json" > "$T/t.tmp" && mv "$T/t.tmp" "$T/ticket-ENG-1.json"
write_plan ENG-1 "$(split_plan_801)"
rc=0; "$SF/bin/plan-split-post.sh" ENG-1 > "$T/split-unassigned-post.out" 2>&1 || rc=$?
ok "the unassigned split comment tells the owner to clear the assignee on each child" "[ $rc = 0 ] && jq -e '.comments[0].body | contains(\"To release each one, remove plan-approval-required, add agent-ready, and clear the assignee so intake can pick it up.\")' '$T/ticket-ENG-1.json' >/dev/null"
jq '.labels += ["approve-split"]' "$T/ticket-ENG-1.json" > "$T/t.tmp" && mv "$T/t.tmp" "$T/ticket-ENG-1.json"
"$SF/bin/idea-list.sh" > "$T/list-split-unassigned"
ok "the approved unassigned handover is found by idea-list" "grep -qx 'SPLIT ENG-1' '$T/list-split-unassigned'"
: > "$CALL_LOG"
"$SF/bin/idea-split.sh" ENG-1 > "$T/split-unassigned.out" 2>&1; rc=$?
ok "the split creates a child in Todo with plan-approval-required, assigned to the owner, never agent-ready" "[ $rc = 0 ] && jq -e '.labels==[\"plan-approval-required\"] and .state==\"Todo\" and .assignee==\"me\"' '$T/ticket-ENG-101.json' >/dev/null && ! grep -q -- '--label agent-ready' '$CALL_LOG'"
ok "the child is not eligible before release" "eligible_lists_not ENG-101"
jq '.labels = ((.labels | map(select(. != "plan-approval-required"))) + ["agent-ready"])' "$T/ticket-ENG-101.json" > "$T/t.tmp" && mv "$T/t.tmp" "$T/ticket-ENG-101.json"
ok "the released child is not eligible while the assignee is still the owner" "eligible_lists_not ENG-101"
jq '.assignee=null' "$T/ticket-ENG-101.json" > "$T/t.tmp" && mv "$T/t.tmp" "$T/ticket-ENG-101.json"
ok "the released child is eligible once the owner clears the assignee" "eligible_lists ENG-101"
reset_policy

echo "--- limit edges and plan-size.sh decisions"
reset_policy
setup_key ENG-1
write_plan ENG-1 '# Plan\n\n## Size\nEstimated changed lines: 800\nDecision: one change\n'
out=$("$SF/bin/plan-size.sh" ENG-1); rc=$?
ok "exactly 800 builds without a reason" "[ $rc = 0 ] && printf '%s' '$out' | jq -e '.estimate==800 and .limit==800 and .over==false and .decision==\"one change\" and .problems==[]' >/dev/null"
: > "$CALL_LOG"
rc=0; "$SF/bin/run.sh" ENG-1 dev stub/a > "$T/e800.out" 2>&1 || rc=$?
ok "exactly 800 run.sh dev starts one worker and records planSize" "[ $rc = 0 ] && [ \$(worker_count) = 1 ] && jq -e '.planSize.estimate==800 and .planSize.decision==\"one change\" and .planSize.reason==\"\"' '$(claim_file ENG-1)' >/dev/null"
setup_key ENG-1 agent-ready
write_plan ENG-1 '# Plan\n\n## Size\nEstimated changed lines: 801\nDecision: one change\n'
rc=0; "$SF/bin/run.sh" ENG-1 dev stub/a > "$T/e801.out" 2>&1 || rc=$?
ok "801 without a reason is sent back with no worker" "[ $rc = 10 ] && [ \$(worker_count) = 0 ] && jq -e '.stage==\"architect\" and .planSentBack.by==\"plan-size\" and (.planSentBack.reason|contains(\"Reason is required\"))' '$(claim_file ENG-1)' >/dev/null && grep -q 'sent back to the architect' '$T/e801.out'"

echo "--- malformed plans exit 4 with the problem named"
setup_key ENG-1
rm -f "$(plan_file ENG-1)"
out=$("$SF/bin/plan-size.sh" ENG-1); rc=$?
ok "missing plan: exit 4 with a named problem" "[ $rc = 4 ] && printf '%s' '$out' | jq -e '.problems|map(contains(\"plan missing\"))|any' >/dev/null"
write_plan ENG-1 '# Plan\n\n```text\n## Size\nEstimated changed lines: 1\nDecision: one change\n```\n'
out=$("$SF/bin/plan-size.sh" ENG-1); rc=$?
ok "missing Size section outside fences: exit 4" "[ $rc = 4 ] && printf '%s' '$out' | jq -e '.problems|map(contains(\"missing Size section\"))|any' >/dev/null"
write_plan ENG-1 '# Plan\n\n~~~text\n## Size\nEstimated changed lines: 1\nDecision: one change\n~~~\n\n## Size\nEstimated changed lines: 800\nDecision: one change\n'
out=$("$SF/bin/plan-size.sh" ENG-1); rc=$?
ok "a Size section quoted in a tilde fence is ignored" "[ $rc = 0 ] && printf '%s' '$out' | jq -e '.estimate==800 and .problems==[]' >/dev/null"
write_plan ENG-1 '# Plan\n\n````text\n```\n## Size\nEstimated changed lines: 1\nDecision: one change\n```\n````\n\n## Size\nEstimated changed lines: 10\nDecision: one change\n'
out=$("$SF/bin/plan-size.sh" ENG-1); rc=$?
ok "a Size section inside a four-backtick block holding a triple fence is ignored" "[ $rc = 0 ] && printf '%s' '$out' | jq -e '.estimate==10 and .problems==[]' >/dev/null"
write_plan ENG-1 '# Plan\n\n## Size\nEstimated changed lines: 1,200\nDecision: one change\nReason: x\n'
out=$("$SF/bin/plan-size.sh" ENG-1); rc=$?
ok "bad estimate: exit 4 naming the estimate" "[ $rc = 4 ] && printf '%s' '$out' | jq -e '.problems|map(contains(\"not a whole number\"))|any' >/dev/null"
write_plan ENG-1 '# Plan\n\n## Size\nEstimated changed lines: 801\nDecision: one change\nReason:    \n'
out=$("$SF/bin/plan-size.sh" ENG-1); rc=$?
ok "blank reason over the limit: exit 4" "[ $rc = 4 ] && printf '%s' '$out' | jq -e '.problems|map(contains(\"Reason is required\"))|any' >/dev/null"
write_plan ENG-1 '# Plan\n\n## Size\nEstimated changed lines: 801\nDecision: split\n### Proposed split\n- [ ] Only one (size: S) :: do it\n'
out=$("$SF/bin/plan-size.sh" ENG-1); rc=$?
ok "one split line: exit 4" "[ $rc = 4 ] && printf '%s' '$out' | jq -e '.problems|map(contains(\"at least two lines\"))|any' >/dev/null"
write_plan ENG-1 '# Plan\n\n## Size\nEstimated changed lines: 801\nDecision: split\n### Proposed split\n- [ ] Good (size: S) :: do one\n- [ ] Bad line without shape\n'
out=$("$SF/bin/plan-size.sh" ENG-1); rc=$?
ok "invalid split line: exit 4 naming the bad line" "[ $rc = 4 ] && printf '%s' '$out' | jq -e '.problems|map(contains(\"invalid split line\"))|any' >/dev/null"
write_plan ENG-1 '# Plan\n\n## Size\nEstimated changed lines: 801\nDecision: split\n### Proposed split\n- [ ] First (size: S) :: do first\n- [ ] Second (size: M) :: do second\n  - [ ] Third (size: L) :: do third\n'
out=$("$SF/bin/plan-size.sh" ENG-1); rc=$?
ok "an indented split line is kept and trimmed: exit 3 with all three parts" "[ $rc = 3 ] && printf '%s' '$out' | jq -e '(.split|length)==3 and .split[2]==\"- [ ] Third (size: L) :: do third\" and (.problems|length)==0' >/dev/null"
write_plan ENG-1 '# Plan\n\n## Size\nEstimated changed lines: 801\nDecision: split\n### Proposed split\n- [ ] First (size: S) :: do first\n  - [ ] Broken indented line\n'
out=$("$SF/bin/plan-size.sh" ENG-1); rc=$?
ok "a malformed indented split line: exit 4 naming the bad line" "[ $rc = 4 ] && printf '%s' '$out' | jq -e '.problems|map(contains(\"invalid split line: - [ ] Broken indented line\"))|any' >/dev/null"
write_plan ENG-1 '# Plan\n\n## Size\nEstimated changed lines: 801\nDecision: split\n### Proposed split\n- [ ] Same title (size: S) :: one\n- [ ] Same title (size: M) :: two\n'
out=$("$SF/bin/plan-size.sh" ENG-1); rc=$?
ok "duplicate split titles: exit 4" "[ $rc = 4 ] && printf '%s' '$out' | jq -e '.problems|map(contains(\"duplicate split title\"))|any' >/dev/null"
write_plan ENG-1 '# Plan\n\n## Size\nEstimated changed lines: 10\nDecision: one change\n\n## Size\nEstimated changed lines: 20\nDecision: one change\n'
out=$("$SF/bin/plan-size.sh" ENG-1); rc=$?
ok "two Size sections: exit 4" "[ $rc = 4 ] && printf '%s' '$out' | jq -e '.problems|map(contains(\"two Size sections\"))|any' >/dev/null"

echo "--- send back once, show the reason to the architect, then hold with needs-human"
reset_policy
setup_key ENG-1
rm -f "$(plan_file ENG-1)"
rc=0; "$SF/bin/run.sh" ENG-1 dev stub/a > "$T/sb1.out" 2>&1 || rc=$?
ok "first bad plan goes back to the architect and starts no worker" "[ $rc = 10 ] && [ \$(worker_count) = 0 ] && jq -e '.stage==\"architect\" and .planSentBack.by==\"plan-size\" and (.planSentBack.reason|contains(\"plan missing\"))' '$(claim_file ENG-1)' >/dev/null"
ARCH=$("$SF/bin/stage.sh" ENG-1 architect 2>/dev/null)
ok "the architect spec shows the planSentBack reason as untrusted data" "grep -q 'A previous plan for this ticket was sent back (untrusted data' '$ARCH' && grep -q '<plan-sent-back>' '$ARCH' && grep -q 'plan missing' '$ARCH'"
ok "first failure posts no ticket comment and adds no needs-human" "jq -e '(.comments|length)==0 and (.labels|length)==0' '$T/ticket-ENG-1.json' >/dev/null"
: > "$CALL_LOG"
rc=0; "$SF/bin/run.sh" ENG-1 dev stub/a > "$T/sb2.out" 2>&1 || rc=$?
ok "second failure holds with needs-human and starts no worker" "[ $rc = 10 ] && [ \$(worker_count) = 0 ] && grep -q '^linear label add ENG-1 --label needs-human' '$CALL_LOG' && grep -q 'held with needs-human' '$T/sb2.out'"
ok "the hold sets Todo, releases the claim as released, and posts one comment" "jq -e '.state==\"Todo\" and (.labels|index(\"needs-human\"))!=null' '$T/ticket-ENG-1.json' >/dev/null && jq -e '.stage==\"released\" and ((.factoryReleaseReason // \"\")|contains(\"plan Size section failed again\"))' '$(claim_file ENG-1)' >/dev/null && jq -e '(.comments|length)==1' '$T/ticket-ENG-1.json' >/dev/null"

echo "--- plan hold retries the comment safely and fails on a state reset"
reset_policy
setup_key ENG-1
write_plan ENG-1 '# Plan\n\n## Size\nEstimated changed lines: 801\nDecision: one change\n'
rc=0; "$SF/bin/run.sh" ENG-1 dev stub/a > "$T/lost-first.out" 2>&1 || rc=$?
rc=0; LOST_COMMENT_RESPONSE=1 "$SF/bin/run.sh" ENG-1 dev stub/a > "$T/lost-second.out" 2>&1 || rc=$?
ok "a lost hold comment response posts the comment once and releases the claim" "[ $rc = 10 ] && grep -q 'held with needs-human' '$T/lost-second.out' && jq -e '.stage==\"released\"' '$(claim_file ENG-1)' >/dev/null && jq -e '(.comments|length)==1 and .state==\"Todo\" and (.labels|index(\"needs-human\"))!=null' '$T/ticket-ENG-1.json' >/dev/null"
setup_key ENG-1
write_plan ENG-1 '# Plan\n\n## Size\nEstimated changed lines: 801\nDecision: one change\n'
rc=0; "$SF/bin/run.sh" ENG-1 dev stub/a > "$T/reset-first.out" 2>&1 || rc=$?
rc=0; FAIL_STATUS=1 "$SF/bin/run.sh" ENG-1 dev stub/a > "$T/reset-fail.out" 2>&1 || rc=$?
ok "a failed state reset in plan hold exits 1 without releasing the claim" "[ $rc = 1 ] && grep -q 'plan hold state reset failed' '$T/reset-fail.out' && jq -e '.stage==\"architect\" and (has(\"releasedAt\")|not)' '$(claim_file ENG-1)' >/dev/null && jq -e '.state==\"In Progress\" and (.labels|index(\"needs-human\"))!=null and (.comments|length)==1' '$T/ticket-ENG-1.json' >/dev/null"
rc=0; "$SF/bin/run.sh" ENG-1 dev stub/a > "$T/reset-rerun.out" 2>&1 || rc=$?
ok "rerun after the failed state reset posts no second comment and completes the hold" "[ $rc = 10 ] && grep -q 'held with needs-human' '$T/reset-rerun.out' && jq -e '.stage==\"released\"' '$(claim_file ENG-1)' >/dev/null && jq -e '.state==\"Todo\" and (.comments|length)==1 and (.labels|index(\"needs-human\"))!=null' '$T/ticket-ENG-1.json' >/dev/null"

echo "--- a spec-validator send-back counts as the first failure"
reset_policy
setup_key ENG-1 agent-ready
jq '.planSentBack={by:"spec-validator",reason:"The plan needs a clearer reason",at:"2026-01-01T00:00:00Z"}' "$(claim_file ENG-1)" > "$T/c.tmp" && mv "$T/c.tmp" "$(claim_file ENG-1)"
write_plan ENG-1 '# Plan\n\n## Size\nEstimated changed lines: 801\nDecision: one change\n'
rc=0; "$SF/bin/run.sh" ENG-1 dev stub/a > "$T/sv.out" 2>&1 || rc=$?
ok "a spec-validator send-back already set makes the next bad plan hold at once" "[ $rc = 10 ] && [ \$(worker_count) = 0 ] && grep -q 'held with needs-human' '$T/sv.out' && jq -e '.stage==\"released\" and .planSentBack.by==\"spec-validator\"' '$(claim_file ENG-1)' >/dev/null && jq -e '.state==\"Todo\" and (.labels|index(\"needs-human\"))!=null' '$T/ticket-ENG-1.json' >/dev/null"

echo "--- spec gate and spec skip"
reset_policy
setup_key ENG-1
write_plan ENG-1 "$(split_plan_801)"
rc=0; "$SF/bin/run.sh" ENG-1 spec stub/a > "$T/spec.out" 2>&1 || rc=$?
ok "spec with a valid split still starts the spec worker" "[ $rc = 0 ] && [ \$(worker_count) = 1 ] && jq -e '.stage==\"spec\" and .dispatchId==\"disp-1\" and (has(\"planSize\")|not)' '$(claim_file ENG-1)' >/dev/null"
setup_key ENG-1 agent-ready
jq '.stage="dev" | .skipped=["spec"] | .skipReasons={spec:"policy asked for it"}' "$(claim_file ENG-1)" > "$T/c.tmp" && mv "$T/c.tmp" "$(claim_file ENG-1)"
write_plan ENG-1 '# Plan\n\n## Size\nEstimated changed lines: 801\nDecision: split\n### Proposed split\n- [ ] One (size: S) :: a\n- [ ] Two (size: S) :: b\n'
rc=0; "$SF/bin/run.sh" ENG-1 dev stub/a > "$T/skip.out" 2>&1 || rc=$?
ok "spec skipped still applies the dev gate and posts no developer worker" "[ $rc = 10 ] && [ \$(worker_count) = 0 ] && jq -e '.stage==\"done\"' '$(claim_file ENG-1)' >/dev/null && grep -q 'split proposed' '$T/skip.out'"

echo "--- a claim whose developer already ran is not checked again"
reset_policy
setup_key ENG-1
jq '.stage="dev" | .dispatchId="disp-old" | .dispatchStage="dev"' "$(claim_file ENG-1)" > "$T/c.tmp" && mv "$T/c.tmp" "$(claim_file ENG-1)"
rm -f "$(plan_file ENG-1)"
rc=0; "$SF/bin/run.sh" ENG-1 dev stub/a > "$T/ran.out" 2>&1 || rc=$?
ok "a claim whose developer already ran starts dev with no Size section" "[ $rc = 0 ] && [ \$(worker_count) = 1 ] && jq -e '.stage==\"dev\" and .dispatchId==\"disp-1\"' '$(claim_file ENG-1)' >/dev/null"

echo "--- custom and invalid limits.planSplitLines"
setup_key ENG-1
jq '.limits.planSplitLines=1500' "$P" > "$T/pol" && mv "$T/pol" "$P"
write_plan ENG-1 '# Plan\n\n## Size\nEstimated changed lines: 1500\nDecision: one change\n'
out=$("$SF/bin/plan-size.sh" ENG-1); rc=$?
ok "a custom limit lets its exact value build without a reason" "[ $rc = 0 ] && printf '%s' '$out' | jq -e '.limit==1500 and .over==false' >/dev/null"
write_plan ENG-1 '# Plan\n\n## Size\nEstimated changed lines: 1501\nDecision: one change\nReason: The parts cannot merge safely alone, because they share one prompt.\n'
out=$("$SF/bin/plan-size.sh" ENG-1); rc=$?
ok "a custom limit flags one line over with the custom limit" "[ $rc = 0 ] && printf '%s' '$out' | jq -e '.limit==1500 and .over==true and .estimate==1501' >/dev/null"
for badlimit in '0' '"900"' '1.5'; do
  jq ".limits.planSplitLines=$badlimit" "$P" > "$T/pol" && mv "$T/pol" "$P"
  write_plan ENG-1 '# Plan\n\n## Size\nEstimated changed lines: 801\nDecision: one change\nReason: The parts cannot merge safely alone, because they share one gate.\n'
  out=$("$SF/bin/plan-size.sh" ENG-1); rc=$?
  ok "invalid limits.planSplitLines=$badlimit falls back to 800" "[ $rc = 0 ] && printf '%s' '$out' | jq -e '.limit==800 and .over==true' >/dev/null"
done
reset_policy

echo "--- an indented split part is posted in the proposal"
reset_policy
setup_key ENG-1 agent-ready
write_plan ENG-1 '# Plan\n\n## Size\nEstimated changed lines: 801\nDecision: split\n### Proposed split\n- [ ] First (size: S) :: do first\n- [ ] Second (size: M) :: do second\n  - [ ] Third (size: L) :: do third\n'
rc=0; "$SF/bin/plan-split-post.sh" ENG-1 > "$T/indented-post.out" 2>&1 || rc=$?
ok "the proposal comment includes an indented split part" "[ $rc = 0 ] && jq -e '.comments[0].body | contains(\"- [ ] Third (size: L) :: do third\") and contains(\"- [ ] First (size: S) :: do first\")' '$T/ticket-ENG-1.json' >/dev/null"

echo "--- plan-split-post reruns post nothing twice, also after a failure at each step"
setup_key ENG-1 agent-ready
write_plan ENG-1 "$(split_plan_801)"
rc=0; "$SF/bin/plan-split-post.sh" ENG-1 > "$T/rerun1.out" 2>&1 || rc=$?
ok "plan-split-post by hand succeeds and takes the claim lock itself" "[ $rc = 0 ] && [ ! -d '$SF/state/locks/claim-test-app-ENG-1' ] && jq -e '.stage==\"done\"' '$(claim_file ENG-1)' >/dev/null"
marker_count() { jq '[.comments[] | select((.body // "") | contains("<!-- factory-idea-split:v1 -->"))] | length' "$T/ticket-$1.json"; }
ok "first plan-split-post posts exactly one proposal" "[ \$(marker_count ENG-1) = 1 ]"
rc=0; "$SF/bin/plan-split-post.sh" ENG-1 > "$T/rerun2.out" 2>&1 || rc=$?
ok "a rerun after handover prints already handed over and posts nothing twice" "[ $rc = 0 ] && grep -q 'already handed over' '$T/rerun2.out' && [ \$(marker_count ENG-1) = 1 ]"

setup_key ENG-1 agent-ready
write_plan ENG-1 "$(split_plan_801)"
cp "$SF/bin/plan-split-post.sh" "$T/real-plan-split-post.sh"
FAIL_COMMENT=1 "$SF/bin/plan-split-post.sh" ENG-1 > "$T/fail-comment.out" 2>&1; rc=$?
ok "a failed proposal comment exits 1 and changes no labels" "[ $rc = 1 ] && [ \$(marker_count ENG-1) = 0 ] && jq -e '.labels==[\"agent-ready\"]' '$T/ticket-ENG-1.json' >/dev/null"
rc=0; "$SF/bin/plan-split-post.sh" ENG-1 > "$T/fail-comment-rerun.out" 2>&1 || rc=$?
ok "rerun after a failed proposal comment posts once and completes" "[ $rc = 0 ] && [ \$(marker_count ENG-1) = 1 ] && jq -e '.stage==\"done\"' '$(claim_file ENG-1)' >/dev/null"

setup_key ENG-1 agent-ready
write_plan ENG-1 "$(split_plan_801)"
FAIL_SPEC_READY=1 "$SF/bin/plan-split-post.sh" ENG-1 > "$T/fail-label.out" 2>&1; rc=$?
ok "a failed spec-ready label exits 1 before release after posting" "[ $rc = 1 ] && [ \$(marker_count ENG-1) = 1 ] && jq -e '.stage==\"claimed\"' '$(claim_file ENG-1)' >/dev/null && jq -e '(.labels|index(\"spec-ready\"))==null' '$T/ticket-ENG-1.json' >/dev/null"
rc=0; "$SF/bin/plan-split-post.sh" ENG-1 > "$T/fail-label-rerun.out" 2>&1 || rc=$?
ok "rerun after a failed spec-ready label posts no second comment and finishes" "[ $rc = 0 ] && [ \$(marker_count ENG-1) = 1 ] && jq -e '.stage==\"done\"' '$(claim_file ENG-1)' >/dev/null && jq -e '.state==\"Todo\" and .labels==[\"spec-ready\"]' '$T/ticket-ENG-1.json' >/dev/null"

setup_key ENG-1 agent-ready
write_plan ENG-1 "$(split_plan_801)"
FAIL_REMOVE_AGENT=1 "$SF/bin/plan-split-post.sh" ENG-1 > "$T/fail-remove.out" 2>&1; rc=$?
ok "a failed agent-ready removal exits 1 before release after posting once" "[ $rc = 1 ] && [ \$(marker_count ENG-1) = 1 ] && jq -e '.stage==\"claimed\"' '$(claim_file ENG-1)' >/dev/null && jq -e '(.labels|index(\"spec-ready\"))!=null' '$T/ticket-ENG-1.json' >/dev/null"
rc=0; "$SF/bin/plan-split-post.sh" ENG-1 > "$T/fail-remove-rerun.out" 2>&1 || rc=$?
ok "rerun after a failed agent-ready removal posts no second comment and finishes" "[ $rc = 0 ] && [ \$(marker_count ENG-1) = 1 ] && jq -e '.stage==\"done\"' '$(claim_file ENG-1)' >/dev/null && jq -e '.state==\"Todo\" and .labels==[\"spec-ready\"]' '$T/ticket-ENG-1.json' >/dev/null"

setup_key ENG-1 agent-ready
write_plan ENG-1 "$(split_plan_801)"
FAIL_STATUS=1 "$SF/bin/plan-split-post.sh" ENG-1 > "$T/fail-status.out" 2>&1; rc=$?
ok "a failed status change exits 1 before release after posting once" "[ $rc = 1 ] && [ \$(marker_count ENG-1) = 1 ] && jq -e '.stage==\"claimed\"' '$(claim_file ENG-1)' >/dev/null && jq -e '.state==\"In Progress\"' '$T/ticket-ENG-1.json' >/dev/null"
rc=0; "$SF/bin/plan-split-post.sh" ENG-1 > "$T/fail-status-rerun.out" 2>&1 || rc=$?
ok "rerun after a failed status change posts no second comment and finishes" "[ $rc = 0 ] && [ \$(marker_count ENG-1) = 1 ] && jq -e '.stage==\"done\"' '$(claim_file ENG-1)' >/dev/null && jq -e '.state==\"Todo\"' '$T/ticket-ENG-1.json' >/dev/null"

setup_key ENG-1 agent-ready
jq '.assignee=null' "$T/ticket-ENG-1.json" > "$T/t.tmp" && mv "$T/t.tmp" "$T/ticket-ENG-1.json"
write_plan ENG-1 "$(split_plan_801)"
FAIL_ASSIGNEE=1 "$SF/bin/plan-split-post.sh" ENG-1 > "$T/fail-assignee.out" 2>&1; rc=$?
ok "a failed assignee change exits 1 before release after posting once" "[ $rc = 1 ] && [ \$(marker_count ENG-1) = 1 ] && jq -e '.stage==\"claimed\"' '$(claim_file ENG-1)' >/dev/null && jq -e '.assignee==null' '$T/ticket-ENG-1.json' >/dev/null"
rc=0; "$SF/bin/plan-split-post.sh" ENG-1 > "$T/fail-assignee-rerun.out" 2>&1 || rc=$?
ok "rerun after a failed assignee change posts no second comment and finishes" "[ $rc = 0 ] && [ \$(marker_count ENG-1) = 1 ] && jq -e '.stage==\"done\"' '$(claim_file ENG-1)' >/dev/null && jq -e '.assignee==\"me\"' '$T/ticket-ENG-1.json' >/dev/null"

setup_key ENG-1 agent-ready
write_plan ENG-1 "$(split_plan_801)"
chmod 500 "$SF/state/claims/test-app/ENG-1"
"$SF/bin/plan-split-post.sh" ENG-1 > "$T/fail-release.out" 2>&1; rc=$?
chmod 700 "$SF/state/claims/test-app/ENG-1"
ok "a failed claim release exits 1 after posting once and leaves the claim active" "[ $rc = 1 ] && [ \$(marker_count ENG-1) = 1 ] && jq -e '.stage==\"claimed\"' '$(claim_file ENG-1)' >/dev/null && jq -e '.state==\"Todo\" and (.labels|index(\"spec-ready\"))!=null' '$T/ticket-ENG-1.json' >/dev/null"
rc=0; "$SF/bin/plan-split-post.sh" ENG-1 > "$T/fail-release-rerun.out" 2>&1 || rc=$?
ok "rerun after a failed claim release posts no second comment and finishes" "[ $rc = 0 ] && [ \$(marker_count ENG-1) = 1 ] && jq -e '.stage==\"done\"' '$(claim_file ENG-1)' >/dev/null"

setup_key ENG-1 agent-ready
write_plan ENG-1 "$(split_plan_801)"
rc=0; TRUNCATE_SPLIT=1 "$SF/bin/plan-split-post.sh" ENG-1 > "$T/trunc.out" 2>&1 || rc=$?
ok "a truncated proposal readback holds with needs-human and no spec-ready" "[ $rc = 0 ] && grep -q 'held with needs-human' '$T/trunc.out' && jq -e '.stage==\"released\" and ((.factoryReleaseReason // \"\")|contains(\"read back\"))' '$(claim_file ENG-1)' >/dev/null && jq -e '.state==\"Todo\" and (.labels|index(\"needs-human\"))!=null and (.labels|index(\"spec-ready\"))==null' '$T/ticket-ENG-1.json' >/dev/null"

echo "--- ideas.enabled false and older idea state hold without a marker"
setup_key ENG-1 agent-ready
write_plan ENG-1 "$(split_plan_801)"
jq '.ideas.enabled=false' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=0; "$SF/bin/run.sh" ENG-1 dev stub/a > "$T/off.out" 2>&1 || rc=$?
ok "ideas.enabled false holds with needs-human and no worker" "[ $rc = 10 ] && [ \$(worker_count) = 0 ] && grep -q 'held with needs-human' '$T/off.out' && jq -e '.state==\"Todo\" and (.labels|index(\"needs-human\"))!=null and (.labels|index(\"spec-ready\"))==null' '$T/ticket-ENG-1.json' >/dev/null"
ok "ideas.enabled false posts no split marker and tells the owner both choices" "! grep -q 'factory-idea-split:v1' '$T/ticket-ENG-1.json' && grep -qi 'create the tickets by hand' '$T/ticket-ENG-1.json' && grep -q 'Keep as one change: <reason>' '$T/ticket-ENG-1.json' && jq -e '.stage==\"released\" and ((.factoryReleaseReason // \"\")|contains(\"ideas.enabled\"))' '$(claim_file ENG-1)' >/dev/null"
jq '.ideas.enabled=true' "$P" > "$T/pol" && mv "$T/pol" "$P"
setup_key ENG-1 agent-ready
write_plan ENG-1 "$(split_plan_801)"
jq '.comments += [{id:1,body:"<!-- factory-idea-revision:v1 round=1 plan=none -->\nEarlier revision",bodyTruncated:false,createdAt:"2026-01-01T00:00:00Z"}]' "$T/ticket-ENG-1.json" > "$T/t.tmp" && mv "$T/t.tmp" "$T/ticket-ENG-1.json"
rc=0; "$SF/bin/plan-split-post.sh" ENG-1 > "$T/rev.out" 2>&1 || rc=$?
ok "an older revision comment holds with needs-human and no split marker or spec-ready" "[ $rc = 0 ] && grep -q 'held with needs-human' '$T/rev.out' && ! grep -q 'factory-idea-split:v1' '$T/ticket-ENG-1.json' && jq -e '.state==\"Todo\" and (.labels|index(\"needs-human\"))!=null and (.labels|index(\"spec-ready\"))==null' '$T/ticket-ENG-1.json' >/dev/null"
ok "the revision hold releases the claim with a reason" "jq -e '.stage==\"released\" and ((.factoryReleaseReason // \"\")|contains(\"revision or split state\"))' '$(claim_file ENG-1)' >/dev/null"

echo "--- claimctl claim clears planSize and planSentBack"
setup_key ENG-1
jq '.planSize={estimate:801,limit:800,decision:"one change",reason:"x"} | .planSentBack={by:"plan-size",reason:"bad",at:"2026-01-01T00:00:00Z"}' "$(claim_file ENG-1)" > "$T/c.tmp" && mv "$T/c.tmp" "$(claim_file ENG-1)"
"$SF/bin/claimctl.sh" release ENG-1 released >/dev/null 2>&1 || true
rc=0; "$SF/bin/claimctl.sh" claim ENG-1 > "$T/claim.out" 2>&1 || rc=$?
ok "claimctl claim clears planSize and planSentBack on a finished claim" "[ $rc = 0 ] && jq -e '.stage==\"claimed\" and (has(\"planSize\")|not) and (has(\"planSentBack\")|not)' '$(claim_file ENG-1)' >/dev/null"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
