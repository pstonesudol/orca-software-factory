#!/bin/bash
# shellcheck disable=SC2034,SC2154
# tests/remediate-rerun-suite.sh [REPO_DIR]
# DEV-857 automatic retry of failed test groups before a repair round in bin/remediate.sh.
# Stubbed suite for bin/remediate.sh; uses the shared stubs and fixture in tests/remediate-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/remediate-lib.sh"

actions_run_obj() { # RID ATTEMPT STATUS CONCLUSION [HEAD]
  jq -cn --argjson id "$1" --argjson a "$2" --arg st "$3" --arg c "$4" --arg h "${5:-def456}" '{id:$id,name:"CI",run_attempt:$a,status:$st,conclusion:(if $c=="" then null else $c end),head_sha:$h,created_at:"2026-01-01T00:00:00Z"}'
}
actions_set_runs() { # SHA RUN_OBJ...
  local sha=$1; shift
  printf '%s\n' "$@" | jq -s '{total_count:length, workflow_runs:.}' > "$STUB_ACTIONS_DIR/runs-$sha.raw"
}
actions_detail() { # RID ATTEMPT STATUS CONCLUSION [SEQ] [HEAD]
  local rid=$1 a=$2 st=$3 c=$4 n=${5:-} h=${6:-def456}
  actions_run_obj "$rid" "$a" "$st" "$c" "$h" > "$STUB_ACTIONS_DIR/run-detail-$rid${n:+-$n}.json"
}
actions_job_obj() { # ID NAME STATUS CONCLUSION
  jq -cn --argjson id "$1" --arg name "$2" --arg st "$3" --arg c "$4" '{id:$id,name:$name,status:$st,conclusion:(if $c=="" then null else $c end)}'
}
actions_jobs() { # RID JOB_OBJ...
  local rid=$1; shift
  printf '%s\n' "$@" | jq -s '{total_count:length, jobs:.}' > "$STUB_ACTIONS_DIR/run-jobs-$rid.raw"
}
actions_log() { printf '%s\n' "$2" > "$STUB_ACTIONS_DIR/job-log-$1.txt"; }

