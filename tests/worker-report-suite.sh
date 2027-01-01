#!/bin/bash
# tests/worker-report-suite.sh
# Tests bin/worker-report.sh against sample factory.jsonl data (read only, no network).
D="$(cd "$(dirname "$0")/.." && pwd)"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-worker-report.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT
. "$(dirname "$0")/portable.sh" || exit 2
export FACTORY_USAGE_CLAUDE_DIR="$T/no-claude"
export FACTORY_USAGE_OPENCODE_DB="$T/no-opencode.db"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
NOW=$(date -u +%FT%TZ)
OLD="2000-01-01T00:00:00Z"
L="$T/factory.jsonl"
{
  echo '{"time":"'$NOW'","issue":"ENG-1","stage":"dev","result":"worker started m1 dispatch d1","event":"worker_start","model":"m1","dispatch":"d1","cost":1.5}'
  echo '{"time":"'$NOW'","issue":"ENG-1","stage":"review","result":"worker started m2 dispatch d2","event":"worker_start","model":"m2","dispatch":"d2"}'
  echo '{"time":"'$NOW'","issue":"ENG-1","stage":"finish","result":"PR 7 merged","event":"merged","pr":7}'
  echo '{"time":"'$NOW'","issue":"ENG-2","stage":"dev","result":"worker started m1 dispatch d3","event":"worker_start","model":"m1","dispatch":"d3"}'
  echo '{"time":"'$NOW'","issue":"ENG-2","stage":"finish","result":"PR 8 merged","event":"merged","pr":8}'
  echo '{"time":"'$NOW'","issue":"ENG-3","stage":"dev","result":"worker started m1 dispatch d4","event":"worker_start","model":"m1"}'
  echo '{"time":"'$NOW'","issue":"ENG-4","stage":"dev","result":"worker started m1 dispatch d5"}'
  echo '{"time":"'$OLD'","issue":"ENG-5","stage":"dev","event":"worker_start","model":"m1"}'
  echo 'not json'
} > "$L"
export FACTORY_LOG="$L"
# shellcheck disable=SC2034 # OUT is read inside eval
OUT=$("$D/bin/worker-report.sh" 2>&1); rc=$?
ok "report exits 0" "[ $rc = 0 ]"
ok "prints workers per merged pull request" "echo \"\$OUT\" | grep -q 'workers per merged pull request: 1.5'"
ok "prints per ticket counts" "echo \"\$OUT\" | grep -q 'ENG-1: 2 workers, PR 7' && echo \"\$OUT\" | grep -q 'ENG-2: 1 workers, PR 8'"
ok "counts unmerged workers separately and ignores legacy and old lines" "echo \"\$OUT\" | grep -q 'workers started: 4' && echo \"\$OUT\" | grep -q 'unmerged tickets: 1'"
ok "sums only reported cost" "echo \"\$OUT\" | grep -q 'cost: 1.5 over 1 lines'"
J=$("$D/bin/worker-report.sh" --json)
ok "json has the ratio and by-stage counts" "echo '$J' | jq -e '.workers_per_merged==1.5 and .merged_prs==2 and (.by_stage|map(select(.stage==\"dev\"))|.[0].workers)==3' >/dev/null"
grep -v '"cost"' "$L" > "$T/nocost.jsonl"
ok "cost not reported when no line carries one" "FACTORY_LOG='$T/nocost.jsonl' '$D/bin/worker-report.sh' | grep -q 'cost: not reported' && FACTORY_LOG='$T/nocost.jsonl' '$D/bin/worker-report.sh' --json | jq -e '.cost.total==null' >/dev/null"
: > "$T/empty.jsonl"
ok "empty log prints n/a and exits 0" "FACTORY_LOG='$T/empty.jsonl' '$D/bin/worker-report.sh' | grep -q 'n/a'"
ok "missing log exits 0" "FACTORY_LOG='$T/none.jsonl' '$D/bin/worker-report.sh' >/dev/null"
ok "bad --days exits 2" "'$D/bin/worker-report.sh' --days x >/dev/null 2>&1; [ \$? = 2 ]"
M="$T/multi.jsonl"
{
  echo '{"time":"'$NOW'","issue":"ENG-9","stage":"dev","result":"worker started m1 dispatch d6","event":"worker_start","model":"m1","dispatch":"d6","cost":0.5}'
  echo '{"time":"'$NOW'","issue":"ENG-9","stage":"review","result":"worker started m2 dispatch d7","event":"worker_start","model":"m2","dispatch":"d7"}'
  echo '{"time":"'$NOW'","issue":"ENG-9","stage":"finish","result":"PR 11 merged","event":"merged","pr":11}'
  echo '{"time":"'$NOW'","issue":"ENG-9","stage":"finish","result":"PR 12 merged","event":"merged","pr":12}'
} > "$M"
MJ=$(FACTORY_LOG="$M" "$D/bin/worker-report.sh" --json)
ok "workers per merged PR divides by merged PR count when one ticket has several PRs" "echo '$MJ' | jq -e '.merged_prs==2 and .merged_tickets==1 and .workers_per_merged==1 and .workers_on_merged==2' >/dev/null"
mkdir -p "$T/badjq"
printf '#!/bin/bash\nexit 1\n' > "$T/badjq/jq"; chmod +x "$T/badjq/jq"
rc=0; PATH="$T/badjq:$PATH" FACTORY_LOG="$L" "$D/bin/worker-report.sh" >/dev/null 2>"$T/jqerr" || rc=$?
ok "a failing jq exits 2 with an error" "[ $rc = 2 ] && grep -q 'jq failed' '$T/jqerr'"
cp "$L" "$T/unreadable.jsonl"; chmod 000 "$T/unreadable.jsonl"
if [ "$(id -u)" != 0 ]; then
  rc=0; FACTORY_LOG="$T/unreadable.jsonl" "$D/bin/worker-report.sh" >/dev/null 2>"$T/readerr" || rc=$?
  ok "an unreadable log exits 2" "[ $rc = 2 ]"
  chmod 600 "$T/unreadable.jsonl"
fi
ok "missing sources are named" "echo \"\$OUT\" | grep -q 'token source claude: missing' && echo \"\$OUT\" | grep -q 'token source opencode: missing'"
ok "no readable source prints tokens not reported" "echo \"\$OUT\" | grep -q 'tokens: not reported' && ! echo \"\$OUT\" | grep -q 'tokens per merged pull request'"

