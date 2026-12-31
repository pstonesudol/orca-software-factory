#!/bin/bash
# tests/owner-release-suite.sh [REPO_DIR]
# Stub test suite for bin/owner-release.sh, the dashboard.actions.release switch and the contract docs.
# Uses a fake HOME, a temporary template copy installed by setup/init.sh and stateful stub orca and gh.
# It never touches your real ~/.orca, your real gh or orca, or the network.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-owner-release-suite.XXXXXX") || exit 2
. "$(dirname "$0")/portable.sh" || exit 2
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/checkout" "$T/template/docs" "$T/template/policy" "$T/template/ofs" "$T/state"
cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_GH_CALLED"
echo "gh must not be called" >&2
exit 99
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
signal_owner() { # SIG
  local sig=$1 pid=$PPID args
  while [ -n "$pid" ] && [ "$pid" -gt 1 ]; do
    args=$(ps -o args= -p "$pid" 2>/dev/null || true)
    case "$args" in
      *owner-release.sh*) kill -s "$sig" "$pid" 2>/dev/null || true; return 0;;
    esac
    pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
  done
  return 1
}
if [ -n "${STUB_SIGNAL_ON:-}" ]; then
  case "$*" in
    *"$STUB_SIGNAL_ON"*) signal_owner "${STUB_SIGNAL_NAME:-TERM}" || true;;
  esac
fi
issue_json() { # KEY
  jq -c --arg k "$1" 'map(select(.identifier == $k)) | .[0] // null' "$STUB_STATE_DIR/issues.json"
}
case "$1 $2" in
  "linear list-issues")
    project=""; cursor=""; team=""
    shift 2
    while [ $# -gt 0 ]; do
      case "$1" in
        --project) project=$2; shift 2;;
        --team) team=$2; shift 2;;
        --cursor) cursor=$2; shift 2;;
        *) shift;;
      esac
    done
    if [ -n "${STUB_PAGED_PROJECT:-}" ] && [ "$project" = "$STUB_PAGED_PROJECT" ]; then
      n=$(cat "$STUB_PAGE_COUNTER" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$STUB_PAGE_COUNTER"
      [ "$n" = "${STUB_PAGE_FAIL_ON:-}" ] && { echo "page failure" >&2; exit 1; }
      [ "$n" = "${STUB_PAGE_SLEEP_ON:-}" ] && sleep "${STUB_PAGE_SLEEP_SECONDS:-5}"
      cat "$STUB_PAGE_PREFIX$n.json"
      exit 0
    fi
    if [ -n "${STUB_LIST_FAIL_PROJECT:-}" ] && [ "$project" = "$STUB_LIST_FAIL_PROJECT" ]; then echo "list failure" >&2; exit 1; fi
    if [ -n "${STUB_LIST_TIMEOUT_PROJECT:-}" ] && [ "$project" = "$STUB_LIST_TIMEOUT_PROJECT" ]; then sleep 5; fi
    if [ -n "${STUB_LIST_BADJSON_PROJECT:-}" ] && [ "$project" = "$STUB_LIST_BADJSON_PROJECT" ]; then echo "not json"; exit 0; fi
    if [ -n "${STUB_LIST_PARTIAL_PROJECT:-}" ] && [ "$project" = "$STUB_LIST_PARTIAL_PROJECT" ]; then
      printf '{"ok":true,"result":{"issues":[],"meta":{"hasMore":false,"partial":true,"workspaceErrors":[]}}}\n'; exit 0
    fi
    if [ -n "${STUB_LIST_TRUNCATED_PROJECT:-}" ] && [ "$project" = "$STUB_LIST_TRUNCATED_PROJECT" ]; then
      printf '{"ok":true,"result":{"issues":[],"truncated":true,"meta":{"hasMore":false,"partial":false,"workspaceErrors":[]}}}\n'; exit 0
    fi
    if [ -n "${STUB_LIST_WORKSPACE_ERROR_PROJECT:-}" ] && [ "$project" = "$STUB_LIST_WORKSPACE_ERROR_PROJECT" ]; then
      printf '{"ok":true,"result":{"issues":[],"meta":{"hasMore":false,"partial":false,"workspaceErrors":["failed"]}}}\n'; exit 0
    fi
    jq -c --arg p "$project" --arg ex "${STUB_LIST_EXCLUDE_KEYS:-}" '
      ($ex | split(",") | map(select(length > 0))) as $exkeys
      | [ .[] | select((.project.name? // .project) == $p)
          | select(.identifier as $k | ($exkeys | index($k)) == null) ]
    ' "$STUB_STATE_DIR/issues.json" > "$STUB_STATE_DIR/list.tmp.json"
    jq -nc --slurpfile issues "$STUB_STATE_DIR/list.tmp.json" '
      {ok:true,result:{issues:$issues[0],truncated:false,
        meta:{limit:null,returned:($issues[0]|length),hasMore:false,partial:false,workspaceErrors:[]}}}
    '
    exit 0;;
  "linear project")
    if [ "${STUB_PROJECT_LIST_FAIL:-0}" = 1 ]; then echo "project failure" >&2; exit 1; fi
    if [ "${STUB_PROJECT_LIST_BAD:-0}" = 1 ]; then echo "not json"; exit 0; fi
    if [ "${STUB_PROJECT_LIST_PARTIAL:-0}" = 1 ]; then
      printf '{"ok":true,"result":{"projects":[],"meta":{"hasMore":false,"partial":true,"workspaceErrors":[]}}}\n'; exit 0
    fi
    jq -nc --slurpfile projects "$STUB_STATE_DIR/projects.json" '
      {ok:true,result:{projects:$projects[0],truncated:false,
        meta:{limit:null,returned:($projects[0]|length),hasMore:false,partial:false,workspaceErrors:[]}}}
    '
    exit 0;;
  "linear issue")
    key=$3
    rel=0
    for a in "$@"; do [ "$a" = --relations ] && rel=1; done
    if [ "$rel" = 1 ]; then
      if [ -n "${STUB_REL_FAIL_KEY:-}" ] && [ "$key" = "$STUB_REL_FAIL_KEY" ]; then echo "relation failure" >&2; exit 1; fi
      if [ -n "${STUB_REL_TIMEOUT_KEY:-}" ] && [ "$key" = "$STUB_REL_TIMEOUT_KEY" ]; then sleep 5; fi
      if [ -f "$STUB_STATE_DIR/relations_$key.json" ]; then
        rels=$(cat "$STUB_STATE_DIR/relations_$key.json")
      else
        rels='[]'
      fi
      jq -nc --argjson rels "$rels" '{result:{relations:$rels,meta:{partial:false,includeErrors:[],sections:{relations:{hasMore:false,capReached:false}}}}}'
      exit 0
    fi
    n=$(cat "$STUB_READ_COUNTER" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$STUB_READ_COUNTER"
    if [ -n "${STUB_TICKET_READ_FAIL_KEY:-}" ] && [ "$key" = "$STUB_TICKET_READ_FAIL_KEY" ]; then echo "read failure" >&2; exit 1; fi
    if [ -n "${STUB_TICKET_READ_FAIL_ON_CALL:-}" ] && [ "$n" = "$STUB_TICKET_READ_FAIL_ON_CALL" ]; then echo "read failure" >&2; exit 1; fi
    if [ -n "${STUB_TICKET_READ_TIMEOUT_KEY:-}" ] && [ "$key" = "$STUB_TICKET_READ_TIMEOUT_KEY" ]; then sleep 5; fi
    if [ -n "${STUB_TICKET_READ_BAD_KEY:-}" ] && [ "$key" = "$STUB_TICKET_READ_BAD_KEY" ]; then
      printf '{"result":{"issue":{"identifier":"%s","labels":"bad","state":{"name":"Todo","type":"unstarted"},"project":{"name":"Test App"}}}}\n' "$key"
      exit 0
    fi
    if [ -n "${STUB_TICKET_READ_WRONG_KEY:-}" ] && [ "$key" = "$STUB_TICKET_READ_WRONG_KEY" ]; then
      printf '{"result":{"issue":{"identifier":"OTHER-1","labels":[],"state":{"name":"Todo","type":"unstarted"},"project":{"name":"Test App"}}}}\n'
      exit 0
    fi
    if [ -n "${STUB_TICKET_READ_NOTFOUND_KEY:-}" ] && [ "$key" = "$STUB_TICKET_READ_NOTFOUND_KEY" ]; then
      printf '{"ok":false,"error":{"code":"not_found"}}\n'; exit 0
    fi
    issue=$(issue_json "$key")
    if [ "$issue" = null ]; then
      printf '{"ok":true,"result":{"issue":null}}\n'
    else
      jq -nc --argjson i "$issue" '{result:{issue:$i}}'
    fi
    exit 0;;
  "linear status")
    key=$4; to=""
    shift 3
    while [ $# -gt 0 ]; do case "$1" in --to) to=$2; shift 2;; *) shift;; esac; done
    fail=0; [ "${STUB_WRITE_FAIL_STEP:-}" = state ] && fail=1
    if [ "$fail" = 0 ] || [ "${STUB_WRITE_FAIL_APPLIED:-0}" = 1 ]; then
      jq --arg k "$key" --arg s "$to" '
        map(if .identifier == $k then .state = {name:$s, type:(if $s == "Done" then "completed" else "unstarted" end)} else . end)
      ' "$STUB_STATE_DIR/issues.json" > "$STUB_STATE_DIR/issues.tmp.json" && mv "$STUB_STATE_DIR/issues.tmp.json" "$STUB_STATE_DIR/issues.json"
    fi
    if [ "$fail" = 1 ]; then echo "status failure" >&2; exit 1; fi
    exit 0;;
  "linear label")
    action=$3; key=$4; label=""
    shift 4
    while [ $# -gt 0 ]; do case "$1" in --label) label=$2; shift 2;; *) shift;; esac; done
    if [ "$action" = remove ]; then
      fail=0; [ "${STUB_WRITE_FAIL_STEP:-}" = plan ] && fail=1
      if [ "$fail" = 0 ] || [ "${STUB_WRITE_FAIL_APPLIED:-0}" = 1 ]; then
        jq --arg k "$key" --arg l "$label" '
          map(if .identifier == $k then .labels = (.labels | map(select(.name != $l))) else . end)
        ' "$STUB_STATE_DIR/issues.json" > "$STUB_STATE_DIR/issues.tmp.json" && mv "$STUB_STATE_DIR/issues.tmp.json" "$STUB_STATE_DIR/issues.json"
      fi
      if [ "$fail" = 1 ]; then echo "label remove failure" >&2; exit 1; fi
      exit 0
    elif [ "$action" = add ]; then
      fail=0; [ "${STUB_WRITE_FAIL_STEP:-}" = agent ] && fail=1
      if [ "$fail" = 0 ] || [ "${STUB_WRITE_FAIL_APPLIED:-0}" = 1 ]; then
        jq --arg k "$key" --arg l "$label" --arg st "${STUB_AGENT_ADD_STATE:-}" '
          map(if .identifier == $k then
                (if (.labels | map(.name) | index($l)) == null then .labels += [{name:$l}] else . end)
                | (if $st != "" and $l == "agent-ready" then .state = {name:$st, type:"started"} else . end)
              else . end)
        ' "$STUB_STATE_DIR/issues.json" > "$STUB_STATE_DIR/issues.tmp.json" && mv "$STUB_STATE_DIR/issues.tmp.json" "$STUB_STATE_DIR/issues.json"
      fi
      if [ "$fail" = 1 ]; then echo "label add failure" >&2; exit 1; fi
      exit 0
    fi
    echo "unexpected label action" >&2; exit 99;;
esac
echo "unexpected orca $*" >&2
exit 99
EOS
chmod +x "$T/stub/gh" "$T/stub/orca"
export PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
REAL_JQ=$(command -v jq) || { echo "jq is required" >&2; exit 2; }
REAL_CAT=$(command -v cat) || REAL_CAT=/bin/cat
export STUB_REAL_JQ="$REAL_JQ" STUB_REAL_CAT="$REAL_CAT"
cat > "$T/stub/jq" <<'EOS'
#!/bin/bash
if [ -n "${STUB_JQ_FAIL_MATCH:-}" ]; then
  case "$*" in
    *"$STUB_JQ_FAIL_MATCH"*) echo "jq forced failure" >&2; exit 3;;
  esac
fi
exec "$STUB_REAL_JQ" "$@"
EOS
cat > "$T/stub/cat" <<'EOS'
#!/bin/bash
if [ -n "${STUB_CAT_FAIL_MATCH:-}" ]; then
  case "$*" in
    *"$STUB_CAT_FAIL_MATCH"*) if [ -s "$1" ]; then echo "cat forced failure" >&2; exit 1; fi;;
  esac
