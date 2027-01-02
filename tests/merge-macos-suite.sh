#!/bin/bash
# shellcheck disable=SC2034,SC2154
# tests/merge-macos-suite.sh [REPO_DIR]
# macOS pre-merge status cases.
# Stubbed suite for bin/merge.sh; uses the shared stubs and fixture in tests/merge-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/merge-lib.sh"

set_repo_pol '.merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait)'
echo "--- DEV-605: preMergeStatus requires a passing commit status on the exact merged head"
pms_pol() {
  set_repo_pol '.merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | .repositories["Test App"].preMergeStatus="tests macOS" | del(.repositories["Test App"].preMergeStatusLabel, .repositories["Test App"].preMergeStatusWaitMinutes)'
}
# No preMergeStatus in the policy: the gate is off, no status is read and no label is touched.
set_repo_pol '.merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | del(.repositories["Test App"].preMergeStatus, .repositories["Test App"].preMergeStatusLabel, .repositories["Test App"].preMergeStatusWaitMinutes)'
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 run)
ok "no preMergeStatus: reaches DRY_MERGE with no status read and no ci: macos label" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && ! grep -q '/commits/.*/status' '$STUB_LOG' && ! grep -q 'ci: macos' '$STUB_LOG'"

# Without preMergeStatus an unstable merge state still fails immediately, exactly as before the gate existed.
rm -f "$T/mergeable-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGEABLE=unstable STUB_MERGEABLE_COUNTER="$T/mergeable-count" run)
ok "no preMergeStatus: unstable fails immediately without retry, exit 2, no merge" "[ $rc = 2 ] && grep -q 'not clean: unstable' '$T/out' && [ \"\$(cat '$T/mergeable-count')\" = 2 ] && ! grep -q 'DRY_MERGE' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"

pms_pol

# Missing status, label added, then the requested run passes: proceeds to merge without requesting a second run.
rm -f "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MACOS_NONE_READS=1 STUB_MACOS_COUNTER="$T/macos-count" run)
ok "missing macOS status: label added once, then the run passes and reaches DRY_MERGE" "[ $rc = 0 ] && grep -q 'preMergeStatus tests macOS: requested run on abc123' '$T/out' && grep -q 'preMergeStatus tests macOS passed on abc123' '$T/out' && [ \"\$(grep -c -- '--add-label ci: macos' '$STUB_LOG')\" = 1 ] && grep -q 'DRY_MERGE' '$T/out'"
rm -f "$T/macos-count"

# Status already passing on the head: merge proceeds and no second macOS run is requested.
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success run)
ok "passing macOS status on the head: reaches DRY_MERGE and never adds the label" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && grep -q '/commits/abc123/status' '$STUB_LOG' && ! grep -q -- '--add-label ci: macos' '$STUB_LOG'"

# Missing status: remove an existing label and re-add it once, wait out the start grace period, exit 2.
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_LABELS_PRE='["ci: macos"]' run)
ok "missing macOS status: label removed and re-added once, wait times out, exit 2, no merge" "[ $rc = 2 ] && grep -q 'preMergeStatus tests macOS: no run reported within 5 minutes' '$T/out' && [ \"\$(grep -c -- '--remove-label ci: macos' '$STUB_LOG')\" = 1 ] && [ \"\$(grep -c -- '--add-label ci: macos' '$STUB_LOG')\" = 1 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'DRY_MERGE' '$T/out'"

# Failed status: exit 2 at once, message names the context, no merge and no new run.
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=failure run)
ok "failing macOS status: exit 2, message names tests macOS, no label and no merge" "[ $rc = 2 ] && grep -q 'preMergeStatus tests macOS failed on abc123' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && ! grep -q -- '--add-label ci: macos' '$STUB_LOG'"

# Cancelled run (reported as error) and GitHub's own error state: exit 2, no merge.
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=error run)
ok "error macOS status (cancelled run): exit 2, message names tests macOS, no merge" "[ $rc = 2 ] && grep -q 'preMergeStatus tests macOS failed on abc123' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'DRY_MERGE' '$T/out'"

# Outdated run: the status exists only for the old head sha while update-branch moved the head, so the merged commit
# has no status and the gate never merges it.
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_UPDATE_HEAD=def456 STUB_MACOS_STATUS=success STUB_MACOS_STATUS_SHA=abc123 run)
ok "outdated macOS status only on the old head: new head has none, exit 2, no merge" "[ $rc = 2 ] && grep -q 'preMergeStatus tests macOS: no run reported within 5 minutes on def456' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'DRY_MERGE' '$T/out'"

# A status that starts pending and passes a few reads later merges without requesting another run.
rm -f "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MACOS_PENDING_READS=2 STUB_MACOS_COUNTER="$T/macos-count" run)
ok "pending then passing status across reads: reaches DRY_MERGE without adding the label" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && grep -q 'preMergeStatus tests macOS passed on abc123' '$T/out' && ! grep -q -- '--add-label ci: macos' '$STUB_LOG'"

# The wait is configurable (preMergeStatusWaitMinutes, default 180) and a status stuck pending is restarted once after
# half the wait by removing and re-adding the label, because a run whose report job failed to post leaves it pending.
set_repo_pol '.repositories["Test App"].preMergeStatusWaitMinutes=1'
rm -f "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_LABELS_PRE='["ci: macos"]' STUB_MACOS_STATUS=success STUB_MACOS_PENDING_READS=2 STUB_MACOS_COUNTER="$T/macos-count" run)
ok "stuck pending status is restarted once by relabeling and then passes to DRY_MERGE" "[ $rc = 0 ] && grep -q 'preMergeStatus tests macOS: status stayed pending, restarting run on abc123' '$T/out' && [ \"\$(grep -c -- '--remove-label ci: macos' '$STUB_LOG')\" = 1 ] && [ \"\$(grep -c -- '--add-label ci: macos' '$STUB_LOG')\" = 1 ] && grep -q 'preMergeStatus tests macOS passed on abc123' '$T/out' && grep -q 'DRY_MERGE' '$T/out'"