# Token fixtures for the report checks.
UC="$T/usage-claude"; UDB="$T/usage.db"; UL="$T/usage-log.jsonl"
mkdir -p "$UC"
NOW_ISO=$(date -u +%FT%TZ)
jq -cn --arg t "$NOW_ISO" '{type:"user",sessionId:"s1",timestamp:$t,cwd:"/Users/test/orca/workspaces/repo/dev-1",message:{role:"user",content:[{type:"text",text:"You are working inside Orca, a multi-agent IDE. You are a dispatched worker.\n--dispatch-id ctx_ui --type worker_done"}]}}' > "$UC/s1.jsonl"
jq -cn --arg t "$NOW_ISO" '{type:"assistant",sessionId:"s1",timestamp:$t,cwd:"/Users/test/orca/workspaces/repo/dev-1",message:{id:"m1",model:"claude-sonnet-5",usage:{input_tokens:1,cache_creation_input_tokens:2,cache_read_input_tokens:3,output_tokens:100}}}' >> "$UC/s1.jsonl"
sqlite3 "$UDB" "CREATE TABLE session_v2 (id TEXT, parent_id TEXT, directory TEXT, model TEXT); CREATE TABLE session_message (session_id TEXT, type TEXT, time_created INTEGER, data TEXT);"
{
  echo '{"time":"'$NOW_ISO'","issue":"ENG-1","stage":"dev","event":"worker_start","model":"m1","dispatch":"ctx_ui"}'
  echo '{"time":"'$NOW_ISO'","issue":"ENG-1","stage":"finish","event":"merged","pr":7}'
} > "$UL"
UJ=$(FACTORY_LOG="$UL" FACTORY_USAGE_CLAUDE_DIR="$UC" FACTORY_USAGE_OPENCODE_DB="$UDB" "$D/bin/worker-report.sh" --json)
ok "json includes usage document" "echo '$UJ' | jq -e '.usage.complete == true and .usage.totals.total == 106 and .merged_prs == 1' >/dev/null"
# shellcheck disable=SC2034 # UT is read inside eval
UT=$(FACTORY_LOG="$UL" FACTORY_USAGE_CLAUDE_DIR="$UC" FACTORY_USAGE_OPENCODE_DB="$UDB" "$D/bin/worker-report.sh")
ok "text report prints token lines per merged pull request" "echo \"\$UT\" | grep -q 'tokens per merged pull request: 1 fresh input, 2 cache write, 3 cache read, 100 output, 106 total' && echo \"\$UT\" | grep -q 'dev claude-sonnet-5: 1 fresh input, 2 cache write, 3 cache read, 100 output, 106 total'"
NOU=$(FACTORY_LOG="$UL" FACTORY_USAGE_CLAUDE_DIR="$UC" FACTORY_USAGE_OPENCODE_DB="$UDB" "$D/bin/worker-report.sh" --no-usage --json)
ok "--no-usage leaves usage null" "echo '$NOU' | jq -e '.usage == null' >/dev/null"
# shellcheck disable=SC2034 # onemiss is read inside eval
onemiss=$(FACTORY_LOG="$UL" FACTORY_USAGE_CLAUDE_DIR="$UC" FACTORY_USAGE_OPENCODE_DB="$T/no-db" "$D/bin/worker-report.sh")
ok "a missing source is named and totals marked incomplete" "echo \"\$onemiss\" | grep -q 'token source opencode: missing' && echo \"\$onemiss\" | grep -q 'incomplete' && echo \"\$onemiss\" | grep -q 'tokens per merged pull request:'"
echo '{"time":"'$NOW_ISO'","issue":"ENG-2","stage":"dev","event":"worker_start","dispatch":"ctx_none"}' > "$T/nomerge.jsonl"
# shellcheck disable=SC2034 # NOMERGE is read inside eval
NOMERGE=$(FACTORY_LOG="$T/nomerge.jsonl" FACTORY_USAGE_CLAUDE_DIR="$UC" FACTORY_USAGE_OPENCODE_DB="$UDB" "$D/bin/worker-report.sh" 2>&1)
ok "token lines print n/a when nothing merged" "echo \"\$NOMERGE\" | grep -q 'tokens per merged pull request: n/a'"
mkdir -p "$T/failbin"
cp "$D/bin/worker-report.sh" "$T/failbin/worker-report.sh"; chmod +x "$T/failbin/worker-report.sh"
printf '#!/bin/bash\nexit 1\n' > "$T/failbin/usage.sh"; chmod +x "$T/failbin/usage.sh"
rc=0; FAILOUT=$(FACTORY_LOG="$UL" "$T/failbin/worker-report.sh" 2>&1) || rc=$?
ok "a failing usage.sh keeps the report" "[ $rc = 0 ] && echo \"\$FAILOUT\" | grep -q 'tokens: not reported (usage.sh failed)' && echo \"\$FAILOUT\" | grep -q 'workers per merged pull request: 1'"
{
  echo '{"time":"'$NOW_ISO'","issue":"ENG-1","stage":"dev","event":"worker_start","dispatch":"ctx_ui"}'
  echo '{"time":"'$NOW_ISO'","issue":"ENG-1","stage":"dev","event":"merged","pr":7}'
  echo '{"time":"'$NOW_ISO'","issue":"ENG-1","stage":"dev","event":"merged","pr":8}'
} > "$T/twomerge.jsonl"
# shellcheck disable=SC2034 # TWOMERGE is read inside eval
TWOMERGE=$(FACTORY_LOG="$T/twomerge.jsonl" FACTORY_USAGE_CLAUDE_DIR="$UC" FACTORY_USAGE_OPENCODE_DB="$UDB" "$D/bin/worker-report.sh")
ok "stage token lines are per merged pull request" "echo \"\$TWOMERGE\" | grep -q 'tokens per merged pull request: 0.5 fresh input, 1 cache write, 1.5 cache read, 50 output, 53 total' && echo \"\$TWOMERGE\" | grep -q 'dev claude-sonnet-5: 0.5 fresh input, 1 cache write, 1.5 cache read, 50 output, 53 total'"
: "$FAILOUT"
echo "--- DEV-818: fix rounds by cause in text and JSON"
FIXL="$T/fixrounds.jsonl"
{
  echo '{"time":"'$NOW'","issue":"ENG-20","stage":"fix","result":"fix round recorded for PR 20","event":"fix_round","cause":"failed_check","pr":20,"dispatch":"fr1"}'
  echo '{"time":"'$NOW'","issue":"ENG-20","stage":"fix","result":"fix round recorded for PR 20","event":"fix_round","cause":"failed_check","pr":20,"dispatch":"fr1"}'
  echo '{"time":"'$NOW'","issue":"ENG-20","stage":"fix","result":"fix round recorded for PR 20","event":"fix_round","cause":"failed_check","pr":20,"dispatch":"fr1b"}'
  echo '{"time":"'$NOW'","issue":"ENG-20","stage":"fix","result":"fix round recorded for PR 20","event":"fix_round","cause":"review_finding","pr":20,"dispatch":"fr2"}'
  echo '{"time":"'$NOW'","issue":"ENG-20","stage":"fix","result":"fix round recorded for PR 20","event":"fix_round","cause":"conflict","pr":20,"dispatch":"fr3"}'
  echo '{"time":"'$NOW'","issue":"ENG-20","stage":"fix","result":"fix round recorded for PR 20","event":"fix_round","cause":"restart","pr":20,"dispatch":"fr4"}'
  echo '{"time":"'$NOW'","issue":"ENG-20","stage":"fix","result":"worker started m1 dispatch fr1","event":"worker_start","model":"m1","dispatch":"fr1"}'
  echo '{"time":"'$NOW'","issue":"ENG-20","stage":"fix","result":"worker started m1 dispatch wr1","event":"worker_start","model":"m1","dispatch":"wr1"}'
  echo '{"time":"'$NOW'","issue":"ENG-20","stage":"fix","result":"worker started m1 dispatch wr1","event":"worker_start","model":"m1","dispatch":"wr1"}'
  echo '{"time":"'$NOW'","issue":"ENG-21","stage":"fix","result":"worker started m1 dispatch wr2","event":"worker_start","model":"m1","dispatch":"wr2"}'
  echo '{"time":"'$NOW'","issue":"ENG-21","stage":"fix","result":"worker started m1 dispatch wr3","event":"worker_start","model":"m1","dispatch":"wr3"}'
  echo '{"time":"'$NOW'","issue":"ENG-21","stage":"dev","result":"worker started m1 dispatch dev1","event":"worker_start","model":"m1","dispatch":"dev1"}'
  echo '{"time":"'$OLD'","issue":"ENG-22","stage":"fix","result":"fix round recorded for PR 22","event":"fix_round","cause":"failed_check","pr":22,"dispatch":"oldfr"}'
  echo '{"time":"'$OLD'","issue":"ENG-22","stage":"fix","result":"worker started m1 dispatch oldwr","event":"worker_start","model":"m1","dispatch":"oldwr"}'
} > "$FIXL"
# shellcheck disable=SC2034 # read inside eval
FT=$(FACTORY_LOG="$FIXL" "$D/bin/worker-report.sh" 2>&1)
# shellcheck disable=SC2034 # read inside eval
FJ=$(FACTORY_LOG="$FIXL" "$D/bin/worker-report.sh" --json)
ok "text shows fix rounds total" "printf '%s\n' \"\$FT\" | grep -q '^fix rounds: 5$'"
ok "text shows each cause and zero causes" "printf '%s\n' \"\$FT\" | grep -q '^  failed check: 2$' && printf '%s\n' \"\$FT\" | grep -q '^  review finding: 1$' && printf '%s\n' \"\$FT\" | grep -q '^  conflict: 1$' && printf '%s\n' \"\$FT\" | grep -q '^  restart: 1$' && printf '%s\n' \"\$FT\" | grep -q '^  unknown: 0$'"
ok "text shows not recorded when above zero" "printf '%s\n' \"\$FT\" | grep -q '^  not recorded: 3$'"
ok "json has fix rounds total, every cause key and not recorded" "printf '%s\n' \"\$FJ\" | jq -e '.fix_rounds.total==5 and .fix_rounds.by_cause.failed_check==2 and .fix_rounds.by_cause.review_finding==1 and .fix_rounds.by_cause.conflict==1 and .fix_rounds.by_cause.restart==1 and .fix_rounds.by_cause.unknown==0 and (.fix_rounds.by_cause|keys|length)==5 and .fix_rounds.not_recorded==3' >/dev/null"
ok "a repeated fix_round dispatch is counted once and old lines outside the window are ignored" "printf '%s\n' \"\$FJ\" | jq -e '.fix_rounds.total==5' >/dev/null"
: > "$T/nofix.jsonl"
# shellcheck disable=SC2034 # read inside eval
NF=$(FACTORY_LOG="$T/nofix.jsonl" "$D/bin/worker-report.sh")
# shellcheck disable=SC2034 # read inside eval
NFJ=$(FACTORY_LOG="$T/nofix.jsonl" "$D/bin/worker-report.sh" --json)
ok "no fix rounds shows zero fix rounds, all five zero causes and hides not recorded" "printf '%s\n' \"\$NF\" | grep -q '^fix rounds: 0$' && printf '%s\n' \"\$NF\" | grep -q '^  failed check: 0$' && printf '%s\n' \"\$NF\" | grep -q '^  unknown: 0$' && ! printf '%s\n' \"\$NF\" | grep -q 'not recorded'"
ok "no fix rounds json still carries all five cause keys as zero" "printf '%s\n' \"\$NFJ\" | jq -e '.fix_rounds.total==0 and .fix_rounds.not_recorded==0 and (.fix_rounds.by_cause=={failed_check:0,review_finding:0,conflict:0,restart:0,unknown:0})' >/dev/null"