fi
exec "$STUB_REAL_CAT" "$@"
EOS
chmod +x "$T/stub/jq" "$T/stub/cat"
for p in setup bin shim prechecks automations bots; do cp -R "$D/$p" "$T/template/$p" || exit 2; done
cp -R "$D/ofs/scorers" "$T/template/ofs/scorers" || exit 2
cp "$D/docs/PLAYBOOK.md" "$T/template/docs/PLAYBOOK.md" || exit 2
cp -R "$D/docs/playbook" "$T/template/docs/playbook" || exit 2
cp -R "$D/policy/." "$T/template/policy/" || exit 2
cp "$D/VERSION" "$T/template/VERSION" || exit 2
git -C "$T/template" init -q -b main || exit 2
git -C "$T/template" add -A || exit 2
git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qm initial || exit 2
export HOME="$T/home"
SFT="$HOME/.orca/software-factory"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/checkout" CHECKS_RE='^(build|test)' "$T/template/setup/init.sh" </dev/null >"$T/install.log" 2>&1 || { cat "$T/install.log" >&2; exit 2; }
APP="$SFT/bin/owner-release.sh"
POLF="$SFT/intake-policy.json"
export STUB_LOG="$T/calls" STUB_GH_CALLED="$T/gh-called" STUB_STATE_DIR="$T/state" \
  STUB_PAGE_COUNTER="$T/page-counter" STUB_READ_COUNTER="$T/read-counter"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
one_json() { printf '%s' "$1" | jq -e -s 'length == 1 and (.[0] | type) == "object"' >/dev/null; }

jq '
  .enabled=true | .approvedByUser="2026-01-01" | .merge.approvedByUser="2026-01-01"
  | .linear.teams=["ENG","OPS"]
  | .linear.projects=["Test App","Other Project","Excluded Project"]
  | .linear.excludedProjects=["Excluded Project"]
  | .linear.excludedLabels=["needs-human","plan-approval-required","security","idea","spec-ready"]
  | .linear.eligibleStates=["Todo"]
  | .linear.onlyIssues=[] | .linear.excludedTitlePrefixes=[]
  | .forbiddenProviders=["none"]
  | .models |= with_entries(.value=["stub/a","stub/b"])
  | .ideas.models |= with_entries(.value=["stub/a","stub/b"])
  | .ideas.labels.idea="idea" | .ideas.labels.specReady="spec-ready" | .ideas.labels.childPlanLabel="plan-approval-required"
  | .limits.maxConcurrentImplementations=3 | .limits.maxRemediationAttempts=3 | .limits.maxHeldClaims=10
  | .merge.requiredCheckCount=2
  | .repositories["Test App"].path="'"$T/checkout"'" | .repositories["Test App"].slug="test-app"
  | .repositories["Test App"].team="ENG" | .repositories["Test App"].checksRe="^test" | .repositories["Test App"].requiredCheckCount=1
  | .repositories["Other Project"]={path:"'"$T/checkout"'",github:"acme/other",baseBranch:"main",slug:"other",team:"OPS",checksRe:"^test",requiredCheckCount:1}
  | .repositories["Excluded Project"]={path:"'"$T/checkout"'",github:"acme/excluded",baseBranch:"main",slug:"excluded",team:"ENG",checksRe:"^test",requiredCheckCount:1}
  | .dashboard.actions.release=true
' "$POLF" > "$T/fill.json" && cat "$T/fill.json" > "$POLF" || exit 2
cp -p "$POLF" "$T/base-policy.json"
printf '[{"idea":"IDEA-1","name":"Idea Project","repository":"Test App","github":"acme/test-app"}]\n' > "$T/base-projects.json"
printf '{"registration":{"idea":"IDEA-1","name":"Idea Project","repository":"Test App","github":"acme/test-app"},"plan":{"project":{"name":"Idea Project"}},"repository":"Test App","github":"acme/test-app"}\n' > "$T/base-receipt.json"
export STUB_PROJECTS_FILE="$T/state/projects.json" STUB_ISSUES_FILE="$T/state/issues.json"

