#!/bin/bash
# tests/worker-report-suite.sh
# Tests bin/worker-report.sh against sample factory.jsonl data (read only, no network).
D="$(cd "$(dirname "$0")/.." && pwd)"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-worker-report.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT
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
echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