echo "--- DEV-870: merged rollups by day and repository"
POL="$T/policy.json"
jq -n '{repositories: {
  "Alpha App": {github: "acme/alpha", slug: "alpha"},
  "Beta": {github: "acme/beta"},
  "GitLab App": {forge: "gitlab", project: "group/sub/glrepo"}
}}' > "$POL"
NOW_EPOCH=$(date -u +%s)
DAY_EPOCH=$((NOW_EPOCH / 86400 * 86400))
DAY_START=$(epoch_to_iso "$DAY_EPOCH")
PREV_END=$(epoch_to_iso $((DAY_EPOCH - 1)))
ROLL=$T/roll.jsonl
{
  printf '{"time":"%s","project":"Alpha App","issue":"ENG-1","stage":"dev","event":"merged","pr":1}\n' "$PREV_END"
  printf '{"time":"%s","project":"Alpha App","issue":"ENG-1","stage":"dev","event":"merged","pr":1}\n' "$DAY_START"
  printf '{"time":"%s","project":"Alpha App","issue":"ENG-1","stage":"dev","event":"merged","pr":2}\n' "$DAY_START"
  printf '{"time":"%s","project":"Beta","issue":"ENG-2","stage":"dev","event":"merged","pr":3}\n' "$DAY_START"
  printf '{"time":"%s","project":"GitLab App","issue":"ENG-3","stage":"dev","event":"merged","pr":4}\n' "$DAY_START"
  printf '{"time":"%s","project":"Unknown Project","issue":"ENG-4","stage":"dev","event":"merged","pr":5}\n' "$DAY_START"
} > "$ROLL"
RJ=$(FACTORY_POLICY="$POL" FACTORY_LOG="$ROLL" "$D/bin/worker-report.sh" --json --no-usage --days 7)
ok "rollups are built from the unique merged pairs" "echo '$RJ' | jq -e '.merged_prs == 5 and .merged_tickets == 4' >/dev/null"
ok "per-day and per-repository counts each sum to merged_prs" "echo '$RJ' | jq -e '([.merged_by_day[].merged // 0] | add) == .merged_prs and ([.merged_by_repository[].merged] | add) == .merged_prs' >/dev/null"
PREV_DAY=${PREV_END%%T*}
TODAY_DAY=${DAY_START%%T*}
ok "UTC day edge puts the duplicate and the prior merge on the previous UTC day" "echo '$RJ' | jq -e --arg d1 '$PREV_DAY' --arg d2 '$TODAY_DAY' '(.merged_by_day | map(select(.day == \$d1)) | .[0].merged) == 1 and (.merged_by_day | map(select(.day == \$d2)) | .[0].merged) == 4' >/dev/null"
ok "one ticket with two pull requests contributes two merged pairs" "echo '$RJ' | jq -e '(.merged_by_repository | map(select(.project == \"Alpha App\")) | .[0].merged) == 2' >/dev/null"
ok "the policy maps project names to slugs including derived and GitLab slugs" "echo '$RJ' | jq -e '([.merged_by_repository[] | select(.project == \"Alpha App\") | .repository] == [\"alpha\"]) and ([.merged_by_repository[] | select(.project == \"Beta\") | .repository] == [\"beta\"]) and ([.merged_by_repository[] | select(.project == \"GitLab App\") | .repository] == [\"glrepo\"])' >/dev/null"
ok "an unknown project keeps its name with a null repository" "echo '$RJ' | jq -e '(.merged_by_repository | map(select(.project == \"Unknown Project\")) | .[0]) == {project:\"Unknown Project\", repository:null, merged:1}' >/dev/null"
ok "the first and last day and the first line's day are partial" "echo '$RJ' | jq -e --arg fd '$PREV_DAY' '(.merged_by_day | length) == 8 and .merged_by_day[0].partial == true and .merged_by_day[-1].partial == true and (.merged_by_day | map(select(.day == \$fd)) | .[0].partial) == true and ([.merged_by_day[] | select(.partial == true)] | length) == 3' >/dev/null"
ok "old worker-report json fields stay present with their values" "echo '$RJ' | jq -e --arg ft '$PREV_END' '(.days == 7) and ((.cutoff | type) == \"string\") and (.workers_total == 0) and (.workers_per_merged == 0) and ((.tickets | length) == 4) and (.unmerged_workers == 0) and (.by_stage == []) and (.fix_rounds.total == 0) and (.cost.total == null) and (.usage == null) and (.log_first_time == \$ft) and (.log_lines == 6) and (.policy_read == true)' >/dev/null"
# shellcheck disable=SC2034 # RT is read inside eval
RT=$(FACTORY_POLICY="$POL" FACTORY_LOG="$ROLL" "$D/bin/worker-report.sh" --no-usage)
ok "old text output stays unchanged and does not mention the new fields" "printf '%s\n' \"\$RT\" | grep -q '^Worker report, last 7 days$' && printf '%s\n' \"\$RT\" | grep -q 'workers per merged pull request: 0' && ! printf '%s\n' \"\$RT\" | grep -q 'merged_by_day' && ! printf '%s\n' \"\$RT\" | grep -q 'log_first_time'"
GAP=$T/gap.jsonl
FIRST3=$(utc_ago 3 d)
printf '{"time":"%s","project":"Alpha App","issue":"ENG-9","stage":"dev","event":"worker_start"}\n' "$FIRST3" > "$GAP"
GJ=$(FACTORY_POLICY="$POL" FACTORY_LOG="$GAP" "$D/bin/worker-report.sh" --json --no-usage --days 7)
FIRST_DAY=${FIRST3%%T*}
ok "days before the log starts are null and covered days with no merges are 0" "echo '$GJ' | jq -e --arg fd '$FIRST_DAY' '.log_lines == 1 and .merged_prs == 0 and (.merged_by_day | length) == 8 and (.merged_by_day[0].merged == null) and (.merged_by_day[0].partial == true) and (.merged_by_day[-1].merged == 0) and (.merged_by_day[-1].partial == true) and (.merged_by_day | map(select(.day == \$fd)) | .[0].merged) == 0 and (.merged_by_day | map(select(.day == \$fd)) | .[0].partial) == true and ([.merged_by_day[] | select(.merged == null)] | length) == 4' >/dev/null"
ok "unknown project rows survive a missing policy with null repositories" "FACTORY_POLICY='$T/no-policy.json' FACTORY_LOG='$ROLL' '$D/bin/worker-report.sh' --json --no-usage --days 7 | jq -e '.policy_read == false and (.merged_by_repository | length) == 4 and ([.merged_by_repository[].repository] | unique) == [null]' >/dev/null"
printf '{not json\n' > "$T/broken-policy.json"
ok "unknown project rows survive a broken policy with null repositories" "FACTORY_POLICY='$T/broken-policy.json' FACTORY_LOG='$ROLL' '$D/bin/worker-report.sh' --json --no-usage --days 7 | jq -e '.policy_read == false and ([.merged_by_repository[].repository] | unique) == [null]' >/dev/null"
ok "--days over 366 leaves merged_by_day null" "FACTORY_POLICY='$POL' FACTORY_LOG='$ROLL' '$D/bin/worker-report.sh' --json --no-usage --days 400 | jq -e '.merged_by_day == null and .merged_prs == 5' >/dev/null"
mkdir -p "$T/emptytmp"
FACTORY_POLICY="$POL" FACTORY_LOG="$ROLL" TMPDIR="$T/emptytmp" "$D/bin/worker-report.sh" --json --no-usage --days 7 >/dev/null
ok "--no-usage creates no temporary directory" "[ -z \"\$(find '$T/emptytmp' -mindepth 1 2>/dev/null)\" ]"
TSTAMP=$T/timestamps.jsonl
{
  printf '{"time":"not-a-time","project":"Alpha App","issue":"ENG-50","stage":"dev","event":"worker_start"}\n'
  printf '{"time":"2026-13-99T00:00:00Z","project":"Alpha App","issue":"ENG-51","stage":"dev","event":"worker_start"}\n'
  printf '{"time":"%s","project":"Alpha App","issue":"ENG-52","stage":"dev","event":"worker_start"}\n' "$NOW"
} > "$TSTAMP"
TJ=$(FACTORY_POLICY="$POL" FACTORY_LOG="$TSTAMP" "$D/bin/worker-report.sh" --json --no-usage --days 7)
ok "log_first_time is the earliest valid timestamp and log_lines skips broken ones" "echo '$TJ' | jq -e --arg now '$NOW' '.log_first_time == \$now and .log_lines == 1' >/dev/null"
printf '{"a":1} {"b":2}\n' > "$T/multi-policy.json"
MPJ=$(FACTORY_POLICY="$T/multi-policy.json" FACTORY_LOG="$ROLL" "$D/bin/worker-report.sh" --json --no-usage --days 7 2>"$T/mp.err"); MPRC=$?
ok "a policy with several JSON documents is ignored instead of failing" "[ $MPRC = 0 ] && [ ! -s '$T/mp.err' ] && echo '$MPJ' | jq -e '.policy_read == false and .merged_prs == 5 and ([.merged_by_repository[].repository] | unique) == [null]' >/dev/null"
FACTORY_POLICY="$T/multi-policy.json" FACTORY_LOG="$ROLL" "$D/bin/worker-report.sh" --no-usage > "$T/mp.txt" 2>"$T/mp-text.err"; MPTRC=$?
ok "a policy with several JSON documents also keeps the text report working" "[ $MPTRC = 0 ] && [ ! -s '$T/mp-text.err' ] && grep -q '^merged tickets: 4 (pull requests: 5)$' '$T/mp.txt'"
BIGPOL=$T/big-policy.json
jq -n '{repositories: (reduce range(0; 4000) as $i ({}; .["Project \($i)"] = {github: "acme/repo-\($i)"}))}' > "$BIGPOL"
BIGROLL=$T/bigroll.jsonl
printf '{"time":"%s","project":"Project 3999","issue":"ENG-70","stage":"dev","event":"merged","pr":70}\n' "$NOW" > "$BIGROLL"
BPJ=$(FACTORY_POLICY="$BIGPOL" FACTORY_LOG="$BIGROLL" "$D/bin/worker-report.sh" --json --no-usage --days 7 2>"$T/bp.err"); BPRC=$?
ok "a large policy is read through a file binding and still maps projects" "[ $BPRC = 0 ] && [ ! -s '$T/bp.err' ] && echo '$BPJ' | jq -e '.policy_read == true and (.merged_by_repository | map(select(.project == \"Project 3999\")) | .[0].repository) == \"repo-3999\"' >/dev/null"
LEGACY=$T/legacy-time.jsonl
printf '{"time":"zzz-handwritten","project":"Alpha App","issue":"ENG-60","stage":"dev","event":"worker_start"}\n' > "$LEGACY"
LJ=$(FACTORY_POLICY="$POL" FACTORY_LOG="$LEGACY" "$D/bin/worker-report.sh" --json --no-usage --days 7)
ok "non-timestamp strings are ignored before the cutoff comparison" "echo '$LJ' | jq -e '.workers_total == 0 and .log_lines == 0 and .log_first_time == null' >/dev/null"
# shellcheck disable=SC2034 # LT is read inside eval
LT=$(FACTORY_POLICY="$POL" FACTORY_LOG="$LEGACY" "$D/bin/worker-report.sh" --no-usage)
ok "text output also ignores non-timestamp strings" "printf '%s\n' \"\$LT\" | grep -q '^workers started: 0$'"

