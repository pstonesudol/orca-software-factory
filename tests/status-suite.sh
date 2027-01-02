#!/bin/bash
# tests/status-suite.sh [REPO_DIR]
# Tests bin/status.sh --json on a fresh real install and hand-built fixture installs:
# read-only behavior, old and new claim folders, ignored backups, bad input, status rules,
# limits and merge modes, ordering and caps, privacy, usage failures, failed claims reads,
# long claim histories, unmapped repository claims, unknown CI deadlines, idea models, local
# Orca worker liveness, workspace names, automation sweeps, time limits, parallelism, the
# short search path, the lookup cap and scratch cleanup.
# Uses a fake HOME, stub gh, glab and orca on PATH and local git only. Never touches real ~/.orca or the network.
set -uo pipefail
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/portable.sh" || exit 2
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-status-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co" "$T/log"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
STATUS="$D/bin/status.sh"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
okj() { if jq -e "$2" "$3" >/dev/null 2>&1; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
exit 0
EOF
cat > "$T/stub/glab" <<'EOF'
#!/bin/bash
echo "glab $*" >> "$STUB_LOG"
exit 0
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
if [ -n "${STUB_ORCA_SLEEP:-}" ]; then sleep "$STUB_ORCA_SLEEP"; fi
if [ "${STUB_ORCA_CLOSED:-0}" = "1" ]; then exit 1; fi
case "$*" in
  "automations list --json")
    if [ -n "${STUB_ORCA_AUTOMATIONS:-}" ]; then
      printf '%s\n' "$STUB_ORCA_AUTOMATIONS"
    else
      printf '%s\n' '{"ok":true,"result":{"automations":[]}}'
    fi
    ;;
  "automations runs --id "*" --limit 1 --json")
    id=$4
    if [ -n "${STUB_ORCA_RUNS_MAP:-}" ]; then
      resp=$(printf '%s' "$STUB_ORCA_RUNS_MAP" | jq -c --arg id "$id" '.[$id] // empty' 2>/dev/null)
      if [ -n "$resp" ]; then printf '{"ok":true,"result":{"runs":%s}}\n' "$resp"; exit 0; fi
    fi
    printf '%s\n' '{"ok":true,"result":{"runs":[]}}'
    ;;
  "orchestration worker-show --dispatch "*" --json --full")
    disp=$4
    if [ -n "${STUB_ORCA_WORKER_MAP:-}" ]; then
      resp=$(printf '%s' "$STUB_ORCA_WORKER_MAP" | jq -c --arg d "$disp" '.[$d] // empty' 2>/dev/null)
      if [ -n "$resp" ]; then
        printf '%s\n' "$resp"
        if printf '%s' "$resp" | jq -e '.ok == false' >/dev/null 2>&1; then exit 1; fi
        exit 0
      fi
    fi
    printf '%s\n' '{"ok":true,"result":{"stage":"running"}}'
    ;;
  "bot item list --bot Factory Lead --status needs-you --limit 50 --json")
    printf '%s\n' '{"ok":true,"result":{"botId":"test-bot","items":[]}}'
    ;;
  "bot item list --bot Factory Lead --status needs-you --limit 50 --json --cursor "*)
    printf '%s\n' '{"ok":true,"result":{"botId":"test-bot","items":[]}}'
    ;;
  "bot item show "*" --json")
    printf '%s\n' '{"ok":true,"result":{"item":{},"events":[]}}'
    ;;
esac
exit 0
EOF
chmod +x "$T/stub/"*
export STUB_LOG="$T/log/calls"
unset STUB_ORCA_AUTOMATIONS STUB_ORCA_WORKER_MAP STUB_ORCA_RUNS_MAP STUB_ORCA_CLOSED STUB_ORCA_SLEEP

NOW_EPOCH=$(date -u +%s)
ago() { epoch_to_iso $((NOW_EPOCH - $1 * 60)); }
ago_s() { epoch_to_iso $((NOW_EPOCH - $1)); }
iso_at() { epoch_to_iso "$1"; }

write_policy() { # DIR [JQ_FILTER]
  local dir=$1 filter=${2:-}
  mkdir -p "$dir"
  jq -n '{
    enabled: true,
    linear: {projects: ["Test App"]},
    repositories: {
      "Test App": {github: "acme/test-app", slug: "test-app", mergeMode: "onApproval", allowBotMerge: true}
    },
    limits: {maxConcurrentImplementations: 3, maxHeldClaims: 10, stageTimeoutMinutes: 45, ciWaitMaxMinutes: 60, maxRemediationAttempts: 3},
    models: {
      developer: ["acme/model-a"],
      architect: ["acme/model-c"],
      "spec-validator": ["acme/model-c"],
      "qa-validator": ["acme/model-b"],
      "code-reviewer": ["acme/model-b"],
      triage: ["acme/model-t"],
      "pr-maintenance": ["acme/model-p"]
    },
    merge: {allowBotMerge: true, mode: "onApproval", approval: {approvedLabel: "merge-approved", command: "/merge"}},
    stageRouting: {botReplyTimeoutMinutes: 10}
  }' > "$dir/intake-policy.json"
  if [ -n "$filter" ]; then
    jq "$filter" "$dir/intake-policy.json" > "$dir/pol.tmp" && mv "$dir/pol.tmp" "$dir/intake-policy.json"
  fi
}

FXN=0
new_fx() { # [JQ_FILTER]
  FXN=$((FXN + 1))
  FX="$T/fx$FXN"
  write_policy "$FX" "${1:-}"
}

claim_path() { printf '%s\n' "$FX/state/claims/$1"; }
claim_state() { # NEW_OR_OLD_KEY_JSON  (write JSON on stdin or second arg)
  local f=$1 json=$2
  mkdir -p "$(dirname "$f")"
  printf '%s\n' "$json" > "$f"
}

snapshot() { # DIR
  tree_stat "$1" | shasum | cut -c1-16
}

run_sf() { # DIR [EXTRA_ARGS...]
  local dir=$1; shift
  "$STATUS" --json --sf "$dir" "$@" > "$T/log/out" 2> "$T/log/err"
  RC=$?
}

