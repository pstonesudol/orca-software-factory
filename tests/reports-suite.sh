#!/bin/bash
# tests/reports-suite.sh [REPO_DIR]
# Tests bin/reports.sh show --json --days 7|30: argument handling, every report state,
# empty periods, broken log lines, numbers matching the two existing scripts, cleaning
# of secrets and paths, read-only behavior, copied path functions, the time limit and the
# answer size limit. Uses a fake HOME, stubs on PATH that log calls, and temporary files
# under one test directory. Never touches real ~/.orca, Linear, a forge or the network.
set -uo pipefail
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/portable.sh" || exit 2
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-reports-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/log"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
REPORTS="$D/bin/reports.sh"
BASH_BIN=$(command -v bash)
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

for stub in gh glab orca git curl; do
  cat > "$T/stub/$stub" <<STUB
#!/bin/bash
echo "UNEXPECTED $stub \$*" >> "\$STUB_LOG"
exit 99
STUB
  chmod +x "$T/stub/$stub"
done
export STUB_LOG="$T/log/calls"
: > "$STUB_LOG"

REP() { # N [CHAR]
  local n=$1 c=${2:-a}
  printf "%${n}s" | tr ' ' "$c"
}

# Good invented fixture used by most tests.
GOOD="$T/good"
mkdir -p "$GOOD/logs"
jq -n '{
  enabled: true,
  repositories: {
    "Acme Storefront": {github: "acme/storefront", slug: "storefront"},
    "Acme Billing": {github: "acme/billing", slug: "billing"}
  }
}' > "$GOOD/intake-policy.json"
NOW=$(utc_ago 0 M)
T30=$(utc_ago 30 M)
T25=$(utc_ago 25 M)
T20=$(utc_ago 20 M)
T15=$(utc_ago 15 M)
T12=$(utc_ago 12 M)
T10=$(utc_ago 10 M)
T8=$(utc_ago 8 M)
T5=$(utc_ago 5 M)
GOOD_LOG="$GOOD/logs/factory.jsonl"
GOOD_SCORES="$GOOD/logs/scores.jsonl"
{
  printf '{"time":"%s","project":"Acme Storefront","issue":"ENG-101","stage":"dev","event":"worker_start","model":"acme/dev-a","dispatch":"d1"}\n' "$T30"
  printf '{"time":"%s","project":"Acme Storefront","issue":"ENG-101","stage":"review","event":"worker_start","model":"acme/model-b","dispatch":"d2"}\n' "$T25"
  printf '{"time":"%s","project":"Acme Storefront","issue":"ENG-101","stage":"merge","event":"merged","pr":101}\n' "$T20"
  printf '{"time":"%s","project":"Acme Billing","issue":"ENG-102","stage":"dev","event":"worker_start","model":"acme/dev-b","dispatch":"d3"}\n' "$T15"
  printf '{"time":"%s","project":"Acme Billing","issue":"ENG-102","stage":"merge","event":"merged","pr":102}\n' "$T10"
  printf '{"time":"%s","project":"Acme Storefront","issue":"ENG-103","stage":"dev","event":"worker_start","model":"acme/dev-a","dispatch":"d4"}\n' "$T20"
} > "$GOOD_LOG"
{
  printf '{"ts":"%s","repo":"acme/storefront","pr":101,"scorer":"scope-adherence","judge_model":"acme/judge-a","builder_model":"acme/dev-a","label":"weak","score":2,"evidence":"Scope is wider than the issue."}\n' "$T25"
  printf '{"ts":"%s","repo":"acme/storefront","pr":102,"scorer":"test-and-migration-quality","judge_model":"acme/judge-a","builder_model":"acme/dev-b","label":"fail","score":1,"evidence":"Tests are missing for the new branch."}\n' "$T20"
  printf '{"ts":"%s","repo":"acme/billing","pr":103,"scorer":"scope-adherence","judge_model":"acme/judge-a","builder_model":"acme/dev-a","label":"good","score":4,"evidence":""}\n' "$T15"
  printf '{"ts":"%s","repo":"acme/billing","pr":104,"scorer":"scope-adherence","judge_model":"acme/judge-a","builder_model":"acme/dev-a","label":"excellent","score":5,"evidence":""}\n' "$T12"
  printf '{"ts":"%s","repo":"acme/billing","pr":105,"scorer":"scope-adherence","judge_model":"acme/judge-a","builder_model":"acme/dev-a","label":"invalid","score":2,"evidence":""}\n' "$T8"
  printf '{"ts":"%s","repo":"acme/billing","pr":106,"scorer":"scope-adherence","judge_model":"acme/judge-a","builder_model":"acme/dev-a","label":"good","no_review":true,"score":4,"evidence":""}\n' "$T5"
} > "$GOOD_SCORES"

FACTORY_SF="$GOOD" FACTORY_LOG="$GOOD_LOG" FACTORY_POLICY="$GOOD/intake-policy.json" \
  bash "$D/bin/worker-report.sh" --json --no-usage --days 7 > "$T/direct-w.json"
FACTORY_SF="$GOOD" FACTORY_SCORES="$GOOD_SCORES" \
  bash "$D/bin/score-summary.sh" --json --days 7 > "$T/direct-s.json"

run_dir() { # DIR SF LOG SCORES [DAYS]
  local dir=$1 sf=$2 log=$3 scores=$4 days=${5:-7}
  FACTORY_SF="$sf" FACTORY_LOG="$log" FACTORY_SCORES="$scores" \
    "$dir" show --json --days "$days" > "$T/out.json" 2> "$T/err"
  RC=$?
}

check_states() { # NAME EXPECT_WORKERS EXPECT_MERGED EXPECT_SCORES
  local name=$1 ew=$2 em=$3 es=$4
  ok "$name exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/err' ]"
  ok "$name states are $ew/$em/$es" "jq -e --arg w '$ew' --arg m '$em' --arg s '$es' '.reports.workers.state == \$w and .reports.mergedPullRequests.state == \$m and .reports.scores.state == \$s' '$T/out.json' >/dev/null 2>&1"
  ok "$name data is an object only for ok and null otherwise" "jq -e '.reports | to_entries | all(.[]; if .value.state == \"ok\" then (.value.data | type) == \"object\" else .value.data == null end)' '$T/out.json' >/dev/null 2>&1"
}

make_bin() { # DIR SCRIPT...
  local dir=$1
  shift
  mkdir -p "$dir"
  cp "$REPORTS" "$dir/reports.sh"
  chmod +x "$dir/reports.sh"
  local s
  for s in "$@"; do
    cp "$D/bin/$s" "$dir/$s"
    chmod +x "$dir/$s"
  done
}

echo "--- 1. arguments"
run_dir "$REPORTS" "$GOOD" "$GOOD_LOG" "$GOOD_SCORES" 7
check_states "valid show --json --days 7" ok ok ok
ok "days 7 keeps days 7 and schemaVersion 1 with the new top-level keys" "jq -e '.schemaVersion == 1 and .days == 7 and (keys == [\"days\",\"generatedAt\",\"history\",\"refresh\",\"reports\",\"schemaVersion\",\"slowReports\"])' '$T/out.json' >/dev/null 2>&1"
ok "new top-level fields have their documented types without stored state" "jq -e '.refresh.running == false and .refresh.outcome == null and .slowReports.tokens.state == \"no-data\" and .slowReports.conversationSize.state == \"no-data\" and (.slowReports.mergeTimes.repositories | type) == \"array\" and (.history.factory | length) == 7 and (.history.repositories | length) == 0' '$T/out.json' >/dev/null 2>&1"
run_dir "$REPORTS" "$GOOD" "$GOOD_LOG" "$GOOD_SCORES" 30
check_states "valid show --json --days 30" ok ok ok
ok "days 30 keeps days 30" "jq -e '.days == 30' '$T/out.json' >/dev/null 2>&1"
FACTORY_SF="$GOOD" FACTORY_LOG="$GOOD_LOG" FACTORY_SCORES="$GOOD_SCORES" "$REPORTS" show --days 7 --json > "$T/out.json" 2> "$T/err"; RC=$?
check_states "valid show --days 7 --json" ok ok ok
FACTORY_SF="$GOOD" FACTORY_LOG="$GOOD_LOG" FACTORY_SCORES="$GOOD_SCORES" "$REPORTS" show --days 30 --json > "$T/out.json" 2> "$T/err"; RC=$?
check_states "valid show --days 30 --json" ok ok ok

refuse() { # NAME ARGS...
  local name=$1
  shift
  local out rc
  out=$(FACTORY_SF="$GOOD" FACTORY_LOG="$GOOD_LOG" FACTORY_SCORES="$GOOD_SCORES" "$REPORTS" "$@" 2> "$T/refuse.err")
  rc=$?
  ok "refuses $name with exit 2, empty stdout and a message" "[ $rc = 2 ] && [ -z \"\$out\" ] && [ -s '$T/refuse.err' ]"
}
refuse "no arguments"
refuse "show without flags" show
refuse "missing show" --json --days 7
refuse "missing --days" show --json
refuse "missing --json" show --days 7
refuse "another period" show --json --days 14
refuse "period zero" show --json --days 0
refuse "period text" show --json --days seven
refuse "empty period value" show --json --days ""
refuse "missing period value" show --json --days
refuse "repeated --json" show --json --json --days 7
refuse "repeated --days" show --json --days 7 --days 7
refuse "repeated --days 30" show --days 7 --days 30 --json
refuse "equals period syntax" show --json --days=7
refuse "extra argument" show --json --days 7 extra
refuse "sf flag" show --json --days 7 --sf "$GOOD"
refuse "help flag" show --json --days 7 -h
refuse "show twice" show show --json --days 7

if [ -n "$(command -v jq)" ]; then
  mkdir -p "$T/nojq"
  out=$(PATH="$T/nojq" FACTORY_REPORTS_EXTRA_PATH="" "$BASH_BIN" "$REPORTS" show --json --days 7 2> "$T/nojq.err")
  rc=$?
  if [ "$rc" = 1 ] && [ -z "$out" ] && [ -s "$T/nojq.err" ]; then
    ok "missing jq exits 1 with empty stdout" "true"
  else
    ok "missing jq exits 1 with empty stdout" "false"
  fi
