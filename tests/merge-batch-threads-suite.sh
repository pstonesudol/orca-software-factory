#!/bin/bash
# shellcheck disable=SC2034
# tests/merge-batch-threads-suite.sh [REPO_DIR]
# Review thread polling during a gated batch wait: a new open thread removes only the affected members, rebuilds the remaining group on the same queue lock, cancels only this group's macOS run, and keeps the final check intact.
# Stubbed suite for bin/merge-batch.sh; uses the shared stubs and fixture in tests/merge-batch-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/merge-batch-lib.sh"

B2=dddddddddddddddddddddddddddddddddddddddd
gated_batch() {
  jq '.repositories["Test App"].preMergeStatus="tests macOS"' "$P" > "$T/p" && mv "$T/p" "$P"
  printf '%s' "$B2" > "$STUB_CTRL/build-tip-r2"
}
pin_head() { # KEY HEAD
  local f="$SF/state/claims/test-app/$1/state.json"
  jq --arg h "$2" '.reviewPostedHead=$h' "$f" > "$T/pin.tmp" && mv "$T/pin.tmp" "$f"
}
claim_unchanged() { # KEY BEFORE_FILE
  jq -S 'del(.heartbeatAt)' "$2" > "$T/claim.norm.before"
  jq -S 'del(.heartbeatAt)' "$SF/state/claims/test-app/$1/state.json" > "$T/claim.norm.after"
  cmp -s "$T/claim.norm.before" "$T/claim.norm.after"
}
setup_three() {
  reset_all
  add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z
  add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
  add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
  pin_head ENG-1 "$H1"; pin_head ENG-2 "$H2"; pin_head ENG-3 "$H3"
  cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
  gated_batch
}

echo "--- a thread opens on PR 6 during the gated wait: only PRs 5 and 7 are tested and merged as a rebuilt group"
setup_three
cp "$SF/state/claims/test-app/ENG-2/state.json" "$T/claim6.before"
printf '0' > "$STUB_CTRL/threads-open-after-6"
rc=$(run_mb FACTORY_THREAD_POLL_SECONDS=0)
ok "a thread on one member exits 0 with the other two merged" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges') = 2 ] && grep -q '^pr merge 5 ' '$STUB_LOG.merges' && grep -q '^pr merge 7 ' '$STUB_LOG.merges' && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges'"
ok "the blocked member is not finished or started on the single path" "! grep -q 'ENG-2' '$STUB_LOG.finish' && [ ! -e '$STUB_LOG.single' ]"
ok "the blocked member's claim is unchanged" "claim_unchanged ENG-2 '$T/claim6.before'"
ok "the thread stop is printed and logged as NEEDS HUMAN under its ticket" "grep -q 'NEEDS HUMAN: unresolved review threads: 1:' '$T/out' && grep -q 'NEEDS HUMAN: unresolved review threads: 1:' '$SF/logs/factory.jsonl' && grep -q 'left out of the batch group' '$T/out' && grep -q 'left out of the batch group' '$SF/logs/factory.jsonl'"
ok "the second build branch carries a -r2 suffix after the PID" "grep -q '^create factory/batch-build/test-app-[0-9]*-[0-9]*-r2 ' '$STUB_LOG.refs'"
ok "the second build merges only the heads of PRs 5 and 7" "grep -q \"^merge-into factory/batch-build/test-app-[0-9]*-[0-9]*-r2 $H1\\$\" '$STUB_LOG.mi' && grep -q \"^merge-into factory/batch-build/test-app-[0-9]*-[0-9]*-r2 $H3\\$\" '$STUB_LOG.mi' && ! grep -q \"^merge-into factory/batch-build/.*-r2 $H2\\$\" '$STUB_LOG.mi'"
ok "the second test branch is created at the second build tip and all four branches are deleted" "grep -q \"^create factory/batch/test-app-[0-9]*-[0-9]*-r2 $B2\\$\" '$STUB_LOG.refs' && refs_cleaned && [ \$(branch_files_left) = 0 ]"

