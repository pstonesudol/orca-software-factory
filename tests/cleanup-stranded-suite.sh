#!/bin/bash
# shellcheck disable=SC2034,SC2154
# tests/cleanup-stranded-suite.sh [REPO_DIR]
# Stranded workers and draft pull requests.
# Stubbed suite for bin/cleanup.sh; uses the shared stubs and fixture in tests/cleanup-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/cleanup-lib.sh"

jq '.enabled=true' "$SF/intake-policy.json" > "$SF/intake-policy.json.tmp" && mv "$SF/intake-policy.json.tmp" "$SF/intake-policy.json"
export GH_TRY_FAST=1
echo "--- DEV-659 round 2: cleanup checks stranded dispatches before releasing a finished claim"
reset_fixtures
make_ws dev-801-canceled DEV-801 || exit 2
set_claim_worker DEV-801 dev disp-801 '.staleDispatchIds=["disp-stale-801"]'
set_ticket DEV-801 Canceled
set_worker_show disp-801 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
set_worker_show disp-stale-801 "$(worker_show_json working "$(date -u +%FT%TZ)")"
claim_before DEV-801
run_cleanup_659
ok "a still-working staleDispatchIds worker keeps a Canceled ticket's claim and workspace silently before any Linear read" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-801 && [ -d '$WORKSPACES/dev-801-canceled' ] && ! grep -q '^orca linear issue DEV-801' '$STUB_LOG' && ! grep -qE '^orca orchestration worker-(stop|release) --dispatch disp-stale-801 ' '$STUB_LOG'"

reset_fixtures
make_ws dev-802-canceled DEV-802 || exit 2
set_claim_worker DEV-802 dev disp-802 '.staleDispatchId="disp-legacy-802"'
set_ticket DEV-802 Canceled
set_worker_show disp-802 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-legacy-802.fail"
claim_before DEV-802
run_cleanup_659
ok "an unreadable older staleDispatchId worker keeps a Canceled ticket's claim and workspace silently before any Linear read" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-802 && [ -d '$WORKSPACES/dev-802-canceled' ] && ! grep -q '^orca linear issue DEV-802' '$STUB_LOG' && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && ! grep -q 'kept claim' '$SF/logs/factory.jsonl'"

reset_fixtures
make_ws dev-803-canceled DEV-803 || exit 2
set_claim_worker DEV-803 dev disp-803 '.staleDispatchIds=["disp-stale-803"]'
set_ticket DEV-803 Canceled
set_worker_show disp-803 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
set_worker_show disp-stale-803 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
run_cleanup_659
ok "once the stranded worker has settled the Canceled ticket's claim is released and its workspace removed" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-803 (ticket Canceled)$' && printf '%s\n' '$out' | grep -q '^removed dev-803-canceled (canceled-clean)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-803/state.json' >/dev/null && [ ! -e '$WORKSPACES/dev-803-canceled' ]"

echo "--- DEV-659 round 2: pending wakes for a finished ticket's live idle worker idle path"
reset_fixtures
set_claim_worker DEV-810 dev disp-810
set_ticket DEV-810 Canceled
set_worker_show disp-810 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-810 disp-810 "$OLD_IDLE_EPOCH"
run_cleanup_659 --pending
ok "pending exits 0 for a finished ticket's live idle worker past the threshold with one Linear read and no write" "[ $rc = 0 ] && [ -z '$out' ] && [ \"\$(grep -c '^orca linear issue DEV-810 --json$' '$STUB_LOG')\" = 1 ] && ! grep -qE '^orca (worktree rm|linear (label|comment|status set)|orchestration worker-(stop|release))' '$STUB_LOG'"
: > "$STUB_LOG"
"$SF/precheck-health.sh" >"$T/pre810.out" 2>"$T/pre810.err"; rc=$?
ok "precheck-health wakes for a finished ticket's live idle worker past the threshold" "[ $rc = 0 ] && [ ! -s '$T/pre810.err' ]"