fi
if command -v perl >/dev/null 2>&1; then
  mkdir -p "$T/minpath"
  for tool in bash cat date jq tr wc; do
    p=$(command -v "$tool" 2>/dev/null || true)
    [ -n "$p" ] && ln -sf "$p" "$T/minpath/$tool"
  done
  FACTORY_SF="$GOOD" FACTORY_LOG="$GOOD_LOG" FACTORY_SCORES="$GOOD_SCORES" FACTORY_REPORTS_EXTRA_PATH="" \
    PATH="$T/minpath" "$REPORTS" show --json --days 7 > "$T/out.json" 2> "$T/noperl.err"; RC=$?
  ok "missing perl still prints the answer" "[ $RC = 0 ] && [ ! -s '$T/noperl.err' ]"
  check_states "missing perl marks every report unavailable" unavailable unavailable unavailable
fi

echo "--- 2. workers and merged states"
make_bin "$T/bin-w-none" score-summary.sh
run_dir "$T/bin-w-none/reports.sh" "$GOOD" "$GOOD_LOG" "$GOOD_SCORES"
check_states "worker script not installed" not-installed not-installed ok
ok "worker not-installed message" "jq -e '.reports.workers.message == \"report script not installed\" and .reports.mergedPullRequests.message == \"report script not installed\"' '$T/out.json' >/dev/null 2>&1"

make_bin "$T/bin-s-none" worker-report.sh
run_dir "$T/bin-s-none/reports.sh" "$GOOD" "$GOOD_LOG" "$GOOD_SCORES"
check_states "score script not installed" ok ok not-installed
ok "score not-installed message" "jq -e '.reports.scores.message == \"report script not installed\"' '$T/out.json' >/dev/null 2>&1"

MISSING_LOG="$T/no-such-log.jsonl"
run_dir "$REPORTS" "$GOOD" "$MISSING_LOG" "$GOOD_SCORES"
check_states "missing log" no-data no-data ok
ok "missing log message" "jq -e '.reports.workers.message == \"no data\" and .reports.mergedPullRequests.message == \"no data\"' '$T/out.json' >/dev/null 2>&1"
: > "$T/empty-log.jsonl"
run_dir "$REPORTS" "$GOOD" "$T/empty-log.jsonl" "$GOOD_SCORES"
check_states "empty log" no-data no-data ok
mkdir -p "$T/dir-log.jsonl"
run_dir "$REPORTS" "$GOOD" "$T/dir-log.jsonl" "$GOOD_SCORES"
check_states "directory log" unavailable unavailable ok
ln -s "$T/no-target-to-anything" "$T/dangling-log.jsonl"
run_dir "$REPORTS" "$GOOD" "$T/dangling-log.jsonl" "$GOOD_SCORES"
check_states "dangling log link" unavailable unavailable ok
printf 'plain text\n{"cut off\n42\n' > "$T/all-broken-log.jsonl"
run_dir "$REPORTS" "$GOOD" "$T/all-broken-log.jsonl" "$GOOD_SCORES"
check_states "all broken log" unavailable unavailable ok
ok "unavailable message" "jq -e '.reports.workers.message == \"report unavailable\" and .reports.mergedPullRequests.message == \"report unavailable\"' '$T/out.json' >/dev/null 2>&1"
BIG_BROKEN="$T/big-broken-log.jsonl"
awk 'BEGIN { for (i = 0; i < 300000; i++) print "plain text line" }' > "$BIG_BROKEN"
start_ms=$(_now_ms)
run_dir "$REPORTS" "$GOOD" "$BIG_BROKEN" "$GOOD_SCORES"
elapsed_ms=$(( $(_now_ms) - start_ms ))
check_states "huge all broken log" unavailable unavailable ok
# shellcheck disable=SC2034 # elapsed_ms is read inside eval
ok "huge all broken log validation is bounded" "[ $elapsed_ms -le 5000 ]"
if [ "$(id -u)" != 0 ]; then
  cp "$GOOD_LOG" "$T/unreadable-log.jsonl"
  chmod 000 "$T/unreadable-log.jsonl"
  run_dir "$REPORTS" "$GOOD" "$T/unreadable-log.jsonl" "$GOOD_SCORES"
  check_states "unreadable log" unavailable unavailable ok
  chmod 600 "$T/unreadable-log.jsonl"
  mkdir -p "$T/nosearch/logs"
  cp "$GOOD_LOG" "$T/nosearch/logs/factory.jsonl"
  cp "$GOOD_SCORES" "$T/nosearch/logs/scores.jsonl"
  chmod 000 "$T/nosearch/logs"
  run_dir "$REPORTS" "$GOOD" "$T/nosearch/logs/factory.jsonl" "$T/nosearch/logs/scores.jsonl"
  check_states "unsearchable logs folder" unavailable unavailable unavailable
  chmod 700 "$T/nosearch/logs"
fi

make_bin "$T/bin-w-fail" score-summary.sh
printf '#!/bin/bash\nexit 1\n' > "$T/bin-w-fail/worker-report.sh"
run_dir "$T/bin-w-fail/reports.sh" "$GOOD" "$GOOD_LOG" "$GOOD_SCORES"
check_states "failing worker script" unavailable unavailable ok
make_bin "$T/bin-w-shape" score-summary.sh
printf '#!/bin/bash\nprintf "{\\"unexpected\\":true}\\n"\n' > "$T/bin-w-shape/worker-report.sh"
run_dir "$T/bin-w-shape/reports.sh" "$GOOD" "$GOOD_LOG" "$GOOD_SCORES"
check_states "wrong-shaped worker answer" unavailable unavailable ok
make_bin "$T/bin-s-fail" worker-report.sh
printf '#!/bin/bash\nexit 1\n' > "$T/bin-s-fail/score-summary.sh"
run_dir "$T/bin-s-fail/reports.sh" "$GOOD" "$GOOD_LOG" "$GOOD_SCORES"
check_states "failing score script" ok ok unavailable
make_bin "$T/bin-s-shape" worker-report.sh
printf '#!/bin/bash\nprintf "[]\\n"\n' > "$T/bin-s-shape/score-summary.sh"
run_dir "$T/bin-s-shape/reports.sh" "$GOOD" "$GOOD_LOG" "$GOOD_SCORES"
check_states "wrong-shaped score answer" ok ok unavailable

make_bin "$T/bin-w-hang" score-summary.sh
rm -f "$T/worker-child.pid"
printf '#!/bin/bash\nsleep 30 &\necho $! > %s\nsleep 30\n' "$T/worker-child.pid" > "$T/bin-w-hang/worker-report.sh"
start_ms=$(_now_ms)
run_dir "$T/bin-w-hang/reports.sh" "$GOOD" "$GOOD_LOG" "$GOOD_SCORES"
elapsed_ms=$(( $(_now_ms) - start_ms ))
check_states "hanging worker script" unavailable unavailable ok
sleep 0.1
# shellcheck disable=SC2034 # child_dead is read inside eval
if [ -f "$T/worker-child.pid" ] && ! kill -0 "$(cat "$T/worker-child.pid")" 2>/dev/null; then child_dead=1; else child_dead=0; fi
ok "hanging worker script times out and kills its child process" "[ $elapsed_ms -ge 3000 ] && [ $elapsed_ms -le 9000 ] && [ \$child_dead = 1 ]"

make_bin "$T/bin-s-hang" worker-report.sh
rm -f "$T/score-child.pid"
printf '#!/bin/bash\nsleep 30 &\necho $! > %s\nsleep 30\n' "$T/score-child.pid" > "$T/bin-s-hang/score-summary.sh"
start_ms=$(_now_ms)
run_dir "$T/bin-s-hang/reports.sh" "$GOOD" "$GOOD_LOG" "$GOOD_SCORES"
elapsed_ms=$(( $(_now_ms) - start_ms ))
check_states "hanging score script" ok ok unavailable
sleep 0.1
# shellcheck disable=SC2034 # child_dead is read inside eval
if [ -f "$T/score-child.pid" ] && ! kill -0 "$(cat "$T/score-child.pid")" 2>/dev/null; then child_dead=1; else child_dead=0; fi
ok "hanging score script times out and kills its child process" "[ $elapsed_ms -ge 3000 ] && [ $elapsed_ms -le 9000 ] && [ \$child_dead = 1 ]"

make_bin "$T/bin-w-big" score-summary.sh
cat > "$T/bin-w-big/worker-report.sh" <<'STUB'
#!/bin/bash
jq -n --arg cutoff "2026-01-01T00:00:00Z" '{
  days:7, cutoff:$cutoff, workers_total:1, merged_prs:0, merged_tickets:0, workers_on_merged:0,
  workers_per_merged:null, tickets:[], unmerged_workers:1,
  by_stage:([range(0;5000) | {stage:("stage-"+("x"*80)+"-"+tostring), workers:1}]),
  fix_rounds:{total:0,by_cause:{},not_recorded:0}, cost:{reported_lines:0,total:null}, usage:null,
  log_first_time:$cutoff, log_lines:1, policy_read:false,
  merged_by_day:[{day:"2026-01-01",merged:0,partial:true}], merged_by_repository:[]
}'
STUB
chmod +x "$T/bin-w-big/worker-report.sh"
run_dir "$T/bin-w-big/reports.sh" "$GOOD" "$GOOD_LOG" "$GOOD_SCORES"
check_states "oversized workers data" unavailable ok ok
ok "oversized workers data is null and the other reports stay ok" "jq -e '.reports.workers.data == null and .reports.workers.message == \"report unavailable\" and (.reports.mergedPullRequests.data | type) == \"object\"' '$T/out.json' >/dev/null 2>&1"