echo "--- the first group's run is cancelled once and the second group's run is not"
setup_three
printf '0' > "$STUB_CTRL/threads-open-after-6"
printf 'pending' > "$STUB_CTRL/status-$BUILD_TIP"
printf 'https://github.com/acme/test-app/actions/runs/424242' > "$STUB_CTRL/status-url-$BUILD_TIP"
printf 'https://github.com/acme/test-app/actions/runs/777777' > "$STUB_CTRL/status-url-$B2"
rc=$(run_mb FACTORY_THREAD_POLL_SECONDS=0)
ok "the first group's run is cancelled once and the second group's run is never cancelled" "[ $rc = 0 ] && [ \"\$(cat '$STUB_LOG.cancel' 2>/dev/null)\" = '424242' ] && [ \"\$(wc -l < '$STUB_LOG.cancel' | tr -d ' ')\" = 1 ] && ! grep -q '^777777$' '$STUB_LOG.cancel'"
ok "the cancelled run is logged once and the second group merges" "grep -q 'preMergeStatus tests macOS: cancelled run 424242 on' '$T/out' && [ \$(wc -l < '$STUB_LOG.merges') = 2 ]"
ok "all four branches are deleted and all locks are free" "refs_cleaned && [ \$(branch_files_left) = 0 ] && locks_free"

echo "--- PR 6's claim and PR locks are free while the second round is still waiting"
setup_three
printf '0' > "$STUB_CTRL/threads-open-after-6"
printf '%s' '{"total_count":2,"check_runs":[{"name":"build","status":"in_progress","conclusion":null},{"name":"test","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$B2.json"
env GH_TRY_FAST=1 FACTORY_THREAD_POLL_SECONDS=0 "$SF/bin/merge-batch.sh" < "$T/candidates" > "$T/out" 2>&1 &
mbpid=$!
i=0; while [ $i -lt 600 ] && ! grep -q "commits/$B2/check-runs" "$STUB_LOG" 2>/dev/null; do i=$((i+1)); /bin/sleep 0.05; done
ok "the second round reached its check wait before the assertions" "grep -q \"commits/$B2/check-runs\" '$STUB_LOG'"
ok "while the second round waits, PR 6's claim lock, PR lock and queue entry are gone" "[ ! -d '$SF/state/locks/claim-test-app-ENG-2' ] && [ ! -d '$SF/state/locks/pr-test-app-6' ] && [ ! -f '$SF/state/merge-queue/test-app-6.json' ]"
ok "while the second round waits, PR 6's claim keeps its stage and nothing merged yet" "jq -e '.stage==\"merge-queue\"' '$SF/state/claims/test-app/ENG-2/state.json' >/dev/null && [ ! -s '$STUB_LOG.merges' ] && [ ! -e '$STUB_LOG.single' ]"
printf '%s' '{"total_count":2,"check_runs":[{"name":"build","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$B2.json"
wait "$mbpid"; rc=$?
ok "after the second round finishes the two unblocked members merge and PR 6 stays alone" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges') = 2 ] && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges' && [ ! -e '$STUB_LOG.single' ] && locks_free"

