#!/bin/bash
# shellcheck disable=SC2034,SC2154
# tests/merge-gate-suite.sh [REPO_DIR]
# Parking, per-repository policy, change requests and label reads.
# Stubbed suite for bin/merge.sh; uses the shared stubs and fixture in tests/merge-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/merge-lib.sh"


# DEV-658: a start killed before it recorded its dispatch leaves a live mark, so merge.sh stops without touching the claim.
WT_MARK="$HOME/orca/workspaces/test-app/eng-1-wt"
mkdir -p "$WT_MARK"
jq --arg w "$WT_MARK" '.startInProgress={stage:"fix",worktree:$w,at:"2026-12-25T17:00:00Z",by:"run-ENG-1-1"}' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/eng1-mark.json" && mv "$T/eng1-mark.json" "$SF/state/claims/test-app/ENG-1/state.json"
cp "$SF/state/claims/test-app/ENG-1/state.json" "$T/eng1-mark.before"
rc=$(STUB_WORKER_LIST="$(jq -nc --arg w "$WT_MARK" '{ok:true,result:{workers:[{workspace:$w,liveness:"live",dispatchId:"disp-mark-1",terminalState:"active"}],scope:{source:"all"},nextCursor:null}}')" run)
ok "a live mark: merge.sh exits 8 and does not touch the claim" "[ $rc = 8 ] && cmp -s '$SF/state/claims/test-app/ENG-1/state.json' '$T/eng1-mark.before'"
ok "a live mark: no merge call is made and the stop is logged" "[ ! -e '$STUB_LOG.merge' ] && grep -q 'start in progress (live dispatch disp-mark-1 for stage fix); not touching the claim' '$SF/logs/factory.jsonl'"
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$SF/state/claims/test-app/ENG-1/state.json"

rc=$(STUB_IS_DRAFT=true STUB_NOREVIEW=1 GH_TRY_FAST=1 run)
ok "draftDuringQa off: a draft pull request is not refused and reaches the normal review gate" "[ $rc = 2 ] && grep -q 'no factory review comment' '$T/out' && ! grep -q 'still a draft' '$T/out'"
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$SF/state/claims/test-app/ENG-1/state.json"
jq '.repositories["Test App"].draftDuringQa=true' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
rc=$(STUB_IS_DRAFT=true DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 run)
ok "draft pull request: merge.sh refuses with exit 2 and says it is a draft" "[ $rc = 2 ] && grep -q 'PR 5 is still a draft' '$T/out'"
ok "draft pull request: no CI wait, no macOS label or status, no awaiting label and no merge" "! grep -q 'statusCheckRollup' '$STUB_LOG' && ! grep -q -- '--add-label' '$STUB_LOG' && ! grep -q '/commits/abc123/status' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'DRY_MERGE' '$T/out'"
rc=$(STUB_IS_DRAFT_FAIL=1 GH_TRY_FAST=1 DRY_MERGE=1 STUB_APPROVED=1 run)
ok "unreadable draft status: merge.sh stops with exit 6 and says it could not tell" "[ $rc = 6 ] && grep -q 'cannot tell whether PR 5 is a draft' '$T/out'"
ok "unreadable draft status: no CI wait, macOS label or status, awaiting label or merge" "! grep -q 'statusCheckRollup' '$STUB_LOG' && ! grep -q -- '--add-label' '$STUB_LOG' && ! grep -q '/commits/abc123/status' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'DRY_MERGE' '$T/out'"
jq 'del(.repositories["Test App"].draftDuringQa)' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"