reset_env() {
  : > "$STUB_LOG"; : > "$STUB_GH_CALLED"
  rm -f "$STUB_PAGE_COUNTER" "$STUB_READ_COUNTER"
  rm -rf "$SFT/state/claims"
  mkdir -p "$SFT/state/ideas"
  cp -p "$T/base-projects.json" "$SFT/state/projects.json"
  cp -p "$T/base-receipt.json" "$SFT/state/ideas/IDEA-1.project.json"
  cp -p "$T/base-policy.json" "$POLF"
  printf '[]\n' > "$STUB_ISSUES_FILE"
  printf '["Test App","Other Project","Idea Project"]\n' > "$STUB_STATE_DIR/projects.json"
  : > "$SFT/logs/factory.jsonl"
  rm -f "$SFT/state/replacing.json"
  rm -f "$SFT/state/running"/*.json 2>/dev/null || true
  rm -f "$STUB_STATE_DIR"/relations_*.json
  unset STUB_PAGED_PROJECT STUB_PAGE_PREFIX STUB_PAGE_FAIL_ON STUB_PAGE_SLEEP_ON STUB_PAGE_SLEEP_SECONDS
  unset STUB_LIST_FAIL_PROJECT STUB_LIST_TIMEOUT_PROJECT STUB_LIST_BADJSON_PROJECT STUB_LIST_PARTIAL_PROJECT STUB_LIST_TRUNCATED_PROJECT STUB_LIST_WORKSPACE_ERROR_PROJECT STUB_LIST_EXCLUDE_KEYS
  unset STUB_PROJECT_LIST_FAIL STUB_PROJECT_LIST_BAD STUB_PROJECT_LIST_PARTIAL
  unset STUB_REL_FAIL_KEY STUB_REL_TIMEOUT_KEY
  unset STUB_JQ_FAIL_MATCH STUB_CAT_FAIL_MATCH
  unset STUB_TICKET_READ_FAIL_KEY STUB_TICKET_READ_FAIL_ON_CALL STUB_TICKET_READ_TIMEOUT_KEY STUB_TICKET_READ_BAD_KEY STUB_TICKET_READ_WRONG_KEY STUB_TICKET_READ_NOTFOUND_KEY
  unset STUB_WRITE_FAIL_STEP STUB_WRITE_FAIL_APPLIED STUB_AGENT_ADD_STATE
  unset STUB_SIGNAL_ON STUB_SIGNAL_NAME
  export TEST_ORCA_TIMEOUT=5 TEST_DEADLINE=30
}
policy_set() { jq "$1" "$T/base-policy.json" > "$POLF"; }
set_issues() { printf '%s\n' "$1" > "$STUB_ISSUES_FILE"; }
add_issue() { # KEY PROJECT STATE TYPE LABELS_JSON [TITLE] [URL]
  local k=$1 proj=$2 st=$3 typ=$4 labels=$5 title=${6:-"Ticket $1"} url=${7:-"https://linear.app/acme/issue/$1"}
  jq --arg k "$k" --arg p "$proj" --arg s "$st" --arg t "$typ" --arg title "$title" --arg url "$url" --argjson labels "$labels" '
    . + [{identifier:$k, title:$title, url:$url, project:{name:$p}, state:{name:$s,type:$t}, labels:($labels | map({name:.}))}]
  ' "$STUB_ISSUES_FILE" > "$STUB_ISSUES_FILE.tmp" && mv "$STUB_ISSUES_FILE.tmp" "$STUB_ISSUES_FILE"
}
issue_set() { # KEY JQ_FILTER
  jq --arg k "$1" "map(if .identifier == \$k then ($2) else . end)" "$STUB_ISSUES_FILE" > "$STUB_ISSUES_FILE.tmp" && mv "$STUB_ISSUES_FILE.tmp" "$STUB_ISSUES_FILE"
}
issue_labels() { jq -r --arg k "$1" 'map(select(.identifier == $k))[0].labels | map(.name) | sort | join(",")' "$STUB_ISSUES_FILE"; }
issue_state() { jq -r --arg k "$1" 'map(select(.identifier == $k))[0].state.name' "$STUB_ISSUES_FILE"; }
make_claim() { # SLUG KEY JSON
  mkdir -p "$SFT/state/claims/$1/$2"
  printf '%s\n' "$3" > "$SFT/state/claims/$1/$2/state.json"
}
write_rel() { # KEY JSON
  printf '%s\n' "$2" > "$STUB_STATE_DIR/relations_$1.json"
}
run_cmd() {
  # shellcheck disable=SC2034 # used inside eval'd ok assertions
  out=$(env -u CLAUDECODE -u CLAUDE_CODE_ENTRYPOINT -u CLAUDE_CODE -u CLAUDE_CODE_IS_COWORK \
    -u OPENCODE_SESSION_ID -u OPENCODE_BIN_PATH -u OPENCODE -u AGENT -u AI_AGENT \
    -u CODEX_SANDBOX -u CODEX_CI -u CODEX_THREAD_ID \
    -u ORCA_SESSION_ID -u ORCA_AGENT_SESSION_ID -u ORCA_TASK_ID -u ORCA_DISPATCH_ID -u ORCA_WORKER -u FACTORY_WORKER \
    -u CI -u GITHUB_ACTIONS GH_TRY_FAST=1 \
    OWNER_RELEASE_ORCA_TIMEOUT="$TEST_ORCA_TIMEOUT" OWNER_RELEASE_DEADLINE="$TEST_DEADLINE" \
    "$APP" "$@" 2>"$T/err"); rc=$?
  # shellcheck disable=SC2034 # used inside eval'd ok assertions
  err=$(cat "$T/err")
}
SIGNALS="CLAUDECODE CLAUDE_CODE_ENTRYPOINT CLAUDE_CODE CLAUDE_CODE_IS_COWORK OPENCODE_SESSION_ID OPENCODE_BIN_PATH OPENCODE AGENT AI_AGENT CODEX_SANDBOX CODEX_CI CODEX_THREAD_ID ORCA_SESSION_ID ORCA_AGENT_SESSION_ID ORCA_TASK_ID ORCA_DISPATCH_ID ORCA_WORKER FACTORY_WORKER CI GITHUB_ACTIONS"
run_with_signal() { # SIGNAL ARGS...
  local sig=$1; shift
  local -a clears=()
  local v
  for v in $SIGNALS; do [ "$v" = "$sig" ] || clears+=(-u "$v"); done
  # shellcheck disable=SC2034 # used inside eval'd ok assertions
  out=$(env "${clears[@]}" "$sig=1" GH_TRY_FAST=1 \
    OWNER_RELEASE_ORCA_TIMEOUT="$TEST_ORCA_TIMEOUT" OWNER_RELEASE_DEADLINE="$TEST_DEADLINE" \
    "$APP" "$@" 2>"$T/err"); rc=$?
  # shellcheck disable=SC2034 # used inside eval'd ok assertions
  err=$(cat "$T/err")
}
write_calls() { grep -E '^orca linear (status set|label (add|remove))' "$STUB_LOG" 2>/dev/null || true; }
no_writes() { [ -z "$(write_calls)" ]; }
snapshot() { tree_stat "$1" | shasum | cut -c1-16; }

echo "--- validator and example policy"
"$D/bin/validate-policy.sh" "$T/base-policy.json" >"$T/base-val" 2>&1; rc=$?
ok "the test base policy passes validate-policy.sh with no FAIL" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/base-val'"
val_case() { jq "$1" "$T/base-policy.json" > "$T/vcase.json"; "$D/bin/validate-policy.sh" "$T/vcase.json" > "$T/vcase.out" 2>&1; VRC=$?; }
val_case '.dashboard.actions.release="yes"'
ok "validator fails a string dashboard.actions.release" "[ $VRC = 1 ] && grep -q '^FAIL  dashboard.actions.release' '$T/vcase.out'"
val_case '.dashboard.actions.release=true'
ok "validator accepts boolean dashboard.actions.release true" "[ $VRC = 0 ] && ! grep -q '^FAIL' '$T/vcase.out'"
val_case '.dashboard.actions.release=false'
ok "validator accepts boolean dashboard.actions.release false" "[ $VRC = 0 ] && ! grep -q '^FAIL' '$T/vcase.out'"
val_case 'del(.dashboard.actions.release)'
ok "validator accepts an absent dashboard.actions.release" "[ $VRC = 0 ] && ! grep -q '^FAIL' '$T/vcase.out'"
ok "the example policy ships dashboard.actions.release false" "jq -e '.dashboard.actions.release == false' '$D/policy/intake-policy.example.json' >/dev/null"

echo "--- arguments"
reset_env
run_cmd list
ok "list missing --json exits 2 bad-arguments with no orca call" "[ $rc = 2 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"bad-arguments\" and .ok==false' >/dev/null && [ ! -s '$STUB_LOG' ]"
run_cmd release ENG-1
ok "release missing --json exits 2 bad-arguments with no orca call" "[ $rc = 2 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"bad-arguments\"' >/dev/null && [ ! -s '$STUB_LOG' ]"
for bad_case in \
  'release|--json' \
  'release|eng-1|--json' \
  'release|BADKEY|--json' \
  'release|ENG-1|ENG-2|--json' \
  'release|ENG-1|--json|--bogus' \
  'release|ENG-1;touch|--json' \
  'release|$(touch pwned)|--json' \
  'list|--json|--json' \
  'list|extra|--json'; do
  IFS='|' read -ra parts <<< "$bad_case"
  run_cmd "${parts[@]}"
  ok "bad arguments '$bad_case' exit 2 with bad-arguments and no orca call" "[ $rc = 2 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"bad-arguments\"' >/dev/null && [ ! -s '$STUB_LOG' ]"
done
ok "a shell character key created no file" "[ ! -e '$T/pwned' ] && [ ! -e pwned ]"

echo "--- list content, filters, questions and read-only"
reset_env
add_issue ENG-1 "Test App" Todo unstarted '[]' 'Safe $(touch pwned) '"$(printf '\007')"' title' 'https://linear.app/acme/issue/ENG-1'
add_issue ENG-2 "Test App" Todo unstarted '["agent-ready"]'
add_issue ENG-3 "Test App" Todo unstarted '["idea"]'
add_issue ENG-4 "Test App" Todo unstarted '["spec-ready"]'
add_issue ENG-5 "Test App" Done completed '[]'
add_issue ENG-6 "Test App" Canceled canceled '[]'
add_issue ENG-7 "Test App" Todo unstarted '["needs-human"]'
add_issue ENG-8 "Test App" Todo unstarted '["needs-human"]'
add_issue ENG-9 "Test App" Todo unstarted '["needs-human"]'
add_issue OPS-1 "Other Project" "In Progress" started '[]' 'Other project ticket'
add_issue IDEA-2 "Idea Project" Todo unstarted '[]' 'Idea project ticket'
add_issue EX-1 "Excluded Project" Todo unstarted '[]'
add_issue ENG-10 "Test App" Backlog backlog '["security"]' 'Blocked ticket'
write_rel ENG-1 '[{"type":"blocks","direction":"inbound","relatedIssue":{"identifier":"ENG-2","state":null}}]'
write_rel ENG-10 '[{"type":"blocks","direction":"inbound","relatedIssue":{"identifier":"ENG-5","state":{"name":"Done"}}}]'
make_claim test-app ENG-7 '{"issue":"ENG-7","repo":"acme/test-app","stage":"released","heldQuestions":["Which color?","Which size?"],"heldOutcome":"escalated"}'
make_claim test-app ENG-8 '{"issue":"ENG-8","repo":"acme/test-app","stage":"released","heldQuestions":["Answered?"],"heldOutcome":"released"}'
printf '{bad claim\n' > "$SFT/state/claims/test-app/ENG-9/state.json" 2>/dev/null || true
mkdir -p "$SFT/state/claims/test-app/ENG-9"
printf '{bad claim\n' > "$SFT/state/claims/test-app/ENG-9/state.json"
policy_set '.dashboard.actions.release=false'
before=$(snapshot "$SFT")
run_cmd list --json
after=$(snapshot "$SFT")
ok "list works with the switch off and reports releaseEnabled false" "[ $rc = 0 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.ok==true and .code==\"ok\" and .releaseEnabled==false and .blockersComplete==true' >/dev/null"
ok "list writes no factory file and calls no gh" "[ '$before' = '$after' ] && [ ! -s '$STUB_GH_CALLED' ]"
ok "list makes no Linear write" "! grep -Eq '^orca linear (status set|label (add|remove)|comment|create|update)' '$STUB_LOG'"
ok "list reads the configured projects and never the excluded project" "grep -q '^orca linear list-issues --team ENG --project Test App ' '$STUB_LOG' && grep -q '^orca linear list-issues --team OPS --project Other Project ' '$STUB_LOG' && grep -q '^orca linear list-issues --team ENG --project Idea Project ' '$STUB_LOG' && ! grep -q 'Excluded Project' '$STUB_LOG'"
ok "list returns only unreleased owner tickets with project and state" "printf '%s' \"\$out\" | jq -e '[.tickets[].key] | sort == [\"ENG-1\",\"ENG-10\",\"ENG-7\",\"ENG-8\",\"ENG-9\",\"IDEA-2\",\"OPS-1\"]' >/dev/null"
ok "ticket rows carry the documented fields and projects" "printf '%s' \"\$out\" | jq -e '(.tickets | all(.[]; (keys == [\"blockers\",\"key\",\"needsHuman\",\"project\",\"questions\",\"questionsNote\",\"releasable\",\"state\",\"title\",\"url\"]))) and ((.tickets[] | select(.key==\"IDEA-2\") | .project) == \"Idea Project\") and ((.tickets[] | select(.key==\"OPS-1\") | .project) == \"Other Project\")' >/dev/null"
ok "a title with shell characters and control characters stays plain text and creates no file" "printf '%s' \"\$out\" | jq -e '.tickets[] | select(.key==\"ENG-1\") | (.title | contains(\"\$(touch pwned)\") and (test(\"[[:cntrl:]]\") | not) and length <= 200)' >/dev/null && [ ! -e '$T/pwned' ] && [ ! -e pwned ]"
ok "blockers resolve from the lists read and drop done blockers" "printf '%s' \"\$out\" | jq -e '(.tickets[] | select(.key==\"ENG-1\") | .blockers == [{\"key\":\"ENG-2\",\"state\":\"Todo\"}]) and (.tickets[] | select(.key==\"ENG-10\") | .blockers == [])' >/dev/null"
ok "needs-human questions are returned when recorded" "printf '%s' \"\$out\" | jq -e '(.tickets[] | select(.key==\"ENG-7\") | .needsHuman == true and .releasable == false and .questions == [\"Which color?\",\"Which size?\"] and .questionsNote == null)' >/dev/null"
ok "answered, malformed and missing claims get the Linear note" "printf '%s' \"\$out\" | jq -e '([.tickets[] | select(.key==\"ENG-8\" or .key==\"ENG-9\")] | all(.[]; .questions == [] and .questionsNote == \"Read the ticket in Linear.\" and .releasable == false))' >/dev/null"
ok "blocked and non needs-human tickets are releasable" "printf '%s' \"\$out\" | jq -e '(.tickets[] | select(.key==\"ENG-10\") | .releasable == true) and (.tickets[] | select(.key==\"ENG-1\") | .releasable == true)' >/dev/null"

reset_env
add_issue ENG-1 "Test App" Todo unstarted '[]'
add_issue ENG-3 "Test App" Done completed '[]'
write_rel ENG-1 '[{"type":"blocks","direction":"inbound","relatedIssue":{"identifier":"ENG-3","state":null}},{"type":"blocks","direction":"inbound","relatedIssue":{"identifier":"ENG-2","state":{"name":"Canceled"}}},{"type":"blocks","direction":"inbound","relatedIssue":{"identifier":"ENG-6","state":{"name":"Cancelled"}}},{"type":"blocks","direction":"inbound","relatedIssue":{"identifier":"ENG-4","state":{"name":"Duplicate"}}},{"type":"blocks","direction":"inbound","relatedIssue":{"identifier":"ENG-5","state":{"name":"Closed","type":"completed"}}}]'
run_cmd list --json
ok "only Done and Canceled blockers are dropped; cancelled, duplicate and completed-type blockers are kept" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '(.tickets[] | select(.key==\"ENG-1\") | .blockers == [{\"key\":\"ENG-6\",\"state\":\"Cancelled\"},{\"key\":\"ENG-4\",\"state\":\"Duplicate\"},{\"key\":\"ENG-5\",\"state\":\"Closed\"}])' >/dev/null"

reset_env
add_issue ENG-1 "Test App" Todo unstarted '[]'
add_issue ENG-2 "Test App" Todo unstarted '["agent-ready"]'
add_issue ENG-3 "Test App" Done completed '[]'
add_issue ENG-4 "Test App" Todo unstarted '["agent-ready"]'
add_issue ENG-5 "Test App" Todo unstarted '[]'
write_rel ENG-1 '[{"type":"blocks","direction":"inbound","relatedIssue":{"identifier":"ENG-2","state":null}},{"type":"blocks","direction":"inbound","relatedIssue":{"identifier":"ENG-3","state":{"name":"Done"}}}]'
write_rel ENG-5 '[{"type":"blocks","direction":"inbound","relatedIssue":{"identifier":"ENG-2","state":null}}]'
run_cmd list --json
ok "a blocker outside the lists is looked up once and an open blocker is kept" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '(.tickets[] | select(.key==\"ENG-1\") | .blockers == [{\"key\":\"ENG-2\",\"state\":\"Todo\"}])' >/dev/null && [ \"\$(grep -c '^orca linear issue ENG-2 --json$' '$STUB_LOG')\" = 0 ]"
add_issue BLK-1 "Excluded Project" "In Progress" started '[]'
write_rel ENG-1 '[{"type":"blocks","direction":"inbound","relatedIssue":{"identifier":"BLK-1","state":null}}]'
write_rel ENG-5 '[{"type":"blocks","direction":"inbound","relatedIssue":{"identifier":"BLK-1","state":null}}]'
: > "$STUB_LOG"
run_cmd list --json
ok "an open blocker looked up once is reused by another ticket" "[ $rc = 0 ] && [ \"\$(grep -c '^orca linear issue BLK-1 --json$' '$STUB_LOG')\" = 1 ] && printf '%s' \"\$out\" | jq -e '(.tickets[] | select(.key==\"ENG-1\") | .blockers == [{\"key\":\"BLK-1\",\"state\":\"In Progress\"}])' >/dev/null"
export STUB_REL_FAIL_KEY=ENG-5
run_cmd list --json
unset STUB_REL_FAIL_KEY
ok "an unreadable relation gives blockers null and blockersComplete false" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.blockersComplete == false and (.tickets[] | select(.key==\"ENG-5\") | .blockers == null) and (.tickets[] | select(.key==\"ENG-1\") | .blockers != null)' >/dev/null"

reset_env
add_issue ENG-1 "Test App" Todo unstarted '[]'
write_rel ENG-1 '[{"type":"blocks","direction":"inbound","relatedIssue":{"identifier":"BLK-9","state":null}}]'
export STUB_TICKET_READ_FAIL_KEY=BLK-9
run_cmd list --json
unset STUB_TICKET_READ_FAIL_KEY
ok "a failed blocker state lookup gives blockers null and blockersComplete false" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.blockersComplete == false and (.tickets[] | select(.key==\"ENG-1\") | .blockers == null)' >/dev/null"

reset_env
add_issue ENG-1 "Test App" Todo unstarted '[]'
add_issue ENG-6 "Test App" Todo unstarted '[]'
write_rel ENG-1 '[{"type":"blocks","direction":"inbound","relatedIssue":{"identifier":"BLK-9","state":null}}]'
write_rel ENG-6 '[{"type":"blocks","direction":"inbound","relatedIssue":{"identifier":"BLK-9","state":null}}]'
export STUB_TICKET_READ_FAIL_KEY=BLK-9
run_cmd list --json
unset STUB_TICKET_READ_FAIL_KEY
ok "a failed blocker state lookup is cached and looked up once for every ticket sharing it" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.blockersComplete == false and (([.tickets[] | select(.key==\"ENG-1\" or .key==\"ENG-6\") | .blockers == null] | all) and ([.tickets[] | select(.key==\"ENG-1\" or .key==\"ENG-6\")] | length == 2))' >/dev/null && [ \"\$(grep -c '^orca linear issue BLK-9 --json$' '$STUB_LOG')\" = 1 ]"

reset_env
add_issue ENG-1 "Test App" Todo unstarted '[]'
add_issue ENG-2 "Test App" Todo unstarted '[]'
write_rel ENG-1 '[]'
export STUB_REL_TIMEOUT_KEY=ENG-2 TEST_DEADLINE=1
run_cmd list --json
unset STUB_REL_TIMEOUT_KEY
export TEST_DEADLINE=30
ok "the overall deadline leaves timed-out blockers null and blockersComplete false" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.blockersComplete == false and (.tickets[] | select(.key==\"ENG-2\") | .blockers == null)' >/dev/null"

echo "--- list local failure and paging"
reset_env
add_issue ENG-1 "Test App" Todo unstarted '[]'
export STUB_JQ_FAIL_MATCH=raw.ndjson
run_cmd list --json
unset STUB_JQ_FAIL_MATCH
ok "a failed candidate jq step answers local-error with tickets null and exit 6" "[ $rc = 6 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.ok==false and .code==\"local-error\" and .tickets==null and .failedProjects==[]' >/dev/null"
reset_env
add_issue ENG-1 "Test App" Todo unstarted '[]'
export STUB_JQ_FAIL_MATCH=final.ndjson
run_cmd list --json
unset STUB_JQ_FAIL_MATCH
ok "a failed final assembly jq step answers local-error with tickets null and exit 6" "[ $rc = 6 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.ok==false and .code==\"local-error\" and .tickets==null and .failedProjects==[]' >/dev/null"
reset_env
add_issue ENG-1 "Test App" Todo unstarted '[]'
export STUB_CAT_FAIL_MATCH=list-page.ndjson
run_cmd list --json
unset STUB_CAT_FAIL_MATCH
ok "a failed page append answers linear-unreadable with tickets null and exit 6" "[ $rc = 6 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.ok==false and .code==\"linear-unreadable\" and .tickets==null and .failedProjects==[\"Test App\"]' >/dev/null"

make_page() { # N ISSUES_JSON META_EXTRA_JSON
  printf '{"ok":true,"result":{"issues":%s,"truncated":false,"meta":%s}}\n' "$2" "$3" > "$T/pages$1.json"
}
reset_env
add_issue ENG-1 "Test App" Todo unstarted '[]'
add_issue ENG-2 "Test App" Todo unstarted '[]'
add_issue ENG-3 "Test App" Todo unstarted '[]'
make_page 1 '[{"identifier":"ENG-1","title":"One","url":"https://linear.app/acme/issue/ENG-1","state":{"name":"Todo","type":"unstarted"},"labels":[]}]' '{"hasMore":true,"nextCursor":"c2","partial":false,"workspaceErrors":[]}'
make_page 2 '[{"identifier":"ENG-2","title":"Two","url":"https://linear.app/acme/issue/ENG-2","state":{"name":"Todo","type":"unstarted"},"labels":[]}]' '{"hasMore":true,"nextCursor":"c3","partial":false,"workspaceErrors":[]}'
make_page 3 '[{"identifier":"ENG-3","title":"Three","url":"https://linear.app/acme/issue/ENG-3","state":{"name":"Todo","type":"unstarted"},"labels":[]}]' '{"hasMore":false,"nextCursor":null,"partial":false,"workspaceErrors":[]}'
export STUB_PAGED_PROJECT="Test App" STUB_PAGE_PREFIX="$T/pages"
run_cmd list --json
ok "three pages are all read with cursors and returned" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '([.tickets[].key] | sort) == [\"ENG-1\",\"ENG-2\",\"ENG-3\"]' >/dev/null && grep -q -- '--cursor c2' '$STUB_LOG' && grep -q -- '--cursor c3' '$STUB_LOG'"
: > "$STUB_PAGE_COUNTER"; : > "$STUB_LOG"
export STUB_PAGE_FAIL_ON=2
run_cmd list --json
ok "a failing second page gives linear-unreadable, tickets null and the project name" "[ $rc = 6 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"linear-unreadable\" and .tickets==null and .failedProjects==[\"Test App\"]' >/dev/null"
unset STUB_PAGE_FAIL_ON
make_page 1 '[]' '{"hasMore":true,"partial":false,"workspaceErrors":[]}'
: > "$STUB_PAGE_COUNTER"
run_cmd list --json
ok "a missing cursor fails the project read" "[ $rc = 6 ] && printf '%s' \"\$out\" | jq -e '.tickets==null and .failedProjects==[\"Test App\"]' >/dev/null"
make_page 1 '[]' '{"hasMore":true,"nextCursor":"c2","partial":false,"workspaceErrors":[]}'
make_page 2 '[]' '{"hasMore":true,"nextCursor":"c2","partial":false,"workspaceErrors":[]}'
: > "$STUB_PAGE_COUNTER"; : > "$STUB_LOG"
run_cmd list --json
ok "a repeated cursor fails the project read" "[ $rc = 6 ] && printf '%s' \"\$out\" | jq -e '.tickets==null and .failedProjects==[\"Test App\"]' >/dev/null && [ \"\$(grep -c '^orca linear list-issues --team ENG --project Test App ' '$STUB_LOG')\" = 2 ]"
make_page 1 '[]' '{"hasMore":false,"partial":true,"workspaceErrors":[]}'
: > "$STUB_PAGE_COUNTER"
run_cmd list --json
ok "partial true fails the project read" "[ $rc = 6 ] && printf '%s' \"\$out\" | jq -e '.tickets==null' >/dev/null"
make_page 1 '[]' '{"hasMore":false,"partial":false,"workspaceErrors":["bad"]}'
: > "$STUB_PAGE_COUNTER"
run_cmd list --json
ok "non-empty workspaceErrors fails the project read" "[ $rc = 6 ] && printf '%s' \"\$out\" | jq -e '.tickets==null' >/dev/null"
printf '{"ok":true,"result":{"issues":[],"truncated":true,"meta":{"hasMore":false,"partial":false,"workspaceErrors":[]}}}\n' > "$T/pages1.json"
: > "$STUB_PAGE_COUNTER"
run_cmd list --json
ok "truncated true without a next page fails the project read" "[ $rc = 6 ] && printf '%s' \"\$out\" | jq -e '.tickets==null' >/dev/null"
make_page 1 '[]' '{"hasMore":false,"partial":false,"workspaceErrors":[]}'
: > "$STUB_PAGE_COUNTER"
export STUB_PAGE_SLEEP_ON=1 STUB_PAGE_SLEEP_SECONDS=5 TEST_ORCA_TIMEOUT=1
run_cmd list --json
ok "a timed out list read fails the project read" "[ $rc = 6 ] && printf '%s' \"\$out\" | jq -e '.tickets==null and .failedProjects==[\"Test App\"]' >/dev/null"
export TEST_ORCA_TIMEOUT=5
unset STUB_PAGE_SLEEP_ON STUB_PAGE_SLEEP_SECONDS STUB_PAGED_PROJECT STUB_PAGE_PREFIX

reset_env
add_issue ENG-1 "Test App" Todo unstarted '[]'
add_issue OPS-1 "Other Project" Todo unstarted '[]'
export STUB_LIST_FAIL_PROJECT="Other Project"
run_cmd list --json
ok "one project of two failing names only that project and returns no tickets" "[ $rc = 6 ] && printf '%s' \"\$out\" | jq -e '.code==\"linear-unreadable\" and .tickets==null and .failedProjects==[\"Other Project\"]' >/dev/null"
unset STUB_LIST_FAIL_PROJECT

reset_env
add_issue ENG-1 "Test App" Todo unstarted '[]'
printf '["Renamed Project","Other Project","Idea Project"]\n' > "$STUB_STATE_DIR/projects.json"
export STUB_LIST_EXCLUDE_KEYS=ENG-1
run_cmd list --json
ok "a renamed project absent from the project list fails the read" "[ $rc = 6 ] && printf '%s' \"\$out\" | jq -e '.tickets==null and .failedProjects==[\"Test App\"]' >/dev/null"
unset STUB_LIST_EXCLUDE_KEYS

reset_env
printf '{bad registry\n' > "$SFT/state/projects.json"
run_cmd list --json
ok "an unreadable project registry answers projects-unreadable for list" "[ $rc = 3 ] && printf '%s' \"\$out\" | jq -e '.code==\"projects-unreadable\" and .tickets==null' >/dev/null"
run_cmd release ENG-1 --json
ok "an unreadable project registry answers projects-unreadable for release" "[ $rc = 3 ] && printf '%s' \"\$out\" | jq -e '.code==\"projects-unreadable\"' >/dev/null"

echo "--- switch"
reset_env
add_issue ENG-1 "Test App" Backlog backlog '["plan-approval-required"]'
for pair in \
  'missing|del(.dashboard.actions.release)' \
  'false|.dashboard.actions.release=false' \
  'string|.dashboard.actions.release="true"' \
  'number|.dashboard.actions.release=1' \
  'null|.dashboard.actions.release=null'; do
  IFS='|' read -r label filter <<< "$pair"
  reset_env
  add_issue ENG-1 "Test App" Backlog backlog '["plan-approval-required"]'
  policy_set "$filter"
  run_cmd list --json
  ok "list reports releaseEnabled false for a $label switch" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.ok==true and .releaseEnabled==false' >/dev/null"
  run_cmd release ENG-1 --json
  ok "release refuses a $label switch with switch-off and zero writes" "[ $rc = 4 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"switch-off\" and .ok==false and .changed==false' >/dev/null && no_writes"
done

echo "--- release success and repeats"
reset_env
add_issue ENG-1 "Test App" Backlog backlog '["plan-approval-required","security","keep-me"]' 'Keep title' 'https://linear.app/acme/issue/ENG-1'
write_rel ENG-1 '[{"type":"blocks","direction":"inbound","relatedIssue":{"identifier":"ENG-2","state":{"name":"Todo"}}}]'
run_cmd release ENG-1 --json
ok "release from Backlog exits 0 released with one JSON" "[ $rc = 0 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.ok==true and .changed==true and .code==\"released\" and .ticket==\"ENG-1\" and .project==\"Test App\" and .steps=={\"state\":\"done\",\"planApproval\":\"done\",\"agentReady\":\"done\"}' >/dev/null"
ok "release makes exactly three writes in order state, plan remove, agent add" "[ \"\$(write_calls | tr '\n' '|')\" = 'orca linear status set ENG-1 --to Todo|orca linear label remove ENG-1 --label plan-approval-required|orca linear label add ENG-1 --label agent-ready|' ]"
ok "release leaves state Todo and adds agent-ready while keeping other labels" "[ \"\$(issue_state ENG-1)\" = Todo ] && [ \"\$(issue_labels ENG-1)\" = 'agent-ready,keep-me,security' ]"
ok "release reports security in remainingExcludedLabels and in the message" "printf '%s' \"\$out\" | jq -e '.remainingExcludedLabels == [\"security\"] and (.message | contains(\"security\"))' >/dev/null"
ok "release message says the factory waits for any blockers" "printf '%s' \"\$out\" | jq -e '.message | contains(\"The factory waits for any blockers before it takes the ticket.\")' >/dev/null"
ok "release leaves title, url and project unchanged" "jq -e 'map(select(.identifier==\"ENG-1\"))[0] | .title==\"Keep title\" and .url==\"https://linear.app/acme/issue/ENG-1\" and .project.name==\"Test App\"' '$STUB_ISSUES_FILE' >/dev/null"
ok "release writes one owner-release log line" "[ \"\$(wc -l < '$SFT/logs/factory.jsonl' | tr -d ' ')\" = 1 ] && tail -n 1 '$SFT/logs/factory.jsonl' | jq -e '.stage==\"owner-release\" and .issue==\"ENG-1\" and .code==\"released\"' >/dev/null"
ok "release does not check blockers" "! grep -q -- '--relations' '$STUB_LOG'"
: > "$STUB_LOG"
run_cmd release ENG-1 --json
ok "repeating a release makes no write and answers already-released" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.code==\"already-released\" and .changed==false and .steps=={\"state\":\"already\",\"planApproval\":\"already\",\"agentReady\":\"already\"}' >/dev/null && no_writes"

reset_env
add_issue ENG-1 "Test App" Todo unstarted '["plan-approval-required"]'
run_cmd release ENG-1 --json
ok "a Todo ticket makes no state write" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.code==\"released\" and .steps.state==\"already\" and .steps.planApproval==\"done\" and .steps.agentReady==\"done\"' >/dev/null && ! grep -q 'orca linear status set' '$STUB_LOG' && [ \"\$(write_calls | wc -l | tr -d ' ')\" = 2 ]"

reset_env
add_issue ENG-1 "Test App" Backlog backlog '["plan-approval-required"]'
policy_set '.linear.eligibleStates=["Ready"]'
run_cmd release ENG-1 --json
ok "a custom eligible state is used for the state write" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.code==\"released\"' >/dev/null && grep -q '^orca linear status set ENG-1 --to Ready$' '$STUB_LOG' && [ \"\$(issue_state ENG-1)\" = Ready ]"

reset_env
add_issue ENG-1 "Test App" "In Progress" started '["agent-ready"]'
run_cmd release ENG-1 --json
ok "an agent-ready In Progress ticket is not moved" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.code==\"already-released\" and .changed==false' >/dev/null && no_writes"

reset_env
add_issue ENG-1 "Test App" Backlog backlog '["plan-approval-required"]'
export STUB_AGENT_ADD_STATE="In Progress"
run_cmd release ENG-1 --json
unset STUB_AGENT_ADD_STATE
ok "a ticket claimed after agent-ready is added answers released, not partly-released" "[ $rc = 0 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"released\" and .ok==true and .changed==true and .steps=={\"state\":\"done\",\"planApproval\":\"done\",\"agentReady\":\"done\"}' >/dev/null && [ \"\$(issue_state ENG-1)\" = 'In Progress' ]"

reset_env
add_issue ENG-1 "Test App" Todo unstarted '["plan-approval-required"]'
export STUB_AGENT_ADD_STATE="In Progress"
run_cmd release ENG-1 --json
unset STUB_AGENT_ADD_STATE
ok "a Todo ticket claimed after agent-ready is added answers released with state already" "[ $rc = 0 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"released\" and .ok==true and .changed==true and .steps=={\"state\":\"already\",\"planApproval\":\"done\",\"agentReady\":\"done\"}' >/dev/null && [ \"\$(issue_state ENG-1)\" = 'In Progress' ]"

reset_env
add_issue ENG-1 "Test App" Backlog backlog '["plan-approval-required"]'
policy_set '.ideas.labels.childPlanLabel="custom-plan"'
issue_set ENG-1 '.labels=[{name:"custom-plan"}]'
run_cmd release ENG-1 --json
ok "the configured plan label is removed" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.code==\"released\"' >/dev/null && grep -q '^orca linear label remove ENG-1 --label custom-plan$' '$STUB_LOG'"

echo "--- refusals"
reset_env
add_issue ENG-1 "Test App" Backlog backlog '["plan-approval-required"]'
for sig in $SIGNALS; do
  : > "$STUB_LOG"
  run_with_signal "$sig" release ENG-1 --json
  ok "an agent session with $sig refuses with exit 4 agent-session and no orca call" "[ $rc = 4 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"agent-session\" and .ok==false' >/dev/null && [ ! -s '$STUB_LOG' ]"
done
# shellcheck disable=SC2034 # used inside eval'd ok assertion
out=$(env -u CLAUDECODE -u CLAUDE_CODE_ENTRYPOINT -u CLAUDE_CODE -u CLAUDE_CODE_IS_COWORK \
  -u OPENCODE_SESSION_ID -u OPENCODE_BIN_PATH -u OPENCODE -u AGENT -u AI_AGENT \
  -u CODEX_SANDBOX -u CODEX_CI -u CODEX_THREAD_ID \
  -u ORCA_SESSION_ID -u ORCA_AGENT_SESSION_ID -u ORCA_TASK_ID -u ORCA_DISPATCH_ID -u ORCA_WORKER -u FACTORY_WORKER \
  -u CI -u GITHUB_ACTIONS ORCA_SESSION_ID=agent-list GH_TRY_FAST=1 "$APP" list --json 2>"$T/err"); rc=$?
ok "list still works from an agent session" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.ok==true and .code==\"ok\"' >/dev/null"

refuse_case() { # LABEL KEY EXPECTED_EXIT EXPECTED_CODE
  local label=$1 key=$2 want_rc=$3 want_code=$4
  : > "$STUB_LOG"
  run_cmd release "$key" --json
  ok "$label refuses with $want_code, exit $want_rc and zero writes" "[ $rc = $want_rc ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e --arg c '$want_code' '.code==\$c and .changed==false' >/dev/null && no_writes"
}
reset_env
add_issue ENG-1 "Unknown Project" Todo unstarted '[]'
refuse_case "an unknown project" ENG-1 4 unknown-project
reset_env
add_issue ENG-1 "Test App" Todo unstarted '["plan-approval-required"]'
issue_set ENG-1 '.project=null'
: > "$STUB_LOG"
run_cmd release ENG-1 --json
ok "a ticket with no project refuses unknown-project with project null and zero writes" "[ $rc = 4 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"unknown-project\" and .project==null and .changed==false' >/dev/null && no_writes"
reset_env
add_issue ENG-1 "Test App" Todo unstarted '["plan-approval-required"]'
issue_set ENG-1 'del(.project)'
: > "$STUB_LOG"
run_cmd release ENG-1 --json
ok "a ticket with a missing project field refuses unknown-project with zero writes" "[ $rc = 4 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"unknown-project\" and .project==null and .changed==false' >/dev/null && no_writes"
reset_env
add_issue ENG-1 "Test App" Done completed '[]'
refuse_case "a Done ticket" ENG-1 4 finished
reset_env
add_issue ENG-1 "Test App" Todo unstarted '["idea"]'
refuse_case "an idea ticket" ENG-1 4 idea
reset_env
add_issue ENG-1 "Test App" Todo unstarted '["spec-ready"]'
refuse_case "a spec-ready ticket" ENG-1 4 idea
reset_env
add_issue ENG-1 "Test App" Todo unstarted '["needs-human","plan-approval-required"]'
refuse_case "a needs-human ticket" ENG-1 4 needs-human
ok "needs-human is never removed" "grep -qx 'needs-human' <<< \"\$(printf '%s' \"\$(issue_labels ENG-1)\" | tr ',' '\n')\""
reset_env
add_issue ENG-1 "Test App" Todo unstarted '["plan-approval-required"]'
export STUB_LIST_EXCLUDE_KEYS=ENG-1
refuse_case "a ticket absent from the owner list" ENG-1 4 not-owner-ticket
unset STUB_LIST_EXCLUDE_KEYS
reset_env
add_issue ENG-1 "Test App" Todo unstarted '["plan-approval-required"]'
make_claim test-app ENG-1 '{"issue":"ENG-1","repo":"acme/test-app","stage":"dev"}'
refuse_case "a ticket with an active claim" ENG-1 4 already-started
reset_env
add_issue ENG-1 "Test App" "In Progress" started '["agent-ready","plan-approval-required"]'
refuse_case "an agent-ready started ticket with a plan label" ENG-1 4 already-started
reset_env
add_issue ENG-1 "Test App" Todo unstarted '["plan-approval-required"]'
make_claim test-app ENG-1 '{bad claim'
refuse_case "an unreadable claim" ENG-1 3 claim-unreadable

reset_env
add_issue ENG-1 "Test App" Todo unstarted '[]'
export STUB_TICKET_READ_FAIL_KEY=ENG-1
refuse_case "a failed ticket read" ENG-1 6 ticket-unreadable
unset STUB_TICKET_READ_FAIL_KEY
export STUB_TICKET_READ_NOTFOUND_KEY=ENG-1
refuse_case "a not-found ticket answer" ENG-1 6 ticket-unreadable
unset STUB_TICKET_READ_NOTFOUND_KEY
export STUB_TICKET_READ_BAD_KEY=ENG-1
refuse_case "malformed ticket fields" ENG-1 6 ticket-unreadable
unset STUB_TICKET_READ_BAD_KEY
export STUB_TICKET_READ_WRONG_KEY=ENG-1
refuse_case "a returned identifier other than KEY" ENG-1 6 ticket-unreadable
unset STUB_TICKET_READ_WRONG_KEY
export STUB_LIST_FAIL_PROJECT="Test App"
refuse_case "a failed owner list read" ENG-1 6 linear-unreadable
unset STUB_LIST_FAIL_PROJECT

reset_env
printf '{bad policy\n' > "$POLF"
run_cmd list --json
ok "an unreadable policy answers policy-unreadable for list" "[ $rc = 3 ] && printf '%s' \"\$out\" | jq -e '.code==\"policy-unreadable\" and .tickets==null' >/dev/null"
run_cmd release ENG-1 --json
ok "an unreadable policy answers policy-unreadable for release" "[ $rc = 3 ] && printf '%s' \"\$out\" | jq -e '.code==\"policy-unreadable\"' >/dev/null"
policy_set 'del(.linear.eligibleStates)'
run_cmd list --json
ok "a missing eligibleStates answers policy-unreadable" "[ $rc = 3 ] && printf '%s' \"\$out\" | jq -e '.code==\"policy-unreadable\"' >/dev/null"
policy_set '.linear.eligibleStates="Todo"'
run_cmd release ENG-1 --json
ok "a non-list eligibleStates answers policy-unreadable" "[ $rc = 3 ] && printf '%s' \"\$out\" | jq -e '.code==\"policy-unreadable\"' >/dev/null"

reset_env
add_issue ENG-1 "Test App" Backlog backlog '["plan-approval-required"]'
jq -nc --arg owner "orca-factory-update:999" --arg setAt "$(date -u +%FT%TZ)" --arg target "$SFT" \
  '{owner:$owner,setAt:$setAt,target:$target}' > "$SFT/state/replacing.json"
run_cmd list --json
ok "list during a live replacement exits 4 update-running" "[ $rc = 4 ] && printf '%s' \"\$out\" | jq -e '.code==\"update-running\" and .tickets==null' >/dev/null && [ ! -s '$STUB_LOG' ]"
run_cmd release ENG-1 --json
ok "release during a live replacement exits 4 update-running and writes nothing" "[ $rc = 4 ] && printf '%s' \"\$out\" | jq -e '.code==\"update-running\" and .changed==false' >/dev/null && no_writes && [ -z \"\$(find '$SFT/state/running' -maxdepth 1 -type f -name '*.json' -print 2>/dev/null)\" ]"
rm -f "$SFT/state/replacing.json"

echo "--- partial writes and unconfirmed"
reset_env
add_issue ENG-1 "Test App" Backlog backlog '["plan-approval-required"]'
export STUB_WRITE_FAIL_STEP=state
run_cmd release ENG-1 --json
ok "a failed state write stops the other writes and answers release-failed" "[ $rc = 6 ] && printf '%s' \"\$out\" | jq -e '.code==\"release-failed\" and .changed==false and .steps=={\"state\":\"failed\",\"planApproval\":\"not-tried\",\"agentReady\":\"not-tried\"}' >/dev/null && [ \"\$(write_calls | wc -l | tr -d ' ')\" = 1 ] && [ \"\$(issue_state ENG-1)\" = Backlog ]"

reset_env
add_issue ENG-1 "Test App" Todo unstarted '["plan-approval-required"]'
export STUB_WRITE_FAIL_STEP=plan
run_cmd release ENG-1 --json
ok "a failed plan label removal answers release-failed and skips agent-ready" "[ $rc = 6 ] && printf '%s' \"\$out\" | jq -e '.code==\"release-failed\" and .steps=={\"state\":\"already\",\"planApproval\":\"failed\",\"agentReady\":\"not-tried\"}' >/dev/null && ! grep -q 'label add' '$STUB_LOG' && [ \"\$(issue_labels ENG-1)\" = plan-approval-required ]"

reset_env
add_issue ENG-1 "Test App" Todo unstarted '["plan-approval-required"]'
export STUB_WRITE_FAIL_STEP=agent
run_cmd release ENG-1 --json
ok "a failed agent-ready add after plan removal answers partly-released with done and left names" "[ $rc = 7 ] && printf '%s' \"\$out\" | jq -e '.code==\"partly-released\" and .ok==false and .changed==true and .steps=={\"state\":\"already\",\"planApproval\":\"done\",\"agentReady\":\"failed\"} and (.message | contains(\"Done\") and contains(\"Left\") and contains(\"safe\") and contains(\"The factory waits for any blockers\"))' >/dev/null && [ \"\$(issue_labels ENG-1)\" = '' ]"
unset STUB_WRITE_FAIL_STEP
: > "$STUB_LOG"
run_cmd release ENG-1 --json
ok "a rerun completes a partial release and writes only agent-ready" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.code==\"released\" and .steps=={\"state\":\"already\",\"planApproval\":\"already\",\"agentReady\":\"done\"}' >/dev/null && [ \"\$(write_calls | tr '\n' '|')\" = 'orca linear label add ENG-1 --label agent-ready|' ]"

reset_env
add_issue ENG-1 "Test App" Backlog backlog '["plan-approval-required"]'
export STUB_WRITE_FAIL_STEP=state STUB_WRITE_FAIL_APPLIED=1
run_cmd release ENG-1 --json
ok "a state write that failed but applied is reported from the fresh read as partly-released" "[ $rc = 7 ] && printf '%s' \"\$out\" | jq -e '.code==\"partly-released\" and .changed==true and .steps=={\"state\":\"done\",\"planApproval\":\"not-tried\",\"agentReady\":\"not-tried\"}' >/dev/null && [ \"\$(issue_state ENG-1)\" = Todo ]"

reset_env
add_issue ENG-1 "Test App" Todo unstarted '["plan-approval-required"]'
export STUB_WRITE_FAIL_STEP=plan STUB_WRITE_FAIL_APPLIED=1
run_cmd release ENG-1 --json
ok "a plan removal that failed but applied is reported from the fresh read as partly-released" "[ $rc = 7 ] && printf '%s' \"\$out\" | jq -e '.code==\"partly-released\" and .steps=={\"state\":\"already\",\"planApproval\":\"done\",\"agentReady\":\"not-tried\"}' >/dev/null && [ \"\$(issue_labels ENG-1)\" = '' ]"

reset_env
add_issue ENG-1 "Test App" Todo unstarted '["plan-approval-required"]'
export STUB_WRITE_FAIL_STEP=agent STUB_WRITE_FAIL_APPLIED=1
run_cmd release ENG-1 --json
ok "an agent-ready add that failed but applied is reported from the fresh read as released" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.code==\"released\" and .changed==true and .steps=={\"state\":\"already\",\"planApproval\":\"done\",\"agentReady\":\"done\"}' >/dev/null && [ \"\$(issue_labels ENG-1)\" = agent-ready ]"

reset_env
add_issue ENG-1 "Test App" Todo unstarted '["plan-approval-required"]'
export STUB_TICKET_READ_FAIL_ON_CALL=2
run_cmd release ENG-1 --json
unset STUB_TICKET_READ_FAIL_ON_CALL
ok "a failed second read answers unconfirmed with changed null and unknown steps" "[ $rc = 7 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"unconfirmed\" and .ok==false and .changed==null and .steps=={\"state\":\"unknown\",\"planApproval\":\"unknown\",\"agentReady\":\"unknown\"}' >/dev/null"
ok "an unconfirmed result writes one owner-release log line" "[ \"\$(wc -l < '$SFT/logs/factory.jsonl' | tr -d ' ')\" = 1 ] && tail -n 1 '$SFT/logs/factory.jsonl' | jq -e '.stage==\"owner-release\" and .code==\"unconfirmed\"' >/dev/null"

echo "--- signals"
for sig in TERM INT HUP; do
  case "$sig" in TERM) want=143;; INT) want=130;; HUP) want=129;; esac
  reset_env
  add_issue ENG-1 "Test App" Todo unstarted '["plan-approval-required"]'
  export STUB_SIGNAL_ON="linear issue ENG-1 --json" STUB_SIGNAL_NAME="$sig"
  run_cmd release ENG-1 --json
  unset STUB_SIGNAL_ON STUB_SIGNAL_NAME
  ok "a $sig before the first write exits $want interrupted with nothing changed" "[ $rc = $want ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"interrupted\" and .ok==false and .changed==false' >/dev/null && no_writes && [ \"\$(issue_labels ENG-1)\" = plan-approval-required ]"
done
for sig in TERM INT HUP; do
  reset_env
  add_issue ENG-1 "Test App" Backlog backlog '["plan-approval-required"]'
  export STUB_SIGNAL_ON="linear status set ENG-1" STUB_SIGNAL_NAME="$sig"
  run_cmd release ENG-1 --json
  unset STUB_SIGNAL_ON STUB_SIGNAL_NAME
  ok "a $sig after the first write is ignored and the release finishes" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.code==\"released\" and .ok==true' >/dev/null && [ \"\$(write_calls | wc -l | tr -d ' ')\" = 3 ] && [ \"\$(issue_labels ENG-1)\" = agent-ready ]"
done

echo "--- contract documents"
DOC="$D/docs/OWNER-RELEASE-JSON.md"
ok "docs/OWNER-RELEASE-JSON.md exists and links STATUS-JSON.md" "[ -f '$DOC' ] && grep -Fq '[STATUS-JSON.md](STATUS-JSON.md)' '$DOC'"
for code in ok bad-arguments policy-unreadable projects-unreadable update-running agent-session switch-off ticket-unreadable unknown-project finished idea needs-human not-owner-ticket already-started claim-unreadable linear-unreadable local-error already-released released partly-released release-failed unconfirmed interrupted; do
  ok "the contract documents code $code" "grep -Fq -- '$code' '$DOC'"
done
for ec in 143 130 129; do
  ok "the contract lists exit code $ec with interrupted" "grep -Eq '\\| $ec \\|[^|]*interrupted' '$DOC'"
done
for sig in $SIGNALS; do
  ok "the contract names agent signal $sig" "grep -Fq -- '$sig' '$DOC'"
done
ok "docs/POLICY.md documents dashboard.actions.release" "grep -Fq 'dashboard.actions.release' '$D/docs/POLICY.md'"
ok "docs/GLOSSARY.md documents dashboard.actions.release" "grep -Fq 'dashboard.actions.release' '$D/docs/GLOSSARY.md'"
ok "README.md lists docs/OWNER-RELEASE-JSON.md" "grep -Fq 'docs/OWNER-RELEASE-JSON.md' '$D/README.md'"
ok "docs/playbook/release-and-holds.md describes list, release, switch and bots" "grep -Fq 'owner-release.sh list' '$D/docs/playbook/release-and-holds.md' && grep -Fq 'owner-release.sh release' '$D/docs/playbook/release-and-holds.md' && grep -Fq 'dashboard.actions.release' '$D/docs/playbook/release-and-holds.md' && grep -Fq 'bots must never run' '$D/docs/playbook/release-and-holds.md'"
ok "docs/guide/releasing-tickets.md describes list, release, switch and bots" "grep -Fq 'owner-release.sh list' '$D/docs/guide/releasing-tickets.md' && grep -Fq 'owner-release.sh release' '$D/docs/guide/releasing-tickets.md' && grep -Fq 'dashboard.actions.release' '$D/docs/guide/releasing-tickets.md' && grep -Fq 'bots must never run' '$D/docs/guide/releasing-tickets.md'"
ok "docs/STATUS-JSON.md names owner-release and links OWNER-RELEASE-JSON.md" "grep -Fq 'owner-release' '$D/docs/STATUS-JSON.md' && grep -Fq '[OWNER-RELEASE-JSON.md](OWNER-RELEASE-JSON.md)' '$D/docs/STATUS-JSON.md'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
