#!/bin/bash
# shellcheck disable=SC2034
# tests/merge-batch-windows-suite.sh [REPO_DIR]
# Interruption and create/acquire/delete windows, cleanup, exit 8 fallbacks, tree mismatch, ordering and maxSize, preMergeStatus, commit status waits and signal during the merges.
# Stubbed suite for bin/merge-batch.sh; uses the shared stubs and fixture in tests/merge-batch-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/merge-batch-lib.sh"

echo "--- an interrupted run leaves no temporary branch and no held claim, pr or queue lock"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
cat > "$STUB_CTRL/hook-after-checks" <<'EOF'
#!/bin/bash
: > "$STUB_CTRL/mid-batch"
i=0
while [ $i -lt 200 ] && [ ! -f "$STUB_CTRL/release" ]; do /bin/sleep 0.05; i=$((i+1)); done
EOF
env GH_TRY_FAST=1 "$SF/bin/merge-batch.sh" < "$T/candidates" > "$T/out" 2>&1 &
mbpid=$!
i=0; while [ $i -lt 600 ] && [ ! -f "$STUB_CTRL/mid-batch" ]; do /bin/sleep 0.05; i=$((i+1)); done
mid_created=$(grep -c '^create ' "$STUB_LOG.refs" 2>/dev/null || echo 0)
mid_owner=$(jq -r '.owner // empty' "$SF/state/locks/merge-queue-test-app/owner.json" 2>/dev/null)
mid_pid=${mid_owner##*-}
mid_pids=$(jq -r '.pid' "$SF"/state/merge-queue/test-app-*.json 2>/dev/null | sort -u | tr '\n' ' ')
env PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" "$SF/bin/status.sh" --json --sf "$SF" > "$T/status-mid.json" 2>/dev/null || true
kill -TERM "$mbpid" 2>/dev/null || true
: > "$STUB_CTRL/release"
wait "$mbpid"; irc=$?
ok "the batch had created both branches and held locks before interruption" "[ $mid_created = 2 ] && grep -q '^create factory/batch/' '$STUB_LOG.refs'"
ok "the running batch holds the merge queue lock with the normal owner form naming the lead and its PID" "printf '%s\n' '$mid_owner' | grep -Eq '^merge-ENG-1-pr5-[0-9]+\$'"
ok "the running batch's queue entries all carry the batch PID" "[ -n '$mid_pid' ] && [ '$mid_pids' = '$mid_pid ' ]"
ok "status --json during the running batch reports a non-null mergeLine with the lead merging and the other members in the line" "jq -e '.mergeLine != null and (.mergeLine | map(select(.status==\"merging\" and .pr==5)) | length)==1 and (.mergeLine | map(select(.pr==6)) | length)==1 and (.mergeLine | map(select(.pr==7)) | length)==1' '$T/status-mid.json' >/dev/null"
ok "the interrupted run exits nonzero and leaves both branches deleted" "[ $irc -ne 0 ] && refs_cleaned"
ok "the interrupted run leaves no lock or queue entry" "locks_free"
ok "the interrupted run merged nothing" "[ ! -s '$STUB_LOG.merges' ]"

echo "--- F16: lock.sh release and claimctl.sh unlock with a wrong owner change nothing"
reset_all
"$SF/bin/lock.sh" acquire pr-6 other-owner 90 >/dev/null 2>&1
rrc=0; "$SF/bin/lock.sh" release pr-6 batch-owner >/dev/null 2>&1 || rrc=$?
ok "F16 lock.sh release with a wrong owner returns nonzero and leaves the lock untouched" "[ $rrc -ne 0 ] && [ \"\$(jq -r '.owner // empty' '$SF/state/locks/pr-test-app-6/owner.json' 2>/dev/null)\" = other-owner ]"
CLAIM_LOCK_OWNER=other-owner "$SF/bin/claimctl.sh" lock ENG-1 >/dev/null 2>&1
urc=0; "$SF/bin/claimctl.sh" unlock ENG-1 batch-owner >/dev/null 2>&1 || urc=$?
ok "F16 claimctl.sh unlock with a wrong owner returns nonzero and leaves the claim lock untouched" "[ $urc -ne 0 ] && [ \"\$(jq -r '.owner // empty' '$SF/state/locks/claim-test-app-ENG-1/owner.json' 2>/dev/null)\" = other-owner ]"

echo "--- F16: TERM during each branch create and lock acquire window leaves nothing of this run held"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
"$SF/bin/lock.sh" acquire pr-7 other-owner 90 >/dev/null 2>&1
: > "$STUB_CTRL/hook-term-build-create"
rc=$(run_mb_signal)
ok "F16 TERM during the build branch create exits 143" "[ $rc = 143 ]"
ok "F16 TERM during the build branch create deletes the build branch" "[ \$(branch_files_left) = 0 ] && grep -q '^create factory/batch-build/' '$STUB_LOG.refs' && grep -q '^delete factory/batch-build/' '$STUB_LOG.refs'"
ok "F16 TERM during the build branch create releases the batch locks and leaves the other lock untouched" "locks_free_except pr-test-app-7 && [ \"\$(jq -r '.owner // empty' '$SF/state/locks/pr-test-app-7/owner.json' 2>/dev/null)\" = other-owner ]"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
"$SF/bin/lock.sh" acquire pr-7 other-owner 90 >/dev/null 2>&1
: > "$STUB_CTRL/hook-term-test-create"
rc=$(run_mb_signal)
ok "F16 TERM during the test branch create exits 143" "[ $rc = 143 ]"
ok "F16 TERM during the test branch create deletes both temporary branches" "[ \$(branch_files_left) = 0 ] && refs_cleaned"
ok "F16 TERM during the test branch create releases the batch locks and leaves the other lock untouched" "locks_free_except pr-test-app-7 && [ \"\$(jq -r '.owner // empty' '$SF/state/locks/pr-test-app-7/owner.json' 2>/dev/null)\" = other-owner ]"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
"$SF/bin/lock.sh" acquire pr-7 other-owner 90 >/dev/null 2>&1
: > "$STUB_CTRL/hook-term-lock-merge-queue"
rc=$(run_mb_signal)
ok "F16 TERM during the queue lock acquire exits 143" "[ $rc = 143 ]"
ok "F16 TERM during the queue lock acquire leaves no temporary branch and no held queue lock" "[ \$(branch_files_left) = 0 ] && [ ! -d '$SF/state/locks/merge-queue-test-app' ]"
ok "F16 TERM during the queue lock acquire releases the batch locks and leaves the other lock untouched" "locks_free_except pr-test-app-7 && [ \"\$(jq -r '.owner // empty' '$SF/state/locks/pr-test-app-7/owner.json' 2>/dev/null)\" = other-owner ]"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
"$SF/bin/lock.sh" acquire pr-7 other-owner 90 >/dev/null 2>&1
: > "$STUB_CTRL/hook-term-lock-pr-5"
rc=$(run_mb_signal)
ok "F16 TERM during a pull request lock acquire exits 143" "[ $rc = 143 ]"
ok "F16 TERM during a pull request lock acquire leaves no temporary branch and no held lock of this run" "[ \$(branch_files_left) = 0 ] && locks_free_except pr-test-app-7 && [ ! -d '$SF/state/locks/pr-test-app-5' ]"
ok "F16 TERM during a pull request lock acquire leaves the other lock untouched" "[ \"\$(jq -r '.owner // empty' '$SF/state/locks/pr-test-app-7/owner.json' 2>/dev/null)\" = other-owner ]"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
"$SF/bin/lock.sh" acquire claim-test-app-ENG-2 other-owner 90 >/dev/null 2>&1
: > "$STUB_CTRL/hook-term-lock-claim-test-app-ENG-1"
rc=$(run_mb_signal)
ok "F16 TERM during a claim lock acquire exits 143" "[ $rc = 143 ]"
ok "F16 TERM during a claim lock acquire leaves no temporary branch and no held lock of this run" "[ \$(branch_files_left) = 0 ] && locks_free_except claim-test-app-ENG-2 && [ ! -d '$SF/state/locks/claim-test-app-ENG-1' ]"
ok "F16 TERM during a claim lock acquire leaves the other lock untouched" "[ \"\$(jq -r '.owner // empty' '$SF/state/locks/claim-test-app-ENG-2/owner.json' 2>/dev/null)\" = other-owner ]"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
"$SF/bin/lock.sh" acquire pr-5 other-owner 90 >/dev/null 2>&1
: > "$STUB_CTRL/hook-term-lock-pr-5"
rc=$(run_mb_signal)
ok "F16 TERM during a refused pull request lock acquire exits 143 and leaves the other owner's lock untouched" "[ $rc = 143 ] && [ \"\$(jq -r '.owner // empty' '$SF/state/locks/pr-test-app-5/owner.json' 2>/dev/null)\" = other-owner ] && locks_free_except pr-test-app-5 && [ \$(branch_files_left) = 0 ]"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
CLAIM_LOCK_OWNER=other-owner "$SF/bin/claimctl.sh" lock ENG-1 >/dev/null 2>&1
: > "$STUB_CTRL/hook-term-lock-claim-test-app-ENG-1"
rc=$(run_mb_signal)
ok "F16 TERM during a refused claim lock acquire exits 143 and leaves the other owner's lock untouched" "[ $rc = 143 ] && [ \"\$(jq -r '.owner // empty' '$SF/state/locks/claim-test-app-ENG-1/owner.json' 2>/dev/null)\" = other-owner ] && locks_free_except claim-test-app-ENG-1 && [ \$(branch_files_left) = 0 ]"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
"$SF/bin/lock.sh" acquire merge-queue other-owner 90 >/dev/null 2>&1
: > "$STUB_CTRL/hook-term-lock-merge-queue"
rc=$(run_mb_signal)
ok "F16 TERM during a refused queue lock acquire exits 143 and leaves the other owner's lock untouched" "[ $rc = 143 ] && [ \"\$(jq -r '.owner // empty' '$SF/state/locks/merge-queue-test-app/owner.json' 2>/dev/null)\" = other-owner ] && locks_free_except merge-queue-test-app && [ \$(branch_files_left) = 0 ]"

echo "--- F16: a branch create whose reply is lost exits 6 and deletes the branch"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/hook-lost-create-reply"
rc=$(run_mb)
ok "F16 a lost reply on the build branch create exits 6 and deletes the build branch" "[ $rc = 6 ] && [ \$(branch_files_left) = 0 ] && grep -q '^create factory/batch-build/' '$STUB_LOG.refs' && grep -q '^delete factory/batch-build/' '$STUB_LOG.refs' && ! grep -q '^create factory/batch/' '$STUB_LOG.refs' && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/hook-lost-create-test-reply"
rc=$(run_mb)
ok "F16 a lost reply on the test branch create exits 6 and deletes both temporary branches" "[ $rc = 6 ] && [ \$(branch_files_left) = 0 ] && refs_cleaned && locks_free"

echo "--- F17: a failed temporary branch delete is retried, and a delete that keeps failing is reported once"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/fail-delete-once"
rc=$(run_mb)
ok "F17 one failed delete then success retries and leaves both branches deleted with exit 0" "[ $rc = 0 ] && [ \$(branch_files_left) = 0 ] && refs_cleaned && [ \$(grep -c 'api -X DELETE repos/acme/test-app/git/refs/heads/factory/batch' '$STUB_LOG') = 3 ] && ! grep -q 'cleanup.sh removes it later' '$T/out' && ! grep -q 'cleanup.sh removes it later' '$SF/logs/factory.jsonl'"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/fail-delete-test"
rc=$(run_mb)
tbranch=$(awk '$1=="create" && $2 ~ /^factory\/batch\// {print $2; exit}' "$STUB_LOG.refs")
tbranch_file="$STUB_CTRL/branch-$(printf '%s' "$tbranch" | tr '/' '_')"
ok "F17 a delete that keeps failing leaves the exit code unchanged and prints one line naming the branch" "[ $rc = 0 ] && [ -n '$tbranch' ] && [ \$(grep -c \"could not delete temporary branch $tbranch; bin/cleanup.sh removes it later\" '$T/out') = 1 ] && [ \$(grep -c 'could not delete temporary branch' '$T/out') = 1 ]"
ok "F17 the failing branch delete logs one line naming the branch" "[ \$(grep -c \"could not delete temporary branch $tbranch; bin/cleanup.sh removes it later\" '$SF/logs/factory.jsonl') = 1 ]"
ok "F17 the failed delete is retried four times, leaves that branch for cleanup and still deletes the other" "[ -f '$tbranch_file' ] && ! grep -q '^delete $tbranch\$' '$STUB_LOG.refs' && grep -q '^delete factory/batch-build/' '$STUB_LOG.refs' && [ \$(grep -c \"api -X DELETE repos/acme/test-app/git/refs/heads/$tbranch\" '$STUB_LOG') = 4 ]"

echo "--- cleanup.sh removes an orphan batch branch when the repository queue lock is free"
git -C "$T/co" branch factory/batch/test-app-orphan >/dev/null 2>&1
git -C "$T/co" branch factory/batch-build/test-app-orphan >/dev/null 2>&1
env FACTORY_PROJECT="Test App" "$SF/bin/cleanup.sh" > "$T/cleanup.out" 2>&1; crc=$?
ok "cleanup.sh deletes local orphan batch branches and logs each deletion" "[ $crc = 0 ] && ! git -C '$T/co' show-ref --verify --quiet refs/heads/factory/batch/test-app-orphan && ! git -C '$T/co' show-ref --verify --quiet refs/heads/factory/batch-build/test-app-orphan && grep -q 'deleted orphan branch factory/batch/test-app-orphan' '$T/cleanup.out' && grep -q 'deleted orphan branch factory/batch-build/test-app-orphan' '$T/cleanup.out'"
git -C "$T/co" branch factory/batch/test-app-locked >/dev/null 2>&1
"$SF/bin/lock.sh" acquire merge-queue cleanup-owner 90 >/dev/null 2>&1
env FACTORY_PROJECT="Test App" "$SF/bin/cleanup.sh" > "$T/cleanup-locked.out" 2>&1; lrc=$?
"$SF/bin/lock.sh" release merge-queue cleanup-owner >/dev/null 2>&1
ok "cleanup.sh keeps an orphan batch branch while the merge queue lock is held" "[ $lrc = 0 ] && git -C '$T/co' show-ref --verify --quiet refs/heads/factory/batch/test-app-locked && ! grep -q 'test-app-locked' '$T/cleanup-locked.out'"
git -C "$T/co" branch -D factory/batch/test-app-locked >/dev/null 2>&1 || true

echo "--- switch off, enabled missing, GitLab, single candidate, strict and unknown base rule exit 8 with a reason"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
jq '.merge.batch.enabled=false' "$P" > "$T/p" && mv "$T/p" "$P"
rc=$(run_mb); ok "switch off exits 8, logs batching off and changes nothing" "[ $rc = 8 ] && grep -q 'batching off' '$T/out' && ! grep -q 'git/refs' '$STUB_LOG' && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
jq '.merge.batch={maxSize:5} | del(.repositories["Test App"].batch)' "$P" > "$T/p" && mv "$T/p" "$P"
rc=$(run_mb); ok "enabled missing exits 8, logs batching off and changes nothing" "[ $rc = 8 ] && grep -q 'batching off' '$T/out' && ! grep -q 'git/refs' '$STUB_LOG' && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
jq '.repositories["Test App"].forge="gitlab" | .repositories["Test App"].project="group/test-app" | .repositories["Test App"].host="gitlab.com"' "$P" > "$T/p" && mv "$T/p" "$P"
rc=$(run_mb); ok "GitLab exits 8, logs one line saying it is not batched and makes no batch write" "[ $rc = 8 ] && grep -q 'batching off: GitLab' '$T/out' && ! grep -q 'git/refs' '$STUB_LOG' && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z
cand ENG-1 5 "One (#5)"
rc=$(run_mb); ok "a single candidate exits 8 and changes nothing" "[ $rc = 8 ] && grep -q 'fewer than two' '$T/out' && ! grep -q 'git/refs' '$STUB_LOG' && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
printf '[{"type":"required_status_checks","parameters":{"strict_required_status_checks_policy":true}}]' > "$STUB_CTRL/rules.json"
rc=$(run_mb); ok "a strict base branch exits 8 with the stated reason" "[ $rc = 8 ] && grep -q 'batching off: main still requires branches to be up to date' '$T/out' && ! grep -q 'git/refs' '$STUB_LOG' && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/rules-fail"; : > "$STUB_CTRL/protection-fail"
rc=$(run_mb); ok "an unknown base branch rule exits 8 with the stated reason" "[ $rc = 8 ] && grep -q 'batching off: main could not be read' '$T/out' && ! grep -q 'git/refs' '$STUB_LOG' && locks_free"

echo "--- tree mismatch after all merges finishes the tickets, logs NEEDS HUMAN and exits 2"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
rc=$(run_mb STUB_MAIN_TREE=tree-different); ok "tree mismatch exits 2" "[ $rc = 2 ]"
ok "all three merged and all three tickets are still finished" "[ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 3 ] && [ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 3 ]"
ok "NEEDS HUMAN is logged and one Linear comment is posted per ticket" "grep -q 'NEEDS HUMAN' '$T/out' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 3 ]"
ok "refs, locks and queue entries are cleaned up on tree mismatch" "refs_cleaned && locks_free"

echo "--- ordering by approval label time and the maxSize cap"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z 2026-01-01T03:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:00:00Z 2026-01-01T01:00:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:00:00Z 2026-01-01T02:00:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
jq '.merge.batch.maxSize=2' "$P" > "$T/p" && mv "$T/p" "$P"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 1; ok "maxSize 2 caps the batch and it still exits 0" "[ $rc = 0 ]"
ok "the two oldest approvals by label event time are merged in order" "[ \"\$(awk '{print \$3}' '$STUB_LOG.merges' | tr '\\n' ' ')\" = '6 7 ' ]"
ok "the candidate over the cap is left for the single path and not finished" "! grep -q 'ENG-1' '$STUB_LOG.finish' && grep -q 'ENG-2' '$STUB_LOG.finish' && grep -q 'ENG-3' '$STUB_LOG.finish'"
ok "branches, locks and queue entries are cleaned up after the cap" "refs_cleaned && locks_free"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
jq '.merge.batch.maxSize=1' "$P" > "$T/p" && mv "$T/p" "$P"
rc=$(run_mb); ok "a bad maxSize (1) falls back to 5 and still batches all three" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 3 ] && grep -q 'ignored merge.batch.maxSize' '$T/out' && [ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 3 ]"