echo "--- DEV-824: estimated cost, unpriced models, tickets and assumptions"
c_user_dispatch() { # FILE SESSION TS CWD DISPATCH
  jq -cn --arg s "$2" --arg t "$3" --arg c "$4" --arg d "$5" \
    '{type:"user",sessionId:$s,timestamp:$t,cwd:$c,message:{role:"user",content:[{type:"text",text:("You are working inside Orca, a multi-agent IDE. You are a dispatched worker.\n--dispatch-id " + $d + " --type worker_done")}]}}' >> "$1"
}
c_assistant() { # FILE SESSION TS CWD MID MODEL IN CW CR OUT
  jq -cn --arg s "$2" --arg t "$3" --arg c "$4" --arg mid "$5" --arg m "$6" \
    --argjson i "$7" --argjson cw "$8" --argjson cr "$9" --argjson o "${10}" \
    '{type:"assistant",sessionId:$s,timestamp:$t,cwd:$c,message:{id:$mid,model:$m,usage:{input_tokens:$i,cache_creation_input_tokens:$cw,cache_read_input_tokens:$cr,output_tokens:$o}}}' >> "$1"
}
c_assistant_split() { # FILE SESSION TS CWD MID MODEL IN W5 W1 CR OUT
  jq -cn --arg s "$2" --arg t "$3" --arg c "$4" --arg mid "$5" --arg m "$6" \
    --argjson i "$7" --argjson w5 "$8" --argjson w1 "$9" --argjson cr "${10}" --argjson o "${11}" \
    '{type:"assistant",sessionId:$s,timestamp:$t,cwd:$c,message:{id:$mid,model:$m,usage:{input_tokens:$i,cache_creation_input_tokens:($w5+$w1),cache_creation:{ephemeral_5m_input_tokens:$w5,ephemeral_1h_input_tokens:$w1},cache_read_input_tokens:$cr,output_tokens:$o}}}' >> "$1"
}
c_init_db() { # DB
  sqlite3 "$1" "CREATE TABLE session_v2 (id TEXT, parent_id TEXT, directory TEXT, model TEXT); CREATE TABLE session_message (session_id TEXT, type TEXT, time_created INTEGER, data TEXT);"
}
CWS="/Users/test/orca/workspaces/repo/dev-1"
CLEAD="/Users/test/.orca/bots/factory-lead-2"

