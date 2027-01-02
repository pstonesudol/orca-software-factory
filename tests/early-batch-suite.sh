#!/bin/bash
# shellcheck disable=SC2034,SC2154 # pass/fail come from tests/merge-batch-lib.sh
# tests/early-batch-suite.sh [REPO_DIR]
# Stubbed suite for bin/early-batch.sh, bin/early-batch-lib.sh and their merge-batch adoption route:
# the switch, start conditions, idle guards, tick transitions, adoption and every voiding path.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/merge-batch-lib.sh"

REC="$SF/state/early-batch/test-app.json"
CANCEL_DIR="$SF/state/early-batch/cancel"
EB_POLL=0
enable_flag() { jq '.merge.batch.testWhileWaiting=true' "$P" > "$T/p" && mv "$T/p" "$P"; }
ready_claim() { # KEY PR HEAD SINCE [LABEL_AT]
  add_claim "$1" "$2" "$3" "$4" "${5:-}"
  local f="$SF/state/claims/test-app/$1/state.json"
  jq '.stage="awaiting-approval"' "$f" > "$T/r" && mv "$T/r" "$f"
}
run_eb() {
  local rc=0
  env GH_TRY_FAST=1 FACTORY_EARLY_BATCH_POLL_SECONDS="${EB_POLL:-0}" "$@" "$SF/bin/early-batch.sh" > "$T/eb.out" 2>&1 || rc=$?
  echo "$rc"
}
# shellcheck disable=SC2120 # optional leading env assignments stay supported like run_mb_signal
run_eb_signal() {
  local rc=0
  env GH_TRY_FAST=1 FACTORY_EARLY_BATCH_POLL_SECONDS=0 FACTORY_BATCH_NO_FALLBACK=1 "$@" bash -c 'STUB_BATCH_PID=$$; export STUB_BATCH_PID; exec "$1/bin/early-batch.sh"' _ "$SF" > "$T/eb.out" 2>&1 || rc=$?
  echo "$rc"
}
old_iso() { date -u -j -v-"$1"M +%FT%TZ 2>/dev/null || date -u -d "$1 minutes ago" +%FT%TZ; }
old_epoch() { date -u -j -v-"$1"M +%s 2>/dev/null || date -u -d "$1 minutes ago" +%s; }
write_record() { # STATE SHA BRANCH BASETIP CONSIDERED_TSV MEMBERS_TSV
  local state=$1 sha=$2 branch=$3 basetip=$4 cons=$5 mem=$6 cj mj
  mkdir -p "$SF/state/early-batch"
  cj=$(printf '%s\n' "$cons" | jq -R -s 'split("\n") | map(select(length>0) | split("\t") | {key:.[0], pr:(.[1]|tonumber), head:.[2]})')
  mj=$(printf '%s\n' "$mem" | jq -R -s 'split("\n") | map(select(length>0) | split("\t") | {key:.[0], pr:(.[1]|tonumber), head:.[2]})')
  jq -cn --arg repo acme/test-app --arg base main --arg baseTip "$basetip" --arg state "$state" \
    --arg branch "$branch" --arg sha "$sha" --arg startedAt "$(date -u +%FT%TZ)" \
    --argjson considered "$cj" --argjson members "$mj" \
    '{repo:$repo,base:$base,baseTip:$baseTip,state:$state,branch:$branch,sha:$sha,startedAt:$startedAt,considered:$considered,members:$members}' > "$REC"
}
live_queue_entry() {
  mkdir -p "$SF/state/merge-queue"
  jq -nc --arg now "$(date -u +%FT%TZ)" '{id:"test-app-99",status:"waiting",repo:"acme/test-app",project:"Test App",key:"ENG-99",pr:99,pid:999999,readySince:"2026-01-01T00:00:00Z",testState:"pass",mergeState:"clean",seqAtWait:0,updatedAt:$now}' > "$SF/state/merge-queue/test-app-99.json"
}
no_trial_started() { [ ! -f "$REC" ] && [ "$(branch_files_left)" = 0 ] && ! grep -q '^create ' "$STUB_LOG.refs" 2>/dev/null; }
start_two_ready() {
  reset_all; enable_flag
  ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
}

echo "--- off: no gh write and no state"
reset_all
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
rc=$(run_eb)
ok "off: exit 0, no forge call and no state folder" "[ $rc = 0 ] && [ ! -s '$STUB_LOG' ] && [ ! -d '$SF/state/early-batch' ]"
ok "off: no branch is created" "[ ! -s '$STUB_LOG.refs' ]"

echo "--- start: two ready pull requests make a testing record and watched trial branch"
start_two_ready
rc=$(run_eb)
ok "start: exits 0 and writes a testing record" "[ $rc = 0 ] && jq -e '.state==\"testing\" and .repo==\"acme/test-app\" and .base==\"main\" and .baseTip==\"$BASE_TIP\" and .sha==\"$BUILD_TIP\"' '$REC' >/dev/null"
ok "start: the trial branch is factory/batch/early-test-app-* at the build tip" "jq -r .branch '$REC' | grep -qE '^factory/batch/early-test-app-[0-9]+-[0-9]+\$' && grep -q \"^create \$(jq -r .branch '$REC') $BUILD_TIP\\\$\" '$STUB_LOG.refs'"
ok "start: the build branch was created and deleted" "grep -q '^create factory/batch-build/early-test-app-' '$STUB_LOG.refs' && grep -q '^delete factory/batch-build/early-test-app-' '$STUB_LOG.refs'"
ok "start: two considered and two members in order" "jq -e '.considered|length==2' '$REC' >/dev/null && jq -e '.members|length==2' '$REC' >/dev/null && [ \"\$(jq -r '[.members[].key]|join(\",\")' '$REC')\" = 'ENG-1,ENG-2' ]"
ok "start: lock released and no merge, comment or label call" "locks_free && [ ! -e '$STUB_LOG.merges' ] && ! grep -qE '^(pr comment|pr edit|label create|orca linear comment)' '$STUB_LOG'"
ok "start: one log line names the trial state change" "grep -q 'started trial on ${BUILD_TIP:0:12} with 2 pull requests' '$SF/logs/factory.jsonl'"

echo "--- start: three ready starts three; six ready stops at five"
reset_all; enable_flag
for i in 1 2 3; do ready_claim "ENG-$i" "$((4 + i))" "$(printf '1%039d' "$i")" "2026-01-01T00:0${i}:00Z"; done
rc=$(run_eb)
ok "start: three ready pull requests all join the record" "[ $rc = 0 ] && jq -e '.state==\"testing\" and (.members|length)==3 and (.considered|length)==3' '$REC' >/dev/null"
reset_all; enable_flag
for i in 1 2 3 4 5 6; do ready_claim "ENG-$i" "$((6 + i))" "$(printf '2%039d' "$i")" "2026-01-01T00:0${i}:00Z"; done
rc=$(run_eb)
ok "start: six ready pull requests cap the record at five" "[ $rc = 0 ] && jq -e '.state==\"testing\" and (.members|length)==5 and (.considered|length)==5' '$REC' >/dev/null"
ok "start: the sixth candidate was not considered" "! jq -e '.considered[]|select(.key==\"ENG-6\")' '$REC' >/dev/null"

