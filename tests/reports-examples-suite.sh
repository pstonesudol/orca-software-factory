#!/bin/bash
# tests/reports-examples-suite.sh [REPO_DIR]
# Runs bin/reports.sh show --json --days 7 on invented fixtures for the ok, no-data,
# unavailable and not-installed states, unions the real field names and types into one
# reference shape and checks every docs/reports-examples/*.json file against it. Each
# example must hold exactly one JSON document whose root is an object. A missing, extra
# or wrongly typed field fails; null passes only where docs/REPORTS-JSON.md says so.
# Also checks that data is null exactly when state is not ok, that both merge lists sum
# to total, and self-tests the comparison with mutated copies. Never touches real
# ~/.orca, Linear, a forge or the network.
set -uo pipefail
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/portable.sh" || exit 2
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-reports-examples-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/log"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
REPORTS="$D/bin/reports.sh"
EX="$D/docs/reports-examples"
DOC="$D/docs/REPORTS-JSON.md"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'STUB'
#!/bin/bash
echo "UNEXPECTED gh $*" >> "$STUB_LOG"
exit 99
STUB
cat > "$T/stub/glab" <<'STUB'
#!/bin/bash
echo "UNEXPECTED glab $*" >> "$STUB_LOG"
exit 99
STUB
cat > "$T/stub/orca" <<'STUB'
#!/bin/bash
echo "UNEXPECTED orca $*" >> "$STUB_LOG"
exit 99
STUB
cat > "$T/stub/git" <<'STUB'
#!/bin/bash
echo "UNEXPECTED git $*" >> "$STUB_LOG"
exit 99
STUB
cat > "$T/stub/curl" <<'STUB'
#!/bin/bash
echo "UNEXPECTED curl $*" >> "$STUB_LOG"
exit 99
STUB
chmod +x "$T/stub/"*
export STUB_LOG="$T/log/calls"
: > "$STUB_LOG"

FX="$T/fx"
mkdir -p "$FX/logs"
jq -n '{
  enabled: true,
  repositories: {
    "Acme Storefront": {github: "acme/storefront", slug: "storefront"},
    "Acme Billing": {github: "acme/billing", slug: "billing"}
  }
}' > "$FX/intake-policy.json"
LOG_FIRST=$(utc_ago 2 d)
LOG_NOW=$(utc_ago 10 M)
{
  printf '{"time":"%s","project":"Acme Storefront","issue":"ENG-101","stage":"dev","event":"worker_start","model":"acme/dev-a","dispatch":"d1"}\n' "$LOG_FIRST"
  printf '{"time":"%s","project":"Acme Storefront","issue":"ENG-101","stage":"review","event":"worker_start","model":"acme/model-b","dispatch":"d2"}\n' "$LOG_FIRST"
  printf 'not json\n'
  printf '{"time":"%s","project":"Acme Storefront","issue":"ENG-101","stage":"merge","event":"merged","pr":101}\n' "$LOG_NOW"
  printf '{"time":"%s","project":"Acme Billing","issue":"ENG-102","stage":"dev","event":"worker_start","model":"acme/dev-b","dispatch":"d3"}\n' "$LOG_NOW"
  printf '{"time":"%s","project":"Acme Billing","issue":"ENG-102","stage":"merge","event":"merged","pr":102}\n' "$LOG_NOW"
} > "$FX/logs/factory.jsonl"
SCORE_NOW=$(utc_ago 5 M)
{
  printf '{"ts":"%s","repo":"acme/storefront","pr":101,"scorer":"scope-adherence","judge_model":"acme/judge-a","builder_model":"acme/dev-a","label":"weak","score":2,"evidence":"Scope is wider than the issue."}\n' "$SCORE_NOW"
  printf '{"ts":"%s","repo":"acme/storefront","pr":102,"scorer":"test-and-migration-quality","judge_model":"acme/judge-a","builder_model":"acme/dev-b","label":"fail","score":1,"evidence":"Tests are missing for the new branch."}\n' "$SCORE_NOW"
  printf '{"ts":"%s","repo":"acme/billing","pr":103,"scorer":"scope-adherence","judge_model":"acme/judge-a","builder_model":"acme/dev-a","label":"good","score":4,"evidence":""}\n' "$SCORE_NOW"
  printf '{"ts":"%s","repo":"acme/billing","pr":104,"scorer":"scope-adherence","judge_model":"acme/judge-a","builder_model":"acme/dev-a","label":"excellent","score":5,"evidence":""}\n' "$SCORE_NOW"
  printf '{"ts":"%s","repo":"acme/billing","pr":105,"scorer":"scope-adherence","judge_model":"acme/judge-a","builder_model":"acme/dev-a","label":"invalid","score":2,"evidence":""}\n' "$SCORE_NOW"
  printf '{"ts":"%s","repo":"acme/billing","pr":106,"scorer":"scope-adherence","judge_model":"acme/judge-a","builder_model":"acme/dev-a","label":"good","no_review":true,"score":4,"evidence":""}\n' "$SCORE_NOW"
} > "$FX/logs/scores.jsonl"