# Cost fixture A: merged priced usage, Factory Lead usage, and priced and unpriced unmatched usage.
CDIR="$T/cost-claude"; CDB="$T/cost.db"; CLOG="$T/cost-log.jsonl"
mkdir -p "$CDIR"; c_init_db "$CDB"
CNOW=$(date -u +%FT%TZ)
c_user_dispatch "$CDIR/s1.jsonl" s1 "$CNOW" "$CWS" ctx_c1
c_assistant_split "$CDIR/s1.jsonl" s1 "$CNOW" "$CWS" m1 claude-sonnet-5 1000000 1000000 1000000 1000000 1000000
c_assistant "$CDIR/s2.jsonl" s2 "$CNOW" "$CLEAD" m2 claude-opus-5-6 500000 0 0 0
c_assistant "$CDIR/s3.jsonl" s3 "$CNOW" "$CWS" m3 claude-haiku-5-5 1000 0 0 0
c_assistant "$CDIR/s4.jsonl" s4 "$CNOW" "$CWS" m4 claude-sonnet-5 500000 0 0 0
{
  echo '{"time":"'$CNOW'","issue":"DEV-824","stage":"dev","event":"worker_start","model":"m1","dispatch":"ctx_c1"}'
  echo '{"time":"'$CNOW'","issue":"DEV-824","stage":"finish","event":"merged","pr":7}'
} > "$CLOG"
# shellcheck disable=SC2034 # CA is read inside eval
CA=$(FACTORY_LOG="$CLOG" FACTORY_USAGE_CLAUDE_DIR="$CDIR" FACTORY_USAGE_OPENCODE_DB="$CDB" "$D/bin/worker-report.sh" 2>&1)
# shellcheck disable=SC2034 # CAJ is read inside eval
CAJ=$(FACTORY_LOG="$CLOG" FACTORY_USAGE_CLAUDE_DIR="$CDIR" FACTORY_USAGE_OPENCODE_DB="$CDB" "$D/bin/worker-report.sh" --json)
ok "estimate label prints the price date and both source links" "printf '%s\n' \"\$CA\" | grep -q '^estimated cost at list price in USD, may differ from the real bill (prices from 2026-12-29)\$' && printf '%s\n' \"\$CA\" | grep -q '^price source: https://platform.claude.com/docs/en/about-claude/pricing\$' && printf '%s\n' \"\$CA\" | grep -q '^price source: https://models.dev\$'"
ok "cost per merged pull request prints two decimals and the stage and model line" "printf '%s\n' \"\$CA\" | grep -q '^estimated cost per merged pull request: \$21.70 plus 1000 unpriced tokens\$' && printf '%s\n' \"\$CA\" | grep -q '^  dev claude-sonnet-5: \$18.70\$'"
ok "Factory Lead and unmatched costs print by model" "printf '%s\n' \"\$CA\" | grep -q '^estimated cost per merged pull request Factory Lead: \$2.00\$' && printf '%s\n' \"\$CA\" | grep -q '^  claude-opus-5-6: \$2.00\$' && printf '%s\n' \"\$CA\" | grep -q '^estimated cost per merged pull request unmatched: \$1.00 plus 1000 unpriced tokens\$' && printf '%s\n' \"\$CA\" | grep -q '^  claude-sonnet-5: \$1.00\$'"
ok "unpriced model is listed with its reason and no dollar zero" "printf '%s\n' \"\$CA\" | grep -q '^  claude-haiku-5-5: 1000 tokens, no rate or source was supplied; prompts over 100,000 tokens cost more, so it must be priced per request\$' && printf '%s\n' \"\$CA\" | grep -q '^  claude-haiku-5-5: unpriced (1000 tokens)\$' && ! printf '%s\n' \"\$CA\" | grep -q 'claude-haiku-5-5: \\\$0.00'"
ok "ticket list prints the merged ticket with its pull request" "printf '%s\n' \"\$CA\" | grep -q '^ten most expensive merged tickets (estimate):\$' && printf '%s\n' \"\$CA\" | grep -q '^  1. DEV-824: \$18.70, PR 7\$'"
ok "cost assumptions are always shown" "printf '%s\n' \"\$CA\" | grep -q '^cost assumptions:\$' && printf '%s\n' \"\$CA\" | grep -q 'cache writes of unknown type (all OpenCode usage, and Claude records without the 5 minute and 1 hour counts) are counted at the model.s normal input price, with 0 affected tokens' && printf '%s\n' \"\$CA\" | grep -q 'DeepSeek V4.1 Flash cache writes are counted at its input price, 0.15 USD per million tokens' && printf '%s\n' \"\$CA\" | grep -q 'Haiku 5.5 is unpriced, and prompts over 100,000 tokens cost more, so it needs a price per request' && printf '%s\n' \"\$CA\" | grep -q 'standard speed prices are used, and fast mode or other price changes are not included'"
ok "json carries the same estimated cost totals" "printf '%s\n' \"\$CAJ\" | jq -e '.usage.cost.totals.all.usd == 21.7 and .usage.cost.totals.all.unpriced_tokens == 1000 and .usage.cost.per_merged_pr.all.usd == 21.7' >/dev/null"
ok "a partial source marks the estimate incomplete" "printf '%s\n' \"\$onemiss\" | grep -q '^estimated cost: incomplete\$' && printf '%s\n' \"\$onemiss\" | grep -q 'estimated cost at list price'"