check_shape() { # LABEL FILE
  local L=$1 F=$2
  okj "$L: valid JSON object with the exact fifteen top-level keys" 'type == "object" and keys == ["actions","claims","factory","features","generatedAt","limits","mergeLine","ownerQueue","questions","recent","repositories","schemaVersion","shipped","sources","sweeps"]' "$F"
  okj "$L: shipped sits between recent and sources" '(. | keys_unsorted) as $k | ($k | index("shipped")) == (($k | index("recent")) + 1) and ($k | index("sources")) == (($k | index("shipped")) + 1)' "$F"
  okj "$L: schemaVersion is 1" '.schemaVersion == 1' "$F"
  okj "$L: features contains ticket-detail, merge-line, ticket-detail-remote, owner-approve, questions, actions, owner-release, reports, shipped and line-counts" '.features | type == "array" and all(.[]; type == "string") and (index("ticket-detail") != null) and (index("merge-line") != null) and (index("ticket-detail-remote") != null) and (index("owner-approve") != null) and (index("questions") != null) and (index("owner-release") != null) and (index("reports") != null) and (index("actions") != null) and (index("shipped") != null) and (index("line-counts") != null)' "$F"
  okj "$L: features contains ticket-detail, merge-line, ticket-detail-remote, owner-approve, questions, owner-release, reports, shipped and line-counts" '.features | type == "array" and all(.[]; type == "string") and (index("ticket-detail") != null) and (index("merge-line") != null) and (index("ticket-detail-remote") != null) and (index("owner-approve") != null) and (index("questions") != null) and (index("owner-release") != null) and (index("reports") != null) and (index("shipped") != null) and (index("line-counts") != null)' "$F"
  okj "$L: shipped flags are appended after owner-release and reports" '(.features as $f | ($f | index("owner-release")) < ($f | index("reports")) and ($f | index("reports")) < ($f | index("shipped"))) and ((.features | index("line-counts")) == ((.features | index("shipped")) + 1))' "$F"
  okj "$L: actions keys match documented set and approve is boolean" '(.actions | type == "object" and keys == ["approve"]) and (.actions.approve | type == "boolean")' "$F"
  okj "$L: mergeLine is null or rows match documented keys" '(.mergeLine == null) or (.mergeLine | type == "array" and all(.[]; type == "object" and keys == ["issue","place","pr","repository","status","waitingSince"]))' "$F"
  okj "$L: factory keys match documented set" '(.factory | type == "object" and keys == ["enabled","intakePause","templateCommit","version"])' "$F"
  okj "$L: limits keys match documented set" '(.limits | type == "object" and keys == ["ciWaitMaxMinutes","held","maxAttempts","maxClashRounds","maxHeld","slots","slotsUsed","stageTimeoutMinutes"])' "$F"
  okj "$L: repository rows match documented keys" '(.repositories == null) or (.repositories | type == "array" and all(.[]; type == "object" and keys == ["forge","mergeMode","name","slug","url"]))' "$F"
  okj "$L: claim rows match documented keys" '(.claims == null) or (.claims | type == "array" and all(.[]; type == "object" and keys == ["attempts","blockedBy","clashRounds","issue","issueUrl","kind","lastProgressAt","needsOwner","ownerAction","pr","repository","review","skipped","stage","stageStartedAt","startedAt","status","statusReason","timeoutAt","title","waitingSince","worker","workspace"]))' "$F"
  okj "$L: blockedBy keys match documented set" '(.claims == null) or (.claims | all(.[]; (.blockedBy | type == "object" and keys == ["issue","pr"])))' "$F"
  okj "$L: review keys match documented set" '(.claims == null) or (.claims | all(.[]; (.review | type == "object" and keys == ["approved","route","verdict","waitUntil"])))' "$F"
  okj "$L: pr keys match documented set" '(.claims == null) or (.claims | all(.[]; (.pr | type == "object" and keys == ["additions","checks","deletions","number","state","url"])))' "$F"
  okj "$L: worker keys match documented set" '(.claims == null) or (.claims | all(.[]; (.worker | type == "object" and keys == ["live","model","role"])))' "$F"
  okj "$L: workspace keys match documented set" '(.claims == null) or (.claims | all(.[]; (.workspace | type == "object" and keys == ["branch","name"])))' "$F"
  okj "$L: ownerQueue rows match documented keys" '(.ownerQueue == null) or (.ownerQueue | type == "array" and all(.[]; type == "object" and keys == ["issue","since","title","type","url"]))' "$F"
  okj "$L: questions rows match documented keys" '(.questions == null) or (.questions | type == "array" and all(.[]; type == "object" and keys == ["askCount","asks","botId","issue","number","since","text","title"]))' "$F"
  okj "$L: sweeps rows match documented keys" '(.sweeps == null) or (.sweeps | type == "array" and length == 5 and all(.[]; type == "object" and keys == ["enabled","lastRunAt","lastStatus","name"]))' "$F"
  okj "$L: recent rows match documented keys" '(.recent == null) or (.recent | type == "array" and all(.[]; type == "object" and keys == ["issue","stage","time","type"]))' "$F"
  okj "$L: shipped is null or rows match documented keys" '(.shipped == null) or (.shipped | type == "array" and all(.[]; type == "object" and keys == ["additions","deletions","issue","mergedAt","pr","repository","title","url"]))' "$F"
  okj "$L: shipped row field types match documented types" '(.shipped == null) or (.shipped | all(.[];
    (.issue | type) == "string" and (.pr | type) == "number" and .pr == (.pr | floor) and .pr >= 1 and
    (.mergedAt | type) == "string" and (.mergedAt | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")) and
    (.title == null or (.title | type) == "string") and
    (.repository == null or (.repository | type) == "string") and
    (.url == null or (.url | type) == "string") and
    (((.additions == null) and (.deletions == null)) or
     (((.additions | type) == "number") and .additions == (.additions | floor) and .additions >= 0 and
      ((.deletions | type) == "number") and .deletions == (.deletions | floor) and .deletions >= 0))))' "$F"
  okj "$L: sources rows match documented keys" '(.sources | type == "array" and all(.[]; type == "object" and keys == ["message","name","readAt","state"]))' "$F"
  okj "$L: every timestamp is null or UTC YYYY-MM-DDTHH:MM:SSZ" '
    def tsok: . == null or (type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$"));
    (.generatedAt | tsok) and
    ((.claims // []) | all(.[];
      (.startedAt | tsok) and (.stageStartedAt | tsok) and (.lastProgressAt | tsok) and
      (.waitingSince | tsok) and (.timeoutAt | tsok) and (.review.waitUntil | tsok))) and
    ((.ownerQueue // []) | all(.[]; (.since | tsok))) and
    ((.questions // []) | all(.[]; (.since | tsok))) and
    ((.mergeLine // []) | all(.[]; (.waitingSince | tsok))) and
    ((.sweeps // []) | all(.[]; (.lastRunAt | tsok))) and
    ((.recent // []) | all(.[]; (.time | tsok))) and
    ((.shipped // []) | all(.[]; (.mergedAt | tsok))) and
    ((.sources // []) | all(.[]; (.readAt | tsok)))
  ' "$F"
  okj "$L: no integer epoch appears in the output" '[paths(scalars) as $p | getpath($p) | select(type == "number" and . > 1000000000)] | length == 0' "$F"
}

echo "--- 1. fresh real install"
git init -q -b main "$T/co"
git -C "$T/co" -c user.email=factory@example.com -c user.name="Software Factory" commit -q --allow-empty -m init
git init -q --bare -b main "$T/origin.git"
git -C "$T/co" remote add origin "$T/origin.git"
git -C "$T/co" push -q origin main
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/log/init" 2>&1
init_rc=$?
ok "real setup/init.sh install exits 0" "[ $init_rc = 0 ]"
: > "$STUB_LOG"
"$STATUS" --json > "$T/log/out" 2> "$T/log/err"; RC=$?
ok "fresh install: status --json exits 0" "[ $RC = 0 ]"
ok "fresh install: stderr is empty" "[ ! -s '$T/log/err' ]"
check_shape "fresh install" "$T/log/out"
okj "fresh install: claims is empty" '.claims == []' "$T/log/out"
okj "fresh install: ownerQueue is empty" '.ownerQueue == []' "$T/log/out"
okj "fresh install: recent is empty" '.recent == []' "$T/log/out"
okj "fresh install: shipped is empty" '.shipped == []' "$T/log/out"
okj "fresh install: sweeps is five rows with null fields when no automation is listed" '.sweeps | type == "array" and length == 5 and map(.name) == ["intake-sweep","health-sweep","idea-sweep","approval-sweep","score-summary-sweep"] and all(.[]; .enabled == null and .lastRunAt == null and .lastStatus == null)' "$T/log/out"
okj "fresh install: factory-files source is ok with null message" '.sources | map(select(.name == "factory-files")) | .[0].state == "ok" and .[0].message == null' "$T/log/out"
okj "fresh install: schemaVersion is 1 and factory has templateCommit" '.schemaVersion == 1 and (.factory.templateCommit | type) == "string" and (.factory.templateCommit | length) > 0' "$T/log/out"
CLONE_VERSION=$(sed -n 1p "$D/VERSION")
okj "fresh install: factory.version equals the clone VERSION" ".factory.version == \"$CLONE_VERSION\"" "$T/log/out"
ok "fresh install: no gh or glab call, only read-only orca reads" "! grep -Eq '^(gh|glab) ' '$STUB_LOG' && ! grep '^orca ' '$STUB_LOG' | grep -Ev '^orca (automations list --json|automations runs --id [A-Za-z0-9_.:-]+ --limit 1 --json|orchestration worker-show --dispatch [A-Za-z0-9_.:-]+ --json --full|bot item list --bot Factory Lead --status needs-you --limit 50 --json( --cursor [A-Za-z0-9:_.-]+)?|bot item show [A-Za-z0-9_.:-]+ --json)$' | grep -q . && grep -q '^orca automations list --json$' '$STUB_LOG'"

echo "--- 2. changes nothing"
before=$(snapshot "$HOME")
"$STATUS" --json > "$T/log/out" 2> "$T/log/err"; RC=$?
after=$(snapshot "$HOME")
ok "real install snapshot is byte-identical before and after status" "[ '$before' = '$after' ]"
ok "real install: status run still exits 0" "[ $RC = 0 ]"
MINFX="$T/minimal"
write_policy "$MINFX"
min_before=$(snapshot "$MINFX")
: > "$STUB_LOG"
run_sf "$MINFX"
min_after=$(snapshot "$MINFX")
ok "minimal install with no claims, logs, tmp or locks exits 0" "[ $RC = 0 ]"
ok "minimal install snapshot is byte-identical before and after status" "[ '$min_before' = '$min_after' ]"
ok "minimal install: no file or directory was created" "[ \"\$(find '$MINFX' -mindepth 1 | wc -l | tr -d ' ')\" = 1 ] && [ -f '$MINFX/intake-policy.json' ]"
ok "minimal install: no gh or glab call, only read-only orca reads" "! grep -Eq '^(gh|glab) ' '$STUB_LOG' && ! grep '^orca ' '$STUB_LOG' | grep -Ev '^orca (automations list --json|automations runs --id [A-Za-z0-9_.:-]+ --limit 1 --json|orchestration worker-show --dispatch [A-Za-z0-9_.:-]+ --json --full|bot item list --bot Factory Lead --status needs-you --limit 50 --json( --cursor [A-Za-z0-9:_.-]+)?|bot item show [A-Za-z0-9_.:-]+ --json)$' | grep -q . && grep -q '^orca automations list --json$' '$STUB_LOG'"
okj "minimal install: empty claims, ownerQueue, recent and shipped with factory-files ok" '.claims == [] and .ownerQueue == [] and .recent == [] and .shipped == [] and .sources[0].state == "ok"' "$T/log/out"

echo "--- 2b. dashboard actions.approve switch"
new_fx '.dashboard.actions.approve=true'
before_actions=$(snapshot "$FX")
run_sf "$FX"
after_actions=$(snapshot "$FX")
okj "actions.approve is true when the policy switch is JSON true and owner-approve.sh exists" '.actions.approve == true' "$T/log/out"
ok "status run with actions.approve true changes no fixture file" "[ '$before_actions' = '$after_actions' ]"

for pair in \
  'a JSON false|.dashboard.actions.approve=false' \
  'a missing dashboard key|del(.dashboard)' \
  'a non-object dashboard|.dashboard="off"' \
  'a dashboard object with no actions object|.dashboard={}' \
  'a non-object actions|.dashboard.actions="on"' \
  'a missing approve key|.dashboard.actions={}' \
  'a string approve value|.dashboard.actions.approve="true"' \
  'a numeric approve value|.dashboard.actions.approve=1' \
  'a null approve value|.dashboard.actions.approve=null'; do
  IFS='|' read -r label filter <<< "$pair"
  new_fx "$filter"
  run_sf "$FX"
  okj "actions.approve is false for $label" '.actions.approve == false' "$T/log/out"
  ok "actions.approve false for $label still exits 0" "[ $RC = 0 ]"
done

new_fx '.dashboard.actions.approve=true'
printf '{ not json\n' > "$FX/intake-policy.json"
run_sf "$FX"
okj "unreadable policy keeps actions.approve false" '.actions.approve == false and .repositories == null and .claims == null and .ownerQueue == null' "$T/log/out"
okj "unreadable policy keeps factory-files failed with the fixed message" '.sources | map(select(.name == "factory-files")) | .[0].state == "failed" and .[0].message == "factory files read failed"' "$T/log/out"
ok "unreadable policy still exits 0" "[ $RC = 0 ]"

MISSINGACT="$T/missing-install-actions"
mkdir -p "$MISSINGACT"
run_sf "$MISSINGACT"
okj "missing policy gives actions.approve false with factories unchanged" '.actions.approve == false and .repositories == null and .claims == null and (.sources | map(select(.name == "factory-files")) | .[0].state == "failed")' "$T/log/out"

new_fx '.dashboard.actions.approve=true'
BINCOPY="$T/bin-with-approve"
rm -rf "$BINCOPY"; cp -R "$D/bin" "$BINCOPY"
"$BINCOPY/status.sh" --json --sf "$FX" > "$T/log/out" 2> "$T/log/err"; RC=$?
okj "copied bin directory with owner-approve.sh present reports actions.approve true" '.actions.approve == true' "$T/log/out"
BINCOPY_NO="$T/bin-without-approve"
rm -rf "$BINCOPY_NO"; cp -R "$D/bin" "$BINCOPY_NO"; rm -f "$BINCOPY_NO/owner-approve.sh"
"$BINCOPY_NO/status.sh" --json --sf "$FX" > "$T/log/out" 2> "$T/log/err"; RC=$?
ok "status with owner-approve.sh missing exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "missing owner-approve.sh sibling reports actions.approve false even when the switch is true" '.actions.approve == false' "$T/log/out"

echo "--- 3 and 4. documented key sets and source rows"
okj "sources has one row each for factory-files, orca, orca-questions, linear and forge in order" '.sources | map(.name) == ["factory-files","orca","orca-questions","linear","forge"]' "$T/log/out"
okj "orca and orca-questions are ok with a readAt; linear and forge are not-requested with null readAt" '(.sources | map(select(.name == "orca" or .name == "orca-questions")) | all(.[]; .state == "ok" and (.readAt | type) == "string" and .message == null)) and (.sources | map(select(.name == "linear" or .name == "forge")) | all(.[]; .state == "not-requested" and .readAt == null))' "$T/log/out"
okj "orca message is null and linear and forge say remote not requested" '.sources | map(select(.name != "factory-files")) | map(.message) == [null,null,"remote not requested","remote not requested"]' "$T/log/out"
okj "all source messages are null or from the closed list" '.sources | all(.[]; .message == null or (.message as $m | ["factory files read failed","orca not reachable","orca questions read failed","linear read failed","github checks read failed","gitlab checks read failed","remote not requested"] | index($m) != null))' "$T/log/out"

echo "--- 5. old and new claim folders"
new_fx
mkdir -p "$FX/state/claims/test-app/ENG-1" "$FX/state/claims/test-app/ENG-3" "$FX/state/claims/ENG-2" "$FX/state/claims/ENG-3" "$FX/state/claims/ENG-4"
jq -nc --arg t "$(ago 5)" '{issue:"ENG-1",repo:"acme/test-app",stage:"dev",stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-1/state.json"
jq -nc --arg t "$(ago 6)" '{issue:"ENG-2",repo:"acme/test-app",stage:"claimed",stageStartedAt:$t}' > "$FX/state/claims/ENG-2/state.json"
jq -nc --arg t "$(ago 3)" '{issue:"ENG-3",repo:"acme/test-app",stage:"dev",attempts:2,stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-3/state.json"
jq -nc --arg t "$(ago 7)" '{issue:"ENG-3",repo:"acme/test-app",stage:"claimed",attempts:9,stageStartedAt:$t}' > "$FX/state/claims/ENG-3/state.json"
jq -nc --arg t "$(ago 8)" '{issue:"ENG-4",stage:"claimed",stageStartedAt:$t}' > "$FX/state/claims/ENG-4/state.json"
run_sf "$FX"
okj "old and new claim folders: exits 0 and claims is an array of four" '.claims | type == "array" and length == 4' "$T/log/out"
okj "new folder claim appears with repository test-app" '.claims | any(.[]; .issue == "ENG-1" and .repository == "test-app")' "$T/log/out"
okj "pre-upgrade claim with repo appears with repository test-app" '.claims | any(.[]; .issue == "ENG-2" and .repository == "test-app")' "$T/log/out"
okj "key in both folders appears once with the new folder data" '(.claims | map(select(.issue == "ENG-3")) | length == 1) and (.claims | any(.[]; .issue == "ENG-3" and .stage == "dev" and .attempts == 2))' "$T/log/out"
okj "pre-upgrade claim with no repo is attributed to linear.projects[0]" '.claims | any(.[]; .issue == "ENG-4" and .repository == "test-app")' "$T/log/out"

echo "--- 5b. corrupt or missing new-folder state does not fall back to old copy"
new_fx
mkdir -p "$FX/state/claims/test-app/ENG-5" "$FX/state/claims/test-app/ENG-6" "$FX/state/claims/ENG-5" "$FX/state/claims/ENG-6" "$FX/state/claims/ENG-7"
printf '{ not json\n' > "$FX/state/claims/test-app/ENG-5/state.json"
jq -nc --arg t "$(ago 9)" '{issue:"ENG-5",repo:"acme/test-app",stage:"claimed",attempts:7,stageStartedAt:$t}' > "$FX/state/claims/ENG-5/state.json"
jq -nc --arg t "$(ago 9)" '{issue:"ENG-6",repo:"acme/test-app",stage:"claimed",attempts:8,stageStartedAt:$t}' > "$FX/state/claims/ENG-6/state.json"
jq -nc --arg t "$(ago 3)" '{issue:"ENG-7",repo:"acme/test-app",stage:"claimed",stageStartedAt:$t}' > "$FX/state/claims/ENG-7/state.json"
run_sf "$FX"
okj "corrupt new-folder state does not fall back to old copy" '.claims | all(.[]; .issue != "ENG-5")' "$T/log/out"
okj "missing new-folder state does not fall back to old copy" '.claims | all(.[]; .issue != "ENG-6")' "$T/log/out"
okj "old-only claim still appears" '.claims | any(.[]; .issue == "ENG-7")' "$T/log/out"
okj "new-folder fallback fixture keeps factory-files ok" '.sources[0].state == "ok"' "$T/log/out"

echo "--- 6. backups are ignored"
new_fx '.enabled = true'
mkdir -p "$FX/snapshot" "$FX/backups/init-20250101" "$FX/backups/upgrade-20250101/state/claims/ENG-901" "$FX/backups/workspace-20250101/state/claims/test-app/ENG-902" "$FX/state/claims/test-app/ENG-10"
printf '{"templateCommit":"maincommit","version":"1.2.3"}\n' > "$FX/snapshot/manifest.json"
jq -nc '{enabled:false,linear:{projects:["Backup App"]},repositories:{"Backup App":{github:"acme/backup",slug:"backup"}}}' > "$FX/backups/init-20250101/intake-policy.json"
jq -nc '{issue:"ENG-901",repo:"acme/test-app",stage:"dev"}' > "$FX/backups/upgrade-20250101/state/claims/ENG-901/state.json"
jq -nc '{issue:"ENG-902",repo:"acme/backup",stage:"dev"}' > "$FX/backups/workspace-20250101/state/claims/test-app/ENG-902/state.json"
jq -nc '{issue:"ENG-10",repo:"acme/test-app",stage:"dev"}' > "$FX/state/claims/test-app/ENG-10/state.json"
run_sf "$FX"
okj "backups ignored: only the real claim appears" '(.claims | map(.issue)) == ["ENG-10"]' "$T/log/out"
okj "backups ignored: main policy enabled and repository are used" '.factory.enabled == true and (.repositories | map(.name)) == ["Test App"]' "$T/log/out"
okj "backups ignored: main manifest templateCommit is used" '.factory.templateCommit == "maincommit"' "$T/log/out"
okj "backups ignored: main manifest version is used" '.factory.version == "1.2.3"' "$T/log/out"
ok "backups ignored: no backup ticket key appears anywhere in the output" "! grep -Eq 'ENG-90[12]|Backup App|acme/backup' '$T/log/out'"

echo "--- 7. bad input is skipped, not fatal"
new_fx
mkdir -p "$FX/state/claims/test-app/ENG-10" "$FX/state/claims/test-app/ENG-11" "$FX/state/claims/BAD_NAME" "$FX/state/claims/test-app/NOT_A_KEY" "$FX/state/claims/test-app/ENG-14" "$FX/state/claims/ENG-15" "$FX/logs"
printf '{ not json\n' > "$FX/state/claims/test-app/ENG-10/state.json"
jq -nc '{issue:"ENG-12",stage:"dev"}' > "$FX/state/claims/BAD_NAME/state.json"
jq -nc '{issue:"ENG-13",stage:"dev"}' > "$FX/state/claims/test-app/NOT_A_KEY/state.json"
jq -nc --arg t "$(ago 4)" '{issue:"ENG-14",repo:"acme/test-app",stage:"dev",stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-14/state.json"
jq -nc --arg t "$(ago 5)" '{issue:"ENG-15",repo:"acme/test-app",stage:"claimed",stageStartedAt:$t}' > "$FX/state/claims/ENG-15/state.json"
T14=$(ago 3); T15=$(ago 2)
{
  printf '{"time":"%s","issue":"ENG-14","stage":"dev","result":"RESULT_KEEP_OUT"}\n' "$T14"
  printf '[]\n'
  printf '{"issue":"ENG-16","stage":"dev"}\n'
  printf '{"time":"%s","event":"merged","issue":"ENG-15","stage":"claimed","result":"MERGED_KEEP_OUT"}\n' "$T15"
  printf '{"time":"not-a-time","issue":"ENG-17","stage":"dev"}\n'
  printf '{"time":"%s","issue":"ENG-14","stage":"dev","truncated":' "$(ago 1)"
} > "$FX/logs/factory.jsonl"
run_sf "$FX"
okj "bad input skipped: factory-files stays ok" '.sources | map(select(.name == "factory-files")) | .[0].state == "ok" and .[0].message == null' "$T/log/out"
okj "bad input skipped: merged event without a pull request is not shipped" '.shipped == []' "$T/log/out"
okj "bad input skipped: only the two valid claims appear" '(.claims | map(.issue) | sort) == ["ENG-14","ENG-15"]' "$T/log/out"
okj "bad input skipped: recent keeps valid neighbours around bad lines" "(.recent | length == 2) and (.recent[0].time == \"$T15\") and (.recent[1].time == \"$T14\")" "$T/log/out"
okj "bad input skipped: merged event maps to type merged" '.recent | any(.[]; .type == "merged" and .issue == "ENG-15")' "$T/log/out"
okj "bad input skipped: malformed and truncated log lines never appear" '(.recent | all(.[]; .issue == "ENG-14" or .issue == "ENG-15")) and ([.recent[].type] | all(.[]; . == "merged" or . == "action" or . == "worker_start"))' "$T/log/out"
ok "bad input skipped: raw result log text is not emitted" "! grep -Fq 'RESULT_KEEP_OUT' '$T/log/out' && ! grep -Fq 'MERGED_KEEP_OUT' '$T/log/out'"

new_fx
mkdir -p "$FX/state/claims/test-app/ENG-20" "$FX/logs/factory.jsonl"
jq -nc --arg t "$(ago 2)" '{issue:"ENG-20",repo:"acme/test-app",stage:"dev",stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-20/state.json"
run_sf "$FX"
okj "unreadable log: recent is null and factory-files failed" '.recent == null and (.sources | map(select(.name == "factory-files")) | .[0].state == "failed" and .[0].message == "factory files read failed")' "$T/log/out"
okj "unreadable log: shipped is null" '.shipped == null' "$T/log/out"
okj "unreadable log: claims are still present" '.claims | length == 1 and .[0].issue == "ENG-20"' "$T/log/out"

echo "--- 8. status rules"
new_fx
mkdir -p "$FX/state/claims/test-app"
mk() { mkdir -p "$FX/state/claims/test-app/$1"; }
mk ENG-101; jq -nc --arg t "$(ago 10)" '{issue:"ENG-101",repo:"acme/test-app",stage:"done",stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-101/state.json"
mk ENG-102; jq -nc --arg s "$(ago 8)" --arg t "$(ago 5)" '{issue:"ENG-102",repo:"acme/test-app",stage:"awaiting-approval",awaitingSince:$s,stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-102/state.json"
mk ENG-103; jq -nc --arg t "$(ago 4)" '{issue:"ENG-103",repo:"acme/test-app",stage:"dev",onHold:true,stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-103/state.json"
mk ENG-104; jq -nc --arg t "$(ago 4)" '{issue:"ENG-104",repo:"acme/test-app",stage:"dev",onHold:true,overlapPr:42,overlapIssue:"ENG-199",stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-104/state.json"
mk ENG-105; jq -nc --arg t "$(ago 4)" '{issue:"ENG-105",repo:"acme/test-app",stage:"spec",onHold:true,blockerIssue:"ENG-200",stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-105/state.json"
RWU=$((NOW_EPOCH + 20 * 60))
mk ENG-106; jq -nc --arg t "$(ago 6)" --argjson rw "$RWU" '{issue:"ENG-106",repo:"acme/test-app",stage:"ci-wait",stageStartedAt:$t,reviewWaitUntil:$rw}' > "$FX/state/claims/test-app/ENG-106/state.json"
BOT_SENT=$((NOW_EPOCH - 5 * 60))
mk ENG-107; jq -nc --arg t "$(ago 5)" '{issue:"ENG-107",repo:"acme/test-app",stage:"review",reviewRoute:"bot",botSentAt:$t,stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-107/state.json"
mk ENG-108; jq -nc --arg t "$(ago 20)" '{issue:"ENG-108",repo:"acme/test-app",stage:"review",reviewRoute:"bot",botSentAt:$t,stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-108/state.json"
BOT20_SENT=$((NOW_EPOCH - 20 * 60))
mk ENG-121; jq -nc --arg t "$(ago 20)" --arg w "$(ago 19)" '{issue:"ENG-121",repo:"acme/test-app",stage:"review",reviewRoute:"bot",botSentAt:$t,botWorkingAt:$w,stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-121/state.json"
mk ENG-122; jq -nc --arg t "$(ago 20)" --arg w "$(ago 25)" '{issue:"ENG-122",repo:"acme/test-app",stage:"review",reviewRoute:"bot",botSentAt:$t,botWorkingAt:$w,stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-122/state.json"
mk ENG-109; jq -nc --arg t "$(ago 5)" '{issue:"ENG-109",repo:"acme/test-app",stage:"merge-queue",stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-109/state.json"
mk ENG-110; jq -nc --arg t "$(ago 120)" '{issue:"ENG-110",repo:"acme/test-app",stage:"dev",stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-110/state.json"
mk ENG-111; jq -nc --arg t "$(ago 38)" '{issue:"ENG-111",repo:"acme/test-app",stage:"claimed",stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-111/state.json"
CI_START=$((NOW_EPOCH - 40 * 60))
mk ENG-112; jq -nc --arg t "$(ago 40)" '{issue:"ENG-112",repo:"acme/test-app",stage:"ci-wait",stageStartedAt:$t,ciWaitStartedAt:$t}' > "$FX/state/claims/test-app/ENG-112/state.json"
mk ENG-113; jq -nc --arg t "$(ago 5)" '{issue:"ENG-113",repo:"acme/test-app",stage:"dev",stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-113/state.json"
REL_TS=$(ago 5)
mk ENG-114; jq -nc --arg t "$(ago 15)" --arg r "$REL_TS" '{issue:"ENG-114",repo:"acme/test-app",stage:"released",stageStartedAt:$t,releasedAt:$r}' > "$FX/state/claims/test-app/ENG-114/state.json"
mk ENG-115; jq -nc --arg t "$(ago 4)" '{issue:"ENG-115",repo:"acme/test-app",stage:"dev",onHold:true,waitingForPr:144,stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-115/state.json"
mk ENG-116; jq -nc --arg t "$(ago 4)" '{issue:"ENG-116",repo:"acme/test-app",stage:"spec",onHold:true,waitingForIssue:"ENG-271",stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-116/state.json"
mk ENG-117; jq -nc --arg t "$(ago 5)" --arg r "$(ago 3)" '{issue:"ENG-117",repo:"acme/test-app",stage:"review",reviewRoute:"bot",botSentAt:$t,botReplyAt:$r,reviewApproved:true,stageStartedAt:$t,dispatchId:"disp-approved-bot"}' > "$FX/state/claims/test-app/ENG-117/state.json"
mk ENG-118; jq -nc --arg t "$(ago 5)" '{issue:"ENG-118",repo:"acme/test-app",stage:"review",reviewApproved:true,stageStartedAt:$t,dispatchId:"disp-approved-worker"}' > "$FX/state/claims/test-app/ENG-118/state.json"
mk ENG-119; jq -nc --arg t "$(ago 60)" --arg r "$(ago 58)" '{issue:"ENG-119",repo:"acme/test-app",stage:"review",reviewRoute:"bot",botSentAt:$t,botReplyAt:$r,reviewApproved:true,stageStartedAt:$t,dispatchId:"disp-approved-past"}' > "$FX/state/claims/test-app/ENG-119/state.json"
mk ENG-120; jq -nc --arg t "$(ago 5)" '{issue:"ENG-120",repo:"acme/test-app",stage:"review",reviewApproved:false,stageStartedAt:$t,dispatchId:"disp-review-live"}' > "$FX/state/claims/test-app/ENG-120/state.json"
mkdir -p "$FX/logs"
{
  printf '{"time":"%s","event":"worker_start","issue":"ENG-113","stage":"dev","model":"acme/model-old","result":"SECRET_RESULT"}\n' "$(ago 6)"
  printf '{"time":"%s","event":"worker_start","issue":"ENG-113","stage":"dev","model":"acme/model-zzz","result":"SECRET_RESULT"}\n' "$(ago 4)"
} > "$FX/logs/factory.jsonl"
WLMAP_RULES=$(jq -nc '{
  "disp-approved-bot": {ok:true,result:{stage:"settled"}},
  "disp-approved-worker": {ok:true,result:{stage:"settled"}},
  "disp-approved-past": {ok:true,result:{stage:"settled"}},
  "disp-review-live": {ok:true,result:{stage:"running"}}
}')
STUB_ORCA_WORKER_MAP="$WLMAP_RULES" run_sf "$FX"
ok "status rules fixture exits 0" "[ $RC = 0 ]"
check_shape "status rules" "$T/log/out"
okj "stage done gives done / stage is done" '.claims | any(.[]; .issue == "ENG-101" and .stage == "done" and .status == "done" and .statusReason == "stage is done" and .needsOwner == false)' "$T/log/out"
okj "awaiting-approval gives needs-you-approve-merge and default ownerAction" '.claims | any(.[]; .issue == "ENG-102" and .status == "needs-you-approve-merge" and .statusReason == "stage is awaiting-approval" and .needsOwner == true and .ownerAction == "add merge-approved or comment /merge")' "$T/log/out"
okj "owner hold gives needs-you-decision with ownerAction and needsOwner" '.claims | any(.[]; .issue == "ENG-103" and .status == "needs-you-decision" and .statusReason == "on hold, no overlap or blocker recorded" and .needsOwner == true and .ownerAction == "answer the open question on the ticket")' "$T/log/out"
okj "overlap hold gives waiting-other-work with blockedBy pr and issue" '.claims | any(.[]; .issue == "ENG-104" and .status == "waiting-other-work" and .statusReason == "on hold, overlap or blocker recorded" and .needsOwner == false and .blockedBy.pr == 42 and .blockedBy.issue == "ENG-199")' "$T/log/out"
okj "blockerIssue hold gives waiting-other-work with blockedBy issue" '.claims | any(.[]; .issue == "ENG-105" and .status == "waiting-other-work" and .statusReason == "on hold, overlap or blocker recorded" and .blockedBy.pr == null and .blockedBy.issue == "ENG-200")' "$T/log/out"
RW_EXPECT=$(iso_at "$RWU")
okj "future reviewWaitUntil gives waiting-reviews with converted UTC waitUntil and timeoutAt" "(.claims | any(.[]; .issue == \"ENG-106\" and .status == \"waiting-reviews\" and .statusReason == \"review wait still running\" and .review.waitUntil == \"$RW_EXPECT\" and .timeoutAt == \"$RW_EXPECT\"))" "$T/log/out"
ok "future reviewWaitUntil: raw epoch never appears in output" "! grep -Fq '$RWU' '$T/log/out'"
BOT_EXPECT=$(iso_at $((BOT_SENT + 600)))
okj "bot review inside reply window gives waiting-reviews and bot timeoutAt" "(.claims | any(.[]; .issue == \"ENG-107\" and .status == \"waiting-reviews\" and .statusReason == \"bot review requested, no reply yet\" and .timeoutAt == \"$BOT_EXPECT\" and .review.route == \"bot\"))" "$T/log/out"
okj "bot review past reply window gives stuck / past the time limit" '.claims | any(.[]; .issue == "ENG-108" and .status == "stuck" and .statusReason == "past the time limit")' "$T/log/out"
BOT_HARD_EXPECT=$(iso_at $((BOT20_SENT + 180 * 60)))
okj "fresh botWorkingAt at 20 minutes keeps waiting-reviews with the hard limit deadline" "(.claims | any(.[]; .issue == \"ENG-121\" and .status == \"waiting-reviews\" and .statusReason == \"bot review requested, no reply yet\" and .timeoutAt == \"$BOT_HARD_EXPECT\" and .review.route == \"bot\"))" "$T/log/out"
okj "botWorkingAt older than botSentAt at 20 minutes is stuck" '.claims | any(.[]; .issue == "ENG-122" and .status == "stuck" and .statusReason == "past the time limit")' "$T/log/out"
okj "merge-queue inside its limit gives merging / stage is merge-queue" '.claims | any(.[]; .issue == "ENG-109" and .status == "merging" and .statusReason == "stage is merge-queue")' "$T/log/out"
okj "old lastProgressAt gives stuck / past the time limit" '.claims | any(.[]; .issue == "ENG-110" and .status == "stuck" and .statusReason == "past the time limit")' "$T/log/out"
okj "80 percent of stage limit gives at-risk / stage reason" '.claims | any(.[]; .issue == "ENG-111" and .status == "at-risk" and .statusReason == "past 70 percent of the stage time limit")' "$T/log/out"
CI_EXPECT=$(iso_at $((CI_START + 60 * 60)))
okj "ci-wait with recent ciWaitStartedAt gives working against 60 minutes, not 45" "(.claims | any(.[]; .issue == \"ENG-112\" and .status == \"working\" and .statusReason == \"active claim, no earlier rule matched\" and .timeoutAt == \"$CI_EXPECT\"))" "$T/log/out"
okj "dev inside its limit gives null status, reason, needsOwner and ownerAction" '.claims | any(.[]; .issue == "ENG-113" and .status == null and .statusReason == null and .needsOwner == null and .ownerAction == null and (.timeoutAt | type) == "string")' "$T/log/out"
okj "worker.model uses newest worker_start log line" '.claims | any(.[]; .issue == "ENG-113" and .worker.model == "acme/model-zzz")' "$T/log/out"
okj "released claim gives null status, reason, needsOwner and ownerAction" "(.claims | any(.[]; .issue == \"ENG-114\" and .status == null and .statusReason == null and .needsOwner == null and .ownerAction == null and .waitingSince == \"$REL_TS\"))" "$T/log/out"
okj "waitingForPr hold gives waiting-other-work with recorded wait reason, blockedBy.pr and waitingSince" '.claims | any(.[]; .issue == "ENG-115" and .status == "waiting-other-work" and .statusReason == "on hold, waiting for a recorded pull request or ticket" and .needsOwner == false and .blockedBy.pr == 144 and .blockedBy.issue == null and .waitingSince == .stageStartedAt)' "$T/log/out"
okj "waitingForIssue hold gives waiting-other-work with recorded wait reason, blockedBy.issue and waitingSince" '.claims | any(.[]; .issue == "ENG-116" and .status == "waiting-other-work" and .statusReason == "on hold, waiting for a recorded pull request or ticket" and .needsOwner == false and .blockedBy.pr == null and .blockedBy.issue == "ENG-271" and .waitingSince == .stageStartedAt)' "$T/log/out"
okj "approved bot review with no live worker gives merging with approved review reason" '.claims | any(.[]; .issue == "ENG-117" and .status == "merging" and .statusReason == "review approved, waiting for the tests or the merge queue" and .needsOwner == false and .worker.live == false and .review.approved == true and .review.route == "bot" and .waitingSince == .stageStartedAt)' "$T/log/out"
okj "approved worker review with no live worker gives merging with approved review reason" '.claims | any(.[]; .issue == "ENG-118" and .status == "merging" and .statusReason == "review approved, waiting for the tests or the merge queue" and .needsOwner == false and .worker.live == false and .worker.role == "code-reviewer" and .review.approved == true and .waitingSince == .stageStartedAt)' "$T/log/out"
okj "approved review past its time limit still gives stuck" '.claims | any(.[]; .issue == "ENG-119" and .status == "stuck" and .statusReason == "past the time limit" and .worker.live == false and .review.approved == true)' "$T/log/out"
okj "live worker at stage review still gives working with worker live and code-reviewer role" '.claims | any(.[]; .issue == "ENG-120" and .status == "working" and .statusReason == "worker live" and .worker.live == true and .worker.role == "code-reviewer")' "$T/log/out"
ok "status rules: no raw result log text appears" "! grep -Fq 'SECRET_RESULT' '$T/log/out'"
okj "ownerQueue has approve-merge since awaitingSince and decision since stageStartedAt" "(.ownerQueue | map({type: .type, issue: .issue, since: .since, title: .title, url: .url}) == [{\"type\":\"approve-merge\",\"issue\":\"ENG-102\",\"since\":\"$(ago 8)\",\"title\":null,\"url\":null},{\"type\":\"decision\",\"issue\":\"ENG-103\",\"since\":\"$(ago 4)\",\"title\":null,\"url\":null}])" "$T/log/out"
okj "recorded wait holds are absent from ownerQueue while the bare hold is present" '(.ownerQueue | map(.issue) | index("ENG-103")) != null and (.ownerQueue | map(.issue) | index("ENG-115")) == null and (.ownerQueue | map(.issue) | index("ENG-116")) == null' "$T/log/out"
okj "ownerQueue rows are unique by issue" '((.ownerQueue | map(.issue) | length) == (.ownerQueue | map(.issue) | unique | length))' "$T/log/out"
okj "limits slotsUsed and held count only active unheld/held implementation claims" '.limits.slotsUsed == 15 and .limits.held == 5' "$T/log/out"

echo "--- 8a. a worker hard cap smaller than the bot reply timeout bounds the bot deadline"
new_fx '.limits.workerHardCapMinutes=5 | .stageRouting.botReplyTimeoutMinutes=10'
mkdir -p "$FX/state/claims/test-app/ENG-123" "$FX/state/claims/test-app/ENG-124"
BOT_CLAMP_SENT=$((NOW_EPOCH - 4 * 60))
mk ENG-123; jq -nc --arg t "$(ago 6)" '{issue:"ENG-123",repo:"acme/test-app",stage:"review",reviewRoute:"bot",botSentAt:$t,stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-123/state.json"
mk ENG-124; jq -nc --arg t "$(ago 4)" '{issue:"ENG-124",repo:"acme/test-app",stage:"review",reviewRoute:"bot",botSentAt:$t,stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-124/state.json"
run_sf "$FX"
ok "bot deadline clamp fixture exits 0" "[ $RC = 0 ]"
BOT_CLAMP_EXPECT=$(iso_at $((BOT_CLAMP_SENT + 5 * 60)))
okj "bot reply timeout above the worker hard cap is clamped to the hard cap" '.claims | any(.[]; .issue == "ENG-123" and .status == "stuck" and .statusReason == "past the time limit")' "$T/log/out"
okj "clamped bot deadline gives waiting-reviews with the hard cap timeoutAt" "(.claims | any(.[]; .issue == \"ENG-124\" and .status == \"waiting-reviews\" and .statusReason == \"bot review requested, no reply yet\" and .timeoutAt == \"$BOT_CLAMP_EXPECT\" and .review.route == \"bot\"))" "$T/log/out"

echo "--- 8b. recorded wait fields on a claim that is not on hold never fill blockedBy"
new_fx
mkdir -p "$FX/state/claims/test-app"
mk ENG-121; jq -nc --arg t "$(ago 4)" '{issue:"ENG-121",repo:"acme/test-app",stage:"dev",onHold:false,waitingForPr:144,waitingForIssue:"ENG-271",stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-121/state.json"
run_sf "$FX"
ok "stale recorded wait fields with onHold false: status exits 0" "[ $RC = 0 ]"
okj "resumed claim with stale wait fields reports no blockedBy and is not waiting-other-work" '.claims | any(.[]; .issue == "ENG-121" and .blockedBy.pr == null and .blockedBy.issue == null and .status != "waiting-other-work")' "$T/log/out"

echo "--- 8c. approved review freshness uses a known local head and keeps unknown heads on the recorded approval"
mkdir -p "$T/localco/.git/refs/heads/factory"
new_fx ".repositories[\"Test App\"].path = \"$T/localco\""
mkdir -p "$FX/state/claims/test-app"
mk ENG-130; jq -nc --arg t "$(ago 5)" '{issue:"ENG-130",repo:"acme/test-app",stage:"review",reviewApproved:true,reviewPostedHead:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",stageStartedAt:$t,dispatchId:"disp-130",prNumber:130}' > "$FX/state/claims/test-app/ENG-130/state.json"
mk ENG-131; jq -nc --arg t "$(ago 5)" '{issue:"ENG-131",repo:"acme/test-app",stage:"review",reviewApproved:true,reviewPostedHead:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",stageStartedAt:$t,dispatchId:"disp-131",prNumber:131}' > "$FX/state/claims/test-app/ENG-131/state.json"
mk ENG-132; jq -nc --arg t "$(ago 5)" '{issue:"ENG-132",repo:"acme/test-app",stage:"review",reviewApproved:true,reviewPostedHead:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",stageStartedAt:$t,dispatchId:"disp-132",prNumber:132}' > "$FX/state/claims/test-app/ENG-132/state.json"
mk ENG-133; jq -nc --arg t "$(ago 5)" '{issue:"ENG-133",repo:"acme/test-app",stage:"review",reviewApproved:true,stageStartedAt:$t,dispatchId:"disp-133",prNumber:133}' > "$FX/state/claims/test-app/ENG-133/state.json"
mk ENG-134; jq -nc --arg t "$(ago 5)" '{issue:"ENG-134",repo:"acme/test-app",stage:"review",reviewApproved:true,reviewPostedHead:null,stageStartedAt:$t,dispatchId:"disp-134",prNumber:134}' > "$FX/state/claims/test-app/ENG-134/state.json"
mk ENG-135; jq -nc --arg t "$(ago 5)" '{issue:"ENG-135",repo:"acme/test-app",stage:"review",reviewApproved:true,reviewPostedHead:"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee",reviewPostedLocalHead:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",stageStartedAt:$t,dispatchId:"disp-135",prNumber:135}' > "$FX/state/claims/test-app/ENG-135/state.json"
mk ENG-136; jq -nc --arg t "$(ago 5)" '{issue:"ENG-136",repo:"acme/test-app",stage:"review",reviewApproved:true,reviewPostedHead:"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee",reviewPostedLocalHead:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",stageStartedAt:$t,dispatchId:"disp-136",prNumber:136}' > "$FX/state/claims/test-app/ENG-136/state.json"
printf 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n' > "$T/localco/.git/refs/heads/factory/ENG-130"
printf 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\n' > "$T/localco/.git/refs/heads/factory/ENG-131"
printf 'cccccccccccccccccccccccccccccccccccccccc\n' > "$T/localco/.git/refs/heads/factory/ENG-133"
printf 'dddddddddddddddddddddddddddddddddddddddd\n' > "$T/localco/.git/refs/heads/factory/ENG-134"
printf 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\n' > "$T/localco/.git/refs/heads/factory/ENG-135"
printf 'ffffffffffffffffffffffffffffffffffffffff\n' > "$T/localco/.git/refs/heads/factory/ENG-136"
FRESH_WORKER_MAP=$(jq -nc '["disp-130","disp-131","disp-132","disp-133","disp-134","disp-135","disp-136"] | map({key:.,value:{ok:true,result:{stage:"settled"}}}) | from_entries')
: > "$STUB_LOG"
STUB_ORCA_WORKER_MAP="$FRESH_WORKER_MAP" run_sf "$FX"
ok "approved review freshness fixture exits 0" "[ $RC = 0 ]"
okj "fresh recorded head equal to the local ref reports merging" '.claims | any(.[]; .issue == "ENG-130" and .status == "merging" and .statusReason == "review approved, waiting for the tests or the merge queue" and .review.approved == true and .worker.live == false)' "$T/log/out"
okj "stale recorded head different from the local ref is not merging" '.claims | any(.[]; .issue == "ENG-131" and .status != "merging" and .status == "stuck" and .statusReason == "worker stage with no live worker" and .review.approved == true)' "$T/log/out"
okj "unknown head falls back to the recorded approval and reports merging" '.claims | any(.[]; .issue == "ENG-132" and .status == "merging" and .statusReason == "review approved, waiting for the tests or the merge queue")' "$T/log/out"
okj "known head with missing reviewPostedHead is not merging" '.claims | any(.[]; .issue == "ENG-133" and .status != "merging" and .status == "stuck" and .review.approved == true)' "$T/log/out"
okj "known head with null reviewPostedHead is not merging" '.claims | any(.[]; .issue == "ENG-134" and .status != "merging" and .status == "stuck" and .review.approved == true)' "$T/log/out"
okj "forge-only recorded head with unchanged local ref reports merging" '.claims | any(.[]; .issue == "ENG-135" and .status == "merging" and .statusReason == "review approved, waiting for the tests or the merge queue" and .review.approved == true and .worker.live == false)' "$T/log/out"
okj "forge-only recorded head with moved local ref is stale and not merging" '.claims | any(.[]; .issue == "ENG-136" and .status != "merging" and .status == "stuck" and .statusReason == "worker stage with no live worker" and .review.approved == true)' "$T/log/out"
ok "plain --json with a local ref reads no forge or network client" "! grep -Eq '^(gh|glab) ' '$STUB_LOG'"

new_fx '.repositories["Test App"].allowBotMerge = false'
mkdir -p "$FX/state/claims/test-app/ENG-120"
jq -nc '{issue:"ENG-120",repo:"acme/test-app",stage:"awaiting-approval"}' > "$FX/state/claims/test-app/ENG-120/state.json"
run_sf "$FX"
okj "allowBotMerge false makes repository mergeMode never" '.repositories[0].mergeMode == "never"' "$T/log/out"
okj "awaiting-approval on never repository gives manual merge ownerAction" '.claims | any(.[]; .issue == "ENG-120" and .status == "needs-you-approve-merge" and .ownerAction == "merge the pull request by hand")' "$T/log/out"

new_fx '.merge.approval.approvedLabel = "ready-now" | .merge.approval.command = "/ship"'
mkdir -p "$FX/state/claims/test-app/ENG-121"
jq -nc '{issue:"ENG-121",repo:"acme/test-app",stage:"awaiting-approval"}' > "$FX/state/claims/test-app/ENG-121/state.json"
run_sf "$FX"
okj "custom approvedLabel and approval.command produce the custom ownerAction" '.claims | any(.[]; .issue == "ENG-121" and .ownerAction == "add ready-now or comment /ship")' "$T/log/out"

echo "--- 9. limits counts across repositories and mergeMode resolution"
new_fx '.repositories = {
  "Alpha App": {github:"acme/alpha", slug:"alpha-app", mergeMode:"auto"},
  "Beta App": {github:"acme/beta", slug:"beta-app", mergeMode:"onApproval", allowBotMerge:false},
  "Gamma App": {github:"acme/GammaRepo", allowBotMerge:true},
  "Delta App": {github:"acme/delta", slug:"delta-app", allowBotMerge:"yes"},
  "GitLab App": {forge:"gitlab", host:"gitlab.example.com", project:"group/SubProj", allowBotMerge:true}
} | .linear.projects = ["Alpha App"] | .merge.mode = "onApproval"'
mkdir -p "$FX/state/claims/alpha-app/ENG-201" "$FX/state/claims/alpha-app/ENG-202" "$FX/state/claims/beta-app/ENG-203" "$FX/state/claims/beta-app/ENG-204" "$FX/state/claims/beta-app/ENG-205" "$FX/state/claims/beta-app/ENG-206" "$FX/state/claims/beta-app/ENG-207"
printf '%s\n' '{"issue":"ENG-201","repo":"acme/alpha","stage":"dev"}' > "$FX/state/claims/alpha-app/ENG-201/state.json"
printf '%s\n' '{"issue":"ENG-202","repo":"acme/alpha","stage":"dev","onHold":true}' > "$FX/state/claims/alpha-app/ENG-202/state.json"
printf '%s\n' '{"issue":"ENG-203","repo":"acme/beta","stage":"claimed"}' > "$FX/state/claims/beta-app/ENG-203/state.json"
printf '%s\n' '{"issue":"ENG-204","repo":"acme/beta","stage":"done"}' > "$FX/state/claims/beta-app/ENG-204/state.json"
printf '%s\n' '{"issue":"ENG-205","repo":"acme/beta","stage":"released"}' > "$FX/state/claims/beta-app/ENG-205/state.json"
printf '%s\n' '{"issue":"ENG-206","repo":"acme/beta","stage":"dev","kind":"idea"}' > "$FX/state/claims/beta-app/ENG-206/state.json"
printf '%s\n' '{"issue":"ENG-207","repo":"acme/beta","stage":"dev","kind":"impl","onHold":true}' > "$FX/state/claims/beta-app/ENG-207/state.json"
run_sf "$FX"
okj "slotsUsed and held sum implementation claims across two repositories" '.limits.slotsUsed == 2 and .limits.held == 2' "$T/log/out"
okj "repository mergeMode resolves override, repository false, global mode and non-boolean fail-safe" '.repositories | map({name, mergeMode}) == [{"name":"Alpha App","mergeMode":"auto"},{"name":"Beta App","mergeMode":"never"},{"name":"Gamma App","mergeMode":"onApproval"},{"name":"Delta App","mergeMode":"never"},{"name":"GitLab App","mergeMode":"onApproval"}]' "$T/log/out"
okj "repository slug falls back to lowercased last path segment and GitLab URL is built" '.repositories | (any(.[]; .name == "Gamma App" and .slug == "gammarepo") and any(.[]; .name == "GitLab App" and .slug == "subproj" and .forge == "gitlab" and .url == "https://gitlab.example.com/group/SubProj"))' "$T/log/out"
jq '.merge.allowBotMerge = false' "$FX/intake-policy.json" > "$FX/pol.tmp" && mv "$FX/pol.tmp" "$FX/intake-policy.json"
run_sf "$FX"
okj "global allowBotMerge false turns every repository mergeMode into never" '.repositories | all(.[]; .mergeMode == "never")' "$T/log/out"
jq '.merge.allowBotMerge = "yes"' "$FX/intake-policy.json" > "$FX/pol.tmp" && mv "$FX/pol.tmp" "$FX/intake-policy.json"
run_sf "$FX"
okj "non-boolean global allowBotMerge fail-safe turns every mergeMode into never" '.repositories | all(.[]; .mergeMode == "never")' "$T/log/out"

echo "--- 9b. clash round limit and claim clashRounds fields"
new_fx '.limits.maxClashRounds = 7'
mkdir -p "$FX/state/claims/test-app/ENG-210" "$FX/state/claims/test-app/ENG-211"
jq -nc --arg t "$(ago 5)" '{issue:"ENG-210",repo:"acme/test-app",stage:"dev",attempts:2,clashRounds:4,stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-210/state.json"
jq -nc --arg t "$(ago 4)" '{issue:"ENG-211",repo:"acme/test-app",stage:"dev",attempts:1,stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-211/state.json"
run_sf "$FX"
okj "clash limits: policy maxClashRounds is reported" '.limits.maxClashRounds == 7' "$T/log/out"
okj "clash limits: recorded clashRounds is reported per claim" '.claims | any(.[]; .issue == "ENG-210" and .attempts == 2 and .clashRounds == 4)' "$T/log/out"
okj "clash limits: a claim without clashRounds reports 0 and keeps its attempts" '.claims | any(.[]; .issue == "ENG-211" and .attempts == 1 and .clashRounds == 0)' "$T/log/out"
new_fx
run_sf "$FX"
okj "clash limits: a missing policy key reports the default 10" '.limits.maxClashRounds == 10' "$T/log/out"
new_fx '.limits.maxClashRounds = "many"'
run_sf "$FX"
okj "clash limits: a non-integer policy value reports the enforced default 10" '.limits.maxClashRounds == 10' "$T/log/out"
new_fx '.limits.maxClashRounds = 0'
run_sf "$FX"
okj "clash limits: a zero policy value reports the enforced default 10" '.limits.maxClashRounds == 10' "$T/log/out"
new_fx '.limits.maxClashRounds = -3'
run_sf "$FX"
okj "clash limits: a negative policy value reports the enforced default 10" '.limits.maxClashRounds == 10' "$T/log/out"
new_fx '.limits.maxClashRounds = 2.5'
run_sf "$FX"
okj "clash limits: a fractional policy value reports the enforced default 10" '.limits.maxClashRounds == 10' "$T/log/out"

echo "--- 9c. real-problem round limit mirrors the enforced default"
new_fx '.limits.maxRemediationAttempts = 5'
run_sf "$FX"
okj "attempt limits: policy maxRemediationAttempts is reported" '.limits.maxAttempts == 5' "$T/log/out"
new_fx 'del(.limits.maxRemediationAttempts)'
run_sf "$FX"
okj "attempt limits: a missing policy key reports the default 3" '.limits.maxAttempts == 3' "$T/log/out"
new_fx '.limits.maxRemediationAttempts = 0'
run_sf "$FX"
okj "attempt limits: a zero policy value reports the enforced default 3" '.limits.maxAttempts == 3' "$T/log/out"
new_fx '.limits.maxRemediationAttempts = -2'
run_sf "$FX"
okj "attempt limits: a negative policy value reports the enforced default 3" '.limits.maxAttempts == 3' "$T/log/out"
new_fx '.limits.maxRemediationAttempts = "many"'
run_sf "$FX"
okj "attempt limits: a non-integer policy value reports the enforced default 3" '.limits.maxAttempts == 3' "$T/log/out"
new_fx '.limits.maxRemediationAttempts = 2.5'
run_sf "$FX"
okj "attempt limits: a fractional policy value reports the enforced default 3" '.limits.maxAttempts == 3' "$T/log/out"

echo "--- 10. order and caps"
new_fx
mkdir -p "$FX/state/claims/test-app" "$FX/logs"
for i in $(seq 0 59); do
  key="DON-$((100 + i))"
  ts=$(iso_at $((NOW_EPOCH - (i + 1) * 60)))
  mkdir -p "$FX/state/claims/test-app/$key"
  printf '{"issue":"%s","repo":"acme/test-app","stage":"done","startedAt":"%s","stageStartedAt":"%s","updatedAt":"%s"}\n' "$key" "$ts" "$ts" "$ts" > "$FX/state/claims/test-app/$key/state.json"
done
mkdir -p "$FX/state/claims/test-app/ACT-1" "$FX/state/claims/test-app/ACT-2"
printf '{"issue":"ACT-1","repo":"acme/test-app","stage":"dev","stageStartedAt":"%s"}\n' "$(ago_s 30)" > "$FX/state/claims/test-app/ACT-1/state.json"
printf '{"issue":"ACT-2","repo":"acme/test-app","stage":"claimed"}\n' > "$FX/state/claims/test-app/ACT-2/state.json"
{
  for k in $(seq 0 24); do
    ts=$(iso_at $((NOW_EPOCH - k * 10)))
    if [ "$k" = 0 ]; then
      printf '{"time":"%s","event":"merged","issue":"LOG-0","stage":"merge","result":"x"}\n' "$ts"
    elif [ "$k" = 1 ]; then
      printf '{"time":"%s","event":"worker_start","issue":"LOG-1","stage":"dev","model":"acme/model-a"}\n' "$ts"
    else
      printf '{"time":"%s","issue":"LOG-%s","stage":"dev","result":"x"}\n' "$ts" "$k"
    fi
  done
} > "$FX/logs/factory.jsonl"
run_sf "$FX"
okj "order and caps: 2 active plus exactly 50 finished claims" '(.claims | length == 52) and (.claims | map(select(.stage == "done")) | length == 50)' "$T/log/out"
okj "order and caps: every active claim appears" '.claims | ([.[] | select(.issue == "ACT-1" or .issue == "ACT-2")] | length == 2) and any(.[]; .issue == "ACT-2" and .lastProgressAt == null)' "$T/log/out"
okj "order and caps: newest 50 finished claims are kept and oldest 10 dropped" '(.claims | any(.[]; .issue == "DON-100") and any(.[]; .issue == "DON-149")) and (.claims | all(.[]; .issue != "DON-150" and .issue != "DON-159"))' "$T/log/out"
okj "order and caps: claims sorted newest first with unknown times last" '(.claims as $c | ($c[0].issue == "ACT-1") and ($c[-1].issue == "ACT-2") and (([$c[] | select(.lastProgressAt != null) | .lastProgressAt]) == ([$c[] | select(.lastProgressAt != null) | .lastProgressAt] | sort | reverse)))' "$T/log/out"
T0=$(iso_at "$NOW_EPOCH"); T19=$(iso_at $((NOW_EPOCH - 190)))
okj "order and caps: recent capped at 20, newest first, event types mapped" "(.recent | (length == 20) and (.[0].time == \"$T0\") and (.[0].type == \"merged\") and (.[1].type == \"worker_start\") and (.[19].time == \"$T19\") and all(.[]; .issue != \"LOG-24\"))" "$T/log/out"
ok "order and caps: raw result text is not emitted" "! grep -Fq 'result' '$T/log/out'"

echo "--- 10b. shipped list"
new_fx
mkdir -p "$FX/logs"
TAB=$(printf '\t')
LONG_TITLE=$(printf 'A%.0s' $(seq 1 300))
INSIDE_WINDOW=$(iso_at $((NOW_EPOCH - 259200 + 120)))
OUTSIDE_WINDOW=$(iso_at $((NOW_EPOCH - 259200 - 120)))
SHP_T1=$(ago 5); SHP_M1=$(ago 4)
SHP_T2=$(ago 6)
SHP_T3=$(ago 7)
SHP_T5=$(ago 8); SHP_M5=$(ago 8)
SHP_T6=$(ago 9); SHP_M6=$(ago 9)
SHP_T7O=$(ago 20); SHP_T7N=$(ago 10); SHP_M7=$(ago 9)
SHP_T8O=$(ago 30); SHP_M8=$(ago 25); SHP_T8N=$(ago 15)
SHP_T9O=$(ago 40); SHP_M9O=$(ago 40); SHP_T9N=$(ago 12); SHP_M9N=$(ago 12)
{
  jq -nc --arg t "$SHP_T1" --arg m "$SHP_M1" '{time:$t,event:"merged",issue:"SHP-1",pr:11,project:"Test App",title:"Ship the feature",repository:"test-app",url:"https://github.com/acme/test-app/pull/11",mergedAt:$m,additions:10,deletions:4}'
  jq -nc --arg t "$SHP_T2" '{time:$t,event:"merged",issue:"SHP-2",pr:12,project:"Test App"}'
  jq -nc --arg t "$SHP_T3" '{time:$t,event:"merged",issue:"SHP-3",pr:13,project:"Other Project"}'
  printf '[]\n'
  printf '{ broken json\n'
  jq -nc --arg t "$(ago 9)" '{time:$t,event:"merged",issue:"SHP-4"}'
  jq -nc --arg t "$(ago 9)" '{time:$t,event:"merged",issue:"SHP-54",pr:0}'
  jq -nc --arg t "not-a-time" '{time:$t,event:"merged",issue:"SHP-55",pr:5}'
  jq -nc --arg t "$SHP_T5" --arg m "$SHP_M5" --arg title "Tab${TAB}Newline Path /Users/alice/private/secret $LONG_TITLE" '{time:$t,event:"merged",issue:"SHP-5",pr:15,project:"Test App",title:$title,repository:"test-app",url:"https://github.com/acme/test-app/pull/15",mergedAt:$m,additions:0,deletions:0}'
  jq -nc --arg t "$SHP_T6" --arg m "$SHP_M6" '{time:$t,event:"merged",issue:"SHP-6",pr:16,project:"Test App",title:"Missing one count",additions:5}'
  jq -nc --arg t "$SHP_T7O" '{time:$t,event:"merged",issue:"SHP-7",pr:17,project:"Test App"}'
  jq -nc --arg t "$SHP_T7N" --arg m "$SHP_M7" '{time:$t,event:"merged",issue:"SHP-7",pr:17,project:"Test App",title:"Merged twice",repository:"test-app",url:"https://github.com/acme/test-app/pull/17",mergedAt:$m,additions:7,deletions:2}'
  jq -nc --arg t "$SHP_T8O" --arg m "$SHP_M8" '{time:$t,event:"merged",issue:"SHP-8",pr:18,project:"Test App",title:"Older full event",repository:"test-app",url:"https://github.com/acme/test-app/pull/18",mergedAt:$m,additions:3,deletions:1}'
  jq -nc --arg t "$SHP_T8N" '{time:$t,event:"merged",issue:"SHP-8",pr:18,project:"Test App"}'
  jq -nc --arg t "$SHP_T9O" --arg m "$SHP_M9O" '{time:$t,event:"merged",issue:"SHP-9",pr:19,project:"Test App",title:"Older title",repository:"test-app",url:"https://github.com/acme/test-app/pull/19",mergedAt:$m,additions:4,deletions:1}'
  jq -nc --arg t "$SHP_T9N" --arg m "$SHP_M9N" '{time:$t,event:"merged",issue:"SHP-9",pr:19,project:"Test App",title:"Newer title",additions:9,deletions:null,mergedAt:$m}'
  jq -nc --arg m "$INSIDE_WINDOW" '{time:$m,event:"merged",issue:"SHP-10",pr:20,project:"Test App",mergedAt:$m,additions:1,deletions:1}'
  jq -nc --arg m "$OUTSIDE_WINDOW" '{time:$m,event:"merged",issue:"SHP-11",pr:21,project:"Test App",mergedAt:$m,additions:1,deletions:1}'
} > "$FX/logs/factory.jsonl"
: > "$STUB_LOG"
run_sf "$FX"
ok "shipped: status exits 0 with valid JSON" "[ $RC = 0 ] && jq -e 'type == \"object\"' '$T/log/out' >/dev/null"
ok "shipped: plain --json makes no gh, glab or Linear call with merged events" "! grep -Eq '^(gh|glab) ' '$STUB_LOG' && ! grep -q '^orca linear ' '$STUB_LOG'"
okj "shipped: full event reports every field" '.shipped | any(.[]; .issue == "SHP-1" and .title == "Ship the feature" and .repository == "test-app" and .pr == 11 and .url == "https://github.com/acme/test-app/pull/11" and .mergedAt == "'"$SHP_M1"'" and .additions == 10 and .deletions == 4)' "$T/log/out"
okj "shipped: old-style event with matching project uses event time, policy repository and built URL, with null title and counts" '.shipped | any(.[]; .issue == "SHP-2" and .title == null and .repository == "test-app" and .pr == 12 and .url == "https://github.com/acme/test-app/pull/12" and .mergedAt == "'"$SHP_T2"'" and .additions == null and .deletions == null)' "$T/log/out"
okj "shipped: old-style event whose project does not match policy has null repository and URL" '.shipped | any(.[]; .issue == "SHP-3" and .title == null and .repository == null and .url == null and .mergedAt == "'"$SHP_T3"'" and .additions == null and .deletions == null)' "$T/log/out"
okj "shipped: malformed lines and events without a valid pr are skipped" '.shipped | all(.[]; .issue != "SHP-4" and .issue != "SHP-54" and .issue != "SHP-55")' "$T/log/out"
okj "shipped: a real zero count stays 0" '.shipped | any(.[]; .issue == "SHP-5" and .additions == 0 and .deletions == 0)' "$T/log/out"
okj "shipped: one missing count makes both counts null" '.shipped | any(.[]; .issue == "SHP-6" and .additions == null and .deletions == null)' "$T/log/out"
okj "shipped: title loses control characters, local paths and caps at 200 characters" '.shipped | any(.[]; .issue == "SHP-5" and (.title | length) == 200 and (.title | test("[[:cntrl:]]") | not) and (.title | contains("/Users/") | not) and (.title | startswith("Tab Newline Path")))' "$T/log/out"
okj "shipped: repeated merge of one ticket and pull request gives one row, older null plus newer full" '([.shipped[] | select(.issue == "SHP-7")] | length) == 1 and (.shipped | any(.[]; .issue == "SHP-7" and .pr == 17 and .title == "Merged twice" and .repository == "test-app" and .url == "https://github.com/acme/test-app/pull/17" and .mergedAt == "'"$SHP_M7"'" and .additions == 7 and .deletions == 2))' "$T/log/out"
okj "shipped: repeated merge in the reverse order keeps the newest non-null values" '([.shipped[] | select(.issue == "SHP-8")] | length) == 1 and (.shipped | any(.[]; .issue == "SHP-8" and .title == "Older full event" and .repository == "test-app" and .additions == 3 and .deletions == 1 and .mergedAt == "'"$SHP_M8"'"))' "$T/log/out"
okj "shipped: counts come together from one event while the newest non-null title and forge time win" '([.shipped[] | select(.issue == "SHP-9")] | length) == 1 and (.shipped | any(.[]; .issue == "SHP-9" and .title == "Newer title" and .additions == 4 and .deletions == 1 and .mergedAt == "'"$SHP_M9N"'"))' "$T/log/out"
okj "shipped: just inside 3 days is kept and just outside is dropped" '(.shipped | any(.[]; .issue == "SHP-10")) and (.shipped | all(.[]; .issue != "SHP-11"))' "$T/log/out"
okj "shipped: rows are sorted newest mergedAt first" '[.shipped[].mergedAt] == ([.shipped[].mergedAt] | sort | reverse)' "$T/log/out"

new_fx
mkdir -p "$FX/logs"
SHP_FAR=$(ago 30)
{
  jq -nc --arg t "$SHP_FAR" '{time:$t,event:"merged",issue:"SHP-999",pr:30,project:"Test App",title:"Older than the tail",repository:"test-app",url:"https://github.com/acme/test-app/pull/30",mergedAt:$t,additions:2,deletions:1}'
  for i in $(seq 1 230); do
    jq -nc --arg t "$(ago 20)" --arg k "SHP-800" '{time:$t,issue:$k,stage:"dev",result:"x"}'
  done
} > "$FX/logs/factory.jsonl"
run_sf "$FX"
okj "shipped: a merged event more than 200 lines from the end is still listed" '.shipped | any(.[]; .issue == "SHP-999" and .pr == 30 and .title == "Older than the tail")' "$T/log/out"
okj "shipped: the 200-line tail for recent is unchanged and omits the far merged event" '(.recent | all(.[]; .issue != "SHP-999"))' "$T/log/out"

new_fx
mkdir -p "$FX/logs"
{
  for i in $(seq 1 60); do
    ts=$(iso_at $((NOW_EPOCH - (i + 1) * 60)))
    jq -nc --arg t "$ts" --arg k "CAP-$(printf '%03d' "$i")" --argjson p "$((100 + i))" '{time:$t,event:"merged",issue:$k,pr:$p,project:"Test App",mergedAt:$t,additions:$p,deletions:1}'
  done
  TIE_TS=$(iso_at $((NOW_EPOCH - 10)))
  jq -nc --arg t "$TIE_TS" '{time:$t,event:"merged",issue:"TIE-2",pr:201,project:"Test App",mergedAt:$t}'
  jq -nc --arg t "$TIE_TS" '{time:$t,event:"merged",issue:"TIE-1",pr:202,project:"Test App",mergedAt:$t}'
} > "$FX/logs/factory.jsonl"
: > "$STUB_LOG"
run_sf "$FX"
okj "shipped: 60 merged events cap at the 50 newest in newest-first order" '(.shipped | length == 50) and (.shipped[0].issue == "TIE-1") and (.shipped[1].issue == "TIE-2") and (.shipped[2].issue == "CAP-001") and (.shipped[49].issue == "CAP-048")' "$T/log/out"
okj "shipped: same timestamp ties break on ticket key" '([.shipped[] | select(.issue == "TIE-1" or .issue == "TIE-2") | .issue]) == ["TIE-1","TIE-2"]' "$T/log/out"
grep '^orca ' "$STUB_LOG" | sort > "$T/log/orca-shipped"
ok "shipped: 60 merged events make no gh or glab call in plain --json" "! grep -Eq '^(gh|glab) ' '$STUB_LOG'"
new_fx
mkdir -p "$FX/logs"; : > "$FX/logs/factory.jsonl"
: > "$STUB_LOG"
run_sf "$FX"
grep '^orca ' "$STUB_LOG" | sort > "$T/log/orca-none"
ok "shipped: 60 merged events make the same orca calls as no merged events" "diff -u '$T/log/orca-none' '$T/log/orca-shipped' >/dev/null"

echo "--- 11. privacy"
new_fx
mkdir -p "$FX/state/claims/test-app/ENG-301" "$FX/state/claims/ENG-302" "$FX/logs"
SECRET_HOME="$HOME/secret/private/path"
jq -nc --arg t "$(ago 3)" --arg p "$SECRET_HOME" '{issue:"ENG-301",repo:"acme/test-app",stage:"dev",stageStartedAt:$t,prompt:("PROMPT_CONTENT_SECRET " + $p),result:"RESULT_TEXT_SECRET",agentMessage:"AGENT_MESSAGE_SECRET",token:"ghp_SECRET_TOKEN",title:"TITLE_SECRET",mergeSubject:($p + "/subject"),description:"/Users/alice/private/secret"}' > "$FX/state/claims/test-app/ENG-301/state.json"
jq -nc --arg t "$(ago 4)" --arg p "$SECRET_HOME" '{issue:"ENG-302",repo:"acme/test-app",stage:"claimed",stageStartedAt:$t,prompt:("OLD_PROMPT_SECRET " + $p),token:"ghp_OLD_SECRET"}' > "$FX/state/claims/ENG-302/state.json"
{
  printf '{"time":"%s","event":"worker_start","issue":"ENG-301","stage":"dev","model":"acme/model-a","result":"LOG_RESULT_SECRET","prompt":"LOG_PROMPT_SECRET","token":"ghp_LOG_SECRET"}\n' "$(ago 2)"
  printf '{"time":"%s","issue":"ENG-301","stage":"dev","result":"LOG_RESULT_SECRET_2"}\n' "$(ago 1)"
} > "$FX/logs/factory.jsonl"
run_sf "$FX"
ok "privacy: status exits 0" "[ $RC = 0 ]"
okj "privacy: claims keep null title and issueUrl" '.claims | all(.[]; .title == null and .issueUrl == null)' "$T/log/out"
ok "privacy: no HOME path, /Users/ or prompt/result/token text appears" "! grep -Fq '$HOME' '$T/log/out' && ! grep -Fq '/Users/' '$T/log/out' && ! grep -Fq 'SECRET' '$T/log/out' && ! grep -Fq 'prompt' '$T/log/out' && ! grep -Fq 'result' '$T/log/out'"
ok "privacy: no absolute file path from the fixture appears" "! grep -Fq '$SECRET_HOME' '$T/log/out' && ! grep -Fq '/private/secret' '$T/log/out'"

echo "--- 12. usage and failures"
out=$("$STATUS" --remote 2>"$T/log/err"); rc=$?
ok "--remote without --json exits 2" "[ $rc = 2 ]"
ok "--remote without --json prints usage on stderr" "grep -q 'usage: status.sh' '$T/log/err'"
ok "--remote without --json prints no JSON on stdout" "[ -z \"\$out\" ]"
: > "$STUB_LOG"
run_sf "$FX"
ok "plain --json makes no gh, glab or Linear call" "[ $RC = 0 ] && ! grep -Eq '^(gh|glab) ' '$STUB_LOG' && ! grep -q '^orca linear ' '$STUB_LOG'"
okj "plain --json leaves linear and forge not-requested with null readAt" '.sources | map(select(.name == "linear" or .name == "forge")) | all(.[]; .state == "not-requested" and .readAt == null and .message == "remote not requested")' "$T/log/out"
out=$("$STATUS" --json --bogus 2>"$T/log/err"); rc=$?
ok "unknown flag exits 2" "[ $rc = 2 ]"
ok "unknown flag prints a usage line and no JSON" "grep -q 'usage: status.sh' '$T/log/err' && [ -z \"\$out\" ]"
"$STATUS" --help > "$T/log/help" 2>&1; rc=$?
ok "--help exits 0 and prints usage" "[ $rc = 0 ] && grep -q 'usage: status.sh' '$T/log/help'"
MISSING="$T/missing-install"; mkdir -p "$MISSING"
run_sf "$MISSING"
ok "missing policy still exits 0" "[ $RC = 0 ]"
check_shape "missing policy" "$T/log/out"
okj "missing policy sets factory-files failed with fixed message and null claims/ownerQueue/repositories" '.sources | map(select(.name == "factory-files")) | .[0].state == "failed" and .[0].message == "factory files read failed"' "$T/log/out"
okj "missing policy sets claims, ownerQueue, repositories and all limit fields to null" '.claims == null and .ownerQueue == null and .repositories == null and .factory.enabled == null and (.limits | all(.[]; . == null))' "$T/log/out"
mkdir -p "$T/nojq"
ln -s /bin/date "$T/nojq/date"
ln -s /usr/bin/tail "$T/nojq/tail"
out=$(env FACTORY_STATUS_EXTRA_PATH='' PATH="$T/nojq" "$STATUS" --json --sf "$MINFX" 2>"$T/log/err"); rc=$?
ok "missing jq exits 1 with one line and no JSON" "[ $rc = 1 ] && [ -z \"\$out\" ] && [ \"\$(wc -l < '$T/log/err' | tr -d ' ')\" = 1 ]"
: "$out"

echo "--- 13. unreadable claims folder is a failed source, not an empty list"
new_fx
mkdir -p "$FX/state/claims/test-app/ENG-401"
jq -nc --arg t "$(ago 4)" '{issue:"ENG-401",repo:"acme/test-app",stage:"dev",stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-401/state.json"
chmod 000 "$FX/state/claims"
run_sf "$FX"
chmod 755 "$FX/state/claims"
ok "unreadable claims: exits 0 with valid JSON" "[ $RC = 0 ]"
check_shape "unreadable claims" "$T/log/out"
okj "unreadable claims: claims, ownerQueue and limits counts are null" '.claims == null and .ownerQueue == null and .limits.slotsUsed == null and .limits.held == null' "$T/log/out"
okj "unreadable claims: factory-files is failed with the fixed message" '.sources | map(select(.name == "factory-files")) | .[0].state == "failed" and .[0].message == "factory files read failed"' "$T/log/out"
okj "unreadable claims: policy fields are still reported" '.repositories[0].slug == "test-app" and .limits.slots == 3' "$T/log/out"

new_fx
mkdir -p "$FX/state/claims/test-app/ENG-402"
jq -nc --arg t "$(ago 4)" '{issue:"ENG-402",repo:"acme/test-app",stage:"dev",stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-402/state.json"
chmod 000 "$FX/state/claims/test-app/ENG-402/state.json"
run_sf "$FX"
chmod 644 "$FX/state/claims/test-app/ENG-402/state.json"
okj "unreadable claim file: claims is null and source failed" '.claims == null and (.sources | map(select(.name == "factory-files")) | .[0].state == "failed")' "$T/log/out"

new_fx
mkdir -p "$FX/state/claims/test-app/ENG-403"
jq -nc '{issue:"ENG-403",repo:"acme/test-app",stage:"awaiting-approval"}' > "$FX/state/claims/test-app/ENG-403/state.json"
chmod 000 "$FX/state/claims/test-app/ENG-403"
run_sf "$FX"
chmod 755 "$FX/state/claims/test-app/ENG-403"
okj "inaccessible namespaced claim directory: claims is null and source failed" '.claims == null and .ownerQueue == null and (.sources | map(select(.name == "factory-files")) | .[0].state == "failed")' "$T/log/out"

new_fx
mkdir -p "$FX/state/claims/ENG-404"
jq -nc '{issue:"ENG-404",repo:"acme/test-app",stage:"awaiting-approval"}' > "$FX/state/claims/ENG-404/state.json"
chmod 000 "$FX/state/claims/ENG-404"
run_sf "$FX"
chmod 755 "$FX/state/claims/ENG-404"
okj "inaccessible legacy claim directory: claims is null and source failed" '.claims == null and .ownerQueue == null and (.sources | map(select(.name == "factory-files")) | .[0].state == "failed")' "$T/log/out"

echo "--- 14. many finished claims do not hit the argument limit"
new_fx
mkdir -p "$FX/state/claims/test-app"
for i in $(seq 0 299); do
  key="BIG-$((1000 + i))"
  ts=$(iso_at $((NOW_EPOCH - (i + 1) * 60)))
  dir="$FX/state/claims/test-app/$key"
  mkdir -p "$dir"
  {
    printf '{"issue":"%s","repo":"acme/test-app","stage":"done","updatedAt":"%s","mergeSubject":"' "$key" "$ts"
    head -c 8192 /dev/zero | tr '\0' 'x'
    printf '"}\n'
  } > "$dir/state.json"
done
run_sf "$FX"
ok "many claims: exits 0" "[ $RC = 0 ]"
okj "many claims: valid output keeps newest 50 finished claims" '.claims | type == "array" and length == 50 and all(.[]; .stage == "done")' "$T/log/out"
okj "many claims: source is ok" '.sources[0].state == "ok"' "$T/log/out"
ok "many claims: claim-only mergeSubject text is not emitted" "! grep -Fq 'xxxxxxxxxxxxxxxx' '$T/log/out'"

echo "--- 15. claims from repositories no longer in policy"
new_fx
mkdir -p "$FX/state/claims/removed-app/ENG-410" "$FX/state/claims/removed-app/ENG-411" "$FX/state/claims/ENG-412"
jq -nc --arg t "$(ago 5)" '{issue:"ENG-410",repo:"acme/removed-app",stage:"awaiting-approval",awaitingSince:$t,stageStartedAt:$t}' > "$FX/state/claims/removed-app/ENG-410/state.json"
jq -nc --arg t "$(ago 6)" '{issue:"ENG-411",repo:"acme/gone",stage:"dev",stageStartedAt:$t}' > "$FX/state/claims/removed-app/ENG-411/state.json"
jq -nc --arg t "$(ago 7)" '{issue:"ENG-412",repo:"acme/gone",stage:"claimed",stageStartedAt:$t}' > "$FX/state/claims/ENG-412/state.json"
run_sf "$FX"
okj "unmapped repository claims: all three appear with repository null" '(.claims | map(select(.issue == "ENG-410" or .issue == "ENG-411" or .issue == "ENG-412")) | length == 3) and (.claims | all(.[]; .repository == null))' "$T/log/out"
okj "unmapped repository claims: awaiting-approval still enters ownerQueue" '.ownerQueue | any(.[]; .type == "approve-merge" and .issue == "ENG-410")' "$T/log/out"
okj "unmapped repository claims: factory-files stays ok" '.sources[0].state == "ok"' "$T/log/out"

echo "--- 16. ci-wait without ciWaitStartedAt has an unknown deadline"
new_fx
mkdir -p "$FX/state/claims/test-app/ENG-420"
jq -nc --arg t "$(ago 120)" '{issue:"ENG-420",repo:"acme/test-app",stage:"ci-wait",stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-420/state.json"
run_sf "$FX"
okj "ci-wait without start: working with null timeoutAt, not stuck" '.claims | any(.[]; .issue == "ENG-420" and .status == "working" and .statusReason == "active claim, no earlier rule matched" and .timeoutAt == null)' "$T/log/out"

echo "--- 17. idea stage models come from ideas.models"
new_fx '.ideas = {enabled: true, models: {design: ["acme/idea-design-model"], criteria: ["acme/idea-criteria-model"]}}'
mkdir -p "$FX/state/claims/test-app/ENG-430" "$FX/state/claims/test-app/ENG-431"
jq -nc --arg t "$(ago 5)" '{issue:"ENG-430",repo:"acme/test-app",kind:"idea",stage:"idea-design",stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-430/state.json"
jq -nc --arg t "$(ago 6)" '{issue:"ENG-431",repo:"acme/test-app",kind:"idea",stage:"idea-criteria",stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-431/state.json"
run_sf "$FX"
okj "idea-design fallback uses ideas.models.design[0]" '.claims | any(.[]; .issue == "ENG-430" and .worker.role == "architect" and .worker.model == "acme/idea-design-model")' "$T/log/out"
okj "idea-criteria fallback uses ideas.models.criteria[0]" '.claims | any(.[]; .issue == "ENG-431" and .worker.role == "spec-validator" and .worker.model == "acme/idea-criteria-model")' "$T/log/out"
okj "idea claims report a null workspace branch" '.claims | all(.[]; .kind == "idea" and .workspace.name == null and .workspace.branch == null)' "$T/log/out"

new_fx
mkdir -p "$FX/state/claims/test-app/ENG-432"
jq -nc --arg t "$(ago 5)" '{issue:"ENG-432",repo:"acme/test-app",stage:"dev",stageStartedAt:$t}' > "$FX/state/claims/test-app/ENG-432/state.json"
run_sf "$FX"
okj "implementation claims keep their factory branch" '.claims | any(.[]; .issue == "ENG-432" and .workspace.name == null and .workspace.branch == "factory/ENG-432")' "$T/log/out"

echo "--- 18. worker stages waiting on CI within the limit"
new_fx
mkdir -p "$FX/state/claims/test-app/ENG-440" "$FX/state/claims/test-app/ENG-441"
jq -nc --arg t "$(ago 10)" '{issue:"ENG-440",repo:"acme/test-app",stage:"fix",stageStartedAt:$t,ciWaitStartedAt:$t}' > "$FX/state/claims/test-app/ENG-440/state.json"
jq -nc --arg t "$(ago 50)" '{issue:"ENG-441",repo:"acme/test-app",stage:"dev",stageStartedAt:$t,ciWaitStartedAt:$t}' > "$FX/state/claims/test-app/ENG-441/state.json"
run_sf "$FX"
ok "worker stage CI fixture exits 0" "[ $RC = 0 ]"
check_shape "worker stage CI" "$T/log/out"
okj "fix waiting on CI inside the limit gives working, not null" '.claims | any(.[]; .issue == "ENG-440" and .status == "working" and .statusReason == "active claim, no earlier rule matched" and .needsOwner == false)' "$T/log/out"
okj "dev past 70 percent of CI wait gives at-risk with CI reason" '.claims | any(.[]; .issue == "ENG-441" and .status == "at-risk" and .statusReason == "past 70 percent of the CI wait limit" and .needsOwner == false)' "$T/log/out"

echo "--- 19. local Orca sweeps and status mapping"
new_fx
M1=$((NOW_EPOCH - 600)); I1=$(iso_at "$M1"); M1=$((M1 * 1000 + 987))
M2=$((NOW_EPOCH - 500)); I2=$(iso_at "$M2"); M2=$((M2 * 1000 + 654))
M3=$((NOW_EPOCH - 400)); I3=$(iso_at "$M3"); M3=$((M3 * 1000 + 321))
M4=$((NOW_EPOCH - 300)); I4=$(iso_at "$M4"); M4=$((M4 * 1000 + 222))
M5=$((NOW_EPOCH - 200)); I5=$(iso_at "$M5"); M5=$((M5 * 1000 + 111))
AUTOS=$(jq -nc --argjson m1 "$M1" --argjson m4 "$M4" --argjson m5 "$M5" '{
  ok: true,
  result: {automations: [
    {id: "auto-intake", name: "factory INTAKE sweep", enabled: true, lastRunAt: $m1, prompt: "SECRET_PROMPT_INTAKE"},
    {id: "auto-health", name: "Factory health sweep", enabled: false, lastRunAt: null},
    {id: "auto-idea", name: "Factory idea sweep", enabled: true},
    {id: "auto-approval", name: "FACTORY APPROVAL SWEEP", enabled: true, lastRunAt: $m4},
    {id: "auto-score", name: "Factory score summary", enabled: true, lastRunAt: $m5}
  ]}
}')
RUNS=$(jq -nc --argjson m2 "$M2" --argjson m3 "$M3" --argjson m4 "$M4" --argjson m5 "$M5" '{
  "auto-intake": [{status: "completed", startedAt: (($m4 / 1000) | floor | . * 1000)}],
  "auto-health": [{status: "dispatched", startedAt: $m2, scheduledFor: 123}],
  "auto-idea": [{status: "failed", scheduledFor: $m3}],
  "auto-approval": [{status: "skipped_precheck", startedAt: $m4}],
  "auto-score": [{status: "mystery", startedAt: $m5}]
}')
STUB_ORCA_AUTOMATIONS="$AUTOS" STUB_ORCA_RUNS_MAP="$RUNS" run_sf "$FX"
ok "sweeps fixture exits 0" "[ $RC = 0 ]"
ok "sweeps fixture stderr is empty" "[ ! -s '$T/log/err' ]"
check_shape "sweeps" "$T/log/out"
okj "sweeps are the five rows in contract order" '.sweeps | map(.name) == ["intake-sweep","health-sweep","idea-sweep","approval-sweep","score-summary-sweep"]' "$T/log/out"
okj "sweeps enabled flags match the automation list case insensitively" '.sweeps | map(.enabled) == [true,false,true,true,true]' "$T/log/out"
okj "sweeps lastStatus maps completed, dispatched, failed, skipped_precheck and unknown" '.sweeps | map(.lastStatus) == ["ok","running","failed","skipped",null]' "$T/log/out"
okj "sweeps lastRunAt prefers automation lastRunAt then run startedAt then scheduledFor" "(.sweeps | map(.lastRunAt) == [\"$I1\",\"$I2\",\"$I3\",\"$I4\",\"$I5\"])" "$T/log/out"
ok "sweeps raw automation prompt is not emitted" "! grep -Fq 'SECRET_PROMPT_INTAKE' '$T/log/out'"
ok "sweeps: orca source is ok with null message" "jq -e '.sources | map(select(.name == \"orca\")) | .[0].state == \"ok\" and .[0].message == null' '$T/log/out' >/dev/null"

new_fx
AUTOS2=$(jq -nc '{ok: true, result: {automations: [{id: "only-intake", name: "Factory intake sweep", enabled: true, lastRunAt: null}]}}')
RUNS2=$(jq -nc --argjson ms "$(( (NOW_EPOCH - 120) * 1000 ))" '{"only-intake": [{status: "completed", startedAt: $ms}]}')
STUB_ORCA_AUTOMATIONS="$AUTOS2" STUB_ORCA_RUNS_MAP="$RUNS2" run_sf "$FX"
ok "missing automation fixture exits 0" "[ $RC = 0 ]"
okj "a missing automation keeps null fields while sweeps stays five rows" '.sweeps | length == 5 and (map(select(.name == "intake-sweep"))[0] | .enabled == true and .lastRunAt == "'"$(iso_at $((NOW_EPOCH - 120)))"'" and .lastStatus == "ok") and ([.[] | select(.name != "intake-sweep")] | all(.[]; .enabled == null and .lastRunAt == null and .lastStatus == null))' "$T/log/out"

echo "--- 20. worker liveness, the review trap and at-risk"
new_fx
mkdir -p "$FX/state/claims/test-app"
for spec in "ENG-501:dev:5:disp-live" "ENG-502:dev:5:disp-settled" "ENG-503:dev:5:disp-missing" "ENG-505:dev:38:disp-live-at-risk" "ENG-507:dev:5:disp-stopped" "ENG-508:dev:5:disp-released" "ENG-509:dev:5:disp-abandoned"; do
  IFS=: read -r key st mins disp <<< "$spec"
  mkdir -p "$FX/state/claims/test-app/$key"
  jq -nc --arg key "$key" --arg st "$st" --arg t "$(ago "$mins")" --arg d "$disp" '{issue: $key, repo: "acme/test-app", stage: $st, stageStartedAt: $t, dispatchId: $d}' > "$FX/state/claims/test-app/$key/state.json"
done
mkdir -p "$FX/state/claims/test-app/ENG-504" "$FX/state/claims/test-app/ENG-506"
jq -nc --arg t "$(ago 3)" --arg r "$(ago 1)" '{issue: "ENG-504", repo: "acme/test-app", stage: "review", reviewRoute: "bot", botSentAt: $t, botReplyAt: $r, stageStartedAt: $t, dispatchId: "disp-bot-settled"}' > "$FX/state/claims/test-app/ENG-504/state.json"
jq -nc --arg t "$(ago 5)" '{issue: "ENG-506", repo: "acme/test-app", stage: "dev", stageStartedAt: $t}' > "$FX/state/claims/test-app/ENG-506/state.json"
WMAP=$(jq -nc '{
  "disp-live": {ok: true, result: {stage: "input_accepted", agent: "opencode", workspace: {path: "/Users/alice/secret/worker-workspace"}}},
  "disp-settled": {ok: true, result: {stage: "settled"}},
  "disp-missing": {ok: false, error: {code: "dispatch_not_found"}},
  "disp-bot-settled": {ok: true, result: {stage: "settled"}},
  "disp-live-at-risk": {ok: true, result: {stage: "running"}},
  "disp-stopped": {ok: true, result: {state: "stopped", stage: "process_stopped"}},
  "disp-released": {ok: true, result: {state: "stopped", stage: "released"}},
  "disp-abandoned": {ok: true, result: {state: "abandoned", stage: "running"}}
}')
STUB_ORCA_WORKER_MAP="$WMAP" run_sf "$FX"
ok "worker liveness fixture exits 0" "[ $RC = 0 ]"
check_shape "worker liveness" "$T/log/out"
okj "live worker gives live true, working and reason worker live" '.claims | any(.[]; .issue == "ENG-501" and .worker.live == true and .status == "working" and .statusReason == "worker live")' "$T/log/out"
okj "settled worker in a worker stage gives live false and stuck" '.claims | any(.[]; .issue == "ENG-502" and .worker.live == false and .status == "stuck" and .statusReason == "worker stage with no live worker")' "$T/log/out"
okj "dispatch_not_found gives live false and stuck in a worker stage" '.claims | any(.[]; .issue == "ENG-503" and .worker.live == false and .status == "stuck" and .statusReason == "worker stage with no live worker")' "$T/log/out"
okj "review bot route with botReplyAt and settled worker stays working, never stuck" '.claims | any(.[]; .issue == "ENG-504" and .worker.live == false and .status == "working" and .statusReason == "active claim, no earlier rule matched")' "$T/log/out"
okj "live worker past 70 percent of stage limit gives at-risk" '.claims | any(.[]; .issue == "ENG-505" and .worker.live == true and .status == "at-risk" and .statusReason == "past 70 percent of the stage time limit")' "$T/log/out"
okj "stopped worker with stage process_stopped gives live false and stuck" '.claims | any(.[]; .issue == "ENG-507" and .worker.live == false and .status == "stuck" and .statusReason == "worker stage with no live worker")' "$T/log/out"
okj "released worker stage gives live false and stuck" '.claims | any(.[]; .issue == "ENG-508" and .worker.live == false and .status == "stuck" and .statusReason == "worker stage with no live worker")' "$T/log/out"
okj "abandoned worker state gives live false and stuck" '.claims | any(.[]; .issue == "ENG-509" and .worker.live == false and .status == "stuck" and .statusReason == "worker stage with no live worker")' "$T/log/out"
okj "claim with no dispatchId keeps live null and null status" '.claims | any(.[]; .issue == "ENG-506" and .worker.live == null and .status == null and .statusReason == null)' "$T/log/out"
ok "worker-show workspace path never appears in output" "! grep -Fq '/Users/alice/secret' '$T/log/out'"

echo "--- 20b. handover window"
new_fx
HG_NOW=$(date -u +%s)
hago_s() { epoch_to_iso $((HG_NOW - $1)); }
mkdir -p "$FX/state/claims/test-app"
for spec in \
  "ENG-601:dev:disp-handover-stage" \
  "ENG-602:dev:disp-handover-completed" \
  "ENG-605:dev:disp-handover-past" \
  "ENG-606:dev:disp-handover-heartbeat" \
  "ENG-607:dev:disp-handover-updated" \
  "ENG-608:dev:disp-handover-future-60" \
  "ENG-609:dev:disp-handover-future-5" \
  "ENG-611:dev:disp-handover-unknown"; do
  IFS=: read -r key st disp <<< "$spec"
  mkdir -p "$FX/state/claims/test-app/$key"
  case "$key" in
    ENG-601|ENG-611) stage_at=$(hago_s 30);;
    ENG-605) stage_at=$(hago_s 3600);;
    *) stage_at=$(hago_s 300);;
  esac
  case "$key" in
    ENG-606) extra=$(jq -nc --arg hb "$(hago_s 20)" '{heartbeatAt: $hb}');;
    ENG-607) extra=$(jq -nc --arg up "$(hago_s 20)" '{updatedAt: $up}');;
    *) extra='{}';;
  esac
  jq -nc --arg key "$key" --arg st "$st" --arg t "$stage_at" --arg d "$disp" --argjson extra "$extra" \
    '{issue: $key, repo: "acme/test-app", stage: $st, stageStartedAt: $t, dispatchId: $d} + $extra' \
    > "$FX/state/claims/test-app/$key/state.json"
done
mkdir -p "$FX/state/claims/test-app/ENG-603" "$FX/state/claims/test-app/ENG-604" "$FX/state/claims/test-app/ENG-619"
ROUTE_OLD=$(hago_s 20)
jq -nc --arg t "$(hago_s 300)" --arg r "$(hago_s 20)" '{issue: "ENG-603", repo: "acme/test-app", stage: "review", reviewRoute: "worker-fallback", reviewRouteAt: $r, stageStartedAt: $t, dispatchId: "disp-handover-route"}' > "$FX/state/claims/test-app/ENG-603/state.json"
jq -nc --arg t "$(hago_s 300)" --arg r "$(hago_s 200)" '{issue: "ENG-604", repo: "acme/test-app", stage: "review", reviewRoute: "worker-fallback", reviewRouteAt: $r, stageStartedAt: $t, dispatchId: "disp-handover-old"}' > "$FX/state/claims/test-app/ENG-604/state.json"
jq -nc --arg t "$(hago_s 3600)" --arg r "$ROUTE_OLD" '{issue: "ENG-619", repo: "acme/test-app", stage: "review", reviewRoute: "worker-fallback", reviewRouteAt: $r, stageStartedAt: $t, dispatchId: "disp-handover-route-old"}' > "$FX/state/claims/test-app/ENG-619/state.json"
ROUTE_OLD_TIMEOUT=$(epoch_to_iso $(( $(iso_epoch "$ROUTE_OLD") + 45 * 60 )))
COMPLETED_MS=$(jq -rn --arg t "$(hago_s 20)" '$t | sub("Z$"; ".123Z")')
FUTURE_60=$(epoch_to_iso $((HG_NOW + 60)))
FUTURE_5=$(epoch_to_iso $((HG_NOW + 5)))
WMAP=$(jq -nc \
  --arg completed_ms "$COMPLETED_MS" \
  --arg old_completed "$(hago_s 250)" \
  --arg past_completed "$(hago_s 20)" \
  --arg future60 "$FUTURE_60" \
  --arg future5 "$FUTURE_5" \
  '{
    "disp-handover-stage": {ok: true, result: {stage: "settled"}},
    "disp-handover-completed": {ok: true, result: {
      dispatch: {id: "disp-handover-completed", status: "completed", completedAt: $completed_ms},
      worker: {state: "succeeded", stage: "settled"},
      projection: {stage: {detail: "settled"}}
    }},
    "disp-handover-route": {ok: true, result: {stage: "settled"}},
    "disp-handover-route-old": {ok: true, result: {stage: "settled"}},
    "disp-handover-old": {ok: true, result: {
      dispatch: {completedAt: $old_completed},
      worker: {state: "succeeded", stage: "settled"},
      projection: {stage: {detail: "settled"}}
    }},
    "disp-handover-past": {ok: true, result: {
      dispatch: {completedAt: $past_completed},
      worker: {state: "succeeded", stage: "settled"},
      projection: {stage: {detail: "settled"}}
    }},
    "disp-handover-heartbeat": {ok: true, result: {stage: "settled"}},
    "disp-handover-updated": {ok: true, result: {stage: "settled"}},
    "disp-handover-future-60": {ok: true, result: {
      dispatch: {completedAt: $future60},
      worker: {state: "succeeded", stage: "settled"},
      projection: {stage: {detail: "settled"}}
    }},
    "disp-handover-future-5": {ok: true, result: {
      dispatch: {completedAt: $future5},
      worker: {state: "succeeded", stage: "settled"},
      projection: {stage: {detail: "settled"}}
    }},
    "disp-handover-unknown": {ok: false, error: {code: "internal_error"}}
  }')
STUB_ORCA_WORKER_MAP="$WMAP" run_sf "$FX"
ok "handover window fixture exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
check_shape "handover window" "$T/log/out"
okj "recent stage change with settled worker gives working and handover reason" '.claims | any(.[]; .issue == "ENG-601" and .status == "working" and .statusReason == "handing over to the next worker" and .worker.live == false and .needsOwner == false)' "$T/log/out"
okj "old stage with worker completed 20 seconds ago (milliseconds) gives working and handover reason" '.claims | any(.[]; .issue == "ENG-602" and .status == "working" and .statusReason == "handing over to the next worker" and .worker.live == false and .needsOwner == false)' "$T/log/out"
okj "old stage with recent reviewRouteAt on worker-fallback gives working and handover reason" '.claims | any(.[]; .issue == "ENG-603" and .status == "working" and .statusReason == "handing over to the next worker" and .worker.live == false and .needsOwner == false)' "$T/log/out"
okj "old stage with recent reviewRouteAt gives working and a fresh stage deadline" '.claims | any(.[]; .issue == "ENG-619" and .status == "working" and .statusReason == "handing over to the next worker" and .lastProgressAt == "'"$ROUTE_OLD"'" and .timeoutAt == "'"$ROUTE_OLD_TIMEOUT"'")' "$T/log/out"
okj "all three change times older than 120 seconds gives stuck" '.claims | any(.[]; .issue == "ENG-604" and .status == "stuck" and .statusReason == "worker stage with no live worker")' "$T/log/out"
okj "recent handover past the stage time limit gives stuck at once" '.claims | any(.[]; .issue == "ENG-605" and .status == "stuck" and .statusReason == "worker stage with no live worker")' "$T/log/out"
okj "recent heartbeatAt alone with an old stage gives stuck" '.claims | any(.[]; .issue == "ENG-606" and .status == "stuck" and .statusReason == "worker stage with no live worker")' "$T/log/out"
okj "recent updatedAt alone with an old stage gives stuck" '.claims | any(.[]; .issue == "ENG-607" and .status == "stuck" and .statusReason == "worker stage with no live worker")' "$T/log/out"
okj "completedAt 60 seconds in the future is ignored and gives stuck" '.claims | any(.[]; .issue == "ENG-608" and .status == "stuck" and .statusReason == "worker stage with no live worker")' "$T/log/out"
okj "completedAt 5 seconds in the future counts as now and gives working with handover reason" '.claims | any(.[]; .issue == "ENG-609" and .status == "working" and .statusReason == "handing over to the next worker")' "$T/log/out"
okj "unknown worker state with a recent stage change keeps null status, not the handover reason" '.claims | any(.[]; .issue == "ENG-611" and .worker.live == null and .status == null and .statusReason == null)' "$T/log/out"

echo "--- 20c. worker response shape guards"
new_fx
mkdir -p "$FX/state/claims/test-app"
for spec in \
  "ENG-612:disp-guard-result" \
  "ENG-613:disp-guard-worker" \
  "ENG-614:disp-guard-projection" \
  "ENG-615:disp-guard-projstage"; do
  IFS=: read -r key disp <<< "$spec"
  mkdir -p "$FX/state/claims/test-app/$key"
  jq -nc --arg key "$key" --arg t "$(ago 5)" --arg d "$disp" \
    '{issue: $key, repo: "acme/test-app", stage: "dev", stageStartedAt: $t, dispatchId: $d}' \
    > "$FX/state/claims/test-app/$key/state.json"
done
WMAP_GUARDS=$(jq -nc '{
  "disp-guard-result": {ok: true, result: "not-an-object"},
  "disp-guard-worker": {ok: true, result: {worker: "not-an-object"}},
  "disp-guard-projection": {ok: true, result: {projection: "not-an-object"}},
  "disp-guard-projstage": {ok: true, result: {projection: {stage: "not-an-object"}}}
}')
STUB_ORCA_WORKER_MAP="$WMAP_GUARDS" run_sf "$FX"
ok "worker shape guards fixture exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
check_shape "worker shape guards" "$T/log/out"
okj "ok:true with a non-object result gives live true and working" '.claims | any(.[]; .issue == "ENG-612" and .worker.live == true and .status == "working" and .statusReason == "worker live")' "$T/log/out"
okj "ok:true with a non-object result.worker gives live true and working" '.claims | any(.[]; .issue == "ENG-613" and .worker.live == true and .status == "working" and .statusReason == "worker live")' "$T/log/out"
okj "ok:true with a non-object result.projection gives live true and working" '.claims | any(.[]; .issue == "ENG-614" and .worker.live == true and .status == "working" and .statusReason == "worker live")' "$T/log/out"
okj "ok:true with a non-object result.projection.stage gives live true and working" '.claims | any(.[]; .issue == "ENG-615" and .worker.live == true and .status == "working" and .statusReason == "worker live")' "$T/log/out"
okj "non-object worker shapes keep the orca source ok" '.sources | map(select(.name == "orca")) | .[0].state == "ok" and .[0].message == null' "$T/log/out"

echo "--- 21. Orca closed or missing"
new_fx
mkdir -p "$FX/state/claims/test-app/ENG-510"
jq -nc --arg t "$(ago 5)" '{issue: "ENG-510", repo: "acme/test-app", stage: "dev", stageStartedAt: $t, dispatchId: "disp-510"}' > "$FX/state/claims/test-app/ENG-510/state.json"
before_closed=$(snapshot "$FX")
STUB_ORCA_CLOSED=1 run_sf "$FX"
after_closed=$(snapshot "$FX")
ok "Orca closed: status exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
ok "Orca closed: fixture files are unchanged" "[ '$before_closed' = '$after_closed' ]"
okj "Orca closed: orca source is failed with fixed message and readAt" '.sources | map(select(.name == "orca")) | .[0] | .state == "failed" and .message == "orca not reachable" and (.readAt | type) == "string"' "$T/log/out"
okj "Orca closed: sweeps is null and claims are unaffected with null live" '(.sweeps == null) and (.claims | length == 1 and .[0].issue == "ENG-510" and .[0].worker.live == null and .[0].status == null)' "$T/log/out"
okj "Orca closed: factory-files stays ok" '.sources | map(select(.name == "factory-files")) | .[0].state == "ok"' "$T/log/out"

mkdir -p "$T/noorca"
for c in jq date tail mktemp rm sleep tr; do
  p=$(command -v "$c") || { echo "missing test command $c"; exit 2; }
  ln -sf "$p" "$T/noorca/$c"
done
env FACTORY_STATUS_EXTRA_PATH='' PATH="$T/noorca" "$STATUS" --json --sf "$FX" > "$T/log/out" 2> "$T/log/err"; RC=$?
ok "no orca on PATH: status exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "no orca on PATH: orca source is failed, sweeps null and claims unaffected" '.sources | map(select(.name == "orca")) | .[0].state == "failed" and .[0].message == "orca not reachable"' "$T/log/out"
okj "no orca on PATH: sweeps null and claims present with null live" '(.sweeps == null) and (.claims | length == 1 and .[0].issue == "ENG-510" and .[0].worker.live == null)' "$T/log/out"

echo "--- 22. time limit, parallelism and short search path"
new_fx
start_s=$(date +%s)
STUB_ORCA_SLEEP=5 FACTORY_STATUS_ORCA_TIMEOUT=1 run_sf "$FX"
end_s=$(date +%s); elapsed=$((end_s - start_s))
ok "time limit: status exits 0 with empty stderr in under 4 seconds" "[ $RC = 0 ] && [ ! -s '$T/log/err' ] && [ $elapsed -lt 4 ]"
okj "time limit: orca source failed with message and sweeps null" '.sources | map(select(.name == "orca")) | .[0].state == "failed" and .[0].message == "orca not reachable"' "$T/log/out"
okj "time limit: sweeps is null" '.sweeps == null' "$T/log/out"

new_fx
mkdir -p "$FX/state/claims/test-app"
for i in 1 2 3 4; do
  key="PAR-$i"
  mkdir -p "$FX/state/claims/test-app/$key"
  jq -nc --arg key "$key" --arg t "$(ago 5)" --arg d "disp-par-$i" '{issue: $key, repo: "acme/test-app", stage: "dev", stageStartedAt: $t, dispatchId: $d}' > "$FX/state/claims/test-app/$key/state.json"
done
PMS=$(( (NOW_EPOCH - 90) * 1000 ))
AUTOS_PAR=$(jq -nc '{ok: true, result: {automations: [
  {id: "par-intake", name: "Factory intake sweep", enabled: true, lastRunAt: null},
  {id: "par-health", name: "Factory health sweep", enabled: true, lastRunAt: null},
  {id: "par-idea", name: "Factory idea sweep", enabled: true, lastRunAt: null},
  {id: "par-approval", name: "Factory approval sweep", enabled: true, lastRunAt: null},
  {id: "par-score", name: "Factory score summary", enabled: true, lastRunAt: null}
]}}')
RUNS_PAR=$(jq -nc --argjson ms "$PMS" '{
  "par-intake": [{status: "completed", startedAt: $ms}],
  "par-health": [{status: "completed", startedAt: $ms}],
  "par-idea": [{status: "completed", startedAt: $ms}],
  "par-approval": [{status: "completed", startedAt: $ms}],
  "par-score": [{status: "completed", startedAt: $ms}]
}')
start_s=$(date +%s)
STUB_ORCA_SLEEP=2 FACTORY_STATUS_ORCA_TIMEOUT=10 STUB_ORCA_AUTOMATIONS="$AUTOS_PAR" STUB_ORCA_RUNS_MAP="$RUNS_PAR" run_sf "$FX"
end_s=$(date +%s); elapsed=$((end_s - start_s))
ok "parallel lookups: status exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
ok "parallel lookups finish well under the serial sum" "[ $elapsed -lt 10 ]"
okj "parallel lookups: orca ok, four live workers and five ok sweeps" '(.sources | map(select(.name == "orca")) | .[0].state == "ok") and (([.claims[] | select(.worker.live == true)] | length) == 4)' "$T/log/out"
okj "parallel lookups: all five sweeps report ok" '.sweeps | length == 5 and all(.[]; .enabled == true and .lastStatus == "ok")' "$T/log/out"

new_fx
mkdir -p "$FX/state/claims/test-app/ENG-520"
jq -nc --arg t "$(ago 5)" '{issue: "ENG-520", repo: "acme/test-app", stage: "dev", stageStartedAt: $t, dispatchId: "disp-short"}' > "$FX/state/claims/test-app/ENG-520/state.json"
AUTOS_SHORT=$(jq -nc '{ok: true, result: {automations: [{id: "short-intake", name: "Factory intake sweep", enabled: true, lastRunAt: null}]}}')
RUNS_SHORT=$(jq -nc --argjson ms "$PMS" '{"short-intake": [{status: "completed", startedAt: $ms}]}')
env -i HOME="$HOME" PATH=/usr/bin:/bin STUB_LOG="$STUB_LOG" STUB_ORCA_AUTOMATIONS="$AUTOS_SHORT" STUB_ORCA_RUNS_MAP="$RUNS_SHORT" FACTORY_STATUS_EXTRA_PATH="$T/stub:/opt/homebrew/bin:/usr/local/bin" "$STATUS" --json --sf "$FX" > "$T/log/out" 2> "$T/log/err"; RC=$?
ok "short search path: status exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "short search path: orca source ok, sweeps filled and worker live" '(.sources | map(select(.name == "orca")) | .[0].state == "ok") and (.sweeps | length == 5) and (.sweeps | map(select(.name == "intake-sweep"))[0] | .enabled == true and .lastStatus == "ok") and (.claims | any(.[]; .issue == "ENG-520" and .worker.live == true and .status == "working" and .statusReason == "worker live"))' "$T/log/out"

mkdir -p "$T/pathlog"
REAL_JQ=$(command -v jq)
cat > "$T/pathlog/jq" <<EOF
#!/bin/bash
printf '%s\n' "\$PATH" > "$T/log/path"
exec "$REAL_JQ" "\$@"
EOF
chmod +x "$T/pathlog/jq"
env -i HOME="$HOME" PATH="$T/pathlog:/usr/bin:/bin" STUB_LOG="$STUB_LOG" "$STATUS" --json --sf "$FX" > "$T/log/out" 2> "$T/log/err"; RC=$?
ok "default search path: status exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
ok "default search path: PATH gains the default Orca folders" "grep -Fq ':/opt/homebrew/bin:/usr/local/bin:/Applications/Orca.app/Contents/Resources/bin' '$T/log/path'"

echo "--- 23. workspace names from directory lookup"
new_fx
mkdir -p "$HOME/orca/workspaces/test-app/eng-450-something" "$HOME/orca/workspaces/other-repo/eng-450-wrong" "$HOME/orca/workspaces/other-repo/eng-453-wrong" "$HOME/orca/workspaces/test-app/eng-452-idea"
mkdir -p "$FX/state/claims/test-app/ENG-450" "$FX/state/claims/test-app/ENG-451" "$FX/state/claims/test-app/ENG-452" "$FX/state/claims/test-app/ENG-453"
jq -nc --arg t "$(ago 5)" '{issue: "ENG-450", repo: "acme/test-app", stage: "dev", stageStartedAt: $t}' > "$FX/state/claims/test-app/ENG-450/state.json"
jq -nc --arg t "$(ago 5)" '{issue: "ENG-451", repo: "acme/test-app", stage: "dev", stageStartedAt: $t}' > "$FX/state/claims/test-app/ENG-451/state.json"
jq -nc --arg t "$(ago 5)" '{issue: "ENG-452", repo: "acme/test-app", kind: "idea", stage: "idea-design", stageStartedAt: $t}' > "$FX/state/claims/test-app/ENG-452/state.json"
jq -nc --arg t "$(ago 5)" '{issue: "ENG-453", repo: "acme/test-app", stage: "dev", stageStartedAt: $t}' > "$FX/state/claims/test-app/ENG-453/state.json"
run_sf "$FX"
ok "workspace fixture exits 0" "[ $RC = 0 ]"
check_shape "workspace" "$T/log/out"
okj "workspace.name selects the matching repository candidate basename" '.claims | any(.[]; .issue == "ENG-450" and .workspace.name == "eng-450-something" and .workspace.branch == "factory/ENG-450")' "$T/log/out"
okj "claim with no workspace directory keeps null name and keeps its branch" '.claims | any(.[]; .issue == "ENG-451" and .workspace.name == null and .workspace.branch == "factory/ENG-451")' "$T/log/out"
okj "idea claim workspace name and branch stay null" '.claims | any(.[]; .issue == "ENG-452" and .workspace.name == null and .workspace.branch == null)' "$T/log/out"
okj "workspace directory under another repository name does not match" '.claims | any(.[]; .issue == "ENG-453" and .workspace.name == null)' "$T/log/out"
ok "workspace output carries no absolute workspace path" "! grep -Fq '$HOME/orca/workspaces' '$T/log/out' && ! grep -Fq '/Users/' '$T/log/out'"

echo "--- 24. size and privacy of projected Orca payloads"
new_fx
mkdir -p "$FX/state/claims/test-app/ENG-601"
jq -nc --arg t "$(ago 5)" '{issue: "ENG-601", repo: "acme/test-app", stage: "dev", stageStartedAt: $t, dispatchId: "disp-secret"}' > "$FX/state/claims/test-app/ENG-601/state.json"
BIG_MS=$(( (NOW_EPOCH - 60) * 1000 ))
AUTOS_BIG=$(jq -nc --argjson ms "$BIG_MS" '{
  ok: true,
  result: {automations: [
    {id: "big-intake", name: "Factory intake sweep", enabled: true, lastRunAt: $ms, prompt: ("PROMPT_SECRET_TEXT " * 1000), outputSnapshot: "OUTPUT_SNAPSHOT_SECRET"},
    {id: "big-health", name: "Factory health sweep", enabled: true, lastRunAt: $ms, prompt: ("PROMPT_SECRET_TEXT " * 1000), outputSnapshot: "OUTPUT_SNAPSHOT_SECRET"},
    {id: "big-idea", name: "Factory idea sweep", enabled: true, lastRunAt: $ms, prompt: ("PROMPT_SECRET_TEXT " * 1000), outputSnapshot: "OUTPUT_SNAPSHOT_SECRET"},
    {id: "big-approval", name: "Factory approval sweep", enabled: true, lastRunAt: $ms, prompt: ("PROMPT_SECRET_TEXT " * 1000), outputSnapshot: "OUTPUT_SNAPSHOT_SECRET"},
    {id: "big-score", name: "Factory score summary", enabled: true, lastRunAt: $ms, prompt: ("PROMPT_SECRET_TEXT " * 1000), outputSnapshot: "OUTPUT_SNAPSHOT_SECRET"}
  ]}
}')
WMAP_BIG=$(jq -nc '{ "disp-secret": {ok: true, result: {
  stage: "running",
  prompt: "WORKER_PAYLOAD_SECRET",
  outputSnapshot: "OUTPUT_SNAPSHOT_SECRET",
  workspace: {path: "/Users/alice/private/secret-workspace", name: "secret-workspace"}
}}}')
STUB_ORCA_AUTOMATIONS="$AUTOS_BIG" STUB_ORCA_WORKER_MAP="$WMAP_BIG" run_sf "$FX"
bytes=$(wc -c < "$T/log/out" | tr -d ' ')
ok "size fixture exits 0 with valid JSON" "[ $RC = 0 ]"
check_shape "size privacy" "$T/log/out"
ok "size fixture output stays under 256 KB" "[ $bytes -lt 262144 ]"
ok "size fixture output carries no Orca payload or absolute path" "! grep -Fq 'PROMPT_SECRET_TEXT' '$T/log/out' && ! grep -Fq 'OUTPUT_SNAPSHOT_SECRET' '$T/log/out' && ! grep -Fq 'WORKER_PAYLOAD_SECRET' '$T/log/out' && ! grep -Fq '/Users/' '$T/log/out' && ! grep -Fq 'secret-workspace' '$T/log/out'"

echo "--- 25. read only factory files and scratch cleanup"
new_fx
mkdir -p "$FX/state/claims/test-app/ENG-610" "$HOME/orca/workspaces/test-app/eng-610-ro"
jq -nc --arg t "$(ago 5)" '{issue: "ENG-610", repo: "acme/test-app", stage: "dev", stageStartedAt: $t, dispatchId: "disp-610"}' > "$FX/state/claims/test-app/ENG-610/state.json"
AUTOS_RO=$(jq -nc '{ok: true, result: {automations: [{id: "ro-auto", name: "Factory intake sweep", enabled: true, lastRunAt: null}]}}')
RUNS_RO=$(jq -nc --argjson ms "$PMS" '{"ro-auto": [{status: "completed", startedAt: $ms}]}')
WMAP_RO=$(jq -nc '{"disp-610": {ok: true, result: {stage: "running"}}}')
: > "$STUB_LOG"
before_home=$(snapshot "$HOME")
before_ro=$(snapshot "$FX")
STUB_ORCA_AUTOMATIONS="$AUTOS_RO" STUB_ORCA_RUNS_MAP="$RUNS_RO" STUB_ORCA_WORKER_MAP="$WMAP_RO" run_sf "$FX"
after_home=$(snapshot "$HOME")
after_ro=$(snapshot "$FX")
ok "read only Orca run exits 0" "[ $RC = 0 ]"
ok "read only Orca run calls all read-only subcommands" "grep -q '^orca automations list --json$' '$STUB_LOG' && grep -q '^orca orchestration worker-show --dispatch disp-610 --json --full$' '$STUB_LOG' && grep -q '^orca automations runs --id ro-auto --limit 1 --json$' '$STUB_LOG' && grep -q '^orca bot item list --bot Factory Lead --status needs-you --limit 50 --json$' '$STUB_LOG'"
ok "HOME snapshot is byte-identical across an Orca-reading status run" "[ '$before_home' = '$after_home' ]"
ok "fixture snapshot is byte-identical across an Orca-reading status run" "[ '$before_ro' = '$after_ro' ]"
SCRATCH="$T/scratchdir"
rm -rf "$SCRATCH"; mkdir -p "$SCRATCH"
TMPDIR="$SCRATCH" STUB_ORCA_AUTOMATIONS="$AUTOS_RO" STUB_ORCA_RUNS_MAP="$RUNS_RO" STUB_ORCA_WORKER_MAP="$WMAP_RO" run_sf "$FX"
ok "dedicated TMPDIR is empty after status exits" "[ $RC = 0 ] && [ -z \"\$(find '$SCRATCH' -mindepth 1 -print -quit)\" ]"

echo "--- 26. worker lookup cap"
new_fx
mkdir -p "$FX/state/claims/test-app"
for i in $(seq 100 159); do
  key="CAP-$i"
  mkdir -p "$FX/state/claims/test-app/$key"
  jq -nc --arg key "$key" --arg t "$(ago 5)" --arg d "disp-cap-$i" '{issue: $key, repo: "acme/test-app", stage: "dev", stageStartedAt: $t, dispatchId: $d}' > "$FX/state/claims/test-app/$key/state.json"
done
: > "$STUB_LOG"
run_sf "$FX"
ok "lookup cap fixture exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
ok "lookup cap issues at most 40 worker-show calls" "[ \"\$(grep -c '^orca orchestration worker-show --dispatch .* --json --full$' '$STUB_LOG')\" = 40 ]"
okj "lookup cap: 40 claims live true and 20 keep live null with all 60 present" '(.claims | length) == 60 and ([.claims[] | select(.worker.live == true)] | length) == 40 and ([.claims[] | select(.worker.live == null)] | length) == 20' "$T/log/out"
okj "lookup cap: orca source stays ok" '.sources | map(select(.name == "orca")) | .[0].state == "ok"' "$T/log/out"

echo "--- 27. mergeLine from the merge queue and lock holder"
mkdir -p "$T/psstub"
cat > "$T/psstub/ps" <<'STUB'
#!/bin/bash
pid=""; prev=""
for a in "$@"; do
  if [ "$prev" = "-p" ]; then pid="$a"; fi
  prev="$a"
done
if [ -n "${STUB_PS_ONCE_OWNER:-}" ] && [ -n "${STUB_PS_OWNER_FILE:-}" ] && [ ! -e "${STUB_PS_ONCE_MARK:-/nonexistent}" ]; then
  : > "$STUB_PS_ONCE_MARK"
  jq -nc --arg o "$STUB_PS_ONCE_OWNER" '{owner:$o,since:"2026-12-21T13:00:00Z"}' > "$STUB_PS_OWNER_FILE"
fi
if [ -n "${STUB_PS_FILE:-}" ] && [ -f "$STUB_PS_FILE" ]; then
  jq -r --arg p "$pid" '.[$p] // empty' "$STUB_PS_FILE" 2>/dev/null
fi
exit 0
STUB
chmod +x "$T/psstub/ps"

/bin/sleep 300 >/dev/null 2>&1 & ml_p1=$!
/bin/sleep 300 >/dev/null 2>&1 & ml_p2=$!
/bin/sleep 300 >/dev/null 2>&1 & ml_p3=$!
/bin/sleep 300 >/dev/null 2>&1 & ml_p4=$!
ML_PIDS="$ml_p1 $ml_p2 $ml_p3 $ml_p4"
cleanup_status_suite() {
  local p
  for p in $ML_PIDS; do kill "$p" 2>/dev/null || true; done
  for p in $ML_PIDS; do wait "$p" 2>/dev/null || true; done
  rm -rf "$T"
}
trap cleanup_status_suite EXIT

ml_entry() { # DIR ID KEY PR PID STATUS READY [TEST] [MERGE] [SEQAT] [UPDATED]
  local dir=$1 id=$2 key=$3 pr=$4 pid=$5 status=$6 ready=$7 test=${8:-pass} merge=${9:-clean} seqat=${10:-0} updated=${11:-}
  [ -n "$updated" ] || updated=$(date -u +%FT%TZ)
  mkdir -p "$dir/state/merge-queue"
  jq -nc --arg id "$id" --arg key "$key" --argjson pr "$pr" --argjson pid "$pid" \
    --arg status "$status" --arg ready "$ready" --arg test "$test" --arg merge "$merge" \
    --argjson seqat "$seqat" --arg updated "$updated" '
    {id:$id,status:$status,key:$key,pr:$pr,pid:$pid,readySince:$ready,
     testState:$test,mergeState:$merge,seqAtWait:$seqat,updatedAt:$updated}' > "$dir/state/merge-queue/$id.json"
}
ml_claim() { # DIR SLUG KEY JSON
  mkdir -p "$1/state/claims/$2/$3"
  printf '%s\n' "$4" > "$1/state/claims/$2/$3/state.json"
}
ml_lock() { # DIR OWNER [SINCE]
  local since=${3:-$(date -u +%FT%TZ)}
  mkdir -p "$1/state/locks/merge-queue"
  jq -nc --arg o "$2" --arg s "$since" '{owner:$o,since:$s}' > "$1/state/locks/merge-queue/owner.json"
}
ml_lock_repo() { # DIR SLUG OWNER [SINCE]
  local since=${4:-$(date -u +%FT%TZ)}
  mkdir -p "$1/state/locks/merge-queue-$2"
  jq -nc --arg o "$3" --arg s "$since" '{owner:$o,since:$s}' > "$1/state/locks/merge-queue-$2/owner.json"
}
ml_turn() { # DIR SEQ ID PR READY
  mkdir -p "$1/state/merge-queue"
  jq -nc --argjson seq "$2" --arg id "$3" --argjson pr "$4" --arg ready "$5" --arg repo "${REPO_GH:-}" \
    '{seq:$seq,id:$id,pr:$pr,readySince:$ready,repo:$repo}' >> "$1/state/merge-queue/turns"
}
ml_ps() { # PID COMMAND [PID COMMAND...]
  local json='{}' p c
  while [ $# -ge 2 ]; do
    p=$1; c=$2; shift 2
    json=$(printf '%s' "$json" | jq -c --arg p "$p" --arg c "$c" '.[$p] = $c')
  done
  printf '%s\n' "$json" > "$T/psmap.json"
}
ml_dead_pid() {
  /bin/sleep 0 >/dev/null 2>&1 &
  local p=$!
  wait "$p" 2>/dev/null || true
  printf '%s\n' "$p"
}
run_ml() {
  local dir=$1; shift
  PATH="$T/psstub:$PATH" STUB_PS_FILE="$T/psmap.json" "$STATUS" --json --sf "$dir" "$@" > "$T/log/out" 2> "$T/log/err"
  RC=$?
}

new_fx
ml_claim "$FX" test-app ENG-701 "$(jq -nc --arg a "2026-12-21T13:50:00Z" --arg r "2026-12-21T13:40:00Z" '{issue:"ENG-701",repo:"acme/test-app",stage:"merging",prNumber:141,awaitingSince:$a,reviewPostedAt:$r}')"
mkdir -p "$FX/state/merge-queue"
ml_turn "$FX" 1 "test-app-141" 141 "2026-12-21T13:00:00Z"
ml_turn "$FX" 2 "test-app-141" 141 "2026-12-21T13:48:59Z"
ml_turn "$FX" 3 "billing-999" 999 "2026-12-21T14:00:00Z"
ml_ps "$ml_p1" "/bin/bash /factory/bin/merge.sh ENG-701 141 SECRET_PR_TITLE"
ml_lock "$FX" "merge-ENG-701-pr141-$ml_p1"
run_ml "$FX"
ok "merge line fixture exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "holder without an entry is place 1 merging with claim repository and newest turns waitingSince" '.mergeLine == [{"place":1,"status":"merging","issue":"ENG-701","repository":"test-app","pr":141,"waitingSince":"2026-12-21T13:48:59Z"}]' "$T/log/out"
check_shape "merge line holder" "$T/log/out"
okj "merge line rows carry only the six documented fields" '.mergeLine | all(.[]; keys == ["issue","place","pr","repository","status","waitingSince"])' "$T/log/out"
ok "merge line output carries no command line, queue title or pid value" "! grep -Fq 'SECRET_PR_TITLE' '$T/log/out' && ! grep -Fq 'merge.sh' '$T/log/out' && ! grep -Fq '$ml_p1' '$T/log/out'"

new_fx
ml_claim "$FX" test-app ENG-750 "$(jq -nc '{issue:"ENG-750",repo:"acme/test-app",stage:"merging",prNumber:150}')"
ml_entry "$FX" test-app-151 ENG-751 151 "$ml_p2" waiting "2026-12-21T13:51:00Z"
ml_ps "$ml_p1" "/bin/bash /factory/bin/merge.sh ENG-750 150 SECRET_PR_TITLE" "$ml_p2" "/bin/bash /factory/bin/merge.sh ENG-751 151 Title"
ml_lock "$FX" "merge-ENG-750-pr150-$ml_p1"
run_ml "$FX"
okj "legacy shared lock holder without an entry joins its claim repository line before its waiters" '.mergeLine == [{"place":1,"status":"merging","issue":"ENG-750","repository":"test-app","pr":150,"waitingSince":null},{"place":2,"status":"waiting","issue":"ENG-751","repository":"test-app","pr":151,"waitingSince":"2026-12-21T13:51:00Z"}]' "$T/log/out"

new_fx
mkdir -p "$FX/state/merge-queue"
ml_turn "$FX" 1 "test-app-142" 142 "2026-12-21T13:49:00Z"
ml_ps "$ml_p1" "/bin/bash /factory/bin/merge.sh ENG-702 142 Title"
ml_lock "$FX" "merge-ENG-702-pr142-$ml_p1"
run_ml "$FX"
okj "holder without an entry and no matching claim has a null repository" '.mergeLine | length == 1 and .[0].issue == "ENG-702" and .[0].repository == null and .[0].pr == 142 and .[0].waitingSince == "2026-12-21T13:49:00Z"' "$T/log/out"

new_fx
jq '.repositories["Billing App"] = {github:"acme/billing",slug:"billing",mergeMode:"onApproval",allowBotMerge:true}' "$FX/intake-policy.json" > "$T/pol" && mv "$T/pol" "$FX/intake-policy.json"
ml_claim "$FX" test-app ENG-720 "$(jq -nc '{issue:"ENG-720",repo:"acme/test-app",stage:"merging",prNumber:160,awaitingSince:"2026-12-21T13:40:00Z"}')"
ml_claim "$FX" billing ENG-720 "$(jq -nc '{issue:"ENG-720",repo:"acme/billing",stage:"merging",prNumber:160,awaitingSince:"2026-12-21T13:41:00Z"}')"
ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-720 160 Title"
ml_lock "$FX" "merge-ENG-720-pr160-$ml_p1"
run_ml "$FX"
okj "lock holder with two matching claims has a null repository and no claim time" '.mergeLine | length == 1 and .[0].issue == "ENG-720" and .[0].repository == null and .[0].waitingSince == null' "$T/log/out"

new_fx
ml_claim "$FX" test-app ENG-703 "$(jq -nc --arg a "2026-12-21T13:50:00Z" --arg r "2026-12-21T13:40:00Z" --arg t "2026-12-21T13:30:00Z" '{issue:"ENG-703",repo:"acme/test-app",stage:"merging",prNumber:143,awaitingSince:$a,reviewPostedAt:$r,stageStartedAt:$t}')"
ml_ps "$ml_p1" "/bin/bash /factory/bin/merge.sh ENG-703 143 Title"
ml_lock "$FX" "merge-ENG-703-pr143-$ml_p1"
run_ml "$FX"
okj "holder without an entry and no turns uses the claim awaitingSince" '.mergeLine == [{"place":1,"status":"merging","issue":"ENG-703","repository":"test-app","pr":143,"waitingSince":"2026-12-21T13:50:00Z"}]' "$T/log/out"

new_fx
ml_claim "$FX" test-app ENG-704 "$(jq -nc --arg r "2026-12-21T13:40:00Z" --arg t "2026-12-21T13:30:00Z" '{issue:"ENG-704",repo:"acme/test-app",stage:"merging",prNumber:144,reviewPostedAt:$r,stageStartedAt:$t}')"
ml_ps "$ml_p1" "/bin/bash /factory/bin/merge.sh ENG-704 144 Title"
ml_lock "$FX" "merge-ENG-704-pr144-$ml_p1"
run_ml "$FX"
okj "holder without an entry falls back to reviewPostedAt when awaitingSince is absent" '.mergeLine == [{"place":1,"status":"merging","issue":"ENG-704","repository":"test-app","pr":144,"waitingSince":"2026-12-21T13:40:00Z"}]' "$T/log/out"

new_fx
ml_claim "$FX" test-app ENG-705 "$(jq -nc --arg t "2026-12-21T13:30:00Z" '{issue:"ENG-705",repo:"acme/test-app",stage:"merging",prNumber:145,stageStartedAt:$t}')"
ml_ps "$ml_p1" "/bin/bash /factory/bin/merge.sh ENG-705 145 Title"
ml_lock "$FX" "merge-ENG-705-pr145-$ml_p1"
run_ml "$FX"
okj "holder waitingSince never uses the claim stageStartedAt" '.mergeLine == [{"place":1,"status":"merging","issue":"ENG-705","repository":"test-app","pr":145,"waitingSince":null}]' "$T/log/out"

new_fx
ml_entry "$FX" test-app-146 ENG-706 146 "$ml_p1" waiting "2026-12-21T13:46:00Z"
ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-706 146 Title"
ml_lock "$FX" "merge-ENG-706-pr146-$ml_p1"
run_ml "$FX"
okj "holder entry that still says waiting appears once as merging at place 1" '.mergeLine == [{"place":1,"status":"merging","issue":"ENG-706","repository":"test-app","pr":146,"waitingSince":"2026-12-21T13:46:00Z"}]' "$T/log/out"

new_fx
dead_holder=$(ml_dead_pid)
ml_entry "$FX" test-app-147 ENG-707 147 "$ml_p1" waiting "2026-12-21T13:47:00Z"
ml_entry "$FX" test-app-148 ENG-708 148 "$dead_holder" merging "2026-12-21T13:40:00Z"
ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-707 147 Title" "$dead_holder" "unrelated command"
ml_lock "$FX" "merge-ENG-708-pr148-$dead_holder"
run_ml "$FX"
okj "dead lock holder is left out and the live waiter starts at place 1 as waiting" '.mergeLine == [{"place":1,"status":"waiting","issue":"ENG-707","repository":"test-app","pr":147,"waitingSince":"2026-12-21T13:47:00Z"}]' "$T/log/out"

new_fx
dead_waiter=$(ml_dead_pid)
ml_entry "$FX" test-app-151 ENG-751 151 "$ml_p1" waiting "2026-12-21T13:00:03Z"
ml_entry "$FX" test-app-152 ENG-752 152 "$dead_waiter" waiting "2026-12-21T13:00:01Z"
ml_entry "$FX" test-app-153 ENG-753 153 "$ml_p2" waiting "2026-12-21T13:00:02Z"
ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-751 151 Title" "$ml_p2" "bash /factory/bin/merge.sh ENG-753 153 Title" "$dead_waiter" "unrelated command"
run_ml "$FX"
okj "dead waiter is left out and the live waiters close up with places 1 and 2" '.mergeLine == [{"place":1,"status":"waiting","issue":"ENG-753","repository":"test-app","pr":153,"waitingSince":"2026-12-21T13:00:02Z"},{"place":2,"status":"waiting","issue":"ENG-751","repository":"test-app","pr":151,"waitingSince":"2026-12-21T13:00:03Z"}]' "$T/log/out"

new_fx
ml_entry "$FX" test-app-154 ENG-754 154 "$ml_p1" waiting "2026-12-21T13:54:00Z"
ml_ps "$ml_p1" "/bin/sleep 30"
run_ml "$FX"
okj "reused process number with another command line is left out" '.mergeLine == []' "$T/log/out"

new_fx
ml_entry "$FX" test-app-155 ENG-755 155 "$ml_p1" waiting "2026-12-21T13:55:00Z" pass clean 0 "2020-01-01T00:00:00Z"
ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-755 155 Title"
run_ml "$FX"
okj "live waiter with an old updatedAt is still shown" '.mergeLine == [{"place":1,"status":"waiting","issue":"ENG-755","repository":"test-app","pr":155,"waitingSince":"2026-12-21T13:55:00Z"}]' "$T/log/out"

new_fx
ml_entry "$FX" test-app-161 ENG-761 161 "$ml_p1" waiting "2026-01-01T00:00:05Z" fail clean 0
ml_entry "$FX" test-app-162 ENG-762 162 "$ml_p2" waiting "2026-01-01T00:00:00Z" fail clean 0
ml_entry "$FX" test-app-163 ENG-763 163 "$ml_p3" waiting "2026-01-01T00:00:01Z" pass clean 10
ml_entry "$FX" test-app-164 ENG-764 164 "$ml_p4" waiting "2025-12-31T23:59:59Z" unknown unknown 10
for i in 1 2 3; do ml_turn "$FX" "$i" "test-app-$((170 + i))" "$((170 + i))" "2026-01-01T00:00:0$((5 + i))Z"; done
ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-761 161 Title" "$ml_p2" "bash /factory/bin/merge.sh ENG-762 162 Title" "$ml_p3" "bash /factory/bin/merge.sh ENG-763 163 Title" "$ml_p4" "bash /factory/bin/merge.sh ENG-764 164 Title"
run_ml "$FX"
expected_ids=$(SF="$FX" POL="$FX/intake-policy.json" FACTORY_READONLY=1 bash -c '. "$1/bin/merge-queue.sh"; shift; mq_order "$@"' _ "$D" test-app-161 test-app-162 test-app-163 test-app-164 | tr '\n' ' ')
expected_issues=""
for id in $expected_ids; do expected_issues="$expected_issues $(jq -r .key "$FX/state/merge-queue/$id.json")"; done
actual_issues=""
for issue in $(jq -r '.mergeLine[].issue' "$T/log/out"); do actual_issues="$actual_issues $issue"; done
ok "forced merge line order matches mq_order" "[ \"$actual_issues\" = \"$expected_issues\" ] && [ \"$actual_issues\" = ' ENG-762 ENG-761 ENG-763 ENG-764' ]"
okj "forced merge line places are 1 to 4 with waiting status" '.mergeLine | map(.place) == [1,2,3,4] and all(.[]; .status == "waiting")' "$T/log/out"

new_fx '.merge.queue.maxPassOvers=1'
ml_entry "$FX" test-app-165 ENG-765 165 "$ml_p1" waiting "2026-01-01T00:00:05Z" pass clean 0
ml_entry "$FX" test-app-166 ENG-766 166 "$ml_p2" waiting "2026-01-01T00:00:00Z" fail clean 0
ml_turn "$FX" 1 "test-app-177" 177 "2026-01-01T00:00:06Z"
ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-765 165 Title" "$ml_p2" "bash /factory/bin/merge.sh ENG-766 166 Title"
run_ml "$FX"
okj "merge.queue.maxPassOvers from the policy is honoured" '.mergeLine | map(.issue) == ["ENG-766","ENG-765"]' "$T/log/out"

new_fx
ml_entry "$FX" test-app-167 ENG-767 167 "$ml_p1" waiting "2026-01-01T00:00:05Z" fail clean 0
ml_entry "$FX" test-app-168 ENG-768 168 "$ml_p2" waiting "2026-01-01T00:00:00Z" pass clean 3
for i in 1 2 3; do ml_turn "$FX" "$i" "test-app-$((180 + i))" "$((180 + i))" "2026-01-01T00:00:0$((5 + i))Z"; done
ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-767 167 Title" "$ml_p2" "bash /factory/bin/merge.sh ENG-768 168 Title"
run_ml "$FX"
okj "default pass-over limit of 3 forces an entry passed over three times" '.mergeLine | map(.issue) == ["ENG-767","ENG-768"]' "$T/log/out"

new_fx
ml_entry "$FX" test-app-169 ENG-769 169 "$ml_p1" waiting "2026-01-01T00:00:05Z" fail clean 0
ml_entry "$FX" test-app-170 ENG-770 170 "$ml_p2" waiting "2026-01-01T00:00:00Z" pass clean 2
for i in 1 2; do ml_turn "$FX" "$i" "test-app-$((190 + i))" "$((190 + i))" "2026-01-01T00:00:0$((5 + i))Z"; done
ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-769 169 Title" "$ml_p2" "bash /factory/bin/merge.sh ENG-770 170 Title"
run_ml "$FX"
okj "with two pass-overs the readier group 1 entry still goes first" '.mergeLine | map(.issue) == ["ENG-770","ENG-769"]' "$T/log/out"

new_fx
ml_entry "$FX" test-app-171 ENG-771 171 "$ml_p1" merging "2026-12-21T14:00:00Z"
ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-771 171 Title"
run_ml "$FX"
okj "entry with status merging without the lock is left out" '.mergeLine == []' "$T/log/out"

new_fx
mkdir -p "$FX/state/merge-queue"
printf 'not json\n' > "$FX/state/merge-queue/test-app-201.json"
run_ml "$FX"
ok "malformed merge entry fixture exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "malformed entry gives mergeLine null" '.mergeLine == null' "$T/log/out"
okj "mergeLine null keeps schemaVersion 1, features merge-line and factory-files ok" '.schemaVersion == 1 and (.features | index("merge-line") != null) and (.sources | map(select(.name == "factory-files")) | .[0].state == "ok")' "$T/log/out"

for bad_case in missing_key bad_status bad_id bad_pid bad_pr not_object; do
  new_fx
  ml_entry "$FX" test-app-202 ENG-802 202 "$ml_p1" waiting "2026-12-21T13:00:00Z"
  f="$FX/state/merge-queue/test-app-202.json"
  case "$bad_case" in
    missing_key) jq 'del(.key)' "$f" > "$T/e" && mv "$T/e" "$f";;
    bad_status) jq '.status="paused"' "$f" > "$T/e" && mv "$T/e" "$f";;
    bad_id) jq '.id="other-202"' "$f" > "$T/e" && mv "$T/e" "$f";;
    bad_pid) jq '.pid=0' "$f" > "$T/e" && mv "$T/e" "$f";;
    bad_pr) jq '.pr="202"' "$f" > "$T/e" && mv "$T/e" "$f";;
    not_object) printf '[]\n' > "$f";;
  esac
  run_ml "$FX"
  okj "malformed merge entry ($bad_case) gives mergeLine null" '.mergeLine == null' "$T/log/out"