echo "--- start: one ready starts nothing; each failed readiness gate is left out"
reset_all; enable_flag
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z
rc=$(run_eb)
ok "one ready pull request starts nothing and writes no record" "[ $rc = 0 ] && no_trial_started"
exclude_case() { # NAME SETUP_FN [EXPECTED_CONSIDERED]
  local name=$1 setup=$2 cons_n=${3:-3} rc
  reset_all; enable_flag
  ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; ready_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
  $setup
  rc=$(run_eb)
  ok "$name: trial starts with only the two valid candidates" "[ $rc = 0 ] && jq -e '.state==\"testing\" and (.members|length)==2 and (.considered|length)==$cons_n' '$REC' >/dev/null && ! jq -e '.members[]|select(.key==\"ENG-2\")' '$REC' >/dev/null && { [ $cons_n = 2 ] || jq -e '.considered[]|select(.key==\"ENG-2\")' '$REC' >/dev/null; }"
}
no_review() { jq '.reviewApproved=false' "$SF/state/claims/test-app/ENG-2/state.json" > "$T/r" && mv "$T/r" "$SF/state/claims/test-app/ENG-2/state.json"; }
red_check() { printf '[{"name":"build","conclusion":"FAILURE","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"},{"name":"test","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"}]' > "$STUB_CTRL/pr-6.checks"; }
open_thread() { echo 1 > "$STUB_CTRL/unresolved-6"; }
changes_requested() { printf '[{"id":1,"user":{"login":"alice","type":"User"},"state":"CHANGES_REQUESTED","submitted_at":"2026-01-01T00:00:00Z","commit_id":"%s"}]' "$H2" > "$STUB_CTRL/reviews-6.json"; }
blocking_label() { printf '["needs-human"]' > "$STUB_CTRL/linear-ENG-2.labels"; }
moved_head() { printf '%s' "$H3" > "$STUB_CTRL/pr-6.head"; }
exclude_case "missing reviewApproved" no_review 2
exclude_case "a red required check" red_check
exclude_case "an unresolved review thread" open_thread
exclude_case "changes requested" changes_requested
exclude_case "a blocking label" blocking_label
exclude_case "a moved head" moved_head

echo "--- PRRT_kwDOWSLb787LUd4r: an unknown merge state skips the candidate without polling in waiting mode"
reset_all; enable_flag
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; ready_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
printf 'unknown' > "$STUB_CTRL/pr-6.mergeable"
rc=$(run_eb)
ok "unknown mergeable: the candidate is dropped after one mergeable read and the other two start" "[ $rc = 0 ] && jq -e '.state==\"testing\" and (.members|length)==2' '$REC' >/dev/null && ! jq -e '.members[]|select(.key==\"ENG-2\")' '$REC' >/dev/null && [ \$(grep -c 'pr view 6 .*--json mergeStateStatus,mergeable' '$STUB_LOG') = 1 ]"

echo "--- PRRT_kwDOWSLb787LUd4v: an early tick removes forge response and compare scratch files"
reset_all; enable_flag
rm -f "$SF/tmp"/ghtry-* "$SF/tmp"/cmp-* 2>/dev/null || true
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
rc=$(run_eb)
ok "cleanup: no ghtry or cmp temp files remain after an early tick" "[ $rc = 0 ] && ! ls '$SF/tmp'/ghtry-* '$SF/tmp'/cmp-* >/dev/null 2>&1"

echo "--- start: a conflict leaves the change out and fewer than two gives a skipped record"
reset_all; enable_flag
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
printf '%s' "$H2" > "$STUB_CTRL/conflict-head"
rc=$(run_eb)
ok "conflict: fewer than two left writes a skipped record and no test branch" "[ $rc = 0 ] && jq -e '.state==\"skipped\" and .branch==\"\" and .sha==\"\" and (.considered|length)==2' '$REC' >/dev/null && ! grep -q '^create factory/batch/early-' '$STUB_LOG.refs' && grep -q '^delete factory/batch-build/early-' '$STUB_LOG.refs' && locks_free"

echo "--- start: a strict base starts nothing"
reset_all; enable_flag
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
printf '%s\n' '[{"type":"required_status_checks","parameters":{"strict_required_status_checks_policy":true}}]' > "$STUB_CTRL/rules.json"
rc=$(run_eb)
ok "strict base: no trial starts and no record is written" "[ $rc = 0 ] && no_trial_started"

echo "--- idle: queue entry, another repository lock, a merging claim, active run and a failed read"
idle_case() {
  local name=$1 setup=$2 rc
  reset_all; enable_flag
  ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
  $setup
  rc=$(run_eb)
  ok "$name: no trial starts" "[ $rc = 0 ] && no_trial_started"
}
idle_queue() { live_queue_entry; }
idle_lock() {
  mkdir -p "$SF/state/locks/merge-queue-other"
  printf '{"owner":"other-holder","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SF/state/locks/merge-queue-other/owner.json"
}
idle_claim() {
  mkdir -p "$SF/state/claims/test-app/ENG-9"
  printf '{"issue":"ENG-9","repo":"acme/test-app","stage":"merging","prNumber":9,"awaitingSince":"2026-01-01T00:00:00Z"}\n' > "$SF/state/claims/test-app/ENG-9/state.json"
}
idle_active() { echo 1 > "$STUB_CTRL/active-runs"; }
idle_fail() { : > "$STUB_CTRL/fail-active-runs"; }
idle_case "a live merge queue entry" idle_queue
idle_case "another repository's held lock" idle_lock
idle_case "a merging claim" idle_claim
idle_case "an active workflow run" idle_active
idle_case "a failed active-run read" idle_fail

echo "--- tick: pending stays testing, passing marks passed, failing marks failed with no restart"
start_two_ready
rc=$(run_eb)
printf '{"total_count":2,"check_runs":[{"name":"build","status":"in_progress","conclusion":"","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
rc=$(run_eb)
ok "tick: pending required check keeps testing" "[ $rc = 0 ] && jq -e '.state==\"testing\"' '$REC' >/dev/null && [ \"\$(find '$STUB_CTRL' -maxdepth 1 -name 'branch-factory_batch_early-*' | wc -l | tr -d ' ')\" = 1 ]"
jq '.repositories["Test App"].preMergeStatus="tests macOS"' "$P" > "$T/p" && mv "$T/p" "$P"
rm -f "$STUB_CTRL/checks-$BUILD_TIP.json"
TRIAL_BRANCH=$(jq -r .branch "$REC")
TRIAL_BF="$STUB_CTRL/branch-$(printf '%s' "$TRIAL_BRANCH" | tr '/' '_')"
rc=$(run_eb)
ok "tick: passing Linux checks and Mac status marks the record passed without deleting its branch" "[ $rc = 0 ] && jq -e '.state==\"passed\"' '$REC' >/dev/null && grep -q 'trial ${BUILD_TIP:0:12} passed' '$SF/logs/factory.jsonl' && [ -f '$TRIAL_BF' ]"
ok "tick: passed keeps the trial branch for adoption" "[ -f '$TRIAL_BF' ]"
rc=$(run_eb)
ok "tick: unchanged passed record does not start another trial" "[ $rc = 0 ] && jq -e '.state==\"passed\"' '$REC' >/dev/null && [ \$(grep -c '^create factory/batch/early-' '$STUB_LOG.refs') = 1 ]"