# Cost fixture B: two merged pull requests divide the cost and the ticket lists both.
BDIR="$T/cost-div-claude"; BDB="$T/cost-div.db"; BLOG="$T/cost-div.jsonl"
mkdir -p "$BDIR"; c_init_db "$BDB"
c_user_dispatch "$BDIR/s1.jsonl" s1 "$CNOW" "$CWS" ctx_d1
c_assistant "$BDIR/s1.jsonl" s1 "$CNOW" "$CWS" m1 claude-sonnet-5 1000000 0 0 0
{
  echo '{"time":"'$CNOW'","issue":"DEV-2","stage":"dev","event":"worker_start","model":"m1","dispatch":"ctx_d1"}'
  echo '{"time":"'$CNOW'","issue":"DEV-2","stage":"finish","event":"merged","pr":8}'
  echo '{"time":"'$CNOW'","issue":"DEV-2","stage":"finish","event":"merged","pr":9}'
} > "$BLOG"
# shellcheck disable=SC2034 # CB is read inside eval
CB=$(FACTORY_LOG="$BLOG" FACTORY_USAGE_CLAUDE_DIR="$BDIR" FACTORY_USAGE_OPENCODE_DB="$BDB" "$D/bin/worker-report.sh" 2>&1)
ok "cost is divided over two merged pull requests" "printf '%s\n' \"\$CB\" | grep -q '^estimated cost per merged pull request: \$1.00\$' && printf '%s\n' \"\$CB\" | grep -q '^  dev claude-sonnet-5: \$1.00\$'"
ok "ticket list shows every pull request for a ticket" "printf '%s\n' \"\$CB\" | grep -q '^  1. DEV-2: \$2.00, PR 8,9\$'"