# A permanently pending status restarts only once and then times out at the configured total wait, never looping.
rm -f "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_LABELS_PRE='["ci: macos"]' STUB_MACOS_STATUS=pending STUB_MACOS_COUNTER="$T/macos-count" run)
ok "a permanently pending status restarts the run once, then times out at the configured wait, exit 2, no merge" "[ $rc = 2 ] && grep -q 'preMergeStatus tests macOS: status stayed pending, restarting run on abc123' '$T/out' && grep -q 'preMergeStatus tests macOS timed out after 1 minutes on abc123' '$T/out' && [ \"\$(grep -c -- '--remove-label ci: macos' '$STUB_LOG')\" = 1 ] && [ \"\$(grep -c -- '--add-label ci: macos' '$STUB_LOG')\" = 1 ] && ! grep -q 'DRY_MERGE' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
pms_pol
ok "preMergeStatus wait defaults to 180 minutes when unset" "[ \"\$(FACTORY_PROJECT='Test App' bash -c '. \"\$1/bin/lib.sh\"; pre_merge_status_wait_minutes' _ '$SF')\" = 180 ]"

# Head moves while waiting for the status: exit 6 (API error) so the next sweep starts over, never a merge.
rm -f "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=pending STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_MOVE_HEAD=def456 STUB_MACOS_MOVE_AFTER=2 run)
ok "head moving during the macOS wait: exit 6, names the move, no merge" "[ $rc = 6 ] && grep -q 'head moved from abc123 to def456 while waiting for tests macOS' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'DRY_MERGE' '$T/out' && jq -e '.stage!=\"awaiting-approval\"' '$ST' >/dev/null"
rm -f "$T/macos-count"
# A push after the status gate passed (status already pass, head moves before verify_common re-reads it with the same
# diff and a fresh review on the new head): exit 6, never merge the un-gated head.
rm -f "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_MOVE_HEAD=def456 STUB_MACOS_MOVE_AFTER=1 STUB_REVIEW_HEAD=def456 run)
ok "head moves after the macOS status passed: exit 6, names both heads, no merge" "[ $rc = 6 ] && grep -q \"head moved after preMergeStatus tests macOS passed on abc123 (now def456)\" '$T/out' && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'DRY_MERGE' '$T/out'"
rm -f "$T/macos-count"

# The real merge call is pinned to the gated and verified head with --match-head-commit.
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success run)
ok "merge call pins the GitHub squash merge to the gated head with --match-head-commit" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && grep -q -- 'gh pr merge 5 -R acme/test-app --squash --subject Test (#5) --body Authored by AI --match-head-commit abc123' '$STUB_LOG'"

# A refused merge call after the macOS gate on an unchanged head reports the refusal reason and ends as needs human.
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MERGE_RC=1 STUB_MERGE_OUT='Protected branch update failed: approvals required.' run)
ok "refused merge after the macOS gate reports its reason, keeps the gated pin and exits 2" "[ $rc = 2 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'preMergeStatus tests macOS already passed on abc123' '$T/out' && grep -q 'merge did not complete: open.* (merge call exit 1: Protected branch update failed: approvals required.)' '$T/out' && grep -qF 'pr merge 5 -R acme/test-app --squash --subject Test (#5) --body Authored by AI --match-head-commit abc123' '$STUB_LOG'"

echo "--- DEV-605 round 2: auto mode checks review before the macOS gate, locks refresh and release by owner"
# Auto mode previously skipped the pre-queue block and started the macOS run before verify_common checked the review.
set_repo_pol '.merge.allowBotMerge=true | .merge.mode="auto" | del(.merge.reviewWait) | .repositories["Test App"].preMergeStatus="tests macOS" | del(.repositories["Test App"].preMergeStatusLabel)'
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 STUB_VERDICT=CHANGES_REQUESTED GH_TRY_FAST=1 run)
ok "auto mode without an approved review stops before the gate: exit 2, no macOS label, no status read" "[ $rc = 2 ] && grep -q 'no factory review comment' '$T/out' && ! grep -q -- '--add-label ci: macos' '$STUB_LOG' && ! grep -q '/commits/abc123/status' '$STUB_LOG' && ! grep -q 'DRY_MERGE' '$T/out'"

# Auto mode with a passing macOS gate merges pinned to the gated verified head.
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success run)
ok "auto mode merge call pins the gated head with --match-head-commit" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && grep -q 'preMergeStatus tests macOS already passed on abc123' '$T/out' && grep -qF 'pr merge 5 -R acme/test-app --squash --subject Test (#5) --body Authored by AI --match-head-commit abc123' '$STUB_LOG'"

pms_pol
# Every merge lock owner name carries the process PID, so two merge.sh runs for the same ticket never share an owner.
cat > "$T/owner-pids.sh" <<'EOS'
#!/bin/bash
d="$HOME/.orca/software-factory/state/locks"
for f in "$d/pr-test-app-5/owner.json" "$d/merge-queue-test-app/owner.json" "$d/claim-test-app-ENG-1/owner.json"; do jq -r .owner "$f"; done > "$STUB_OWNER_FILE"
EOS
chmod +x "$T/owner-pids.sh"
rm -f "$T/owner-pids"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_ON_UPDATE_BRANCH="$T/owner-pids.sh" STUB_OWNER_FILE="$T/owner-pids" run)
ok "merge.sh lock owners include the process PID" "[ $rc = 0 ] && [ \"\$(wc -l < '$T/owner-pids' | tr -d ' ')\" = 3 ] && grep -Eq '^merge-ENG-1-pr5-[0-9]+$' '$T/owner-pids' && grep -Eq '^merge-ENG-1-[0-9]+$' '$T/owner-pids' && grep -Eq '^merge-ENG-1-claim-[0-9]+$' '$T/owner-pids' && [ \"\$(sed -E 's/.*-([0-9]+)$/\\1/' '$T/owner-pids' | sort -u | wc -l | tr -d ' ')\" = 1 ]"