reset_fixtures
set_claim_worker DEV-811 dev disp-811
set_ticket DEV-811 Canceled
set_worker_show disp-811 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
run_cleanup_659 --pending
ok "pending exits 0 for a finished ticket's live idle worker needing its first idle observation, and writes no marker" "[ $rc = 0 ] && [ -z '$out' ] && [ ! -e '$SF/state/claims/test-app/DEV-811/idle-worker-disp-811.json' ] && ! grep -qE '^orca (worktree rm|linear (label|comment|status set)|orchestration worker-(stop|release))' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-812 dev disp-812
set_ticket DEV-812 Canceled
set_worker_show disp-812 "$(worker_show_json working "$(date -u +%FT%TZ)")"
set_idle_marker DEV-812 disp-812 "$OLD_IDLE_EPOCH"
run_cleanup_659 --pending
ok "pending exits 1 for a working worker on a finished ticket with no Linear read and no write" "[ $rc = 1 ] && [ -z '$out' ] && ! grep -q '^orca linear issue' '$STUB_LOG' && ! grep -qE '^orca (worktree rm|linear (label|comment|status set)|orchestration worker-(stop|release))' '$STUB_LOG'"
: > "$STUB_LOG"
"$SF/precheck-health.sh" >"$T/pre812.out" 2>"$T/pre812.err"; rc=$?
ok "precheck-health stays quiet for a working worker on a finished ticket" "[ $rc = 1 ] && [ ! -s '$T/pre812.err' ]"

reset_fixtures
set_claim_worker DEV-813 dev disp-813
set_ticket DEV-813 Canceled
set_worker_show disp-813 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-813 disp-813 "$YOUNG_IDLE_EPOCH"
run_cleanup_659 --pending
ok "pending exits 1 for a live idle worker inside the threshold" "[ $rc = 1 ] && [ -z '$out' ] && [ \"\$(grep -c '^orca linear issue DEV-813 --json$' '$STUB_LOG')\" = 1 ]"

reset_fixtures
set_claim_worker DEV-814 dev disp-814 '.dispatchStage="dev"'
set_ticket DEV-814 Canceled
set_worker_show disp-814 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
claim_before DEV-814
run_cleanup_659
ok "a real sweep records the first idle observation for a live idle worker on a Canceled ticket and keeps the claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim DEV-814: worker disp-814 is live$' && jq -e '.dispatchId==\"disp-814\" and (.firstIdleAt|type)==\"number\"' '$SF/state/claims/test-app/DEV-814/idle-worker-disp-814.json' >/dev/null && claim_same DEV-814 && jq -e '.stage==\"dev\" and (has(\"stoppedDispatchId\")|not)' '$SF/state/claims/test-app/DEV-814/state.json' >/dev/null && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"
set_idle_marker DEV-814 disp-814 "$OLD_IDLE_EPOCH"
run_cleanup_659
ok "with the idle marker aged past the threshold the next sweep stops the worker and keeps the claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^stopped worker disp-814 for DEV-814 ' && jq -e '.stage==\"dev\" and .stoppedDispatchId==\"disp-814\"' '$SF/state/claims/test-app/DEV-814/state.json' >/dev/null && grep -q '^orca orchestration worker-stop --dispatch disp-814 ' '$STUB_LOG'"
run_cleanup_659
ok "the sweep after the stop releases the Canceled ticket's claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-814 (ticket Canceled)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-814/state.json' >/dev/null && ! grep -q '^orca orchestration worker-stop' '$STUB_LOG'"