echo "--- 3. score states"
MISSING_SCORES="$T/no-such-scores.jsonl"
run_dir "$REPORTS" "$GOOD" "$GOOD_LOG" "$MISSING_SCORES"
check_states "missing scores" ok ok no-data
: > "$T/empty-scores.jsonl"
run_dir "$REPORTS" "$GOOD" "$GOOD_LOG" "$T/empty-scores.jsonl"
check_states "empty scores" ok ok no-data
mkdir -p "$T/dir-scores.jsonl"
run_dir "$REPORTS" "$GOOD" "$GOOD_LOG" "$T/dir-scores.jsonl"
check_states "directory scores" ok ok unavailable
ln -s "$T/no-target-to-scores" "$T/dangling-scores.jsonl"
run_dir "$REPORTS" "$GOOD" "$GOOD_LOG" "$T/dangling-scores.jsonl"
check_states "dangling scores link" ok ok unavailable
printf 'plain text\n{"cut off\n42\n' > "$T/all-broken-scores.jsonl"
run_dir "$REPORTS" "$GOOD" "$GOOD_LOG" "$T/all-broken-scores.jsonl"
check_states "all broken scores" ok ok unavailable
if [ "$(id -u)" != 0 ]; then
  cp "$GOOD_SCORES" "$T/unreadable-scores.jsonl"
  chmod 000 "$T/unreadable-scores.jsonl"
  run_dir "$REPORTS" "$GOOD" "$GOOD_LOG" "$T/unreadable-scores.jsonl"
  check_states "unreadable scores" ok ok unavailable
  chmod 600 "$T/unreadable-scores.jsonl"
fi

echo "--- 4. numbers match the two existing scripts"
run_dir "$REPORTS" "$GOOD" "$GOOD_LOG" "$GOOD_SCORES"
check_states "direct comparison fixture" ok ok ok
ok "workers report numbers equal worker-report.sh direct output" "jq -e --slurpfile w '$T/direct-w.json' '.reports.workers.data == {workersStarted:\$w[0].workers_total, workersOnMerged:\$w[0].workers_on_merged, mergedPullRequests:\$w[0].merged_prs, mergedTickets:\$w[0].merged_tickets, workersPerMergedPullRequest:\$w[0].workers_per_merged, byStage:[\$w[0].by_stage[]|{stage:.stage,workers:.workers}]}' '$T/out.json' >/dev/null 2>&1"
ok "merged report numbers equal worker-report.sh direct output" "jq -e --slurpfile w '$T/direct-w.json' '.reports.mergedPullRequests.data == {total:\$w[0].merged_prs, logStartedAt:\$w[0].log_first_time, policyRead:\$w[0].policy_read, byDay:\$w[0].merged_by_day, byRepository:\$w[0].merged_by_repository}' '$T/out.json' >/dev/null 2>&1"
ok "scores report numbers equal score-summary.sh direct output" "jq -e --slurpfile s '$T/direct-s.json' '.reports.scores.data == {totalEntries:\$s[0].total_entries, validTotal:\$s[0].valid_total, failed:\$s[0].data_quality.failed, noReview:\$s[0].data_quality.no_review, judges:[\$s[0].judges[]|{judgeModel:.judge_model,scorer:.scorer,total:.total,excellent:.excellent,good:.good,weak:.weak,fail:.fail,low:.low,lowShare:.low_share}], developerModels:[\$s[0].developer_models[]|{model:.builder_model,total:.total,excellent:.excellent,good:.good,weak:.weak,fail:.fail,low:.low,lowShare:.low_share}], lowScoreReasons:[\$s[0].common_reasons[]|{reason:.reason,count:.count,shortened:false}]}' '$T/out.json' >/dev/null 2>&1"

echo "--- 5. empty periods, active log without merges and broken lines"
OLD=$T/old-log.jsonl
printf '{"time":"2000-01-01T00:00:00Z","project":"Acme Storefront","issue":"ENG-OLD","stage":"dev","event":"worker_start"}\n' > "$OLD"
run_dir "$REPORTS" "$GOOD" "$OLD" "$GOOD_SCORES"
check_states "log with only old lines" no-data no-data ok
OLDSCORES=$T/old-scores.jsonl
printf '{"ts":"2000-01-01T00:00:00Z","repo":"acme/storefront","pr":1,"scorer":"scope-adherence","judge_model":"acme/judge-a","builder_model":"acme/dev-a","label":"weak","score":2,"evidence":"old reason"}\n' > "$OLDSCORES"
run_dir "$REPORTS" "$GOOD" "$GOOD_LOG" "$OLDSCORES"
check_states "scores with only old lines" ok ok no-data
NO_MERGE=$T/no-merge.jsonl
printf '{"time":"%s","project":"Acme Storefront","issue":"ENG-201","stage":"dev","event":"worker_start","model":"acme/dev-a","dispatch":"d201"}\n' "$NOW" > "$NO_MERGE"
run_dir "$REPORTS" "$GOOD" "$NO_MERGE" "$GOOD_SCORES"
check_states "active log without merges" ok ok ok
ok "active log without merges is ok with real zeros and a null ratio" "jq -e '.reports.workers.data.workersStarted == 1 and .reports.workers.data.mergedPullRequests == 0 and .reports.workers.data.workersPerMergedPullRequest == null and .reports.workers.data.workersOnMerged == 0 and .reports.workers.data.mergedTickets == 0 and .reports.mergedPullRequests.data.total == 0 and .reports.mergedPullRequests.data.byRepository == []' '$T/out.json' >/dev/null 2>&1"
BROKEN_BETWEEN=$T/broken-between.jsonl
{
  printf 'plain text line\n'
  cat "$GOOD_LOG"
  printf '{"cut off\n'
  printf '42\n'
} > "$BROKEN_BETWEEN"
run_dir "$REPORTS" "$GOOD" "$BROKEN_BETWEEN" "$GOOD_SCORES"
check_states "broken lines between good lines" ok ok ok
ok "broken lines between good lines keep the good counts" "jq -e --slurpfile w '$T/direct-w.json' '.reports.workers.data.workersStarted == \$w[0].workers_total and .reports.workers.data.mergedPullRequests == \$w[0].merged_prs and .reports.mergedPullRequests.data.total == \$w[0].merged_prs' '$T/out.json' >/dev/null 2>&1"
ALL_FAIL=$T/all-fail-scores.jsonl
printf '{"ts":"%s","repo":"acme/storefront","pr":301,"scorer":"scope-adherence","judge_model":"acme/judge-a","label":"invalid","score":2,"evidence":""}\n' "$NOW" > "$ALL_FAIL"
printf '{"ts":"%s","repo":"acme/storefront","pr":302,"scorer":"scope-adherence","judge_model":"acme/judge-a","label":"good","score":null,"evidence":""}\n' "$NOW" >> "$ALL_FAIL"
run_dir "$REPORTS" "$GOOD" "$GOOD_LOG" "$ALL_FAIL"
check_states "scores where every entry failed" ok ok ok
ok "all-failed scores are ok with empty lists and the failed count" "jq -e '.reports.scores.data.failed == 2 and .reports.scores.data.validTotal == 0 and .reports.scores.data.judges == [] and .reports.scores.data.developerModels == [] and .reports.scores.data.lowScoreReasons == []' '$T/out.json' >/dev/null 2>&1"

echo "--- 6. cleaning of secrets and paths"
CLEAN="$T/clean"
mkdir -p "$CLEAN/logs"
jq -n '{repositories: {"Acme Storefront": {github: "acme/storefront", slug: "storefront"}}}' > "$CLEAN/intake-policy.json"
CLEAN_LOG="$CLEAN/logs/factory.jsonl"; CLEAN_SCORES="$CLEAN/logs/scores.jsonl"
GH="ghp_$(REP 24)"
GP="github_pat_$(REP 24)"
XOX="xoxb-$(REP 12)"
LIN="lin_api_$(REP 16)"
LINO="lin_oauth_$(REP 16)"
SK="sk-$(REP 20)"
AKIA="AKIA$(REP 16 A)"
AIZA="AIza$(REP 30)"
JWT="eyJ$(REP 16).$(REP 11).$(REP 6)"
BEARER="Bearer $(REP 20)"
KEY=$(printf '%s\n%s\n%s' '-----BEGIN RSA PRIVATE KEY-----' 'SECRETBODY' '-----END RSA PRIVATE KEY-----')
URL='https://user:pass@example.com/path'
KV='token=abc123secret password:hunter2 secret=foo-bar api_key:keyplanted'
P_USERS='/Users/alice/My Projects/app.txt'
P_HOME="$HOME/fakehome-secret/file.txt"
P_TMP='/tmp/planted-tmp/file.txt'
# shellcheck disable=SC2088 # literal tilde path is planted on purpose
P_TILDE='~/planted-tilde/file.txt'
P_DOLLAR='$HOME/planted-literal/file.txt'
JSONKV="{\"token\": \"plantB2\"} {\"password\":\"plantC3\"} 'api_key': 'plantI9'"
AWSKV='AWS_SECRET_ACCESS_KEY=plantAWS'
FLAGKV='--token plantFlag'
AUTHKV='Authorization: Basic cGxhbnRCYXNpYw=='
P_DATA='/data/planted-data/file.txt'
P_WIN='C:\Users\planted-win\file.txt'
P_REL='../../Users/planted-rel/file.txt'
LONGSTAGE="longstage-$(REP 150)"
add_stage() {
  local i=$1 s=$2
  jq -cn --arg t "$NOW" --arg s "$s" --arg i "ENG-C$i" --arg d "clean-d$i" \
    '{time:$t,project:"Acme Storefront",issue:$i,stage:$s,event:"worker_start",model:"m1",dispatch:$d}' >> "$CLEAN_LOG"
}
add_stage 1 "s1 $GH"
add_stage 2 "s2 $GP"
add_stage 3 "s3 $XOX"
add_stage 4 "s4 $LIN"
add_stage 5 "s5 $LINO"
add_stage 6 "s6 $SK"
add_stage 7 "s7 $AKIA"
add_stage 8 "s8 $AIZA"
add_stage 9 "s9 $JWT"
add_stage 10 "s10 $BEARER"
add_stage 11 "s11 $KEY"
add_stage 12 "s12 $URL"
add_stage 13 "s13 $KV"
add_stage 14 "s14 $P_USERS"
add_stage 15 "s15 $P_HOME"
add_stage 16 "s16 $P_TMP"
add_stage 17 "s17 $P_TILDE"
add_stage 18 "s18 $P_DOLLAR"
add_stage 19 "$LONGSTAGE"
jq -cn --arg t "$NOW" --arg p "Merged $GH $P_USERS" \
  '{time:$t,project:$p,issue:"ENG-M1",stage:"merge",event:"merged",pr:9001}' >> "$CLEAN_LOG"