rm -rf "$SF/state/locks/dev-605-refresh"
ok "lock acquire for refresh test" "'$SF/bin/lock.sh' acquire dev-605-refresh owner-one 60"
printf '{"owner":"owner-one","since":"2020-01-01T00:00:00Z"}\n' > "$SF/state/locks/dev-605-refresh/owner.json"
rc=0; "$SF/bin/lock.sh" refresh dev-605-refresh owner-two >/dev/null 2>&1 || rc=$?
ok "refresh by another owner is refused and leaves since untouched" "[ $rc = 1 ] && grep -q '2020-01-01T00:00:00Z' '$SF/state/locks/dev-605-refresh/owner.json' && jq -e '.owner==\"owner-one\"' '$SF/state/locks/dev-605-refresh/owner.json' >/dev/null"
rc=0; "$SF/bin/lock.sh" refresh dev-605-refresh owner-one >/dev/null 2>&1 || rc=$?
ok "refresh by the owner renews since so the lock does not turn stale" "[ $rc = 0 ] && ! grep -q '2020-01-01T00:00:00Z' '$SF/state/locks/dev-605-refresh/owner.json' && jq -e '.owner==\"owner-one\"' '$SF/state/locks/dev-605-refresh/owner.json' >/dev/null"
rc=0; "$SF/bin/lock.sh" acquire dev-605-refresh owner-two 60 >/dev/null 2>&1 || rc=$?
ok "a renewed lock rejects a second acquirer" "[ $rc = 1 ] && jq -e '.owner==\"owner-one\"' '$SF/state/locks/dev-605-refresh/owner.json' >/dev/null"
rc=0; "$SF/bin/lock.sh" release dev-605-refresh owner-two >/dev/null 2>&1 || rc=$?
ok "release by another owner leaves the lock in place" "[ $rc = 1 ] && [ -d '$SF/state/locks/dev-605-refresh' ]"
"$SF/bin/lock.sh" release dev-605-refresh owner-one
ok "release by the owner removes the lock" "[ ! -d '$SF/state/locks/dev-605-refresh' ]"

# An old merge process whose lock was taken over by a newer process with a different PID owner cannot refresh or release
# the new holder's lock.
old_owner="merge-ENG-1-claim-11111"; new_owner="merge-ENG-1-claim-22222"
rm -rf "$SF/state/locks/claim-test-app-ENG-1"
ok "old process acquires the claim lock" "'$SF/bin/lock.sh' acquire claim-test-app-ENG-1 '$old_owner' 60"
printf '{"owner":"%s","since":"2020-01-01T00:00:00Z"}\n' "$old_owner" > "$SF/state/locks/claim-test-app-ENG-1/owner.json"
rc=0; "$SF/bin/lock.sh" acquire claim-test-app-ENG-1 "$new_owner" 60 >/dev/null 2>&1 || rc=$?
ok "a second process takes over a stale claim lock with a new PID owner" "[ $rc = 0 ] && jq -e --arg o '$new_owner' '.owner==\$o' '$SF/state/locks/claim-test-app-ENG-1/owner.json' >/dev/null"
since_before=$(jq -r .since "$SF/state/locks/claim-test-app-ENG-1/owner.json")
rc=0; "$SF/bin/lock.sh" refresh claim-test-app-ENG-1 "$old_owner" >/dev/null 2>&1 || rc=$?
ok "the old process owner cannot refresh the new holder's claim lock" "[ $rc = 1 ] && jq -e --arg o '$new_owner' '.owner==\$o' '$SF/state/locks/claim-test-app-ENG-1/owner.json' >/dev/null && [ \"\$(jq -r .since '$SF/state/locks/claim-test-app-ENG-1/owner.json')\" = '$since_before' ]"
rc=0; "$SF/bin/lock.sh" release claim-test-app-ENG-1 "$old_owner" >/dev/null 2>&1 || rc=$?
ok "the old process owner cannot release the new holder's claim lock" "[ $rc = 1 ] && [ -d '$SF/state/locks/claim-test-app-ENG-1' ] && jq -e --arg o '$new_owner' '.owner==\$o' '$SF/state/locks/claim-test-app-ENG-1/owner.json' >/dev/null"
ok "the new holder can refresh and release its own claim lock" "'$SF/bin/lock.sh' refresh claim-test-app-ENG-1 '$new_owner' >/dev/null 2>&1 && '$SF/bin/lock.sh' release claim-test-app-ENG-1 '$new_owner' >/dev/null 2>&1 && [ ! -d '$SF/state/locks/claim-test-app-ENG-1' ]"

# A stale since on the merge-queue lock is renewed in the preMergeStatus wait loop before the next status read.
rm -f "$T/macos-count" "$T/lock-since"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MACOS_PENDING_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_AGE_LOCK_AT=1 STUB_MACOS_LOCK_SEEN="$T/lock-since" STUB_MACOS_LOCK_SEEN_AT=2 run)
ok "the merge-queue lock since is refreshed in the preMergeStatus wait loop" "[ $rc = 0 ] && [ -s '$T/lock-since' ] && ! grep -qx '2020-01-01T00:00:00Z' '$T/lock-since' && grep -q 'preMergeStatus tests macOS passed on abc123' '$T/out' && grep -q 'DRY_MERGE' '$T/out'"

# The per-ticket claim lock is renewed in the same wait rounds, so the watchdog cannot take the claim over at its hard cap.
rm -f "$T/macos-count" "$T/claim-lock-since"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MACOS_PENDING_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_AGE_CLAIM_LOCK_AT=1 STUB_MACOS_CLAIM_LOCK_SEEN="$T/claim-lock-since" STUB_MACOS_CLAIM_LOCK_SEEN_AT=2 run)
ok "the per-ticket claim lock since is refreshed in the preMergeStatus wait loop" "[ $rc = 0 ] && [ -s '$T/claim-lock-since' ] && ! grep -qx '2020-01-01T00:00:00Z' '$T/claim-lock-since' && grep -q 'preMergeStatus tests macOS passed on abc123' '$T/out' && grep -q 'DRY_MERGE' '$T/out'"

