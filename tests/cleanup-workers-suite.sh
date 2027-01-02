#!/bin/bash
# shellcheck disable=SC2034,SC2154
# tests/cleanup-workers-suite.sh [REPO_DIR]
# Idle workers and orphan batch refs.
# Stubbed suite for bin/cleanup.sh; uses the shared stubs and fixture in tests/cleanup-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/cleanup-lib.sh"

jq '.enabled=true' "$SF/intake-policy.json" > "$SF/intake-policy.json.tmp" && mv "$SF/intake-policy.json.tmp" "$SF/intake-policy.json"
echo "--- DEV-571 AC1: a settled worker with a reclaimable terminal on a released claim is released"
reset_fixtures
set_claim_worker DEV-201 released disp-1
set_worker_show disp-1 "$(worker_show_json settled 2026-01-01T00:00:00Z)"
run_cleanup
ok "settled worker with a reclaimable terminal on a released claim is released" "[ $rc = 0 ] && grep -q '^orca orchestration worker-release --dispatch disp-1 ' '$STUB_LOG' && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && printf '%s\n' '$out' | grep -q '^stopped worker disp-1 for DEV-201 (claim released, idle '"
ok "the release records stoppedDispatchId on the claim" "jq -e '.stoppedDispatchId==\"disp-1\" and (.workerStoppedAt|type)==\"string\"' '$SF/state/claims/test-app/DEV-201/state.json' >/dev/null"
ok "a worker release keeps the summary line unchanged" "printf '%s\n' '$out' | tail -1 | grep -q '^cleanup: removed 0 workspace(s), 0 scoring folder(s), held 0, failed 0$'"
ok "a worker release logs one stopped worker JSONL line" "jq -s -e 'any(.[]; .stage==\"worker\" and .issue==\"DEV-201\" and (.result|contains(\"stopped worker disp-1\")))' '$SF/logs/factory.jsonl' >/dev/null"
reset_fixtures
set_claim_worker DEV-202 released disp-2
set_worker_show disp-2 "$(worker_show_json stopped 2026-01-01T00:00:00Z)"
run_cleanup
ok "a stopped worker whose terminal is already released is recorded without an Orca worker call" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-2\"' '$SF/state/claims/test-app/DEV-202/state.json' >/dev/null && printf '%s\n' '$out' | grep -q '^stopped worker disp-2 for DEV-202 (claim released, idle '"

