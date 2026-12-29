#!/bin/bash
# shellcheck disable=SC2034
# tests/merge-batch-suite.sh [REPO_DIR]
# Core batch acceptance criteria: one check wait for three ready pull requests, a failing batch falls back to single merges, conflicts are left out, base or head changes discard the batch, unapproved or failing candidates never enter, re-verification catches changes during the wait, and F19 build merge retries keep only the last attempt result.
# Stubbed suite for bin/merge-batch.sh; uses the shared stubs and fixture in tests/merge-batch-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/merge-batch-lib.sh"

echo "--- three ready pull requests: one check wait, three pinned squash merges, three finished tickets"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
rc=$(run_mb); ok "three ready pull requests merge in a batch with exit 0" "[ $rc = 0 ]"
ok "exactly one check wait on the batch commit sha" "[ \$(grep -c 'api repos/acme/test-app/commits/$BUILD_TIP/check-runs' '$STUB_LOG') = 1 ]"
ok "exactly one test branch and one build branch are created" "[ \$(grep -c '^create factory/batch/' '$STUB_LOG.refs') = 1 ] && [ \$(grep -c '^create factory/batch-build/' '$STUB_LOG.refs') = 1 ]"
ok "test branch is created at the finished build tip" "grep -q \"^create factory/batch/test-app-[0-9]*-[0-9]* $BUILD_TIP\\$\" '$STUB_LOG.refs'"
ok "three squash merges are called, each pinned to its verified head" "[ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 3 ] && grep -q -- '--match-head-commit $H1' '$STUB_LOG.merges' && grep -q -- '--match-head-commit $H2' '$STUB_LOG.merges' && grep -q -- '--match-head-commit $H3' '$STUB_LOG.merges'"
ok "merge order follows approval time oldest first" "[ \"\$(awk '{print \$3}' '$STUB_LOG.merges' | tr '\\n' ' ')\" = '5 6 7 ' ]"
ok "all three tickets are finished" "[ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 3 ] && grep -q '^finish ENG-1 5$' '$STUB_LOG.finish' && grep -q '^finish ENG-2 6$' '$STUB_LOG.finish' && grep -q '^finish ENG-3 7$' '$STUB_LOG.finish'"
ok "both temporary branches are deleted" "refs_cleaned"
ok "no claim, pr or merge-queue lock or queue entry remains" "locks_free"
ok "no single-path fallback ran on success" "[ ! -e '$STUB_LOG.single' ]"
ok "one merge queue turn is recorded for the batch lead" "[ \$(wc -l < '$SF/state/merge-queue/turns' | tr -d ' ') = 1 ] && jq -e '.seq==1 and .id==\"test-app-5\" and .pr==5 and .readySince==\"2026-01-01T00:00:00Z\" and .repo==\"acme/test-app\"' '$SF/state/merge-queue/turns' >/dev/null"

echo "--- a failing batch merges nothing, deletes both refs and relaunches the single path for all three"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
printf '{"total_count":2,"check_runs":[{"name":"build","status":"completed","conclusion":"failure","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
rc=$(run_mb); ok "failing batch exits 9" "[ $rc = 9 ]"
ok "no pull request merge call is made" "[ ! -s '$STUB_LOG.merges' ]"
ok "both temporary branches are deleted" "refs_cleaned"
ok "the failing check name is logged" "grep -q 'build=fail' '$T/out'"
wait_for_lines "$STUB_LOG.single" 3; ok "three single-path merge relaunches are started" "[ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 3 ] && grep -q '^single ENG-1 5 ' '$STUB_LOG.single' && grep -q '^single ENG-2 6 ' '$STUB_LOG.single' && grep -q '^single ENG-3 7 ' '$STUB_LOG.single'"
ok "no lock or queue entry remains after the failed batch" "locks_free"