echo "--- DEV-857: one automatic test rerun before a repair round in bin/remediate.sh"
actions_reset() { rm -rf "$STUB_ACTIONS_DIR"; mkdir -p "$STUB_ACTIONS_DIR"; : > "$STUB_RERUN_LOG"; }
jq '.limits.maxRemediationAttempts=2 | .repositories["Test App"].requiredCheckCount=1 | .repositories["Test App"].checksRe="^(build|test)" | del(.repositories["Test App"].draftDuringQa)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
actions_set_runs def456 "$(actions_run_obj 900 1 completed failure)"
actions_detail 900 1 completed failure 1
actions_detail 900 2 in_progress none 2
actions_detail 900 2 completed failure 3
actions_jobs 900 "$(actions_job_obj 901 test completed failure)"
actions_log 901 $'2026-01-02T00:00:01.0000000Z FAILED: tests/remediate-suite.sh (exit 1)\n2026-01-02T00:00:02.0000000Z FAIL  remediate flake'
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]' run)
ok "a failing test check requests the rerun before any round, skips with no worker and charges no attempt" "[ $rc = 0 ] && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 1 ] && grep -qx 900 '$STUB_RERUN_LOG' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'skip ENG-1 PR 5: test rerun in progress for test' '$T/log/out' && jq -e '.attempts==0 and .testReruns.def456.test.phase==\"requested\" and .testReruns.def456.test.result==null' '$F' >/dev/null"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]' run)
ok "a later sweep while the rerun is in flight skips again with no new POST and no worker" "[ $rc = 0 ] && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 1 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'skip ENG-1 PR 5: test rerun in progress for test' '$T/log/out' && jq -e '.attempts==0' '$F' >/dev/null"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]' run)
ok "a second failure starts today's fix round, charges one attempt and sends no second POST" "[ $rc = 0 ] && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 1 ] && [ \"\$(grep -c '^orca orchestration worker-start' '$STUB_LOG')\" = 1 ] && jq -e '.attempts==1 and .testReruns.def456.test.result==\"fail\"' '$F' >/dev/null && grep -q 'failing required checks: test' '$SFT/tmp/ENG-1-fix.md'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# A later green sweep logs the pass and continues as today.
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
jq '.testReruns={def456:{test:{runId:910,attempt:1,phase:"requested",at:"'"$(date -u +%FT%TZ)"'",jobs:[{name:"test",suites:["tests/remediate-suite.sh"],tests:["remediate flake"],readable:true}],result:null}}}' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
actions_detail 910 2 completed success 1
actions_detail 910 2 completed success
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]' run)
ok "a later green sweep logs the rerun pass once and saves result pass" "[ $rc = 0 ] && [ \"\$(grep -c 'test_rerun_pass' '$SFT/logs/factory.jsonl')\" = 1 ] && grep -q 'test rerun passed: test on def456: test: suites tests/remediate-suite.sh; tests remediate flake' '$SFT/logs/factory.jsonl' && jq -e '.testReruns.def456.test.result==\"pass\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# A poll that saves a pass while the checks read still shows the stale failure row waits for a fresh green row instead
# of starting a repair round on the old snapshot.
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
jq '.testReruns={def456:{test:{runId:915,attempt:1,phase:"requested",at:"'"$(date -u +%FT%TZ)"'",jobs:[{name:"test",suites:["tests/remediate-suite.sh"],tests:["remediate flake"],readable:true}],result:null}}}' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
actions_detail 915 2 completed success 1
actions_detail 915 2 completed success
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]' run)
ok "a poll that saves a pass does not start a repair round on the stale failure row" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'waiting on CI (1 checks running)' '$T/log/out' && [ \"\$(grep -c 'test_rerun_pass' '$SFT/logs/factory.jsonl')\" = 1 ] && jq -e '.attempts==0 and .testReruns.def456.test.result==\"pass\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# Another blocker present means no rerun.
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]' run)
ok "another blocker beside the failing test check means no rerun, today's fix round starts" "[ $rc = 0 ] && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 0 ] && [ \"\$(grep -c '^orca orchestration worker-start' '$STUB_LOG')\" = 1 ] && jq -e '.attempts==1 and (.testReruns == null)' '$F' >/dev/null && grep -q 'unresolved review thread' '$SFT/tmp/ENG-1-fix.md'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# --dry prints WOULD only when the read-only offer check says the rerun would be requested, and writes nothing.
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
actions_set_runs def456 "$(actions_run_obj 930 1 completed failure)"
actions_detail 930 1 completed failure
actions_jobs 930 "$(actions_job_obj 931 test completed failure)"
actions_log 931 $'2026-01-02T00:00:01.0000000Z FAIL  dry rerun flake'
cp "$F" "$T/dry-rerun.before"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]' run_dry)
ok "--dry prints WOULD rerun failed tests and writes nothing" "[ $rc = 0 ] && grep -q 'WOULD rerun failed tests for ENG-1 PR 5: test' '$T/log/out' && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && cmp -s '$F' '$T/dry-rerun.before'"
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' run_dry)
ok "--dry does not rerun a non-test check name either" "[ $rc = 0 ] && ! grep -q 'WOULD rerun failed tests' '$T/log/out' && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 0 ]"
# An unreadable run or a job cancelled by someone else means the real sweep starts a fix round, so --dry prints no WOULD.
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
actions_set_runs def456 "$(actions_run_obj 932 1 completed failure)"
actions_jobs 932 "$(actions_job_obj 935 test completed failure)"
touch "$STUB_ACTIONS_DIR/run-detail-932.fail"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]' run_dry)
ok "--dry prints no WOULD when the run is unreadable" "[ $rc = 0 ] && ! grep -q 'WOULD rerun failed tests' '$T/log/out' && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 0 ]"
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
actions_set_runs def456 "$(actions_run_obj 933 1 completed failure)"
actions_detail 933 1 completed failure
actions_jobs 933 "$(actions_job_obj 934 test completed cancelled)"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]' run_dry)
ok "--dry prints no WOULD when a job was cancelled by someone else" "[ $rc = 0 ] && ! grep -q 'WOULD rerun failed tests' '$T/log/out' && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 0 ]"
# A still-live run answers wait before any dry-run request, so --dry prints no WOULD; the real sweep skips with no POST.
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
actions_set_runs def456 "$(actions_run_obj 945 1 in_progress "")"
actions_detail 945 1 in_progress ""
actions_jobs 945 "$(actions_job_obj 946 test completed failure)" "$(actions_job_obj 947 build in_progress "")"
cp "$F" "$T/dry-live.before"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]' run_dry)
ok "--dry prints no WOULD when the test run is still live and writes nothing" "[ $rc = 0 ] && ! grep -q 'WOULD rerun failed tests' '$T/log/out' && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && cmp -s '$F' '$T/dry-live.before'"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]' run)
ok "a live test run with no entry skips in progress and sends no POST" "[ $rc = 0 ] && grep -q 'skip ENG-1 PR 5: test rerun in progress for test' '$T/log/out' && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && cmp -s '$F' '$T/dry-live.before'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# F2: a saved pass does not hide a later failure on the same commit, which starts today's fix round with no POST.
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
jq '.testReruns={def456:{test:{runId:911,attempt:1,phase:"requested",at:"'"$(date -u +%FT%TZ)"'",jobs:[],result:"pass"}}}' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]' run)
ok "a saved pass followed by a later failure starts today's fix round with no new POST" "[ $rc = 0 ] && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 0 ] && [ \"\$(grep -c '^orca orchestration worker-start' '$STUB_LOG')\" = 1 ] && jq -e '.attempts==1 and .testReruns.def456.test.result==\"pass\"' '$F' >/dev/null && ! grep -q 'test rerun in progress' '$T/log/out'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# The configured preMergeStatus context as the sole failing required check is rerun through the pm path.
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
jq '.repositories["Test App"].checksRe="^(build|tests macOS)$" | .repositories["Test App"].requiredCheckCount=2 | .repositories["Test App"].preMergeStatus="tests macOS"' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
actions_set_runs def456 "$(actions_run_obj 950 1 completed failure)"
actions_detail 950 1 completed failure 1
actions_detail 950 2 completed success 2
actions_detail 950 2 completed success
actions_jobs 950 "$(actions_job_obj 951 "macOS suites 1" completed failure)"
actions_log 951 $'2026-01-02T00:00:01.0000000Z FAILED: tests/mac-suite.sh (exit 1)\n2026-01-02T00:00:02.0000000Z FAIL  mac remediate flake'
rc=$(STUB_COMMIT_STATUS_JSON='{"statuses":[{"context":"tests macOS","state":"failure","target_url":"https://github.com/acme/test-app/actions/runs/950"}]}' STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"tests macOS","state":"fail"}]' run)
ok "a failing macOS preMergeStatus context is rerun through the pm path before any round" "[ $rc = 0 ] && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 1 ] && grep -qx 950 '$STUB_RERUN_LOG' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'skip ENG-1 PR 5: test rerun in progress for tests macOS' '$T/log/out' && jq -e '.attempts==0 and .testReruns.def456[\"tests macOS\"].phase==\"requested\" and (.testReruns.def456.tests == null)' '$F' >/dev/null"
rc=$(STUB_COMMIT_STATUS_JSON='{"statuses":[{"context":"tests macOS","state":"success","target_url":"https://github.com/acme/test-app/actions/runs/950"}]}' STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"tests macOS","state":"pass"}]' run)
ok "a later green macOS sweep logs the rerun pass once" "[ $rc = 0 ] && [ \"\$(grep -c 'test_rerun_pass' '$SFT/logs/factory.jsonl')\" = 1 ] && grep -q 'test rerun passed: tests macOS on def456: macOS suites 1' '$SFT/logs/factory.jsonl' && jq -e '.testReruns.def456[\"tests macOS\"].result==\"pass\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
jq '.repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=1 | del(.repositories["Test App"].preMergeStatus)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"

