#!/bin/bash
# tests/status-remote-suite.sh [REPO_DIR]
# Tests bin/status.sh --json --remote: Linear titles and URLs, needs-human owner queue rows,
# GitHub pull request state and check summaries, independent source failures, timeouts,
# released claim rules, GitLab nulls, privacy, read-only behaviour, lookup caps and scratch cleanup.
# Uses a fake HOME, stub gh, glab and orca on PATH. Never touches real ~/.orca, Linear, GitHub or the network.
set -uo pipefail
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/portable.sh" || exit 2
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-status-remote-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/log"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
STATUS="$D/bin/status.sh"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
okj() { if jq -e "$2" "$3" >/dev/null 2>&1; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'STUB'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
if [ -n "${STUB_GH_SLEEP:-}" ]; then sleep "$STUB_GH_SLEEP"; fi
JQEXPR=""; JSONFIELDS=""; prev=""
for a in "$@"; do
  [ "$prev" = "--jq" ] && JQEXPR="$a"
  [ "$prev" = "--json" ] && JSONFIELDS="$a"
  prev="$a"
done
if [ "$1 $2" != "pr view" ]; then echo "UNEXPECTED gh $*" >> "$STUB_LOG"; exit 99; fi
num=$3; repo=$5; key="$repo#$num"
entry=$(printf '%s' "${STUB_PR_MAP:-}" | jq -c --arg k "$key" '.[$k] // empty' 2>/dev/null)
[ -n "$entry" ] || entry='{"state":"OPEN","isDraft":false,"statusCheckRollup":[]}'
if [ "$JSONFIELDS" = "state,isDraft,additions,deletions" ]; then
  if [ "${STUB_GH_FAIL_VIEW:-0}" = "1" ] || [ "${STUB_GH_FAIL_ALL:-0}" = "1" ]; then echo "stub view failure" >&2; exit 1; fi
  raw=$(printf '%s' "$entry" | jq -c '{state: (.state // "OPEN"), isDraft: (.isDraft // false), additions: (.additions // null), deletions: (.deletions // null)}')
elif [ "$JSONFIELDS" = "statusCheckRollup" ]; then
  if [ "${STUB_GH_FAIL_CHECKS:-0}" = "1" ] || [ "${STUB_GH_FAIL_ALL:-0}" = "1" ]; then echo "stub checks failure" >&2; exit 1; fi
  raw=$(printf '%s' "$entry" | jq -c '{statusCheckRollup: (.statusCheckRollup // [])}')
elif [ "$JSONFIELDS" = "headRefOid" ]; then
  if [ "${STUB_GH_FAIL_HEAD:-0}" = "1" ] || [ "${STUB_GH_FAIL_ALL:-0}" = "1" ]; then echo "stub head failure" >&2; exit 1; fi
  raw=$(printf '%s' "$entry" | jq -c '{headRefOid: (.headSha // null)}')
else
  echo "UNEXPECTED gh $*" >> "$STUB_LOG"; exit 99
fi
if [ -n "$JQEXPR" ]; then printf '%s' "$raw" | jq -c "$JQEXPR"; else printf '%s\n' "$raw"; fi
STUB
cat > "$T/stub/glab" <<'STUB'
#!/bin/bash
echo "glab $*" >> "$STUB_LOG"
exit 0
STUB
cat > "$T/stub/orca" <<'STUB'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$*" in
  "automations list --json")
    printf '%s\n' "${STUB_ORCA_AUTOMATIONS:-{\"ok\":true,\"result\":{\"automations\":[]\}}}"
    ;;
  "automations runs --id "*" --limit 1 --json")
    printf '%s\n' '{"ok":true,"result":{"runs":[]}}'
    ;;
  "orchestration worker-show --dispatch "*" --json --full")
    printf '%s\n' '{"ok":true,"result":{"stage":"running"}}'
    ;;
  "linear issue "*" --json")
    if [ "${STUB_LINEAR_FAIL:-0}" = "1" ]; then exit 1; fi
    key=$3
    if [ -n "${STUB_LINEAR_ISSUES:-}" ]; then
      resp=$(printf '%s' "$STUB_LINEAR_ISSUES" | jq -c --arg k "$key" '.[$k] // empty' 2>/dev/null)
      if [ -n "$resp" ]; then printf '%s\n' "$resp"; exit 0; fi
    fi
    printf '{"result":{"issue":{"identifier":"%s","title":null,"url":null,"state":{"type":null},"labels":[]}}}\n' "$key"
    ;;
  "linear list-issues "*)
    if [ "${STUB_LINEAR_FAIL:-0}" = "1" ]; then exit 1; fi
    team=""; prev=""
    for a in "$@"; do [ "$prev" = "--team" ] && team="$a"; prev="$a"; done
    if [ -n "${STUB_NEEDS_MAP:-}" ]; then
      resp=$(printf '%s' "$STUB_NEEDS_MAP" | jq -c --arg t "$team" '.[$t] // empty' 2>/dev/null)
      if [ -n "$resp" ]; then printf '{"result":{"issues":%s}}\n' "$resp"; exit 0; fi
    fi
    printf '%s\n' '{"result":{"issues":[]}}'
    ;;
  "bot item list --bot Factory Lead --status needs-you --limit 50 --json")
    printf '%s\n' '{"ok":true,"result":{"botId":"remote-bot","items":[]}}'
    ;;
  "bot item list --bot Factory Lead --status needs-you --limit 50 --json --cursor "*)
    printf '%s\n' '{"ok":true,"result":{"botId":"remote-bot","items":[]}}'
    ;;
  "bot item show "*" --json")
    printf '%s\n' '{"ok":true,"result":{"item":{},"events":[]}}'
    ;;
  "linear "*) echo "UNEXPECTED orca $*" >> "$STUB_LOG"; exit 99;;
esac
exit 0
STUB
chmod +x "$T/stub/"*
export STUB_LOG="$T/log/calls"
STUB_LINEAR_ISSUES="" STUB_NEEDS_MAP="" STUB_PR_MAP=""
unset STUB_PR_MAP STUB_NEEDS_MAP STUB_LINEAR_ISSUES STUB_LINEAR_FAIL STUB_GH_FAIL_VIEW STUB_GH_FAIL_CHECKS STUB_GH_FAIL_ALL STUB_GH_SLEEP STUB_ORCA_AUTOMATIONS

