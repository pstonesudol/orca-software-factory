#!/bin/bash
# tests/status-contract-suite.sh [REPO_DIR]
# Tests docs/STATUS-JSON.md and the invented example outputs under docs/status-examples/:
# shape, key sets, UTC timestamps, closed enums, unique owner queue rows, size cap,
# no real ticket data, doc links, scenario names, no em or en dash.
set -eo pipefail
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-status-contract-suite.XXXXXX")
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
DOC="$D/docs/STATUS-JSON.md"
EX="$D/docs/status-examples"
TS_RE='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'
EM_DASH=$(printf '\342\200\224')
EN_DASH=$(printf '\342\200\223')

echo "--- files"
ok "contract document exists" "[ -f '$DOC' ]"
ok "example directory exists" "[ -d '$EX' ]"
expected_names=(
  working.json
  at-risk.json
  stuck.json
  on-hold.json
  awaiting-approval.json
  gave-up.json
  nothing-active.json
  failed-source.json
)
example_count=$(ls -1 "$EX"/*.json 2>/dev/null | wc -l | tr -d ' ')
ok "exactly eight example files exist" "[ '$example_count' = 8 ]"
for base in "${expected_names[@]}"; do
  ok "example $base exists" "[ -f '$EX/$base' ]"
done

echo "--- contract document"
for base in "${expected_names[@]}"; do
  ok "doc links status-examples/$base" "grep -Eq '\]\(status-examples/$base\)' '$DOC'"
done
scenario_names=(
  "working"
  "at risk"
  "stuck"
  "on hold"
  "waiting for approval"
  "gave up"
  "nothing active"
  "failed source"
)
for name in "${scenario_names[@]}"; do
  ok "doc names scenario: $name" "grep -Fiq '$name' '$DOC'"
done
ok "doc has no em dash" "! grep -Fq '$EM_DASH' '$DOC'"
ok "doc has no en dash" "! grep -Fq '$EN_DASH' '$DOC'"
ok "doc mentions reviewWaitUntil" "grep -Fq 'reviewWaitUntil' '$DOC'"

fields=(
  schemaVersion generatedAt factory limits repositories claims ownerQueue sweeps recent sources
  enabled templateCommit
  slots slotsUsed held maxHeld stageTimeoutMinutes ciWaitMaxMinutes maxAttempts
  name slug forge url mergeMode
  issue title issueUrl kind repository
  stage status statusReason needsOwner ownerAction attempts skipped
  startedAt stageStartedAt lastProgressAt waitingSince timeoutAt
  blockedBy pr review worker workspace
  route verdict approved waitUntil number state checks role live model branch
  type since lastRunAt lastStatus time readAt message
)
missing_fields=""
for field in "${fields[@]}"; do
  if ! grep -Fq "\`$field\`" "$DOC"; then
    missing_fields="$missing_fields $field"
  fi
done
ok "doc documents every contract field in backticks" "[ -z '$missing_fields' ]"

echo "--- example shape"
shopt -s nullglob
files=("$EX"/*.json)
shopt -u nullglob
for f in "${files[@]}"; do
  base="${f##*/}"
  ok "$base: valid JSON object" "jq -e 'type == \"object\"' '$f' >/dev/null"
  ok "$base: schemaVersion is 1" "jq -e '.schemaVersion == 1' '$f' >/dev/null"
  ok "$base: all top-level blocks present and no extra top-level keys" \
    "jq -e 'keys == [\"claims\",\"factory\",\"generatedAt\",\"limits\",\"ownerQueue\",\"recent\",\"repositories\",\"schemaVersion\",\"sources\",\"sweeps\"]' '$f' >/dev/null"
  ok "$base: factory keys match documented set" \
    "jq -e '(.factory | type == \"object\" and (keys == [\"enabled\",\"templateCommit\"]))' '$f' >/dev/null"
  ok "$base: limits keys match documented set" \
    "jq -e '(.limits | type == \"object\" and (keys == [\"ciWaitMaxMinutes\",\"held\",\"maxAttempts\",\"maxHeld\",\"slots\",\"slotsUsed\",\"stageTimeoutMinutes\"]))' '$f' >/dev/null"
  ok "$base: repository rows match documented keys" \
    "jq -e '(.repositories == null) or (.repositories | type == \"array\" and all(.[]; type == \"object\" and (keys == [\"forge\",\"mergeMode\",\"name\",\"slug\",\"url\"])))' '$f' >/dev/null"
  ok "$base: claim rows match documented keys" \
    "jq -e '(.claims == null) or (.claims | type == \"array\" and all(.[]; type == \"object\" and (keys == [\"attempts\",\"blockedBy\",\"issue\",\"issueUrl\",\"kind\",\"lastProgressAt\",\"needsOwner\",\"ownerAction\",\"pr\",\"repository\",\"review\",\"skipped\",\"stage\",\"stageStartedAt\",\"startedAt\",\"status\",\"statusReason\",\"timeoutAt\",\"title\",\"waitingSince\",\"worker\",\"workspace\"])))' '$f' >/dev/null"
  ok "$base: claim blockedBy keys match documented set" \
    "jq -e '(.claims == null) or (.claims | all(.[]; (.blockedBy | type == \"object\" and (keys == [\"issue\",\"pr\"]))))' '$f' >/dev/null"
  ok "$base: claim review keys match documented set" \
    "jq -e '(.claims == null) or (.claims | all(.[]; (.review | type == \"object\" and (keys == [\"approved\",\"route\",\"verdict\",\"waitUntil\"]))))' '$f' >/dev/null"
  ok "$base: claim pr keys match documented set" \
    "jq -e '(.claims == null) or (.claims | all(.[]; (.pr | type == \"object\" and (keys == [\"checks\",\"number\",\"state\",\"url\"]))))' '$f' >/dev/null"
  ok "$base: claim worker keys match documented set" \
    "jq -e '(.claims == null) or (.claims | all(.[]; (.worker | type == \"object\" and (keys == [\"live\",\"model\",\"role\"]))))' '$f' >/dev/null"
  ok "$base: claim workspace keys match documented set" \
    "jq -e '(.claims == null) or (.claims | all(.[]; (.workspace | type == \"object\" and (keys == [\"branch\",\"name\"]))))' '$f' >/dev/null"
  ok "$base: ownerQueue rows match documented keys" \
    "jq -e '(.ownerQueue == null) or (.ownerQueue | type == \"array\" and all(.[]; type == \"object\" and (keys == [\"issue\",\"since\",\"title\",\"type\",\"url\"])))' '$f' >/dev/null"
  ok "$base: sweeps rows match documented keys" \
    "jq -e '(.sweeps == null) or (.sweeps | type == \"array\" and all(.[]; type == \"object\" and (keys == [\"enabled\",\"lastRunAt\",\"lastStatus\",\"name\"])))' '$f' >/dev/null"
  ok "$base: recent rows match documented keys" \
    "jq -e '(.recent == null) or (.recent | type == \"array\" and all(.[]; type == \"object\" and (keys == [\"issue\",\"stage\",\"time\",\"type\"])))' '$f' >/dev/null"
  ok "$base: sources rows match documented keys" \
    "jq -e '(.sources | type == \"array\" and all(.[]; type == \"object\" and (keys == [\"message\",\"name\",\"readAt\",\"state\"])))' '$f' >/dev/null"

  ok "$base: every timestamp is null or UTC YYYY-MM-DDTHH:MM:SSZ" \
    "jq -e --arg re '$TS_RE' '
      def ts_ok: . == null or (type == \"string\" and test(\$re));
      (.generatedAt | type == \"string\" and test(\$re)) and
      ((.claims // []) | all(.[];
        (.startedAt | ts_ok) and (.stageStartedAt | ts_ok) and (.lastProgressAt | ts_ok) and
        (.waitingSince | ts_ok) and (.timeoutAt | ts_ok) and (.review.waitUntil | ts_ok))) and
      ((.ownerQueue // []) | all(.[]; (.since | ts_ok))) and
      ((.sweeps // []) | all(.[]; (.lastRunAt | ts_ok))) and
      ((.recent // []) | all(.[]; (.time | ts_ok))) and
      ((.sources // []) | all(.[]; (.readAt | ts_ok)))
    ' '$f' >/dev/null"

  ok "$base: sources state is in closed list" \
    "jq -e '[.sources[]?.state] | all(.[]; . == \"ok\" or . == \"failed\" or . == \"not-requested\")' '$f' >/dev/null"
  ok "$base: sources name is in closed list" \
    "jq -e '[.sources[]?.name] | all(.[]; . == \"factory-files\" or . == \"orca\" or . == \"linear\" or . == \"forge\")' '$f' >/dev/null"
  ok "$base: ownerQueue issues are unique" \
    "jq -e '((.ownerQueue // []) | map(.issue) | length) == ((.ownerQueue // []) | map(.issue) | unique | length)' '$f' >/dev/null"
  ok "$base: recent has at most 20 entries" \
    "jq -e '(.recent == null) or (.recent | type == \"array\" and length <= 20)' '$f' >/dev/null"
  ok "$base: no DEV- ticket key appears" "! grep -q 'DEV-' '$f'"
  ok "$base: no pstonesudol string appears" "! grep -q 'pstonesudol' '$f'"
  ok "$base: no em dash appears" "! grep -Fq '$EM_DASH' '$f'"
  ok "$base: no en dash appears" "! grep -Fq '$EN_DASH' '$f'"
done

echo "--- scenario coverage"
ok "working.json has a working claim" "jq -e 'any(.claims[]; .status == \"working\")' '$EX/working.json' >/dev/null"
ok "working.json has a waiting-reviews claim with a UTC waitUntil" \
  "jq -e 'any(.claims[]; .status == \"waiting-reviews\" and (.review.waitUntil | type) == \"string\")' '$EX/working.json' >/dev/null"
ok "at-risk.json has an at-risk claim" "jq -e 'any(.claims[]; .status == \"at-risk\")' '$EX/at-risk.json' >/dev/null"
ok "stuck.json has a stuck claim" "jq -e 'any(.claims[]; .status == \"stuck\")' '$EX/stuck.json' >/dev/null"
ok "on-hold.json has a needs-you-decision claim" "jq -e 'any(.claims[]; .status == \"needs-you-decision\")' '$EX/on-hold.json' >/dev/null"
ok "on-hold.json has a waiting-other-work claim" "jq -e 'any(.claims[]; .status == \"waiting-other-work\")' '$EX/on-hold.json' >/dev/null"
ok "awaiting-approval.json has a needs-you-approve-merge claim" \
  "jq -e 'any(.claims[]; .status == \"needs-you-approve-merge\")' '$EX/awaiting-approval.json' >/dev/null"
ok "gave-up.json has a needs-you-gave-up claim" "jq -e 'any(.claims[]; .status == \"needs-you-gave-up\")' '$EX/gave-up.json' >/dev/null"
ok "nothing-active.json has claims: [] and every source ok" \
  "jq -e '.claims == [] and (.sources | length > 0 and all(.[]; .state == \"ok\"))' '$EX/nothing-active.json' >/dev/null"
ok "failed-source.json has a failed linear source with the fixed phrase" \
  "jq -e 'any(.sources[]; .name == \"linear\" and .state == \"failed\" and .message == \"linear read failed\")' '$EX/failed-source.json' >/dev/null"
ok "failed-source.json has claims present with null title and issueUrl" \
  "jq -e '(.claims | length > 0) and all(.claims[]; .title == null and .issueUrl == null)' '$EX/failed-source.json' >/dev/null"

echo; echo "RESULT: $pass passed, $fail failed"; [ "$fail" = 0 ]