# F6: checksRe includes the preMergeStatus context and a Linux test check fails beside it: both sides are offered.
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
jq '.repositories["Test App"].checksRe="^(test|tests macOS)$" | .repositories["Test App"].requiredCheckCount=2 | .repositories["Test App"].preMergeStatus="tests macOS"' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
actions_set_runs def456 "$(actions_run_obj 970 1 completed failure)" "$(actions_run_obj 960 1 completed failure)"
actions_detail 960 1 completed failure
actions_detail 970 1 completed failure
actions_jobs 960 "$(actions_job_obj 961 test completed failure)"
actions_jobs 970 "$(actions_job_obj 971 "macOS suites 1" completed failure)"
actions_log 961 $'2026-01-02T00:00:01.0000000Z FAIL  linux remediate flake'
actions_log 971 $'2026-01-02T00:00:01.0000000Z FAIL  mac remediate flake'
rc=$(STUB_COMMIT_STATUS_JSON='{"statuses":[{"context":"tests macOS","state":"failure","target_url":"https://github.com/acme/test-app/actions/runs/970"}]}' STUB_CHECKS_JSON='[{"name":"test","state":"fail"},{"name":"tests macOS","state":"fail"}]' run)
ok "F6: the context and a Linux test check failing together request both reruns before any round" "[ $rc = 0 ] && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 2 ] && grep -qx 960 '$STUB_RERUN_LOG' && grep -qx 970 '$STUB_RERUN_LOG' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'skip ENG-1 PR 5: test rerun in progress for test,tests macOS' '$T/log/out' && jq -e '.attempts==0 and .testReruns.def456.test.phase==\"requested\" and .testReruns.def456[\"tests macOS\"].phase==\"requested\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
jq '.repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=1 | del(.repositories["Test App"].preMergeStatus)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"