# A second run takes over the merge-queue lock mid-run: the first run stops with exit 6 and its cleanup does not delete the
# takeover owner's lock.
cat > "$T/takeover-merge-lock.sh" <<'EOS'
#!/bin/bash
lf="$HOME/.orca/software-factory/state/locks/merge-queue-test-app/owner.json"
[ -f "$lf" ] && jq '.owner="merge-ENG-1-pr5-99999"' "$lf" > "$lf.tmp" && mv "$lf.tmp" "$lf"
EOS
chmod +x "$T/takeover-merge-lock.sh"
rm -f "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_ON_UPDATE_BRANCH="$T/takeover-merge-lock.sh" run)
ok "a merge-queue lock taken over mid-run stops the first run (exit 6) instead of merging" "[ $rc = 6 ] && grep -q 'lost lock merge-queue' '$T/out' && ! grep -q 'DRY_MERGE' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
ok "cleanup leaves the takeover owner's merge-queue lock in place" "jq -e '.owner==\"merge-ENG-1-pr5-99999\"' '$SF/state/locks/merge-queue-test-app/owner.json' >/dev/null 2>&1"
"$SF/bin/lock.sh" release merge-queue merge-ENG-1-pr5-99999
rm -f "$T/macos-count" "$T/lock-since"

# A second owner takes over the claim lock during a wait: the run stops with exit 6, cleanup does not delete the new
# owner's lock, and no claim state is written after the takeover (not even clear_review_wait clearing wait fields).
cat > "$T/takeover-claim-lock.sh" <<'EOS'
#!/bin/bash
ld="$HOME/.orca/software-factory/state/locks/claim-test-app-ENG-1"
jq '.owner="merge-ENG-1-claim-99999"' "$ld/owner.json" > "$ld/owner.json.tmp" && mv "$ld/owner.json.tmp" "$ld/owner.json"
cp "$HOME/.orca/software-factory/state/claims/test-app/ENG-1/state.json" "$STUB_CLAIM_STATE_BEFORE"
EOS
chmod +x "$T/takeover-claim-lock.sh"
rm -f "$T/macos-count" "$T/claim-state-before"
fresh_claim
jq '.reviewWaitHead="abc123" | .reviewWaitUntil="9999999999"' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/claim" && mv "$T/claim" "$SF/state/claims/test-app/ENG-1/state.json"
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_ON_UPDATE_BRANCH="$T/takeover-claim-lock.sh" STUB_CLAIM_STATE_BEFORE="$T/claim-state-before" run)
ok "a claim lock taken over during a wait stops the run (exit 6) instead of merging" "[ $rc = 6 ] && grep -q 'lost lock claim-test-app-ENG-1' '$T/out' && ! grep -q 'DRY_MERGE' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
ok "cleanup leaves the takeover owner's claim lock in place" "[ -f '$SF/state/locks/claim-test-app-ENG-1/owner.json' ] && jq -e '.owner==\"merge-ENG-1-claim-99999\"' '$SF/state/locks/claim-test-app-ENG-1/owner.json' >/dev/null"
ok "no claim state is written after the claim lock is lost" "cmp -s '$T/claim-state-before' '$SF/state/claims/test-app/ENG-1/state.json'"
"$SF/bin/lock.sh" release claim-test-app-ENG-1 merge-ENG-1-claim-99999

# A normal exit still releases the claim lock it owns (and the PR and merge-queue locks).
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success run)
ok "a normal exit still releases the claim lock it owns" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && [ ! -d '$SF/state/locks/claim-test-app-ENG-1' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ] && [ ! -d '$SF/state/locks/merge-queue-test-app' ]"
rm -f "$T/macos-count" "$T/lock-since"

echo "--- DEV-605 round 4: unstable mergeStateStatus after the macOS gate"
# The first mergeable read happens before the merge queue (call 1); unstable begins on the post-gate read (call 2).
rm -f "$T/mergeable-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGEABLE_UNSTABLE_FROM=2 STUB_MERGEABLE_UNSTABLE_READS=3 STUB_MERGEABLE_COUNTER="$T/mergeable-count" STUB_MACOS_STATUS=success run)
ok "unstable after the macOS gate is retried until clean and reaches DRY_MERGE" "[ $rc = 0 ] && grep -q 'state: clean' '$T/out' && grep -q 'DRY_MERGE' '$T/out' && [ \"\$(cat '$T/mergeable-count')\" = 5 ]"

# Persistent unstable is retried a bounded number of times, then fails as not clean with exit 2 and no merge.
rm -f "$T/mergeable-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGEABLE_UNSTABLE_FROM=2 STUB_MERGEABLE_UNSTABLE_READS=99 STUB_MERGEABLE_COUNTER="$T/mergeable-count" STUB_MACOS_STATUS=success run)
ok "persistent unstable is retried 12 times after the gate, then exit 2, no merge" "[ $rc = 2 ] && grep -q 'not clean: unstable' '$T/out' && [ \"\$(cat '$T/mergeable-count')\" = 13 ] && [ ! -e '$STUB_LOG.merge' ]"
rm -f "$T/mergeable-count"

echo "--- DEV-765: macOS run requested right after the branch update and both gates waited together"
cat > "$T/mark-updated.sh" <<EOS
#!/bin/bash
: > "$T/updated"
EOS
chmod +x "$T/mark-updated.sh"

# Label added before the post-update checks finish, then both sides pass and merge pinned to the head.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MACOS_NONE_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_PENDING=2 run)
add_line=$(grep -n -- '--add-label ci: macos' "$STUB_LOG" | head -1 | cut -d: -f1)
last_check_line=$(grep -n 'statusCheckRollup' "$STUB_LOG" | tail -1 | cut -d: -f1)
ok "checks pending: macOS label added before post-update checks finish, both pass, merge pinned to the head" "[ $rc = 0 ] && [ -n '$add_line' ] && [ -n '$last_check_line' ] && [ '$add_line' -lt '$last_check_line' ] && [ \"\$(cat '$T/updated.count')\" -ge 3 ] && grep -q 'preMergeStatus tests macOS passed on abc123' '$T/out' && grep -qF 'pr merge 5 -R acme/test-app --squash --subject Test (#5) --body Authored by AI --match-head-commit abc123' '$STUB_LOG'"