echo "--- preMergeStatus is awaited on the batch commit without adding a label"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
jq '.repositories["Test App"].preMergeStatus="tests macOS"' "$P" > "$T/p" && mv "$T/p" "$P"
rc=$(run_mb); ok "preMergeStatus pass on the batch sha lets both merge" "[ $rc = 0 ] && grep -q 'commits/$BUILD_TIP/status' '$STUB_LOG' && [ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 2 ] && refs_cleaned && locks_free"

echo "--- Finding A: an early macOS pass on the batch commit is read again after both sides finish"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
jq '.repositories["Test App"].preMergeStatus="tests macOS"' "$P" > "$T/p" && mv "$T/p" "$P"
printf 'success' > "$STUB_CTRL/status-$BUILD_TIP"
printf '%s' '{"total_count":2,"check_runs":[{"name":"build","status":"in_progress","conclusion":null},{"name":"test","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
cat > "$STUB_CTRL/hook-after-checks" <<EOF
#!/bin/bash
n=\$(cat "$STUB_CTRL/hook-count" 2>/dev/null || echo 0); n=\$((n+1)); echo "\$n" > "$STUB_CTRL/hook-count"
cp "\$0" "$STUB_CTRL/hook-after-checks"
if [ "\$n" -ge 2 ]; then
  printf 'failure' > "$STUB_CTRL/status-$BUILD_TIP"
  printf '%s' '{"total_count":2,"check_runs":[{"name":"build","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