# Two Linux test checks failing together are offered with newline separated names, never a literal plus prefix.
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
jq '.repositories["Test App"].checksRe="^(test|tests Linux 2)$" | .repositories["Test App"].requiredCheckCount=2' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
actions_set_runs def456 "$(actions_run_obj 980 1 completed failure)"
actions_detail 980 1 completed failure
actions_jobs 980 "$(actions_job_obj 981 test completed failure)" "$(actions_job_obj 982 "tests Linux 2" completed failure)"
actions_log 981 $'2026-01-02T00:00:01.0000000Z FAIL  linux one remediate flake'
actions_log 982 $'2026-01-02T00:00:01.0000000Z FAIL  linux two remediate flake'
rc=$(STUB_CHECKS_JSON='[{"name":"test","state":"fail"},{"name":"tests Linux 2","state":"fail"}]' run)
ok "two failing Linux test checks are both offered and recorded with no plus prefix" "[ $rc = 0 ] && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 1 ] && grep -qx 980 '$STUB_RERUN_LOG' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'skip ENG-1 PR 5: test rerun in progress for test,tests Linux 2' '$T/log/out' && jq -e '.attempts==0 and (.testReruns.def456 | keys | sort) == [\"test\",\"tests Linux 2\"]' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
jq '.repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=1 | del(.repositories["Test App"].preMergeStatus)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"

# A GitHub matrix test check name with a comma is read whole from the tab separated check lines, never split.
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
jq '.repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
actions_set_runs def456 "$(actions_run_obj 990 1 completed failure)"
actions_detail 990 1 completed failure 1
actions_detail 990 2 in_progress none 2
actions_detail 990 2 completed failure 3
actions_jobs 990 "$(actions_job_obj 991 "test (ubuntu-latest, 20)" completed failure)"
actions_log 991 $'2026-01-02T00:00:01.0000000Z FAIL  comma check flake'
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test (ubuntu-latest, 20)","state":"fail"}]' run)
ok "a failing test check name holding a comma requests its rerun with no worker start" "[ $rc = 0 ] && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 1 ] && grep -qx 990 '$STUB_RERUN_LOG' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'skip ENG-1 PR 5: test rerun in progress for test (ubuntu-latest, 20)' '$T/log/out' && jq -e '.attempts==0 and .testReruns.def456[\"test (ubuntu-latest, 20)\"].phase==\"requested\"' '$F' >/dev/null"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test (ubuntu-latest, 20)","state":"fail"}]' run)
ok "an in-flight rerun for a test check name holding a comma is recognised on the next sweep" "[ $rc = 0 ] && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 1 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'skip ENG-1 PR 5: test rerun in progress for test (ubuntu-latest, 20)' '$T/log/out' && jq -e '.attempts==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# A stale in-flight entry follows today's path and still sends no POST.
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
jq '.testReruns={def456:{test:{runId:920,attempt:1,phase:"requested",at:"2020-01-01T00:00:00Z",jobs:[],result:null}}}' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]' run)
ok "a stale in-flight entry follows today's path, starts the fix round and never sends a POST" "[ $rc = 0 ] && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 0 ] && [ \"\$(grep -c '^orca orchestration worker-start' '$STUB_LOG')\" = 1 ] && jq -e '.attempts==1 and .testReruns.def456.test.phase==\"requested\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1


echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