# Linux fails while the macOS status is pending: stop at once and cancel the run this merge started.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=pending STUB_MACOS_NONE_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_FAIL_FROM=1 run)
ok "Linux fails while macOS status pending: exit 2, Linux message, no merge, run cancelled once" "[ $rc = 2 ] && grep -q 'CI not green after update-branch: CI failed' '$T/out' && ! grep -q 'DRY_MERGE' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && [ \"\$(wc -l < '$STUB_LOG.cancel' | tr -d ' ')\" = 1 ] && grep -qx '424242' '$STUB_LOG.cancel' && [ \"\$(grep -c -- '--add-label ci: macos' '$STUB_LOG')\" = 1 ]"

# A status already pending before this merge arrived: no label and no cancel.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=pending STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_FAIL_FROM=1 run)
ok "Linux fails while macOS status was already pending: no label and no cancel call" "[ $rc = 2 ] && grep -q 'CI not green after update-branch: CI failed' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && [ ! -s '$STUB_LOG.cancel' ] && ! grep -q -- '--add-label ci: macos' '$STUB_LOG' && ! grep -q -- '--remove-label ci: macos' '$STUB_LOG'"

# No target url posted yet: no cancel call, one log line, still exit 2.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=pending STUB_MACOS_NONE_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_FAIL_FROM=1 run)
ok "Linux fails with no macOS target url yet: no cancel call, one log line, still exit 2" "[ $rc = 2 ] && grep -q 'CI not green after update-branch: CI failed' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && [ ! -s '$STUB_LOG.cancel' ] && [ \"\$(grep -c 'no run url posted yet' '$T/out')\" = 1 ]"

# F2: Linux fails before the pending job posts the target url: wait a bounded time with locks and claim refreshed, then cancel.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count" "$T/lock-since" "$T/claim-lock-since"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=pending STUB_MACOS_NONE_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' STUB_MACOS_URL_AFTER_READS=2 STUB_MACOS_AGE_LOCK_AT=2 STUB_MACOS_LOCK_SEEN="$T/lock-since" STUB_MACOS_LOCK_SEEN_AT=3 STUB_MACOS_AGE_CLAIM_LOCK_AT=2 STUB_MACOS_CLAIM_LOCK_SEEN="$T/claim-lock-since" STUB_MACOS_CLAIM_LOCK_SEEN_AT=3 STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_FAIL_FROM=1 run)
ok "F2: Linux failure waits for the run url, refreshes locks and claim each round, then cancels the run once" "[ $rc = 2 ] && grep -q 'CI not green after update-branch: CI failed' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && [ \"\$(wc -l < '$STUB_LOG.cancel' | tr -d ' ')\" = 1 ] && grep -qx '424242' '$STUB_LOG.cancel' && grep -q 'preMergeStatus tests macOS: cancelled run 424242' '$T/out' && [ \"\$(cat '$T/macos-count')\" -ge 3 ] && [ -s '$T/lock-since' ] && ! grep -qx '2020-01-01T00:00:00Z' '$T/lock-since' && [ -s '$T/claim-lock-since' ] && ! grep -qx '2020-01-01T00:00:00Z' '$T/claim-lock-since'"
rm -f "$T/lock-since" "$T/claim-lock-since"

# F1+F2: a merge that replaced a cancelled run and then sees Linux fail before the new url is posted ignores the old
# cancelled run url and cancels only the new run once its url appears on the same commit.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_LABELS_PRE='["ci: macos"]' STUB_MACOS_STATUS=pending STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' STUB_MACOS_REPLACEMENT_URL='https://github.com/acme/test-app/actions/runs/777777' STUB_MACOS_URL_SWITCH_AFTER=2 STUB_RUN_STATE=cancelled STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_FAIL_FROM=1 run)
ok "F1+F2: a replaced cancelled run url is ignored and only the new run is cancelled once its url appears" "[ $rc = 2 ] && grep -q 'was cancelled, starting a new run' '$T/out' && grep -q 'CI not green after update-branch: CI failed' '$T/out' && [ \"\$(wc -l < '$STUB_LOG.cancel' | tr -d ' ')\" = 1 ] && grep -qx '777777' '$STUB_LOG.cancel' && ! grep -qx '424242' '$STUB_LOG.cancel' && grep -q 'preMergeStatus tests macOS: cancelled run 777777' '$T/out' && [ \"\$(grep -c -- '--add-label ci: macos' '$STUB_LOG')\" = 1 ] && [ \"\$(grep -c -- '--remove-label ci: macos' '$STUB_LOG')\" = 1 ]"

# Finding B: the run recorded for this merge is replaced by another run on the same head while Linux is still running.
# Linux then fails: only the recorded run could be cancelled, so the replacement is left alone with one log line.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=pending STUB_MACOS_NONE_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' STUB_MACOS_REPLACEMENT_URL='https://github.com/acme/test-app/actions/runs/777777' STUB_MACOS_URL_SWITCH_AFTER=2 STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_PENDING=1 STUB_CHECKS_AFTER_UPDATE_FAIL_FROM=2 run)
ok "B: a replacement run on the same head is not cancelled after Linux fails and one line says so" "[ $rc = 2 ] && grep -q 'CI not green after update-branch: CI failed' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && [ ! -s '$STUB_LOG.cancel' ] && [ \"\$(grep -c 'is not the run 424242 this merge started, leaving it alone' '$T/out')\" = 1 ] && [ \"\$(grep -c 'leaving it alone' '$T/out')\" = 1 ]"
rm -f "$T/macos-count"