# Either side failing gives failed and no restart for the same set on the same main.
start_two_ready
rc=$(run_eb)
printf '{"total_count":2,"check_runs":[{"name":"build","status":"completed","conclusion":"failure","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
rc=$(run_eb)
ok "tick: a failing Linux check marks failed and deletes the branch" "[ $rc = 0 ] && jq -e '.state==\"failed\"' '$REC' >/dev/null && grep -q 'trial ${BUILD_TIP:0:12} failed' '$SF/logs/factory.jsonl' && [ \"\$(find '$STUB_CTRL' -maxdepth 1 -name 'branch-factory_batch_early-*' | wc -l | tr -d ' ')\" = 0 ]"
CREATES_BEFORE=$(grep -c '^create factory/batch/early-' "$STUB_LOG.refs")
rm -f "$STUB_CTRL/checks-$BUILD_TIP.json"
rc=$(run_eb)
ok "tick: a failed record is not restarted for the same set and main" "[ $rc = 0 ] && jq -e '.state==\"failed\"' '$REC' >/dev/null && [ \$(grep -c '^create factory/batch/early-' '$STUB_LOG.refs') = $CREATES_BEFORE ]"

start_two_ready
rc=$(run_eb)
jq '.repositories["Test App"].preMergeStatus="tests macOS"' "$P" > "$T/p" && mv "$T/p" "$P"
printf 'failure' > "$STUB_CTRL/status-$BUILD_TIP"
rc=$(run_eb)
ok "tick: a failing Mac status marks failed" "[ $rc = 0 ] && jq -e '.state==\"failed\"' '$REC' >/dev/null && grep -q 'preMergeStatus tests macOS failed' '$SF/logs/factory.jsonl'"

echo "--- PRRT_kwDOWSLb787LUd4y: a failing preMergeStatus is reported while required checks are pending"
reset_all; enable_flag
jq '.repositories["Test App"].preMergeStatus="tests macOS"' "$P" > "$T/p" && mv "$T/p" "$P"
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
rc=$(run_eb)
printf '{"total_count":2,"check_runs":[{"name":"build","status":"in_progress","conclusion":"","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"in_progress","conclusion":"","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
printf 'failure' > "$STUB_CTRL/status-$BUILD_TIP"
rc=$(run_eb)
ok "pending checks with a failed Mac status marks failed and voids the run" "[ $rc = 0 ] && jq -e '.state==\"failed\"' '$REC' >/dev/null && grep -q 'preMergeStatus tests macOS failed' '$SF/logs/factory.jsonl' && [ -f '$CANCEL_DIR/$BUILD_TIP.json' ]"

echo "--- tick: timeout converts a pending testing record to failed"
reset_all; enable_flag
jq '.merge.ciTotalWaitMaxMinutes=1 | .repositories["Test App"].preMergeStatusWaitMinutes=1' "$P" > "$T/p" && mv "$T/p" "$P"
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
rc=$(run_eb)
printf '{"total_count":2,"check_runs":[{"name":"build","status":"in_progress","conclusion":"","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"in_progress","conclusion":"","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
jq --arg t "$(old_iso 10)" '.startedAt=$t' "$REC" > "$T/r" && mv "$T/r" "$REC"
rc=$(run_eb)
ok "timeout: a testing record past the limit becomes failed" "[ $rc = 0 ] && jq -e '.state==\"failed\"' '$REC' >/dev/null && grep -q 'timed out after 2 minutes' '$SF/logs/factory.jsonl'"

echo "--- tick: throttle skips within five minutes and a cancel file skips the throttle"
start_two_ready
mkdir -p "$SF/state/early-batch"
date -u +%s > "$SF/state/early-batch/test-app.tick"
: > "$STUB_LOG"
rc=$(run_eb FACTORY_EARLY_BATCH_POLL_SECONDS=300)
ok "throttle: a fresh tick file skips the poll with no forge call" "[ $rc = 0 ] && [ ! -s '$STUB_LOG' ] && [ ! -f '$REC' ]"
mkdir -p "$CANCEL_DIR"
jq -nc --arg at "$(date -u +%FT%TZ)" '{repo:"acme/test-app",sha:"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",branch:"factory/batch/early-test-app-old",at:$at}' > "$CANCEL_DIR/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.json"
rc=$(run_eb FACTORY_EARLY_BATCH_POLL_SECONDS=300)
ok "throttle: a cancel file bypasses the throttle and retries the cancel" "[ $rc = 0 ] && grep -q 'actions/runs?head_sha=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' '$STUB_LOG'"
jq '.at="2020-01-01T00:00:00Z"' "$CANCEL_DIR/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.json" > "$T/c" && mv "$T/c" "$CANCEL_DIR/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.json"
rc=$(run_eb FACTORY_EARLY_BATCH_POLL_SECONDS=300)
ok "throttle: an old empty cancel file is removed after ten minutes" "[ $rc = 0 ] && [ ! -f '$CANCEL_DIR/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.json' ]"

echo "--- tick: API read error keeps the testing record unchanged"
start_two_ready
rc=$(run_eb)
: > "$STUB_CTRL/fail-checks-$BUILD_TIP"
rc=$(run_eb)
ok "API error: a failed check read leaves the record testing" "[ $rc = 0 ] && jq -e '.state==\"testing\"' '$REC' >/dev/null"

echo "--- adopt: exact passed set merges with no create line, recorded order and pinned heads"
reset_all; enable_flag
ready_claim ENG-1 5 "$H1" 2026-01-01T00:01:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:00:00Z
rc=$(run_eb)
ok "adopt prep: record order is ENT-2 then ENG-1 by awaitingSince" "jq -e '[.members[].key]==[\"ENG-2\",\"ENG-1\"]' '$REC' >/dev/null"
rc=$(run_eb)
ok "adopt prep: record is passed" "jq -e '.state==\"passed\"' '$REC' >/dev/null"
ADOPT_BRANCH=$(jq -r .branch "$REC")
printf '[{"event":"labeled","label":{"name":"merge-approved"},"created_at":"2026-01-01T00:03:00Z"}]\n' > "$STUB_CTRL/events-5.json"
printf '[{"event":"labeled","label":{"name":"merge-approved"},"created_at":"2026-01-01T00:05:00Z"}]\n' > "$STUB_CTRL/events-6.json"
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
cp "$STUB_LOG.refs" "$T/refs.before"
: > "$STUB_LOG.refs"
: > "$STUB_LOG.merges"
: > "$STUB_LOG.finish"
: > "$SF/logs/factory.jsonl"
rc=$(run_mb)
ok "adopt: merge-batch succeeds and logs using the early test result" "[ $rc = 0 ] && grep -q 'using the early test result' '$SF/logs/factory.jsonl' && grep -q 'using the early test result' '$T/out'"
ok "adopt: no batch branch is created on the adopted route" "! grep -q '^create ' '$STUB_LOG.refs'"
ok "adopt: the adopted branch is deleted in teardown" "grep -qx \"delete $ADOPT_BRANCH\" '$STUB_LOG.refs'"
ok "adopt: both pull requests merge pinned to their heads in recorded order" "[ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 2 ] && awk '{print \$3}' '$STUB_LOG.merges' | tr '\\n' ' ' | grep -qx '6 5 ' && grep -q -- '--match-head-commit $H2' '$STUB_LOG.merges' && grep -q -- '--match-head-commit $H1' '$STUB_LOG.merges'"
ok "adopt: both tickets are finished and locks are free" "[ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 2 ] && locks_free"
ok "adopt: the record is removed" "[ ! -f '$REC' ]"