echo "--- a conflicting pull request is left out and the rest of the batch continues"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
printf '%s' "$H2" > "$STUB_CTRL/conflict-head"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1; ok "batch with a conflicting candidate still exits 0" "[ $rc = 0 ]"
ok "the conflicting pull request is not merged while the other two are" "[ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 2 ] && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges' && grep -q '^pr merge 5 ' '$STUB_LOG.merges' && grep -q '^pr merge 7 ' '$STUB_LOG.merges'"
ok "only the two merged tickets are finished" "[ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 2 ] && ! grep -q 'ENG-2' '$STUB_LOG.finish'"
ok "the conflicting pull request is logged as left out" "grep -q 'PR 6 conflicts, left out' '$T/out'"
ok "branches, locks and queue entries are cleaned up" "refs_cleaned && locks_free"
ok "the conflicted candidate claim lock is released for the single path" "! find '$SF/state/locks' -mindepth 1 -maxdepth 1 -name '*ENG-2*' | grep -q ."
ok "the batch log line counts only the two merged pull requests, not the clashing candidate" "grep -q 'batch merged 2 pull requests on main' '$SF/logs/factory.jsonl' && ! grep -q 'batch merged 3 pull requests' '$SF/logs/factory.jsonl'"

echo "--- a base tip change after the checks pass discards the batch"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
cat > "$STUB_CTRL/hook-after-checks" <<EOF
#!/bin/bash
printf '%s' 'e000000000000000000000000000000000000001' > "$STUB_CTRL/main-tip"
EOF
rc=$(run_mb); ok "base tip movement discards the batch with exit 9" "[ $rc = 9 ]"
ok "nothing merges after the base tip moved" "[ ! -s '$STUB_LOG.merges' ]"
ok "both temporary branches are deleted after discard" "refs_cleaned"
ok "the discard reason names the base branch move" "grep -q 'batch discarded.*main moved' '$T/out'"
wait_for_lines "$STUB_LOG.single" 3; ok "the single path starts for all three after discard" "[ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 3 ]"
ok "no lock or queue entry remains after discard" "locks_free"

echo "--- a batched pull request head change after the checks pass discards the batch"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
cat > "$STUB_CTRL/hook-after-checks" <<EOF
#!/bin/bash
printf '%s' 'f000000000000000000000000000000000000006' > "$STUB_CTRL/pr-6.head"
EOF
rc=$(run_mb); ok "head movement discards the batch with exit 9" "[ $rc = 9 ]"
ok "nothing merges after a head moved" "[ ! -s '$STUB_LOG.merges' ]"
ok "branches are deleted after the head move discard" "refs_cleaned"
ok "the discard reason names PR 6's head move" "grep -q 'batch discarded.*PR 6 head moved' '$T/out'"
wait_for_lines "$STUB_LOG.single" 3; ok "the single path starts for all three after a head move" "[ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 3 ]"
ok "no lock or queue entry remains after the head move discard" "locks_free"

echo "--- a candidate without approval, review, passing checks, clean threads, no changes requested or no blocking label never enters"
exclude_case() { # NAME SETUP_FN
  local name=$1 setup=$2 rc
  reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
  cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
  $setup
  rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
  ok "$name: batch still exits 0 with the two valid candidates" "[ $rc = 0 ]"
  ok "$name: the excluded candidate is never merged" "[ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 2 ] && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges' && grep -q '^pr merge 5 ' '$STUB_LOG.merges' && grep -q '^pr merge 7 ' '$STUB_LOG.merges'"
  ok "$name: the excluded candidate is not finished by the batch" "! grep -q 'ENG-2' '$STUB_LOG.finish'"
  ok "$name: the excluded candidate's locks are released and refs cleaned" "refs_cleaned && locks_free"
  ok "$name: the drop reason is logged" "grep -q 'drop ENG-2 PR 6' '$T/out'"
}
no_approval() { printf '[]' > "$STUB_CTRL/pr-6.labels"; }
no_review() { jq '.reviewApproved=false' "$SF/state/claims/test-app/ENG-2/state.json" > "$T/s" && mv "$T/s" "$SF/state/claims/test-app/ENG-2/state.json"; }
red_check() { printf '[{"name":"build","conclusion":"FAILURE","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"},{"name":"test","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"}]' > "$STUB_CTRL/pr-6.checks"; }
open_thread() { echo 1 > "$STUB_CTRL/unresolved-6"; }
changes_requested() { printf '[{"id":1,"user":{"login":"alice","type":"User"},"state":"CHANGES_REQUESTED","submitted_at":"2026-01-01T00:00:00Z","commit_id":"%s"}]' "$H2" > "$STUB_CTRL/reviews-6.json"; }
blocking_label() { printf '["needs-human"]' > "$STUB_CTRL/linear-ENG-2.labels"; }
exclude_case "without the approval signal" no_approval
exclude_case "without reviewApproved" no_review
exclude_case "with a red check" red_check
exclude_case "with an unresolved review thread" open_thread
exclude_case "with a changes-requested review" changes_requested
exclude_case "with a blocking label" blocking_label