fi
EOF
chmod +x "$STUB_CTRL/hook-after-checks"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 2
ok "Finding A batch: early macOS pass then failure on the batch commit while Linux runs exits 9, names the macOS side and merges nothing" "[ $rc = 9 ] && grep -q 'preMergeStatus tests macOS failed on ${BUILD_TIP:0:12} before merging' '$T/out' && [ ! -s '$STUB_LOG.merges' ] && [ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 2 ] && [ ! -s '$STUB_LOG.cancel' ] && refs_cleaned && locks_free"
ok "Finding A batch: the batch status was read again after the early pass and the Linux checks finished" "[ \$(grep -c 'commits/$BUILD_TIP/status\$' '$STUB_LOG') -ge 2 ]"

echo "--- DEV-765: batch Linux failure with macOS pending ends the wait at once and cancels the batch run once"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
jq '.repositories["Test App"].preMergeStatus="tests macOS"' "$P" > "$T/p" && mv "$T/p" "$P"
printf 'pending' > "$STUB_CTRL/status-$BUILD_TIP"
printf 'https://github.com/acme/test-app/actions/runs/424242' > "$STUB_CTRL/status-url-$BUILD_TIP"
printf '%s' '{"total_count":1,"check_runs":[{"name":"build","status":"in_progress","conclusion":null},{"name":"test","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
cat > "$STUB_CTRL/hook-after-checks" <<EOF
#!/bin/bash
printf '%s' '{"total_count":1,"check_runs":[{"name":"build","status":"completed","conclusion":"FAILURE","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
EOF
chmod +x "$STUB_CTRL/hook-after-checks"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 2
ok "DEV-765: batch Linux failure with macOS pending cancels the batch run once and falls back to the single path" "[ $rc = 9 ] && grep -q 'batch checks failed: CI failed' '$T/out' && [ ! -s '$STUB_LOG.merges' ] && [ \"\$(cat '$STUB_LOG.cancel' 2>/dev/null)\" = '424242' ] && [ \"\$(wc -l < '$STUB_LOG.cancel' | tr -d ' ')\" = 1 ] && grep -q 'preMergeStatus tests macOS: cancelled run 424242' '$T/out' && [ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 2 ] && refs_cleaned && locks_free"
ok "DEV-765: batch did not wait out the macOS status timeout and polled the status before failing" "! grep -q 'preMergeStatus tests macOS timed out' '$T/out' && grep -q 'commits/$BUILD_TIP/status' '$STUB_LOG'"