LONGREASON="$(REP 250 x)"
CAPREASON="$(REP 195 y) $GH"
add_score() {
  local pr=$1 judge=$2 scorer=$3 builder=$4 label=$5 score=$6 evidence=$7
  jq -cn --arg t "$NOW" --arg j "$judge" --arg sc "$scorer" --arg b "$builder" --arg l "$label" \
    --argjson s "$score" --arg e "$evidence" --argjson p "$pr" \
    '{ts:$t,repo:"acme/storefront",pr:$p,scorer:$sc,judge_model:$j,builder_model:$b,label:$l,score:$s,evidence:$e}' >> "$CLEAN_SCORES"
}
add_score 1 "judge $XOX $P_TMP" "scope-adherence" "acme/dev-a" weak 2 "all secrets $GH $GP $XOX $LIN $LINO $SK $AKIA $AIZA $JWT $BEARER"
add_score 2 "acme/judge-clean" "test-and-migration-quality $SK" "acme/dev-b $P_HOME" weak 2 "keys $URL $KV $KEY"
add_score 3 "acme/judge-clean" "scope-adherence" "model $LIN $P_TMP" weak 2 "paths $P_USERS $P_HOME $P_TMP $P_TILDE $P_DOLLAR"
add_score 4 "acme/judge-clean" "scope-adherence" "acme/dev-a" weak 2 "$CAPREASON"
add_score 5 "acme/judge-clean" "scope-adherence" "acme/dev-a" weak 2 "$LONGREASON"
add_score 6 "acme/judge-clean" "scope-adherence" "acme/dev-a" weak 2 "$P_USERS"
add_score 7 "acme/judge-clean" "scope-adherence" "acme/dev-a" weak 2 "$JSONKV $AWSKV $FLAGKV $AUTHKV $P_DATA $P_WIN $P_REL"
run_dir "$REPORTS" "$CLEAN" "$CLEAN_LOG" "$CLEAN_SCORES"
check_states "cleaning fixture" ok ok ok
cp "$T/out.json" "$T/clean-out.json"
ok "cleaned answer contains [removed]" "grep -Fq '[removed]' '$T/clean-out.json'"
ok "JSON-quoted secrets, flag values, auth headers and extra paths are removed" "! grep -Eq 'plantB2|plantC3|plantI9|plantAWS|plantFlag|cGxhbnRCYXNpYw==|planted-data|planted-win|planted-rel' '$T/clean-out.json'"
# shellcheck disable=SC2034 # missing_secret is read inside eval
missing_secret=0
for secret in "$GH" "$GP" "$XOX" "$LIN" "$LINO" "$SK" "$AKIA" "$AIZA" "$JWT" "$BEARER" 'SECRETBODY' '-----BEGIN' '-----END' 'user:pass' 'abc123secret' 'hunter2' 'foo-bar' 'keyplanted' 'plantB2' 'plantC3' 'plantI9' 'plantAWS' 'plantFlag' 'cGxhbnRCYXNpYw=='; do
  # shellcheck disable=SC2034 # missing_secret is read inside eval
  if grep -Fq -- "$secret" "$T/clean-out.json"; then missing_secret=1; echo "      leaked secret: $secret"; fi
done
ok "cleaned answer has no planted secret" "[ \$missing_secret = 0 ]"
# shellcheck disable=SC2034 # path_leak is read inside eval
path_leak=0
for p in '/Users/' "$HOME" '/tmp/' 'planted-tilde' 'planted-literal' 'only-path' 'My Projects' 'planted-data' 'planted-win' 'planted-rel'; do
  # shellcheck disable=SC2034 # path_leak is read inside eval
  if grep -Fq -- "$p" "$T/clean-out.json"; then path_leak=1; echo "      leaked path piece: $p"; fi
done
ok "cleaned answer has no local or home path" "[ \$path_leak = 0 ]"
ok "names are capped at 100 characters" "jq -e '([.reports.workers.data.byStage[].stage | select(. != null) | length] | max) == 100 and ([.reports.mergedPullRequests.data.byRepository[].project | select(. != null) | length] | max) <= 100 and ([.reports.scores.data.judges[].judgeModel | select(. != null) | length] | max) <= 100 and ([.reports.scores.data.judges[].scorer | select(. != null) | length] | max) <= 100 and ([.reports.scores.data.developerModels[].model | select(. != null) | length] | max) <= 100' '$T/clean-out.json' >/dev/null 2>&1"
ok "reasons are capped at 200 characters and shortened is set" "jq -e '([.reports.scores.data.lowScoreReasons[].reason | select(. != null) | length] | max) == 200 and ([.reports.scores.data.lowScoreReasons[] | select(.shortened == true)] | length) >= 2' '$T/clean-out.json' >/dev/null 2>&1"
ok "a reason that is empty after cleaning becomes null and keeps its count" "jq -e '(.reports.scores.data.lowScoreReasons | map(select(.reason == null and .count == 1)) | length) >= 1' '$T/clean-out.json' >/dev/null 2>&1"

echo "--- 6b. review round one cleaning cases"
REG_SCORES="$CLEAN/logs/reg-scores.jsonl"
reg_score() {
  local pr=$1 evidence=$2
  jq -cn --arg t "$NOW" --arg e "$evidence" --argjson p "$pr" \
    '{ts:$t,repo:"acme/storefront",pr:$p,scorer:"scope-adherence",judge_model:"acme/judge-clean",builder_model:"acme/dev-a",label:"weak",score:2,evidence:$e}' >> "$REG_SCORES"
}
reg_score 20 'password=abc,defGHI123 end; next'
reg_score 21 '{"password": "a\"bTAILSECRET"}'
reg_score 22 'password="unterminated SECRETTAIL'
reg_score 23 '{\"token\":\"ESCAPEDSECRET1\"}'
reg_score 24 'db https://user:pa@ssw0rd@host/x'
reg_score 25 'API-KEY: zzzz9999 apikey=qqqq8888 Authorization: ApiKey HEADERSECRET'
reg_score 26 'x./Users/bob/d and //Users/bob/e'
run_dir "$REPORTS" "$CLEAN" "$CLEAN_LOG" "$REG_SCORES"
check_states "review cleaning fixture" ok ok ok
cp "$T/out.json" "$T/reg-out.json"
ok "keyed values consume commas, semicolons, escaped quotes, escaped JSON and unterminated quotes" "! grep -Eq 'defGHI123|bTAILSECRET|SECRETTAIL|ESCAPEDSECRET1' '$T/reg-out.json'"
ok "URL userinfo is removed up to the last at sign before the host" "jq -e '[.reports.scores.data.lowScoreReasons[].reason] | index(\"db https://[removed]@host/x\") != null' '$T/reg-out.json' >/dev/null 2>&1"
ok "key spellings and ApiKey authorization headers are removed" "! grep -Eq 'zzzz9999|qqqq8888|HEADERSECRET' '$T/reg-out.json'"
ok "paths after ./ and // are removed" "! grep -Eq 'bob/d|bob/e' '$T/reg-out.json'"
ok "escaped JSON keyed secrets drop the closing brace and the value" "jq -e '[.reports.scores.data.lowScoreReasons[].reason | select(. != null and contains(\"token\") and endswith(\"[removed]\"))] | length == 1' '$T/reg-out.json' >/dev/null 2>&1"
ok "cleaned review reasons have no planted secret or path" "! grep -Eq 'defGHI123|bTAILSECRET|SECRETTAIL|ESCAPEDSECRET1|ssw0rd|zzzz9999|qqqq8888|HEADERSECRET|/Users/' '$T/reg-out.json'"

echo "--- 6c. review round two cleaning cases"
REG2_SCORES="$CLEAN/logs/reg2-scores.jsonl"
REG_SCORES="$REG2_SCORES"
reg_score 27 '{\"password\":\"ab\\\"cdESCTAIL\"}'
reg_score 28 'redis://:RedisPw9999@cache.local:6379/0'
reg_score 29 'if password == "Hunter2Eq"'
reg_score 30 'password := "Hunter2Go"'
reg_score 31 'password => "Hunter2Rb"'
reg_score 32 'run --password="correct horseTAIL" now'
reg_score 33 "--token 'two wordsTAIL'"
reg_score 34 '"Authorization": "Basic dXNlcjpodW50ZXIy"'
run_dir "$REPORTS" "$CLEAN" "$CLEAN_LOG" "$REG2_SCORES"
check_states "review round two cleaning fixture" ok ok ok
cp "$T/out.json" "$T/reg2-out.json"
ok "escaped JSON with an escaped quote removes the whole value" "! grep -Fq 'cdESCTAIL' '$T/reg2-out.json'"
ok "URL userinfo with an empty user is removed and the host is kept" "jq -e '[.reports.scores.data.lowScoreReasons[].reason] | index(\"redis://[removed]@cache.local:6379/0\") != null' '$T/reg2-out.json' >/dev/null 2>&1"
ok "two-character key separators remove the whole value" "! grep -Eq 'Hunter2Eq|Hunter2Go|Hunter2Rb' '$T/reg2-out.json'"
ok "quoted flag values with spaces remove the whole value" "! grep -Eq 'horseTAIL|wordsTAIL' '$T/reg2-out.json'"
ok "quoted JSON Authorization headers are removed" "! grep -Fq 'dXNlcjpodW50ZXIy' '$T/reg2-out.json'"
ok "cleaned round two reasons have no planted secret or path" "! grep -Eq 'cdESCTAIL|RedisPw9999|Hunter2Eq|Hunter2Go|Hunter2Rb|horseTAIL|wordsTAIL|dXNlcjpodW50ZXIy|/Users/' '$T/reg2-out.json'"