echo "--- F2: a passed record stays while approved claims move to merge-queue like approvals.sh"
reset_all; enable_flag
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
rc=$(run_eb); rc=$(run_eb)
ok "F2 prep: record is passed" "jq -e '.state==\"passed\"' '$REC' >/dev/null"
for k in ENG-1 ENG-2; do
  jq '.stage="merge-queue"' "$SF/state/claims/test-app/$k/state.json" > "$T/c" && mv "$T/c" "$SF/state/claims/test-app/$k/state.json"
done
rc=$(run_eb)
ok "F2 merge-queue: claims in merge-queue keep the passed record and its branch" "[ $rc = 0 ] && jq -e '.state==\"passed\"' '$REC' >/dev/null && [ ! -f '$CANCEL_DIR/$BUILD_TIP.json' ] && [ \"\$(branch_files_left)\" = 1 ] && ! grep -q 'candidate list changed' '$SF/logs/factory.jsonl'"
for k in ENG-1 ENG-2; do
  jq '.stage="merging"' "$SF/state/claims/test-app/$k/state.json" > "$T/c" && mv "$T/c" "$SF/state/claims/test-app/$k/state.json"
done
rc=$(run_eb)
ok "F2 merging: claims in merging also keep the passed record and its branch" "[ $rc = 0 ] && jq -e '.state==\"passed\"' '$REC' >/dev/null && [ ! -f '$CANCEL_DIR/$BUILD_TIP.json' ] && [ \"\$(branch_files_left)\" = 1 ] && ! grep -q 'candidate list changed' '$SF/logs/factory.jsonl'"
printf '[{"event":"labeled","label":{"name":"merge-approved"},"created_at":"2026-01-01T00:03:00Z"}]\n' > "$STUB_CTRL/events-5.json"
printf '[{"event":"labeled","label":{"name":"merge-approved"},"created_at":"2026-01-01T00:05:00Z"}]\n' > "$STUB_CTRL/events-6.json"
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_LOG.refs"; : > "$STUB_LOG.merges"; : > "$SF/logs/factory.jsonl"
rc=$(run_mb)
ok "F2 adopt: merge-batch still adopts the preserved record" "[ $rc = 0 ] && grep -q 'using the early test result' '$SF/logs/factory.jsonl' && ! grep -q '^create factory/batch-build/' '$STUB_LOG.refs' && [ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 2 ] && [ ! -f '$REC' ]"

echo "--- not adopted: subset, superset, changed head, changed main, testing, Mac status, malformed and cancel marker"
not_adopted_case() { # NAME SETUP_FN
  local name=$1 setup=$2 rc
  start_two_ready
  rc=$(run_eb)
  rc=$(run_eb)
  $setup
  : > "$STUB_LOG.refs"; : > "$STUB_LOG.merges"; : > "$SF/logs/factory.jsonl"
  cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
  rc=$(run_mb)
  ok "$name: the normal path builds a new branch and never uses the early result" "grep -q '^create factory/batch-build/' '$STUB_LOG.refs' && ! grep -q 'using the early test result' '$SF/logs/factory.jsonl' && [ ! -f '$REC' ]"
}
subset_setup() {
  # Keep only one record member while merge-batch still offers two.
  jq '.members=[.members[0]]' "$REC" > "$T/r" && mv "$T/r" "$REC"
}
superset_setup() {
  # Add a third ready approved claim not in the record.
  ready_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
  cand ENG-3 7 "Three (#7)"
}
changed_head_setup() { printf '%s' "$H3" > "$STUB_CTRL/pr-6.head"; }
changed_main_setup() { printf 'e000000000000000000000000000000000000009' > "$STUB_CTRL/main-tip"; }
testing_setup() {
  jq '.state="testing"' "$REC" > "$T/r" && mv "$T/r" "$REC"
  printf '{"total_count":2,"workflow_runs":[{"id":101,"status":"in_progress"},{"id":102,"status":"queued"}]}' > "$STUB_CTRL/runs-$BUILD_TIP.json"
}
mac_status_setup() {
  jq '.state="passed" | .sha="00000000000000000000000000000000000000aa" | .branch="factory/batch/early-test-app-old"' "$REC" > "$T/r" && mv "$T/r" "$REC"
  jq '.repositories["Test App"].preMergeStatus="tests macOS"' "$P" > "$T/p" && mv "$T/p" "$P"
  printf 'failure' > "$STUB_CTRL/status-00000000000000000000000000000000000000aa"
}
malformed_setup() { printf '%s\n' '{"broken":' > "$REC"; }
cancel_marker_setup() {
  mkdir -p "$CANCEL_DIR"
  jq -nc --arg sha "$BUILD_TIP" '{repo:"acme/test-app",sha:$sha,branch:"factory/batch/early-test-app-old",at:"2026-01-01T00:00:00Z"}' > "$CANCEL_DIR/$BUILD_TIP.json"
}
not_adopted_case "subset" subset_setup
not_adopted_case "superset" superset_setup
not_adopted_case "changed head" changed_head_setup
not_adopted_case "changed main" changed_main_setup
not_adopted_case "still testing" testing_setup
not_adopted_case "Mac status no longer passing" mac_status_setup
not_adopted_case "malformed record" malformed_setup
not_adopted_case "cancel marker present" cancel_marker_setup

# Still testing cancels both runs and deletes the branch before the normal path.
start_two_ready
rc=$(run_eb)
jq '.state="testing"' "$REC" > "$T/r" && mv "$T/r" "$REC"
printf '{"total_count":2,"workflow_runs":[{"id":101,"status":"in_progress"},{"id":102,"status":"queued"}]}' > "$STUB_CTRL/runs-$BUILD_TIP.json"
: > "$STUB_LOG.cancel"
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
rc=$(run_mb)
ok "still testing: both runs are cancelled and the early branch is deleted" "[ $rc = 0 ] && grep -qx 101 '$STUB_LOG.cancel' && grep -qx 102 '$STUB_LOG.cancel' && [ \"\$(find '$STUB_CTRL' -maxdepth 1 -name 'branch-factory_batch_early-*' | wc -l | tr -d ' ')\" = 0 ]"
ok "still testing: the record is gone and the normal path built a new branch" "[ ! -f '$REC' ] && grep -q '^create factory/batch-build/' '$STUB_LOG.refs'"

# Cancel marker present keeps its cancel file and normal path runs.
start_two_ready
rc=$(run_eb); rc=$(run_eb)
mkdir -p "$CANCEL_DIR"
jq -nc --arg sha "$BUILD_TIP" '{repo:"acme/test-app",sha:$sha,branch:"factory/batch/early-test-app-old",at:"2026-01-01T00:00:00Z"}' > "$CANCEL_DIR/$BUILD_TIP.json"
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
rc=$(run_mb)
ok "cancel marker: normal path runs and the record is not adopted" "[ $rc = 0 ] && [ ! -f '$REC' ] && [ -f '$CANCEL_DIR/$BUILD_TIP.json' ] && grep -q '^create factory/batch-build/' '$STUB_LOG.refs'"