rc=$(STUB_NOREVIEW=1 run)
ok "no factory review comment: still fails (needs human)" "[ $rc = 2 ] && grep -q 'no factory review comment' '$T/out'"
ok "bot merging off, no review: the failure is the review, not the policy" "! grep -q 'policy forbids merge' '$T/out'"
ok "no merge call was made" "[ ! -e '$STUB_LOG.merge' ]"
rc=$(GH_TRY_FAST=1 STUB_COMMENTS_FAIL=1 run)
ok "comments API failure: exit 6 (retry next sweep), not NEEDS HUMAN" "[ $rc = 6 ] && grep -q 'api error, will retry on next sweep' '$T/out' && ! grep -q 'NEEDS HUMAN' '$T/out'"
ok "no merge call was made on an api error" "[ ! -e '$STUB_LOG.merge' ]"
ok "the claim stage is kept (not released) so the next sweep retries" "[ \"\$(jq -r .stage '$SF/state/claims/test-app/ENG-1/state.json')\" = review ]"
rc=$(run)
ok "bot merging off, green and reviewed: parks as ready, exit 5, no merge" "[ $rc = 5 ] && grep -q 'awaiting approval' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
ok "it tells the owner to merge it by hand (not to approve a bot merge)" "grep -q 'ready for the owner to merge' '$STUB_LOG' && ! grep -q 'policy forbids' '$T/out'"
ok "a behind manual-merge comment says the branch must be updated from main before merging" "grep -q 'The branch is behind main and the branch rule requires it to be up to date, so update it from main before merging' '$STUB_LOG'"
ok "the claim is parked at awaiting-approval" "[ \"\$(jq -r .stage '$SF/state/claims/test-app/ENG-1/state.json')\" = awaiting-approval ]"
ok "no merge-queue entry is left behind after the approval stop" "[ ! -e '$SF/state/merge-queue/test-app-5.json' ]"
ok "Linear asks for manual merge only" "grep -q 'linear comment add .*ready for manual merge' '$STUB_LOG' && ! grep -E 'linear comment add .*merge-approved|linear comment add .*/merge' '$STUB_LOG'"
export STUB_APPROVED=1
ok "approval signal exists" "'$SF/bin/approval.sh' ENG-1 5 | grep -q merge-approved"
rc=$(run)
ok "approval cannot unpark a manual PR" "[ $rc = 5 ] && ! grep -q 'pr update-branch' '$STUB_LOG' && jq -e '.stage==\"awaiting-approval\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"
ok "sweep ignores approval for manual PR" "'$SF/bin/approvals.sh' --dry | grep -q 'waiting for manual merge ENG-1'"
jq '.merge.mode="auto"' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
rc=$(run)
ok "auto mode cannot override manual policy" "[ $rc = 5 ] && ! grep -q 'pr update-branch' '$STUB_LOG'"
unset STUB_APPROVED
jq '.merge.allowBotMerge=true | .merge.mode="onApproval"' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$SF/state/claims/test-app/ENG-1/state.json"
rc=$(run)
ok "bot merging on: same stop, but asks for the owner's merge approval" "[ $rc = 5 ] && grep -q 'waiting for the owner' '$STUB_LOG' && ! grep -q 'ready for the owner to merge' '$STUB_LOG'"
echo "--- per-repository allowBotMerge"
cp "$SF/intake-policy.json" "$T/policy.before-repo-allow"

# missing repository value follows the global switch
set_repo_pol 'del(.repositories["Test App"].allowBotMerge) | .merge.allowBotMerge=true | .merge.mode="onApproval"'
fresh_claim
rc=$(run)
ok "repository allowBotMerge missing, global true: follows global and asks for owner approval" "[ $rc = 5 ] && grep -q 'waiting for the owner' '$STUB_LOG' && ! grep -q 'ready for the owner to merge' '$STUB_LOG' && ! grep -q 'pr update-branch' '$STUB_LOG'"
set_repo_pol '.merge.allowBotMerge=false'
fresh_claim
rc=$(STUB_APPROVED=1 run)
ok "repository allowBotMerge missing, global false: follows global and parks as manual, no merge" "[ $rc = 5 ] && grep -q 'ready for the owner to merge' '$STUB_LOG' && ! grep -q 'pr update-branch' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ]"

# true with global true: approved PR merges
set_repo_pol '.merge.allowBotMerge=true | .merge.mode="onApproval" | .repositories["Test App"].allowBotMerge=true'
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 run)
ok "repository allowBotMerge true with global true: approved PR reaches the merge step" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && grep -q 'pr update-branch' '$STUB_LOG'"
ok "no merge-queue entry is left behind after a DRY_MERGE run" "[ ! -e '$SF/state/merge-queue/test-app-5.json' ]"

# false with global true: builds, reviews and readies the PR, then stops for manual merge
set_repo_pol '.merge.allowBotMerge=true | .merge.mode="onApproval" | .repositories["Test App"].allowBotMerge=false'
fresh_claim
rc=$(run)
ok "repository allowBotMerge false with global true: exit 5, awaiting-approval, no update-branch, no merge" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null && ! grep -q 'pr update-branch' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ]"
ok "forbidden repository comment keeps the manual phrases and names the repository setting" "grep -q 'ready for the owner to merge' '$STUB_LOG' && grep -q 'allowBotMerge is false for this repository' '$STUB_LOG' && grep -q 'linear comment add .*ready for manual merge' '$STUB_LOG'"
ok "forbidden repository behind comment warns the branch must be updated before merging" "grep -q 'The branch is behind main and the branch rule requires it to be up to date, so update it from main before merging' '$STUB_LOG'"
fresh_claim
rc=$(GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean STUB_BRANCH_TIP=basetip000 STUB_OLD_MB=basetip000 run)
ok "an up to date manual-merge comment says ready without a behind warning" "[ $rc = 5 ] && grep -q 'ready for the owner to merge' '$STUB_LOG' && ! grep -q 'The branch is behind main' '$STUB_LOG'"