# Seed stored slow reports and history so every new path has a non-null type in the reference shape.
FX_REPORTS="$FX/state/reports"
mkdir -p "$FX_REPORTS"
STATE_AT=$(utc_ago 1 M)
STATE_DAY=$(date -u +%Y-%m-%d)
PERIOD_FROM=$(utc_ago 7 d)
{
  jq -n --arg at "$STATE_AT" --arg from "$PERIOD_FROM" '{
    schemaVersion:1, lastDailyDay:null,
    refresh:{startedAt:$at, finishedAt:$at, trigger:"request", outcome:"ok"},
    reports:{
      tokens:{attemptAt:$at, outcome:"ok", problem:null, good:{
        calculatedAt:$at, period:{days:7, from:$from, to:$at},
        data:{complete:true,
          totals:{freshInput:10,cacheWrite:2,cacheRead:5,output:3,total:20},
          perMergedPullRequest:{all:{freshInput:5,cacheWrite:1,cacheRead:2,output:1,total:9},
            merged:{freshInput:5,cacheWrite:1,cacheRead:2,output:1,total:9},
            notMerged:{freshInput:0,cacheWrite:0,cacheRead:0,output:0,total:0},
            coordination:{freshInput:0,cacheWrite:0,cacheRead:0,output:0,total:0},
            unmatched:{freshInput:0,cacheWrite:0,cacheRead:0,output:0,total:0}},
          rows:[{group:"merged", stage:"dev", model:"acme/dev-a", freshInput:10,cacheWrite:2,cacheRead:5,output:3,total:20}],
          cost:{state:"ok", label:"estimate at list price", totalUsd:1.25, perMergedPullRequestUsd:0.625, unpricedTokens:5, pricesCheckedAt:"2026-12-29"}}
      }},
      conversationSize:{attemptAt:$at, outcome:"ok", problem:null, good:{
        calculatedAt:$at, period:{days:1, from:$from, to:$at},
        data:{complete:true,
          sources:[{name:"opencode",status:"ok"},{name:"claude",status:"ok"}],
          limit:200000,
          workers:{measured:1, overLimit:0, notMeasured:0, largest:150000},
          leads:{measured:1, overLimit:0, notMeasured:0, largest:120000}}
      }},
      mergeTimes:{repositories:[{project:"Acme Storefront", repository:"storefront", attemptAt:$at, outcome:"ok", problem:null, good:{
        calculatedAt:$at, period:{days:7, from:$from, to:$at},
        data:{sampled:1, truncated:false,
          updatesFromMain:{mean:1.5, max:2}, ciRuns:{mean:2.0},
          runnerQueueWaitSeconds:{mean:10.0, median:9.0, slowestTenth:20.0},
          approvals:{kept:1, cancelled:0},
          openToMergeSeconds:{median:3600.0, slowestTenth:7200.0},
          approvalToMergeSeconds:{median:600.0, slowestTenth:1200.0}}
      }}]}
    }
  }' > "$FX_REPORTS/state.json"
  jq -n --arg day "$STATE_DAY" --arg from "$PERIOD_FROM" '{
    schemaVersion:1, note:"Values are the rolling window as of each UTC day, not that day'"'"'s own total.",
    factory:[{day:$day, tokens:{freshInput:10,cacheWrite:2,cacheRead:5,output:3,total:20},
      cost:{totalUsd:1.25, perMergedPullRequestUsd:0.625, unpricedTokens:5},
      conversationSize:{complete:true,
        sources:[{name:"opencode",status:"ok"},{name:"claude",status:"ok"}],
        limit:200000,
        workers:{measured:1, overLimit:0, notMeasured:0, largest:150000},
        leads:{measured:1, overLimit:0, notMeasured:0, largest:120000}}}],
    repositories:[{day:$day, project:"Acme Storefront", repository:"storefront", mergeTimes:{
      sampled:1, truncated:false,
      updatesFromMain:{mean:1.5, max:2}, ciRuns:{mean:2.0},
      runnerQueueWaitSeconds:{mean:10.0, median:9.0, slowestTenth:20.0},
      approvals:{kept:1, cancelled:0},
      openToMergeSeconds:{median:3600.0, slowestTenth:7200.0},
      approvalToMergeSeconds:{median:600.0, slowestTenth:1200.0}}}]
  }' > "$FX_REPORTS/history.json"
}