echo "--- DEV-658: an approved claim with a live start mark is not put into a batch and its claim does not change"
mark_claim() { # KEY
  local key=$1 f="$SF/state/claims/test-app/$1/state.json" wt
  wt="$HOME/orca/workspaces/test-app/$(printf '%s' "$key" | tr 'A-Z' 'a-z')-mark"
  jq --arg w "$wt" '.startInProgress={stage:"fix",worktree:$w,at:"2026-12-25T17:00:00Z",by:"run-'"$key"'-1"}' "$f" > "$T/mark.tmp" && mv "$T/mark.tmp" "$f"
}
mark_wt() { printf '%s' "$HOME/orca/workspaces/test-app/$(printf '%s' "$1" | tr 'A-Z' 'a-z')-mark"; }
mark_list() { jq -nc --arg w "repo-id::$(mark_wt "$1")" --arg d "$2" '{ok:true,result:{workers:[{workspace:$w,liveness:"live",dispatchId:$d,terminalState:"active"}],scope:{source:"all"},nextCursor:null}}'; }
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
mark_claim ENG-2
cp "$SF/state/claims/test-app/ENG-2/state.json" "$T/mark-live.before"
rc=$(run_mb STUB_WORKER_LIST="$(mark_list ENG-2 disp-mb-live)"); wait_for_lines "$STUB_LOG.single" 1
ok "a live mark: the approved claim is left out and the other two merge" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 2 ] && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges' && grep -q '^pr merge 5 ' '$STUB_LOG.merges' && grep -q '^pr merge 7 ' '$STUB_LOG.merges'"
ok "a live mark: the claim state is unchanged with its mark intact" "cmp -s '$SF/state/claims/test-app/ENG-2/state.json' '$T/mark-live.before' && jq -e '.stage==\"merge-queue\" and .startInProgress.stage==\"fix\"' '$SF/state/claims/test-app/ENG-2/state.json' >/dev/null"
ok "a live mark: the guard refusal is printed and logged and the single path handles the dropped candidate" "grep -q 'start in progress for ENG-2 (live dispatch disp-mb-live for stage fix); not touching the claim' '$T/out' && grep -q 'start in progress (live dispatch disp-mb-live for stage fix); not touching the claim' '$SF/logs/factory.jsonl' && grep -q '^single ENG-2 6 ' '$STUB_LOG.single' && [ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 1 ] && refs_cleaned && locks_free"