echo "--- F2: batch Linux failure waits a bounded time for the posted run url, then cancels once"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
jq '.repositories["Test App"].preMergeStatus="tests macOS"' "$P" > "$T/p" && mv "$T/p" "$P"
printf 'pending' > "$STUB_CTRL/status-$BUILD_TIP"
printf 'https://github.com/acme/test-app/actions/runs/424242' > "$STUB_CTRL/status-url-$BUILD_TIP"
printf '2' > "$STUB_CTRL/url-after-status"
printf '%s' '{"total_count":1,"check_runs":[{"name":"build","status":"in_progress","conclusion":null},{"name":"test","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
cat > "$STUB_CTRL/hook-after-checks" <<EOF
#!/bin/bash
printf '%s' '{"total_count":1,"check_runs":[{"name":"build","status":"completed","conclusion":"FAILURE","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
EOF
chmod +x "$STUB_CTRL/hook-after-checks"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 2
ok "F2 batch: Linux failure waits for the run url then cancels the batch run once and falls back" "[ $rc = 9 ] && grep -q 'batch checks failed: CI failed' '$T/out' && [ ! -s '$STUB_LOG.merges' ] && [ \"\$(cat '$STUB_LOG.cancel' 2>/dev/null)\" = '424242' ] && [ \"\$(wc -l < '$STUB_LOG.cancel' | tr -d ' ')\" = 1 ] && grep -q 'preMergeStatus tests macOS: cancelled run 424242' '$T/out' && [ \"\$(cat '$STUB_CTRL/commit-status-count')\" -ge 3 ] && [ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 2 ] && refs_cleaned && locks_free"