NOW_EPOCH=$(date -u +%s)
ago() { epoch_to_iso $((NOW_EPOCH - $1 * 60)); }

write_policy() { # DIR
  mkdir -p "$1"
  jq -n '{
    enabled: true,
    linear: {teams: ["ENG"], projects: ["Test App"], excludedProjects: ["Secret Project"]},
    repositories: {
      "Test App": {github: "acme/test-app", slug: "test-app", mergeMode: "onApproval", allowBotMerge: true},
      "GitLab App": {forge: "gitlab", host: "gitlab.example.com", project: "group/proj", slug: "gitlab-app", mergeMode: "auto", allowBotMerge: true}
    },
    limits: {maxConcurrentImplementations: 3, maxHeldClaims: 10, stageTimeoutMinutes: 45, ciWaitMaxMinutes: 60, maxRemediationAttempts: 3},
    models: {developer: ["acme/model-a"]},
    merge: {allowBotMerge: true, mode: "onApproval", approval: {approvedLabel: "merge-approved", command: "/merge"}},
    stageRouting: {botReplyTimeoutMinutes: 10}
  }' > "$1/intake-policy.json"
}
FXN=0
new_fx() {
  FXN=$((FXN + 1)); FX="$T/fx$FXN"; write_policy "$FX"
  STUB_LINEAR_ISSUES=""; STUB_NEEDS_MAP=""; STUB_PR_MAP=""
  export STUB_LINEAR_ISSUES STUB_NEEDS_MAP STUB_PR_MAP
  unset STUB_LINEAR_FAIL STUB_GH_FAIL_VIEW STUB_GH_FAIL_CHECKS STUB_GH_FAIL_ALL STUB_GH_SLEEP
}
mk_claim() { # SLUG KEY JSON
  mkdir -p "$FX/state/claims/$1/$2"
  printf '%s\n' "$3" > "$FX/state/claims/$1/$2/state.json"
}
snapshot() { tree_stat "$1" | shasum | cut -c1-16; }
run_remote() { # DIR [EXTRA_ARGS...]
  local dir=$1; shift
  "$STATUS" --json --remote --sf "$dir" "$@" > "$T/log/out" 2> "$T/log/err"
  RC=$?
}
run_local() { # DIR
  "$STATUS" --json --sf "$1" > "$T/log/out" 2> "$T/log/err"
  RC=$?
}