done

new_fx
ml_entry "$FX" test-app-203 ENG-803 203 "$ml_p1" waiting "2026-12-21T10:00:00Z"
ml_entry "$FX" test-app-204 ENG-804 204 "$ml_p2" waiting "not-a-time"
ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-803 203 Title" "$ml_p2" "bash /factory/bin/merge.sh ENG-804 204 Title"
run_ml "$FX"
okj "bad readySince keeps the entry with waitingSince null and sorts it last" '.mergeLine == [{"place":1,"status":"waiting","issue":"ENG-803","repository":"test-app","pr":203,"waitingSince":"2026-12-21T10:00:00Z"},{"place":2,"status":"waiting","issue":"ENG-804","repository":"test-app","pr":204,"waitingSince":null}]' "$T/log/out"

new_fx
run_ml "$FX"
okj "missing merge queue directory gives mergeLine []" '.mergeLine == []' "$T/log/out"

new_fx
mkdir -p "$FX/state/merge-queue"
chmod 000 "$FX/state/merge-queue"
run_ml "$FX"
chmod 755 "$FX/state/merge-queue"
okj "unreadable merge queue directory gives mergeLine null" '.mergeLine == null' "$T/log/out"

new_fx
mkdir -p "$FX/state/locks/merge-queue"
chmod 000 "$FX/state/locks/merge-queue"
run_ml "$FX"
chmod 755 "$FX/state/locks/merge-queue"
okj "unreadable lock directory gives mergeLine null" '.mergeLine == null' "$T/log/out"