echo "--- DEV-659: a working finished ticket's old idle marker is cleared before the next idle period"
reset_fixtures
set_claim_worker DEV-815 dev disp-815
set_ticket DEV-815 Canceled
set_worker_show disp-815 "$(worker_show_json working "$(date -u +%FT%TZ)")"
set_idle_marker DEV-815 disp-815 "$OLD_IDLE_EPOCH"
marker815="$SF/state/claims/test-app/DEV-815/idle-worker-disp-815.json"
claim_before DEV-815
run_cleanup_659
ok "a real sweep sees a working worker on a Canceled ticket, clears its old idle marker silently and makes no Linear read" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-815 && [ ! -e '$marker815' ] && ! grep -q '^orca linear issue DEV-815' '$STUB_LOG' && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"
set_worker_show disp-815 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
run_cleanup_659
ok "the next sweep sees the worker idle and records a new first observation instead of stopping it" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim DEV-815: worker disp-815 is live$' && jq -e --argjson old '$OLD_IDLE_EPOCH' '.dispatchId==\"disp-815\" and (.firstIdleAt|type)==\"number\" and .firstIdleAt > \$old' '$marker815' >/dev/null && jq -e '.stage==\"dev\" and (has(\"stoppedDispatchId\")|not)' '$SF/state/claims/test-app/DEV-815/state.json' >/dev/null && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-816 dev disp-816
set_ticket DEV-816 Canceled
set_worker_show disp-816 "$(worker_show_json working "$(date -u +%FT%TZ)")"
set_idle_marker DEV-816 disp-816 "$OLD_IDLE_EPOCH"
marker816="$SF/state/claims/test-app/DEV-816/idle-worker-disp-816.json"
claim_before DEV-816
run_cleanup_659 --dry
ok "a dry sweep leaves a working finished ticket's old idle marker unchanged" "[ $rc = 0 ] && claim_same DEV-816 && [ -f '$marker816' ] && jq -e --argjson old '$OLD_IDLE_EPOCH' '.dispatchId==\"disp-816\" and .firstIdleAt == \$old' '$marker816' >/dev/null && ! grep -q '^orca linear issue DEV-816' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-817 dev disp-817
set_ticket DEV-817 Canceled
set_worker_show disp-817 "$(worker_show_json working "$(date -u +%FT%TZ)")"
set_idle_marker DEV-817 disp-817 "$OLD_IDLE_EPOCH"
marker817="$SF/state/claims/test-app/DEV-817/idle-worker-disp-817.json"
run_cleanup_659 --pending
ok "a pending sweep leaves a working finished ticket's old idle marker unchanged" "[ $rc = 1 ] && [ -z '$out' ] && [ -f '$marker817' ] && jq -e --argjson old '$OLD_IDLE_EPOCH' '.dispatchId==\"disp-817\" and .firstIdleAt == \$old' '$marker817' >/dev/null && ! grep -q '^orca linear issue DEV-817' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-818 dev disp-818
set_ticket DEV-818 Canceled
set_worker_show disp-818 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
set_idle_marker DEV-818 disp-818 "$OLD_IDLE_EPOCH"
marker818="$SF/state/claims/test-app/DEV-818/idle-worker-disp-818.json"
run_cleanup_659
ok "releasing a finished ticket's claim removes the current dispatch's leftover idle marker" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-818 (ticket Canceled)$' && [ ! -e '$marker818' ] && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-818\"' '$SF/state/claims/test-app/DEV-818/state.json' >/dev/null"