echo "--- after adoption: approval removed, new open thread and main moved merge nothing"
after_adopt_case() { # NAME HOOK_BODY
  local name=$1 body=$2 rc
  reset_all; enable_flag
  ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
  rc=$(run_eb); rc=$(run_eb)
  cat > "$STUB_CTRL/hook-after-checks" <<EOF
#!/bin/bash
$body
EOF
  cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
  : > "$STUB_LOG.merges"
  rc=$(run_mb)
  ok "$name: nothing merges and the single path starts for both" "[ $rc = 9 ] && [ ! -s '$STUB_LOG.merges' ] && wait_for_lines '$STUB_LOG.single' 2 && [ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 2 ]"
}
after_adopt_case "approval removed after adoption" 'printf "[]" > "$STUB_CTRL/pr-5.labels"'
after_adopt_case "new open thread after adoption" 'echo 1 > "$STUB_CTRL/unresolved-5"'
after_adopt_case "main moved after adoption" 'printf "f000000000000000000000000000000000000001" > "$STUB_CTRL/main-tip"'

echo "--- void: below cap a new ready change voids, at cap it does not; cancel files retry and clear"
reset_all; enable_flag
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
rc=$(run_eb); rc=$(run_eb)
ok "void prep: below cap record is passed" "jq -e '.state==\"passed\"' '$REC' >/dev/null"
ready_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
OLD_BRANCH=$(jq -r .branch "$REC")
rc=$(run_eb)
ok "void below cap: a new ready change cancels the trial and removes the record" "[ $rc = 0 ] && [ ! -f '$REC' ] && [ -f '$CANCEL_DIR/$BUILD_TIP.json' ] && grep -q \"^delete $OLD_BRANCH\\\$\" '$STUB_LOG.refs'"
ok "void below cap: the log names the candidate list change" "grep -q 'candidate list changed' '$SF/logs/factory.jsonl'"

reset_all; enable_flag
jq '.merge.batch.maxSize=2' "$P" > "$T/p" && mv "$T/p" "$P"
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
rc=$(run_eb); rc=$(run_eb)
ready_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
rc=$(run_eb)
ok "void at cap: a later ready change leaves the full group record passed" "[ $rc = 0 ] && jq -e '.state==\"passed\" and (.members|length)==2' '$REC' >/dev/null && [ ! -f '$CANCEL_DIR/$BUILD_TIP.json' ]"

# A capped record whose conflict leaves fewer than five members is not voided when later candidates exist.
reset_all; enable_flag
for i in 1 2 3 4 5 6; do ready_claim "ENG-$i" "$((4 + i))" "$(printf '2%039d' "$i")" "2026-01-01T00:0${i}:00Z"; done
printf '%s' "$(printf '2%039d' 2)" > "$STUB_CTRL/conflict-head"
rc=$(run_eb)
ok "cap with conflict: five considered and four members still records a capped trial" "[ $rc = 0 ] && jq -e '.state==\"testing\" and .capped==true and (.considered|length)==5 and (.members|length)==4' '$REC' >/dev/null && ! jq -e '.members[]|select(.key==\"ENG-2\")' '$REC' >/dev/null"
rc=$(run_eb)
ok "cap with conflict: next tick keeps the trial, passes it and writes no cancel marker" "[ $rc = 0 ] && jq -e '.state==\"passed\" and .capped==true and (.considered|length)==5 and (.members|length)==4' '$REC' >/dev/null && [ ! -f '$CANCEL_DIR/$BUILD_TIP.json' ] && ! grep -q 'candidate list changed' '$SF/logs/factory.jsonl'"
CREATES=$(grep -c '^create factory/batch/early-' "$STUB_LOG.refs")
rc=$(run_eb)
ok "cap with conflict: later tick starts no second trial for the same set" "[ $rc = 0 ] && jq -e '.state==\"passed\"' '$REC' >/dev/null && [ \$(grep -c '^create factory/batch/early-' '$STUB_LOG.refs') = $CREATES ]"

# A failed capped record with a conflict is kept and not retested for the same set and main.
reset_all; enable_flag
for i in 1 2 3 4 5 6; do ready_claim "ENG-$i" "$((4 + i))" "$(printf '4%039d' "$i")" "2026-01-01T00:0${i}:00Z"; done
printf '%s' "$(printf '4%039d' 2)" > "$STUB_CTRL/conflict-head"
rc=$(run_eb)
printf '{"total_count":2,"check_runs":[{"name":"build","status":"completed","conclusion":"failure","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
rc=$(run_eb)
ok "cap with conflict failure: the failed record stays instead of being voided" "[ $rc = 0 ] && jq -e '.state==\"failed\" and .capped==true and (.considered|length)==5 and (.members|length)==4' '$REC' >/dev/null && ! grep -q 'candidate list changed' '$SF/logs/factory.jsonl'"
rc=$(run_eb)
ok "cap with conflict failure: later tick keeps the failed record and creates no second trial" "[ $rc = 0 ] && jq -e '.state==\"failed\"' '$REC' >/dev/null && [ \$(grep -c '^create factory/batch/early-' '$STUB_LOG.refs') = 1 ]"

# A capped skipped record with a small maxSize and a conflict does not churn across ticks.
reset_all; enable_flag
jq '.merge.batch.maxSize=2' "$P" > "$T/p" && mv "$T/p" "$P"
for i in 1 2 3; do ready_claim "ENG-$i" "$((4 + i))" "$(printf '3%039d' "$i")" "2026-01-01T00:0${i}:00Z"; done
printf '%s' "$(printf '3%039d' 2)" > "$STUB_CTRL/conflict-head"
rc=$(run_eb)
ok "cap skipped with conflict: a small maxSize conflict records a capped skipped trial" "[ $rc = 0 ] && jq -e '.state==\"skipped\" and .capped==true and (.considered|length)==2 and (.members|length)==1' '$REC' >/dev/null"
rc=$(run_eb)
ok "cap skipped with conflict: next tick keeps the skipped record and starts no trial" "[ $rc = 0 ] && jq -e '.state==\"skipped\" and .capped==true' '$REC' >/dev/null && ! grep -q 'candidate list changed' '$SF/logs/factory.jsonl' && [ ! -f '$CANCEL_DIR/$BUILD_TIP.json' ] && [ \$(grep -c '^create factory/batch/early-' '$STUB_LOG.refs') = 0 ]"