if [ "$(id -u)" = 0 ]; then
  echo "SKIP  unreadable state/ folder gives mergeLine null, not [] or a line without its holder (running as root)"
  echo "SKIP  unreadable state/locks folder gives mergeLine null, not [] or a line without its holder (running as root)"
else
  new_fx
  ml_entry "$FX" test-app-206 ENG-806 206 "$ml_p1" waiting "2026-12-21T13:03:00Z"
  ml_lock "$FX" "merge-ENG-806-pr206-$ml_p1"
  ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-806 206 Title"
  chmod 000 "$FX/state"
  run_ml "$FX"
  chmod 755 "$FX/state"
  okj "a state/ folder that cannot be searched gives mergeLine null, not [] or a line without its holder" '.mergeLine == null' "$T/log/out"

  new_fx
  ml_entry "$FX" test-app-207 ENG-807 207 "$ml_p1" waiting "2026-12-21T13:04:00Z"
  ml_lock "$FX" "merge-ENG-807-pr207-$ml_p1"
  ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-807 207 Title"
  chmod 000 "$FX/state/locks"
  run_ml "$FX"
  chmod 755 "$FX/state/locks"
  okj "a state/locks folder that cannot be searched gives mergeLine null, not [] or a line without its holder" '.mergeLine == null' "$T/log/out"