echo "--- F2: batch Linux failure with no run url ever posted logs one line and still exits 9"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
jq '.repositories["Test App"].preMergeStatus="tests macOS"' "$P" > "$T/p" && mv "$T/p" "$P"
printf 'pending' > "$STUB_CTRL/status-$BUILD_TIP"
printf '%s' '{"total_count":2,"check_runs":[{"name":"build","status":"completed","conclusion":"FAILURE","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 2
ok "F2 batch: no run url ever posted logs one line, makes no cancel call and still exits 9 falling back" "[ $rc = 9 ] && grep -q 'batch checks failed: CI failed' '$T/out' && [ ! -s '$STUB_LOG.merges' ] && [ ! -s '$STUB_LOG.cancel' ] && [ \"\$(grep -c 'no run url posted yet' '$T/out')\" = 1 ] && [ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 2 ] && refs_cleaned && locks_free"


echo "--- F2: the batch check wait reads commit statuses of the batch sha too"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
jq '.repositories["Test App"].checksRe="^(build|ci/ext)$" | .repositories["Test App"].requiredCheckCount=1' "$P" > "$T/p" && mv "$T/p" "$P"
printf '%s' '{"total_count":1,"check_runs":[{"name":"build","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
printf '[{"context":"ci/ext","state":"failure","created_at":"2026-01-01T00:02:00Z"}]' > "$STUB_CTRL/statuses-$BUILD_TIP.json"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 3
ok "F2 a failing commit status matching checksRe discards the batch" "[ $rc = 9 ] && [ ! -s '$STUB_LOG.merges' ] && grep -q 'CI failed.*ci/ext=fail' '$T/out'"
ok "F2 the failed batch still falls back to all three single merges" "[ \$(wc -l < '$STUB_LOG.single') = 3 ] && refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
jq '.repositories["Test App"].checksRe="^(build|ci/ext)$" | .repositories["Test App"].requiredCheckCount=1' "$P" > "$T/p" && mv "$T/p" "$P"
printf '%s' '{"total_count":1,"check_runs":[{"name":"build","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
printf '[{"context":"ci/ext","state":"pending","created_at":"2026-01-01T00:02:00Z"}]' > "$STUB_CTRL/statuses-$BUILD_TIP.json"
cat > "$STUB_CTRL/hook-after-checks" <<'EOF'
#!/bin/bash
c=$(cat "$STUB_CTRL/status-polls" 2>/dev/null || echo 0); c=$((c+1)); echo "$c" > "$STUB_CTRL/status-polls"
if [ "$c" -lt 2 ]; then cp "$STUB_CTRL/hook-after-checks.ran" "$STUB_CTRL/hook-after-checks"; fi
if [ "$c" -ge 2 ]; then printf '[{"context":"ci/ext","state":"success","created_at":"2026-01-01T00:05:00Z"}]' > "$STUB_CTRL/statuses-$STUB_BUILD_TIP.json"; fi
EOF
rc=$(run_mb)
ok "F2 a pending commit status keeps the wait going until it passes, then all three merge" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges') = 3 ] && [ \$(cat '$STUB_CTRL/status-polls') = 2 ] && [ \$(grep -c 'commits/$BUILD_TIP/statuses' '$STUB_LOG') -ge 2 ]"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z; add_claim ENG-3 7 "$H3" 2026-01-01T00:02:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"; cand ENG-3 7 "Three (#7)"
jq '.repositories["Test App"].checksRe="^(build|ci/ext)$" | .repositories["Test App"].requiredCheckCount=1' "$P" > "$T/p" && mv "$T/p" "$P"
printf '%s' '{"total_count":1,"check_runs":[{"name":"build","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
: > "$STUB_CTRL/statuses-fail-$BUILD_TIP"
rc=$(run_mb FACTORY_CI_POLL_SECONDS=3000); wait_for_lines "$STUB_LOG.single" 3
ok "F2 a failed commit status read does not pass the batch" "[ $rc = 9 ] && [ ! -s '$STUB_LOG.merges' ] && grep -q 'batch checks failed: CI timeout' '$T/out'"