echo "--- DEV-659 round 2: dry run remembers planned claim releases for workspace decisions"
reset_fixtures
make_ws dev-820-canceled DEV-820 || exit 2
set_claim DEV-820 dev
set_ticket DEV-820 Canceled
# shellcheck disable=SC2034 # S0 is referenced by the ok/eval assertion below
S0=$(snap)
run_cleanup_659 --dry
DRY820_OUT=$out; DRY820_RC=$rc
# shellcheck disable=SC2034 # S1 is referenced by the ok/eval assertion below
S1=$(snap)
ok "dry run prints the planned claim release and the same canceled-clean removal" "[ $DRY820_RC = 0 ] && printf '%s\n' '$DRY820_OUT' | grep -q '^would release claim DEV-820 (ticket Canceled)$' && printf '%s\n' '$DRY820_OUT' | grep -q '^removed dev-820-canceled (canceled-clean)$'"
ok "dry run with a planned release writes no file, keeps the claim at dev and leaves the workspace" "snap_diff \"home\" \"\$S0\" \"\$S1\" && jq -e '.stage==\"dev\"' '$SF/state/claims/test-app/DEV-820/state.json' >/dev/null && [ -d '$WORKSPACES/dev-820-canceled' ]"
DRY820_DEC=$(printf '%s\n' "$DRY820_OUT" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
run_cleanup_659
REAL820_DEC=$(printf '%s\n' "$out" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
ok "dry run and a real run make the same workspace decision for the planned release" "[ '$DRY820_DEC' = '$REAL820_DEC' ] && printf '%s\n' '$REAL820_DEC' | grep -q '^removed dev-820-canceled (canceled-clean)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-820/state.json' >/dev/null && [ ! -e '$WORKSPACES/dev-820-canceled' ]"

reset_fixtures
make_ws dev-821-held DEV-821 1 || exit 2
set_claim DEV-821 dev
set_ticket DEV-821 Done
set_pr_merged DEV-821 821
set_pr_number DEV-821 821
run_cleanup_659 --dry
DRY821_OUT=$out
ok "dry run of a planned release whose workspace stays held prints the released-stage hold" "printf '%s\n' '$DRY821_OUT' | grep -q '^would release claim DEV-821 (ticket Done)$' && printf '%s\n' '$DRY821_OUT' | grep -q '^hold dev-821-held: branch factory/DEV-821 has 1 unmerged commit(s)$' && jq -e '.stage==\"dev\"' '$SF/state/claims/test-app/DEV-821/state.json' >/dev/null && [ -d '$WORKSPACES/dev-821-held' ]"
DRY821_DEC=$(printf '%s\n' "$DRY821_OUT" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
run_cleanup_659
REAL821_DEC=$(printf '%s\n' "$out" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
ok "dry run and a real run make the same held decision after the planned release" "[ '$DRY821_DEC' = '$REAL821_DEC' ] && printf '%s\n' '$REAL821_DEC' | grep -q '^hold dev-821-held: branch factory/DEV-821 has 1 unmerged commit(s)$' && [ -d '$WORKSPACES/dev-821-held' ]"

echo "--- DEV-659 round 2: stranded idle workers wake --pending and precheck-health"
reset_fixtures
set_claim_worker DEV-830 dev disp-830 '.staleDispatchIds=["disp-stale-830"]'
set_ticket DEV-830 Canceled
set_worker_show disp-830 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
set_worker_show disp-stale-830 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
run_cleanup_659 --pending
ok "pending exits 0 for a stranded idle worker with no first observation yet and writes no marker" "[ $rc = 0 ] && [ -z '$out' ] && [ ! -e '$SF/state/claims/test-app/DEV-830/idle-worker-disp-stale-830.json' ] && ! grep -qE '^orca (worktree rm|linear (label|comment|status set)|orchestration worker-(stop|release))' '$STUB_LOG'"
: > "$STUB_LOG"
"$SF/precheck-health.sh" >"$T/pre830.out" 2>"$T/pre830.err"; rc=$?
ok "precheck-health wakes for a finished ticket's stranded idle worker with no first observation yet" "[ $rc = 0 ] && [ ! -s '$T/pre830.err' ] && ! grep -q '^orca orchestration worker-stop' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-831 dev disp-831 '.staleDispatchIds=["disp-stale-831"]'
set_ticket DEV-831 Canceled
set_worker_show disp-831 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
set_worker_show disp-stale-831 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-831 disp-stale-831 "$YOUNG_IDLE_EPOCH"
run_cleanup_659 --pending
ok "pending exits 1 for a stranded idle worker inside the threshold with a current marker" "[ $rc = 1 ] && [ -z '$out' ] && [ \"\$(grep -c '^orca linear issue DEV-831 --json$' '$STUB_LOG')\" = 1 ]"
: > "$STUB_LOG"
"$SF/precheck-health.sh" >"$T/pre831.out" 2>"$T/pre831.err"; rc=$?
ok "precheck-health stays quiet for a finished ticket's young stranded idle worker with a current marker" "[ $rc = 1 ] && [ ! -s '$T/pre831.err' ]"

reset_fixtures
set_claim_worker DEV-832 dev disp-832 '.staleDispatchIds=["disp-stale-832"]'
set_ticket DEV-832 Canceled
set_worker_show disp-832 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
set_worker_show disp-stale-832 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-832 disp-stale-832 "$OLD_IDLE_EPOCH"
run_cleanup_659 --pending
ok "pending exits 0 for a stranded idle worker past the threshold with a due stop and no write" "[ $rc = 0 ] && [ -z '$out' ] && ! grep -qE '^orca (worktree rm|linear (label|comment|status set)|orchestration worker-(stop|release))' '$STUB_LOG'"
: > "$STUB_LOG"
"$SF/precheck-health.sh" >"$T/pre832.out" 2>"$T/pre832.err"; rc=$?
ok "precheck-health wakes for a finished ticket's stranded idle worker whose stop is due" "[ $rc = 0 ] && [ ! -s '$T/pre832.err' ]"

reset_fixtures
set_claim_worker DEV-833 dev disp-833 '.staleDispatchIds=["disp-stale-833"]'
set_ticket DEV-833 Canceled
set_worker_show disp-833 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
set_worker_show disp-stale-833 "$(worker_show_json working "$(date -u +%FT%TZ)")"
set_idle_marker DEV-833 disp-stale-833 "$OLD_IDLE_EPOCH"
run_cleanup_659 --pending
ok "pending exits 1 for a working stranded worker on a finished ticket with no write" "[ $rc = 1 ] && [ -z '$out' ] && ! grep -qE '^orca (worktree rm|linear (label|comment|status set)|orchestration worker-(stop|release))' '$STUB_LOG'"
: > "$STUB_LOG"
"$SF/precheck-health.sh" >"$T/pre833.out" 2>"$T/pre833.err"; rc=$?
ok "precheck-health stays quiet for a working stranded worker on a finished ticket" "[ $rc = 1 ] && [ ! -s '$T/pre833.err' ]"

reset_fixtures
set_claim_worker DEV-834 dev disp-834 '.staleDispatchIds=["disp-stale-834"]'
set_ticket DEV-834 Canceled
set_worker_show disp-834 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
RECENT_AT=$(utc_ago 1 H)
set_worker_show disp-stale-834 "$(worker_show_json idle "$(date -u +%FT%TZ)" | jq --arg p "$RECENT_AT" '.result.dispatch.progressUpdatedAt=$p')"
set_idle_marker DEV-834 disp-stale-834 "$OLD_IDLE_EPOCH"
run_cleanup_659 --pending
ok "pending exits 0 for a stranded idle worker whose recorded observation must reset to newer progress" "[ $rc = 0 ] && [ -z '$out' ]"

reset_fixtures
set_claim_worker DEV-836 dev disp-836 '.staleDispatchIds=["disp-wait-836","disp-due-836"]'
set_ticket DEV-836 Canceled
set_worker_show disp-836 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
set_worker_show disp-wait-836 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-836 disp-wait-836 "$YOUNG_IDLE_EPOCH"
set_worker_show disp-due-836 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-836 disp-due-836 "$OLD_IDLE_EPOCH"
run_cleanup_659 --pending
ok "pending sees a due stranded idle worker after a younger waiting one" "[ $rc = 0 ] && [ -z '$out' ]"

reset_fixtures
set_claim_worker DEV-837 dev disp-837 '.staleDispatchIds=["disp-work-837","disp-due-837"]'
set_ticket DEV-837 Canceled
set_worker_show disp-837 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
set_worker_show disp-work-837 "$(worker_show_json working "$(date -u +%FT%TZ)")"
set_worker_show disp-due-837 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-837 disp-due-837 "$OLD_IDLE_EPOCH"
run_cleanup_659 --pending
ok "pending sees a due stranded idle worker after a working stranded one" "[ $rc = 0 ] && [ -z '$out' ]"

reset_fixtures
set_claim_worker DEV-835 dev disp-835 '.staleDispatchIds=["disp-stale-835"]'
set_ticket DEV-835 Canceled
set_worker_show disp-835 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
set_worker_show disp-stale-835 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
run_cleanup_659
ok "stranded idle sweep 1 observes and records the first idle marker while keeping the claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim DEV-835: worker disp-stale-835 is live$' && jq -e '.dispatchId==\"disp-stale-835\" and (.firstIdleAt|type)==\"number\"' '$SF/state/claims/test-app/DEV-835/idle-worker-disp-stale-835.json' >/dev/null && jq -e '.stage==\"dev\" and .staleDispatchIds==[\"disp-stale-835\"]' '$SF/state/claims/test-app/DEV-835/state.json' >/dev/null && ! grep -q '^orca orchestration worker-stop' '$STUB_LOG'"
set_idle_marker DEV-835 disp-stale-835 "$OLD_IDLE_EPOCH"
run_cleanup_659
ok "stranded idle sweep 2 stops the due worker and drops its stale id while keeping the claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^stopped stranded worker disp-stale-835 for DEV-835$' && jq -e '.stage==\"dev\" and (has(\"staleDispatchIds\")|not)' '$SF/state/claims/test-app/DEV-835/state.json' >/dev/null && grep -q '^orca orchestration worker-stop --dispatch disp-stale-835 ' '$STUB_LOG'"
run_cleanup_659
ok "stranded idle sweep 3 releases the finished ticket claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-835 (ticket Canceled)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-835/state.json' >/dev/null"

echo "--- DEV-659 round 2: gone workers do not keep a finished claim and unreadable ones block only release"
reset_fixtures
set_claim_worker DEV-840 dev disp-840
set_ticket DEV-840 Canceled
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-840.gone"
run_cleanup_659 --pending
ok "pending exits 0 for a finished ticket whose current worker is gone" "[ $rc = 0 ] && [ -z '$out' ] && ! grep -qE '^orca orchestration worker-(stop|release)' '$STUB_LOG'"
run_cleanup_659
ok "gone current worker: the real sweep releases the finished claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-840 (ticket Canceled)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-840/state.json' >/dev/null && ! grep -qE '^orca orchestration worker-(stop|release)' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-841 dev disp-841
set_ticket DEV-841 Canceled
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-841.gone"
: > "$STUB_LOG"
FACTORY_PROJECT="Test App" "$SF/bin/claimctl.sh" release DEV-841 released > "$T/rel841.out" 2>&1; rc=$?
ok "claimctl release works when the current worker is gone" "[ $rc = 0 ] && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-841/state.json' >/dev/null && ! grep -qE '^orca orchestration worker-(stop|release)' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-842 dev disp-842 '.staleDispatchIds=["disp-stale-842"]'
set_ticket DEV-842 Canceled
set_worker_show disp-842 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-stale-842.gone"
run_cleanup_659 --pending
ok "pending exits 0 for a finished ticket whose stranded worker is gone" "[ $rc = 0 ] && [ -z '$out' ] && ! grep -qE '^orca orchestration worker-(stop|release)' '$STUB_LOG'"
run_cleanup_659
ok "gone stranded worker: the real sweep drops its id and releases the finished claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-842 (ticket Canceled)$' && jq -e '.stage==\"released\" and (has(\"staleDispatchIds\")|not)' '$SF/state/claims/test-app/DEV-842/state.json' >/dev/null"

reset_fixtures
set_claim_fresh DEV-843 ci-wait
set_ticket DEV-843 Done
set_pr_merged DEV-843 843
jq '.staleDispatchIds=["disp-stale-843"]' "$SF/state/claims/test-app/DEV-843/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-843/state.json"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-stale-843.gone"
run_cleanup_659
ok "gone stranded id is dropped even when Done plus merged is kept for bin/recover.sh" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim DEV-843: change request #843 is merged, leaving it to bin/recover.sh$' && jq -e '.stage==\"ci-wait\" and (has(\"staleDispatchIds\")|not)' '$SF/state/claims/test-app/DEV-843/state.json' >/dev/null"

reset_fixtures
set_claim_worker DEV-844 dev disp-844 '.staleDispatchIds=["disp-stale-844"]'
set_ticket DEV-844 Canceled
set_worker_show disp-844 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-844 disp-844 "$YOUNG_IDLE_EPOCH"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-stale-844.fail"
run_cleanup_659 --pending
ok "pending exits 1 for an unreadable stranded worker with a young idle current worker" "[ $rc = 1 ] && [ -z '$out' ]"
set_idle_marker DEV-844 disp-844 "$OLD_IDLE_EPOCH"
run_cleanup_659 --pending
ok "pending exits 0 for an unreadable stranded worker when the current idle worker needs its due stop" "[ $rc = 0 ] && [ -z '$out' ]"
run_cleanup_659
ok "unreadable stranded keeps the release blocked naming the worker and slot while the current idle worker is stopped" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim DEV-844: worker disp-stale-844 status could not be read; slot stays taken until it can be read$' && printf '%s\n' '$out' | grep -q '^stopped worker disp-844 for DEV-844 ' && jq -e '.stage==\"dev\" and .stoppedDispatchId==\"disp-844\" and .staleDispatchIds==[\"disp-stale-844\"]' '$SF/state/claims/test-app/DEV-844/state.json' >/dev/null && [ \$(grep -c 'kept claim: worker disp-stale-844 status could not be read; slot stays taken until it can be read' '$SF/logs/factory.jsonl') = 1 ]"

reset_fixtures
set_claim_worker DEV-846 dev disp-846
set_ticket DEV-846 Canceled
set_worker_show disp-846 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
jq '.staleDispatchIds=["disp-stale-846"]' "$SF/state/claims/test-app/DEV-846/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-846/state.json"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-stale-846.fail"
run_cleanup_659 --pending
ok "pending exits 1 for an unreadable stranded worker alone and wakes nothing" "[ $rc = 1 ] && [ -z '$out' ]"
claim_before DEV-846
run_cleanup_659
ok "unreadable stranded worker alone keeps the claim silently and unchanged with no logged line" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-846 && ! grep -q 'kept claim' '$SF/logs/factory.jsonl' && ! grep -q '^orca linear issue DEV-846' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-845 dev disp-845
set_ticket DEV-845 Canceled
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-845.error"
claim_before DEV-845
run_cleanup_659 --pending
ok "pending exits 1 for a worker-show error other than dispatch_not_found" "[ $rc = 1 ] && [ -z '$out' ]"
run_cleanup_659
ok "any other worker-show error code still keeps the claim silently with no logged line" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-845 && ! grep -q 'kept claim' '$SF/logs/factory.jsonl' && ! grep -q '^orca linear issue DEV-845' '$STUB_LOG'"

echo "--- DEV-659 round 3: idle_dispatch_due resets WORKER_GONE before every early return"
reset_fixtures
set_claim DEV-860 dev
jq '.staleDispatchIds=["disp-stale-860"]' "$SF/state/claims/test-app/DEV-860/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-860/state.json"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-stale-860.gone"
set_ticket DEV-860 Canceled
set_claim DEV-861 dev
set_pr_number DEV-861 861
jq '.staleDispatchIds=["disp-stale-861"]' "$SF/state/claims/test-app/DEV-861/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-861/state.json"
set_worker_show disp-stale-861 "$(worker_show_json working "$(date -u +%FT%TZ)")"
set_ticket DEV-861 "In Progress"
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" acquire pr-861 suite-owner 90 || exit 2
run_cleanup
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" release pr-861 suite-owner
ok "a confirmed gone stranded worker on one ticket leaves no WORKER_GONE leftover for the next ticket's held pr lock" "[ $rc = 0 ] && jq -e 'has(\"staleDispatchIds\")|not' '$SF/state/claims/test-app/DEV-860/state.json' >/dev/null && jq -e '.staleDispatchIds==[\"disp-stale-861\"]' '$SF/state/claims/test-app/DEV-861/state.json' >/dev/null && ! grep -qE '^orca orchestration worker-(stop|release) --dispatch disp-stale-861 ' '$STUB_LOG'"

reset_fixtures
set_claim DEV-862 dev
jq '.onHold=true | .staleDispatchIds=["disp-862-a-live","disp-862-b-gone"]' "$SF/state/claims/test-app/DEV-862/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-862/state.json"
set_worker_show disp-862-a-live "$(worker_show_json working "$(date -u +%FT%TZ)")"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-862-b-gone.gone"
run_cleanup
ok "an onHold claim with one live and one gone stranded id drops only the gone one" "[ $rc = 0 ] && jq -e '.staleDispatchIds==[\"disp-862-a-live\"]' '$SF/state/claims/test-app/DEV-862/state.json' >/dev/null && ! grep -qE '^orca orchestration worker-(stop|release) --dispatch disp-862-a-live ' '$STUB_LOG'"

echo "--- DEV-659 round 2: finished-claim worker combination table"
for cur in none settled working idle gone unreadable; do
  for stale in none settled working idle gone unreadable; do
    key=DEV-850
    reset_fixtures
    if [ "$cur" = none ]; then set_claim "$key" dev; else set_claim_worker "$key" dev disp-cur; fi
    if [ "$stale" != none ]; then
      jq '.staleDispatchIds=["disp-stale"]' "$SF/state/claims/test-app/$key/state.json" > "$T/dev659.tmp" \
        && mv "$T/dev659.tmp" "$SF/state/claims/test-app/$key/state.json"
    fi
    set_ticket "$key" Canceled
    for role in cur stale; do
      if [ "$role" = cur ]; then state=$cur; else state=$stale; fi
      disp="disp-$role"
      case "$state" in
        none) ;;
        settled) set_worker_show "$disp" "$(worker_show_json settled "$(date -u +%FT%TZ)")";;
        working) set_worker_show "$disp" "$(worker_show_json working "$(date -u +%FT%TZ)")";;
        idle) set_worker_show "$disp" "$(worker_show_json idle "$(date -u +%FT%TZ)")"; set_idle_marker "$key" "$disp" "$OLD_IDLE_EPOCH";;
        gone)
          mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/$disp.gone";;
        unreadable)
          mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/$disp.fail";;
      esac
    done
    blocker=0
    case "$cur" in working|idle|unreadable) blocker=1;; esac
    case "$stale" in working|idle|unreadable) blocker=1;; esac
    pend=1
    [ "$blocker" = 0 ] && pend=0
    [ "$cur" = idle ] && pend=0
    [ "$stale" = idle ] && pend=0
    run_cleanup_659 --pending
    ok "table $cur/$stale: --pending exits $pend" "[ $rc = $pend ] && [ -z '$out' ]"
    run_cleanup_659
    if [ "$blocker" = 0 ]; then
      ok "table $cur/$stale: the real sweep releases the finished claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim $key (ticket Canceled)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/$key/state.json' >/dev/null"
    elif [ "$cur" = idle ] || [ "$stale" = idle ]; then
      if [ "$cur" = unreadable ] || [ "$stale" = unreadable ]; then
        if [ "$cur" = unreadable ]; then unreadable_id="disp-cur"; else unreadable_id="disp-stale"; fi
        ok "table $cur/$stale: the real sweep keeps the claim naming $unreadable_id and the slot" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim $key: worker $unreadable_id status could not be read; slot stays taken until it can be read$' && jq -e '.stage==\"dev\"' '$SF/state/claims/test-app/$key/state.json' >/dev/null"
      else
        ok "table $cur/$stale: the real sweep keeps the claim while a worker is live" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim $key: worker .* is live$' && jq -e '.stage==\"dev\"' '$SF/state/claims/test-app/$key/state.json' >/dev/null"
      fi
      if [ "$cur" = idle ] || [ "$stale" = idle ]; then
        stopped=1
        if [ "$cur" = idle ] && ! printf '%s\n' "$out" | grep -q "^stopped worker disp-cur for $key "; then stopped=0; fi
        if [ "$stale" = idle ] && ! printf '%s\n' "$out" | grep -Fqx "stopped stranded worker disp-stale for $key"; then stopped=0; fi
        ok "table $cur/$stale: the due idle worker is stopped" "[ $stopped = 1 ]"
      fi
    else
      ok "table $cur/$stale: the real sweep keeps the claim silently with no Linear read" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && jq -e '.stage==\"dev\"' '$SF/state/claims/test-app/$key/state.json' >/dev/null && ! grep -q '^orca linear issue' '$STUB_LOG'"
    fi
    if [ "$stale" = gone ]; then
      ok "table $cur/$stale: the confirmed gone stranded id is dropped" "jq -e 'has(\"staleDispatchIds\")|not' '$SF/state/claims/test-app/$key/state.json' >/dev/null"
    fi
  done