echo "--- DEV-658: an approved claim with an unreadable start mark is not put into a batch and its claim does not change"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
mark_claim ENG-2
cp "$SF/state/claims/test-app/ENG-2/state.json" "$T/mark-unreadable.before"
rc=$(run_mb STUB_WORKER_LIST_RAW='not json'); wait_for_lines "$STUB_LOG.single" 1
ok "an unreadable mark: the approved claim is left out and the other two merge" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 2 ] && ! grep -q '^pr merge 6 ' '$STUB_LOG.merges' && grep -q '^pr merge 5 ' '$STUB_LOG.merges' && grep -q '^pr merge 7 ' '$STUB_LOG.merges'"
ok "an unreadable mark: the claim state is unchanged with its mark intact" "cmp -s '$SF/state/claims/test-app/ENG-2/state.json' '$T/mark-unreadable.before' && jq -e '.stage==\"merge-queue\" and .startInProgress.stage==\"fix\"' '$SF/state/claims/test-app/ENG-2/state.json' >/dev/null"
ok "an unreadable mark: the guard refusal is printed and logged and the single path handles the dropped candidate" "grep -q 'start in progress for ENG-2 and Orca could not be read; not touching the claim' '$T/out' && grep -q 'start in progress and Orca could not be read; not touching the claim' '$SF/logs/factory.jsonl' && grep -q '^single ENG-2 6 ' '$STUB_LOG.single' && [ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 1 ] && refs_cleaned && locks_free"

echo "--- DEV-658: a start mark before set-stage merging discards the batch and leaves every claim unchanged"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
WT2="$(mark_wt ENG-2)"
cat > "$STUB_CTRL/hook-after-checks" <<EOF
#!/bin/bash
f="\$HOME/.orca/software-factory/state/claims/test-app/ENG-2/state.json"
jq --arg w '$WT2' '.startInProgress={stage:"fix",worktree:\$w,at:"2026-12-25T17:00:00Z",by:"run-ENG-2-1"}' "\$f" > "\$f.t" && mv "\$f.t" "\$f"
EOF
rc=$(run_mb STUB_WORKER_LIST="$(mark_list ENG-2 disp-mb-pre)"); wait_for_lines "$STUB_LOG.single" 3
ok "a mark before the merge stage: the batch is discarded with exit 9 and nothing merges" "[ $rc = 9 ] && [ ! -s '$STUB_LOG.merges' ] && refs_cleaned && locks_free"
ok "a mark before the merge stage: the claim stays at stage merge-queue with its mark intact" "jq -e '.stage==\"merge-queue\" and .startInProgress.stage==\"fix\"' '$SF/state/claims/test-app/ENG-2/state.json' >/dev/null && jq -e '.stage==\"merge-queue\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"
ok "a mark before the merge stage: the guard and discard are logged and the single path handles all three" "grep -q 'start in progress for ENG-2 (live dispatch disp-mb-pre for stage fix); not touching the claim' '$T/out' && grep -q 'batch discarded: start in progress for PR 6' '$T/out' && [ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 3 ]"

echo "--- DEV-658: a start mark on a member left unmerged after a refusal keeps its claim unchanged"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
WT3="$(mark_wt ENG-3)"
cat > "$STUB_CTRL/hook-after-merge-5" <<EOF
#!/bin/bash
f="\$HOME/.orca/software-factory/state/claims/test-app/ENG-3/state.json"
jq --arg w '$WT3' '.startInProgress={stage:"fix",worktree:\$w,at:"2026-12-25T17:00:00Z",by:"run-ENG-3-1"}' "\$f" > "\$f.t" && mv "\$f.t" "\$f"
EOF
: > "$STUB_CTRL/refuse-merge-6"
rc=$(run_mb STUB_WORKER_LIST="$(mark_list ENG-3 disp-mb-stop)"); wait_for_lines "$STUB_LOG.single" 2
ok "a mark after a refusal: exit 2 and the single path starts for the two unmerged pull requests" "[ $rc = 2 ] && [ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 2 ] && grep -q '^single ENG-2 6 ' '$STUB_LOG.single' && grep -q '^single ENG-3 7 ' '$STUB_LOG.single' && refs_cleaned && locks_free"
ok "a mark after a refusal: ENG-3 stays at stage merging with its mark intact while ENG-2 resets to merge-queue" "jq -e '.stage==\"merging\" and .startInProgress.stage==\"fix\"' '$SF/state/claims/test-app/ENG-3/state.json' >/dev/null && jq -e '.stage==\"merge-queue\" and (.startInProgress // null)==null' '$SF/state/claims/test-app/ENG-2/state.json' >/dev/null"
ok "a mark after a refusal: the guard refusal is printed and logged" "grep -q 'start in progress for ENG-3 (live dispatch disp-mb-stop for stage fix); not touching the claim' '$T/out' && grep -q 'batch stopped before these PRs merged; start in progress, leaving the claim for the next sweep' '$SF/logs/factory.jsonl'"

