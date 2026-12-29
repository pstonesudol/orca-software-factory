#!/bin/bash
# shellcheck disable=SC2034
# tests/merge-batch-merge-suite.sh [REPO_DIR]
# Merge call outcomes: refusals of the first, second and last member, unreadable trees after the merges, dropped candidates starting once on the single path, and one refused merge retry.
# Stubbed suite for bin/merge-batch.sh; uses the shared stubs and fixture in tests/merge-batch-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/merge-batch-lib.sh"

echo "--- F3/F10: merge refusals of the first, second and last of three pull requests"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/refuse-merge-5"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 3
ok "F10 refusal of the first of three exits 9 with none merged and no NEEDS HUMAN" "[ $rc = 9 ] && [ ! -s '$STUB_LOG.finish' ] && ! grep -q 'NEEDS HUMAN' '$T/out' && grep -q 'batch merge stopped at PR 5' '$T/out'"
ok "F10 refusal of the first starts the single path once for all three" "[ \$(wc -l < '$STUB_LOG.single') = 3 ] && grep -q '^single ENG-1 5 ' '$STUB_LOG.single' && grep -q '^single ENG-2 6 ' '$STUB_LOG.single' && grep -q '^single ENG-3 7 ' '$STUB_LOG.single'"
ok "F10 refusal of the first cleans refs and releases locks" "refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/refuse-merge-6"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 2
ok "F10 refusal of the second of three exits 2 and reports NEEDS HUMAN in output and log" "[ $rc = 2 ] && grep -q 'NEEDS HUMAN: ENG-1 PR 5 merged in a partial batch' '$T/out' && grep -q 'NEEDS HUMAN' '$SF/logs/factory.jsonl' && grep -q 'only part of the tested group was merged' '$T/out' && grep -q 'combination on main was not tested' '$T/out'"
ok "F10 refusal of the second finishes only the merged ticket and comments once for it" "[ \$(wc -l < '$STUB_LOG.finish') = 1 ] && grep -q '^finish ENG-1 5$' '$STUB_LOG.finish' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 1 ] && grep -q 'orca linear comment add ENG-1 ' '$STUB_LOG' && ! grep -q 'orca linear comment add ENG-2 ' '$STUB_LOG'"
ok "F10 refusal of the second starts the single path only for the two unmerged pull requests" "[ \$(wc -l < '$STUB_LOG.single') = 2 ] && grep -q '^single ENG-2 6 ' '$STUB_LOG.single' && grep -q '^single ENG-3 7 ' '$STUB_LOG.single' && ! grep -q '^single ENG-1 ' '$STUB_LOG.single'"
ok "F10 refusal of the second cleans refs and releases locks" "refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/refuse-merge-7"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F10 refusal of the last of three exits 2 and reports NEEDS HUMAN per merged ticket" "[ $rc = 2 ] && grep -q 'NEEDS HUMAN: ENG-1 PR 5' '$T/out' && grep -q 'NEEDS HUMAN: ENG-2 PR 6' '$T/out' && ! grep -q 'NEEDS HUMAN: ENG-3' '$T/out'"
ok "F10 refusal of the last finishes the two merged tickets and comments once each" "[ \$(wc -l < '$STUB_LOG.finish') = 2 ] && grep -q '^finish ENG-1 5$' '$STUB_LOG.finish' && grep -q '^finish ENG-2 6$' '$STUB_LOG.finish' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 2 ] && grep -q 'orca linear comment add ENG-1 ' '$STUB_LOG' && grep -q 'orca linear comment add ENG-2 ' '$STUB_LOG'"
ok "F10 refusal of the last starts the single path only for the last pull request" "[ \$(wc -l < '$STUB_LOG.single') = 1 ] && grep -q '^single ENG-3 7 ' '$STUB_LOG.single' && ! grep -q '^single ENG-1 ' '$STUB_LOG.single' && ! grep -q '^single ENG-2 ' '$STUB_LOG.single'"
ok "F10 refusal of the last cleans refs and releases locks" "refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/refuse-merge-6"; : > "$STUB_CTRL/merged-despite-refuse-6"
rc=$(run_mb)
ok "F3 a refused merge call whose pull request is merged after all is counted as merged and the batch continues" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges') = 3 ] && [ \$(wc -l < '$STUB_LOG.finish') = 3 ] && ! grep -q 'NEEDS HUMAN' '$T/out' && [ ! -e '$STUB_LOG.single' ] && refs_cleaned && locks_free"
ok "F3 the batch log line still counts all three merged pull requests" "grep -q 'batch merged 3 pull requests on main' '$SF/logs/factory.jsonl' && ! grep -q 'batch merged 2 pull requests' '$SF/logs/factory.jsonl'"