# global false with repository true: still manual, no merge
set_repo_pol '.merge.allowBotMerge=false | .merge.mode="onApproval" | .repositories["Test App"].allowBotMerge=true'
fresh_claim
rc=$(STUB_APPROVED=1 run)
ok "global allowBotMerge false with repository true: still manual, no merge" "[ $rc = 5 ] && grep -q 'ready for the owner to merge' '$STUB_LOG' && ! grep -q 'pr update-branch' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ]"
ok "global allowBotMerge false behind comment warns the branch must be updated before merging" "grep -q 'The branch is behind main and the branch rule requires it to be up to date, so update it from main before merging' '$STUB_LOG'"

# invalid repository values: no merge
for badval in '"true"' 1 null; do
  set_repo_pol ".merge.allowBotMerge=true | .merge.mode=\"onApproval\" | .repositories[\"Test App\"].allowBotMerge=$badval"
  fresh_claim
  rc=$(STUB_APPROVED=1 run)
  ok "invalid repository allowBotMerge ($badval): no merge, parks as manual" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'pr update-branch' '$STUB_LOG'"
done

# approval signals do not override a forbidden repository
set_repo_pol '.merge.allowBotMerge=true | .merge.mode="onApproval" | .repositories["Test App"].allowBotMerge=false'
fresh_claim
rc=$(STUB_APPROVED=1 run)
ok "approval in a forbidden repository does not unpark or merge" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null && ! grep -q 'pr update-branch' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ]"
ok "approvals sweep reports waiting for manual merge in a forbidden repository" "'$SF/bin/approvals.sh' --dry | grep -q 'waiting for manual merge ENG-1'"
set_repo_pol '.merge.allowBotMerge=true | .merge.mode="auto" | .repositories["Test App"].allowBotMerge=false'
fresh_claim
export STUB_TICKET_LABELS=auto-merge-ok
rc=$(STUB_APPROVED=1 run)
unset STUB_TICKET_LABELS
ok "auto mode with the ticket label auto-merge-ok cannot override a forbidden repository" "[ $rc = 5 ] && grep -q 'merge mode for ENG-1: auto' '$T/out' && ! grep -q 'pr update-branch' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ]"

# policy change while waiting: (a) parked with merging allowed, then set to false before approval
set_repo_pol '.merge.allowBotMerge=true | .merge.mode="onApproval" | .repositories["Test App"].allowBotMerge=true'
fresh_claim
rc=$(run)
ok "policy change test: parks with owner approval allowed" "[ $rc = 5 ] && grep -q 'waiting for the owner' '$STUB_LOG' && jq -e '.stage==\"awaiting-approval\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"
set_repo_pol '.repositories["Test App"].allowBotMerge=false'
ok "policy change during the wait: approvals sweep reports waiting for manual merge" "'$SF/bin/approvals.sh' --dry | grep -q 'waiting for manual merge ENG-1'"
rc=$(STUB_APPROVED=1 run)
ok "policy change during the wait: approved rerun does not merge" "[ $rc = 5 ] && ! grep -q 'pr update-branch' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ]"

# policy change while waiting: (b) flipped to false after update-branch, before the final verify_common
set_repo_pol '.merge.allowBotMerge=true | .merge.mode="onApproval" | .repositories["Test App"].allowBotMerge=true'
cat > "$T/flip-repo-merge.sh" <<'EOS'
#!/bin/bash
P="$HOME/.orca/software-factory/intake-policy.json"
jq '.repositories["Test App"].allowBotMerge=false' "$P" > "$P.tmp" && mv "$P.tmp" "$P"
EOS
chmod +x "$T/flip-repo-merge.sh"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 STUB_ON_UPDATE_BRANCH="$T/flip-repo-merge.sh" run)
ok "policy flip after update-branch stops the merge at the final check" "[ $rc = 2 ] && grep -q 'policy forbids merge' '$T/out' && ! grep -q 'DRY_MERGE' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
ok "the final check ran after update-branch and saw the repository false" "grep -q 'pr update-branch' '$STUB_LOG' && jq -e '.repositories[\"Test App\"].allowBotMerge==false' '$SF/intake-policy.json' >/dev/null"
cp "$T/policy.before-repo-allow" "$SF/intake-policy.json"