echo "--- DEV-571 AC1b: a live unreported idle worker whose turn is done is stopped"
reset_fixtures
set_claim_worker DEV-203 released disp-3
set_worker_show disp-3 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-203 disp-3 "$OLD_IDLE_EPOCH"
run_cleanup
ok "live unreported idle worker is stopped with worker-stop" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-3 ' '$STUB_LOG' && ! grep -q '^orca orchestration worker-release ' '$STUB_LOG' && printf '%s\n' '$out' | grep -q '^stopped worker disp-3 for DEV-203 (claim released, idle '"
ok "the idle stop records stoppedDispatchId on the claim" "jq -e '.stoppedDispatchId==\"disp-3\" and (.workerStoppedAt|type)==\"string\"' '$SF/state/claims/test-app/DEV-203/state.json' >/dev/null"

echo "--- DEV-571 AC2: a live pull request or merge queue lock protects the worker"
reset_fixtures
set_claim_worker DEV-204 "done" disp-4 '.prNumber=204'
set_worker_show disp-4 "$(worker_show_json settled 2026-01-01T00:00:00Z)"
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" acquire pr-204 suite-owner 90 || exit 2
run_cleanup
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" release pr-204 suite-owner
ok "settled worker under a live pr lock is not released" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e 'has(\"stoppedDispatchId\")|not' '$SF/state/claims/test-app/DEV-204/state.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-205 "done" disp-5
set_worker_show disp-5 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-205 disp-5 "$OLD_IDLE_EPOCH"
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" acquire merge-queue merge-DEV-205-pr205 90 || exit 2
run_cleanup
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" release merge-queue merge-DEV-205-pr205
ok "idle worker under a merge queue lock for its pull request is not stopped" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e 'has(\"stoppedDispatchId\")|not' '$SF/state/claims/test-app/DEV-205/state.json' >/dev/null"

echo "--- F2 (DEV-596 fix round 1): a lock.sh exit other than 0 or 1 counts as held, idle worker left alone"
reset_fixtures
set_claim_worker DEV-238 "done" disp-238
set_worker_show disp-238 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-238 disp-238 "$OLD_IDLE_EPOCH"
cp "$SF/bin/lock.sh" "$SF/bin/lock.sh.real"
cat > "$SF/bin/lock.sh" <<'EOS'
#!/bin/bash
if [ "$1" = show ] && [ "$2" = merge-queue ]; then
  echo "simulated lock.sh failure" >&2
  exit 3
fi
exec "$(dirname "$0")/lock.sh.real" "$@"
EOS
chmod +x "$SF/bin/lock.sh"
run_cleanup
mv "$SF/bin/lock.sh.real" "$SF/bin/lock.sh"
ok "a lock.sh exit other than 0 or 1 for merge-queue counts as held and leaves the idle worker alone" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e 'has(\"stoppedDispatchId\")|not' '$SF/state/claims/test-app/DEV-238/state.json' >/dev/null"

echo "--- DEV-571 AC3: a working worker is not stopped"
reset_fixtures
set_claim_worker DEV-206 released disp-6
set_worker_show disp-6 "$(worker_show_json working 2026-01-01T00:00:00Z)"
run_cleanup
ok "a working worker is not stopped" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && ! printf '%s\n' '$out' | grep -q 'stopped worker'"

echo "--- DEV-571 AC4: the idle threshold keeps younger workers and falls back to 6 hours"
reset_fixtures
set_claim_worker DEV-207 released disp-7
YOUNG_AT=$(utc_ago 1 H)
set_worker_show disp-7 "$(worker_show_json idle "$YOUNG_AT")"
set_idle_marker DEV-207 disp-7 "$YOUNG_IDLE_EPOCH"
run_cleanup
ok "a live idle worker younger than the 6 hour default is not stopped" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"
reset_fixtures
set_claim_worker DEV-208 released disp-8
set_worker_show disp-8 "$(worker_show_json settled "$YOUNG_AT")"
run_cleanup
ok "a settled worker with a reclaimable terminal younger than the 6 hour default is not released" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"
OLD_AT=$(utc_ago 7 H)
set_claim_worker DEV-209 released disp-9
set_worker_show disp-9 "$(worker_show_json idle "$OLD_AT")"
set_idle_marker DEV-209 disp-9 "$OLD_IDLE_EPOCH"
FACTORY_CLEANUP_WORKER_MAX_IDLE_HOURS=0 run_cleanup
ok "a zero threshold falls back to 6 hours and stops the older live idle worker" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-9 ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-9\"' '$SF/state/claims/test-app/DEV-209/state.json' >/dev/null"
set_claim_worker DEV-210 released disp-10
set_worker_show disp-10 "$(worker_show_json settled "$OLD_AT")"
FACTORY_CLEANUP_WORKER_MAX_IDLE_HOURS=not-a-number run_cleanup
ok "a non-numeric threshold falls back to the 6 hour default and releases the older settled worker" "[ $rc = 0 ] && grep -q '^orca orchestration worker-release --dispatch disp-10 ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-10\"' '$SF/state/claims/test-app/DEV-210/state.json' >/dev/null"

echo "--- DEV-571 AC5: a stop is attempted and logged once across sweeps"
reset_fixtures
set_claim_worker DEV-211 "done" disp-11
set_worker_show disp-11 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-211 disp-11 "$OLD_IDLE_EPOCH"
: > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"
out1=$("$CLEANUP" 2>&1); rc1=$?
out2=$("$CLEANUP" 2>&1); rc2=$?
ok "two cleanup runs make one worker-stop call" "[ $rc1 = 0 ] && [ $rc2 = 0 ] && [ \"\$(grep -c '^orca orchestration worker-stop --dispatch disp-11 ' '$STUB_LOG')\" = 1 ]"
ok "two cleanup runs log one stopped worker line" "[ \"\$(grep -c 'stopped worker disp-11' '$SF/logs/factory.jsonl')\" = 1 ] && printf '%s\n' '$out1' | grep -q '^stopped worker disp-11 ' && ! printf '%s\n' '$out2' | grep -q 'stopped worker'"

echo "--- DEV-571 AC6: active stages, onHold holds and claims at the worker stage are never stopped"
reset_fixtures
set_claim_worker DEV-212 dev disp-12
set_worker_show disp-12 "$(worker_show_json settled 2026-01-01T00:00:00Z)"
run_cleanup
ok "a settled worker on an active dev claim still at its stage is not stopped" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"
reset_fixtures
set_claim_worker DEV-213 idea-design disp-13
set_worker_show disp-13 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-213 disp-13 "$OLD_IDLE_EPOCH"
run_cleanup
ok "a worker on an active idea stage is not stopped" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"
reset_fixtures
set_claim_worker DEV-214 "done" disp-14 '.onHold=true'
set_worker_show disp-14 "$(worker_show_json settled 2026-01-01T00:00:00Z)"
run_cleanup
ok "a worker on a claim parked on an owner question is not stopped" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"

echo "--- DEV-571 AC6b: an active claim moved past the worker's stage still closes that idle worker"
reset_fixtures
set_claim_worker DEV-215 dev disp-15 '.dispatchStage="review"'
set_worker_show disp-15 "$(worker_show_json settled 2026-01-01T00:00:00Z)"
run_cleanup
ok "a settled worker whose claim moved to another stage is released" "[ $rc = 0 ] && grep -q '^orca orchestration worker-release --dispatch disp-15 ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-15\"' '$SF/state/claims/test-app/DEV-215/state.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-216 dev disp-16 '.dispatchStage="review"'
set_worker_show disp-16 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-216 disp-16 "$OLD_IDLE_EPOCH"
run_cleanup
ok "a live idle worker whose claim moved to another stage is stopped" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-16 ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-16\"' '$SF/state/claims/test-app/DEV-216/state.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-217 dev disp-17 '.dispatchStage="dev"'
set_worker_show disp-17 "$(worker_show_json settled 2026-01-01T00:00:00Z)"
run_cleanup
ok "a worker whose dispatch stage matches the current claim stage is left alone" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"

echo "--- DEV-571 AC7: dry run reports the stop and calls nothing"
reset_fixtures
set_claim_worker DEV-218 released disp-18
set_worker_show disp-18 "$(worker_show_json settled 2026-01-01T00:00:00Z)"
run_cleanup --dry
ok "dry run prints would stop worker" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^would stop worker disp-18 for DEV-218 (claim released, idle '"
ok "dry run calls no worker command and records nothing" "! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e 'has(\"stoppedDispatchId\")|not' '$SF/state/claims/test-app/DEV-218/state.json' >/dev/null && [ ! -s '$SF/logs/factory.jsonl' ]"

echo "--- DEV-571: dry run leaves a stopped stale-dispatch reconciliation read-only"
reset_fixtures
set_claim_worker DEV-249 dev disp-249 '.stoppedDispatchId="disp-stale-stopped" | .staleDispatchIds=["disp-stale-stopped"]'
set_idle_marker DEV-249 disp-stale-stopped "$OLD_IDLE_EPOCH"
state_249="$SF/state/claims/test-app/DEV-249/state.json"
marker_249="$SF/state/claims/test-app/DEV-249/idle-worker-disp-stale-stopped.json"
state_before=$(cat "$state_249")
marker_before=$(cat "$marker_249")
S0=$(snap)
run_cleanup --dry
S1=$(snap)
ok "dry run reports would clear stale dispatch and leaves a sane exit and summary" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^would clear stale dispatch disp-stale-stopped for DEV-249$' && printf '%s\n' '$out' | tail -1 | grep -q '^cleanup: removed 0 workspace(s), 0 scoring folder(s), held 0, failed 0$'"
ok "dry run does not rewrite claim state or delete the idle marker" "[ \"\$(cat '$state_249')\" = '$state_before' ] && [ -f '$marker_249' ] && [ \"\$(cat '$marker_249')\" = '$marker_before' ] && jq -e '.stoppedDispatchId==\"disp-stale-stopped\" and .staleDispatchIds==[\"disp-stale-stopped\"]' '$state_249' >/dev/null"
ok "dry run changes nothing under HOME during stale-dispatch reconciliation" "snap_diff \"home\" \"\$S0\" \"\$S1\""

echo "--- DEV-571 AC8: unreadable worker-show stops nothing and leaves no hold line"
reset_fixtures
set_claim_worker DEV-219 released disp-19
mkdir -p "$STUB_CTRL/worker-show"
: > "$STUB_CTRL/worker-show/disp-19.fail"
run_cleanup
ok "a failed worker-show stops nothing, prints no hold line and keeps the summary" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && ! printf '%s\n' '$out' | grep -q '^hold ' && [ \"\$(printf '%s\n' \"\$out\" | tail -1)\" = 'cleanup: removed 0 workspace(s), 0 scoring folder(s), held 0, failed 0' ]"
rm -f "$STUB_CTRL/worker-show/disp-19.fail"
: > "$STUB_CTRL/worker-show/disp-19.empty"
run_cleanup
ok "an empty worker-show stops nothing and keeps the summary unchanged" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && ! printf '%s\n' '$out' | grep -q '^hold ' && printf '%s\n' '$out' | tail -1 | grep -q '^cleanup: removed 0 workspace(s), 0 scoring folder(s), held 0, failed 0$'"

echo "--- DEV-571 AC9: a live worker with a missing or unrecognized activity is never treated as idle"
reset_fixtures
set_claim_worker DEV-220 released disp-20
set_worker_show disp-20 "$(worker_show_json no-activity 2026-01-01T00:00:00Z)"
run_cleanup
ok "a worker-show with no activity field on a live worker is not stopped" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && ! printf '%s\n' '$out' | grep -q 'stopped worker'"
reset_fixtures
set_claim_worker DEV-221 released disp-21
set_worker_show disp-21 "$(worker_show_json paused 2026-01-01T00:00:00Z)"
run_cleanup
ok "a worker-show with an unrecognized activity value is not stopped" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && ! printf '%s\n' '$out' | grep -q 'stopped worker'"

echo "--- DEV-571: a failed release on a settled reclaimable worker is not recorded as stopped"
reset_fixtures
set_claim_worker DEV-222 released disp-22
set_worker_show disp-22 "$(worker_show_json settled 2026-01-01T00:00:00Z)"
mkdir -p "$STUB_CTRL/worker-release"
: > "$STUB_CTRL/worker-release/disp-22.fail"
run_cleanup
ok "a failed settled worker release warns, exits 0 and keeps failed 0" "[ $rc = 0 ] && grep -q 'WARNING: worker stop failed for disp-22' '$SF/logs/factory.jsonl' && printf '%s\n' '$out' | tail -1 | grep -q '^cleanup: removed 0 workspace(s), 0 scoring folder(s), held 0, failed 0$' && ! printf '%s\n' '$out' | grep -q '^stopped worker '"
ok "a failed settled worker release records nothing despite the worker status being settled" "jq -e 'has(\"stoppedDispatchId\")|not' '$SF/state/claims/test-app/DEV-222/state.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-223 released disp-23
set_worker_show disp-23 "$(worker_show_json settled 2026-01-01T00:00:00Z)"
mkdir -p "$STUB_CTRL/worker-release"
: > "$STUB_CTRL/worker-release/disp-23.retained"
run_cleanup
ok "a release retained by the user is recorded without a warning" "[ $rc = 0 ] && ! grep -q 'WARNING' '$SF/logs/factory.jsonl' && jq -e '.stoppedDispatchId==\"disp-23\"' '$SF/state/claims/test-app/DEV-223/state.json' >/dev/null && printf '%s\n' '$out' | grep -q '^stopped worker disp-23 for DEV-223 '"
: > "$STUB_LOG"
run_cleanup
ok "a retained worker is not warned about again on a later sweep" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-release ' '$STUB_LOG' && ! grep -q 'WARNING' '$SF/logs/factory.jsonl'"
reset_fixtures
set_claim_worker DEV-224 released disp-24
set_worker_show disp-24 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-224 disp-24 "$OLD_IDLE_EPOCH"
mkdir -p "$STUB_CTRL/worker-stop"
: > "$STUB_CTRL/worker-stop/disp-24.fail"
run_cleanup
ok "a failed live worker stop warns without failing the sweep and records nothing" "[ $rc = 0 ] && grep -q 'WARNING: worker stop failed for disp-24' '$SF/logs/factory.jsonl' && jq -e 'has(\"stoppedDispatchId\")|not' '$SF/state/claims/test-app/DEV-224/state.json' >/dev/null"

echo "--- DEV-571: worker-stop on a worker that settled during the stop falls through to release"
reset_fixtures
set_claim_worker DEV-225 released disp-25
set_worker_show disp-25 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-225 disp-25 "$OLD_IDLE_EPOCH"
mkdir -p "$STUB_CTRL/worker-stop"
: > "$STUB_CTRL/worker-stop/disp-25.already"
run_cleanup
ok "a stop that raced a report calls worker-release instead of trusting alreadySettled" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-25 ' '$STUB_LOG' && grep -q '^orca orchestration worker-release --dispatch disp-25 ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-25\"' '$SF/state/claims/test-app/DEV-225/state.json' >/dev/null && ! grep -q 'WARNING' '$SF/logs/factory.jsonl'"

echo "--- DEV-571: pending behavior is unchanged for worker-only work"
reset_fixtures
set_claim_worker DEV-226 released disp-26
set_worker_show disp-26 "$(worker_show_json settled 2026-01-01T00:00:00Z)"
run_cleanup --pending
ok "pending exits 1 for an idle worker on a released claim with nothing else pending" "[ $rc = 1 ] && [ -z '$out' ]"
ok "pending for the idle worker makes no worker call and records no stop" "! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e 'has(\"stoppedDispatchId\")|not' '$SF/state/claims/test-app/DEV-226/state.json' >/dev/null"
: > "$STUB_LOG"
"$SF/precheck-health.sh" >"$T/pre226.out" 2>"$T/pre226.err"; rc=$?
ok "precheck-health does not wake for an idle worker alone" "[ $rc = 1 ]"
reset_fixtures
set_claim_worker DEV-227 dev disp-27 '.staleDispatchIds=["disp-stale-pending"]'
set_worker_show disp-stale-pending "$(worker_show_json settled 2026-01-01T00:00:00Z)"
run_cleanup --pending
ok "pending exits 1 for a stranded worker alone and clears no marker" "[ $rc = 1 ] && [ -z '$out' ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.staleDispatchIds==[\"disp-stale-pending\"]' '$SF/state/claims/test-app/DEV-227/state.json' >/dev/null"

echo "--- DEV-571: a stranded worker from a failed stage-change stop is retried and cleared"
reset_fixtures
set_claim_worker DEV-228 dev disp-28 '.staleDispatchId="disp-stale"'
set_worker_show disp-stale "$(worker_show_json settled 2026-01-01T00:00:00Z)"
run_cleanup
ok "a stranded settled worker is released and its marker cleared" "[ $rc = 0 ] && grep -q '^orca orchestration worker-release --dispatch disp-stale ' '$STUB_LOG' && printf '%s\n' '$out' | grep -q '^stopped stranded worker disp-stale for DEV-228$' && jq -e 'has(\"staleDispatchId\")|not' '$SF/state/claims/test-app/DEV-228/state.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-229 dev disp-29 '.staleDispatchIds=["disp-stale-idle"]'
set_worker_show disp-stale-idle "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-229 disp-stale-idle "$OLD_IDLE_EPOCH"
run_cleanup
ok "a stranded live idle worker is stopped and its marker cleared" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-stale-idle ' '$STUB_LOG' && printf '%s\n' '$out' | grep -q '^stopped stranded worker disp-stale-idle for DEV-229$' && jq -e 'has(\"staleDispatchIds\")|not' '$SF/state/claims/test-app/DEV-229/state.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-230 dev disp-30 '.staleDispatchIds=["disp-stale-working"]'
set_worker_show disp-stale-working "$(worker_show_json working 2026-01-01T00:00:00Z)"
set_idle_marker DEV-230 disp-stale-working "$OLD_IDLE_EPOCH"
run_cleanup
ok "a stranded working worker is left alone and keeps its marker" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.staleDispatchIds==[\"disp-stale-working\"]' '$SF/state/claims/test-app/DEV-230/state.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-231 dev disp-31 '.staleDispatchIds=["disp-stale-young"]'
set_worker_show disp-stale-young "$(worker_show_json idle "$YOUNG_AT")"
set_idle_marker DEV-231 disp-stale-young "$YOUNG_IDLE_EPOCH"
run_cleanup
ok "a stranded idle worker younger than the threshold is left alone" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.staleDispatchIds==[\"disp-stale-young\"]' '$SF/state/claims/test-app/DEV-231/state.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-232 dev disp-32 '.staleDispatchIds=["disp-stale-fail"]'
set_worker_show disp-stale-fail "$(worker_show_json settled 2026-01-01T00:00:00Z)"
mkdir -p "$STUB_CTRL/worker-release"
: > "$STUB_CTRL/worker-release/disp-stale-fail.fail"
run_cleanup
ok "a failed stranded release warns and keeps the marker for a later retry" "[ $rc = 0 ] && grep -q 'WARNING: stranded worker stop failed for disp-stale-fail' '$SF/logs/factory.jsonl' && jq -e '.staleDispatchIds==[\"disp-stale-fail\"]' '$SF/state/claims/test-app/DEV-232/state.json' >/dev/null"
ok "repeated failing stranded stops still leave pending unchanged and the sweep at failed 0" "run_cleanup --pending; [ $rc = 1 ] && run_cleanup; [ $rc = 0 ] && printf '%s\n' '$out' | tail -1 | grep -q 'failed 0$'"

echo "--- DEV-571: every stranded worker from consecutive failed stops is retried, not only the latest"
reset_fixtures
set_claim_worker DEV-233 dev disp-33 '.staleDispatchIds=["disp-stale-a","disp-stale-b"]'
set_worker_show disp-stale-a "$(worker_show_json settled 2026-01-01T00:00:00Z)"
set_worker_show disp-stale-b "$(worker_show_json settled 2026-01-01T00:00:00Z)"
mkdir -p "$STUB_CTRL/worker-release"
: > "$STUB_CTRL/worker-release/disp-stale-b.fail"
run_cleanup
ok "the sweep retries every stranded dispatch in the array" "[ $rc = 0 ] && grep -q '^orca orchestration worker-release --dispatch disp-stale-a ' '$STUB_LOG' && grep -q '^orca orchestration worker-release --dispatch disp-stale-b ' '$STUB_LOG' && printf '%s\n' '$out' | grep -q '^stopped stranded worker disp-stale-a for DEV-233$'"
ok "the one that fails to stop stays recorded while the other is cleared" "jq -e '.staleDispatchIds==[\"disp-stale-b\"]' '$SF/state/claims/test-app/DEV-233/state.json' >/dev/null"
rm -f "$STUB_CTRL/worker-release/disp-stale-b.fail"
run_cleanup
ok "a later sweep clears the remaining stranded dispatch and drops the now-empty array" "[ $rc = 0 ] && grep -q '^orca orchestration worker-release --dispatch disp-stale-b ' '$STUB_LOG' && jq -e 'has(\"staleDispatchIds\")|not' '$SF/state/claims/test-app/DEV-233/state.json' >/dev/null"

echo "--- DEV-571: a stranded worker whose terminal is already released is cleared without a warning"
reset_fixtures
set_claim_worker DEV-234 dev disp-34 '.staleDispatchIds=["disp-stale-d"]'
set_worker_show disp-stale-d "$(worker_show_json stopped 2026-01-01T00:00:00Z)"
mkdir -p "$STUB_CTRL/worker-release"
: > "$STUB_CTRL/worker-release/disp-stale-d.fail"
run_cleanup
ok "a stranded worker with a released terminal is cleared without a worker call or warning" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && printf '%s\n' '$out' | grep -q '^stopped stranded worker disp-stale-d for DEV-234$' && jq -e 'has(\"staleDispatchIds\")|not' '$SF/state/claims/test-app/DEV-234/state.json' >/dev/null && ! grep -q 'WARNING' '$SF/logs/factory.jsonl'"
reset_fixtures
set_claim_worker DEV-235 dev disp-35 '.staleDispatchIds=["disp-stale-onhold"] | .onHold=true'
set_worker_show disp-stale-onhold "$(worker_show_json settled 2026-01-01T00:00:00Z)"
run_cleanup
ok "a stranded worker on an onHold claim is left alone" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.staleDispatchIds==[\"disp-stale-onhold\"]' '$SF/state/claims/test-app/DEV-235/state.json' >/dev/null"

echo "--- DEV-571: live idle workers are aged from first observation, not start timestamps"
reset_fixtures
set_claim_worker DEV-236 released disp-36
set_worker_show disp-36 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
run_cleanup
ok "an old start timestamp alone does not stop a live idle worker on first sight" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.dispatchId==\"disp-36\" and (.firstIdleAt|type)==\"number\"' '$SF/state/claims/test-app/DEV-236/idle-worker-disp-36.json' >/dev/null"
jq --argjson t "$OLD_IDLE_EPOCH" '.firstIdleAt=$t' "$SF/state/claims/test-app/DEV-236/idle-worker-disp-36.json" > "$T/idle36.tmp" && mv "$T/idle36.tmp" "$SF/state/claims/test-app/DEV-236/idle-worker-disp-36.json"
run_cleanup
ok "once observed idle past the threshold the live worker is stopped and its marker cleared" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-36 ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-36\"' '$SF/state/claims/test-app/DEV-236/state.json' >/dev/null && [ ! -e '$SF/state/claims/test-app/DEV-236/idle-worker-disp-36.json' ]"
reset_fixtures
set_claim_worker DEV-237 released disp-37
set_idle_marker DEV-237 disp-37 "$OLD_IDLE_EPOCH"
set_worker_show disp-37 "$(worker_show_json working 2026-01-01T00:00:00Z)"
run_cleanup
ok "a live working sweep clears an old idle observation marker" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && [ ! -e '$SF/state/claims/test-app/DEV-237/idle-worker-disp-37.json' ]"

echo "--- DEV-571: progress newer than an old idle marker resets the observation"
RECENT_AT=$(utc_ago 1 H)
RECENT_EPOCH=$(iso_epoch "$RECENT_AT")
reset_fixtures
set_claim_worker DEV-250 released disp-250
set_worker_show disp-250 "$(worker_show_json idle 2026-01-01T00:00:00Z | jq --arg p "$RECENT_AT" '.result.dispatch.progressUpdatedAt=$p')"
set_idle_marker DEV-250 disp-250 "$OLD_IDLE_EPOCH"
run_cleanup
ok "an old marker with recent progress keeps the live worker and resets its marker" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e --argjson t '$RECENT_EPOCH' '.dispatchId==\"disp-250\" and .firstIdleAt == \$t' '$SF/state/claims/test-app/DEV-250/idle-worker-disp-250.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-251 released disp-251
set_worker_show disp-251 "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-251 disp-251 "$OLD_IDLE_EPOCH"
set_worker_flip disp-251 1 "$(worker_show_json idle 2026-01-01T00:00:00Z | jq --arg p "$RECENT_AT" '.result.dispatch.progressUpdatedAt=$p')"
run_cleanup
ok "progress newer than the marker reported just before close aborts the idle stop and resets the marker" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e --argjson t '$RECENT_EPOCH' '.dispatchId==\"disp-251\" and .firstIdleAt == \$t' '$SF/state/claims/test-app/DEV-251/idle-worker-disp-251.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-252 released disp-252
set_worker_show disp-252 "$(worker_show_json idle 2026-01-01T00:00:00Z | jq '.result.dispatch.progressUpdatedAt="2025-12-31T00:00:00Z"')"
set_idle_marker DEV-252 disp-252 "$OLD_IDLE_EPOCH"
run_cleanup
ok "an old marker with no newer progress is still stopped" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-252 ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-252\"' '$SF/state/claims/test-app/DEV-252/state.json' >/dev/null"
reset_fixtures
set_claim_worker DEV-253 released disp-253
set_worker_show disp-253 "$(worker_show_json idle 2026-01-01T00:00:00Z | jq '.result.dispatch.progressUpdatedAt="not-a-time"')"
set_idle_marker DEV-253 disp-253 "$OLD_IDLE_EPOCH"
run_cleanup
ok "an old marker with unreadable progress is still stopped" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-253 ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-253\"' '$SF/state/claims/test-app/DEV-253/state.json' >/dev/null"

echo "--- DEV-571: a dispatch replaced before the claim lock is taken is not stopped"
reset_fixtures
set_claim_worker DEV-254 released disp-old
set_worker_show disp-old "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_worker_show disp-new "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-254 disp-old "$OLD_IDLE_EPOCH"
set_idle_marker DEV-254 disp-new "$OLD_IDLE_EPOCH"
state_254="$SF/state/claims/test-app/DEV-254/state.json"
REAL_JQ=$(command -v jq)
mkdir -p "$T/jqhook"
cat > "$T/jqhook/jq" <<EOS
#!/bin/bash
if [ -n "\${JQ_HOOK_STATE:-}" ] && [ ! -e "\$JQ_HOOK_STATE.hookdone" ] \\
   && [ "\$1" = "-r" ] && [ "\$2" = ".dispatchId // empty" ] && [ "\$3" = "\$JQ_HOOK_STATE" ]; then
  out=\$("$REAL_JQ" "\$@") || exit \$?
  : > "\$JQ_HOOK_STATE.hookdone"
  "$REAL_JQ" --arg d "\$JQ_HOOK_TO" '.dispatchId=\$d' "\$JQ_HOOK_STATE" > "\$JQ_HOOK_STATE.tmp" && mv "\$JQ_HOOK_STATE.tmp" "\$JQ_HOOK_STATE"
  printf '%s\n' "\$out"
  exit 0
fi
exec "$REAL_JQ" "\$@"
EOS
chmod +x "$T/jqhook/jq"
: > "$STUB_LOG"
out=$(JQ_HOOK_STATE="$state_254" JQ_HOOK_TO=disp-new PATH="$T/jqhook:$PATH" "$CLEANUP" 2>&1); rc=$?
ok "a dispatch replaced before the lock is not stopped and the skip is logged once" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.dispatchId==\"disp-new\" and (has(\"stoppedDispatchId\")|not)' '$state_254' >/dev/null && printf '%s\n' '$out' | grep -q '^skipped idle stop for DEV-254: dispatch changed from disp-old to disp-new$' && [ \"\$(grep -c 'skipped idle stop' '$SF/logs/factory.jsonl')\" = 1 ]"

echo "--- DEV-571: refreshed working activity aborts an idle-only stop"
for flip in 1 2 3; do
  reset_fixtures
  key="DEV-24$flip"
  disp="disp-race-$flip"
  set_claim_worker "$key" released "$disp"
  set_worker_show "$disp" "$(worker_show_json idle 2026-01-01T00:00:00Z)"
  set_idle_marker "$key" "$disp" "$OLD_IDLE_EPOCH"
  set_worker_flip "$disp" "$flip" "$(worker_show_json working 2026-01-01T00:00:00Z)"
  run_cleanup
  ok "idle-only stop aborts when worker-show turns working at check $flip" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && ! printf '%s\n' '$out' | grep -q 'stopped worker' && jq -e 'has(\"stoppedDispatchId\")|not' '$SF/state/claims/test-app/$key/state.json' >/dev/null && [ ! -e '$SF/state/claims/test-app/$key/idle-worker-$disp.json' ]"
done
reset_fixtures
set_claim_worker DEV-248 dev disp-48 '.staleDispatchIds=["disp-stale-race"]'
set_worker_show disp-stale-race "$(worker_show_json idle 2026-01-01T00:00:00Z)"
set_idle_marker DEV-248 disp-stale-race "$OLD_IDLE_EPOCH"
set_worker_flip disp-stale-race 1 "$(worker_show_json working 2026-01-01T00:00:00Z)"
run_cleanup
ok "stranded idle stop aborts when refreshed worker-show turns working" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.staleDispatchIds==[\"disp-stale-race\"]' '$SF/state/claims/test-app/DEV-248/state.json' >/dev/null && [ ! -e '$SF/state/claims/test-app/DEV-248/idle-worker-disp-stale-race.json' ] && ! grep -q 'WARNING' '$SF/logs/factory.jsonl'"

echo "--- DEV-571: an unreadable refreshed status keeps an idle-only stop fail-closed"
for okcalls in 2 3; do
  reset_fixtures
  key="DEV-26$okcalls"
  disp="disp-unreadable-$okcalls"
  set_claim_worker "$key" released "$disp"
  set_worker_show "$disp" "$(worker_show_json idle 2026-01-01T00:00:00Z)"
  set_idle_marker "$key" "$disp" "$OLD_IDLE_EPOCH"
  set_worker_flip_fail "$disp" "$okcalls"
  run_cleanup
  ok "idle-only cleanup attempts no stop when worker-show becomes unreadable after $okcalls reads" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e 'has(\"stoppedDispatchId\")|not' '$SF/state/claims/test-app/$key/state.json' >/dev/null && ! printf '%s\n' '$out' | grep -q 'stopped worker'"
done

echo "--- DEV-585: cleanup.sh removes orphan factory/batch refs when the repository merge queue lock is free"
reset_fixtures
MAIN_SHA=$(git -C "$CO" rev-parse origin/main)
git -C "$T/origin.git" update-ref refs/heads/factory/batch/test-app-1 "$MAIN_SHA"
git -C "$T/origin.git" update-ref refs/heads/factory/batch-build/test-app-1 "$MAIN_SHA"
git -C "$CO" branch factory/batch/test-app-local "$MAIN_SHA"
run_cleanup
ok "cleanup deletes orphan batch and build branches on origin and locally and logs each deletion" "[ $rc = 0 ] && ! git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-1 && ! git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch-build/test-app-1 && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/batch/test-app-local && printf '%s\n' '$out' | grep -q '^deleted orphan branch factory/batch/test-app-1\$' && printf '%s\n' '$out' | grep -q '^deleted orphan branch factory/batch-build/test-app-1\$' && grep -q 'deleted orphan branch factory/batch/test-app-local' '$SF/logs/factory.jsonl'"
reset_fixtures
git -C "$T/origin.git" update-ref refs/heads/factory/batch/test-app-2 "$MAIN_SHA"
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" acquire merge-queue merge-batch-DEV-585 90 >/dev/null 2>&1
FACTORY_PROJECT="Test App" run_cleanup
ok "cleanup keeps an orphan batch branch while the per repository merge-queue-test-app lock is held by a batch" "[ $rc = 0 ] && [ -d '$SF/state/locks/merge-queue-test-app' ] && jq -e '.owner==\"merge-batch-DEV-585\"' '$SF/state/locks/merge-queue-test-app/owner.json' >/dev/null && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-2 && ! printf '%s\n' '$out' | grep -q 'test-app-2'"
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" release merge-queue merge-batch-DEV-585 >/dev/null 2>&1
FACTORY_PROJECT="Test App" run_cleanup
ok "cleanup deletes the orphan once the merge queue lock is free" "[ $rc = 0 ] && ! git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-2 && printf '%s\n' '$out' | grep -q '^deleted orphan branch factory/batch/test-app-2\$'"
git -C "$T/origin.git" update-ref refs/heads/factory/batch/test-app-3 "$MAIN_SHA"
FACTORY_PROJECT="Test App" run_cleanup --dry
ok "cleanup --dry reports an orphan branch without deleting it" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^WOULD delete orphan branch factory/batch/test-app-3\$' && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-3"
git -C "$T/origin.git" update-ref -d refs/heads/factory/batch/test-app-3
reset_fixtures
git -C "$T/origin.git" update-ref refs/heads/factory/batch/test-app-4 "$MAIN_SHA"
cp "$SF/bin/lock.sh" "$SF/bin/lock.sh.real"
cat > "$SF/bin/lock.sh" <<'EOS'
#!/bin/bash
if [ "$1" = acquire ] && [ "$2" = merge-queue ]; then
  echo "lock-call $*" >> "$HOME/lock-calls"
  echo "simulated unreadable lock state" >&2
  exit 2
fi
exec "$(dirname "$0")/lock.sh.real" "$@"
EOS
chmod +x "$SF/bin/lock.sh"
: > "$HOME/lock-calls"
run_cleanup
ok "an unreadable merge-queue lock state (exit 2) deletes and lists no orphan batch branch" "[ $rc = 0 ] && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-4 && ! printf '%s\n' '$out' | grep -q 'test-app-4' && ! grep -q 'test-app-4' '$SF/logs/factory.jsonl' && grep -q '^lock-call acquire merge-queue' '$HOME/lock-calls'"
: > "$HOME/lock-calls"
run_cleanup --dry
ok "a dry run takes no merge-queue lock and still lists the orphan branch without deleting it" "[ $rc = 0 ] && [ ! -s '$HOME/lock-calls' ] && printf '%s\n' '$out' | grep -q '^WOULD delete orphan branch factory/batch/test-app-4\$' && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-4 && ! grep -q 'test-app-4' '$SF/logs/factory.jsonl'"
mv "$SF/bin/lock.sh.real" "$SF/bin/lock.sh"
git -C "$T/origin.git" update-ref -d refs/heads/factory/batch/test-app-4
reset_fixtures
rm -rf "$SF/state/locks/merge-queue"
mkdir -p "$SF/state/locks/merge-queue"
printf '{"owner":"legacy-merge-holder","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SF/state/locks/merge-queue/owner.json"
git -C "$T/origin.git" update-ref refs/heads/factory/batch/test-app-5 "$MAIN_SHA"
run_cleanup
ok "cleanup keeps an orphan batch branch while the legacy shared merge-queue lock is held" "[ $rc = 0 ] && [ -d '$SF/state/locks/merge-queue' ] && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-5 && ! printf '%s\n' '$out' | grep -q 'test-app-5'"
rm -rf "$SF/state/locks/merge-queue"
run_cleanup
ok "cleanup deletes the orphan once the legacy merge-queue lock is gone" "[ $rc = 0 ] && ! git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-5 && printf '%s\n' '$out' | grep -q '^deleted orphan branch factory/batch/test-app-5\$'"

echo "--- DEV-907: cleanup spares a live early trial branch and deletes it once voided, dry run agrees"
reset_fixtures
rm -rf "$SF/state/early-batch"
git -C "$T/origin.git" update-ref refs/heads/factory/batch/early-test-app-live "$MAIN_SHA"
LIVE_SHA="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
mkdir -p "$SF/state/early-batch"
jq -nc --arg sha "$LIVE_SHA" '{repo:"acme/test-app",base:"main",baseTip:"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",state:"testing",branch:"factory/batch/early-test-app-live",sha:$sha,startedAt:"2026-01-01T00:00:00Z",considered:[{key:"ENG-1",pr:1,head:"cccccccccccccccccccccccccccccccccccccccc"}],members:[{key:"ENG-1",pr:1,head:"cccccccccccccccccccccccccccccccccccccccc"}]}' > "$SF/state/early-batch/test-app.json"
run_cleanup
ok "cleanup keeps a live early trial branch" "[ $rc = 0 ] && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/early-test-app-live && ! printf '%s\n' '$out' | grep -q 'early-test-app-live'"
run_cleanup --dry
ok "cleanup --dry agrees a live early trial branch is spared" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -q 'early-test-app-live'"
mkdir -p "$SF/state/early-batch/cancel"
jq -nc --arg sha "$LIVE_SHA" '{repo:"acme/test-app",sha:$sha,branch:"factory/batch/early-test-app-live",at:"2026-01-01T00:00:00Z"}' > "$SF/state/early-batch/cancel/$LIVE_SHA.json"
run_cleanup --dry
ok "cleanup --dry reports a voided early trial branch without deleting it" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^WOULD delete orphan branch factory/batch/early-test-app-live\$' && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/early-test-app-live"
run_cleanup
ok "cleanup deletes a voided early trial branch" "[ $rc = 0 ] && ! git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/early-test-app-live && printf '%s\n' '$out' | grep -q '^deleted orphan branch factory/batch/early-test-app-live\$'"
rm -rf "$SF/state/early-batch"

reset_fixtures
cp "$SF/bin/lock.sh" "$SF/bin/lock.sh.real"
cat > "$SF/bin/lock.sh" <<'EOS'
#!/bin/bash
if [ "$1" = acquire ] && [ "$2" = merge-queue ]; then
  echo "lock-call $*" >> "$HOME/lock-calls"
fi
exec "$(dirname "$0")/lock.sh.real" "$@"
EOS
chmod +x "$SF/bin/lock.sh"
: > "$HOME/lock-calls"
run_cleanup
ok "cleanup takes no merge-queue lock when no orphan batch branch exists and still finishes its other work" "[ $rc = 0 ] && [ ! -s '$HOME/lock-calls' ] && ! printf '%s\n' '$out' | grep -q 'leftover batch branches' && printf '%s\n' '$out' | grep -q '^cleanup: removed ' && [ ! -d '$SF/state/locks/merge-queue-test-app' ]"
mv "$SF/bin/lock.sh.real" "$SF/bin/lock.sh"

echo "--- F8/F9: orphan cleanup holds the merge-queue lock, releases it, and reports a failed branch listing"
reset_fixtures
git -C "$T/origin.git" update-ref refs/heads/factory/batch/test-app-8 "$MAIN_SHA"
git -C "$CO" branch factory/batch/test-app-8-local "$MAIN_SHA"
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" acquire merge-queue batch-holder-8 90 >/dev/null 2>&1
FACTORY_PROJECT="Test App" run_cleanup
ok "F8 a lock taken by a batch before cleanup prevents both local and remote deletion" "[ $rc = 0 ] && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-8 && git -C '$CO' show-ref --verify --quiet refs/heads/factory/batch/test-app-8-local && jq -e '.owner==\"batch-holder-8\"' '$SF/state/locks/merge-queue-test-app/owner.json' >/dev/null"
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" release merge-queue batch-holder-8 >/dev/null 2>&1
FACTORY_PROJECT="Test App" run_cleanup
ok "F8 after the batch releases the lock cleanup deletes the orphans and leaves the lock free" "[ $rc = 0 ] && ! git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-8 && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/batch/test-app-8-local && [ ! -d '$SF/state/locks/merge-queue-test-app' ] && ! FACTORY_PROJECT='Test App' '$SF/bin/lock.sh' show merge-queue >/dev/null 2>&1"
REAL_GIT=$(command -v git)
mkdir -p "$T/gitstub"
cat > "$T/gitstub/git" <<EOS
#!/bin/bash
if printf '%s\n' "\$*" | grep -q 'ls-remote --heads origin refs/heads/factory/batch'; then
  if [ "\${STUB_GIT_FAIL_LS_REMOTE:-0}" = 1 ]; then
    echo "simulated ls-remote failure" >&2
    exit 128
  fi
  if [ -n "\${STUB_GIT_FAIL_LS_REMOTE_ON:-}" ] && [ -n "\${STUB_GIT_LS_REMOTE_COUNT:-}" ]; then
    n=\$(cat "\$STUB_GIT_LS_REMOTE_COUNT" 2>/dev/null || echo 0)
    n=\$((n + 1))
    printf '%s\n' "\$n" > "\$STUB_GIT_LS_REMOTE_COUNT"
    if [ "\$n" = "\$STUB_GIT_FAIL_LS_REMOTE_ON" ]; then
      echo "simulated ls-remote failure" >&2
      exit 128
    fi
  fi
fi
if [ "\${STUB_GIT_FAIL_FOR_EACH_REF:-0}" = 1 ] && printf '%s\n' "\$*" | grep -q 'for-each-ref --format=%(refname:short) refs/heads/factory/batch'; then
  echo "simulated for-each-ref failure" >&2
  exit 128
fi
exec "$REAL_GIT" "\$@"
EOS
chmod +x "$T/gitstub/git"
reset_fixtures
git -C "$T/origin.git" update-ref refs/heads/factory/batch/test-app-9 "$MAIN_SHA"
git -C "$CO" branch factory/batch/test-app-9-local "$MAIN_SHA"
: > "$SF/logs/factory.jsonl"
out=$(PATH="$T/gitstub:$PATH" STUB_GIT_FAIL_LS_REMOTE=1 FACTORY_PROJECT="Test App" "$CLEANUP" 2>&1); rc=$?
ok "F9 a failed ls-remote deletes nothing, prints and logs that the leftover batch branches could not be listed, and cleanup goes on" "[ $rc = 0 ] && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-9 && git -C '$CO' show-ref --verify --quiet refs/heads/factory/batch/test-app-9-local && printf '%s\n' '$out' | grep -q 'leftover batch branches could not be listed' && grep -q 'leftover batch branches could not be listed' '$SF/logs/factory.jsonl' && printf '%s\n' '$out' | grep -q '^cleanup: removed '"
out=$(PATH="$T/gitstub:$PATH" STUB_GIT_FAIL_FOR_EACH_REF=1 FACTORY_PROJECT="Test App" "$CLEANUP" 2>&1); rc=$?
ok "F9 a failed for-each-ref deletes nothing, prints and logs the listing failure, and cleanup goes on" "[ $rc = 0 ] && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-9 && git -C '$CO' show-ref --verify --quiet refs/heads/factory/batch/test-app-9-local && printf '%s\n' '$out' | grep -q 'leftover batch branches could not be listed' && grep -q 'leftover batch branches could not be listed' '$SF/logs/factory.jsonl' && printf '%s\n' '$out' | grep -q '^cleanup: removed ' && [ ! -d '$SF/state/locks/merge-queue-test-app' ]"
reset_fixtures
cp "$SF/bin/lock.sh" "$SF/bin/lock.sh.real"
cat > "$SF/bin/lock.sh" <<'EOS'
#!/bin/bash
if [ "$1" = acquire ] && [ "$2" = merge-queue ]; then echo "lock-call $*" >> "$HOME/lock-calls"; fi
if [ "$1" = release ] && [ "$2" = merge-queue ]; then echo "lock-call $*" >> "$HOME/lock-calls"; fi
exec "$(dirname "$0")/lock.sh.real" "$@"
EOS
chmod +x "$SF/bin/lock.sh"
: > "$HOME/lock-calls"
git -C "$T/origin.git" update-ref refs/heads/factory/batch/test-app-10 "$MAIN_SHA"
git -C "$CO" branch factory/batch/test-app-10-local "$MAIN_SHA"
LS_REMOTE_COUNT="$T/ls-remote-count"
: > "$LS_REMOTE_COUNT"
: > "$SF/logs/factory.jsonl"
out=$(PATH="$T/gitstub:$PATH" STUB_GIT_LS_REMOTE_COUNT="$LS_REMOTE_COUNT" STUB_GIT_FAIL_LS_REMOTE_ON=2 FACTORY_PROJECT="Test App" "$CLEANUP" 2>&1); rc=$?
mv "$SF/bin/lock.sh.real" "$SF/bin/lock.sh"
ok "F9 a failed ls-remote under the merge-queue lock after a successful gate listing deletes nothing, releases the lock and reports the failure as before" "[ $rc = 0 ] && [ \"\$(cat '$LS_REMOTE_COUNT')\" = 2 ] && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/batch/test-app-10 && git -C '$CO' show-ref --verify --quiet refs/heads/factory/batch/test-app-10-local && grep -q '^lock-call acquire merge-queue cleanup-orphan-' '$HOME/lock-calls' && grep -q '^lock-call release merge-queue cleanup-orphan-' '$HOME/lock-calls' && [ ! -d '$SF/state/locks/merge-queue-test-app' ] && ! FACTORY_PROJECT='Test App' '$SF/bin/lock.sh' show merge-queue >/dev/null 2>&1 && printf '%s\n' '$out' | grep -q 'leftover batch branches could not be listed: git ls-remote failed' && grep -q 'leftover batch branches could not be listed: git ls-remote failed' '$SF/logs/factory.jsonl' && ! printf '%s\n' '$out' | grep -q 'deleted orphan branch' && ! grep -q 'deleted orphan branch' '$SF/logs/factory.jsonl' && printf '%s\n' '$out' | grep -q '^cleanup: removed '"
git -C "$T/origin.git" update-ref -d refs/heads/factory/batch/test-app-10
git -C "$CO" branch -D factory/batch/test-app-10-local >/dev/null 2>&1

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