# Leftover cancel file with an unfinished run is retried, then removed after the run completes.
reset_all; enable_flag
mkdir -p "$CANCEL_DIR"
CSHA="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
jq -nc --arg sha "$CSHA" '{repo:"acme/test-app",sha:$sha,branch:"factory/batch/early-test-app-x",at:"2026-01-01T00:00:00Z"}' > "$CANCEL_DIR/$CSHA.json"
printf '{"total_count":1,"workflow_runs":[{"id":201,"status":"in_progress"}]}' > "$STUB_CTRL/runs-$CSHA.json"
: > "$STUB_LOG.cancel"
rc=$(run_eb)
ok "leftover cancel file: unfinished run is cancelled and the file stays" "[ $rc = 0 ] && grep -qx 201 '$STUB_LOG.cancel' && [ -f '$CANCEL_DIR/$CSHA.json' ]"
: > "$STUB_CTRL/fail-cancel"
printf '{"total_count":1,"workflow_runs":[{"id":202,"status":"in_progress"}]}' > "$STUB_CTRL/runs-$CSHA.json"
: > "$STUB_LOG.cancel"
rc=$(run_eb)
ok "failed cancel: a failed cr_cancel_run keeps the file for a later tick" "[ $rc = 0 ] && grep -qx 202 '$STUB_LOG.cancel' && [ -f '$CANCEL_DIR/$CSHA.json' ]"
rm -f "$STUB_CTRL/fail-cancel"
printf '{"total_count":1,"workflow_runs":[{"id":202,"status":"completed"}]}' > "$STUB_CTRL/runs-$CSHA.json"
rc=$(run_eb)
ok "leftover cancel file: all runs finished removes the file" "[ $rc = 0 ] && [ ! -f '$CANCEL_DIR/$CSHA.json' ]"

echo "--- interruption: TERM during the build leaves no lock, branch or record"
reset_all; enable_flag
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
: > "$STUB_CTRL/hook-term-build-create"
rc=$(run_eb_signal)
ok "interruption: TERM during build create exits 143 with no lock, branch or record" "[ $rc = 143 ] && locks_free && [ ! -f '$REC' ] && [ \"\$(branch_files_left)\" = 0 ]"
reset_all; enable_flag
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
: > "$STUB_CTRL/hook-term-test-create"
rc=$(run_eb_signal)
ok "interruption: TERM during test branch create exits 143 with no lock, branch or record" "[ $rc = 143 ] && locks_free && [ ! -f '$REC' ] && [ \"\$(branch_files_left)\" = 0 ]"

echo "--- a merge that registers during build or at final idle check voids the trial"
reset_all; enable_flag
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cat > "$STUB_CTRL/hook-after-merge-into" <<'EOF'
#!/bin/bash
mkdir -p "$HOME/.orca/software-factory/state/merge-queue"
jq -nc --arg now "$(date -u +%FT%TZ)" '{id:"test-app-99",status:"waiting",repo:"acme/test-app",project:"Test App",key:"ENG-99",pr:99,pid:999999,readySince:"2026-01-01T00:00:00Z",testState:"pass",mergeState:"clean",seqAtWait:0,updatedAt:$now}' > "$HOME/.orca/software-factory/state/merge-queue/test-app-99.json"
EOF
rc=$(run_eb)
rm -f "$SF/state/merge-queue/test-app-99.json"
ok "merge registers during build: the build stops and cleans up with no record" "[ $rc = 0 ] && [ ! -f '$REC' ] && [ \"\$(branch_files_left)\" = 0 ] && locks_free && ! grep -q '^create factory/batch/early-' '$STUB_LOG.refs'"

reset_all; enable_flag
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cat > "$STUB_CTRL/hook-after-test-create" <<'EOF'
#!/bin/bash
mkdir -p "$HOME/.orca/software-factory/state/merge-queue"
jq -nc --arg now "$(date -u +%FT%TZ)" '{id:"test-app-99",status:"waiting",repo:"acme/test-app",project:"Test App",key:"ENG-99",pr:99,pid:999999,readySince:"2026-01-01T00:00:00Z",testState:"pass",mergeState:"clean",seqAtWait:0,updatedAt:$now}' > "$HOME/.orca/software-factory/state/merge-queue/test-app-99.json"
EOF
rc=$(run_eb)
rm -f "$SF/state/merge-queue/test-app-99.json"
ok "merge registers before final idle checks: the trial is voided and its branch deleted" "[ $rc = 0 ] && [ ! -f '$REC' ] && [ \"\$(branch_files_left)\" = 0 ] && [ -f '$CANCEL_DIR/$BUILD_TIP.json' ] && grep -q 'voided trial' '$SF/logs/factory.jsonl' && locks_free"

echo "--- F1: broken cancel files expire after ten minutes"
reset_all; enable_flag
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
mkdir -p "$CANCEL_DIR"
printf '{}\n' > "$CANCEL_DIR/broken.json"
rc=$(run_eb)
ok "F1: a fresh broken cancel file stays and blocks the trial" "[ $rc = 0 ] && [ -f '$CANCEL_DIR/broken.json' ] && [ ! -f '$REC' ] && ! grep -q '^create factory/batch/early-' '$STUB_LOG.refs' 2>/dev/null"
touch -t 202001010000 "$CANCEL_DIR/broken.json"
rc=$(run_eb)
ok "F1: an old broken cancel file is removed" "[ $rc = 0 ] && [ ! -f '$CANCEL_DIR/broken.json' ]"
rc=$(run_eb)
ok "F1: the next tick starts the trial after the broken file is gone" "[ $rc = 0 ] && jq -e '.state==\"testing\"' '$REC' >/dev/null"

echo "--- F2: a failed or timed out trial keeps its failed record and retries a failed cancel"
reset_all; enable_flag
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
rc=$(run_eb)
printf '{"total_count":2,"check_runs":[{"name":"build","status":"completed","conclusion":"failure","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
printf '{"total_count":1,"workflow_runs":[{"id":301,"status":"in_progress"}]}' > "$STUB_CTRL/runs-$BUILD_TIP.json"
: > "$STUB_CTRL/fail-cancel"
: > "$STUB_LOG.cancel"
rc=$(run_eb)
ok "F2 failure: failed record and cancel file stay after a failed cancel" "[ $rc = 0 ] && jq -e '.state==\"failed\"' '$REC' >/dev/null && [ -f '$CANCEL_DIR/$BUILD_TIP.json' ] && grep -qx 301 '$STUB_LOG.cancel'"
: > "$STUB_LOG.cancel"
rc=$(run_eb)
ok "F2 failure: next tick retries the cancel and keeps the failed record" "[ $rc = 0 ] && grep -qx 301 '$STUB_LOG.cancel' && jq -e '.state==\"failed\"' '$REC' >/dev/null && [ -f '$CANCEL_DIR/$BUILD_TIP.json' ]"
ok "F2 failure: no second trial starts while the failed record remains" "[ \$(grep -c '^create factory/batch/early-' '$STUB_LOG.refs') = 1 ]"