# A failed cancel is logged and never changes the exit code.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_CANCEL_FAIL=1 STUB_MACOS_STATUS=pending STUB_MACOS_NONE_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_FAIL_FROM=1 run)
ok "a failed cancel is logged once and still exits 2 as needs human for the Linux checks" "[ $rc = 2 ] && grep -q 'CI not green after update-branch: CI failed' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && [ \"\$(grep -c 'could not cancel run 424242' '$T/out')\" = 1 ]"

# F1: the next merge of the same head sees the pending status whose run was cancelled and starts one new run at once.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc1=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=pending STUB_MACOS_NONE_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_FAIL_FROM=1 run)
cancelled_first=$(cat "$STUB_LOG.cancel" 2>/dev/null | tr '\n' ' ')
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc2=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_LABELS_PRE='["ci: macos"]' STUB_MACOS_STATUS=success STUB_MACOS_PENDING_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' STUB_RUN_STATE=cancelled run)
ok "F1: a later merge of the same head sees the cancelled run behind the pending status and starts one new run at once" "[ $rc1 = 2 ] && [ '$cancelled_first' = '424242 ' ] && [ $rc2 = 0 ] && grep -q 'preMergeStatus tests macOS: run 424242 on abc123 was cancelled, starting a new run' '$T/out' && [ \"\$(grep -c -- '--add-label ci: macos' '$STUB_LOG')\" = 1 ] && [ \"\$(grep -c -- '--remove-label ci: macos' '$STUB_LOG')\" = 1 ] && grep -q 'preMergeStatus tests macOS passed on abc123' '$T/out' && grep -q 'DRY_MERGE' '$T/out' && ! grep -q 'run already in flight' '$T/out'"
rm -f "$T/macos-count"

# F1: a pending status whose run is still live is never restarted beside the live run.
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MACOS_PENDING_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' STUB_RUN_STATE=live run)
ok "F1: a pending status with a live run state is not restarted and no second run starts beside it" "[ $rc = 0 ] && grep -q 'preMergeStatus tests macOS: run already in flight on abc123' '$T/out' && ! grep -q 'was cancelled, starting a new run' '$T/out' && ! grep -q -- '--add-label ci: macos' '$STUB_LOG' && ! grep -q -- '--remove-label ci: macos' '$STUB_LOG' && grep -q 'DRY_MERGE' '$T/out'"
rm -f "$T/macos-count"

# F1: an unreadable run state counts as still running, so no second run is started.
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MACOS_PENDING_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' STUB_RUN_STATE_FAIL=1 run)
ok "F1: an unreadable run state counts as still running and is not restarted" "[ $rc = 0 ] && grep -q 'preMergeStatus tests macOS: run already in flight on abc123' '$T/out' && ! grep -q 'was cancelled, starting a new run' '$T/out' && ! grep -q -- '--add-label ci: macos' '$STUB_LOG' && grep -q 'DRY_MERGE' '$T/out'"
rm -f "$T/macos-count"

# macOS fails while the Linux checks are still pending: stop without waiting Linux out.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=failure STUB_MACOS_PENDING_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_PENDING=5 run)
ok "macOS fails while Linux checks are pending: exit 2, macOS message, no merge, Linux wait ended at once" "[ $rc = 2 ] && grep -q 'preMergeStatus tests macOS failed on abc123' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && [ \"\$(cat '$T/updated.count')\" = 1 ]"

# A status pending on arrival is not started twice and adds no labels.
rm -f "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MACOS_PENDING_READS=2 STUB_MACOS_COUNTER="$T/macos-count" run)
ok "macOS status pending on arrival: new in-flight line, no label added or removed, then passes" "[ $rc = 0 ] && grep -q 'preMergeStatus tests macOS: run already in flight on abc123' '$T/out' && ! grep -q -- '--add-label ci: macos' '$STUB_LOG' && ! grep -q -- '--remove-label ci: macos' '$STUB_LOG' && grep -q 'preMergeStatus tests macOS passed on abc123' '$T/out' && grep -q 'DRY_MERGE' '$T/out'"

# F3: when the macOS status already passed, the wait still reads the head while Linux checks are pending, so a head
# push during the Linux poll that reports the failure ends as exit 6 for the moved head instead of a CI failure from
# the old head's checks. The stub moves the head on the second post-update checks poll, not after a fixed number of
# head reads, so extra head reads from timing or new code cannot make the head move before the macOS status is read.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MACOS_COUNTER="$T/macos-count" STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_PENDING=1 STUB_CHECKS_AFTER_UPDATE_FAIL_FROM=2 STUB_HEAD_MOVE_ON_UPDATE_CHECKS=2 STUB_HEAD_MOVED_TO=def456 run)
ok "F3: moved head while waiting for Linux after the macOS status passed exits 6, not CI failed" "[ $rc = 6 ] && grep -q \"head moved after preMergeStatus tests macOS passed on abc123 (now def456)\" '$T/out' && ! grep -q 'CI failed' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'DRY_MERGE' '$T/out'"
rm -f "$T/macos-count"

# Finding A: an early macOS pass on the head is read again once both sides finished. A later failure on the same commit
# while the Linux checks were still running must not merge and the message names the macOS side.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MACOS_FAIL_AFTER_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_PENDING=2 run)
ok "A: early macOS pass then failure on the same head while Linux runs exits 2, names the macOS side and does not merge" "[ $rc = 2 ] && grep -q 'preMergeStatus tests macOS failed on abc123 before merging' '$T/out' && ! grep -q 'DRY_MERGE' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && ! grep -q -- '--add-label ci: macos' '$STUB_LOG' && [ \"\$(cat '$T/macos-count')\" -ge 2 ]"

