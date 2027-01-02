#!/bin/bash
# shellcheck disable=SC2034,SC2154
# tests/merge-rerun-suite.sh [REPO_DIR]
# DEV-857 automatic retry of failed test groups in bin/merge.sh (Linux and macOS paths).
# Stubbed suite for bin/merge.sh; uses the shared stubs and fixture in tests/merge-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/merge-lib.sh"

set_check_policy() { jq --arg re "$1" --argjson n "$2" '.repositories["Test App"].checksRe=$re | .repositories["Test App"].requiredCheckCount=$n' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"; }
actions_reset() { rm -rf "$T/actions" "$T/checks"; mkdir -p "$T/actions" "$T/checks"; : > "$STUB_LOG.rerun"; : > "$STUB_LOG.cancel"; rm -f "$STUB_LOG.merge"; }
actions_run_obj() { # RID ATTEMPT STATUS CONCLUSION [HEAD]
  jq -cn --argjson id "$1" --argjson a "$2" --arg st "$3" --arg c "$4" --arg h "${5:-abc123}" '{id:$id,name:"CI",run_attempt:$a,status:$st,conclusion:(if $c=="" then null else $c end),head_sha:$h,created_at:"2026-01-01T00:00:00Z"}'
}
actions_set_runs() { # SHA RUN_OBJ...
  local sha=$1; shift
  printf '%s\n' "$@" | jq -s '{total_count:length, workflow_runs:.}' > "$T/actions/runs-$sha.raw"
}
actions_detail() { # RID ATTEMPT STATUS CONCLUSION [SEQ] [HEAD]
  local rid=$1 a=$2 st=$3 c=$4 n=${5:-} h=${6:-abc123}
  actions_run_obj "$rid" "$a" "$st" "$c" "$h" > "$T/actions/run-detail-$rid${n:+-$n}.json"
}
actions_job_obj() { # ID NAME STATUS CONCLUSION
  jq -cn --argjson id "$1" --arg name "$2" --arg st "$3" --arg c "$4" '{id:$id,name:$name,status:$st,conclusion:(if $c=="" then null else $c end)}'
}
actions_jobs() { # RID JOB_OBJ...
  local rid=$1; shift
  printf '%s\n' "$@" | jq -s '{total_count:length, jobs:.}' > "$T/actions/run-jobs-$rid${STUB_JOBS_SEQ_SUFFIX:-}.raw"
}
actions_log() { # JID TEXT
  printf '%s\n' "$2" > "$T/actions/job-log-$1.txt"
}
checks_seq() { # READ_NUMBER JSON
  printf '%s\n' "$2" > "$T/checks/checks-$1.json"
}
checks_last() { printf '%s\n' "$1" > "$T/checks/checks-last.json"; }

echo "--- DEV-857: one automatic rerun of failed test groups in bin/merge.sh"
set_repo_pol '.enabled=true | .merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | del(.repositories["Test App"].preMergeStatus, .repositories["Test App"].preMergeStatusLabel, .repositories["Test App"].preMergeStatusWaitMinutes) | .repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=2'

# Linux pass on rerun: one POST, pass logged once with names, same head merged, counters and approval kept, no label.
actions_reset
actions_set_runs abc123 "$(actions_run_obj 500 1 completed failure)"
actions_detail 500 1 completed failure 1
actions_detail 500 2 completed success 2
actions_detail 500 2 completed success
actions_jobs 500 "$(actions_job_obj 501 test completed failure)"
actions_log 501 $'2026-01-02T00:00:01.0000000Z FAILED: tests/a-suite.sh (exit 1)\n2026-01-02T00:00:02.0000000Z FAIL  a flaky test'
checks_seq 1 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'
fresh_claim
jq '.attempts=1 | .clashRounds=2 | .extraReviewRounds=3' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/ch" && mv "$T/ch" "$SF/state/claims/test-app/ENG-1/state.json"
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean run)
ok "Linux pass on rerun merges the same head with one POST and logs the pass once with suite and test names" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && grep -qx 500 '$STUB_LOG.rerun' && [ \"\$(grep -c 'test_rerun_pass' '$SF/logs/factory.jsonl')\" = 1 ] && grep -q 'test rerun passed: test on abc123: test: suites tests/a-suite.sh; tests a flaky test' '$SF/logs/factory.jsonl'"
ok "Linux rerun pass keeps attempts, clashRounds and the approval and adds no label" "jq -e '.attempts==1 and .clashRounds==2 and .extraReviewRounds==3 and .reviewApproved==true and .testReruns.abc123.test.result==\"pass\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q -- '--add-label ci: macos' '$STUB_LOG'"

# Linux second failure: today's message and exit 2, one POST; a second merge on the same commit sends none.
actions_reset
actions_set_runs abc123 "$(actions_run_obj 510 1 completed failure)"
actions_detail 510 1 completed failure 1
actions_detail 510 2 completed failure 2
actions_detail 510 2 completed failure
actions_jobs 510 "$(actions_job_obj 511 test completed failure)"
actions_log 511 $'2026-01-02T00:00:01.0000000Z FAIL  still broken test'
checks_seq 1 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean run)
ok "Linux second failure exits 2 with today's CI failed message and exactly one POST" "[ $rc = 2 ] && grep -q 'CI failed' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && jq -e '.testReruns.abc123.test.result==\"fail\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean run)
ok "a second merge.sh on the same failed commit sends no second POST" "[ $rc = 2 ] && grep -q 'CI failed' '$T/out' && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && [ ! -e '$STUB_LOG.merge' ]"