done

ok "no cleanup sweep in the new section writes a Linear label, comment or status" "! grep -qE '^orca linear (label|comment|status set)' '$DEV659_LOG'"

echo "--- DEV-818: an idle root-cause worker at stage fix is not stopped as left over"
reset_fixtures
make_ws dev-820-rootcause DEV-820 || exit 2
set_claim_worker DEV-820 fix disp-820 '.dispatchStage="root-cause" | .prNumber=820'
set_ticket DEV-820 "In Progress"
set_worker_show disp-820 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-820 disp-820 "$OLD_IDLE_EPOCH"
run_cleanup_659
ok "cleanup treats dispatchStage root-cause with stage fix as at its stage and stops nothing" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -q 'stopped worker disp-820' && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.stage==\"fix\" and .dispatchStage==\"root-cause\" and .dispatchId==\"disp-820\" and (has(\"stoppedDispatchId\")|not)' '$SF/state/claims/test-app/DEV-820/state.json' >/dev/null"

echo "--- DEV-858: a finished ticket with a draft PR is released without bin/finish.sh"
jq '.repositories["Test App"].draftDuringQa=true' "$SF/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SF/intake-policy.json"
for pair in "DEV-870:Done" "DEV-871:Canceled"; do
  key=${pair%%:*}; st=${pair##*:}
  reset_fixtures
  set_claim "$key" qa
  set_pr_number "$key" 870
  jq '.draftOpen=true' "$SF/state/claims/test-app/$key/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/$key/state.json"
  set_ticket "$key" "$st"
  set_pr_list "$key" '[{"number":870,"state":"open"}]'
  set_pr_view 870 open
  printf 'true' > "$STUB_CTRL/view/870.draft"
  run_cleanup_659
  ok "$st ticket with a draft PR in QA: claim released as draft in QA and no finish.sh run" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim $key (ticket $st, draft pull request in QA)\$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/$key/state.json' >/dev/null && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG' && ! jq -s -e 'any(.[]; .stage==\"finish\")' '$SF/logs/factory.jsonl' >/dev/null"
  ok "$st ticket with a draft PR in QA: the cleanup log records the draft-in-QA release" "grep -q 'released claim: ticket $st with a draft pull request in QA' '$SF/logs/factory.jsonl'"
done
reset_fixtures
set_claim DEV-872 qa
set_pr_number DEV-872 872
set_ticket DEV-872 Done
set_pr_list DEV-872 '[{"number":872,"state":"open"}]'
set_pr_view 872 open
: > "$STUB_CTRL/view/872.fail"
run_cleanup_659
ok "unreadable draft status: cleanup keeps the claim instead of releasing or finishing it" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q 'kept claim DEV-872: cannot read whether pull request #872 is a draft' && jq -e '.stage==\"qa\"' '$SF/state/claims/test-app/DEV-872/state.json' >/dev/null && ! jq -s -e 'any(.[]; .stage==\"finish\")' '$SF/logs/factory.jsonl' >/dev/null"
jq 'del(.repositories["Test App"].draftDuringQa)' "$SF/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SF/intake-policy.json"
reset_fixtures
set_claim DEV-873 qa
set_pr_number DEV-873 873
set_ticket DEV-873 Done
set_pr_list DEV-873 '[{"number":873,"state":"open"}]'
set_pr_view 873 open
: > "$STUB_CTRL/view/873.fail"
run_cleanup_659
ok "draftDuringQa off: an unreadable draft status does not keep a finished QA claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-873 (ticket Done)\$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-873/state.json' >/dev/null && ! grep -q 'gh pr view 873' '$STUB_LOG'"


echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