echo "--- DEV-857: one automatic rerun of a failed test group in bin/merge-batch.sh"
# Pass on rerun: one POST on the batch commit, state on every member, batch pass line, merges once with no single fallback.
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
actions_set_runs "$BUILD_TIP" "$(actions_run_obj 800 1 completed failure)"
actions_detail 800 1 completed failure 1
actions_detail 800 2 completed success 2
actions_detail 800 2 completed success
actions_jobs 800 "$(actions_job_obj 801 test completed failure)"
actions_log 801 $'2026-01-02T00:00:01.0000000Z FAILED: tests/batch-suite.sh (exit 1)\n2026-01-02T00:00:02.0000000Z FAIL  batch flaky test'
printf '%s' '{"total_count":2,"check_runs":[{"name":"build","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"completed","conclusion":"FAILURE","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
cat > "$STUB_CTRL/hook-after-checks" <<EOF
#!/bin/bash
n=\$(cat "$STUB_CTRL/hook-count" 2>/dev/null || echo 0); n=\$((n+1)); echo "\$n" > "$STUB_CTRL/hook-count"
cp "\$0" "$STUB_CTRL/hook-after-checks"
if [ "\$n" -ge 1 ]; then
  printf '%s' '{"total_count":2,"check_runs":[{"name":"build","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