# Moved commit before the request: no POST and no merge.
actions_reset
actions_set_runs abc123 "$(actions_run_obj 520 1 completed failure)"
actions_detail 520 1 completed failure
actions_jobs 520 "$(actions_job_obj 521 test completed failure)"
actions_log 521 $'2026-01-02T00:00:01.0000000Z FAIL  old head test'
checks_seq 1 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean STUB_HEAD_MOVE_AFTER=1 STUB_HEAD_MOVED_TO=def456 run)
ok "a moved commit before the request sends no POST and never merges" "[ $rc = 2 ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 0 ] && [ ! -e '$STUB_LOG.merge' ] && jq -e '.testReruns == null' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"

# Moved commit during the rerun: the old result is never merged.
actions_reset
actions_set_runs abc123 "$(actions_run_obj 530 1 completed failure)"
actions_detail 530 1 completed failure 1
actions_detail 530 2 in_progress none 2
actions_detail 530 2 in_progress none
actions_jobs 530 "$(actions_job_obj 531 test completed failure)"
actions_log 531 $'2026-01-02T00:00:01.0000000Z FAIL  moving head test'
checks_seq 1 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean STUB_HEAD_MOVE_AFTER=2 STUB_HEAD_MOVED_TO=def456 run)
ok "a commit that moves during the rerun never merges the old result" "[ $rc -ne 0 ] && [ ! -e '$STUB_LOG.merge' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ]"

# Unreadable run and unreadable jobs: no POST and today's path.
actions_reset
actions_set_runs abc123 "$(actions_run_obj 540 1 completed failure)"
touch "$T/actions/run-detail-540.fail"
checks_seq 1 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean run)
ok "an unreadable run sends no POST and follows today's CI failed path" "[ $rc = 2 ] && grep -q 'CI failed' '$T/out' && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 0 ] && [ ! -e '$STUB_LOG.merge' ]"
actions_reset
actions_set_runs abc123 "$(actions_run_obj 541 1 completed failure)"
actions_detail 541 1 completed failure
touch "$T/actions/run-jobs-541.fail"
checks_seq 1 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean run)
ok "unreadable jobs send no POST and follow today's CI failed path" "[ $rc = 2 ] && grep -q 'CI failed' '$T/out' && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 0 ] && [ ! -e '$STUB_LOG.merge' ]"

# Unreadable check result: no POST and today's timeout path.
actions_reset
actions_set_runs abc123 "$(actions_run_obj 542 1 completed failure)"
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean STUB_CHECKS_FAIL_AFTER=0 FACTORY_CI_POLL_SECONDS=2400 run)
ok "an unreadable check result sends no POST and takes today's timeout path" "[ $rc = 2 ] && grep -q 'CI timeout' '$T/out' && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 0 ] && [ ! -e '$STUB_LOG.merge' ]"