fi

new_fx
ml_lock "$FX" "other-owner"
run_ml "$FX"
okj "owner that does not match the lock pattern gives mergeLine null" '.mergeLine == null' "$T/log/out"

new_fx
ml_entry "$FX" test-app-208 ENG-808 208 "$ml_p1" waiting "2026-12-21T13:05:00Z"
ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-808 208 Title"
ml_lock "$FX" "cleanup-orphan-12345"
run_ml "$FX"
okj "cleanup owner that holds the lock still gives an array mergeLine carrying the waiting entry" '.mergeLine | type == "array" and length == 1 and .[0].issue == "ENG-808" and .[0].pr == 208 and .[0].status == "waiting"' "$T/log/out"
okj "no row claims a merging holder while the cleanup owner holds the lock" '.mergeLine | map(select(.status == "merging")) | length == 0' "$T/log/out"

new_fx
mkdir -p "$FX/state/locks/merge-queue"
run_ml "$FX"
okj "fresh ownerless lock gives mergeLine null" '.mergeLine == null' "$T/log/out"

new_fx
ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-721 161 Title one" "$ml_p2" "bash /factory/bin/merge.sh ENG-722 162 Title two"
ml_lock "$FX" "merge-ENG-721-pr161-$ml_p1"
export STUB_PS_ONCE_OWNER="merge-ENG-722-pr162-$ml_p2"
export STUB_PS_OWNER_FILE="$FX/state/locks/merge-queue/owner.json"
export STUB_PS_ONCE_MARK="$T/ps-once"
run_ml "$FX"
unset STUB_PS_ONCE_OWNER STUB_PS_OWNER_FILE STUB_PS_ONCE_MARK
okj "read retries when the lock holder changes and reports the new holder" '.mergeLine | length == 1 and .[0].issue == "ENG-722" and .[0].pr == 162 and .[0].status == "merging"' "$T/log/out"
ok "holder change stub ran once" "[ -e '$T/ps-once' ]"