unset STUB_MACOS_STATUS STUB_MACOS_STATUS_SHA STUB_MACOS_CONTEXT STUB_MACOS_PENDING_READS STUB_MACOS_NONE_READS STUB_MACOS_COUNTER STUB_MACOS_MOVE_HEAD STUB_MACOS_MOVE_AFTER STUB_MACOS_AGE_LOCK_AT STUB_MACOS_LOCK_SEEN STUB_MACOS_LOCK_SEEN_AT STUB_MACOS_AGE_CLAIM_LOCK_AT STUB_MACOS_CLAIM_LOCK_SEEN STUB_MACOS_CLAIM_LOCK_SEEN_AT STUB_MACOS_TARGET_URL STUB_MACOS_URL_AFTER_READS STUB_MACOS_URL_SWITCH_AFTER STUB_MACOS_REPLACEMENT_URL STUB_RUN_STATE STUB_RUN_STATE_FAIL STUB_LABELS_PRE STUB_REVIEW_HEAD STUB_MERGEABLE STUB_MERGEABLE_COUNTER STUB_MERGEABLE_UNSTABLE_READS STUB_MERGEABLE_UNSTABLE_FROM STUB_CHECKS_UPDATE_MARKER STUB_CHECKS_AFTER_UPDATE_PENDING STUB_CHECKS_AFTER_UPDATE_FAIL_FROM STUB_HEAD_MOVE_ON_UPDATE_CHECKS STUB_CANCEL_FAIL

echo "--- DEV-862: review thread polling during the gated merge wait"
cat > "$T/d862-updated.sh" <<EOS
#!/bin/bash
: > "$T/d862-updated"
EOS
chmod +x "$T/d862-updated.sh"
# 1. The interval helper reads at 180, 360 and 540 seconds and never between, recording THREAD_POLL_LAST on a due
#    check, and an invalid factory override falls back to 180 seconds.
interval_out=$(bash -c '
  . "$1/bin/merge-verify.sh"
  T_NOW=0
  now_epoch() { echo "$T_NOW"; }
  FACTORY_THREAD_POLL_SECONDS=180
  thread_poll_start
  due=""
  t=0
  while [ "$t" -le 600 ]; do
    T_NOW=$t
    if thread_poll_due; then due="$due $t"; fi
    t=$((t + 30))
  done
  echo "due:$due"
  FACTORY_THREAD_POLL_SECONDS=abc
  thread_poll_start
  echo "invalid:$THREAD_POLL_SECONDS"
  FACTORY_THREAD_POLL_SECONDS=-3
  thread_poll_start
  echo "negative:$THREAD_POLL_SECONDS"
  T_NOW=0
  FACTORY_THREAD_POLL_SECONDS=0
  thread_poll_start
  T_NOW=1
  echo "zero-last:$THREAD_POLL_LAST"
  T_NOW=5
  thread_poll_due && echo "zero-due"
' _ "$SF" 2>&1)
ok "interval helper reads at 180, 360 and 540 seconds and not between" "printf '%s\n' '$interval_out' | grep -qx 'due: 180 360 540'"
ok "an invalid or negative override falls back to 180 seconds" "printf '%s\n' '$interval_out' | grep -qx 'invalid:180' && printf '%s\n' '$interval_out' | grep -qx 'negative:180'"
ok "a zero override is accepted and reads every round" "printf '%s\n' '$interval_out' | grep -qx 'zero-last:0' && printf '%s\n' '$interval_out' | grep -qx 'zero-due'"

# 2. A thread opens while both sides are pending: exit 2, the message names the comment without merging, the macOS
#    run this merge started is cancelled once, and the locks are released with the claim still at stage merging.
pms_pol
fresh_claim
rm -f "$T/macos-count" "$T/d862-updated" "$T/d862-updated.count"
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 FACTORY_THREAD_POLL_SECONDS=0 \
  STUB_ON_UPDATE_BRANCH="$T/d862-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/d862-updated" STUB_CHECKS_AFTER_UPDATE_PENDING=10 \
  STUB_THREADS_OPEN_AFTER=1 STUB_THREAD_AUTHOR=alice STUB_THREAD_PATH=src/app.sh STUB_THREAD_LINE=42 \
  STUB_THREAD_URL='https://github.com/acme/test-app/pull/5#discussion_r4242' \
  STUB_MACOS_STATUS=pending STUB_MACOS_NONE_READS=1 STUB_MACOS_COUNTER="$T/macos-count" \
  STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' run)
ok "thread opens during the both-sides-pending wait: exit 2, names author, path, line and url, no merge" "[ $rc = 2 ] && grep -q 'unresolved review threads: 1: alice src/app.sh:42 https://github.com/acme/test-app/pull/5#discussion_r4242' '$T/out' && ! grep -q 'DRY_MERGE' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
ok "thread stop logs NEEDS HUMAN under the ticket" "grep -q 'NEEDS HUMAN: unresolved review threads: 1:' '$SF/logs/factory.jsonl'"
ok "thread stop cancels the macOS run this merge started once on the same head" "[ \"\$(wc -l < '$STUB_LOG.cancel' | tr -d ' ')\" = 1 ] && grep -qx '424242' '$STUB_LOG.cancel' && grep -q 'preMergeStatus tests macOS: cancelled run 424242 on abc123' '$T/out'"
ok "thread stop releases the PR, claim and merge-queue locks and leaves the claim at stage merging" "[ ! -d '$SF/state/locks/claim-test-app-ENG-1' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ] && [ ! -d '$SF/state/locks/merge-queue-test-app' ] && jq -e '.stage==\"merging\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"

# 3. The comment body and control characters never reach the output or the log; dashes become hyphens and the name is
#    capped.
pms_pol
fresh_claim
bad_author=$(printf 'bob\n\033bad\342\200\224name')
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 FACTORY_THREAD_POLL_SECONDS=0 STUB_THREADS_OPEN=1 \
  STUB_THREAD_AUTHOR="$bad_author" STUB_THREAD_PATH='src/app.sh' STUB_THREAD_LINE=7 \
  STUB_THREAD_BODY='SECRET_COMMENT_BODY_DO_NOT_PRINT' STUB_MACOS_STATUS=success run)