# Lint failing alone, and lint failing together with tests: never rerun.
set_check_policy '^(lint|tests)$' 2
actions_reset
checks_last '[{"name":"lint","state":"fail"},{"name":"tests","state":"pass"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean run)
ok "failing lint alone sends no POST and follows today's CI failed path" "[ $rc = 2 ] && grep -q 'CI failed' '$T/out' && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 0 ] && [ ! -e '$STUB_LOG.merge' ]"
checks_last '[{"name":"lint","state":"fail"},{"name":"tests","state":"fail"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean run)
ok "lint failing beside tests sends no POST and follows today's CI failed path" "[ $rc = 2 ] && grep -q 'CI failed' '$T/out' && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 0 ] && [ ! -e '$STUB_LOG.merge' ]"
set_check_policy '^(build|test)$' 2

# Stale fail row while the new attempt is live is not a second failure; a vanished row is not a pass.
actions_reset
actions_set_runs abc123 "$(actions_run_obj 550 1 completed failure)"
actions_detail 550 1 completed failure 1
actions_detail 550 2 completed success 2
actions_detail 550 2 completed success
actions_jobs 550 "$(actions_job_obj 551 test completed failure)"
actions_log 551 $'2026-01-02T00:00:01.0000000Z FAIL  stale row test'
checks_seq 1 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_seq 2 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_seq 3 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean run)
ok "a stale fail row while the new attempt passed is not a second failure and the merge still happens" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && ! grep -q 'CI failed' '$T/out' && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && [ \"\$(grep -c 'test_rerun_pass' '$SF/logs/factory.jsonl')\" = 1 ]"

actions_reset
actions_set_runs abc123 "$(actions_run_obj 560 1 completed failure)"
actions_detail 560 1 completed failure 1
actions_detail 560 2 completed success 2
actions_detail 560 2 completed success
actions_jobs 560 "$(actions_job_obj 561 test completed failure)"
actions_log 561 $'2026-01-02T00:00:01.0000000Z FAIL  vanished row test'
checks_seq 1 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_seq 2 '[{"name":"build","state":"pass"}]'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean run)
ok "a covered row that vanishes is not a pass: the wait continues for the fresh row before merging" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && [ \"\$(cat '$T/checks/count')\" -ge 6 ]"

# A timed out test job is rerun.
actions_reset
actions_set_runs abc123 "$(actions_run_obj 570 1 completed failure)"
actions_detail 570 1 completed failure 1
actions_detail 570 2 completed success 2
actions_detail 570 2 completed success
actions_jobs 570 "$(actions_job_obj 571 test completed timed_out)"
actions_log 571 $'2026-01-02T00:00:01.0000000Z FAILED: tests/slow-suite.sh (timed out after 60s)'
checks_seq 1 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean run)
ok "a timed out test job is rerun once and the pass is logged" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && grep -q 'test rerun passed: test on abc123: test: suites tests/slow-suite.sh' '$SF/logs/factory.jsonl'"

# Active limit with time left stops the live test run once and reruns its failed jobs.
set_repo_pol '.enabled=true | .merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | del(.repositories["Test App"].preMergeStatus, .repositories["Test App"].preMergeStatusLabel, .repositories["Test App"].preMergeStatusWaitMinutes) | .repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=2 | .merge.ciTotalWaitMaxMinutes=43'
actions_reset
actions_set_runs abc123 "$(actions_run_obj 580 1 in_progress "")"
actions_detail 580 1 in_progress "" 1
actions_detail 580 1 completed cancelled 2
actions_detail 580 2 completed success 3
actions_detail 580 2 completed success
actions_jobs 580 "$(actions_job_obj 581 test in_progress "")"
cp "$T/actions/run-jobs-580.raw" "$T/actions/run-jobs-580-1.raw"
cp "$T/actions/run-jobs-580.raw" "$T/actions/run-jobs-580-2.raw"
actions_jobs 580 "$(actions_job_obj 581 test completed cancelled)"
cp "$T/actions/run-jobs-580.raw" "$T/actions/run-jobs-580-3.raw"
rm -f "$T/actions/run-jobs-580.raw"
actions_log 581 $'2026-01-02T00:00:01.0000000Z FAILED: tests/stopped-suite.sh (timed out after 60s)'
_r=1; while [ "$_r" -le 41 ]; do checks_seq "$_r" '[{"name":"build","state":"pass"},{"name":"test","state":"pending"}]'; _r=$((_r+1)); done
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean DRY_MERGE=1 FACTORY_CI_POLL_SECONDS=60 STUB_RUN_JOBS_SEQ=1 run)
ok "the active limit with time left stops the run, reruns its cancelled jobs once and reaches the merge step" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && grep -qx 580 '$STUB_LOG.rerun' && grep -qx 580 '$STUB_LOG.cancel' && grep -q 'test rerun: active limit reached, stopping run 580' '$SF/logs/factory.jsonl' && grep -q 'test_rerun_pass' '$SF/logs/factory.jsonl'"