check_shape() { # LABEL FILE
  local L=$1 F=$2
  okj "$L: valid JSON object with the exact fifteen top-level keys" 'type == "object" and keys == ["actions","claims","factory","features","generatedAt","limits","mergeLine","ownerQueue","questions","recent","repositories","schemaVersion","shipped","sources","sweeps"]' "$F"
  okj "$L: schemaVersion is 1" '.schemaVersion == 1' "$F"
  okj "$L: features contains ticket-detail, merge-line, ticket-detail-remote, owner-approve, questions, actions, owner-release, reports, shipped and line-counts" '.features | type == "array" and all(.[]; type == "string") and (index("ticket-detail") != null) and (index("merge-line") != null) and (index("ticket-detail-remote") != null) and (index("owner-approve") != null) and (index("questions") != null) and (index("owner-release") != null) and (index("reports") != null) and (index("actions") != null) and (index("shipped") != null) and (index("line-counts") != null)' "$F"
  okj "$L: features contains ticket-detail, merge-line, ticket-detail-remote, owner-approve, questions, owner-release, reports, shipped and line-counts" '.features | type == "array" and all(.[]; type == "string") and (index("ticket-detail") != null) and (index("merge-line") != null) and (index("ticket-detail-remote") != null) and (index("owner-approve") != null) and (index("questions") != null) and (index("owner-release") != null) and (index("reports") != null) and (index("shipped") != null) and (index("line-counts") != null)' "$F"
  okj "$L: actions keys match documented set and approve is boolean" '(.actions | type == "object" and keys == ["approve"]) and (.actions.approve | type == "boolean")' "$F"
  okj "$L: mergeLine is null or rows match documented keys" '(.mergeLine == null) or (.mergeLine | type == "array" and all(.[]; type == "object" and keys == ["issue","place","pr","repository","status","waitingSince"]))' "$F"
  okj "$L: factory keys match documented set" '(.factory | type == "object" and keys == ["enabled","intakePause","templateCommit","version"])' "$F"
  okj "$L: limits keys match documented set" '(.limits | type == "object" and keys == ["ciWaitMaxMinutes","held","maxAttempts","maxClashRounds","maxHeld","slots","slotsUsed","stageTimeoutMinutes"])' "$F"
  okj "$L: repository rows match documented keys" '(.repositories == null) or (.repositories | type == "array" and all(.[]; type == "object" and keys == ["forge","mergeMode","name","slug","url"]))' "$F"
  okj "$L: claim rows match documented keys" '(.claims == null) or (.claims | type == "array" and all(.[]; type == "object" and keys == ["attempts","blockedBy","clashRounds","issue","issueUrl","kind","lastProgressAt","needsOwner","ownerAction","pr","repository","review","skipped","stage","stageStartedAt","startedAt","status","statusReason","timeoutAt","title","waitingSince","worker","workspace"]))' "$F"
  okj "$L: blockedBy, review, pr, worker and workspace keys match documented sets" '(.claims == null) or (.claims | all(.[]; (.blockedBy | keys == ["issue","pr"]) and (.review | keys == ["approved","route","verdict","waitUntil"]) and (.pr | keys == ["additions","checks","deletions","number","state","url"]) and (.worker | keys == ["live","model","role"]) and (.workspace | keys == ["branch","name"])))' "$F"
  okj "$L: ownerQueue rows match documented keys" '(.ownerQueue == null) or (.ownerQueue | type == "array" and all(.[]; type == "object" and keys == ["issue","since","title","type","url"]))' "$F"
  okj "$L: questions rows match documented keys" '(.questions == null) or (.questions | type == "array" and all(.[]; type == "object" and keys == ["askCount","asks","botId","issue","number","since","text","title"]))' "$F"
  okj "$L: sweeps rows match documented keys" '(.sweeps == null) or (.sweeps | type == "array" and length == 5 and all(.[]; type == "object" and keys == ["enabled","lastRunAt","lastStatus","name"]))' "$F"
  okj "$L: recent rows match documented keys" '(.recent == null) or (.recent | type == "array" and all(.[]; type == "object" and keys == ["issue","stage","time","type"]))' "$F"
  okj "$L: shipped is null or rows match documented keys" '(.shipped == null) or (.shipped | type == "array" and all(.[]; type == "object" and keys == ["additions","deletions","issue","mergedAt","pr","repository","title","url"]))' "$F"
  okj "$L: sources rows match documented keys" '(.sources | type == "array" and all(.[]; type == "object" and keys == ["message","name","readAt","state"]))' "$F"
  okj "$L: every timestamp is null or UTC YYYY-MM-DDTHH:MM:SSZ" '
    def tsok: . == null or (type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"));
    (.generatedAt | tsok) and
    ((.claims // []) | all(.[];
      (.startedAt | tsok) and (.stageStartedAt | tsok) and (.lastProgressAt | tsok) and
      (.waitingSince | tsok) and (.timeoutAt | tsok) and (.review.waitUntil | tsok))) and
    ((.ownerQueue // []) | all(.[]; (.since | tsok))) and
    ((.mergeLine // []) | all(.[]; (.waitingSince | tsok))) and
    ((.sweeps // []) | all(.[]; (.lastRunAt | tsok))) and
    ((.recent // []) | all(.[]; (.time | tsok))) and
    ((.shipped // []) | all(.[]; (.mergedAt | tsok))) and
    ((.sources // []) | all(.[]; (.readAt | tsok)))
  ' "$F"
  okj "$L: no integer epoch appears in the output" '[paths(scalars) as $p | getpath($p) | select(type == "number" and . > 1000000000)] | length == 0' "$F"
}

echo "--- 1 to 4. remote shape, titles, URLs, PR states and check summaries"
new_fx
mk_claim test-app ENG-1 "$(jq -nc --arg t "$(ago 5)" '{issue:"ENG-1",repo:"acme/test-app",stage:"dev",stageStartedAt:$t,prNumber:1}')"
mk_claim test-app ENG-2 "$(jq -nc --arg t "$(ago 4)" '{issue:"ENG-2",repo:"acme/test-app",stage:"awaiting-approval",stageStartedAt:$t,prNumber:2}')"
mk_claim test-app ENG-3 "$(jq -nc --arg t "$(ago 3)" '{issue:"ENG-3",repo:"acme/test-app",stage:"awaiting-approval",stageStartedAt:$t,prNumber:3}')"
mk_claim test-app ENG-4 "$(jq -nc --arg t "$(ago 2)" '{issue:"ENG-4",repo:"acme/test-app",stage:"dev",stageStartedAt:$t,prNumber:4}')"
mkdir -p "$FX/logs"
SHP_TS=$(ago 30)
printf '{"time":"%s","event":"merged","issue":"ENG-90","pr":90,"project":"Test App","title":"Shipped remotely","repository":"test-app","url":"https://github.com/acme/test-app/pull/90","mergedAt":"%s","additions":21,"deletions":8}\n' "$SHP_TS" "$SHP_TS" > "$FX/logs/factory.jsonl"
STUB_LINEAR_ISSUES=$(jq -nc '{
  "ENG-1": {result:{issue:{identifier:"ENG-1",title:"First remote ticket",url:"https://linear.app/acme/issue/ENG-1",state:{name:"In Progress",type:"started"},labels:[]}}},
  "ENG-2": {result:{issue:{identifier:"ENG-2",title:"Second remote ticket",url:"https://linear.app/acme/issue/ENG-2",state:{name:"In Review",type:"started"},labels:[]}}},
  "ENG-3": {result:{issue:{identifier:"ENG-3",title:"Third remote ticket",url:"https://linear.app/acme/issue/ENG-3",state:{name:"In Review",type:"started"},labels:[]}}},
  "ENG-4": {result:{issue:{identifier:"ENG-4",title:"Fourth remote ticket",url:"https://linear.app/acme/issue/ENG-4",state:{name:"In Progress",type:"started"},labels:[]}}}
}')
STUB_PR_MAP=$(jq -nc '{
  "acme/test-app#1": {state:"MERGED", isDraft:false, additions:10, deletions:2, statusCheckRollup:[]},
  "acme/test-app#2": {state:"CLOSED", isDraft:false, additions:0, deletions:0, statusCheckRollup:[{name:"build",conclusion:"FAILURE"},{name:"test",conclusion:null,status:"IN_PROGRESS"}]},
  "acme/test-app#3": {state:"OPEN", isDraft:true, additions:5, statusCheckRollup:[{name:"build",conclusion:null,status:"IN_PROGRESS"},{name:"lint",conclusion:"SKIPPED"}]},
  "acme/test-app#4": {state:"OPEN", isDraft:false, additions:12, deletions:4, statusCheckRollup:[{name:"build",conclusion:"SUCCESS"},{name:"test",conclusion:"SUCCESS"}]}
}')
: > "$STUB_LOG"
run_remote "$FX"
ok "--json --remote exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
check_shape "remote" "$T/log/out"
remote_features=$(jq -c '.features' "$T/log/out")
remote_actions=$(jq -c '.actions' "$T/log/out")
remote_shipped=$(jq -c '.shipped' "$T/log/out")
ok "remote mode features contains ticket-detail, merge-line, ticket-detail-remote, owner-approve, actions, questions, owner-release, reports, shipped and line-counts" "[ '$remote_features' = '[\"ticket-detail\",\"merge-line\",\"ticket-detail-remote\",\"owner-approve\",\"actions\",\"questions\",\"owner-release\",\"reports\",\"shipped\",\"line-counts\"]' ]"
okj "features sits after generatedAt" '[keys_unsorted[]] | index("features") == (index("generatedAt") + 1)' "$T/log/out"
okj "actions follows features" '[keys_unsorted[]] | index("actions") == (index("features") + 1)' "$T/log/out"
okj "linear and forge sources are ok with readAt equal to generatedAt" '.generatedAt as $g | (.sources | map(select(.name == "linear")) | .[0]) as $l | (.sources | map(select(.name == "forge")) | .[0]) as $f | ($l.state == "ok" and $l.readAt == $g and $l.message == null) and ($f.state == "ok" and $f.readAt == $g and $f.message == null)' "$T/log/out"
okj "titles and issue URLs fill from the Linear reads" '.claims | (map(select(.issue == "ENG-1"))[0] | .title == "First remote ticket" and .issueUrl == "https://linear.app/acme/issue/ENG-1") and (map(select(.issue == "ENG-4"))[0] | .title == "Fourth remote ticket" and .issueUrl == "https://linear.app/acme/issue/ENG-4")' "$T/log/out"
okj "pr.state maps merged, closed, draft and open" '.claims | map({key: .issue, value: .pr.state}) | from_entries as $s | $s["ENG-1"] == "merged" and $s["ENG-2"] == "closed" and $s["ENG-3"] == "draft" and $s["ENG-4"] == "open"' "$T/log/out"
okj "pr.checks maps none, failing, pending and passing" '.claims | map({key: .issue, value: .pr.checks}) | from_entries as $s | $s["ENG-1"] == "none" and $s["ENG-2"] == "failing" and $s["ENG-3"] == "pending" and $s["ENG-4"] == "passing"' "$T/log/out"
okj "remote fills line counts for any looked-up pull request and keeps a real 0" '.claims | (map(select(.issue == "ENG-1"))[0] | .pr.additions == 10 and .pr.deletions == 2) and (map(select(.issue == "ENG-2"))[0] | .pr.additions == 0 and .pr.deletions == 0) and (map(select(.issue == "ENG-4"))[0] | .pr.additions == 12 and .pr.deletions == 4)' "$T/log/out"
okj "remote missing one count leaves state and checks and makes both counts null with forge ok" '(.claims | (map(select(.issue == "ENG-3"))[0] | .pr.state == "draft" and .pr.checks == "pending" and .pr.additions == null and .pr.deletions == null)) and (.sources | map(select(.name == "forge"))[0].state == "ok")' "$T/log/out"
ok "remote calls Linear issue once per claim and forge view and checks once per PR" "[ \$(grep -c '^orca linear issue ENG-[0-9]* --json\$' '$STUB_LOG') = 4 ] && [ \$(grep -c '^gh pr view [0-9]* -R acme/test-app --json state,isDraft,additions,deletions ' '$STUB_LOG') = 4 ] && [ \$(grep -c '^gh pr view [0-9]* -R acme/test-app --json statusCheckRollup ' '$STUB_LOG') = 4 ]"
ok "four-claim fixture makes exactly 8 gh calls and no glab call" "[ \$(grep -c '^gh ' '$STUB_LOG') = 8 ] && ! grep -q '^glab ' '$STUB_LOG'"

: > "$STUB_LOG"
run_local "$FX"
ok "plain --json exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
ok "plain --json features matches remote mode" "[ \"\$(jq -c '.features' '$T/log/out')\" = '$remote_features' ]"
ok "plain --json actions matches remote mode" "[ \"\$(jq -c '.actions' '$T/log/out')\" = '$remote_actions' ]"
ok "plain --json makes no gh, glab or Linear call" "! grep -Eq '^(gh|glab) ' '$STUB_LOG' && ! grep -q '^orca linear ' '$STUB_LOG'"
ok "shipped is the same in both modes" "[ \"\$(jq -c '.shipped' '$T/log/out')\" = '$remote_shipped' ]"
okj "plain --json keeps titles and URLs null and sources not-requested" '.claims | all(.[]; .title == null and .issueUrl == null and .pr.state == null and .pr.checks == null and .pr.additions == null and .pr.deletions == null)' "$T/log/out"
okj "plain --json keeps linear and forge not-requested with null readAt" '.sources | map(select(.name == "linear" or .name == "forge")) | all(.[]; .state == "not-requested" and .readAt == null and .message == "remote not requested")' "$T/log/out"

echo "--- 5. failing Linear keeps forge data"
new_fx
mk_claim test-app ENG-5 "$(jq -nc --arg t "$(ago 5)" '{issue:"ENG-5",repo:"acme/test-app",stage:"dev",stageStartedAt:$t,prNumber:5}')"
STUB_PR_MAP=$(jq -nc '{"acme/test-app#5": {state:"OPEN", isDraft:false, additions:6, deletions:3, statusCheckRollup:[{name:"build",conclusion:"SUCCESS"}]}}')
: > "$STUB_LOG"
STUB_LINEAR_FAIL=1 run_remote "$FX"
ok "Linear failure still exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "Linear failure marks only the linear source failed" '.sources | (map(select(.name == "linear"))[0] | .state == "failed" and .message == "linear read failed") and (map(select(.name == "forge"))[0] | .state == "ok" and .message == null)' "$T/log/out"
okj "Linear failure keeps forge state, checks and line counts" '.claims | any(.[]; .issue == "ENG-5" and .title == null and .issueUrl == null and .pr.state == "open" and .pr.checks == "passing" and .pr.additions == 6 and .pr.deletions == 3)' "$T/log/out"

echo "--- 6. failing GitHub keeps Linear data and each forge call fails alone"
new_fx
mk_claim test-app ENG-6 "$(jq -nc --arg t "$(ago 5)" '{issue:"ENG-6",repo:"acme/test-app",stage:"dev",stageStartedAt:$t,prNumber:6}')"
STUB_LINEAR_ISSUES=$(jq -nc '{"ENG-6": {result:{issue:{identifier:"ENG-6",title:"Linear survives",url:"https://linear.app/acme/issue/ENG-6",state:{name:"In Progress",type:"started"},labels:[]}}}}')
STUB_PR_MAP=$(jq -nc '{"acme/test-app#6": {state:"OPEN", isDraft:false, additions:7, deletions:1, statusCheckRollup:[{name:"build",conclusion:"SUCCESS"}]}}')
run_remote "$FX"
STUB_GH_FAIL_ALL=1 run_remote "$FX"
ok "GitHub failure still exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "GitHub failure marks only the forge source failed" '.sources | (map(select(.name == "forge"))[0] | .state == "failed" and .message == "github checks read failed") and (map(select(.name == "linear"))[0] | .state == "ok" and .message == null)' "$T/log/out"
okj "GitHub failure keeps Linear title and URL and nulls PR fields" '.claims | any(.[]; .issue == "ENG-6" and .title == "Linear survives" and .issueUrl == "https://linear.app/acme/issue/ENG-6" and .pr.state == null and .pr.checks == null and .pr.additions == null and .pr.deletions == null)' "$T/log/out"
STUB_GH_FAIL_VIEW=1 run_remote "$FX"
okj "cr_view failure keeps successful cr_checks" '.sources | map(select(.name == "forge"))[0].state == "failed"' "$T/log/out"
okj "cr_view failure leaves state and counts null and checks passing" '.claims | any(.[]; .issue == "ENG-6" and .pr.state == null and .pr.checks == "passing" and .pr.additions == null and .pr.deletions == null)' "$T/log/out"
STUB_GH_FAIL_CHECKS=1 run_remote "$FX"
okj "cr_checks failure marks forge failed" '.sources | map(select(.name == "forge"))[0].state == "failed"' "$T/log/out"
okj "cr_checks failure keeps successful cr_view state, counts and checks null" '.claims | any(.[]; .issue == "ENG-6" and .pr.state == "open" and .pr.checks == null and .pr.additions == 7 and .pr.deletions == 1)' "$T/log/out"

echo "--- 7. both sources failing"
new_fx
mk_claim test-app ENG-7 "$(jq -nc --arg t "$(ago 5)" '{issue:"ENG-7",repo:"acme/test-app",stage:"dev",stageStartedAt:$t,prNumber:7}')"
STUB_LINEAR_FAIL=1 STUB_GH_FAIL_ALL=1 run_remote "$FX"
ok "both failing still exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "both failing marks both sources failed with fixed messages" '.sources | (map(select(.name == "linear"))[0] | .state == "failed" and .message == "linear read failed") and (map(select(.name == "forge"))[0] | .state == "failed" and .message == "github checks read failed")' "$T/log/out"
okj "both failing still keeps the claims list" '.claims | type == "array" and length == 1 and .[0].issue == "ENG-7"' "$T/log/out"
okj "both failing leaves line counts null" '.claims | all(.[]; .pr.additions == null and .pr.deletions == null)' "$T/log/out"

echo "--- 8. remote timeout is a failed source, not a hang"
new_fx
mk_claim test-app ENG-8 "$(jq -nc --arg t "$(ago 5)" '{issue:"ENG-8",repo:"acme/test-app",stage:"dev",stageStartedAt:$t,prNumber:8}')"
STUB_LINEAR_ISSUES=$(jq -nc '{"ENG-8": {result:{issue:{identifier:"ENG-8",title:"Times out",url:"https://linear.app/acme/issue/ENG-8",state:{name:"In Progress",type:"started"},labels:[]}}}}')
start_s=$(date +%s)
STUB_GH_SLEEP=5 FACTORY_STATUS_REMOTE_TIMEOUT=1 run_remote "$FX"
end_s=$(date +%s); elapsed=$((end_s - start_s))
ok "timed-out remote job exits 0 with empty stderr in under 4 seconds" "[ $RC = 0 ] && [ ! -s '$T/log/err' ] && [ $elapsed -lt 4 ]"
okj "timed-out forge job marks forge failed and keeps Linear data" '.sources | (map(select(.name == "forge"))[0] | .state == "failed" and .message == "github checks read failed") and (map(select(.name == "linear"))[0] | .state == "ok")' "$T/log/out"
okj "timed-out forge job leaves PR fields null and claims present" '.claims | length == 1 and .[0].title == "Times out" and .[0].pr.state == null and .[0].pr.checks == null and .[0].pr.additions == null and .[0].pr.deletions == null' "$T/log/out"

echo "--- 9. released claim rules"
new_fx
REL=$(ago 10)
mk_claim test-app ENG-10 "$(jq -nc --arg t "$(ago 20)" --arg r "$REL" '{issue:"ENG-10",repo:"acme/test-app",stage:"released",stageStartedAt:$t,releasedAt:$r}')"
mk_claim test-app ENG-11 "$(jq -nc --arg t "$(ago 20)" --arg r "$REL" '{issue:"ENG-11",repo:"acme/test-app",stage:"released",stageStartedAt:$t,releasedAt:$r}')"
mk_claim test-app ENG-12 "$(jq -nc --arg t "$(ago 20)" --arg r "$REL" '{issue:"ENG-12",repo:"acme/test-app",stage:"released",stageStartedAt:$t,releasedAt:$r}')"
STUB_LINEAR_ISSUES=$(jq -nc '{
  "ENG-10": {result:{issue:{identifier:"ENG-10",title:"Closed ticket",url:"https://linear.app/acme/issue/ENG-10",state:{name:"Done",type:"completed"},labels:["needs-human"]}}},
  "ENG-11": {result:{issue:{identifier:"ENG-11",title:"Open needs human",url:"https://linear.app/acme/issue/ENG-11",state:{name:"In Progress",type:"started"},labels:[{name:"needs-human"}]}}},
  "ENG-12": {result:{issue:{identifier:"ENG-12",title:"Open plain",url:"https://linear.app/acme/issue/ENG-12",state:{name:"Todo",type:"unstarted"},labels:[{name:"other"}]}}}
}')
STUB_PR_MAP='{}'
run_remote "$FX"
ok "released fixture exits 0" "[ $RC = 0 ]"
okj "released claim with closed ticket gives done / released, ticket closed" '.claims | any(.[]; .issue == "ENG-10" and .status == "done" and .statusReason == "released, ticket closed" and .needsOwner == false and .ownerAction == null)' "$T/log/out"
okj "released claim open with needs-human gives needs-you-gave-up and ownerAction" '.claims | any(.[]; .issue == "ENG-11" and .status == "needs-you-gave-up" and .statusReason == "released, ticket open with needs-human label" and .needsOwner == true and .ownerAction == "review the needs-human label")' "$T/log/out"
okj "released claim open without needs-human gives requeued" '.claims | any(.[]; .issue == "ENG-12" and .status == "requeued" and .statusReason == "requeued, ticket open without needs-human label" and .needsOwner == false)' "$T/log/out"
STUB_LINEAR_FAIL=1 run_remote "$FX"
okj "with Linear failed, released claims keep status, reason, needsOwner and ownerAction null" '.claims | all(.[]; .status == null and .statusReason == null and .needsOwner == null and .ownerAction == null)' "$T/log/out"

echo "--- 10. ownerQueue needs-human rows, precedence and title/url filling"
new_fx
mk_claim test-app ENG-21 "$(jq -nc --arg t "$(ago 5)" '{issue:"ENG-21",repo:"acme/test-app",stage:"awaiting-approval",stageStartedAt:$t}')"
mk_claim test-app ENG-23 "$(jq -nc --arg t "$(ago 5)" '{issue:"ENG-23",repo:"acme/test-app",stage:"awaiting-approval",stageStartedAt:$t}')"
STUB_LINEAR_ISSUES=$(jq -nc '{
  "ENG-21": {result:{issue:{identifier:"ENG-21",title:"Needs human and waiting",url:"https://linear.app/acme/issue/ENG-21",state:{name:"In Progress",type:"started"},labels:[{name:"needs-human"}]}}},
  "ENG-23": {result:{issue:{identifier:"ENG-23",title:"Local approval",url:"https://linear.app/acme/issue/ENG-23",state:{name:"In Progress",type:"started"},labels:[]}}}
}')
STUB_NEEDS_MAP=$(jq -nc '{
  "ENG": [
    {identifier:"ENG-20",title:"Ops only ticket",url:"https://linear.app/acme/issue/ENG-20",project:null,labels:[{name:"needs-human"}]},
    {identifier:"ENG-21",title:"Needs human and waiting",url:"https://linear.app/acme/issue/ENG-21",project:{name:"Test App"},labels:[{name:"needs-human"}]},
    {identifier:"ENG-24",title:"Excluded project ticket",url:"https://linear.app/acme/issue/ENG-24",project:{name:"Secret Project"},labels:[{name:"needs-human"}]},
    {identifier:"ENG-25",title:"Other project ticket",url:"https://linear.app/acme/issue/ENG-25",project:{name:"Other App"},labels:[{name:"needs-human"}]},
    {identifier:"ENG-26",title:"No project ticket",url:"https://linear.app/acme/issue/ENG-26",project:null,labels:[{name:"needs-human"}]},
    {identifier:"ENG-27",title:"Listed project ticket",url:"https://linear.app/acme/issue/ENG-27",project:{name:"Test App"},labels:[{name:"needs-human"}]}
  ]
}')
: > "$STUB_LOG"
run_remote "$FX"
ok "ownerQueue fixture exits 0" "[ $RC = 0 ]"
ok "ownerQueue queries each policy team for open needs-human tickets" "grep -q '^orca linear list-issues --team ENG --label needs-human --state open --limit 50 --json\$' '$STUB_LOG'"
okj "ownerQueue carries a needs-human row for a ticket with no claim with title and url" '.ownerQueue | any(.[]; .issue == "ENG-20" and .type == "needs-human" and .title == "Ops only ticket" and .url == "https://linear.app/acme/issue/ENG-20")' "$T/log/out"
okj "ownerQueue keeps listed and null-project rows and drops excluded or unlisted projects" '(.ownerQueue | map(.issue) | index("ENG-26") != null) and (.ownerQueue | map(.issue) | index("ENG-27") != null) and (.ownerQueue | map(.issue) | index("ENG-24") == null) and (.ownerQueue | map(.issue) | index("ENG-25") == null)' "$T/log/out"
okj "ownerQueue de-duplicates needs-human and awaiting-approval to the needs-human row" '(.ownerQueue | map(select(.issue == "ENG-21")) | length == 1) and (.ownerQueue | any(.[]; .issue == "ENG-21" and .type == "needs-human" and .title == "Needs human and waiting" and .url == "https://linear.app/acme/issue/ENG-21"))' "$T/log/out"
okj "ownerQueue fills title and url on local approve-merge rows too" '.ownerQueue | any(.[]; .issue == "ENG-23" and .type == "approve-merge" and .title == "Local approval" and .url == "https://linear.app/acme/issue/ENG-23")' "$T/log/out"
okj "ownerQueue rows are unique by issue" '((.ownerQueue | map(.issue) | length) == (.ownerQueue | map(.issue) | unique | length))' "$T/log/out"

echo "--- 11. GitLab claim keeps null PR fields and makes no glab call"
new_fx
mk_claim gitlab-app ENG-30 "$(jq -nc --arg t "$(ago 5)" '{issue:"ENG-30",repo:"https://gitlab.example.com/group/proj",stage:"dev",stageStartedAt:$t,prNumber:30}')"
STUB_LINEAR_ISSUES=$(jq -nc '{"ENG-30": {result:{issue:{identifier:"ENG-30",title:"GitLab ticket",url:"https://linear.app/acme/issue/ENG-30",state:{name:"In Progress",type:"started"},labels:[]}}}}')
: > "$STUB_LOG"
run_remote "$FX"
ok "GitLab claim remote run exits 0" "[ $RC = 0 ]"
okj "GitLab claim keeps pr.state, pr.checks and line counts null" '.claims | any(.[]; .issue == "ENG-30" and .title == "GitLab ticket" and .pr.number == 30 and .pr.url == null and .pr.state == null and .pr.checks == null and .pr.additions == null and .pr.deletions == null)' "$T/log/out"
ok "GitLab claim triggers no glab or gh call" "! grep -q '^glab ' '$STUB_LOG' && ! grep -q '^gh ' '$STUB_LOG'"
okj "GitLab claim leaves forge source ok because nothing was read" '.sources | map(select(.name == "forge"))[0] | .state == "ok" and .message == null' "$T/log/out"

echo "--- 11b. approved review freshness uses the remote head when known"
new_fx
mk_claim test-app ENG-50 "$(jq -nc --arg t "$(ago 5)" '{issue:"ENG-50",repo:"acme/test-app",stage:"review",reviewApproved:true,reviewPostedHead:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",stageStartedAt:$t,prNumber:50}')"
mk_claim test-app ENG-51 "$(jq -nc --arg t "$(ago 5)" '{issue:"ENG-51",repo:"acme/test-app",stage:"review",reviewApproved:true,reviewPostedHead:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",stageStartedAt:$t,prNumber:51}')"
mk_claim test-app ENG-52 "$(jq -nc --arg t "$(ago 5)" '{issue:"ENG-52",repo:"acme/test-app",stage:"review",reviewApproved:true,stageStartedAt:$t,prNumber:52}')"
mk_claim test-app ENG-53 "$(jq -nc --arg t "$(ago 5)" '{issue:"ENG-53",repo:"acme/test-app",stage:"review",reviewApproved:true,reviewPostedHead:"dddddddddddddddddddddddddddddddddddddddd",stageStartedAt:$t,prNumber:53}')"
STUB_PR_MAP=$(jq -nc '{
  "acme/test-app#50": {state:"OPEN", isDraft:false, headSha:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", statusCheckRollup:[]},
  "acme/test-app#51": {state:"OPEN", isDraft:false, headSha:"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", statusCheckRollup:[]},
  "acme/test-app#52": {state:"OPEN", isDraft:false, headSha:"cccccccccccccccccccccccccccccccccccccccc", statusCheckRollup:[]},
  "acme/test-app#53": {state:"OPEN", isDraft:false, statusCheckRollup:[]}
}')
run_remote "$FX"
ok "remote approved review freshness fixture exits 0" "[ $RC = 0 ]"
okj "remote fresh head equal to reviewPostedHead reports merging" '.claims | any(.[]; .issue == "ENG-50" and .status == "merging" and .statusReason == "review approved, waiting for the tests or the merge queue")' "$T/log/out"
okj "remote stale head different from reviewPostedHead is not merging" '.claims | any(.[]; .issue == "ENG-51" and .status != "merging" and .review.approved == true)' "$T/log/out"
okj "remote known head with missing reviewPostedHead is not merging" '.claims | any(.[]; .issue == "ENG-52" and .status != "merging" and .review.approved == true)' "$T/log/out"
okj "remote head that cannot be read falls back to the recorded approval and reports merging" '.claims | any(.[]; .issue == "ENG-53" and .status == "merging" and .statusReason == "review approved, waiting for the tests or the merge queue")' "$T/log/out"
okj "remote head read failure marks the forge source failed" '.sources | map(select(.name == "forge"))[0].state == "failed"' "$T/log/out"

echo "--- 12. privacy and title sanitizing"
new_fx
LONG_TITLE=$(printf 'a%.0s' $(seq 1 190))" long tail beyond two hundred characters"
mk_claim test-app ENG-31 "$(jq -nc --arg t "$(ago 5)" --arg title "First line\nSecond\tline SECRET_DESCRIPTION http://example.com" '{issue:"ENG-31",repo:"acme/test-app",stage:"released",stageStartedAt:$t,releasedAt:$t}')"
mk_claim test-app ENG-32 "$(jq -nc --arg t "$(ago 4)" '{issue:"ENG-32",repo:"acme/test-app",stage:"released",stageStartedAt:$t,releasedAt:$t}')"
STUB_LINEAR_ISSUES=$(jq -nc --arg long "$LONG_TITLE" '{
  "ENG-31": {result:{issue:{identifier:"ENG-31",title:"First line\nSecond\tline",description:"SECRET_DESCRIPTION_TEXT",url:"https://linear.app/acme/issue/ENG-31",state:{name:"Secret State Name",type:"started"},labels:[{name:"needs-human"},{name:"SECRET_LABEL_TEXT"}]}}},
  "ENG-32": {result:{issue:{identifier:"ENG-32",title:$long,description:"SECRET_DESCRIPTION_TEXT",url:"https://linear.app/acme/issue/ENG-32",state:{name:"Done",type:"completed"},labels:[]}}}
}')
STUB_NEEDS_MAP=$(jq -nc --arg long "$LONG_TITLE" '{
  "ENG": [
    {identifier:"ENG-33",title:("Needs\nrow " + $long),description:"SECRET_DESCRIPTION_TEXT",url:"https://linear.app/acme/issue/ENG-33",project:null,labels:[{name:"needs-human"},{name:"SECRET_LABEL_TEXT"}]},
    {identifier:"ENG-34",title:"Bad url ticket",url:"https://evil.example/ENG-34",project:null,labels:[{name:"needs-human"}]}
  ]
}')
STUB_PR_MAP='{}'
run_remote "$FX"
ok "privacy fixture exits 0" "[ $RC = 0 ]"
okj "titles are single line with control characters replaced by a single space" '.claims | any(.[]; .issue == "ENG-31" and .title == "First line Second line")' "$T/log/out"
okj "titles are capped at 200 characters" '(.claims | map(select(.issue == "ENG-32"))[0].title | length == 200) and ((.ownerQueue // []) | all(.[]; (.title == null) or (.title | length) <= 200))' "$T/log/out"
okj "all emitted titles are single line and at most 200 characters" '((.claims // []) + (.ownerQueue // [])) | all(.[]; .title == null or ((.title | length) <= 200 and (.title | contains("\n") | not)))' "$T/log/out"
ok "no description, comment or label text appears in the output" "! grep -Fq 'SECRET_DESCRIPTION_TEXT' '$T/log/out' && ! grep -Fq 'SECRET_LABEL_TEXT' '$T/log/out' && ! grep -Fq 'Secret State Name' '$T/log/out'"
okj "unsafe Linear issue URLs become null, never a guess" '.claims | all(.[]; (.issueUrl == null) or (.issueUrl | test("^https://linear\\.app/[A-Za-z0-9._~%/-]+$")))' "$T/log/out"
okj "unsafe needs-human queue URL becomes null" '.ownerQueue | any(.[]; .issue == "ENG-34" and .url == null)' "$T/log/out"
okj "privacy output has no integer epoch" '[paths(scalars) as $p | getpath($p) | select(type == "number" and . > 1000000000)] | length == 0' "$T/log/out"

echo "--- 13. read-only fixture snapshot and call log"
new_fx
mk_claim test-app ENG-40 "$(jq -nc --arg t "$(ago 5)" '{issue:"ENG-40",repo:"acme/test-app",stage:"dev",stageStartedAt:$t,prNumber:40}')"
STUB_LINEAR_ISSUES=$(jq -nc '{"ENG-40": {result:{issue:{identifier:"ENG-40",title:"Read only ticket",url:"https://linear.app/acme/issue/ENG-40",state:{name:"In Progress",type:"started"},labels:[]}}}}')
STUB_NEEDS_MAP=$(jq -nc '{"ENG": [{identifier:"ENG-41",title:"Read only queue",url:"https://linear.app/acme/issue/ENG-41",project:null,labels:[{name:"needs-human"}]}]}')
STUB_PR_MAP=$(jq -nc '{"acme/test-app#40": {state:"OPEN", isDraft:false, additions:3, deletions:1, statusCheckRollup:[{name:"build",conclusion:"SUCCESS"}]}}')
: > "$STUB_LOG"
before_fx=$(snapshot "$FX")
before_home=$(snapshot "$HOME")
run_remote "$FX"
after_fx=$(snapshot "$FX")
after_home=$(snapshot "$HOME")
ok "read-only remote run exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
ok "fixture snapshot is byte-identical before and after a remote run" "[ '$before_fx' = '$after_fx' ]"
ok "HOME snapshot is byte-identical before and after a remote run" "[ '$before_home' = '$after_home' ]"
ok "remote log has only read-only Linear and graph view calls" "grep -q '^orca linear issue ENG-40 --json\$' '$STUB_LOG' && grep -q '^gh pr view 40 -R acme/test-app --json state,isDraft,additions,deletions ' '$STUB_LOG' && grep -q '^gh pr view 40 -R acme/test-app --json statusCheckRollup ' '$STUB_LOG' && ! grep -Eq '^orca linear (label|comment|status|create|update|assignee)|^gh (pr (merge|comment|create|edit|update-branch)|label|api graphql .*mutation)|^glab ' '$STUB_LOG'"
ok "no write-side cr_* call or unexpected stub call happened" "! grep -q 'UNEXPECTED' '$STUB_LOG'"

echo "--- 14. lookup caps keep active claims first and leave the rest null"
new_fx
mk_claim test-app ENG-40 "$(jq -nc --arg t "$(ago 1)" '{issue:"ENG-40",repo:"acme/test-app",stage:"dev",stageStartedAt:$t,prNumber:40}')"
mk_claim test-app ENG-41 "$(jq -nc --arg t "$(ago 2)" '{issue:"ENG-41",repo:"acme/test-app",stage:"awaiting-approval",stageStartedAt:$t,prNumber:41}')"
mk_claim test-app ENG-42 "$(jq -nc --arg t "$(ago 0)" '{issue:"ENG-42",repo:"acme/test-app",stage:"done",stageStartedAt:$t,prNumber:42}')"
mk_claim test-app ENG-43 "$(jq -nc --arg t "$(ago 3)" '{issue:"ENG-43",repo:"acme/test-app",stage:"done",stageStartedAt:$t,prNumber:43}')"
STUB_LINEAR_ISSUES=$(jq -nc '{
  "ENG-40": {result:{issue:{identifier:"ENG-40",title:"Active newest",url:"https://linear.app/acme/issue/ENG-40",state:{name:"In Progress",type:"started"},labels:[]}}},
  "ENG-41": {result:{issue:{identifier:"ENG-41",title:"Active second",url:"https://linear.app/acme/issue/ENG-41",state:{name:"In Progress",type:"started"},labels:[]}}},
  "ENG-42": {result:{issue:{identifier:"ENG-42",title:"Finished newest",url:"https://linear.app/acme/issue/ENG-42",state:{name:"Done",type:"completed"},labels:[]}}},
  "ENG-43": {result:{issue:{identifier:"ENG-43",title:"Finished older",url:"https://linear.app/acme/issue/ENG-43",state:{name:"Done",type:"completed"},labels:[]}}}
}')
STUB_PR_MAP=$(jq -nc '{
  "acme/test-app#40": {state:"OPEN", isDraft:false, additions:4, deletions:2, statusCheckRollup:[{name:"build",conclusion:"SUCCESS"}]},
  "acme/test-app#41": {state:"OPEN", isDraft:false, additions:5, deletions:3, statusCheckRollup:[{name:"build",conclusion:"FAILURE"}]},
  "acme/test-app#42": {state:"MERGED", isDraft:false, additions:6, deletions:4, statusCheckRollup:[]},
  "acme/test-app#43": {state:"CLOSED", isDraft:false, additions:7, deletions:5, statusCheckRollup:[]}
}')
: > "$STUB_LOG"
FACTORY_STATUS_MAX_LINEAR_LOOKUPS=2 FACTORY_STATUS_MAX_FORGE_LOOKUPS=1 run_remote "$FX"
ok "lookup cap fixture exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
ok "lookup caps keep the Linear issue calls at 2 and forge PR lookups at 1" "[ \$(grep -c '^orca linear issue ' '$STUB_LOG') = 2 ] && [ \$(grep -c '^gh pr view ' '$STUB_LOG') = 2 ]"
okj "lookup cap: active claims keep titles and forge priority favors the active claim" '.claims | (map(select(.issue == "ENG-40"))[0] | .title == "Active newest" and .pr.state == "open" and .pr.checks == "passing" and .pr.additions == 4 and .pr.deletions == 2) and (map(select(.issue == "ENG-41"))[0] | .title == "Active second" and .pr.state == null and .pr.checks == null and .pr.additions == null and .pr.deletions == null)' "$T/log/out"
okj "lookup cap: claims past the cap keep null title, issueUrl, PR state, checks and counts" '.claims | (map(select(.issue == "ENG-42"))[0] | .title == null and .issueUrl == null and .pr.state == null and .pr.checks == null and .pr.additions == null and .pr.deletions == null) and (map(select(.issue == "ENG-43"))[0] | .title == null and .issueUrl == null and .pr.state == null and .pr.checks == null and .pr.additions == null and .pr.deletions == null)' "$T/log/out"

echo "--- 15. draft-in-QA state from the forge is surfaced"
new_fx
mk_claim test-app ENG-901 "$(jq -nc --arg t "$(ago 5)" '{issue:"ENG-901",repo:"acme/test-app",stage:"qa",draftOpen:true,prNumber:901,stageStartedAt:$t,dispatchId:"disp-draft-901"}')"
STUB_LINEAR_ISSUES=$(jq -nc '{"ENG-901": {result:{issue:{identifier:"ENG-901",title:"Draft ticket",url:"https://linear.app/acme/issue/ENG-901",state:{name:"In Progress",type:"started"},labels:[]}}}}')
STUB_PR_MAP=$(jq -nc '{"acme/test-app#901": {state:"OPEN", isDraft:true, statusCheckRollup:[{name:"build",conclusion:null,status:"IN_PROGRESS"}]}}')
run_remote "$FX"
ok "draft-in-QA remote fixture exits 0" "[ $RC = 0 ]"
okj "remote draft PR in QA reports pr.state draft and the draft-in-QA working reason" '.claims | any(.[]; .issue == "ENG-901" and .pr.state == "draft" and .status == "working" and .statusReason == "draft pull request open while QA runs" and .worker.live == true)' "$T/log/out"

echo
echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