ok "thread stop prints a cleaned name with control characters stripped and dashes replaced" "[ $rc = 2 ] && grep -q '^unresolved review threads: 1: bobbad-name src/app.sh:7 ' '$T/out' && ! LC_ALL=C grep -q \"\$(printf '\\033')\" '$T/out' && ! LC_ALL=C grep -q \"\$(printf '\\342\\200\\224')\" '$T/out'"
ok "the comment body never reaches the output or the log" "! grep -q 'SECRET_COMMENT_BODY_DO_NOT_PRINT' '$T/out' && ! grep -q 'SECRET_COMMENT_BODY_DO_NOT_PRINT' '$SF/logs/factory.jsonl'"

# 4. The macOS run was already pending on arrival: exit 2 and no cancel call.
pms_pol
fresh_claim
rm -f "$T/macos-count"
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 FACTORY_THREAD_POLL_SECONDS=0 STUB_THREADS_OPEN=1 \
  STUB_MACOS_STATUS=pending STUB_MACOS_COUNTER="$T/macos-count" \
  STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' run)
ok "a macOS run already pending on arrival: thread stop exits 2 with no cancel call" "[ $rc = 2 ] && grep -q 'unresolved review threads: 1:' '$T/out' && [ ! -s '$STUB_LOG.cancel' ]"

# 5. The status names a different run than the recorded one: exit 2 and no cancel call.
pms_pol
fresh_claim
rm -f "$T/macos-count"
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 FACTORY_THREAD_POLL_SECONDS=0 \
  STUB_THREADS_OPEN_AFTER=1 STUB_MACOS_STATUS=pending STUB_MACOS_NONE_READS=1 STUB_MACOS_COUNTER="$T/macos-count" \
  STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' \
  STUB_MACOS_URL_SWITCH_AFTER=2 STUB_MACOS_REPLACEMENT_URL='https://github.com/acme/test-app/actions/runs/777777' run)
ok "a replacement run behind the status is never cancelled as this merge's own" "[ $rc = 2 ] && grep -q 'unresolved review threads: 1:' '$T/out' && [ ! -s '$STUB_LOG.cancel' ] && grep -q 'run 777777 .* is not the run 424242 this merge started, leaving it alone' '$T/out'"

# 6. The macOS side already passed and only Linux is pending: exit 2 and no cancel call.
pms_pol
fresh_claim
rm -f "$T/d862-updated" "$T/d862-updated.count"
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 FACTORY_THREAD_POLL_SECONDS=0 STUB_THREADS_OPEN=1 \
  STUB_ON_UPDATE_BRANCH="$T/d862-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/d862-updated" STUB_CHECKS_AFTER_UPDATE_PENDING=10 \
  STUB_MACOS_STATUS=success run)
ok "macOS already passed with only Linux pending: thread stop exits 2 and makes no cancel call" "[ $rc = 2 ] && grep -q 'unresolved review threads: 1:' '$T/out' && [ ! -s '$STUB_LOG.cancel' ]"

# 7. The head moves in the same round as a new thread: exit 6 wins and no cancel call is made.
pms_pol
fresh_claim
rm -f "$T/macos-count"
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 FACTORY_THREAD_POLL_SECONDS=0 STUB_THREADS_OPEN=1 \
  STUB_THREADS_MOVE_HEAD_ON=1 STUB_THREADS_MOVED_TO=def456 \
  STUB_MACOS_STATUS=pending STUB_MACOS_NONE_READS=1 STUB_MACOS_COUNTER="$T/macos-count" \
  STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' run)
ok "a head move in the same round as a new thread exits 6 and never cancels the run" "[ $rc = 6 ] && grep -q 'head moved from abc123 to def456 while waiting for tests macOS' '$T/out' && ! grep -q 'unresolved review threads' '$T/out' && [ ! -s '$STUB_LOG.cancel' ]"

# 8. A failed read and a malformed answer do not stop the wait: one output and log line per failed read and the merge
#    completes.
pms_pol
fresh_claim
rm -f "$T/macos-count"
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 FACTORY_THREAD_POLL_SECONDS=0 STUB_THREADS_FAIL_ON=1 STUB_THREADS_MALFORMED_ON=2 \
  STUB_MACOS_STATUS=success STUB_MACOS_PENDING_READS=3 STUB_MACOS_COUNTER="$T/macos-count" run)
ok "a failed list read and a malformed answer keep the wait going and the merge completes" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && ! grep -q 'NEEDS HUMAN' '$T/out'"
ok "each failed or malformed list read logs one output line and one log line" "[ \$(grep -c 'could not read the review threads of PR 5 while waiting, still waiting' '$T/out') = 2 ] && [ \$(grep -c 'could not read the review threads of PR 5 while waiting, still waiting' '$SF/logs/factory.jsonl') = 2 ]"

# 9. Every list read fails and the final count read reports one thread: no merge, exit 2 from verify_common.
pms_pol
fresh_claim
rm -f "$T/macos-count"
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 FACTORY_THREAD_POLL_SECONDS=0 STUB_THREADS_FAIL_ALWAYS=1 \
  STUB_UNRESOLVED_THREADS=1 STUB_UNRESOLVED_AFTER_COUNT=2 \
  STUB_MACOS_STATUS=success STUB_MACOS_PENDING_READS=2 STUB_MACOS_COUNTER="$T/macos-count" run)
ok "all list reads failing still leaves the final check to block with exit 2" "[ $rc = 2 ] && grep -q 'unresolved review threads: 1' '$T/out' && ! grep -q 'DRY_MERGE' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
ok "the wait logged its failed list reads before the final check blocked" "grep -q 'could not read the review threads of PR 5 while waiting, still waiting' '$SF/logs/factory.jsonl'"

# 10. No preMergeStatus: no list query is made even with a zero poll interval.
set_repo_pol '.enabled=true | .merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | del(.repositories["Test App"].preMergeStatus, .repositories["Test App"].preMergeStatusLabel, .repositories["Test App"].preMergeStatusWaitMinutes)'
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 FACTORY_THREAD_POLL_SECONDS=0 run)
ok "without preMergeStatus no review thread list query is made" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && ! grep -q 'pageInfo{hasNextPage endCursor}' '$STUB_LOG' && ! grep -q 'could not read the review threads' '$SF/logs/factory.jsonl'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
