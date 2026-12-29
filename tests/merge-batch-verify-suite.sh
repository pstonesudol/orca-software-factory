#!/bin/bash
# shellcheck disable=SC2034
# tests/merge-batch-verify-suite.sh [REPO_DIR]
# Candidate verification gates: merge state clean or behind, unknown member state after a merge call, unreadable Linear labels, merge queue order, and a signal after the last merge.
# Stubbed suite for bin/merge-batch.sh; uses the shared stubs and fixture in tests/merge-batch-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/merge-batch-lib.sh"

echo "--- F5: merge state gate accepts only clean and behind"
f5_drop_case() {
  local state=$1 rc
  reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
  cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
  printf '%s' "$state" > "$STUB_CTRL/pr-6.mergeable"
  rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
  ok "F5 $state candidate is dropped with the state in the output and log" "[ $rc = 0 ] && grep -q 'merge state is not clean: $state' '$T/out' && grep -q 'merge state is not clean: $state' '$SF/logs/factory.jsonl'"
  ok "F5 $state candidate is not merged while the other two merge" "[ \$(wc -l < '$STUB_LOG.merges') = 2 ] && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges' && grep -q '^pr merge 5 ' '$STUB_LOG.merges' && grep -q '^pr merge 7 ' '$STUB_LOG.merges'"
  ok "F5 $state candidate is launched once on the single path after locks are released" "grep -q '^single ENG-2 6 .* lock=free$' '$STUB_LOG.single' && [ \$(wc -l < '$STUB_LOG.single') = 1 ] && locks_free"
}
f5_drop_case unstable
f5_drop_case blocked
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
printf 'behind' > "$STUB_CTRL/pr-6.mergeable"
rc=$(run_mb)
ok "F5 a behind candidate is accepted and all three merge" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges') = 3 ] && [ ! -e '$STUB_LOG.single' ] && ! grep -q 'merge state is not clean' '$T/out'"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
printf 'unknown' > "$STUB_CTRL/pr-6.mergeable"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F5 an unknown merge state is retried six times then dropped" "[ $rc = 0 ] && [ \$(grep -c 'pr view 6 .*--json mergeStateStatus,mergeable' '$STUB_LOG') = 6 ] && grep -q 'merge state is not clean: unknown' '$T/out'"
recheck_setup
cat > "$STUB_CTRL/hook-after-checks" <<'EOF'
#!/bin/bash
printf 'unstable' > "$STUB_CTRL/pr-6.mergeable"
EOF
rc=$(run_mb); recheck_assert "a merge state that becomes unstable during the wait" "merge state is not clean: unstable"

echo "--- F12: an unreadable merge state after a merge call is named unknown, never open or not merged"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/fail-view-after-merge-5"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 2
ok "F12 successful merge call then failing reads exits 2 and names PR 5 unknown" "[ $rc = 2 ] && grep -q 'NEEDS HUMAN: batch: ENG-1 PR 5 state unknown' '$T/out' && grep -q 'state unknown' '$SF/logs/factory.jsonl' && grep -q 'base branch main may hold an untested part of the tested group' '$T/out'"
ok "F12 unknown PR 5 gets one Linear comment and is never called open or not merged" "[ \$(grep -c 'orca linear comment add ENG-1 ' '$STUB_LOG') = 1 ] && ! grep -Eq 'ENG-1 PR 5 (merged|open)|merge did not complete|merge call exit' '$T/out'"
ok "F12 unknown PR 5 is not started on the single path while the untried open PRs are" "[ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 2 ] && grep -q '^single ENG-2 6 ' '$STUB_LOG.single' && grep -q '^single ENG-3 7 ' '$STUB_LOG.single' && ! grep -q '^single ENG-1 ' '$STUB_LOG.single' && refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/refuse-merge-5"; : > "$STUB_CTRL/fail-view-after-refuse-5"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F12 failed merge call then failing reads exits 2, names PR 5 unknown and posts one comment" "[ $rc = 2 ] && grep -q 'NEEDS HUMAN: batch: ENG-1 PR 5 state unknown' '$T/out' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 1 ] && grep -q 'orca linear comment add ENG-1 ' '$STUB_LOG' && ! grep -q 'ENG-1 PR 5 open' '$T/out' && ! grep -q 'merge call exit' '$T/out'"
ok "F12 failed merge call with unreadable state is not started on the single path and exits 2 never 9" "[ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 1 ] && grep -q '^single ENG-2 6 ' '$STUB_LOG.single' && ! grep -q '^single ENG-1 ' '$STUB_LOG.single' && refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/fail-view-after-merge-6"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F12 unknown second member with the first merged gives the partial report and an unknown report" "[ $rc = 2 ] && grep -q 'NEEDS HUMAN: batch: ENG-2 PR 6 state unknown' '$T/out' && grep -q 'NEEDS HUMAN: ENG-1 PR 5 merged in a partial batch' '$T/out' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 2 ] && grep -q 'orca linear comment add ENG-1 ' '$STUB_LOG' && grep -q 'orca linear comment add ENG-2 ' '$STUB_LOG' && [ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 1 ] && grep -q '^finish ENG-1 5$' '$STUB_LOG.finish'"
ok "F12 unknown second member is not started and only the untried open PR 7 starts on the single path" "[ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 1 ] && grep -q '^single ENG-3 7 ' '$STUB_LOG.single' && ! grep -q '^single ENG-1 ' '$STUB_LOG.single' && ! grep -q '^single ENG-2 ' '$STUB_LOG.single' && refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/refuse-merge-6"; : > "$STUB_CTRL/fail-view-after-refuse-6"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F12 failed merge call with failing reads after an earlier merge gives both reports and exit 2" "[ $rc = 2 ] && grep -q 'NEEDS HUMAN: ENG-1 PR 5 merged in a partial batch' '$T/out' && grep -q 'NEEDS HUMAN: batch: ENG-2 PR 6 state unknown' '$T/out' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 2 ] && [ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 1 ] && [ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 1 ] && grep -q '^single ENG-3 7 ' '$STUB_LOG.single' && refs_cleaned && locks_free"