echo "--- no-changes-requested: a standing changes-requested review blocks like an unresolved thread"
streset() { echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$SF/state/claims/test-app/ENG-1/state.json"; unset STUB_APPROVED; rm -f "$STUB_HEAD_FILE"; }
streset
rc=$(STUB_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED","submitted_at":"2026-01-01T00:00:00Z"}]' run)
ok "(a) changes requested blocks with exit 2, names the reviewer and does not merge" "[ $rc = 2 ] && grep -q 'changes requested by alice' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
streset
rc=$(STUB_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED","submitted_at":"2026-01-01T00:00:00Z"},{"login":"alice","state":"APPROVED","submitted_at":"2026-01-02T00:00:00Z"}]' run)
ok "(b) changes requested then approved by the same reviewer passes the check" "[ $rc = 5 ] && ! grep -q 'changes requested by' '$T/out' && grep -q 'awaiting approval for PR 5' '$T/out'"
streset
rc=$(STUB_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED","submitted_at":"2026-01-01T00:00:00Z"},{"login":"alice","state":"DISMISSED","submitted_at":"2026-01-02T00:00:00Z"}]' run)
ok "(c) changes requested then dismissed passes the check" "[ $rc = 5 ] && ! grep -q 'changes requested by' '$T/out' && grep -q 'awaiting approval for PR 5' '$T/out'"
streset
rc=$(GH_TRY_FAST=1 STUB_REVIEWS_FAIL=1 run)
ok "(d) reviews read error gives exit 6, an API error message and no merge" "[ $rc = 6 ] && grep -q 'api error, will retry on next sweep' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
streset
rc=$(STUB_WHOAMI=alice STUB_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED","submitted_at":"2026-01-01T00:00:00Z"}]' run)
ok "the factory account's own changes-requested review is ignored" "[ $rc = 5 ] && ! grep -q 'changes requested by' '$T/out' && grep -q 'awaiting approval for PR 5' '$T/out'"
unset STUB_WHOAMI
echo "--- item 1 (round 9): a transient CI-check-read failure (a real gh outage, not a GitLab pipeline-with-no-jobs) must not stop the sweep at once"
echo "    on main, an unreadable check only waits for the next round; GitHub never took the round-8 'stop at once' path, and still must not"
jq '.merge.allowBotMerge=true | .merge.mode="onApproval"' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$SF/state/claims/test-app/ENG-1/state.json"
export STUB_CI_FAIL_COUNTER="$T/ci_fail_count"; rm -f "$STUB_CI_FAIL_COUNTER"
rc=$(GH_TRY_FAST=1 STUB_CI_FAIL_N=5 run)
ok "outage clears within the loop's own budget: merge.sh does not stop at once, and still parks as ready once CI reads clean" "[ $rc = 5 ] && grep -q 'awaiting approval' '$T/out' && ! grep -q 'NEEDS HUMAN' '$T/out'"
ok "at least 5 CI read attempts actually happened (the outage outlasted retry()'s own 4 tries, so wait_ci's own outer loop had to try again)" '[ "$(cat "$STUB_CI_FAIL_COUNTER")" -ge 5 ]'
unset STUB_CI_FAIL_N; rm -f "$STUB_CI_FAIL_COUNTER"

echo "--- F11: a failed, empty or malformed ticket label read is an API error, never no blocking label"
set_repo_pol '.enabled=true | .merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | del(.repositories["Test App"].preMergeStatus, .repositories["Test App"].preMergeStatusLabel) | .repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=2'
export STUB_APPROVED=1
fresh_claim
rc=$(GH_TRY_FAST=1 STUB_TICKET_FAIL=1 run)
ok "failed label read is an API error (exit 6), never no blocking label and never merges" "[ $rc = 6 ] && grep -q 'could not read the labels of ENG-1 from Linear' '$T/out' && ! grep -q 'blocking label' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
fresh_claim
rc=$(GH_TRY_FAST=1 STUB_TICKET_RAW_SET=1 STUB_TICKET_RAW='{"result":{"issue":{"identifier":"ENG-1"}}}' run)
ok "malformed label answer (missing labels) is an API error (exit 6), never no blocking label and never merges" "[ $rc = 6 ] && grep -q 'could not parse the labels of ENG-1 from Linear' '$T/out' && ! grep -q 'blocking label' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
fresh_claim
rc=$(GH_TRY_FAST=1 STUB_TICKET_RAW_SET=1 STUB_TICKET_RAW='' run)
ok "empty label answer is an API error (exit 6), never no blocking label and never merges" "[ $rc = 6 ] && grep -q 'labels of ENG-1 from Linear' '$T/out' && ! grep -q 'blocking label' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
fresh_claim
rc=$(GH_TRY_FAST=1 STUB_TICKET_LABELS=auto-merge-ok DRY_MERGE=1 run)
ok "readable labels with no blocking label pass and reach DRY_MERGE" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out'"
fresh_claim
rc=$(GH_TRY_FAST=1 STUB_TICKET_LABELS=needs-human run)
ok "a readable blocking label still fails as needs human (exit 2) and never merges" "[ $rc = 2 ] && grep -q 'blocking label on ENG-1' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
fresh_claim
rc=$(GH_TRY_FAST=1 STUB_TICKET_LABELS=security-review run)
ok "a label only containing security still fails as needs human (exit 2) and never merges" "[ $rc = 2 ] && grep -q 'blocking label on ENG-1' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
unset STUB_APPROVED

ok "merge.sh sources the shared bin/merge-verify.sh with verify_common and review_comment_ok" "grep -q 'merge-verify.sh' '$D/bin/merge.sh' && grep -q 'verify_common()' '$D/bin/merge-verify.sh' && grep -q 'review_comment_ok()' '$D/bin/merge-verify.sh'"

echo "--- DEV-907: a single merge voids its own early record, cancels another repository's testing trial, keeps a passed one"
set_repo_pol 'del(.merge.reviewWait) | .merge.allowBotMerge=true | .merge.mode="auto" | .repositories["Test App"].allowBotMerge=true | .repositories["Second App"]={forge:"github",github:"acme/second-app",slug:"second-app",baseBranch:"main",path:.repositories["Test App"].path,checksRe:"^(build|test)",requiredCheckCount:2} | .repositories["Third App"]={forge:"github",github:"acme/third-app",slug:"third-app",baseBranch:"main",path:.repositories["Test App"].path,checksRe:"^(build|test)",requiredCheckCount:2}'
early_record() { # SLUG STATE SHA BRANCH
  mkdir -p "$SF/state/early-batch"
  jq -nc --arg repo "acme/$1" --arg base main --arg bt "b000000000000000000000000000000000000001" --arg st "$2" --arg sha "$3" --arg br "$4" \
    '{repo:$repo,base:$base,baseTip:$bt,state:$st,branch:$br,sha:$sha,startedAt:"2026-01-01T00:00:00Z",considered:[{key:"ENG-1",pr:5,head:"cccccccccccccccccccccccccccccccccccccccc"}],members:[{key:"ENG-1",pr:5,head:"cccccccccccccccccccccccccccccccccccccccc"}]}' > "$SF/state/early-batch/$1.json"
}
merge_early_setup() {
  rm -rf "$SF/state/early-batch"; mkdir -p "$SF/state/early-batch/cancel"
  early_record test-app passed aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa factory/batch/early-test-app-own
  early_record second-app testing bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb factory/batch/early-second-app-trial
  early_record third-app passed cccccccccccccccccccccccccccccccccccccccc factory/batch/early-third-app-passed
  fresh_claim
}
export STUB_COMMIT_RUNS_JSON_SECOND='{"total_count":1,"workflow_runs":[{"id":77,"status":"in_progress"}]}'
merge_early_setup
rc=$(FACTORY_PROJECT="Test App" DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 run)
ok "single merge: the merge still reaches DRY_MERGE with early trials present" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out'"
ok "single merge: its own repository's record is voided and removed" "[ ! -f '$SF/state/early-batch/test-app.json' ] && [ -f '$SF/state/early-batch/cancel/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa.json' ]"
ok "single merge: another repository's testing trial is cancelled and its record kept for its tick" "[ -f '$SF/state/early-batch/cancel/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.json' ] && [ -f '$SF/state/early-batch/second-app.json' ] && grep -qx 77 '$STUB_LOG.cancel'"
ok "single merge: another repository's passed result is left alone" "[ -f '$SF/state/early-batch/third-app.json' ] && [ ! -f '$SF/state/early-batch/cancel/cccccccccccccccccccccccccccccccccccccccc.json' ]"
merge_early_setup
: > "$STUB_LOG.cancel"
rc=$(FACTORY_PROJECT="Test App" DRY_MERGE=1 STUB_APPROVED=1 STUB_CANCEL_FAIL=1 GH_TRY_FAST=1 run)
ok "single merge: a failed cancel call never blocks or fails the merge" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && grep -qx 77 '$STUB_LOG.cancel'"
ok "single merge: the cancel marker is still written when the cancel call failed" "[ -f '$SF/state/early-batch/cancel/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb.json' ]"
unset STUB_COMMIT_RUNS_JSON_SECOND
rm -rf "$SF/state/early-batch"
set_repo_pol 'del(.repositories["Second App"], .repositories["Third App"])'

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