echo "--- the lead PR is blocked: the other two still merge as a group"
setup_three
cp "$SF/state/claims/test-app/ENG-1/state.json" "$T/claim5.before"
printf '0' > "$STUB_CTRL/threads-open-after-5"
rc=$(run_mb FACTORY_THREAD_POLL_SECONDS=0)
ok "a blocked lead exits 0 with the other two merged as a rebuilt group" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges') = 2 ] && grep -q '^pr merge 6 ' '$STUB_LOG.merges' && grep -q '^pr merge 7 ' '$STUB_LOG.merges' && ! grep -q '^pr merge 5 ' '$STUB_LOG.merges'"
ok "the blocked lead is not finished or started single and its claim is unchanged" "! grep -q 'ENG-1' '$STUB_LOG.finish' && [ ! -e '$STUB_LOG.single' ] && claim_unchanged ENG-1 '$T/claim5.before'"
ok "the second build merges the heads of PRs 6 and 7 only" "grep -q \"^merge-into factory/batch-build/test-app-[0-9]*-[0-9]*-r2 $H2\\$\" '$STUB_LOG.mi' && grep -q \"^merge-into factory/batch-build/test-app-[0-9]*-[0-9]*-r2 $H3\\$\" '$STUB_LOG.mi' && ! grep -q \"^merge-into factory/batch-build/.*-r2 $H1\\$\" '$STUB_LOG.mi'"
ok "the blocked lead's group branches are deleted and locks are free" "refs_cleaned && [ \$(branch_files_left) = 0 ] && locks_free"

echo "--- two of three blocked in one read: both left out, exit 9, the last one starts on the single path"
setup_three
cp "$SF/state/claims/test-app/ENG-1/state.json" "$T/claim5.before"
cp "$SF/state/claims/test-app/ENG-2/state.json" "$T/claim6.before"
printf '0' > "$STUB_CTRL/threads-open-after-5"
printf '0' > "$STUB_CTRL/threads-open-after-6"
rc=$(run_mb FACTORY_THREAD_POLL_SECONDS=0); wait_for_lines "$STUB_LOG.single" 1
ok "two blocked members leave one member, which exits 9 with nothing merged by the group" "[ $rc = 9 ] && [ ! -s '$STUB_LOG.merges' ]"
ok "only the remaining last member starts on the single path" "[ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 1 ] && grep -q '^single ENG-3 7 ' '$STUB_LOG.single' && ! grep -q 'ENG-1' '$STUB_LOG.single' && ! grep -q 'ENG-2' '$STUB_LOG.single'"
ok "both blocked members are reported as NEEDS HUMAN and their claims are unchanged" "[ \$(grep -c 'NEEDS HUMAN: unresolved review threads: 1:' '$T/out') = 2 ] && claim_unchanged ENG-1 '$T/claim5.before' && claim_unchanged ENG-2 '$T/claim6.before'"
ok "the blocked members are not finished and no lock or temporary branch remains" "! grep -q 'ENG-1' '$STUB_LOG.finish' 2>/dev/null && ! grep -q 'ENG-2' '$STUB_LOG.finish' 2>/dev/null && refs_cleaned && [ \$(branch_files_left) = 0 ] && locks_free"

echo "--- two members with one blocked: exit 9 and only the other starts on the single path"
reset_all
add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
pin_head ENG-1 "$H1"; pin_head ENG-2 "$H2"
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
gated_batch
cp "$SF/state/claims/test-app/ENG-2/state.json" "$T/claim6.before"
printf '0' > "$STUB_CTRL/threads-open-after-6"
rc=$(run_mb FACTORY_THREAD_POLL_SECONDS=0); wait_for_lines "$STUB_LOG.single" 1
ok "one blocked of two exits 9 with nothing merged by the group" "[ $rc = 9 ] && [ ! -s '$STUB_LOG.merges' ]"
ok "only the other member starts on the single path and the blocked member's claim is unchanged" "[ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 1 ] && grep -q '^single ENG-1 5 ' '$STUB_LOG.single' && ! grep -q 'ENG-2' '$STUB_LOG.single' && claim_unchanged ENG-2 '$T/claim6.before'"
ok "branches and locks are clean after the blocked two-member group" "refs_cleaned && [ \$(branch_files_left) = 0 ] && locks_free"