echo "--- F11: unreadable Linear labels in the batch are API errors, never no blocking label"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/linear-ENG-2.fail"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F11 a failed label read drops the candidate with an API error, never treats it as no blocking label" "[ $rc = 0 ] && grep -q 'could not read the labels of ENG-2 from Linear' '$T/out' && [ \$(wc -l < '$STUB_LOG.merges') = 2 ] && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges'"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
printf '%s' '{"result":{"issue":{"identifier":"ENG-2"}}}' > "$STUB_CTRL/linear-ENG-2.raw"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F11 a malformed label answer drops the candidate with a parse API error" "[ $rc = 0 ] && grep -q 'could not parse the labels of ENG-2 from Linear' '$T/out' && [ \$(wc -l < '$STUB_LOG.merges') = 2 ] && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges'"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/linear-ENG-2.empty"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F11 an empty label answer drops the candidate with an API error" "[ $rc = 0 ] && grep -q 'the answer was empty' '$T/out' && [ \$(wc -l < '$STUB_LOG.merges') = 2 ] && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges'"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
printf '[]' > "$STUB_CTRL/linear-ENG-2.labels"
rc=$(run_mb)
ok "F11 readable labels with no blocking label stay in the batch" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges') = 3 ] && [ ! -e '$STUB_LOG.single' ]"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
printf '["needs-human"]' > "$STUB_CTRL/linear-ENG-2.labels"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F11 a blocking label still drops the candidate" "[ $rc = 0 ] && grep -q 'blocking label on ENG-2' '$T/out' && [ \$(wc -l < '$STUB_LOG.merges') = 2 ] && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges'"
recheck_setup
cat > "$STUB_CTRL/hook-after-checks" <<'EOF'
#!/bin/bash
: > "$STUB_CTRL/linear-ENG-2.fail"
EOF
rc=$(run_mb)
ok "F11 a failed label read during re-verification exits 6 and merges nothing" "[ $rc = 6 ] && [ ! -s '$STUB_LOG.merges' ] && grep -q 'could not read the labels of ENG-2 from Linear' '$T/out' && refs_cleaned && locks_free && [ ! -e '$STUB_LOG.single' ]"

echo "--- the merge queue order is respected: an older waiter with used-up pass-overs goes first"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
mkdir -p "$SF/state/merge-queue"
jq -nc --arg now "$(date -u +%FT%TZ)" '{id:"test-app-4",status:"waiting",repo:"acme/test-app",project:"Test App",key:"ENG-4",pr:4,pid:999999,readySince:"2025-12-31T00:00:00Z",testState:"pass",mergeState:"clean",seqAtWait:0,updatedAt:$now}' > "$SF/state/merge-queue/test-app-4.json"
for i in 1 2 3; do
  jq -nc --argjson seq "$i" --arg id "test-app-$((10 + i))" --argjson pr "$((10 + i))" --arg ready "2026-01-01T00:00:0${i}Z" '{seq:$seq,id:$id,pr:$pr,readySince:$ready,repo:"acme/test-app"}' >> "$SF/state/merge-queue/turns"
done
rc=$(run_mb FACTORY_MERGE_QUEUE_WAIT_MINUTES=0)
ok "an older waiter with used-up pass-overs goes first: the batch leaves the free lock alone and times out" "[ $rc = 3 ] && grep -q 'merge queue busy' '$T/out' && [ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ ! -s '$STUB_LOG.merges' ] && [ -e '$SF/state/merge-queue/test-app-4.json' ]"
ok "no turn is recorded by a batch that never took the lock" "[ \$(wc -l < '$SF/state/merge-queue/turns' | tr -d ' ') = 3 ]"