new_fx
mkdir -p "$T/nolib"
cp "$STATUS" "$T/nolib/status.sh"
chmod +x "$T/nolib/status.sh"
printf 'return 1\n' > "$T/nolib/merge-queue.sh"
"$T/nolib/status.sh" --json --sf "$FX" > "$T/log/out" 2> "$T/log/err"; RC=$?
ok "queue library that cannot be loaded exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "queue library that cannot be loaded gives mergeLine null with factory-files ok" '.mergeLine == null and (.features | index("merge-line") != null) and (.sources | map(select(.name == "factory-files")) | .[0].state == "ok")' "$T/log/out"

new_fx
ml_entry "$FX" test-app-205 ENG-805 205 "$ml_p1" waiting "2026-12-21T13:00:00Z"
mkdir -p "$FX/state/merge-queue"
printf 'not json\n' > "$FX/state/merge-queue/turns"
ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-805 205 Title"
run_ml "$FX"
okj "damaged turns file does not make mergeLine null and still shows a live waiter" '.mergeLine | length == 1 and .[0].issue == "ENG-805" and .[0].status == "waiting"' "$T/log/out"

new_fx
jq '.repositories["Billing App"] = {github:"acme/billing",slug:"billing",mergeMode:"onApproval",allowBotMerge:true}' "$FX/intake-policy.json" > "$T/pol" && mv "$T/pol" "$FX/intake-policy.json"
ml_entry "$FX" test-app-181 ENG-781 181 "$ml_p1" waiting "2026-12-21T13:01:00Z"
ml_entry "$FX" billing-182 ENG-782 182 "$ml_p2" waiting "2026-12-21T13:02:00Z"
ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-781 181 Title" "$ml_p2" "bash /factory/bin/merge.sh ENG-782 182 Title"
run_ml "$FX"
okj "two repositories appear in one output with their own repository slugs and places counted per repository" '.mergeLine | map({place, issue, repository}) == [{"place":1,"issue":"ENG-782","repository":"billing"},{"place":1,"issue":"ENG-781","repository":"test-app"}]' "$T/log/out"