reset_all; enable_flag
jq '.merge.ciTotalWaitMaxMinutes=1 | .repositories["Test App"].preMergeStatusWaitMinutes=1' "$P" > "$T/p" && mv "$T/p" "$P"
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
rc=$(run_eb)
printf '{"total_count":2,"check_runs":[{"name":"build","status":"in_progress","conclusion":"","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"in_progress","conclusion":"","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
jq --arg t "$(old_iso 10)" '.startedAt=$t' "$REC" > "$T/r" && mv "$T/r" "$REC"
printf '{"total_count":1,"workflow_runs":[{"id":302,"status":"in_progress"}]}' > "$STUB_CTRL/runs-$BUILD_TIP.json"
: > "$STUB_CTRL/fail-cancel"
: > "$STUB_LOG.cancel"
rc=$(run_eb)
ok "F2 timeout: failed record and cancel file stay after a failed cancel" "[ $rc = 0 ] && jq -e '.state==\"failed\"' '$REC' >/dev/null && [ -f '$CANCEL_DIR/$BUILD_TIP.json' ] && grep -qx 302 '$STUB_LOG.cancel'"
: > "$STUB_LOG.cancel"
rc=$(run_eb)
ok "F2 timeout: next tick retries the cancel and keeps the failed record" "[ $rc = 0 ] && grep -qx 302 '$STUB_LOG.cancel' && jq -e '.state==\"failed\"' '$REC' >/dev/null && [ -f '$CANCEL_DIR/$BUILD_TIP.json' ]"
ok "F2 timeout: no second trial starts while the failed record remains" "[ \$(grep -c '^create factory/batch/early-' '$STUB_LOG.refs') = 1 ]"

echo "--- F3: an interrupted or failed test branch create leaves a cancel marker for the build tip"
reset_all; enable_flag
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
: > "$STUB_CTRL/hook-term-test-create"
rc=$(run_eb_signal)
ok "F3 signal: TERM during test branch create writes a cancel file for the build tip and cleans branches" "[ $rc = 143 ] && [ -f '$CANCEL_DIR/$BUILD_TIP.json' ] && [ ! -f '$REC' ] && [ \"\$(branch_files_left)\" = 0 ] && locks_free"
printf '{"total_count":1,"workflow_runs":[{"id":401,"status":"in_progress"}]}' > "$STUB_CTRL/runs-$BUILD_TIP.json"
: > "$STUB_LOG.cancel"
rc=$(run_eb)
ok "F3 signal: next tick cancels a run listed on the build tip" "[ $rc = 0 ] && grep -qx 401 '$STUB_LOG.cancel'"

reset_all; enable_flag
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
: > "$STUB_CTRL/hook-lost-create-test-reply"
rc=$(run_eb)
ok "F3 error: a lost test branch create reply writes a cancel file for the build tip and cleans branches" "[ $rc = 0 ] && [ -f '$CANCEL_DIR/$BUILD_TIP.json' ] && [ ! -f '$REC' ] && [ \"\$(branch_files_left)\" = 0 ] && locks_free"
printf '{"total_count":1,"workflow_runs":[{"id":402,"status":"in_progress"}]}' > "$STUB_CTRL/runs-$BUILD_TIP.json"
: > "$STUB_LOG.cancel"
rc=$(run_eb)
ok "F3 error: next tick cancels a run listed on the build tip" "[ $rc = 0 ] && grep -qx 402 '$STUB_LOG.cancel'"

echo "--- F4: an unreadable startedAt voids the trial and cancels its runs"
start_two_ready
rc=$(run_eb)
jq '.startedAt="not-a-time"' "$REC" > "$T/r" && mv "$T/r" "$REC"
printf '{"total_count":1,"workflow_runs":[{"id":501,"status":"in_progress"}]}' > "$STUB_CTRL/runs-$BUILD_TIP.json"
: > "$STUB_LOG.cancel"
rc=$(run_eb)
ok "F4: unreadable start time cancels the listed run and deletes the branch" "[ $rc = 0 ] && grep -qx 501 '$STUB_LOG.cancel' && [ \"\$(branch_files_left)\" = 0 ] && [ -f '$CANCEL_DIR/$BUILD_TIP.json' ]"
ok "F4: the record is removed" "[ ! -f '$REC' ]"

echo "--- F5: a skipped record stays under 30 minutes and expires after 30 minutes or an unreadable start time"
reset_all; enable_flag
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
printf '[{"name":"build","conclusion":"FAILURE","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"},{"name":"test","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"}]' > "$STUB_CTRL/pr-6.checks"
rc=$(run_eb)
ok "F5 prep: an unready pair writes a skipped record" "[ $rc = 0 ] && jq -e '.state==\"skipped\"' '$REC' >/dev/null"
rm -f "$STUB_CTRL/pr-6.checks"
: > "$STUB_LOG.refs"
rc=$(run_eb)
ok "F5: a skipped record under 30 minutes stays and starts no trial" "[ $rc = 0 ] && jq -e '.state==\"skipped\"' '$REC' >/dev/null && ! grep -q '^create factory/batch/early-' '$STUB_LOG.refs'"
jq --arg t "$(old_iso 31)" '.startedAt=$t' "$REC" > "$T/r" && mv "$T/r" "$REC"
rc=$(run_eb)
ok "F5: an older skipped record is replaced and the now-ready pair starts" "[ $rc = 0 ] && jq -e '.state==\"testing\" and (.members|length)==2' '$REC' >/dev/null && grep -q '^create factory/batch/early-' '$STUB_LOG.refs'"

reset_all; enable_flag
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
printf '[{"name":"build","conclusion":"FAILURE","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"},{"name":"test","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"}]' > "$STUB_CTRL/pr-6.checks"
rc=$(run_eb)
rm -f "$STUB_CTRL/pr-6.checks"
jq '.startedAt="not-a-time"' "$REC" > "$T/r" && mv "$T/r" "$REC"
rc=$(run_eb)
ok "F5: a skipped record with an unreadable start time is replaced and the now-ready pair starts" "[ $rc = 0 ] && jq -e '.state==\"testing\" and (.members|length)==2' '$REC' >/dev/null"

echo "--- F3 finding: an unreadable or unparsable claim keeps the record unchanged instead of voiding it"
reset_all; enable_flag
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
rc=$(run_eb); rc=$(run_eb)
ok "F3 prep: record is passed" "jq -e '.state==\"passed\"' '$REC' >/dev/null"
F3_CLAIM="$SF/state/claims/test-app/ENG-2/state.json"
printf '{broken\n' > "$F3_CLAIM"
rc=$(run_eb)
ok "F3 unparsable: a malformed claim keeps the passed record and its branch" "[ $rc = 0 ] && jq -e '.state==\"passed\"' '$REC' >/dev/null && [ ! -f '$CANCEL_DIR/$BUILD_TIP.json' ] && [ \"\$(branch_files_left)\" = 1 ] && ! grep -q 'candidate list changed' '$SF/logs/factory.jsonl'"
ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
chmod 000 "$F3_CLAIM"
rc=$(run_eb)
chmod 644 "$F3_CLAIM"
ok "F3 unreadable: an unreadable claim keeps the passed record and its branch" "[ $rc = 0 ] && jq -e '.state==\"passed\"' '$REC' >/dev/null && [ ! -f '$CANCEL_DIR/$BUILD_TIP.json' ] && [ \"\$(branch_files_left)\" = 1 ] && ! grep -q 'candidate list changed' '$SF/logs/factory.jsonl'"

reset_all; enable_flag
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
rc=$(run_eb)
printf '{"total_count":2,"check_runs":[{"name":"build","status":"completed","conclusion":"failure","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
rc=$(run_eb)
ok "F3 prep: record is failed" "jq -e '.state==\"failed\"' '$REC' >/dev/null"
CREATES_BEFORE=$(grep -c '^create factory/batch/early-' "$STUB_LOG.refs")
printf '{broken\n' > "$SF/state/claims/test-app/ENG-2/state.json"
rc=$(run_eb)
ok "F3 failed record: a malformed claim keeps the failed record and starts no second trial" "[ $rc = 0 ] && jq -e '.state==\"failed\"' '$REC' >/dev/null && ! grep -q 'candidate list changed' '$SF/logs/factory.jsonl' && [ \$(grep -c '^create factory/batch/early-' '$STUB_LOG.refs') = $CREATES_BEFORE ]"