echo "--- DEV-658: a start mark on an open member at a signal keeps its claim unchanged"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
WT2S="$(mark_wt ENG-2)"
cat > "$STUB_CTRL/hook-after-merge-5" <<EOF
#!/bin/bash
f="\$HOME/.orca/software-factory/state/claims/test-app/ENG-2/state.json"
jq --arg w '$WT2S' '.startInProgress={stage:"fix",worktree:\$w,at:"2026-12-25T17:00:00Z",by:"run-ENG-2-1"}' "\$f" > "\$f.t" && mv "\$f.t" "\$f"
EOF
: > "$STUB_CTRL/merge-signal-6"
rc=$(run_mb_signal STUB_WORKER_LIST="$(mark_list ENG-2 disp-mb-sig)")
ok "a mark at a signal: the signal exit code is kept and the merged ticket is finished" "[ $rc = 143 ] && [ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 1 ] && grep -q '^finish ENG-1 5$' '$STUB_LOG.finish' && refs_cleaned && locks_free"
ok "a mark at a signal: ENG-2 stays at stage merging with its mark intact" "jq -e '.stage==\"merging\" and .startInProgress.stage==\"fix\"' '$SF/state/claims/test-app/ENG-2/state.json' >/dev/null"
ok "a mark at a signal: the guard refusal is printed and logged" "grep -q 'start in progress for ENG-2 (live dispatch disp-mb-sig for stage fix); not touching the claim' '$T/out' && grep -q 'batch stopped before these PRs merged; start in progress, leaving the claim for the next sweep' '$SF/logs/factory.jsonl'"

echo "--- re-verification after the wait discards the batch when a merge condition changes during the wait"

recheck_setup
cat > "$STUB_CTRL/hook-after-checks" <<'EOF'
#!/bin/bash
echo 1 > "$STUB_CTRL/unresolved-6"
EOF
rc=$(run_mb); recheck_assert "an unresolved review thread that appears during the wait" "unresolved review threads: 1"

recheck_setup
cat > "$STUB_CTRL/hook-after-checks" <<'EOF'
#!/bin/bash
printf '[{"id":1,"user":{"login":"alice","type":"User"},"state":"CHANGES_REQUESTED","submitted_at":"2026-01-01T00:00:00Z","commit_id":"%s"}]' "$(cat "$STUB_CTRL/pr-6.head")" > "$STUB_CTRL/reviews-6.json"
EOF
rc=$(run_mb); recheck_assert "a CHANGES_REQUESTED review that appears during the wait" "changes requested by alice"

recheck_setup
cat > "$STUB_CTRL/hook-after-checks" <<'EOF'
#!/bin/bash
printf '["needs-human"]' > "$STUB_CTRL/linear-ENG-2.labels"
EOF
rc=$(run_mb); recheck_assert "a needs-human label that appears during the wait" "blocking label on ENG-2"

recheck_setup
cat > "$STUB_CTRL/hook-after-checks" <<'EOF'
#!/bin/bash
p="$HOME/.orca/software-factory/intake-policy.json"
jq '.repositories["Test App"].allowBotMerge=false' "$p" > "$p.t" && mv "$p.t" "$p"
EOF
rc=$(run_mb); recheck_assert "allowBotMerge switched off during the wait" "policy forbids merge"