fi
EOF
chmod +x "$STUB_CTRL/hook-after-checks"
rc=$(run_mb)
ok "batch pass on rerun merges the group once with one POST and no single fallback" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 2 ] && [ ! -s '$STUB_LOG.single' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && grep -qx 800 '$STUB_LOG.rerun' && refs_cleaned && locks_free"
ok "batch rerun state is saved on every member and the batch pass is logged once with issues and PRs" "jq -e --arg s '$BUILD_TIP' '.testReruns[\$s].test.result==\"pass\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null && jq -e --arg s '$BUILD_TIP' '.testReruns[\$s].test.result==\"pass\"' '$SF/state/claims/test-app/ENG-2/state.json' >/dev/null && [ \"\$(grep -c 'test_rerun_pass' '$SF/logs/factory.jsonl')\" = 1 ] && grep -q 'test rerun passed: test on b1b1b1b1b1b1: test: suites tests/batch-suite.sh; tests batch flaky test' '$SF/logs/factory.jsonl' && grep -q '\"issues\":\[\"ENG-1\",\"ENG-2\"\]' '$SF/logs/factory.jsonl' && grep -q '\"prs\":\[5,6\]' '$SF/logs/factory.jsonl'"

# Second failure: exit 9, cleanup and fallbacks, one POST, fail saved on every member.
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
actions_set_runs "$BUILD_TIP" "$(actions_run_obj 810 1 completed failure)"
actions_detail 810 1 completed failure 1
actions_detail 810 2 completed failure 2
actions_detail 810 2 completed failure
actions_jobs 810 "$(actions_job_obj 811 test completed failure)"
actions_log 811 $'2026-01-02T00:00:01.0000000Z FAIL  batch still broken'
printf '%s' '{"total_count":2,"check_runs":[{"name":"build","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"completed","conclusion":"FAILURE","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 2
ok "batch second failure exits 9 with cleanup and single fallbacks, one POST and fail on every member" "[ $rc = 9 ] && grep -q 'batch checks failed: CI failed' '$T/out' && [ ! -s '$STUB_LOG.merges' ] && [ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 2 ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && jq -e --arg s '$BUILD_TIP' '.testReruns[\$s].test.result==\"fail\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null && jq -e --arg s '$BUILD_TIP' '.testReruns[\$s].test.result==\"fail\"' '$SF/state/claims/test-app/ENG-2/state.json' >/dev/null && refs_cleaned && locks_free"

# Unreadable run: no POST, exit 9 with single fallbacks.
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
actions_set_runs "$BUILD_TIP" "$(actions_run_obj 820 1 completed failure)"
touch "$T/actions/run-detail-820.fail"
printf '%s' '{"total_count":2,"check_runs":[{"name":"build","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"completed","conclusion":"FAILURE","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
rc=$(run_mb); wait_for_lines "$STUB_LOG.single" 2
ok "an unreadable batch rerun run sends no POST and exits 9 with fallbacks" "[ $rc = 9 ] && grep -q 'batch checks failed: CI failed' '$T/out' && [ ! -s '$STUB_LOG.merges' ] && [ \$(wc -l < '$STUB_LOG.single' | tr -d ' ') = 2 ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 0 ] && refs_cleaned && locks_free"

# Mac side of the batch: a failed preMergeStatus is rerun once and its pass lets the group merge.
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
jq '.repositories["Test App"].preMergeStatus="tests macOS"' "$P" > "$T/p" && mv "$T/p" "$P"
actions_detail 830 1 completed failure 1
actions_detail 830 2 in_progress none 2
actions_detail 830 2 completed success 3
actions_detail 830 2 completed success
actions_jobs 830 "$(actions_job_obj 831 "macOS suites 1" completed failure)"
actions_log 831 $'2026-01-02T00:00:01.0000000Z FAIL  batch mac flake'
printf '%s' '{"total_count":2,"check_runs":[{"name":"build","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
: > "$STUB_CTRL/status-seq-$BUILD_TIP"
printf 'failure' > "$STUB_CTRL/status-$BUILD_TIP-1"
printf 'failure' > "$STUB_CTRL/status-$BUILD_TIP-2"
printf 'failure' > "$STUB_CTRL/status-$BUILD_TIP-3"
printf 'success' > "$STUB_CTRL/status-$BUILD_TIP-4"
printf 'success' > "$STUB_CTRL/status-$BUILD_TIP-5"
printf 'success' > "$STUB_CTRL/status-$BUILD_TIP"
printf 'https://github.com/acme/test-app/actions/runs/830' > "$STUB_CTRL/status-url-$BUILD_TIP"
rc=$(run_mb)
ok "batch Mac rerun pass merges the group once with one POST and no single fallback" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 2 ] && [ ! -s '$STUB_LOG.single' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && grep -qx 830 '$STUB_LOG.rerun' && jq -e --arg s '$BUILD_TIP' '.testReruns[\$s][\"tests macOS\"].result==\"pass\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null && jq -e --arg s '$BUILD_TIP' '.testReruns[\$s][\"tests macOS\"].result==\"pass\"' '$SF/state/claims/test-app/ENG-2/state.json' >/dev/null && grep -q 'test_rerun_pass' '$SF/logs/factory.jsonl' && refs_cleaned && locks_free"

# The configured preMergeStatus context inside checksRe is routed through the PM rerun path, not the CI job lookup.
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
jq '.repositories["Test App"].preMergeStatus="tests macOS" | .repositories["Test App"].checksRe="^(build|test|tests macOS)$" | .repositories["Test App"].requiredCheckCount=2' "$P" > "$T/p" && mv "$T/p" "$P"
actions_detail 860 1 completed failure 1
actions_detail 860 2 in_progress none 2
actions_detail 860 2 completed success 3
actions_detail 860 2 completed success
actions_jobs 860 "$(actions_job_obj 861 "macOS suites 1" completed failure)"
actions_log 861 $'2026-01-02T00:00:01.0000000Z FAIL  batch mac ctx flake'
printf '%s' '{"total_count":1,"check_runs":[{"name":"build","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
printf '[{"context":"tests macOS","state":"failure","created_at":"2026-01-01T00:00:00Z"}]' > "$STUB_CTRL/statuses-$BUILD_TIP.json"
: > "$STUB_CTRL/status-seq-$BUILD_TIP"
printf 'failure' > "$STUB_CTRL/status-$BUILD_TIP-1"
printf 'failure' > "$STUB_CTRL/status-$BUILD_TIP-2"
printf 'failure' > "$STUB_CTRL/status-$BUILD_TIP-3"
printf 'success' > "$STUB_CTRL/status-$BUILD_TIP-4"
printf 'success' > "$STUB_CTRL/status-$BUILD_TIP-5"
printf 'success' > "$STUB_CTRL/status-$BUILD_TIP"
printf 'https://github.com/acme/test-app/actions/runs/860' > "$STUB_CTRL/status-url-$BUILD_TIP"
rc=$(run_mb)
ok "a preMergeStatus context inside checksRe uses the PM rerun path and merges the group once" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 2 ] && [ ! -s '$STUB_LOG.single' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && grep -qx 860 '$STUB_LOG.rerun' && jq -e --arg s '$BUILD_TIP' '.testReruns[\$s][\"tests macOS\"].result==\"pass\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null && jq -e --arg s '$BUILD_TIP' '.testReruns[\$s][\"tests macOS\"].result==\"pass\"' '$SF/state/claims/test-app/ENG-2/state.json' >/dev/null && grep -q 'test_rerun_pass' '$SF/logs/factory.jsonl' && refs_cleaned && locks_free"

# A lost lock during the rerun exits 6 and merges nothing.
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
actions_set_runs "$BUILD_TIP" "$(actions_run_obj 840 1 completed failure)"
actions_detail 840 1 completed failure 1
actions_detail 840 2 in_progress none 2
actions_detail 840 2 in_progress none
actions_jobs 840 "$(actions_job_obj 841 test completed failure)"
actions_log 841 $'2026-01-02T00:00:01.0000000Z FAIL  lost lock test'
printf '%s' '{"total_count":2,"check_runs":[{"name":"build","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"completed","conclusion":"FAILURE","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
cat > "$STUB_CTRL/hook-after-checks" <<EOF
#!/bin/bash
n=\$(cat "$STUB_CTRL/hook-count" 2>/dev/null || echo 0); n=\$((n+1)); echo "\$n" > "$STUB_CTRL/hook-count"
cp "\$0" "$STUB_CTRL/hook-after-checks"
if [ "\$n" -ge 2 ]; then
  lf="$SF/state/locks/merge-queue-test-app/owner.json"
  [ -f "\$lf" ] && jq '.owner="other-owner"' "\$lf" > "\$lf.tmp" && mv "\$lf.tmp" "\$lf"
fi
EOF
chmod +x "$STUB_CTRL/hook-after-checks"
rc=$(run_mb)
ok "a lost lock during the rerun exits 6 with the lost lock message and merges nothing" "[ $rc = 6 ] && grep -q 'lost a batch lock while waiting for required checks' '$T/out' && [ ! -s '$STUB_LOG.merges' ] && [ ! -s '$STUB_LOG.single' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && refs_cleaned"
rm -rf "$SF/state/locks/merge-queue-test-app"

# A failed test check with a sibling job still running counts as active time so the batch also reaches the stop path.
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
jq '.merge.ciTotalWaitMaxMinutes=43' "$P" > "$T/p" && mv "$T/p" "$P"
actions_set_runs "$BUILD_TIP" "$(actions_run_obj 850 1 in_progress "")"
_inprog_job=$(jq -cn '{total_count:1,jobs:[{id:851,name:"test",status:"in_progress",conclusion:null}]}')
_cancelled_job=$(jq -cn '{total_count:1,jobs:[{id:851,name:"test",status:"completed",conclusion:"cancelled"}]}')
_i=1; while [ "$_i" -le 42 ]; do printf '%s\n' "$_inprog_job" > "$T/actions/run-jobs-850-$_i.raw"; _i=$((_i+1)); done
printf '%s\n' "$_cancelled_job" > "$T/actions/run-jobs-850-43.raw"
actions_detail 850 1 in_progress ""
actions_detail 850 1 completed cancelled 42
actions_detail 850 2 completed success 43
actions_detail 850 2 completed success 44
actions_log 851 $'2026-01-02T00:00:01.0000000Z FAILED: tests/batch-active-suite.sh (exit 1)\n2026-01-02T00:00:02.0000000Z FAIL  batch active clock flake'
printf '%s' '{"total_count":2,"check_runs":[{"name":"build","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"completed","conclusion":"FAILURE","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
cat > "$STUB_CTRL/hook-after-checks" <<EOF
#!/bin/bash
n=\$(cat "$STUB_CTRL/hook-count" 2>/dev/null || echo 0); n=\$((n+1)); echo "\$n" > "$STUB_CTRL/hook-count"
cp "\$0" "$STUB_CTRL/hook-after-checks"
if [ "\$n" -ge 41 ]; then
  printf '%s' '{"total_count":2,"check_runs":[{"name":"build","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"completed","conclusion":"success","started_at":"2026-01-01T00:00:00Z"}]}' > "$STUB_CTRL/checks-$BUILD_TIP.json"
fi
EOF
chmod +x "$STUB_CTRL/hook-after-checks"
rc=$(run_mb FACTORY_CI_POLL_SECONDS=60 STUB_RUN_JOBS_SEQ=1)
ok "a failed batch test check with a running sibling counts active time and reaches the stop-and-rerun path" "[ $rc = 0 ] && [ \$(wc -l < '$STUB_LOG.merges' | tr -d ' ') = 2 ] && [ ! -s '$STUB_LOG.single' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && grep -qx 850 '$STUB_LOG.rerun' && grep -qx 850 '$STUB_LOG.cancel' && grep -q 'test rerun: active limit reached, stopping run 850' '$SF/logs/factory.jsonl' && grep -q 'test_rerun_pass' '$SF/logs/factory.jsonl' && refs_cleaned && locks_free"

echo "--- a signal during the merges reports a partial batch once and keeps the exit code"
reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/merge-signal-6"
rc=$(run_mb_signal)
ok "TERM after the first of two merges exits 143" "[ $rc = 143 ]"
ok "TERM after the first of two merges reports NEEDS HUMAN once for the merged pull request" "[ \$(grep -c 'NEEDS HUMAN: ENG-1 PR 5 merged in a partial batch' '$T/out') = 1 ] && ! grep -q 'NEEDS HUMAN: ENG-2' '$T/out'"
ok "the signal partial report posts one Linear comment for the merged ticket" "[ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 1 ] && grep -q 'orca linear comment add ENG-1 ' '$STUB_LOG' && ! grep -q 'orca linear comment add ENG-2 ' '$STUB_LOG'"
ok "the signal partial report finishes the merged ticket and not the open one" "[ \$(wc -l < '$STUB_LOG.finish' | tr -d ' ') = 1 ] && grep -q '^finish ENG-1 5$' '$STUB_LOG.finish'"
ok "the interrupted partial batch deletes both branches and releases every lock" "refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/merge-signal-5"
rc=$(run_mb_signal)
ok "TERM before any merge exits 143 and reports nothing" "[ $rc = 143 ] && ! grep -q 'NEEDS HUMAN' '$T/out' && ! grep -q 'orca linear comment add' '$STUB_LOG' && [ ! -e '$STUB_LOG.finish' ] && refs_cleaned && locks_free"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/merge-signal-6"; : > "$STUB_CTRL/merge-signal-6.unknown"
rc=$(run_mb_signal)
ok "an unreadable member state after a partial signal is named unknown, never merged or open" "[ $rc = 143 ] && grep -q 'batch: ENG-2 PR 6 state unknown' '$T/out' && ! grep -Eq 'ENG-2 PR 6 (merged|open)' '$T/out' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 2 ] && grep -q 'orca linear comment add ENG-1 ' '$STUB_LOG' && grep -q 'orca linear comment add ENG-2 ' '$STUB_LOG' && grep -q 'base branch main may hold an untested part of the tested group' '$T/out'"

reset_all; add_claim ENG-1 5 "$H1" 2026-01-01T00:00:00Z; add_claim ENG-2 6 "$H2" 2026-01-01T00:01:00Z
cand ENG-1 5 "One (#5)"; cand ENG-2 6 "Two (#6)"
: > "$STUB_CTRL/merge-signal-5"; : > "$STUB_CTRL/merge-signal-5.unknown"
rc=$(run_mb_signal)
ok "a signal with an unknown member and none known merged still reports the unknown member once" "[ $rc = 143 ] && grep -q 'NEEDS HUMAN: batch: ENG-1 PR 5 state unknown' '$T/out' && [ \$(grep -c 'orca linear comment add' '$STUB_LOG') = 1 ] && grep -q 'orca linear comment add ENG-1 ' '$STUB_LOG' && grep -q 'base branch main may hold an untested part of the tested group' '$T/out' && [ ! -e '$STUB_LOG.finish' ] && refs_cleaned && locks_free"


finish_suite