echo "--- F4: unreadable tree after the merges reports NEEDS HUMAN, finishes all tickets and exits 2"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/fail-main-tip-after-merge"
rc=$(run_mb)
ok "F4 unreadable base tip after merges exits 2 with NEEDS HUMAN and finishes all three" "[ $rc = 2 ] && [ \$(wc -l < '$STUB_LOG.finish') = 3 ] && grep -q 'NEEDS HUMAN' '$T/out' && grep -q 'comparison of main with the tested batch branch could not be made' '$T/out' && grep -q 'could not be made' '$SF/logs/factory.jsonl' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 3 ] && refs_cleaned && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/fail-main-tree-after-merge"
rc=$(run_mb)
ok "F4 unreadable main tree after merges exits 2 with NEEDS HUMAN and finishes all three" "[ $rc = 2 ] && [ \$(wc -l < '$STUB_LOG.finish') = 3 ] && grep -q 'NEEDS HUMAN' '$T/out' && grep -q 'comparison of main with the tested batch branch could not be made' '$T/out' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 3 ] && refs_cleaned && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/fail-batch-tree-after-merge"
rc=$(run_mb)
ok "F4 unreadable tested batch tree after merges also reports NEEDS HUMAN, finishes all three and exits 2" "[ $rc = 2 ] && [ \$(wc -l < '$STUB_LOG.finish') = 3 ] && grep -q 'NEEDS HUMAN' '$T/out' && grep -q 'could not be made' '$T/out' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 3 ] && refs_cleaned && locks_free"

echo "--- F7: dropped candidates start once on the single path after the queue lock is released; busy candidates are left alone"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
printf '%s' "$H2" > "$STUB_CTRL/conflict-head"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F7 a conflicting dropped candidate starts once on the single path after the queue lock is released" "[ $rc = 0 ] && grep -q '^single ENG-2 6 .* lock=free$' '$STUB_LOG.single' && [ \$(wc -l < '$STUB_LOG.single') = 1 ] && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
printf '[{"name":"build","conclusion":"FAILURE","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"},{"name":"test","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"}]' > "$STUB_CTRL/pr-6.checks"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F7 a verification-failed dropped candidate starts once on the single path after locks are released" "[ $rc = 0 ] && grep -q '^single ENG-2 6 .* lock=free$' '$STUB_LOG.single' && [ \$(wc -l < '$STUB_LOG.single') = 1 ] && [ \$(wc -l < '$STUB_LOG.merges') = 2 ] && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
jq '.merge.batch.maxSize=2' "$P" > "$T/p" && mv "$T/p" "$P"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F7 an over maxSize dropped candidate starts once on the single path after locks are released" "[ $rc = 0 ] && grep -q '^single ENG-3 7 .* lock=free$' '$STUB_LOG.single' && [ \$(wc -l < '$STUB_LOG.single') = 1 ] && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
"$SF/bin/lock.sh" acquire pr-6 other-owner 90 >/dev/null 2>&1
rc=$(run_mb)
"$SF/bin/lock.sh" release pr-6 other-owner >/dev/null 2>&1
ok "F7 a busy candidate is left alone and never started on the single path" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges') = 2 ] && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges' && [ ! -e '$STUB_LOG.single' ] && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
printf '[{"name":"build","conclusion":"FAILURE","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"},{"name":"test","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"}]' > "$STUB_CTRL/pr-6.checks"
rc=$(run_mb)
ok "F7 exit 8 starts no dropped candidate itself so the caller never launches one twice" "[ $rc = 8 ] && [ ! -e '$STUB_LOG.single' ] && [ ! -e '$STUB_LOG.refs' ] && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
printf '%s' "$H2" > "$STUB_CTRL/conflict-head"; : > "$STUB_CTRL/refuse-merge-7"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 2
ok "F7 a dropped candidate and an unmerged kept candidate each start once with no duplicate" "[ $rc = 2 ] && [ \$(wc -l < '$STUB_LOG.single') = 2 ] && grep -q '^single ENG-2 6 ' '$STUB_LOG.single' && grep -q '^single ENG-3 7 ' '$STUB_LOG.single' && ! grep -q '^single ENG-1 ' '$STUB_LOG.single' && [ \$(wc -l < '$STUB_LOG.finish') = 1 ] && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 1 ] && refs_cleaned && locks_free"

echo "--- F14: one retry of a refused merge"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/refuse-once-6"
rc=$(run_mb)
ok "F14 one refusal on the second member then success completes the group with exit 0" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 4 ] && [ \$(grep -c '^pr merge 6 ' '$STUB_LOG.merges') = 2 ] && [ \$(grep -c -- '--match-head-commit $H2' '$STUB_LOG.merges') = 2 ] && [ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 3 ] && ! grep -q 'NEEDS HUMAN' '$T/out' && [ ! -e '$STUB_LOG.single' ] && refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/refuse-once-5"
rc=$(run_mb)
ok "F14 one refusal on the first member then success completes the group with exit 0" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 3 ] && [ \$(grep -c '^pr merge 5 ' '$STUB_LOG.merges') = 2 ] && [ \$(grep -c -- '--match-head-commit $H1' '$STUB_LOG.merges') = 2 ] && [ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 2 ] && ! grep -q 'NEEDS HUMAN' '$T/out' && [ ! -e '$STUB_LOG.single' ] && refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/refuse-merge-6"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 2
ok "F14 two refusals stop after the second call and never try a third" "[ $rc = 2 ] && [ \$(grep -c '^pr merge 6 ' '$STUB_LOG.merges') = 2 ] && ! grep -q '^pr merge 7 ' '$STUB_LOG.merges' && grep -q 'NEEDS HUMAN: ENG-1 PR 5 merged in a partial batch' '$T/out' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 1 ] && [ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 2 ] && refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/refuse-merge-5"; : > "$STUB_CTRL/move-main-on-refuse-5"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 3
ok "F14 a refusal after the base tip moved is not retried" "[ $rc = 9 ] && [ \$(grep -c '^pr merge 5 ' '$STUB_LOG.merges') = 1 ] && [ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 3 ] && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges' && refs_cleaned && locks_free"


finish_suite