cat > "$T/shape.jq" <<'JQ'
def types($p):
  (if $p == "" then empty else {k: $p, t: type} end),
  (if type == "object" then
     (to_entries[] | .key as $k | .value | types(if $p == "" then $k else $p + "." + $k end))
   elif type == "array" then
     (.[] | types($p + "[]"))
   else empty end);
def keysets($p):
  (if type == "object" then {k: $p, keys: (keys | sort)} else empty end),
  (if type == "object" then
     (to_entries[] | .key as $k | .value | keysets(if $p == "" then $k else $p + "." + $k end))
   elif type == "array" then
     (.[] | keysets($p + "[]"))
   else empty end);
{
  types: ([types("")] | group_by(.k) | map({key: .[0].k, value: (map(.t) | unique | sort)}) | from_entries),
  keysets: ([keysets("")] | group_by(.k) | map({key: .[0].k, value: (map(.keys) | unique)}) | from_entries)
}
JQ

awk -F'|' '
  /^### / {
    h = $0
    sub(/^### /, "", h)
    if (h == "Top level") {
      prefix = ""
    } else if (h ~ /^`/) {
      sub(/^`/, "", h)
      sub(/`.*/, "", h)
      prefix = h
    } else {
      prefix = ""
    }
    next
  }
  /^\| `/ {
    field = $2; type = $3
    gsub(/^ +| +$/, "", field)
    gsub(/^ +| +$/, "", type)
    gsub(/`/, "", field)
    if (type ~ / or null$/) {
      if (prefix == "") print field
      else print prefix "." field
    }
  }
' "$DOC" > "$T/nullable-paths.txt"
jq -R -s 'split("\n") | map(select(length > 0))' "$T/nullable-paths.txt" > "$T/nullable-paths.json"

cat > "$T/compare.jq" <<'JQ'
($ex[0]) as $e | ($ref[0]) as $r | ($nullable[0]) as $n |
(
  [ $e.types | keys[] as $p
    | select(($r.types | has($p)) | not)
    | "\($file): \($p) example=\($e.types[$p] | tojson) reference=missing" ]
  +
  [ $e.types | keys[] as $p
    | select(($e.types[$p] | index("null")) != null)
    | select(($n | index($p)) == null)
    | "\($file): \($p) example=\($e.types[$p] | tojson) reference=\($r.types[$p] // [] | tojson) null is not documented as nullable" ]
  +
  [ $e.types | keys[] as $p
    | select(($r.types | has($p))
        and (($e.types[$p] | map(select(. != "null"))
              | map(select(. as $t | (($r.types[$p] | map(select(. != "null")) | index($t)) == null)))
              | length) > 0))
    | "\($file): \($p) example=\($e.types[$p] | tojson) reference=\($r.types[$p] | tojson)" ]
  +
  [ $e.keysets | keys[] as $p
    | select(($r.keysets | has($p))
        and ((($e.keysets[$p] | length) != 1) or ($e.keysets[$p][0] != $r.keysets[$p][0])))
    | "\($file): \(if $p == "" then "<root>" else $p end) example keys=\($e.keysets[$p] | tojson) reference keys=\($r.keysets[$p] | tojson)" ]
) | .[]
JQ

compare_example() { # FILE
  local file=$1 base docs root
  base=${file##*/}
  if ! docs=$(jq -s 'length' "$file" 2>/dev/null); then
    printf '%s: invalid JSON\n' "$base"
    return 1
  fi
  if [ "$docs" != 1 ]; then
    printf '%s: expected exactly one JSON document, found %s\n' "$base" "$docs"
    return 1
  fi
  root=$(jq -r 'type' "$file" 2>/dev/null) || root=unreadable
  if [ "$root" != "object" ]; then
    printf '%s: root must be a JSON object, got %s\n' "$base" "$root"
    return 1
  fi
  if ! jq -c -f "$T/shape.jq" "$file" > "$T/cmp-shape.json" 2>/dev/null; then
    printf '%s: invalid JSON\n' "$base"
    return 1
  fi
  if ! jq -rn --arg file "$base" --slurpfile ref "$T/ref-shape.json" --slurpfile ex "$T/cmp-shape.json" \
      --slurpfile nullable "$T/nullable-paths.json" \
      -f "$T/compare.jq" > "$T/cmp-problems.txt" 2>/dev/null; then
    printf '%s: comparison failed\n' "$base"
    return 1
  fi
  if [ -s "$T/cmp-problems.txt" ]; then
    cat "$T/cmp-problems.txt"
    return 1
  fi
  return 0
}

check_reference() { # SHAPE_FILE
  local f=$1 base
  base=${f##*/}
  if ! jq -r --arg file "$base" '
    if type != "object" then
      "\($file): reference shape is not a JSON object"
    elif ((.types | type) != "object") or ((.keysets | type) != "object") then
      "\($file): reference shape is missing types or keysets"
    elif (.keysets | has("")) | not then
      "\($file): reference shape has no root keyset"
    else
      ( [ .keysets | to_entries[] | select((.value | length) != 1)
          | "\($file): reference keysets at \(if .key == "" then "<root>" else .key end) have \(.value | length) key lists, expected exactly one" ] )
      +
      ( [ .types | to_entries[] | select((.value | map(select(. != "null")) | length) == 0)
          | "\($file): reference path \(.key) is null in every run (types=\(.value | tojson))" ] )
      | .[]
    end
  ' "$f" 2>/dev/null; then
    printf '%s: reference shape is not valid JSON\n' "$base"
    return 1
  fi
}

echo "--- 1. real runs on invented fixtures"
run_fx() { # NAME SF LOG SCORES DIR
  local name=$1 sf=$2 log=$3 scores=$4 dir=${5:-$D/bin/reports.sh}
  FACTORY_SF="$sf" FACTORY_LOG="$log" FACTORY_SCORES="$scores" \
    "$dir" show --json --days 7 > "$T/log/run-$name.json" 2> "$T/log/run-$name.err"
  RC=$?
}
run_fx ok "$FX" "$FX/logs/factory.jsonl" "$FX/logs/scores.jsonl"
ok "ok run exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/run-ok.err' ]"
ok "ok run prints one JSON object" "jq -e 'type == \"object\"' '$T/log/run-ok.json' >/dev/null 2>&1"
ok "ok run has all three reports ok with data" "jq -e '.reports | to_entries | length == 3 and all(.[]; .value.state == \"ok\" and (.value.data | type) == \"object\")' '$T/log/run-ok.json' >/dev/null 2>&1"
ok "ok run has a low score reason and merge rows for the reference shape" "jq -e '(.reports.scores.data.lowScoreReasons | length) > 0 and (.reports.mergedPullRequests.data.byDay | length) == 8 and (.reports.mergedPullRequests.data.byRepository | length) > 0 and (.reports.workers.data.byStage | length) > 0' '$T/log/run-ok.json' >/dev/null 2>&1"

mkdir -p "$T/missing/state/reports"
jq -n --arg at "$STATE_AT" '{
  schemaVersion:1, lastDailyDay:null,
  refresh:{startedAt:$at, finishedAt:$at, trigger:"request", outcome:"ok"},
  reports:{
    tokens:{attemptAt:null, outcome:null, problem:null, good:null},
    conversationSize:{attemptAt:null, outcome:null, problem:null, good:null},
    mergeTimes:{repositories:[{project:"Acme Storefront", repository:"storefront", attemptAt:null, outcome:null, problem:null, good:null}]}
  }
}' > "$T/missing/state/reports/state.json"
run_fx nodata "$T/missing" "$T/missing/factory.jsonl" "$T/missing/scores.jsonl"
ok "missing-source run exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/run-nodata.err' ]"
ok "missing-source run gives no-data with null data for every report" "jq -e '.reports | to_entries | length == 3 and all(.[]; .value.state == \"no-data\" and .value.data == null and (.value.message | type) == \"string\")' '$T/log/run-nodata.json' >/dev/null 2>&1"

mkdir -p "$T/unavail/logs/factory.jsonl" "$T/unavail/logs/scores.jsonl"
jq -n '{repositories: {"Acme Storefront": {github: "acme/storefront", slug: "storefront"}}}' > "$T/unavail/intake-policy.json"
mkdir -p "$T/unavail/state/reports"
jq -n --arg at "$STATE_AT" '{
  schemaVersion:1, lastDailyDay:null,
  refresh:{startedAt:$at, finishedAt:$at, trigger:"request", outcome:"failed"},
  reports:{
    tokens:{attemptAt:$at, outcome:"failed", problem:"report failed", good:null},
    conversationSize:{attemptAt:$at, outcome:"failed", problem:"report failed", good:null},
    mergeTimes:{problem:"policy could not be read", repositories:[{project:"Acme Storefront", repository:"storefront", attemptAt:$at, outcome:"failed", problem:"report failed", good:null}]}
  }
}' > "$T/unavail/state/reports/state.json"
run_fx unavailable "$T/unavail" "$T/unavail/logs/factory.jsonl" "$T/unavail/logs/scores.jsonl"
ok "unreadable-source run exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/run-unavailable.err' ]"
ok "unreadable-source run gives unavailable with null data for every report" "jq -e '.reports | to_entries | length == 3 and all(.[]; .value.state == \"unavailable\" and .value.data == null and .value.message == \"report unavailable\")' '$T/log/run-unavailable.json' >/dev/null 2>&1"

mkdir -p "$T/nobin"
cp "$REPORTS" "$T/nobin/reports.sh"
chmod +x "$T/nobin/reports.sh"
run_fx notinstalled "$FX" "$FX/logs/factory.jsonl" "$FX/logs/scores.jsonl" "$T/nobin/reports.sh"
ok "copied script without siblings exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/run-notinstalled.err' ]"
ok "copied script without siblings gives not-installed with null data for every report" "jq -e '.reports | to_entries | length == 3 and all(.[]; .value.state == \"not-installed\" and .value.data == null and .value.message == \"report script not installed\")' '$T/log/run-notinstalled.json' >/dev/null 2>&1"

ok "no gh, glab, orca, git or curl call was made" "[ ! -s '$STUB_LOG' ]"

for run in ok nodata unavailable notinstalled; do
  jq -c -f "$T/shape.jq" "$T/log/run-$run.json" > "$T/shape-$run.json" 2>/dev/null || printf '{"types":{},"keysets":{}}\n' > "$T/shape-$run.json"
done
if ! jq -s '
  reduce .[] as $d ({types: {}, keysets: {}};
    .types = (reduce ($d.types | to_entries[]) as $e (.types;
      .[$e.key] = (((.[$e.key] // []) + $e.value) | unique | sort)))
    | .keysets = (reduce ($d.keysets | to_entries[]) as $e (.keysets;
      .[$e.key] = (((.[$e.key] // []) + $e.value) | unique))))
' "$T/shape-ok.json" "$T/shape-nodata.json" "$T/shape-unavailable.json" "$T/shape-notinstalled.json" > "$T/ref-shape.json" 2>/dev/null; then
  printf '{"types":{},"keysets":{}}\n' > "$T/ref-shape.json"
fi

echo "--- 2. reference self-check and documented nullable paths"
ref_problems=$(check_reference "$T/ref-shape.json")
if [ -z "$ref_problems" ]; then
  ok "reference self-check: every object path has one key list and every path has a non-null type" "true"
else
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    printf 'FAIL  %s\n' "$line"
    fail=$((fail+1))
  done <<EOF
$ref_problems
EOF
fi
ok "nullable path list comes from the field tables in REPORTS-JSON.md" "jq -e 'index(\"reports.workers.message\") != null and index(\"reports.workers.data\") != null and index(\"reports.workers.data.workersPerMergedPullRequest\") != null and index(\"reports.mergedPullRequests.data.byDay[].merged\") != null and index(\"reports.scores.data.lowScoreReasons[].reason\") != null and index(\"slowReports.tokens.message\") != null and index(\"slowReports.tokens.calculatedAt\") != null and index(\"slowReports.tokens.data\") != null and index(\"slowReports.tokens.data.cost.totalUsd\") != null and index(\"slowReports.conversationSize.problem\") != null and index(\"slowReports.conversationSize.data.workers.largest\") != null and index(\"slowReports.mergeTimes.repositories[].period\") != null and index(\"slowReports.mergeTimes.repositories[].data.updatesFromMain.mean\") != null and index(\"history.factory[].tokens\") != null and index(\"history.repositories[].mergeTimes\") != null and index(\"schemaVersion\") == null and index(\"reports.workers.state\") == null' '$T/nullable-paths.json' >/dev/null 2>&1"

jq '.keysets["reports.workers.data"] = [["byStage","extra","merged"],["byStage","merged"]]' "$T/ref-shape.json" > "$T/bad-ref-keys.json"
bad_ref=$(check_reference "$T/bad-ref-keys.json")
if [ -n "$bad_ref" ] && printf '%s\n' "$bad_ref" | grep -q 'keysets at reports.workers.data'; then
  ok "reference self-check detects two key lists at one object path" "true"
else
  ok "reference self-check detects two key lists at one object path" "false"
fi
jq '.types["reports.workers.state"] = ["null"]' "$T/ref-shape.json" > "$T/bad-ref-null.json"
bad_ref=$(check_reference "$T/bad-ref-null.json")
if [ -n "$bad_ref" ] && printf '%s\n' "$bad_ref" | grep -q 'null in every run'; then
  ok "reference self-check detects a path that is null in every run" "true"
else
  ok "reference self-check detects a path that is null in every run" "false"
fi

echo "--- 3. every example compared with the reference shape"
expected_names=(ok.json no-data.json unavailable.json not-installed.json mixed.json)
count=$(ls -1 "$EX"/*.json 2>/dev/null | wc -l | tr -d ' ')
ok "exactly five example files exist" "[ '$count' = 5 ]"
for base in "${expected_names[@]}"; do
  ok "example $base exists" "[ -f '$EX/$base' ]"
  ok "doc links reports-examples/$base" "grep -Fq 'docs/reports-examples/$base' '$DOC'"
done
shopt -s nullglob
examples=("$EX"/*.json)
shopt -u nullglob
for f in "${examples[@]}"; do
  base=${f##*/}
  if compare_example "$f" > "$T/cmp.out" 2>&1; then
    if [ -s "$T/cmp.out" ]; then
      ok "$base matches the reference shape" "false"
      sed 's/^/      /' "$T/cmp.out"
    else
      ok "$base matches the reference shape" "true"
    fi
  else
    ok "$base matches the reference shape" "false"
    sed 's/^/      /' "$T/cmp.out"
  fi
  ok "$base has data null exactly when state is not ok" "jq -e '(.reports | to_entries | all(.[]; if .value.state == \"ok\" then (.value.data | type) == \"object\" else .value.data == null end))' '$f' >/dev/null 2>&1"
  ok "$base has message null exactly when state is ok" "jq -e '(.reports | to_entries | all(.[]; if .value.state == \"ok\" then .value.message == null else (.value.message | type) == \"string\" end))' '$f' >/dev/null 2>&1"
  ok "$base merge lists sum to total when the merged report is ok" "jq -e 'if .reports.mergedPullRequests.state == \"ok\" then (([.reports.mergedPullRequests.data.byDay[].merged // 0] | add) == .reports.mergedPullRequests.data.total and ([.reports.mergedPullRequests.data.byRepository[].merged] | add) == .reports.mergedPullRequests.data.total) else true end' '$f' >/dev/null 2>&1"
done
ok "mixed.json has scores unavailable and the other two reports ok" "jq -e '.reports.scores.state == \"unavailable\" and .reports.scores.data == null and .reports.workers.state == \"ok\" and .reports.mergedPullRequests.state == \"ok\"' '$EX/mixed.json' >/dev/null 2>&1"

echo "--- 4. self-test of the comparison on mutated copies"
BASE_EXAMPLE="$EX/ok.json"
if [ ! -r "$BASE_EXAMPLE" ]; then
  ok "ok.json is readable for the comparison self-test" "false"
else
  selftest_fail() { # NAME JQ_FILTER PATH_GREP
    local name=$1 filter=$2 path_pat=$3 f="$T/selftest.json"
    if ! jq "$filter" "$BASE_EXAMPLE" > "$f" 2>/dev/null; then
      ok "self-test: $name fails" "false"
      return
    fi
    if compare_example "$f" > "$T/selftest.out" 2>&1; then
      ok "self-test: $name fails" "false"
    else
      if [ -s "$T/selftest.out" ] && grep -q "$path_pat" "$T/selftest.out"; then
        ok "self-test: $name fails naming the path" "true"
      else
        ok "self-test: $name fails naming the path" "false"
      fi
    fi
  }
  selftest_pass() { # NAME JQ_FILTER
    local name=$1 filter=$2 f="$T/selftest.json"
    if ! jq "$filter" "$BASE_EXAMPLE" > "$f" 2>/dev/null; then
      ok "self-test: $name passes" "false"
      return
    fi
    if compare_example "$f" > "$T/selftest.out" 2>&1 && [ ! -s "$T/selftest.out" ]; then
      ok "self-test: $name passes" "true"
    else
      ok "self-test: $name passes" "false"
      sed 's/^/      /' "$T/selftest.out" 2>/dev/null
    fi
  }
  selftest_fail "an array root" '[]' '^selftest\.json: root must be a JSON object, got array$'
  selftest_fail "a null root" 'null' '^selftest\.json: root must be a JSON object, got null$'
  selftest_fail "a scalar root" '42' '^selftest\.json: root must be a JSON object, got number$'
  selftest_fail "an empty file" 'empty' '^selftest\.json: expected exactly one JSON document, found 0$'
  selftest_fail "two JSON documents" '., .' '^selftest\.json: expected exactly one JSON document, found 2$'
  selftest_fail "a field deleted from one stage row" 'del(.reports.workers.data.byStage[0].stage)' 'reports\.workers\.data\.byStage\[\]'
  selftest_fail "an undocumented field added to one stage row" '.reports.workers.data.byStage[0].extra = "x"' 'extra'
  selftest_fail "an undocumented field added at the top level" '.extra = "x"' '<root>'
  selftest_fail "a string field changed to a number" '.reports.workers.data.workersStarted = "12"' 'reports\.workers\.data\.workersStarted'
  selftest_fail "a field deleted from a report" 'del(.reports.workers.message)' 'reports\.workers'
  selftest_fail "an undocumented null in workersStarted" '.reports.workers.data.workersStarted = null' 'reports\.workers\.data\.workersStarted'
  selftest_fail "an undocumented null in state" '.reports.workers.state = null' 'reports\.workers\.state'
  selftest_pass "only values changed" '.reports.workers.data.workersStarted = 99 | .reports.mergedPullRequests.data.byDay[0].day = "2026-01-01" | .generatedAt = "2026-01-02T03:04:05Z"'
  selftest_pass "a documented nullable value set to null" '.reports.workers.data.workersPerMergedPullRequest = null | .reports.mergedPullRequests.data.byDay[0].merged = null | .reports.scores.data.lowScoreReasons[0].reason = null'
  selftest_pass "a documented nullable field given a non-null value of its documented type" '.reports.scores.data.judges[0].judgeModel = "acme/judge-z"'
fi

if [ -s "$STUB_LOG" ]; then
  ok "no stub call was made during the whole suite" "false"
  sed 's/^/      /' "$STUB_LOG"
else
  ok "no stub call was made during the whole suite" "true"
fi

echo
echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
