#!/bin/bash
# tests/test-rerun-suite.sh [REPO_DIR]
# Stub tests for bin/test-rerun.sh: which checks qualify, log parsing, one recorded rerun request per commit,
# pass on rerun, second failure, moved commit, unreadable results, stopping at the active limit, batch state and
# the read only precheck helper. No live gh, jq only local files.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-test-rerun-suite.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
export T
mkdir -p "$T/sf/bin" "$T/claims" "$T/stub" "$T/log"
export CLAIM_BASE="$T/claims" STUB="$T/stub" POSTS="$T/log/posts" FAILCTL="$T/log/claimctl-fail"
: > "$POSTS"
cat > "$T/sf/bin/claimctl.sh" <<'EOS'
#!/bin/bash
[ -f "$FAILCTL" ] && { echo "claimctl stub failure" >&2; exit 2; }
cmd=$1; key=$2; name=$3; val=$4
f="$CLAIM_BASE/$key/state.json"
[ -f "$f" ] || exit 1
printf '%s' "$val" | jq -e 'type' >/dev/null 2>&1 || exit 2
jq --arg n "$name" --argjson v "$val" '.[$n]=$v' "$f" > "$f.tmp.$$" && mv "$f.tmp.$$" "$f"
EOS
chmod +x "$T/sf/bin/claimctl.sh"
SF="$T/sf"
FORGE=github
TR_BATCH=0
TR_PRS_JSON='[7]'
TR_PR=7
claim_dir() { printf '%s/%s\n' "$CLAIM_BASE" "$1"; }
log() { printf '%s|%s|%s|%s\n' "$1" "$2" "$3" "${4:-}" >> "$T/log/factory.log"; }
now_epoch() { date -u +%s; }
iso_to_epoch() {
  date -u -j -f "%Y-%m-%dT%H:%M:%SZ" "$1" +%s 2>/dev/null && return 0
  [[ "$1" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] || return 1
  date -u -d "$1" +%s 2>/dev/null
}
pre_merge_status() { printf '%s\n' "${TEST_PM_CTX:-tests macOS}"; }
checks_re_names() { printf '%s\n' "${TEST_CHECKS_NAMES:-tests}"; }
REQUIRED_COUNT=2
# shellcheck disable=SC2034 # read by bin/checks.sh
CHECKS_RE='^(tests|lint|PR title|PR description)$'
. "$D/bin/test-rerun.sh"

# ---- stubs for the forge layer ----
cr_view() { local h; [ -f "$STUB/head-fail" ] && return 1; h=$(cat "$STUB/head" 2>/dev/null || echo "${STUB_HEAD:-sha111111111111111111111111111111111111}"); printf '{"headSha":"%s"}\n' "$h"; }
cr_commit_runs() {
  [ -f "$STUB/runs-fail" ] && return 1
  local ids="" files=() f b id jf
  shopt -s nullglob
  for f in "$STUB"/run-*.json; do
    b=${f##*/run-}; b=${b%.json}; id=${b%-*}
    case ",$ids," in *",$id,"*) continue;; esac
    ids="$ids${ids:+,}$id"
    if [ -f "$STUB/run-$id.json" ]; then jf="$STUB/run-$id.json"; else jf="$STUB/run-$id-1.json"; fi
    files+=("$jf")
  done
  shopt -u nullglob
  [ ${#files[@]} -gt 0 ] || return 1
  jq -s 'sort_by(.createdAt // "") | reverse' "${files[@]}"
}
cr_run_detail() {
  local rid=$2 n f
  n=$(cat "$STUB/detail-$rid.count" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$STUB/detail-$rid.count"
  f="$STUB/run-$rid-$n.json"
  if [ -f "$STUB/run-$rid-fail" ]; then return 1; fi
  if [ -f "$f" ]; then cat "$f"; return 0; fi
  f="$STUB/run-$rid.json"; [ -f "$f" ] || return 1; cat "$f"
}
cr_run_jobs() { [ -f "$STUB/jobs-fail" ] && return 1; cat "$STUB/jobs-$2.json" 2>/dev/null || return 1; }
cr_job_log() { if [ -f "$STUB/log-fail-$2" ]; then return 1; fi; cat "$STUB/log-$2.txt" 2>/dev/null || return 1; }
cr_rerun_failed() {
  echo "$2" >> "$POSTS"
  if [ -f "$STUB/post-fail-$2" ]; then return 1; fi
  return 0
}
cr_commit_status_url() { [ -f "$STUB/status-url-fail" ] && return 1; cat "$STUB/status-url" 2>/dev/null || return 1; }
cr_cancel_run() { echo "$2" >> "$T/log/cancel"; return 0; }

mkstate() { mkdir -p "$CLAIM_BASE/$1"; [ -f "$CLAIM_BASE/$1/state.json" ] || echo '{}' > "$CLAIM_BASE/$1/state.json"; }
put_run() { # RID ATTEMPT STATUS CONCLUSION [SEQUENCE_INDEX]
  local rid=$1 a=$2 st=$3 c=$4 n=${5:-}
  printf '{"id":%s,"name":"CI","attempt":%s,"status":"%s","conclusion":"%s","headSha":"%s","createdAt":"2026-01-01T00:00:00Z"}\n' "$rid" "$a" "$st" "$c" "${STUB_HEAD:-sha111111111111111111111111111111111111}" > "$STUB/run-$rid${n:+-$n}.json"
}
put_jobs() { # RID JSON
  printf '%s\n' "$2" > "$STUB/jobs-$1.json"
}
reset_stub() {
  rm -rf "$STUB"; mkdir -p "$STUB"; : > "$POSTS"
  rm -f "$T/log/factory.log" "$T/log/cancel"
  export STUB_HEAD="sha111111111111111111111111111111111111"
}

echo "--- names"
for n in tests suites 'suites 4' 'macOS suites 1' 'tests macOS'; do
  is_test_check "$n"; ok "test group: $n" "[ $? = 0 ]"
done
for n in lint 'PR title' 'PR description' formula build latest; do
  is_test_check "$n" && rc=0 || rc=$?
  ok "not a test group: $n" "[ $rc = 1 ]"
done
TEST_PM_CTX='ci custom'; is_test_check 'ci custom'; ok "the configured preMergeStatus context always qualifies" "[ $? = 0 ]"
TEST_PM_CTX='tests macOS'

echo "--- log parsing"
parsed=$(printf '%s\n' \
  $'2026-01-02T00:00:01.1234567Z \033[31mFAILED: tests/a-suite.sh (exit 1)\033[0m' \
  $'2026-01-02T00:00:02.0000000Z \033[31mFAIL  a test name\033[0m' \
  $'2026-01-02T00:00:03.0000000Z a passing line mentions FAILED: tests/not-real.sh' \
  $'2026-01-02T00:00:04.0000000Z FAILED: tests/b-suite.sh (timed out after 60s)' \
  $'2026-01-02T00:00:05.0000000Z FAIL another test' \
  $'2026-01-02T00:00:06.0000000Z FAIL another test' | _tr_parse_log)
ok "parse finds two suites and two deduplicated tests, ignoring an unanchored FAILED" "printf '%s' '$parsed' | jq -e '(.suites == [\"tests/a-suite.sh\",\"tests/b-suite.sh\"]) and (.tests == [\"a test name\",\"another test\"]) and (.readable == true)' >/dev/null"
ok "parse drops control characters" "printf '2026-01-02T00:00:01.0000000Z FAIL\ttest one\r\n' | _tr_parse_log | jq -e '.tests == [\"test one\"]' >/dev/null || printf '2026-01-02T00:00:01.0000000Z FAIL  test one\r\n' | _tr_parse_log | jq -e '.tests == [\"test one\"]' >/dev/null"
empty=$(_tr_parse_log < /dev/null)
ok "an unreadable or empty log is readable false" "printf '%s' '$empty' | jq -e '.readable == false and (.tests|length)==0 and (.suites|length)==0' >/dev/null"

echo "--- state recorded before POST, one POST per sha"
reset_stub; rm -rf "$CLAIM_BASE/DEV-1"; mkstate DEV-1
SHA=sha111111111111111111111111111111111111
put_run 101 1 completed failure
put_jobs 101 '[{"id":11,"name":"tests","status":"completed","conclusion":"failure"}]'
printf '2026-01-02T00:00:01.0000000Z FAILED: tests/x-suite.sh (exit 1)\n2026-01-02T00:00:02.0000000Z FAIL  test x\n' > "$STUB/log-11.txt"
printf '%s\n' "$SHA" > "$STUB/head"
TR_PRS_JSON='[7]'; TR_PR=7; TR_BATCH=0
out=$(test_rerun_offer DEV-1 acme/repo "$SHA" ci tests 7)
ok "a failed test run is requested once" "[ '$out' = requested ] && [ \$(wc -l < '$POSTS' | tr -d ' ') = 1 ]"
ok "the entry is on the claim keyed by sha and check with the parsed names" "jq -e --arg s '$SHA' '.testReruns[\$s].tests | (.runId==101 and .attempt==1 and .phase==\"requested\" and .result==null and .jobs[0].suites==[\"tests/x-suite.sh\"] and .jobs[0].tests==[\"test x\"] and .jobs[0].readable==true)' '$CLAIM_BASE/DEV-1/state.json' >/dev/null"
out2=$(test_rerun_offer DEV-1 acme/repo "$SHA" ci tests 7)
ok "a second offer on the same commit sends no second POST" "[ '$out2' = wait ] && [ \$(wc -l < '$POSTS' | tr -d ' ') = 1 ]"

echo "--- POST failure with and without a raised attempt"
reset_stub; rm -rf "$CLAIM_BASE/DEV-2"; mkstate DEV-2
put_run 102 1 completed failure 1
put_run 102 2 in_progress none 2
put_jobs 102 '[{"id":21,"name":"tests","status":"completed","conclusion":"failure"}]'
printf '2026-01-02T00:00:01.0000000Z FAIL  test two\n' > "$STUB/log-21.txt"
touch "$STUB/post-fail-102"
out=$(test_rerun_offer DEV-2 acme/repo "$SHA" ci tests 7)
ok "a failed POST whose re-read shows a higher attempt counts as accepted" "[ '$out' = requested ] && jq -e --arg s '$SHA' '.testReruns[\$s].tests | (.result==null and .phase==\"requested\")' '$CLAIM_BASE/DEV-2/state.json' >/dev/null"
reset_stub; rm -rf "$CLAIM_BASE/DEV-2"; mkstate DEV-2
put_run 103 1 completed failure 1
put_run 103 1 completed failure 2
put_jobs 103 '[{"id":22,"name":"tests","status":"completed","conclusion":"failure"}]'
printf '2026-01-02T00:00:01.0000000Z FAIL  test three\n' > "$STUB/log-22.txt"
touch "$STUB/post-fail-103"
out=$(test_rerun_offer DEV-2 acme/repo "$SHA" ci tests 7)
ok "a failed POST without a raised attempt uses up the rerun and follows today's path" "[ '$out' = none ] && [ \$(wc -l < '$POSTS' | tr -d ' ') = 1 ] && jq -e --arg s '$SHA' '.testReruns[\$s].tests.result==\"fail\"' '$CLAIM_BASE/DEV-2/state.json' >/dev/null"
ok "a refused rerun never retries the POST" "out3=\$(test_rerun_offer DEV-2 acme/repo '$SHA' ci tests 7); [ \"\$out3\" = none ] && [ \$(wc -l < '$POSTS' | tr -d ' ') = 1 ]"

echo "--- pruning to 10 shas"
rm -rf "$CLAIM_BASE/DEV-3"; mkstate DEV-3
i=1; while [ "$i" -le 12 ]; do
  _tr_set_entry DEV-3 "sha$i" tests "{\"runId\":$i,\"attempt\":1,\"phase\":\"requested\",\"at\":\"2026-01-$(printf '%02d' "$i")T00:00:00Z\",\"jobs\":[],\"result\":null}"
  i=$((i+1))
done
ok "only the newest 10 shas stay on the claim" "jq -e '(.testReruns | length) == 10 and (.testReruns[\"sha12\"] != null) and (.testReruns[\"sha1\"] == null)' '$CLAIM_BASE/DEV-3/state.json' >/dev/null"

echo "--- failed state write means no POST"
reset_stub; rm -rf "$CLAIM_BASE/DEV-4"; mkstate DEV-4
put_run 104 1 completed failure
put_jobs 104 '[{"id":31,"name":"tests","status":"completed","conclusion":"failure"}]'
touch "$FAILCTL"
out=$(test_rerun_offer DEV-4 acme/repo "$SHA" ci tests 7)
rm -f "$FAILCTL"
ok "a failed state write sends no POST" "[ '$out' = none ] && [ ! -s '$POSTS' ]"

echo "--- moved commit and unreadable results"
reset_stub; rm -rf "$CLAIM_BASE/DEV-5"; mkstate DEV-5
put_run 105 1 completed failure
put_jobs 105 '[{"id":41,"name":"tests","status":"completed","conclusion":"failure"}]'
printf 'othersha' > "$STUB/head"
out=$(test_rerun_offer DEV-5 acme/repo "$SHA" ci tests 7)
ok "a moved head before the request sends no POST and records nothing" "[ '$out' = none ] && [ ! -s '$POSTS' ] && jq -e '.testReruns == null' '$CLAIM_BASE/DEV-5/state.json' >/dev/null"
reset_stub; rm -rf "$CLAIM_BASE/DEV-5"; mkstate DEV-5
touch "$STUB/run-106-fail"
put_jobs 106 '[{"id":42,"name":"tests","status":"completed","conclusion":"failure"}]'
printf '2026-01-02T00:00:01.0000000Z FAIL  test five\n' > "$STUB/log-42.txt"
out=$(test_rerun_offer DEV-5 acme/repo "$SHA" ci tests 7)
ok "an unreadable run sends no POST" "[ '$out' = none ] && [ ! -s '$POSTS' ]"

echo "--- eligibility: timed_out yes, cancelled no, lint job no"
reset_stub; rm -rf "$CLAIM_BASE/DEV-6"; mkstate DEV-6
put_run 107 1 completed failure
put_jobs 107 '[{"id":51,"name":"tests","status":"completed","conclusion":"timed_out"}]'
printf '2026-01-02T00:00:01.0000000Z FAILED: tests/t-suite.sh (timed out after 60s)\n' > "$STUB/log-51.txt"
out=$(test_rerun_offer DEV-6 acme/repo "$SHA" ci tests 7)
ok "a timed out test job is rerun" "[ '$out' = requested ] && [ \$(wc -l < '$POSTS' | tr -d ' ') = 1 ]"
reset_stub; rm -rf "$CLAIM_BASE/DEV-6"; mkstate DEV-6
put_run 108 1 completed failure
put_jobs 108 '[{"id":52,"name":"tests","status":"completed","conclusion":"cancelled"}]'
out=$(test_rerun_offer DEV-6 acme/repo "$SHA" ci tests 7)
ok "a job cancelled by someone else is not rerun" "[ '$out' = none ] && [ ! -s '$POSTS' ]"
reset_stub; rm -rf "$CLAIM_BASE/DEV-6"; mkstate DEV-6
put_run 109 1 completed failure
put_jobs 109 '[{"id":53,"name":"tests","status":"completed","conclusion":"failure"},{"id":54,"name":"lint","status":"completed","conclusion":"failure"}]'
printf '2026-01-02T00:00:01.0000000Z FAIL  test six\n' > "$STUB/log-53.txt"
out=$(test_rerun_offer DEV-6 acme/repo "$SHA" ci tests 7)
ok "a failed lint job in the same run blocks the rerun" "[ '$out' = none ] && [ ! -s '$POSTS' ]"
out=$(test_rerun_offer DEV-6 acme/repo "$SHA" ci 'lint' 7)
ok "a failing lint check itself is never rerun" "[ '$out' = none ] && [ ! -s '$POSTS' ]"

echo "--- pass on rerun, logged once, and second failure"
reset_stub; rm -rf "$CLAIM_BASE/DEV-7"; mkstate DEV-7
put_run 110 1 completed failure 1
put_run 110 2 in_progress none 2
put_run 110 2 completed success 3
put_jobs 110 '[{"id":61,"name":"tests","status":"completed","conclusion":"failure"}]'
printf '2026-01-02T00:00:01.0000000Z FAILED: tests/p-suite.sh (exit 1)\n2026-01-02T00:00:02.0000000Z FAIL  pass on retry test\n' > "$STUB/log-61.txt"
out=$(test_rerun_offer DEV-7 acme/repo "$SHA" ci tests 7)
p1=$(test_rerun_poll DEV-7 acme/repo "$SHA" ci)
ok "a rerun in flight stays unchanged" "[ '$out' = requested ] && printf '%s\n' '$p1' | grep -q '^inflight	tests$' && jq -e --arg s '$SHA' '.testReruns[\$s].tests.result==null' '$CLAIM_BASE/DEV-7/state.json' >/dev/null"
p2=$(test_rerun_poll DEV-7 acme/repo "$SHA" ci)
ok "a pass on the second try is reported and saved" "printf '%s\n' '$p2' | grep -q '^passed	tests$' && jq -e --arg s '$SHA' '.testReruns[\$s].tests.result==\"pass\"' '$CLAIM_BASE/DEV-7/state.json' >/dev/null"
p3=$(test_rerun_poll DEV-7 acme/repo "$SHA" ci)
ok "the pass is logged once with check, suite and test names" "[ -z '$p3' ] && [ \$(grep -c 'test_rerun_pass' '$T/log/factory.log') = 1 ] && grep -q 'test rerun passed: tests on sha111111111: tests: suites tests/p-suite.sh; tests pass on retry test' '$T/log/factory.log'"
# second failure
reset_stub; rm -rf "$CLAIM_BASE/DEV-8"; mkstate DEV-8
put_run 111 1 completed failure 1
put_run 111 2 in_progress none 2
put_run 111 2 completed failure 3
put_jobs 111 '[{"id":71,"name":"tests","status":"completed","conclusion":"failure"}]'
printf '2026-01-02T00:00:01.0000000Z FAIL  test eight\n' > "$STUB/log-71.txt"
out=$(test_rerun_offer DEV-8 acme/repo "$SHA" ci tests 7)
p1=$(test_rerun_poll DEV-8 acme/repo "$SHA" ci)
p2=$(test_rerun_poll DEV-8 acme/repo "$SHA" ci)
ok "a second failure is saved as fail" "[ '$out' = requested ] && printf '%s\n' '$p2' | grep -q '^failed	tests$' && jq -e --arg s '$SHA' '.testReruns[\$s].tests.result==\"fail\"' '$CLAIM_BASE/DEV-8/state.json' >/dev/null"
out2=$(test_rerun_offer DEV-8 acme/repo "$SHA" ci tests 7)
ok "after a second failure the offer stays on today's path with one POST" "[ '$out2' = none ] && [ \$(wc -l < '$POSTS' | tr -d ' ') = 1 ]"
# unreadable run while in flight
reset_stub; rm -rf "$CLAIM_BASE/DEV-9"; mkstate DEV-9
put_run 112 1 completed failure 1
put_jobs 112 '[{"id":81,"name":"tests","status":"completed","conclusion":"failure"}]'
printf '2026-01-02T00:00:01.0000000Z FAIL  test nine\n' > "$STUB/log-81.txt"
out=$(test_rerun_offer DEV-9 acme/repo "$SHA" ci tests 7)
touch "$STUB/run-112-fail"
p1=$(test_rerun_poll DEV-9 acme/repo "$SHA" ci)
ok "a failed run read while in flight reports readerr for a transient path" "[ '$out' = requested ] && printf '%s\n' '$p1' | grep -q '^readerr	tests$'"

echo "--- active limit stop and timed out cancelled jobs"
reset_stub; rm -rf "$CLAIM_BASE/DEV-10"; mkstate DEV-10
put_run 113 1 in_progress none 1
put_run 113 1 completed cancelled 2
put_run 113 2 in_progress none 3
put_run 113 2 completed success 4
put_jobs 113 '[{"id":91,"name":"tests","status":"in_progress","conclusion":null},{"id":92,"name":"suites 1","status":"in_progress","conclusion":null}]'
TEST_CHECKS_NAMES='tests' TR_BATCH=0
stop=$(test_rerun_stop_check DEV-10 acme/repo "$SHA" ci $'pending\ttests' 2>/dev/null)
# During stopping the run has no failed jobs yet; after cancel it ends cancelled and the cancelled job is treated as timed out
put_jobs 113 '[{"id":91,"name":"tests","status":"completed","conclusion":"cancelled"}]'
printf '2026-01-02T00:00:01.0000000Z FAILED: tests/stopped-suite.sh (timed out after 60s)\n2026-01-02T00:00:02.0000000Z FAIL  stopped test\n' > "$STUB/log-91.txt"
ok "a live test run at the active limit is marked stopping" "printf '%s\n' '$stop' | grep -q $'^stopping\t113\ttests$' && jq -e --arg s '$SHA' '.testReruns[\$s].tests | (.phase==\"stopping\" and .activeReset==true)' '$CLAIM_BASE/DEV-10/state.json' >/dev/null"
p1=$(test_rerun_poll DEV-10 acme/repo "$SHA" ci)
p2=$(test_rerun_poll DEV-10 acme/repo "$SHA" ci)
ok "the stopped run's cancelled job is rerun and the names are recorded" "printf '%s\n' '$p1' | grep -q '^inflight	tests$' && printf '%s\n' '$p2' | grep -q '^inflight	tests$' && [ \$(wc -l < '$POSTS' | tr -d ' ') = 1 ] && jq -e --arg s '$SHA' '.testReruns[\$s].tests | (.phase==\"requested\" and .jobs[0].suite==null and .jobs[0].name==\"tests\" and .jobs[0].suites==[\"tests/stopped-suite.sh\"] and .jobs[0].tests==[\"stopped test\"])' '$CLAIM_BASE/DEV-10/state.json' >/dev/null"
p3=$(test_rerun_poll DEV-10 acme/repo "$SHA" ci)
ok "the rerun after the stop passes and logs the rerun pass" "printf '%s\n' '$p3' | grep -q '^passed	tests$' && grep -q 'test_rerun_pass' '$T/log/factory.log'"

echo "--- batch state on every member and one batch pass line"
reset_stub; rm -rf "$CLAIM_BASE/DEV-11" "$CLAIM_BASE/DEV-12"; mkstate DEV-11; mkstate DEV-12
put_run 120 1 completed failure 1
put_run 120 2 in_progress none 2
put_run 120 2 completed success 3
put_jobs 120 '[{"id":95,"name":"tests","status":"completed","conclusion":"failure"}]'
printf '2026-01-02T00:00:01.0000000Z FAILED: tests/b-suite.sh (exit 1)\n2026-01-02T00:00:02.0000000Z FAIL  batch test one\n' > "$STUB/log-95.txt"
TR_BATCH=1 TR_PRS_JSON='[7,8]'
out=$(test_rerun_offer 'DEV-11 DEV-12' acme/repo "$SHA" ci tests '')
ok "a batch records the rerun on every kept member" "[ '$out' = requested ] && jq -e --arg s '$SHA' '.testReruns[\$s].tests.runId==120' '$CLAIM_BASE/DEV-11/state.json' >/dev/null && jq -e --arg s '$SHA' '.testReruns[\$s].tests.runId==120' '$CLAIM_BASE/DEV-12/state.json' >/dev/null"
p1=$(test_rerun_poll 'DEV-11 DEV-12' acme/repo "$SHA" ci)
p2=$(test_rerun_poll 'DEV-11 DEV-12' acme/repo "$SHA" ci)
ok "a batch pass logs one line with no issue, its issues and all its PRs" "printf '%s\n' '$p2' | grep -q '^passed	tests$' && [ \$(grep -c 'test_rerun_pass' '$T/log/factory.log') = 1 ] && grep -qF '|merge|test rerun passed: tests on sha111111111' '$T/log/factory.log' && grep -qF '\"issues\":[\"DEV-11\",\"DEV-12\"]' '$T/log/factory.log' && grep -qF '\"prs\":[7,8]' '$T/log/factory.log'"
ok "the batch pass is saved on every member" "jq -e --arg s '$SHA' '.testReruns[\$s].tests.result==\"pass\"' '$CLAIM_BASE/DEV-11/state.json' >/dev/null && jq -e --arg s '$SHA' '.testReruns[\$s].tests.result==\"pass\"' '$CLAIM_BASE/DEV-12/state.json' >/dev/null"
# a member that already has an entry blocks the batch rerun
reset_stub; rm -rf "$CLAIM_BASE/DEV-21" "$CLAIM_BASE/DEV-22"; mkstate DEV-21; mkstate DEV-22
jq -n --arg s "$SHA" '{testReruns:{($s):{tests:{runId:120,attempt:1,phase:"failed",at:"2026-01-01T00:00:00Z",jobs:[],result:"fail"}}}}' > "$CLAIM_BASE/DEV-22/state.json"
put_run 120 1 completed failure
put_jobs 120 '[{"id":95,"name":"tests","status":"completed","conclusion":"failure"}]'
out=$(test_rerun_offer 'DEV-21 DEV-22' acme/repo "$SHA" ci tests '')
ok "a batch member that already has an entry blocks the rerun and writes no POST" "[ '$out' = none ] && [ ! -s '$POSTS' ] && jq -e --arg s '$SHA' '.testReruns[\$s] == null' '$CLAIM_BASE/DEV-21/state.json' >/dev/null"

echo "--- batch second failure and unreadable run"
reset_stub; rm -rf "$CLAIM_BASE/DEV-23" "$CLAIM_BASE/DEV-24"; mkstate DEV-23; mkstate DEV-24
put_run 124 1 completed failure 1
put_run 124 2 in_progress none 2
put_run 124 2 completed failure 3
put_jobs 124 '[{"id":97,"name":"tests","status":"completed","conclusion":"failure"}]'
printf '2026-01-02T00:00:01.0000000Z FAIL  batch test fail\n' > "$STUB/log-97.txt"
TR_BATCH=1 TR_PRS_JSON='[7,8]'
out=$(test_rerun_offer 'DEV-23 DEV-24' acme/repo "$SHA" ci tests '')
p1=$(test_rerun_poll 'DEV-23 DEV-24' acme/repo "$SHA" ci)
p2=$(test_rerun_poll 'DEV-23 DEV-24' acme/repo "$SHA" ci)
ok "a batch second failure saves fail on every member with one POST" "[ '$out' = requested ] && printf '%s\n' '$p2' | grep -q '^failed	tests$' && [ \$(wc -l < '$POSTS' | tr -d ' ') = 1 ] && jq -e --arg s '$SHA' '.testReruns[\$s].tests.result==\"fail\"' '$CLAIM_BASE/DEV-23/state.json' >/dev/null && jq -e --arg s '$SHA' '.testReruns[\$s].tests.result==\"fail\"' '$CLAIM_BASE/DEV-24/state.json' >/dev/null"
out2=$(test_rerun_offer 'DEV-23 DEV-24' acme/repo "$SHA" ci tests '')
ok "a batch second failure sends no second POST" "[ '$out2' = none ] && [ \$(wc -l < '$POSTS' | tr -d ' ') = 1 ]"
reset_stub; rm -rf "$CLAIM_BASE/DEV-25" "$CLAIM_BASE/DEV-26"; mkstate DEV-25; mkstate DEV-26
put_run 125 1 completed failure
put_jobs 125 '[{"id":98,"name":"tests","status":"completed","conclusion":"failure"}]'
printf '2026-01-02T00:00:01.0000000Z FAIL  batch test unreadable\n' > "$STUB/log-98.txt"
touch "$STUB/run-125-fail"
TR_BATCH=1 TR_PRS_JSON='[7,8]'
out=$(test_rerun_offer 'DEV-25 DEV-26' acme/repo "$SHA" ci tests '')
ok "an unreadable run in a batch sends no POST and records nothing" "[ '$out' = none ] && [ ! -s '$POSTS' ] && jq -e '.testReruns == null' '$CLAIM_BASE/DEV-25/state.json' >/dev/null && jq -e '.testReruns == null' '$CLAIM_BASE/DEV-26/state.json' >/dev/null"

echo "--- active limit stop when the required tests check has no job yet"
reset_stub; rm -rf "$CLAIM_BASE/DEV-27"; mkstate DEV-27
put_run 127 1 in_progress none
put_jobs 127 '[{"id":99,"name":"suites 1","status":"in_progress","conclusion":null}]'
TR_BATCH=0
stop=$(test_rerun_stop_check DEV-27 acme/repo "$SHA" ci $'pass	build' 2>/dev/null)
ok "a missing required tests check maps to the unique live test-only run" "printf '%s\n' '$stop' | grep -q $'^stopping	127	tests$' && jq -e --arg s '$SHA' '.testReruns[\$s].tests.phase==\"stopping\"' '$CLAIM_BASE/DEV-27/state.json' >/dev/null"

echo "--- names unreadable in the pass log"
reset_stub; rm -rf "$CLAIM_BASE/DEV-13"; mkstate DEV-13
put_run 131 1 completed failure 1
put_run 131 2 in_progress none 2
put_run 131 2 completed success 3
put_jobs 131 '[{"id":96,"name":"tests","status":"completed","conclusion":"failure"}]'
touch "$STUB/log-fail-96"
TR_BATCH=0 TR_PRS_JSON='[7]'
out=$(test_rerun_offer DEV-13 acme/repo "$SHA" ci tests 7)
p1=$(test_rerun_poll DEV-13 acme/repo "$SHA" ci); p2=$(test_rerun_poll DEV-13 acme/repo "$SHA" ci)
ok "an unreadable job log still allows the rerun and the pass log says the names were not readable" "[ '$out' = requested ] && grep -q 'suite and test names were not readable' '$T/log/factory.log'"

echo "--- read only precheck helper"
reset_stub; rm -rf "$CLAIM_BASE/DEV-14"; mkstate DEV-14
jq -n --arg s "$SHA" '{testReruns:{($s):{tests:{runId:140,attempt:1,phase:"requested",at:"2026-01-01T00:00:00Z",jobs:[],result:null}}}}' > "$CLAIM_BASE/DEV-14/state.json"
put_run 140 2 in_progress none
test_rerun_precheck_live "$CLAIM_BASE/DEV-14/state.json" acme/repo "$SHA" tests; ok "precheck stays quiet while the rerun run is live" "[ $? = 0 ]"
put_run 140 2 completed success
test_rerun_precheck_live "$CLAIM_BASE/DEV-14/state.json" acme/repo "$SHA" tests; rc=$?
ok "precheck wakes once the rerun run has ended" "[ $rc = 1 ]"
put_run 140 2 in_progress none; touch "$STUB/run-140-fail"
test_rerun_precheck_live "$CLAIM_BASE/DEV-14/state.json" acme/repo "$SHA" tests; rc=$?
ok "precheck wakes when the run cannot be read" "[ $rc = 1 ]"
rm -f "$STUB/run-140-fail"
test_rerun_precheck_live "$CLAIM_BASE/DEV-14/state.json" acme/repo othersha tests; rc=$?
ok "precheck wakes when no entry exists for the head" "[ $rc = 1 ]"
test_rerun_precheck_live "$CLAIM_BASE/NOPE/state.json" acme/repo "$SHA" tests; rc=$?
ok "precheck wakes when the claim state is unreadable" "[ $rc = 1 ]"

echo "test-rerun-suite: $pass passed, $fail failed"
[ "$fail" = 0 ]