echo "--- an unreadable member does not stop the wait, and the group merges"
setup_three
printf '1' > "$STUB_CTRL/threads-fail-6"
rc=$(run_mb FACTORY_THREAD_POLL_SECONDS=0)
ok "an unreadable member keeps every member and the group merges with exit 0" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges') = 3 ] && [ \$(wc -l < '$STUB_LOG.finish') = 3 ] && [ ! -e '$STUB_LOG.single' ]"
ok "the unreadable list read logs one line and the wait continues" "[ \$(grep -c 'could not read the review threads of PR 6 while waiting, still waiting' '$SF/logs/factory.jsonl') = 1 ] && [ \$(grep -c 'could not read the review threads of PR 6 while waiting, still waiting' '$T/out') = 1 ] && ! grep -q 'NEEDS HUMAN' '$T/out'"

echo "--- a thread opens with the default interval: no read during the wait and the final check still discards the group"
setup_three
printf '0' > "$STUB_CTRL/threads-open-after-6"
cat > "$STUB_CTRL/hook-after-checks" <<'EOH'
#!/bin/bash
echo 1 > "$STUB_CTRL/unresolved-6"
EOH
chmod +x "$STUB_CTRL/hook-after-checks"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 3
ok "with the default interval no list query runs and the final check discards the group with exit 9" "[ $rc = 9 ] && ! grep -q 'pageInfo{hasNextPage endCursor}' '$STUB_LOG' && ! grep -q 'unresolved review threads: 1:' '$T/out' && grep -q 'batch discarded: re-verification failed for PR 6: unresolved review threads: 1' '$T/out'"
ok "the discarded group merges nothing, starts the single path for all three and leaves no branch or lock" "[ ! -s '$STUB_LOG.merges' ] && [ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 3 ] && refs_cleaned && [ \$(branch_files_left) = 0 ] && locks_free"

echo "--- a conflict in the second round leaves one member: exit 9, never 8"
setup_three
printf '0' > "$STUB_CTRL/threads-open-after-6"
printf '%s' "$H3" > "$STUB_CTRL/conflict-head-r2"
rc=$(run_mb FACTORY_THREAD_POLL_SECONDS=0); wait_for_lines "$STUB_LOG.single" 2
ok "a conflict in the second round that leaves one member exits 9, never 8" "[ $rc = 9 ] && [ $rc != 8 ] && [ ! -s '$STUB_LOG.merges' ]"
ok "the conflicted member and the last kept member start on the single path, never the blocked one" "[ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 2 ] && grep -q '^single ENG-1 5 ' '$STUB_LOG.single' && grep -q '^single ENG-3 7 ' '$STUB_LOG.single' && ! grep -q 'ENG-2' '$STUB_LOG.single'"
ok "the second-round conflict is printed and all four branches and locks are cleaned" "grep -q 'batch: PR 7 conflicts, left out' '$T/out' && refs_cleaned && [ \$(branch_files_left) = 0 ] && locks_free"

echo "--- TERM during the second round deletes both of its branches and leaves all locks free"
setup_three
printf '0' > "$STUB_CTRL/threads-open-after-6"
: > "$STUB_CTRL/hook-term-test-create-r2"
rc=$(run_mb_signal FACTORY_THREAD_POLL_SECONDS=0)
ok "TERM during the second round exits 143 and merges nothing" "[ $rc = 143 ] && [ ! -s '$STUB_LOG.merges' ]"
ok "both of the second round's branches are created and deleted" "grep -q '^create factory/batch-build/test-app-[0-9]*-[0-9]*-r2 ' '$STUB_LOG.refs' && grep -q '^create factory/batch/test-app-[0-9]*-[0-9]*-r2 ' '$STUB_LOG.refs' && grep -q '^delete factory/batch-build/test-app-[0-9]*-[0-9]*-r2\$' '$STUB_LOG.refs' && grep -q '^delete factory/batch/test-app-[0-9]*-[0-9]*-r2\$' '$STUB_LOG.refs' && [ \$(branch_files_left) = 0 ]"
ok "TERM during the second round leaves every lock and queue entry free" "locks_free"

finish_suite