echo "--- 6d. review round three cleaning cases"
REG3_SCORES="$CLEAN/logs/reg3-scores.jsonl"
REG_SCORES="$REG3_SCORES"
reg_score 35 'config["password"] = "Plant01xyz"'
reg_score 36 "os.environ['API_KEY']='Plant02xyz'"
reg_score 37 'ENV["SECRET_TOKEN"] := "Plant03xyz"'
PGPKEY=$(printf '%s\n%s\n%s' '-----BEGIN PGP PRIVATE KEY BLOCK-----' 'PGPSECRETBODY' '-----END PGP PRIVATE KEY BLOCK-----')
reg_score 38 "pgp $PGPKEY"
reg_score 39 'open \/Users\/name\/file now'
TOKEN_BOMB=$(awk 'BEGIN { for (i = 0; i < 820; i++) printf "token" }')
reg_score 40 "$TOKEN_BOMB"
start_ms=$(_now_ms)
run_dir "$REPORTS" "$CLEAN" "$CLEAN_LOG" "$REG3_SCORES"
elapsed_ms=$(( $(_now_ms) - start_ms ))
check_states "review round three cleaning fixture" ok ok ok
cp "$T/out.json" "$T/reg3-out.json"
ok "bracket-indexed keys remove the whole quoted value" "! grep -Eq 'Plant01xyz|Plant02xyz|Plant03xyz' '$T/reg3-out.json'"
ok "bracket-indexed keys keep their keys and replace only the value" "jq -e '[.reports.scores.data.lowScoreReasons[].reason | select(. != null and endswith(\"[removed]\"))] as \$r | (\$r | map(select(contains(\"password\"))) | length) == 1 and (\$r | map(select(contains(\"API_KEY\"))) | length) == 1 and (\$r | map(select(contains(\"SECRET_TOKEN\"))) | length) == 1' '$T/reg3-out.json' >/dev/null 2>&1"
ok "PGP private key blocks are removed whole" "! grep -Eq 'PGPSECRETBODY|BEGIN PGP|END PGP|PRIVATE KEY' '$T/reg3-out.json'"
ok "JSON-escaped slash paths are removed" "jq -e '[.reports.scores.data.lowScoreReasons[].reason] | index(\"open now\") != null' '$T/reg3-out.json' >/dev/null 2>&1 && ! grep -Fq 'Users' '$T/reg3-out.json'"
# shellcheck disable=SC2034 # elapsed_ms is read inside eval
ok "repeated keyword reason is cleaned within 5 seconds" "[ $elapsed_ms -le 5000 ]"
ok "repeated keyword reason is capped at 200 characters" "jq -e '[.reports.scores.data.lowScoreReasons[] | select(.shortened == true and (.reason | length) == 200)] | length >= 1' '$T/reg3-out.json' >/dev/null 2>&1"
ok "cleaned round three reasons have no planted secret or path" "! grep -Eq 'Plant01xyz|Plant02xyz|Plant03xyz|PGPSECRETBODY|BEGIN PGP|END PGP|PRIVATE KEY|Users|name' '$T/reg3-out.json'"