# A failed test check with a sibling job still running in the same workflow counts as active time, so the active limit
# still reaches the stop-and-rerun path instead of freezing until the overall timeout.
set_repo_pol '.enabled=true | .merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | del(.repositories["Test App"].preMergeStatus, .repositories["Test App"].preMergeStatusLabel, .repositories["Test App"].preMergeStatusWaitMinutes) | .repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=2 | .merge.ciTotalWaitMaxMinutes=43'
actions_reset
actions_set_runs abc123 "$(actions_run_obj 585 1 in_progress "")"
_inprog_job=$(jq -cn '{total_count:1,jobs:[{id:586,name:"test",status:"in_progress",conclusion:null}]}')
_cancelled_job=$(jq -cn '{total_count:1,jobs:[{id:586,name:"test",status:"completed",conclusion:"cancelled"}]}')
_i=1; while [ "$_i" -le 42 ]; do printf '%s\n' "$_inprog_job" > "$T/actions/run-jobs-585-$_i.raw"; _i=$((_i+1)); done
printf '%s\n' "$_cancelled_job" > "$T/actions/run-jobs-585-43.raw"
actions_detail 585 1 in_progress ""
actions_detail 585 1 completed cancelled 42
actions_detail 585 2 completed success 43
actions_detail 585 2 completed success 44
actions_log 586 $'2026-01-02T00:00:01.0000000Z FAILED: tests/active-suite.sh (exit 1)\n2026-01-02T00:00:02.0000000Z FAIL  active clock flake'
_r=1; while [ "$_r" -le 41 ]; do checks_seq "$_r" '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'; _r=$((_r+1)); done
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean DRY_MERGE=1 FACTORY_CI_POLL_SECONDS=60 STUB_RUN_JOBS_SEQ=1 run)
ok "a failed test check with a running sibling counts active time and reaches the stop-and-rerun path" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && grep -qx 585 '$STUB_LOG.rerun' && grep -qx 585 '$STUB_LOG.cancel' && grep -q 'test rerun: active limit reached, stopping run 585' '$SF/logs/factory.jsonl' && grep -q 'test_rerun_pass' '$SF/logs/factory.jsonl'"

# Overall limit used up does not rerun.
set_repo_pol '.enabled=true | .merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | del(.repositories["Test App"].preMergeStatus, .repositories["Test App"].preMergeStatusLabel, .repositories["Test App"].preMergeStatusWaitMinutes) | .repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=2 | .merge.ciTotalWaitMaxMinutes=41'
actions_reset
checks_seq 1 '[{"name":"build","state":"pass"},{"name":"test","state":"pending","queued":true}]'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pending"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean DRY_MERGE=1 FACTORY_CI_POLL_SECONDS=60 run)
ok "the overall limit used up ends in today's timeout path with no cancel and no POST" "[ $rc = 2 ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 0 ] && [ ! -s '$STUB_LOG.cancel' ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'CI timeout' '$T/out'"