new_fx
jq '.repositories["Billing App"] = {github:"acme/billing",slug:"billing",mergeMode:"onApproval",allowBotMerge:true}' "$FX/intake-policy.json" > "$T/pol" && mv "$T/pol" "$FX/intake-policy.json"
ml_entry "$FX" test-app-231 ENG-731 231 "$ml_p1" waiting "2026-12-21T13:10:00Z"
ml_entry "$FX" billing-232 ENG-732 232 "$ml_p2" waiting "2026-12-21T13:11:00Z"
ml_entry "$FX" test-app-233 ENG-733 233 "$ml_p3" waiting "2026-12-21T13:09:00Z"
ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-731 231 Title" "$ml_p2" "bash /factory/bin/merge.sh ENG-732 232 Title" "$ml_p3" "bash /factory/bin/merge.sh ENG-733 233 Title"
ml_lock_repo "$FX" test-app "merge-ENG-731-pr231-$ml_p1"
ml_lock_repo "$FX" billing "merge-ENG-732-pr232-$ml_p2"
run_ml "$FX"
okj "two repositories each show their own merging holder at place 1 and their own waiters" '.mergeLine == [{"place":1,"status":"merging","issue":"ENG-732","repository":"billing","pr":232,"waitingSince":"2026-12-21T13:11:00Z"},{"place":1,"status":"merging","issue":"ENG-731","repository":"test-app","pr":231,"waitingSince":"2026-12-21T13:10:00Z"},{"place":2,"status":"waiting","issue":"ENG-733","repository":"test-app","pr":233,"waitingSince":"2026-12-21T13:09:00Z"}]' "$T/log/out"