echo "--- 6e. typed, subscript, triple-quoted, nested and markdown keyed secrets"
FIX_SCORES="$CLEAN/logs/fix-scores.jsonl"
REG_SCORES="$FIX_SCORES"
reg_score 50 'password: str = "TypedSecret01"'
reg_score 51 'const apiKey: string = "TypedSecret02";'
reg_score 52 'token: Optional[str] = "TypedSecret03"'
reg_score 53 'secrets["db"] = "SubSecret04"'
reg_score 54 'tokens["prod"]: "SubSecret05"'
reg_score 55 'password="""TripleSecret06"""'
reg_score 56 '{"token": {"value": "NestedSecret07"}}'
reg_score 57 '**password**: BoldSecret08'
run_dir "$REPORTS" "$CLEAN" "$CLEAN_LOG" "$FIX_SCORES"
check_states "typed cleaning fixture" ok ok ok
cp "$T/out.json" "$T/fix-out.json"
ok "typed, subscript, triple-quoted, nested and markdown keyed secrets are removed" "! grep -Eq 'TypedSecret01|TypedSecret02|TypedSecret03|SubSecret04|SubSecret05|TripleSecret06|NestedSecret07|BoldSecret08' '$T/fix-out.json'"
# shellcheck disable=SC2034 # FIX_OK is read inside eval
FIX_OK=$(jq -r '
  [.reports.scores.data.lowScoreReasons[].reason] as $r
  | ($r | index("password: [removed]") != null)
    and ($r | index("const apiKey: [removed]") != null)
    and ($r | index("token: [removed]") != null)
    and ($r | index("password=[removed]") != null)
    and ($r | index("**password**: [removed]") != null)
    and (($r | map(select(contains("secrets") and endswith("[removed]"))) | length) == 1)
    and (($r | map(select(contains("tokens") and endswith("[removed]"))) | length) == 1)
    and (($r | map(select(startswith("{") and endswith("[removed]"))) | length) == 1)
  ' "$T/fix-out.json" 2>/dev/null)
ok "typed and keyed assignments keep their keys and replace only the value" "[ \"\$FIX_OK\" = true ]"

FIX2_SCORES="$CLEAN/logs/fix2-scores.jsonl"
REG_SCORES="$FIX2_SCORES"
reg_score 58 'secrets["a"]["b"] = "ChainSecret09"'
reg_score 59 'db_secret: dict[str, int] = "TypedSecret10"'
reg_score 60 'let api_key: Option<String> = "TypedSecret11";'
reg_score 61 "tokens['prod'] := '''TripleSecret12'''"
reg_score 62 '**password**: str = "BoldSecret13"'
run_dir "$REPORTS" "$CLEAN" "$CLEAN_LOG" "$FIX2_SCORES"
check_states "similar typed cleaning fixture" ok ok ok
cp "$T/out.json" "$T/fix2-out.json"
ok "chained subscripts, typed generics, triple single quotes and bold typed keys are cleaned" "! grep -Eq 'ChainSecret09|TypedSecret10|TypedSecret11|TripleSecret12|BoldSecret13' '$T/fix2-out.json'"
# shellcheck disable=SC2034 # FIX2_OK is read inside eval
FIX2_OK=$(jq -r '
  [.reports.scores.data.lowScoreReasons[].reason] as $r
  | ($r | index("db_secret: [removed]") != null)
    and ($r | index("let api_key: [removed]") != null)
    and ($r | index("**password**: [removed]") != null)
    and (($r | map(select(contains("secrets") and endswith("[removed]"))) | length) == 1)
    and (($r | map(select(contains("tokens") and endswith("[removed]"))) | length) == 1)
  ' "$T/fix2-out.json" 2>/dev/null)
ok "similar typed and chained subscript assignments keep their keys and replace only the value" "[ \"\$FIX2_OK\" = true ]"

echo "--- 6f. stricter rule: drop the rest of the reason after a secret keyword"
FIX3A_SCORES="$CLEAN/logs/fix3a-scores.jsonl"
REG_SCORES="$FIX3A_SCORES"
reg_score 70 'password: String? = "Leak01"'
reg_score 71 'password: &str = "Leak02"'
reg_score 72 "password: &'static str = \"Leak03\""
reg_score 73 'password: *string = "Leak04"'
reg_score 74 'password: String! = "Leak05"'
reg_score 75 'password: (str) = "Leak06"'
reg_score 76 'password: "str" = "Leak07"'
reg_score 77 'password: unsigned char = "Leak08"'
reg_score 78 'password: Annotated[str, Field(min_length=3)] = "Leak09"'
reg_score 79 'password: str, default = "Leak10"'
start_ms=$(_now_ms)
run_dir "$REPORTS" "$CLEAN" "$CLEAN_LOG" "$FIX3A_SCORES"
elapsed_ms=$(( $(_now_ms) - start_ms ))
check_states "strict typed cleaning fixture" ok ok ok
cp "$T/out.json" "$T/fix3a-out.json"
# shellcheck disable=SC2034 # elapsed_ms is read inside eval
ok "strict typed secret forms finish within 5 seconds" "[ $elapsed_ms -le 5000 ]"
ok "strict typed secret forms are all removed" "! grep -Eq 'Leak0[1-9]|Leak10' '$T/fix3a-out.json'"
ok "strict typed keyed forms keep password and drop type and value" "jq -e '[.reports.scores.data.lowScoreReasons[].reason] | map(select(. == \"password: [removed]\")) | length == 10' '$T/fix3a-out.json' >/dev/null 2>&1"

FIX3B_SCORES="$CLEAN/logs/fix3b-scores.jsonl"
REG_SCORES="$FIX3B_SCORES"
reg_score 80 'secrets["db"] = "Leak11"'
reg_score 81 'tokens["prod"]: "Leak12"'
reg_score 82 'password="""Leak13"""'
reg_score 83 '{"token": {"value": "Leak14"}}'
reg_score 84 '**password**: Leak15'
reg_score 85 '**password:** Leak16'
reg_score 86 '**Password:** `Leak17`'
reg_score 87 '**password:** "Leak 18"'
reg_score 88 'password: []byte("Leak19")'
reg_score 89 'password := []byte("Leak20")'
run_dir "$REPORTS" "$CLEAN" "$CLEAN_LOG" "$FIX3B_SCORES"
check_states "strict subscript and markdown cleaning fixture" ok ok ok
cp "$T/out.json" "$T/fix3b-out.json"
ok "strict subscript, triple-quoted, nested and markdown forms are removed" "! grep -Eq 'Leak1[1-9]|Leak20' '$T/fix3b-out.json'"
# shellcheck disable=SC2034 # FIX3B_OK is read inside eval
FIX3B_OK=$(jq -r '
  [.reports.scores.data.lowScoreReasons[].reason] as $r
  | ($r | index("secrets[\"[removed]") != null)
    and ($r | index("tokens[\"[removed]") != null)
    and ($r | index("password=[removed]") != null)
    and ($r | index("{\"token\": [removed]") != null)
    and ($r | index("**password**: [removed]") != null)
    and ($r | index("**password:** [removed]") != null)
    and ($r | index("**Password:** [removed]") != null)
    and ($r | index("password: [removed]") != null)
    and ($r | index("password := [removed]") != null)
  ' "$T/fix3b-out.json" 2>/dev/null)
ok "strict subscript and markdown forms keep their key and separator" "[ \"\$FIX3B_OK\" = true ]"

FIX3C_SCORES="$CLEAN/logs/fix3c-scores.jsonl"
REG_SCORES="$FIX3C_SCORES"
reg_score 90 'password = r"abc Leak21"'
reg_score 91 'password = b"abc Leak22"'
reg_score 92 'password = f"abc Leak23"'
reg_score 93 'password: str = os.environ.get("PW", "Leak24")'
reg_score 94 'password = ("Leak25 more")'
reg_score 95 'password = os.getenv("X", "Leak26")'
reg_score 96 'password = default || "Leak27"'
reg_score 97 'password = "abc" + "Leak28"'
reg_score 98 '`password`: Leak29'
reg_score 99 '`DB_PASSWORD` = "Leak30"'
run_dir "$REPORTS" "$CLEAN" "$CLEAN_LOG" "$FIX3C_SCORES"
check_states "strict prefixed and backtick cleaning fixture" ok ok ok
cp "$T/out.json" "$T/fix3c-out.json"
ok "strict prefixed, fallback and backtick secret forms are removed" "! grep -Eq 'Leak2[1-9]|Leak30' '$T/fix3c-out.json'"
# shellcheck disable=SC2034 # FIX3C_OK is read inside eval
FIX3C_OK=$(jq -r '
  [.reports.scores.data.lowScoreReasons[].reason] as $r
  | ($r | index("password = [removed]") != null)
    and ($r | index("password: [removed]") != null)
    and ($r | index("`password`: [removed]") != null)
    and ($r | index("`DB_PASSWORD` [removed]") != null)
  ' "$T/fix3c-out.json" 2>/dev/null)
ok "strict prefixed, fallback and backtick forms keep their key and separator" "[ \"\$FIX3C_OK\" = true ]"

FIX3D_SCORES="$CLEAN/logs/fix3d-scores.jsonl"
REG_SCORES="$FIX3D_SCORES"
GENERIC_REASON="password: a$(awk 'BEGIN { for (i = 0; i < 30; i++) printf "<a>" }') Leak31"
reg_score 100 "$GENERIC_REASON"
start_ms=$(_now_ms)
run_dir "$REPORTS" "$CLEAN" "$CLEAN_LOG" "$FIX3D_SCORES"
elapsed_ms=$(( $(_now_ms) - start_ms ))
check_states "repeated generic secret fixture" ok ok ok
cp "$T/out.json" "$T/fix3d-out.json"
# shellcheck disable=SC2034 # elapsed_ms is read inside eval
ok "repeated generic secret fixture finishes within 5 seconds" "[ $elapsed_ms -le 5000 ]"
ok "repeated generic secret does not turn the scores report unavailable" "jq -e '(.reports.scores.state == \"ok\") and ([.reports.scores.data.lowScoreReasons[].reason] | index(\"password: [removed]\") != null)' '$T/fix3d-out.json' >/dev/null 2>&1"
ok "repeated generic secret is removed" "! grep -Fq 'Leak31' '$T/fix3d-out.json'"

echo "--- 6g. key shape by separator table and reported forms"
TABLE_SCORES="$CLEAN/logs/table-scores.jsonl"
TABLE_REASONS=()
add_case() { TABLE_REASONS+=("$1"); }
KEY_SHAPES=('password' 'password?' 'const password string' '`password` string' 'getPassword()' '"password",' 'secrets["db"]' 'password.value()')
SEP_TEMPLATES=('%s = "%s"' '%s: "%s"' '%s == "%s"' '%s := "%s"' '%s => "%s"' '%s ??= "%s"' '%s ?= "%s"' '%s += "%s"' '%s -= "%s"' '%s .= "%s"' '%s &&= "%s"' '%s /= "%s"' '%s || "%s"' '%s("%s")' '%s, "%s"' '%s | "%s"' '%s > "%s"' '%s < "%s"' '%s ~ "%s"' '%s ! "%s"' '%s -> "%s"')
ti=0
for key_shape in "${KEY_SHAPES[@]}"; do
  for sep_t in "${SEP_TEMPLATES[@]}"; do
    ti=$((ti + 1))
    printf -v planted 'VALSECRET%03d' "$ti"
    printf -v reason "$sep_t" "$key_shape" "$planted"
    add_case "$reason"
  done
done
while IFS= read -r literal; do add_case "$literal"; done <<'CASES'
password: str = "hunter2"
const apiKey: string = "hunter2";
token: Optional[str] = "hunter2"
password?: "hunter2"
password?: string = "hunter2"
const password string = "hunter2"
`password` string = "hunter2"
password = r"abc hunter2"
password = b"abc hunter2"
password = f"abc hunter2"
password: str = os.environ.get("PW", "hunter2")
getenv("DB_PASSWORD") || "hunter2"
os.getenv("PASSWORD", "hunter2")
params.get("password") == "hunter2"
if (getPassword() == "hunter2")
password = ("hunter2 more")
password = os.getenv("X", "hunter2")
password = default || "hunter2"
password = "abc" + "hunter2"
password ??= "hunter2"
password?=hunter2
password += "hunter2"
password -= hunter2
$password .= "hunter2"
password &&= "hunter2"
password /= "hunter2"
password ^= "hunter2"
password %= "hunter2"
password -> "hunter2"
password("hunter2")
setPassword("hunter2")
password.equals("hunter2")
password.value() == "hunter2"
password as String = "hunter2"
password; "hunter2"
password "hunter2"
password (x)
strcmp(password, "hunter2")
check_password(user, "hunter2")
password\t= "hunter2"
<password>hunter2</password>
<apiKey>abc123xyz</apiKey>
| password | hunter2 |
password > hunter2
password ~ hunter2
password -> hunter2
PRODUCTION_PAYMENTS_SERVICE_PRIMARY_DATABASE_PASSWORD=hunterX
spring.datasource.hikari.primary.connection.password=hunterX
MY_VERY_LONG_SERVICE_NAME_PRODUCTION_DATABASE_PASSWORD=hunter2
CASES
PROSE_A='missing tests for the password reset flow'
PROSE_B='the token refresh was slow'
add_case "$PROSE_A"
add_case "$PROSE_B"
: > "$T/table-out.txt"
TABLE_RC=0
total=${#TABLE_REASONS[@]}
idx=0
while [ "$idx" -lt "$total" ]; do
  : > "$TABLE_SCORES"
  chunk=0
  while [ "$chunk" -lt 10 ] && [ "$idx" -lt "$total" ]; do
    pr=$((200 + idx))
    REG_SCORES="$TABLE_SCORES"
    reg_score "$pr" "${TABLE_REASONS[$idx]}"
    idx=$((idx + 1)); chunk=$((chunk + 1))
  done
  run_dir "$REPORTS" "$CLEAN" "$CLEAN_LOG" "$TABLE_SCORES"
  [ "$RC" = 0 ] || TABLE_RC=1
  # shellcheck disable=SC2034 # TABLE_RC is read inside eval
  jq -r '.reports.scores.data.lowScoreReasons[].reason // ""' "$T/out.json" >> "$T/table-out.txt" 2>/dev/null || TABLE_RC=1
done
# shellcheck disable=SC2034 # TABLE_RC is read inside eval
ok "key shape by separator table and reported forms all exit 0" "[ \$TABLE_RC = 0 ]"
ok "no planted value in the table or reported forms survives cleaning" "! grep -Eq 'VALSECRET|hunter2|hunterX|abc123xyz' '$T/table-out.txt'"
ok "every keyed case ends in [removed]" "! grep -v -F -x -e '$PROSE_A' -e '$PROSE_B' '$T/table-out.txt' | grep -qv '\[removed\]$'"
ok "prose reasons with a keyword and no separator stay unchanged" "grep -F -x -q '$PROSE_A' '$T/table-out.txt' && grep -F -x -q '$PROSE_B' '$T/table-out.txt'"

echo "--- 7. path functions copied from bin/status.sh are identical"
extract_path_defs() {
  awk '/^def q_regex_escape:/{on=1} on{print} on && /then split\(\$home\) \| join\(""\) else \. end\);/{exit}' "$1"
}
# shellcheck disable=SC2034 # these are read inside eval
STATUS_DEFS=$(extract_path_defs "$D/bin/status.sh")
# shellcheck disable=SC2034 # these are read inside eval
REPORTS_DEFS=$(extract_path_defs "$D/bin/reports.sh")
ok "both files contain the three copied path functions" "[ -n \"\$STATUS_DEFS\" ] && printf '%s\n' \"\$STATUS_DEFS\" | grep -q '^def q_regex_escape:' && printf '%s\n' \"\$STATUS_DEFS\" | grep -q '^def q_path_giveback:' && printf '%s\n' \"\$STATUS_DEFS\" | grep -q '^def strip_question_paths'"
ok "the copied path functions are byte identical in both files" "[ \"\$STATUS_DEFS\" = \"\$REPORTS_DEFS\" ]"

echo "--- 7b. slow reports from stored state and cleaned stored names"
mkdir -p "$GOOD/state/reports"
GOOD_DAY=$(date -u +%Y-%m-%d)
GOOD_AT=$(utc_ago 1 M)
PLANT_NAME="stage $GH $P_USERS"
PLANT_PROJECT="Acme $SK $P_USERS"
jq --arg slug "repo $GH $P_USERS" '.repositories["Planted"] = {github: "acme/planted", slug: $slug}' "$GOOD/intake-policy.json" > "$GOOD/intake-policy.json.tmp" && mv "$GOOD/intake-policy.json.tmp" "$GOOD/intake-policy.json"
cat > "$GOOD/state/reports/state.json" <<EOF
{
  "schemaVersion": 1,
  "lastDailyDay": null,
  "refresh": {"startedAt": "$GOOD_AT", "finishedAt": "$GOOD_AT", "trigger": "request", "outcome": "ok"},
  "reports": {
    "tokens": {"attemptAt": "$GOOD_AT", "outcome": "ok", "problem": null, "good": {
      "calculatedAt": "$GOOD_AT", "period": {"days": 7, "from": "2026-12-14T09:59:58Z", "to": "$GOOD_AT"},
      "data": {"complete": true,
        "totals": {"freshInput": 10, "cacheWrite": 2, "cacheRead": 5, "output": 3, "total": 20},
        "perMergedPullRequest": null,
        "rows": [{"group":"merged","stage":"$PLANT_NAME","model":"model $SK $P_USERS","freshInput":10,"cacheWrite":2,"cacheRead":5,"output":3,"total":20}],
        "cost": {"state":"ok","label":"estimate at list price","totalUsd":1.25,"perMergedPullRequestUsd":0.625,"unpricedTokens":5,"pricesCheckedAt":"2026-12-29"}}
    }},
    "conversationSize": {"attemptAt": "$GOOD_AT", "outcome": "ok", "problem": null, "good": {
      "calculatedAt": "$GOOD_AT", "period": {"days": 1, "from": "2026-12-20T09:59:58Z", "to": "$GOOD_AT"},
      "data": {"limit": 200000, "workers": {"measured": 1, "overLimit": 0, "notMeasured": 0, "largest": 100}, "leads": {"measured": 1, "overLimit": 0, "notMeasured": 0, "largest": 90}}
    }},
    "mergeTimes": {"repositories": [
      {"project": "$PLANT_PROJECT", "repository": "repo $GH $P_USERS", "attemptAt": "$GOOD_AT", "outcome": "ok", "problem": null, "good": {
        "calculatedAt": "$GOOD_AT", "period": {"days": 7, "from": "2026-12-14T09:59:58Z", "to": "$GOOD_AT"},
        "data": {"sampled": 1, "truncated": false,
          "updatesFromMain": {"mean": 1.5, "max": 2}, "ciRuns": {"mean": 2},
          "runnerQueueWaitSeconds": {"mean": 10, "median": 9, "slowestTenth": 20},
          "approvals": {"kept": 1, "cancelled": 0},
          "openToMergeSeconds": {"median": 3600, "slowestTenth": 7200},
          "approvalToMergeSeconds": {"median": 600, "slowestTenth": 1200}}
      }}
    ]}
  }
}
EOF
jq -n --arg day "$GOOD_DAY" --arg at "$GOOD_AT" --arg project "$PLANT_PROJECT" --arg repo "repo $GH $P_USERS" '{
  schemaVersion: 1, note: "Values are the rolling window as of each UTC day, not that day own total.",
  factory: [{day:$day, tokens:{freshInput:10,cacheWrite:2,cacheRead:5,output:3,total:20},
    cost:{totalUsd:1.25,perMergedPullRequestUsd:0.625,unpricedTokens:5},
    conversationSize:{limit:200000,workers:{measured:1,overLimit:0,notMeasured:0,largest:100},leads:{measured:1,overLimit:0,notMeasured:0,largest:90}}}],
  repositories: [{day:$day, project:$project, repository:$repo, mergeTimes:{sampled:1,truncated:false,updatesFromMain:{mean:1.5,max:2},ciRuns:{mean:2},runnerQueueWaitSeconds:{mean:10,median:9,slowestTenth:20},approvals:{kept:1,cancelled:0},openToMergeSeconds:{median:3600,slowestTenth:7200},approvalToMergeSeconds:{median:600,slowestTenth:1200}}}]
}' > "$GOOD/state/reports/history.json"
run_dir "$REPORTS" "$GOOD" "$GOOD_LOG" "$GOOD_SCORES" 7
ok "filled slow reports answer ok with cost and history" "jq -e '.refresh.outcome == \"ok\" and .refresh.running == false and .slowReports.tokens.state == \"ok\" and .slowReports.tokens.data.cost.label == \"estimate at list price\" and .slowReports.tokens.data.cost.totalUsd == 1.25 and .slowReports.conversationSize.state == \"ok\" and .slowReports.mergeTimes.repositories[0].state == \"ok\" and .history.factory[-1].missing == false and .history.repositories[-1].missing == false and (.history.repositories | length) == 7' '$T/out.json' >/dev/null 2>&1"
ok "planted secrets and paths in stored slow report names are cleaned" "! grep -Eq 'ghp_|/Users/|sk-|My Projects|planted' '$T/out.json'"
ok "slow report token names are capped at 100 characters" "jq -e '([.slowReports.tokens.data.rows[].stage | select(. != null) | length] | max) <= 100 and ([.slowReports.tokens.data.rows[].model | select(. != null) | length] | max) <= 100 and ([.slowReports.mergeTimes.repositories[].project | select(. != null) | length] | max) <= 100 and ([.slowReports.mergeTimes.repositories[].repository | select(. != null) | length] | max) <= 100' '$T/out.json' >/dev/null 2>&1"
make_bin "$T/bin-both-hang"
printf '#!/bin/bash\nsleep 30\n' > "$T/bin-both-hang/worker-report.sh"
printf '#!/bin/bash\nsleep 30\n' > "$T/bin-both-hang/score-summary.sh"
chmod +x "$T/bin-both-hang/worker-report.sh" "$T/bin-both-hang/score-summary.sh"
start_ms=$(_now_ms)
run_dir "$T/bin-both-hang/reports.sh" "$GOOD" "$GOOD_LOG" "$GOOD_SCORES"
elapsed_ms=$(( $(_now_ms) - start_ms ))
# shellcheck disable=SC2034 # elapsed_ms is read inside eval
ok "hanging worker and score still show stored slow reports and history" "jq -e '.slowReports.tokens.state == \"ok\" and .slowReports.conversationSize.state == \"ok\" and .slowReports.mergeTimes.repositories[0].state == \"ok\" and .history.factory[-1].missing == false and .history.repositories[-1].missing == false and .refresh.outcome == \"ok\"' '$T/out.json' >/dev/null 2>&1"
ok "hanging worker and score stay within the shared budget" "[ $RC = 0 ] && [ \$elapsed_ms -le 10000 ]"
cp "$GOOD/state/reports/state.json" "$T/good-state-before.json"
printf '{"broken":' > "$GOOD/state/reports/state.json"
run_dir "$REPORTS" "$GOOD" "$GOOD_LOG" "$GOOD_SCORES" 7
ok "a broken state file gives slowReports unavailable and keeps the quick reports ok" "jq -e '.slowReports == \"unavailable\" and .reports.workers.state == \"ok\" and .reports.mergedPullRequests.state == \"ok\" and .reports.scores.state == \"ok\"' '$T/out.json' >/dev/null 2>&1 && [ $RC = 0 ]"
cp "$T/good-state-before.json" "$GOOD/state/reports/state.json"
cp "$GOOD/state/reports/history.json" "$T/good-history-before.json"
printf '{"broken":' > "$GOOD/state/reports/history.json"
run_dir "$REPORTS" "$GOOD" "$GOOD_LOG" "$GOOD_SCORES" 7
ok "a broken history file gives history unavailable and keeps slow reports and quick reports ok" "jq -e '.history == \"unavailable\" and .slowReports.tokens.state == \"ok\" and .reports.workers.state == \"ok\" and .reports.scores.state == \"ok\"' '$T/out.json' >/dev/null 2>&1 && [ $RC = 0 ]"
printf '{"not":"history"}\n' > "$GOOD/state/reports/history.json"
run_dir "$REPORTS" "$GOOD" "$GOOD_LOG" "$GOOD_SCORES" 7
ok "a wrong-shaped history file gives history unavailable" "jq -e '.history == \"unavailable\" and .slowReports.tokens.state == \"ok\"' '$T/out.json' >/dev/null 2>&1 && [ $RC = 0 ]"
cp "$T/good-history-before.json" "$GOOD/state/reports/history.json"
mkdir -p "$T/slowjq"
REAL_JQ=$(command -v jq)
cat > "$T/slowjq/jq" <<EOF
#!/bin/bash
case " \$* " in *" --rawfile state_raw "*) sleep 3;; esac
exec "$REAL_JQ" "\$@"
EOF
chmod +x "$T/slowjq/jq"
PATH="$T/slowjq:$PATH" FACTORY_SF="$GOOD" FACTORY_LOG="$GOOD_LOG" FACTORY_SCORES="$GOOD_SCORES" \
  "$REPORTS" show --json --days 7 > "$T/out.json" 2> "$T/err"
RC=$?
ok "a timed out stored state read gives unavailable slow reports and history" "jq -e '.slowReports == \"unavailable\" and .history == \"unavailable\" and .reports.workers.state == \"ok\" and .reports.mergedPullRequests.state == \"ok\" and .reports.scores.state == \"ok\"' '$T/out.json' >/dev/null 2>&1 && [ $RC = 0 ] && [ ! -s '$T/err' ]"

echo "--- 7c. history query cost with 400 days and seven repositories"
H400="$T/history400"
mkdir -p "$H400/state/reports"
jq -n '{repositories: {"Acme Storefront": {github: "acme/storefront", slug: "storefront"}}}' > "$H400/intake-policy.json"
jq -n --arg today "$(date -u +%Y-%m-%d)" '
  (($today + "T00:00:00Z") | fromdateiso8601) as $e
  | {
      schemaVersion: 1, note: "x",
      factory: [range(0;400) as $i | (($e - (399 - $i) * 86400) | strftime("%Y-%m-%d")) as $d | {
        day: $d,
        tokens: {freshInput:1, cacheWrite:1, cacheRead:1, output:1, total:4},
        cost: {totalUsd:1, perMergedPullRequestUsd:1, unpricedTokens:0},
        conversationSize: {limit:200000, workers:{measured:1,overLimit:0,notMeasured:0,largest:10}, leads:{measured:1,overLimit:0,notMeasured:0,largest:10}}
      }],
      repositories: [range(0;400) as $i | (($e - (399 - $i) * 86400) | strftime("%Y-%m-%d")) as $d | range(0;7) as $r | {
        day: $d, project: ("Project " + ($r | tostring)), repository: ("repo" + ($r | tostring)),
        mergeTimes: {sampled:1, truncated:false, updatesFromMain:{mean:1,max:1}, ciRuns:{mean:1},
          runnerQueueWaitSeconds:{mean:1,median:1,slowestTenth:1}, approvals:{kept:1,cancelled:0},
          openToMergeSeconds:{median:1,slowestTenth:1}, approvalToMergeSeconds:{median:1,slowestTenth:1}}
      }]
    }
' > "$H400/state/reports/history.json"
start_ms=$(_now_ms)
run_dir "$REPORTS" "$H400" "$GOOD_LOG" "$GOOD_SCORES" 30
elapsed_ms=$(( $(_now_ms) - start_ms ))
# shellcheck disable=SC2034 # elapsed_ms is read inside eval
ok "400 days of history with seven repositories answers within 10 seconds" "[ $RC = 0 ] && [ \$elapsed_ms -le 10000 ]"
ok "400 days of history with seven repositories keeps slow reports and 30 day rows" "jq -e '(.slowReports | type) == \"object\" and (.history.factory | length) == 30 and (.history.repositories | length) == 210 and ([.history.repositories[] | select(.missing == true)] | length) == 0 and (.history.repositories[-1].mergeTimes.sampled == 1)' '$T/out.json' >/dev/null 2>&1"

echo "--- 7d. history project names after a rename"
REN="$T/renamed"
mkdir -p "$REN/state/reports"
jq -n '{repositories: {"Z New Project": {github: "acme/storefront", slug: "storefront"}}}' > "$REN/intake-policy.json"
OLD_DAY=$(jq -nr --arg d "$GOOD_DAY" '($d + "T00:00:00Z" | fromdateiso8601 - 86400 | strftime("%Y-%m-%d"))')
jq -n --arg old "$OLD_DAY" --arg now "$GOOD_DAY" '{
  schemaVersion: 1, note: "x", factory: [],
  repositories: [
    {day:$old, project:"A Old Project", repository:"storefront", mergeTimes:{sampled:1,truncated:false}},
    {day:$now, project:"Z New Project", repository:"storefront", mergeTimes:{sampled:2,truncated:false}}
  ]
}' > "$REN/state/reports/history.json"
run_dir "$REPORTS" "$REN" "$GOOD_LOG" "$GOOD_SCORES" 7
# shellcheck disable=SC2034 # OLD_DAY is read inside eval
ok "history renders every day's project name after a repository project rename" "jq -e --arg old \"\$OLD_DAY\" --arg now \"\$GOOD_DAY\" '([.history.repositories[] | select(.day == \$now)][0].project) == \"Z New Project\" and ([.history.repositories[] | select(.missing == false and .project == \"A Old Project\")] | length) == 1' '$T/out.json' >/dev/null 2>&1"
ok "missing history days after a rename use the current policy project name" "jq -e '([.history.repositories[] | select(.missing == true)] | length) >= 1 and ([.history.repositories[] | select(.missing == true and .project != \"Z New Project\")] | length) == 0' '$T/out.json' >/dev/null 2>&1"

echo "--- 8. read only"
: > "$STUB_LOG"
mkdir -p "$T/tmpempty"
# shellcheck disable=SC2034 # these are read inside eval
snap_before=$(tree_stat "$GOOD" | shasum | cut -d' ' -f1)
# shellcheck disable=SC2034 # these are read inside eval
tmp_before=$(find "$T/tmpempty" -mindepth 1 | wc -l | tr -d ' ')
TMPDIR="$T/tmpempty" FACTORY_SF="$GOOD" FACTORY_LOG="$GOOD_LOG" FACTORY_SCORES="$GOOD_SCORES" \
  "$REPORTS" show --json --days 7 > "$T/ro.out" 2> "$T/ro.err"; RC=$?
# shellcheck disable=SC2034 # these are read inside eval
snap_after=$(tree_stat "$GOOD" | shasum | cut -d' ' -f1)
# shellcheck disable=SC2034 # these are read inside eval
tmp_after=$(find "$T/tmpempty" -mindepth 1 | wc -l | tr -d ' ')
ok "read-only run exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/ro.err' ]"
ok "factory folder is unchanged by a read-only run" "[ \"\$snap_before\" = \"\$snap_after\" ]"
ok "TMPDIR stays empty during a read-only run" "[ \"\$tmp_before\" = 0 ] && [ \"\$tmp_after\" = 0 ]"
ok "no gh, glab, orca, git or curl stub was called" "[ ! -s '$STUB_LOG' ]"

echo "--- 9. time and size on a generated log"
BIG="$T/big"
mkdir -p "$BIG/logs"
jq -n '{repositories: {"Acme Storefront": {github: "acme/storefront", slug: "storefront"}}}' > "$BIG/intake-policy.json"
BIG_LOG="$BIG/logs/factory.jsonl"; BIG_SCORES="$BIG/logs/scores.jsonl"
BIG_NOW=$(date -u +%FT%TZ)
awk -v now="$BIG_NOW" 'BEGIN {
  for (i = 0; i < 20000; i++) {
    if (i % 20 == 0) {
      printf "{\"time\":\"%s\",\"project\":\"Acme Storefront\",\"issue\":\"ENG-%d\",\"stage\":\"merge\",\"event\":\"merged\",\"pr\":%d}\n", now, i % 200, i
    } else if (i % 10 == 0) {
      printf "{\"time\":\"%s\",\"project\":\"Acme Storefront\",\"issue\":\"ENG-%d\",\"stage\":\"dev\",\"event\":\"worker_start\",\"model\":\"acme/dev-a\",\"dispatch\":\"d%d\"}\n", now, i % 200, i
    } else {
      printf "{\"time\":\"%s\",\"project\":\"Acme Storefront\",\"issue\":\"ENG-%d\",\"stage\":\"dev\",\"result\":\"action %d\"}\n", now, i % 200, i
    }
  }
}' > "$BIG_LOG"
awk -v now="$BIG_NOW" 'BEGIN {
  labels[0] = "excellent"; labels[1] = "good"; labels[2] = "weak"; labels[3] = "fail"
  for (i = 0; i < 1000; i++) {
    printf "{\"ts\":\"%s\",\"repo\":\"acme/storefront\",\"pr\":%d,\"scorer\":\"scope-adherence\",\"judge_model\":\"acme/judge-%d\",\"builder_model\":\"acme/dev-%d\",\"label\":\"%s\",\"score\":%d,\"evidence\":\"Reason number %d\"}\n", now, i, i % 5, i % 4, labels[i % 4], (i % 4) + 1, i % 20
  }
}' > "$BIG_SCORES"
LONG_UNBROKEN=$(REP 60000 z)
jq -cn --arg t "$BIG_NOW" --arg e "reason $LONG_UNBROKEN" \
  '{ts:$t,repo:"acme/storefront",pr:9999,scorer:"scope-adherence",judge_model:"acme/judge-0",builder_model:"acme/dev-0",label:"weak",score:2,evidence:$e}' >> "$BIG_SCORES"