# Restart while a rerun is in flight sends no second POST and still logs the pass.
set_repo_pol '.enabled=true | .merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | del(.repositories["Test App"].preMergeStatus, .repositories["Test App"].preMergeStatusLabel, .repositories["Test App"].preMergeStatusWaitMinutes) | .repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=2 | del(.merge.ciTotalWaitMaxMinutes)'
actions_reset
actions_set_runs abc123 "$(actions_run_obj 620 1 completed failure)"
actions_detail 620 2 in_progress none 1
actions_detail 620 2 completed success 2
actions_detail 620 2 completed success
checks_seq 1 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_seq 2 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'
fresh_claim
jq '.attempts=1 | .testReruns={abc123:{test:{runId:620,attempt:1,phase:"requested",at:"2026-01-01T00:00:00Z",jobs:[{name:"test",suites:["tests/a-suite.sh"],tests:["a restart test"],readable:true}],result:null}}}' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/ch" && mv "$T/ch" "$SF/state/claims/test-app/ENG-1/state.json"
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean run)
ok "a restart during an in-flight rerun sends no second POST and still logs the pass once" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 0 ] && [ \"\$(grep -c 'test_rerun_pass' '$SF/logs/factory.jsonl')\" = 1 ] && jq -e '.testReruns.abc123.test.result==\"pass\" and .attempts==1' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"

# Mac pass on rerun: recorded under tests macOS, logged once, merges with counters and approval kept.
set_repo_pol '.enabled=true | .merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | .repositories["Test App"].preMergeStatus="tests macOS" | del(.repositories["Test App"].preMergeStatusLabel, .repositories["Test App"].preMergeStatusWaitMinutes) | .repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=2'
actions_reset
actions_detail 630 1 completed failure 1
actions_detail 630 2 in_progress none 2
actions_detail 630 2 completed success 3
actions_detail 630 2 completed success
actions_jobs 630 "$(actions_job_obj 631 "macOS suites 1" completed failure)"
actions_log 631 $'2026-01-02T00:00:01.0000000Z FAILED: tests/mac-suite.sh (exit 1)\n2026-01-02T00:00:02.0000000Z FAIL  mac flaky test'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'
fresh_claim
jq '.attempts=2 | .clashRounds=1' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/ch" && mv "$T/ch" "$SF/state/claims/test-app/ENG-1/state.json"
rm -f "$T/macos-count"
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean STUB_MACOS_STATUS=failure STUB_MACOS_SUCCESS_AFTER_READS=4 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/630' run)
ok "Mac pass on rerun is recorded under tests macOS, logged once and merges on the same head" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && grep -qx 630 '$STUB_LOG.rerun' && [ \"\$(grep -c 'test_rerun_pass' '$SF/logs/factory.jsonl')\" = 1 ] && grep -q 'test rerun passed: tests macOS on abc123: macOS suites 1: suites tests/mac-suite.sh; tests mac flaky test' '$SF/logs/factory.jsonl'"
ok "Mac rerun pass keeps attempts, clashRounds and approval and adds no label" "jq -e '.attempts==2 and .clashRounds==1 and .reviewApproved==true and .testReruns.abc123[\"tests macOS\"].result==\"pass\" and (.testReruns.abc123.tests == null)' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null && ! grep -q -- '--add-label ci: macos' '$STUB_LOG' && ! grep -q -- '--remove-label ci: macos' '$STUB_LOG' && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"

# Mac second failure exits 2 with today's message and one POST; a second merge sends none.
actions_reset
actions_detail 640 1 completed failure 1
actions_detail 640 2 completed failure 2
actions_detail 640 2 completed failure
actions_jobs 640 "$(actions_job_obj 641 "macOS suites 1" completed failure)"
actions_log 641 $'2026-01-02T00:00:01.0000000Z FAIL  mac still broken'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'
fresh_claim
rm -f "$T/macos-count"
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean STUB_MACOS_STATUS=failure STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/640' run)
ok "Mac second failure exits 2 with today's preMergeStatus message and exactly one POST" "[ $rc = 2 ] && grep -q 'preMergeStatus tests macOS failed on abc123' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && jq -e '.testReruns.abc123[\"tests macOS\"].result==\"fail\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean STUB_MACOS_STATUS=failure STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/640' run)
ok "a second merge.sh on the same failed Mac commit sends no second POST" "[ $rc = 2 ] && grep -q 'preMergeStatus tests macOS failed on abc123' '$T/out' && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && [ ! -e '$STUB_LOG.merge' ]"

# Mac passes on rerun but the final status read fails: never merge.
actions_reset
actions_detail 650 1 completed failure 1
actions_detail 650 2 in_progress none 2
actions_detail 650 2 completed success 3
actions_detail 650 2 completed success
actions_jobs 650 "$(actions_job_obj 651 "macOS suites 1" completed failure)"
actions_log 651 $'2026-01-02T00:00:01.0000000Z FAIL  mac pass then final fail'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'
fresh_claim
rm -f "$T/macos-count"
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean STUB_MACOS_STATUS=failure STUB_MACOS_SUCCESS_AFTER_READS=4 STUB_MACOS_FAIL_FROM_READS=5 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/650' run)
ok "Mac passes on rerun but a failed final status read prevents the merge" "[ $rc = 2 ] && grep -q 'test_rerun_pass' '$SF/logs/factory.jsonl' && grep -q 'preMergeStatus tests macOS failed on abc123 before merging' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ]"

# A Mac rerun that passed while no merge.sh was running is logged by the next merge on the same commit.
actions_reset
actions_detail 660 2 completed success 1
actions_detail 660 2 completed success 2
actions_detail 660 2 completed success
actions_jobs 660 "$(actions_job_obj 661 "macOS suites 1" completed failure)"
actions_log 661 $'2026-01-02T00:00:01.0000000Z FAILED: tests/mac-suite.sh (exit 1)\n2026-01-02T00:00:02.0000000Z FAIL  mac late pass test'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'
fresh_claim
jq '.attempts=1 | .testReruns={abc123:{"tests macOS":{runId:660,attempt:1,phase:"requested",at:"2026-01-01T00:00:00Z",jobs:[{name:"macOS suites 1",suites:["tests/mac-suite.sh"],tests:["mac late pass test"],readable:true}],result:null}}}' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/ch" && mv "$T/ch" "$SF/state/claims/test-app/ENG-1/state.json"
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean STUB_MACOS_STATUS=success STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/660' run)
ok "a Mac rerun pass that happened before this merge run is logged once without a new POST and the merge proceeds" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 0 ] && [ \"\$(grep -c 'test_rerun_pass' '$SF/logs/factory.jsonl')\" = 1 ] && grep -q 'test rerun passed: tests macOS on abc123: macOS suites 1: suites tests/mac-suite.sh; tests mac late pass test' '$SF/logs/factory.jsonl' && grep '\"event\":\"test_rerun_pass\"' '$SF/logs/factory.jsonl' | grep -q '\"prs\":\\[5\\]' && jq -e '.testReruns.abc123[\"tests macOS\"].result==\"pass\" and .attempts==1 and .reviewApproved==true' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG'"

# F7: lint already failed beside a failed macOS status on the updated head: no Mac rerun is requested.
set_repo_pol '.enabled=true | .merge.allowBotMerge=true | .merge.mode="auto" | del(.merge.reviewWait) | .repositories["Test App"].preMergeStatus="tests macOS" | del(.repositories["Test App"].preMergeStatusLabel, .repositories["Test App"].preMergeStatusWaitMinutes) | .repositories["Test App"].checksRe="^(lint|test)$" | .repositories["Test App"].requiredCheckCount=2'
actions_reset
actions_detail 700 1 completed failure 1 def456
actions_detail 700 2 in_progress none 2 def456
actions_detail 700 2 completed success 3 def456
actions_detail 700 2 completed success def456
actions_jobs 700 "$(actions_job_obj 701 "macOS suites 1" completed failure)"
actions_log 701 $'2026-01-02T00:00:01.0000000Z FAIL  mac flake beside lint'
checks_seq 1 '[{"name":"lint","state":"pass"},{"name":"test","state":"pass"}]'
checks_seq 2 '[{"name":"lint","state":"fail"},{"name":"test","state":"pass"}]'
checks_last '[{"name":"lint","state":"fail"},{"name":"test","state":"pass"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=behind STUB_UPDATE_HEAD=def456 STUB_MACOS_STATUS=failure STUB_MACOS_STATUS_SHA=def456 STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/700' run)
ok "F7: a failed lint check beside the failed macOS status sends no Mac rerun POST and exits 2" "[ $rc = 2 ] && grep -q 'preMergeStatus tests macOS failed on def456' '$T/out' && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 0 ] && [ ! -e '$STUB_LOG.merge' ] && jq -e '.testReruns == null' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"

# The configured preMergeStatus context included in checksRe does not fail the CI side before the PM rerun runs.
set_repo_pol '.enabled=true | .merge.allowBotMerge=true | .merge.mode="auto" | del(.merge.reviewWait) | .repositories["Test App"].preMergeStatus="tests macOS" | del(.repositories["Test App"].preMergeStatusLabel, .repositories["Test App"].preMergeStatusWaitMinutes) | .repositories["Test App"].checksRe="^(build|tests macOS)$" | .repositories["Test App"].requiredCheckCount=2'
actions_reset
actions_detail 700 1 completed failure 1 def456
actions_detail 700 2 in_progress none 2 def456
actions_detail 700 2 completed success 3 def456
actions_detail 700 2 completed success def456
actions_jobs 700 "$(actions_job_obj 701 "macOS suites 1" completed failure)"
actions_log 701 $'2026-01-02T00:00:01.0000000Z FAILED: tests/mac-suite.sh (exit 1)\n2026-01-02T00:00:02.0000000Z FAIL  mac ctx flake'
checks_seq 1 '[{"name":"build","state":"pass"},{"name":"tests macOS","state":"pass"}]'
checks_seq 2 '[{"name":"build","state":"pass"},{"name":"tests macOS","state":"fail"}]'
checks_seq 3 '[{"name":"build","state":"pass"},{"name":"tests macOS","state":"fail"}]'
checks_last '[{"name":"build","state":"pass"},{"name":"tests macOS","state":"pass"}]'
fresh_claim
rm -f "$T/macos-count"
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=behind STUB_UPDATE_HEAD=def456 STUB_MACOS_STATUS=failure STUB_MACOS_STATUS_SHA=def456 STUB_MACOS_SUCCESS_AFTER_READS=4 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/700' run)
ok "a preMergeStatus context inside checksRe waits on the PM rerun and merges" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && grep -qx 700 '$STUB_LOG.rerun' && [ \"\$(grep -c 'test_rerun_pass' '$SF/logs/factory.jsonl')\" = 1 ] && grep -q 'test rerun passed: tests macOS on def456' '$SF/logs/factory.jsonl'"

# A new head pushed during an ungated wait after the rerun entry finished is refreshed, so its own failure is never
# judged with the old commit's saved rerun pass.
set_repo_pol '.enabled=true | .merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | del(.repositories["Test App"].preMergeStatus, .repositories["Test App"].preMergeStatusLabel, .repositories["Test App"].preMergeStatusWaitMinutes) | .repositories["Test App"].checksRe="^(build|test)$" | .repositories["Test App"].requiredCheckCount=2 | .merge.ciTotalWaitMaxMinutes=1'
actions_reset
actions_set_runs abc123 "$(actions_run_obj 720 1 completed success)"
actions_detail 720 1 completed success
actions_jobs 720 "$(actions_job_obj 721 test completed success)"
checks_seq 1 '[{"name":"build","state":"pending","queued":true},{"name":"test","state":"pass"}]'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
fresh_claim
jq '.testReruns={abc123:{test:{runId:720,attempt:1,phase:"requested",at:"2026-01-01T00:00:00Z",jobs:[{name:"test",suites:["tests/a-suite.sh"],tests:["a passed test"],readable:true}],result:"pass"}}}' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/ch" && mv "$T/ch" "$SF/state/claims/test-app/ENG-1/state.json"
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean STUB_HEAD_MOVE_AFTER=2 STUB_HEAD_MOVED_TO=def456 FACTORY_CI_POLL_SECONDS=2400 run)
ok "a new head after a saved rerun pass is refreshed and its failing test exits as CI failed instead of waiting on the old pass" "[ $rc = 2 ] && grep -q 'CI failed' '$T/out' && ! grep -q 'CI timeout' '$T/out' && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 0 ] && [ ! -e '$STUB_LOG.merge' ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