new_fx
ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-740 240 Title"
ml_lock_repo "$FX" test-app "merge-ENG-740-pr240-$ml_p1"
run_ml "$FX"
okj "per-repository holder without an entry takes its repository from the lock and merges at place 1" '.mergeLine == [{"place":1,"status":"merging","issue":"ENG-740","repository":"test-app","pr":240,"waitingSince":null}]' "$T/log/out"

new_fx
jq '.repositories["Billing App"] = {github:"acme/billing",slug:"billing",mergeMode:"onApproval",allowBotMerge:true}' "$FX/intake-policy.json" > "$T/pol" && mv "$T/pol" "$FX/intake-policy.json"
ml_entry "$FX" test-app-141 ENG-701 141 "$ml_p1" merging "2026-12-21T13:10:00Z"
ml_entry "$FX" test-app-142 ENG-702 142 "$ml_p1" waiting "2026-12-21T13:09:00Z"
ml_entry "$FX" test-app-143 ENG-703 143 "$ml_p1" waiting "2026-12-21T13:08:00Z"
ml_lock_repo "$FX" test-app "merge-ENG-701-pr141-$ml_p1"
ml_entry "$FX" billing-182 ENG-782 182 "$ml_p2" waiting "2026-12-21T13:02:00Z"
ml_lock_repo "$FX" billing "merge-ENG-782-pr182-$ml_p2"
ml_ps "$ml_p1" "bash /factory/bin/merge-batch.sh" "$ml_p2" "bash /factory/bin/merge.sh ENG-782 182 Title"
run_ml "$FX"
okj "running batch keeps mergeLine non-null with the lead merging, its other members in the line and the second repository line kept" '.mergeLine == [{"place":1,"status":"merging","issue":"ENG-782","repository":"billing","pr":182,"waitingSince":"2026-12-21T13:02:00Z"},{"place":1,"status":"merging","issue":"ENG-701","repository":"test-app","pr":141,"waitingSince":"2026-12-21T13:10:00Z"},{"place":2,"status":"waiting","issue":"ENG-703","repository":"test-app","pr":143,"waitingSince":"2026-12-21T13:08:00Z"},{"place":3,"status":"waiting","issue":"ENG-702","repository":"test-app","pr":142,"waitingSince":"2026-12-21T13:09:00Z"}]' "$T/log/out"

new_fx
ml_entry "$FX" test-app-144 ENG-704 144 "$ml_p1" merging "2026-12-21T13:10:00Z"
ml_entry "$FX" test-app-145 ENG-705 145 "$ml_p2" waiting "2026-12-21T13:09:00Z"
ml_lock_repo "$FX" test-app "merge-ENG-704-pr144-$ml_p1"
ml_ps "$ml_p1" "/bin/sleep 30" "$ml_p2" "/bin/sleep 30"
run_ml "$FX"
okj "reused process number running another command leaves a batch holder and its members out" '.mergeLine == []' "$T/log/out"

new_fx
mkdir -p "$FX/state/locks/merge-queue-test-app"
chmod 000 "$FX/state/locks/merge-queue-test-app"
run_ml "$FX"
chmod 755 "$FX/state/locks/merge-queue-test-app"
okj "unreadable per-repository lock directory gives mergeLine null" '.mergeLine == null' "$T/log/out"

new_fx
jq '.repositories["Billing App"] = {github:"acme/billing",slug:"billing",mergeMode:"onApproval",allowBotMerge:true}' "$FX/intake-policy.json" > "$T/pol" && mv "$T/pol" "$FX/intake-policy.json"
ml_turn "$FX" 1 "test-app-150" 150 "2026-12-21T13:00:00Z"
ml_turn "$FX" 2 "billing-150" 150 "2026-12-21T13:05:00Z"
ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-715 150 Title"
ml_lock "$FX" "merge-ENG-715-pr150-$ml_p1"
run_ml "$FX"
okj "turns with the same pull request in two repositories are ambiguous and fall back to null" '.mergeLine | length == 1 and .[0].issue == "ENG-715" and .[0].repository == null and .[0].waitingSince == null' "$T/log/out"

new_fx
jq '.repositories["Billing App"] = {github:"acme/billing",slug:"billing",mergeMode:"onApproval",allowBotMerge:true}' "$FX/intake-policy.json" > "$T/pol" && mv "$T/pol" "$FX/intake-policy.json"
ml_claim "$FX" billing ENG-716 "$(jq -nc '{issue:"ENG-716",repo:"acme/billing",stage:"merging",prNumber:151,awaitingSince:"2026-12-21T13:30:00Z"}')"
ml_turn "$FX" 1 "billing-151" 151 "2026-12-21T13:07:00Z"
ml_turn "$FX" 2 "test-app-151" 151 "2026-12-21T13:59:00Z"
ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-716 151 Title"
ml_lock "$FX" "merge-ENG-716-pr151-$ml_p1"
run_ml "$FX"
okj "holder with one matching claim uses only the turn id with that repository slug" '.mergeLine == [{"place":1,"status":"merging","issue":"ENG-716","repository":"billing","pr":151,"waitingSince":"2026-12-21T13:07:00Z"}]' "$T/log/out"

new_fx
ml_turn "$FX" 1 "test-app-152" 152 "2026-12-21T13:08:00Z"
ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-717 152 Title"
ml_lock "$FX" "merge-ENG-717-pr152-$ml_p1"
run_ml "$FX"
okj "holder with no claim uses the turn time when exactly one repository matches" '.mergeLine | length == 1 and .[0].issue == "ENG-717" and .[0].waitingSince == "2026-12-21T13:08:00Z"' "$T/log/out"

new_fx
ml_turn "$FX" 1 "other-152" 152 "2026-12-21T13:09:00Z"
ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-718 152 Title"
ml_lock "$FX" "merge-ENG-718-pr152-$ml_p1"
run_ml "$FX"
okj "turn id with a different repository slug does not match" '.mergeLine | length == 1 and .[0].issue == "ENG-718" and .[0].waitingSince == null' "$T/log/out"

new_fx
ro_dead=$(ml_dead_pid)
ml_entry "$FX" test-app-191 ENG-791 191 "$ml_p1" waiting "2026-12-21T13:01:00Z"
ml_entry "$FX" test-app-192 ENG-792 192 "$ml_p2" waiting "2026-12-21T13:02:00Z"
ml_entry "$FX" test-app-193 ENG-793 193 "$ro_dead" waiting "2020-01-01T00:00:00Z" pass clean 0 "2020-01-01T00:00:00Z"
ml_ps "$ml_p1" "bash /factory/bin/merge.sh ENG-791 191 Title" "$ml_p2" "bash /factory/bin/merge.sh ENG-792 192 Title" "$ro_dead" "unrelated command"
ml_lock "$FX" "merge-ENG-791-pr191-$ml_p1"
ml_turn "$FX" 1 "test-app-191" 191 "2026-12-21T13:01:00Z"
before_ml=$(snapshot "$FX")
run_ml "$FX"
after_ml=$(snapshot "$FX")
ok "read-only merge line run exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
ok "merge line read creates, changes or deletes no factory file under state/merge-queue or state/locks" "[ '$before_ml' = '$after_ml' ] && [ -e '$FX/state/merge-queue/test-app-193.json' ]"
echo "--- 28. factory.intakePause"
new_fx
mkdir -p "$FX/state"
run_sf "$FX"
ok "no pause file exits 0" "[ $RC = 0 ]"
okj "no pause file gives intakePause null" '.factory.intakePause == null' "$T/log/out"

SET_AT=$(ago 5)
EXPIRES_AT=$(iso_at $((NOW_EPOCH + 60 * 60)))
jq -nc --arg s "$SET_AT" --arg e "$EXPIRES_AT" '{owner:"owner",reason:"owner paused new work",setAt:$s,expiresAt:$e}' > "$FX/state/intake-pause.json"
run_sf "$FX"
ok "live pause exits 0" "[ $RC = 0 ]"
check_shape "live pause" "$T/log/out"
okj "live pause gives intakePause with owner, reason, setAt and expiresAt" "(.factory.intakePause == {owner:\"owner\",reason:\"owner paused new work\",setAt:\"$SET_AT\",expiresAt:\"$EXPIRES_AT\"})" "$T/log/out"

jq -nc --arg s "$(ago 120)" --arg e "$(ago 10)" '{owner:"owner",reason:"expired pause",setAt:$s,expiresAt:$e}' > "$FX/state/intake-pause.json"
cp "$FX/state/intake-pause.json" "$T/pause-expired.before"
run_sf "$FX"
okj "expired pause reads as null" '.factory.intakePause == null' "$T/log/out"
ok "expired pause exits 0 and leaves the file in place" "[ $RC = 0 ] && cmp -s '$T/pause-expired.before' '$FX/state/intake-pause.json'"

printf '{ not json\n' > "$FX/state/intake-pause.json"
cp "$FX/state/intake-pause.json" "$T/pause-corrupt.before"
run_sf "$FX"
okj "corrupt pause reads null and factory-files stays ok" '.factory.intakePause == null and .sources[0].state == "ok" and .sources[0].message == null' "$T/log/out"
ok "corrupt pause exits 0 and leaves the file untouched" "[ $RC = 0 ] && cmp -s '$T/pause-corrupt.before' '$FX/state/intake-pause.json'"

LONG_OWNER=$(printf 'own\ter'; printf ' %s ' "$HOME/secret"; printf 'o%.0s' $(seq 1 300))
LONG_REASON=$(printf 'a\tb\nc'; printf ' /Users/alice/private %s ' "$HOME/secret"; printf 'x%.0s' $(seq 1 300))
jq -nc --arg o "$LONG_OWNER" --arg r "$LONG_REASON" --arg s "$(ago 2)" --arg e "$(iso_at $((NOW_EPOCH + 600)))" '{owner:$o,reason:$r,setAt:$s,expiresAt:$e}' > "$FX/state/intake-pause.json"
run_sf "$FX"
okj "owner and reason are cleaned and capped at 200 characters" "(.factory.intakePause.owner | length == 200) and (.factory.intakePause.owner | startswith(\"own er\")) and (.factory.intakePause.owner | test(\"[[:cntrl:]]\") | not) and (.factory.intakePause.reason | length == 200) and (.factory.intakePause.reason | startswith(\"a b c\")) and (.factory.intakePause.reason | test(\"[[:cntrl:]]\") | not)" "$T/log/out"
ok "pause reason output carries no /Users/ or HOME path" "! grep -Fq '/Users/' '$T/log/out' && ! grep -Fq '$HOME' '$T/log/out'"

echo "--- 28. manifest version"
new_fx
mkdir -p "$FX/snapshot"
printf '{"version":"2.3.4"}\n' > "$FX/snapshot/manifest.json"
run_sf "$FX"
okj "manifest version 2.3.4 is reported" '.factory.version == "2.3.4"' "$T/log/out"
ok "manifest version 2.3.4 exits 0" "[ $RC = 0 ]"

new_fx
mkdir -p "$FX/snapshot"
printf '{"templateCommit":"abc"}\n' > "$FX/snapshot/manifest.json"
run_sf "$FX"
okj "manifest with no version key reports null" '.factory.version == null' "$T/log/out"
ok "manifest with no version key exits 0" "[ $RC = 0 ]"

new_fx
mkdir -p "$FX/snapshot"
printf '{"version":""}\n' > "$FX/snapshot/manifest.json"
run_sf "$FX"
okj "manifest with empty version reports null" '.factory.version == null' "$T/log/out"
ok "manifest with empty version exits 0" "[ $RC = 0 ]"

new_fx
mkdir -p "$FX/snapshot"
printf '{"version":"not-a-version"}\n' > "$FX/snapshot/manifest.json"
run_sf "$FX"
okj "manifest with malformed version reports null" '.factory.version == null' "$T/log/out"
ok "manifest with malformed version exits 0" "[ $RC = 0 ]"

new_fx
mkdir -p "$FX/snapshot"
printf '{"version":"v1.2.3"}\n' > "$FX/snapshot/manifest.json"
run_sf "$FX"
okj "manifest with prefixed version v1.2.3 reports null" '.factory.version == null' "$T/log/out"
ok "manifest with prefixed version v1.2.3 exits 0" "[ $RC = 0 ]"

new_fx
mkdir -p "$FX/snapshot"
printf '{"version":"1.2.3-rc1"}\n' > "$FX/snapshot/manifest.json"
run_sf "$FX"
okj "manifest with suffixed version 1.2.3-rc1 reports null" '.factory.version == null' "$T/log/out"
ok "manifest with suffixed version 1.2.3-rc1 exits 0" "[ $RC = 0 ]"

new_fx
mkdir -p "$FX/snapshot"
printf '{"version":"123456789012345678901234567890.1.2"}\n' > "$FX/snapshot/manifest.json"
run_sf "$FX"
okj "manifest with over-length X.Y.Z version reports null" '.factory.version == null' "$T/log/out"
ok "manifest with over-length X.Y.Z version exits 0" "[ $RC = 0 ]"

new_fx
mkdir -p "$FX/snapshot"
printf '{"version":2}\n' > "$FX/snapshot/manifest.json"
run_sf "$FX"
okj "manifest with non-string version reports null" '.factory.version == null' "$T/log/out"
ok "manifest with non-string version exits 0" "[ $RC = 0 ]"

new_fx
mkdir -p "$FX/snapshot"
printf '{ not json\n' > "$FX/snapshot/manifest.json"
run_sf "$FX"
okj "invalid manifest JSON reports null and factory-files stays ok" '.factory.version == null and .sources[0].state == "ok" and .sources[0].message == null' "$T/log/out"
ok "invalid manifest JSON exits 0" "[ $RC = 0 ]"

new_fx
run_sf "$FX"
okj "no manifest reports null" '.factory.version == null' "$T/log/out"
ok "no manifest exits 0" "[ $RC = 0 ]"

echo "--- 29. DEV-759 an extra review round is active work, while a parked stop stays held"
new_fx
mkdir -p "$FX/state/claims/test-app/ENG-141" "$FX/state/claims/test-app/ENG-142"
jq -nc --arg t "$(ago 5)" '{
  issue:"ENG-141",repo:"acme/test-app",stage:"fix",dispatchId:"disp-141",stageStartedAt:$t,
  reviewRounds:{pr:141,stop:false,stopReason:null,ownerQuestionAt:null,resumedAtRound:0,
    findings:[{id:"F1",blocking:true,status:"open",rounds:[1,2,3,4]}],
    rounds:[
      {round:1,verdict:"CHANGES_REQUESTED"},
      {round:2,verdict:"CHANGES_REQUESTED"},
      {round:3,verdict:"CHANGES_REQUESTED"},
      {round:4,verdict:"CHANGES_REQUESTED"}
    ]}
}' > "$FX/state/claims/test-app/ENG-141/state.json"
jq -nc --arg t "$(ago 5)" '{
  issue:"ENG-142",repo:"acme/test-app",stage:"fix",onHold:true,stageStartedAt:$t,
  reviewRounds:{pr:142,stop:true,stopReason:"budget",ownerQuestionAt:$t,resumedAtRound:0,
    findings:[{id:"F1",blocking:true,status:"open",rounds:[1,2,3]}],
    rounds:[
      {round:1,verdict:"CHANGES_REQUESTED"},
      {round:2,verdict:"CHANGES_REQUESTED"},
      {round:3,verdict:"CHANGES_REQUESTED"}
    ]}
}' > "$FX/state/claims/test-app/ENG-142/state.json"
run_sf "$FX"
ok "a claim in an extra review round with stop false and no onHold still exits 0" "[ $RC = 0 ]"
okj "an extra review round claim is active work counted in slotsUsed, not held and not waiting for the owner" '(.claims | any(.[]; .issue == "ENG-141" and .stage == "fix" and .status == "working" and .needsOwner == false and .ownerAction == null)) and (.limits.slotsUsed == 1) and (.limits.held == 1)' "$T/log/out"
okj "the same review state with stop true and onHold true stays held and appears in ownerQueue as a decision" '(.claims | any(.[]; .issue == "ENG-142" and .status == "needs-you-decision" and .needsOwner == true and .ownerAction == "answer the open question on the ticket")) and (.ownerQueue | any(.[]; .issue == "ENG-142" and .type == "decision")) and (.ownerQueue | all(.[]; .issue != "ENG-141"))' "$T/log/out"

echo "--- draft-in-QA status reason"
new_fx
mk ENG-901; jq -nc --arg t "$(ago 5)" '{issue:"ENG-901",repo:"acme/test-app",stage:"qa",draftOpen:true,prNumber:901,stageStartedAt:$t,dispatchId:"disp-draft-901"}' > "$FX/state/claims/test-app/ENG-901/state.json"
STUB_ORCA_WORKER_MAP='{"disp-draft-901":{ok:true,result:{stage:"running"}}}' run_sf "$FX"
ok "draft-in-QA fixture exits 0" "[ $RC = 0 ]"
check_shape "draft-in-QA" "$T/log/out"
okj "stage qa with draftOpen and a live worker reports working with the draft reason" '.claims | any(.[]; .issue == "ENG-901" and .stage == "qa" and .status == "working" and .statusReason == "draft pull request open while QA runs" and .worker.live == true)' "$T/log/out"

echo
echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