echo "--- F13: a signal after the last merge runs the tree comparison once and keeps the signal exit code"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/merge-signal-after-6"
rc=$(run_mb_signal)
ok "TERM after the last merge with equal trees exits 143 and finishes both tickets" "[ $rc = 143 ] && [ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 2 ] && grep -q '^finish ENG-1 5$' '$STUB_LOG.finish' && grep -q '^finish ENG-2 6$' '$STUB_LOG.finish'"
ok "TERM after the last merge with equal trees logs the matching tree comparison and reports no NEEDS HUMAN" "grep -q 'tree tree-ok matches the tested batch' '$SF/logs/factory.jsonl' && ! grep -q 'NEEDS HUMAN' '$T/out' && ! grep -q 'orca linear comment add' '$STUB_LOG' && refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/merge-signal-after-6"
rc=$(run_mb_signal STUB_MAIN_TREE=tree-different)
ok "TERM after the last merge with different trees exits 143, reports NEEDS HUMAN and comments for both" "[ $rc = 143 ] && [ \$(grep -c 'NEEDS HUMAN: .* differs from the tested batch tree' '$T/out') = 2 ] && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 2 ] && grep -q 'orca linear comment add ENG-1 ' '$STUB_LOG' && grep -q 'orca linear comment add ENG-2 ' '$STUB_LOG' && [ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 2 ] && refs_cleaned && locks_free"

echo "--- approval reads: exit 2 is an API error, a real missing approval still discards the batch"
recheck_setup
printf '0' > "$STUB_CTRL/approval-exit2-6"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "an approval read failure at the first check drops PR 6 with a reason naming the failed read" "[ $rc = 0 ] && grep -q 'could not read the owner approval signal for PR 6' '$T/out' && ! grep -q 'no owner approval signal for PR 6' '$T/out'"
ok "the first-check approval read failure merges the other two and starts only the dropped candidate single" "[ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 2 ] && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges' && grep -q '^pr merge 5 ' '$STUB_LOG.merges' && grep -q '^pr merge 7 ' '$STUB_LOG.merges' && grep -q '^single ENG-2 6 ' '$STUB_LOG.single' && [ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 1 ] && refs_cleaned && locks_free"

recheck_setup
printf '1' > "$STUB_CTRL/approval-exit2-6"
rc=$(run_mb)
ok "an approval read failure during re-verification exits 6 with an api error and merges nothing" "[ $rc = 6 ] && [ ! -s '$STUB_LOG.merges' ] && grep -q 'api error, will retry on next sweep' '$T/out' && grep -q 'could not read the owner approval signal for PR 6' '$T/out'"
ok "the re-verification approval read failure cleans the branches and releases the locks" "refs_cleaned && locks_free && [ ! -e '$STUB_LOG.single' ] && ! grep -q 'approval signal disappeared' '$T/out'"

recheck_setup
printf '2' > "$STUB_CTRL/approval-exit2-6"
rc=$(run_mb)
ok "an approval read failure at the final re-read exits 6 with an api error and merges nothing" "[ $rc = 6 ] && [ ! -s '$STUB_LOG.merges' ] && grep -q 'api error, will retry on next sweep' '$T/out' && grep -q 'could not read the owner approval signal for PR 6' '$T/out'"
ok "the final re-read approval read failure cleans the branches and releases the locks without saying the approval disappeared" "refs_cleaned && locks_free && [ ! -e '$STUB_LOG.single' ] && ! grep -q 'approval signal disappeared' '$T/out'"

recheck_setup
mv "$SF/bin/approval.sh" "$SF/bin/approval.sh.pre"
cat > "$SF/bin/approval.sh" <<'EOS'
#!/bin/bash
if [ "${2:-}" = 6 ]; then
  n=0
  [ -f "$STUB_CTRL/approval-6-real-calls" ] && n=$(cat "$STUB_CTRL/approval-6-real-calls" 2>/dev/null)
  case "$n" in ''|*[!0-9]*) n=0;; esac
  n=$((n + 1))
  printf '%s' "$n" > "$STUB_CTRL/approval-6-real-calls"
  if [ "$n" -ge 3 ]; then printf '[]' > "$STUB_CTRL/pr-6.labels"; fi
fi
exec "$(dirname "$0")/approval.sh.pre" "$@"
EOS
chmod +x "$SF/bin/approval.sh"
rc=$(run_mb)
mv "$SF/bin/approval.sh.pre" "$SF/bin/approval.sh"
recheck_assert "a real missing approval at the final re-read" "approval signal disappeared for PR 6"

finish_suite
