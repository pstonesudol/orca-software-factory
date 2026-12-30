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

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