# Cost fixture C: a value above zero that rounds to zero prints less than one cent.
EDIR="$T/cost-small-claude"; EDB="$T/cost-small.db"; ELOG="$T/cost-small.jsonl"
mkdir -p "$EDIR"; c_init_db "$EDB"
c_user_dispatch "$EDIR/s1.jsonl" s1 "$CNOW" "$CWS" ctx_e1
c_assistant "$EDIR/s1.jsonl" s1 "$CNOW" "$CWS" m1 claude-sonnet-5 1000 0 0 0
{
  echo '{"time":"'$CNOW'","issue":"DEV-3","stage":"dev","event":"worker_start","model":"m1","dispatch":"ctx_e1"}'
  echo '{"time":"'$CNOW'","issue":"DEV-3","stage":"finish","event":"merged","pr":10}'
} > "$ELOG"
# shellcheck disable=SC2034 # CC is read inside eval
CC=$(FACTORY_LOG="$ELOG" FACTORY_USAGE_CLAUDE_DIR="$EDIR" FACTORY_USAGE_OPENCODE_DB="$EDB" "$D/bin/worker-report.sh" 2>&1)
ok "a tiny cost prints less than one cent" "printf '%s\n' \"\$CC\" | grep -q '^estimated cost per merged pull request: less than \$0.01\$' && printf '%s\n' \"\$CC\" | grep -q '^  1. DEV-3: less than \$0.01, PR 10\$'"
ok "token lines print n/a with nothing merged" "printf '%s\n' \"\$NOMERGE\" | grep -q '^tokens per merged pull request: n/a'"
ok "cost lines print n/a with nothing merged" "printf '%s\n' \"\$NOMERGE\" | grep -q '^estimated cost per merged pull request: n/a (no merged changes)\$' && printf '%s\n' \"\$NOMERGE\" | grep -q '^estimated cost per merged pull request by stage and model: n/a (no merged changes)\$'"

# Cost fixture D: a partly unpriced ticket ranks below priced tickets and is marked unpriced.
FDIR="$T/cost-mix-claude"; FDB="$T/cost-mix.db"; FLOG="$T/cost-mix.jsonl"
mkdir -p "$FDIR"; c_init_db "$FDB"
c_user_dispatch "$FDIR/s1.jsonl" s1 "$CNOW" "$CWS" ctx_f1
c_assistant "$FDIR/s1.jsonl" s1 "$CNOW" "$CWS" m1 claude-sonnet-5 1000000 0 0 0
c_user_dispatch "$FDIR/s2.jsonl" s2 "$CNOW" "$CWS" ctx_f2
c_assistant "$FDIR/s2.jsonl" s2 "$CNOW" "$CWS" m2 claude-sonnet-5 100000000 0 0 0
c_user_dispatch "$FDIR/s3.jsonl" s3 "$CNOW" "$CWS" ctx_f3
c_assistant "$FDIR/s3.jsonl" s3 "$CNOW" "$CWS" m3 claude-haiku-5-5 1000 0 0 0
{
  echo '{"time":"'$CNOW'","issue":"DEV-301","stage":"dev","event":"worker_start","model":"m1","dispatch":"ctx_f1"}'
  echo '{"time":"'$CNOW'","issue":"DEV-302","stage":"dev","event":"worker_start","model":"m2","dispatch":"ctx_f2"}'
  echo '{"time":"'$CNOW'","issue":"DEV-302","stage":"dev","event":"worker_start","model":"m3","dispatch":"ctx_f3"}'
  echo '{"time":"'$CNOW'","issue":"DEV-301","stage":"finish","event":"merged","pr":31}'
  echo '{"time":"'$CNOW'","issue":"DEV-302","stage":"finish","event":"merged","pr":32}'
} > "$FLOG"
# shellcheck disable=SC2034 # CD is read inside eval
CD=$(FACTORY_LOG="$FLOG" FACTORY_USAGE_CLAUDE_DIR="$FDIR" FACTORY_USAGE_OPENCODE_DB="$FDB" "$D/bin/worker-report.sh" 2>&1)
ok "a partly unpriced ticket is marked and ranks below priced tickets" "printf '%s\n' \"\$CD\" | grep -q '^  1. DEV-301: \$2.00, PR 31\$' && printf '%s\n' \"\$CD\" | grep -q '^  2. DEV-302: \$200.00 plus 1000 unpriced tokens, PR 32\$'"

# Cost fixture E: an unpriced ticket beyond the top ten is counted.
GDIR="$T/cost-more-claude"; GDB="$T/cost-more.db"; GLOG="$T/cost-more.jsonl"
mkdir -p "$GDIR"; c_init_db "$GDB"
for i in 1 2 3 4 5 6 7 8 9 10; do
  c_user_dispatch "$GDIR/s$i.jsonl" "s$i" "$CNOW" "$CWS" "ctx_g$i"
  c_assistant "$GDIR/s$i.jsonl" "s$i" "$CNOW" "$CWS" "m$i" claude-sonnet-5 $((i * 1000000)) 0 0 0
  echo '{"time":"'$CNOW'","issue":"DEV-4'$i'","stage":"dev","event":"worker_start","model":"m'$i'","dispatch":"ctx_g'$i'"}' >> "$GLOG"
  echo '{"time":"'$CNOW'","issue":"DEV-4'$i'","stage":"finish","event":"merged","pr":'$((40 + i))'}' >> "$GLOG"
done
c_user_dispatch "$GDIR/s11.jsonl" s11 "$CNOW" "$CWS" ctx_g11
c_assistant "$GDIR/s11.jsonl" s11 "$CNOW" "$CWS" m11 claude-haiku-5-5 1000 0 0 0
{
  echo '{"time":"'$CNOW'","issue":"DEV-411","stage":"dev","event":"worker_start","model":"m11","dispatch":"ctx_g11"}'
  echo '{"time":"'$CNOW'","issue":"DEV-411","stage":"finish","event":"merged","pr":51}'
} >> "$GLOG"
# shellcheck disable=SC2034 # CE is read inside eval
CE=$(FACTORY_LOG="$GLOG" FACTORY_USAGE_CLAUDE_DIR="$GDIR" FACTORY_USAGE_OPENCODE_DB="$GDB" "$D/bin/worker-report.sh" 2>&1)
ok "an unpriced ticket beyond the top ten is counted" "printf '%s\n' \"\$CE\" | grep -q '^  1 more merged tickets include an unpriced model\$' && ! printf '%s\n' \"\$CE\" | grep -q '^  [0-9][0-9]*\\. DEV-411:'"