echo "--- F4 finding: a testing record whose check or status read keeps erroring times out"
reset_all; enable_flag
jq '.merge.ciTotalWaitMaxMinutes=1 | .repositories["Test App"].preMergeStatusWaitMinutes=1' "$P" > "$T/p" && mv "$T/p" "$P"
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
rc=$(run_eb)
: > "$STUB_CTRL/fail-checks-$BUILD_TIP"
jq --arg t "$(old_iso 10)" '.startedAt=$t' "$REC" > "$T/r" && mv "$T/r" "$REC"
rc=$(run_eb)
ok "F4 checks error: an unreadable check past the limit becomes failed and voids the run" "[ $rc = 0 ] && jq -e '.state==\"failed\"' '$REC' >/dev/null && grep -q 'timed out after 2 minutes' '$SF/logs/factory.jsonl' && [ -f '$CANCEL_DIR/$BUILD_TIP.json' ]"

reset_all; enable_flag
jq '.merge.ciTotalWaitMaxMinutes=1 | .repositories["Test App"].preMergeStatusWaitMinutes=1 | .repositories["Test App"].preMergeStatus="tests macOS"' "$P" > "$T/p" && mv "$T/p" "$P"
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
rc=$(run_eb)
printf '{"total_count":2,"check_runs":[{"name":"build","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
printf 'x' > "$STUB_CTRL/status-fail-$BUILD_TIP"
jq --arg t "$(old_iso 10)" '.startedAt=$t' "$REC" > "$T/r" && mv "$T/r" "$REC"
rc=$(run_eb)
ok "F4 status error: an unreadable status past the limit becomes failed and voids the run" "[ $rc = 0 ] && jq -e '.state==\"failed\"' '$REC' >/dev/null && grep -q 'timed out after 2 minutes' '$SF/logs/factory.jsonl' && [ -f '$CANCEL_DIR/$BUILD_TIP.json' ]"

echo "--- adoption then a new thread: adopted group of three rebuilds the other two and never keeps the adopted commit"
B2=dddddddddddddddddddddddddddddddddddddddd
reset_all; enable_flag
jq '.repositories["Test App"].preMergeStatus="tests macOS"' "$P" > "$T/p" && mv "$T/p" "$P"
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z
ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
ready_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
rc=$(run_eb); rc=$(run_eb)
ok "adopt thread prep: three-member record is passed" "jq -e '.state==\"passed\" and (.members|length)==3' '$REC' >/dev/null"
ADOPT_BRANCH=$(jq -r .branch "$REC")
printf '%s' "$B2" > "$STUB_CTRL/build-tip-r2"
printf '0' > "$STUB_CTRL/threads-open-after-6"
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_LOG.refs"; : > "$STUB_LOG.merges"
rc=$(run_mb FACTORY_THREAD_POLL_SECONDS=0)
ok "adopt thread: exits 0 and only the other two merge" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 2 ] && grep -q '^pr merge 5 ' '$STUB_LOG.merges' && grep -q '^pr merge 7 ' '$STUB_LOG.merges' && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges'"
ok "adopt thread: the adopted branch is deleted and exactly one -r2 build branch is made" "grep -qx \"delete $ADOPT_BRANCH\" '$STUB_LOG.refs' && [ \$(grep -c '^create factory/batch-build/test-app-[0-9]*-[0-9]*-r2 ' '$STUB_LOG.refs') = 1 ] && ! grep -q '^create factory/batch-build/test-app-[0-9]*-[0-9]* ' '$STUB_LOG.refs'"
ok "adopt thread: the rebuilt group merges only the other two heads into the new build tip" "grep -q \"^merge-into factory/batch-build/test-app-[0-9]*-[0-9]*-r2 $H1\\\$\" '$STUB_LOG.mi' && grep -q \"^merge-into factory/batch-build/test-app-[0-9]*-[0-9]*-r2 $H3\\\$\" '$STUB_LOG.mi' && ! grep -q \"^merge-into factory/batch-build/.*-r2 $H2\\\$\" '$STUB_LOG.mi' && grep -q \"^create factory/batch/test-app-[0-9]*-[0-9]*-r2 $B2\\\$\" '$STUB_LOG.refs' && grep -q \"commits/$B2/check-runs\" '$STUB_LOG'"
ok "adopt thread: no early branch, lock or record is left" "[ \"\$(find '$STUB_CTRL' -maxdepth 1 -name 'branch-factory_batch_early-*' | wc -l | tr -d ' ')\" = 0 ] && [ \"\$(find '$STUB_CTRL' -maxdepth 1 -name 'branch-factory_batch*' | wc -l | tr -d ' ')\" = 0 ] && locks_free && [ ! -f '$REC' ]"

echo "--- adoption then a new thread: adopted group of two merges nothing and exits 9"
reset_all; enable_flag
jq '.repositories["Test App"].preMergeStatus="tests macOS"' "$P" > "$T/p" && mv "$T/p" "$P"
ready_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z
ready_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
rc=$(run_eb); rc=$(run_eb)
ok "adopt thread two prep: two-member record is passed" "jq -e '.state==\"passed\" and (.members|length)==2' '$REC' >/dev/null"
ADOPT_BRANCH=$(jq -r .branch "$REC")
printf '0' > "$STUB_CTRL/threads-open-after-6"
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_LOG.refs"; : > "$STUB_LOG.merges"
rc=$(run_mb FACTORY_THREAD_POLL_SECONDS=0); wait_for_lines "$STUB_LOG.single" 1
ok "adopt thread two: exits 9 and nothing merges" "[ $rc = 9 ] && [ ! -s '$STUB_LOG.merges' ]"
ok "adopt thread two: the adopted branch is deleted and no early branch or lock is left" "grep -qx \"delete $ADOPT_BRANCH\" '$STUB_LOG.refs' && [ \"\$(find '$STUB_CTRL' -maxdepth 1 -name 'branch-factory_batch_early-*' | wc -l | tr -d ' ')\" = 0 ] && locks_free && [ ! -f '$REC' ]"

echo "--- no record file: a batch makes no extra base tip read before its build"
reset_all
add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_LOG"
rc=$(run_mb)
ok "no record: the batch takes the normal path and builds a branch" "[ $rc = 0 ] && grep -q '^create factory/batch-build/' '$STUB_LOG.refs'"
PRE_BUILD_BASE_READS=$(awk '/api -X POST repos\/acme\/test-app\/git\/refs/ {exit} /branches\/main --jq \.commit\.sha/ {n++} END {print n+0}' "$STUB_LOG")
ok "no record: base tip is read once before the build and three times on the normal route" "[ '$PRE_BUILD_BASE_READS' = 1 ] && [ \$(grep -c 'api repos/acme/test-app/branches/main --jq .commit.sha' '$STUB_LOG') = 3 ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ "$fail" = 0 ]