recheck_setup
jq '.merge.batch.checksRe="^batchcheck$" | .merge.batch.requiredCheckCount=1' "$P" > "$T/p" && mv "$T/p" "$P"
printf '%s' '{"total_count":1,"check_runs":[{"name":"batchcheck","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
cat > "$STUB_CTRL/hook-after-checks" <<'EOF'
#!/bin/bash
printf '%s' '[{"name":"batchcheck","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"},{"name":"build","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"},{"name":"test","conclusion":"FAILURE","status":"COMPLETED","startedAt":"2026-01-01T00:00:00Z"}]' > "$STUB_CTRL/pr-6.checks"
EOF
rc=$(run_mb); recheck_assert "a batch checksRe override keeps the pull request's own checks on the normal values" "CI not green on PR 6"
ok "the batch checks passed under the override before re-verification discarded" "! grep -q 'batch checks failed' '$T/out'"

echo "--- a forge API error during re-verification merges nothing and exits 6"
recheck_setup
cat > "$STUB_CTRL/hook-after-checks" <<'EOF'
#!/bin/bash
: > "$STUB_CTRL/fail-graphql-6"
EOF
rc=$(run_mb)
ok "API error during re-verification exits 6" "[ $rc = 6 ]"
ok "API error merges nothing" "[ ! -s '$STUB_LOG.merges' ]"
ok "API error deletes both branches and releases locks" "refs_cleaned && locks_free"
ok "API error does not start the single path" "[ ! -e '$STUB_LOG.single' ]"

echo "--- F19: a build merge retry keeps only the last attempt result and stderr never leaks into a success"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/merges-fail-once"
rc=$(run_mb)
ok "F19 one failed merges call then merged completes the batch with exit 0" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 3 ] && [ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 3 ] && [ ! -e '$STUB_LOG.single' ] && ! grep -q 'unexpected cr_merge_into' '$T/out' && refs_cleaned && locks_free"
ok "F19 the failed attempt is retried and its stderr is not part of the merged result" "[ \$(grep -c 'api -X POST repos/acme/test-app/merges' '$STUB_LOG') = 4 ] && [ \$(grep -c -- '-f head=$H1' '$STUB_LOG') = 2 ] && ! grep -q 'HTTP 502' '$T/out'"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
: > "$STUB_CTRL/merges-fail-once"; printf '%s' "$H1" > "$STUB_CTRL/conflict-head"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1
ok "F19 one failed merges call then conflict leaves PR 5 out and merges the other two" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 2 ] && ! grep -q '^pr merge 5 ' '$STUB_LOG.merges' && grep -q 'batch: PR 5 conflicts, left out' '$T/out' && ! grep -q 'unexpected cr_merge_into' '$T/out' && refs_cleaned && locks_free"
ok "F19 the failed attempt is retried once for the conflict result and the PR 5 retry returns conflict" "[ \$(grep -c -- '-f head=$H1' '$STUB_LOG') = 2 ] && [ \$(grep -c 'api -X POST repos/acme/test-app/merges' '$STUB_LOG') = 4 ] && ! grep -q 'HTTP 502' '$T/out'"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/merges-fail-always"
rc=$(run_mb)
ok "F19 every merges call failing exits 6, retries four times and keeps the error text in the output and log" "[ $rc = 6 ] && [ \$(grep -c -- '-f head=$H1' '$STUB_LOG') = 4 ] && grep -q 'could not merge PR 5 into' '$T/out' && grep -q 'HTTP 502 Bad Gateway' '$T/out' && grep -q 'HTTP 502 Bad Gateway' '$SF/logs/factory.jsonl' && [ ! -s '$STUB_LOG.merges' ] && [ \$(branch_files_left) = 0 ] && grep -q '^delete factory/batch-build/' '$STUB_LOG.refs' && ! grep -q '^create factory/batch/' '$STUB_LOG.refs' && locks_free"


finish_suite