# Cost lines are omitted when usage is skipped or fails, and not reported when no source is readable.
# shellcheck disable=SC2034 # NOREAD is read inside eval
NOREAD=$(FACTORY_LOG="$UL" FACTORY_USAGE_CLAUDE_DIR="$T/no-cost-claude" FACTORY_USAGE_OPENCODE_DB="$T/no-cost.db" "$D/bin/worker-report.sh" 2>&1)
ok "no readable source prints estimated cost not reported" "printf '%s\n' \"\$NOREAD\" | grep -q '^estimated cost: not reported\$' && ! printf '%s\n' \"\$NOREAD\" | grep -q 'estimated cost at list price'"
# shellcheck disable=SC2034 # NOUT is read inside eval
NOUT=$(FACTORY_LOG="$UL" FACTORY_USAGE_CLAUDE_DIR="$UC" FACTORY_USAGE_OPENCODE_DB="$UDB" "$D/bin/worker-report.sh" --no-usage)
ok "--no-usage prints no estimated cost lines" "printf '%s\n' \"\$NOUT\" | grep -q 'workers per merged pull request: 1' && ! printf '%s\n' \"\$NOUT\" | grep -q 'estimated cost'"
ok "a failing usage.sh prints no estimated cost lines" "! printf '%s\n' \"\$FAILOUT\" | grep -q 'estimated cost'"
mkdir -p "$T/nocostbin"
cp "$D/bin/worker-report.sh" "$T/nocostbin/worker-report.sh"; chmod +x "$T/nocostbin/worker-report.sh"
cat > "$T/nocostbin/usage.sh" <<'EOF'
#!/bin/bash
printf '%s\n' '{"days":7,"cutoff":"2026-01-01T00:00:00Z","sources":[],"complete":true,"totals":null,"per_merged_pr":null,"rows":[],"unmatched":[]}'
EOF
chmod +x "$T/nocostbin/usage.sh"
# shellcheck disable=SC2034 # NOCOST is read inside eval
NOCOST=$(FACTORY_LOG="$T/empty.jsonl" "$T/nocostbin/worker-report.sh" 2>&1); rc=$?
ok "a usage document without cost prints estimated cost not reported" "[ $rc = 0 ] && printf '%s\n' \"\$NOCOST\" | grep -q '^estimated cost: not reported\$'"


echo "--- DEV-857: test reruns passed on the second try in text and JSON"
TRL="$T/test-reruns.jsonl"
{
  echo '{"time":"'$NOW'","issue":"ENG-30","stage":"merge","result":"test rerun passed: tests on abc123","event":"test_rerun_pass","check":"tests","commit":"abcdef1234567890","prs":[30],"jobs":[{"name":"tests","suites":["tests/a-suite.sh"],"tests":["a test"],"readable":true}]}'
  echo '{"time":"'$NOW'","issue":"DEV-31","stage":"merge","result":"test rerun passed: tests macOS on def456","event":"test_rerun_pass","check":"tests macOS","commit":"def4567890abcdef","prs":[31],"jobs":[{"name":"macOS suites 2","suites":[],"tests":[],"readable":false}]}'
  echo '{"time":"'$NOW'","issue":null,"stage":"merge","result":"test rerun passed: tests on batch","event":"test_rerun_pass","check":"tests","commit":"aabbccddeeff0011","issues":["DEV-32","DEV-33"],"prs":[32,33],"jobs":[{"name":"tests","suites":["tests/b-suite.sh"],"tests":["batch test"],"readable":true}]}'
  echo '{"time":"'$NOW'","event":"test_rerun_pass","commit":"missingcheck"}'
  echo '{"time":"'$OLD'","issue":"DEV-34","stage":"merge","event":"test_rerun_pass","check":"tests","commit":"oldoldoldold","prs":[34],"jobs":[]}'
} > "$TRL"
# shellcheck disable=SC2034 # TRJ is read inside eval
TRJ=$(FACTORY_LOG="$TRL" FACTORY_USAGE_CLAUDE_DIR="$T/no-claude" FACTORY_USAGE_OPENCODE_DB="$T/no-opencode.db" "$D/bin/worker-report.sh" --json)
ok "json lists each rerun pass once and ignores malformed and outside-window events" "echo '$TRJ' | jq -e '.test_reruns.total==3 and (.test_reruns.passes|length)==3 and .test_reruns.passes[0].check==\"tests\" and .test_reruns.passes[0].commit==\"abcdef1234567890\" and .test_reruns.passes[0].prs==[30] and .test_reruns.passes[0].issues==[\"ENG-30\"] and .test_reruns.passes[0].jobs[0].suites==[\"tests/a-suite.sh\"] and .test_reruns.passes[1].jobs[0].readable==false and .test_reruns.passes[2].issues==[\"DEV-32\",\"DEV-33\"] and .test_reruns.passes[2].prs==[32,33]' >/dev/null"
# shellcheck disable=SC2034 # TRT is read inside eval
TRT=$(FACTORY_LOG="$TRL" FACTORY_USAGE_CLAUDE_DIR="$T/no-claude" FACTORY_USAGE_OPENCODE_DB="$T/no-opencode.db" "$D/bin/worker-report.sh")
ok "text lists the count and each pass with suite and test names" "printf '%s\n' \"\$TRT\" | grep -q '^tests passed on the second try: 3\$' && printf '%s\n' \"\$TRT\" | grep -q 'tests on abcdef123456: tests: suites tests/a-suite.sh; tests a test'"
ok "unreadable names and batch issues appear in text" "printf '%s\n' \"\$TRT\" | grep -q 'tests macOS on def4567890ab: macOS suites 2: suite and test names were not readable' && printf '%s\n' \"\$TRT\" | grep -q 'DEV-32,DEV-33 PR 32,33 tests on aabbccddeeff: tests: suites tests/b-suite.sh; tests batch test'"
# shellcheck disable=SC2034 # NONEJ is read inside eval
NONEJ=$(FACTORY_LOG="$T/empty.jsonl" FACTORY_USAGE_CLAUDE_DIR="$T/no-claude" FACTORY_USAGE_OPENCODE_DB="$T/no-opencode.db" "$D/bin/worker-report.sh" --json)
ok "json shows zero rerun passes when there are none" "echo '$NONEJ' | jq -e '.test_reruns.total==0 and .test_reruns.passes==[]' >/dev/null"
# shellcheck disable=SC2034 # NONET is read inside eval
NONET=$(FACTORY_LOG="$T/empty.jsonl" FACTORY_USAGE_CLAUDE_DIR="$T/no-claude" FACTORY_USAGE_OPENCODE_DB="$T/no-opencode.db" "$D/bin/worker-report.sh")
ok "text still shows the rerun line with 0" "printf '%s\n' \"\$NONET\" | grep -q '^tests passed on the second try: 0\$'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