TOKEN_UNBROKEN=$(awk 'BEGIN { for (i = 0; i < 12000; i++) printf "token" }')
jq -cn --arg t "$BIG_NOW" --arg e "reason $TOKEN_UNBROKEN" \
  '{ts:$t,repo:"acme/storefront",pr:10000,scorer:"scope-adherence",judge_model:"acme/judge-0",builder_model:"acme/dev-0",label:"weak",score:2,evidence:$e}' >> "$BIG_SCORES"
start_ms=$(_now_ms)
run_dir "$REPORTS" "$BIG" "$BIG_LOG" "$BIG_SCORES" 30
elapsed_ms=$(( $(_now_ms) - start_ms ))
bytes=$(wc -c < "$T/out.json" | tr -d ' ')
check_states "large generated fixture" ok ok ok
# shellcheck disable=SC2034 # elapsed_ms is read inside eval
ok "large generated fixture finishes within 10 seconds" "[ $elapsed_ms -le 10000 ]"
# shellcheck disable=SC2034 # bytes is read inside eval
ok "large generated fixture answer stays under 1 MB" "[ $bytes -lt 1048576 ] && [ $bytes -gt 0 ]"

MANY="$T/many"
mkdir -p "$MANY/logs"
jq -n '{repositories: {"Acme Storefront": {github: "acme/storefront", slug: "storefront"}}}' > "$MANY/intake-policy.json"
MANY_LOG="$MANY/logs/factory.jsonl"; MANY_SCORES="$MANY/logs/scores.jsonl"
MANY_NOW=$(date -u +%FT%TZ)
printf '{"time":"%s","project":"Acme Storefront","issue":"ENG-1","stage":"dev","event":"worker_start"}\n' "$MANY_NOW" > "$MANY_LOG"
awk -v now="$MANY_NOW" 'BEGIN {
  for (i = 0; i < 1000; i++) {
    printf "{\"ts\":\"%s\",\"repo\":\"acme/storefront\",\"pr\":%d,\"scorer\":\"scope-adherence\",\"judge_model\":\"judge-%d\",\"builder_model\":\"builder-%d\",\"label\":\"weak\",\"score\":2,\"evidence\":\"Reason %d\"}\n", now, i, i, i, i
  }
}' > "$MANY_SCORES"
start_ms=$(_now_ms)
run_dir "$REPORTS" "$MANY" "$MANY_LOG" "$MANY_SCORES" 7
elapsed_ms=$(( $(_now_ms) - start_ms ))
# shellcheck disable=SC2034 # elapsed_ms is read inside eval
ok "many distinct model names finish within 10 seconds under the cleaning deadline" "[ $RC = 0 ] && [ $elapsed_ms -le 10000 ]"
ok "a report whose cleaning runs out of budget becomes unavailable with null data" "jq -e '.reports.workers.state == \"ok\" and .reports.mergedPullRequests.state == \"ok\" and (.reports.scores.state == \"ok\" or .reports.scores.state == \"unavailable\") and (if .reports.scores.state == \"ok\" then (.reports.scores.data | type) == \"object\" else .reports.scores.data == null end)' '$T/out.json' >/dev/null 2>&1"

echo
echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
