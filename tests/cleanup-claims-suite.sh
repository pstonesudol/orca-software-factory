#!/bin/bash
# shellcheck disable=SC2034,SC2154
# tests/cleanup-claims-suite.sh [REPO_DIR]
# Closing finished claims.
# Stubbed suite for bin/cleanup.sh; uses the shared stubs and fixture in tests/cleanup-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/cleanup-lib.sh"

jq '.enabled=true' "$SF/intake-policy.json" > "$SF/intake-policy.json.tmp" && mv "$SF/intake-policy.json.tmp" "$SF/intake-policy.json"
echo "--- DEV-659: cleanup closes a finished ticket's claim"
export GH_TRY_FAST=1

reset_fixtures
make_ws dev-701-canceled DEV-701 || exit 2
set_claim DEV-701 dev
set_ticket DEV-701 Canceled
run_cleanup_659
ok "Canceled ticket: claim released and clean workspace removed in the same sweep" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-701 (ticket Canceled)$' && printf '%s\n' '$out' | grep -q '^removed dev-701-canceled (canceled-clean)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-701/state.json' >/dev/null && [ ! -e '$WORKSPACES/dev-701-canceled' ]"
ok "Canceled ticket: no Linear label, comment or status write" "! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG'"
ok "Canceled ticket: release logged one line and summary unchanged" "grep -q 'released claim: ticket Canceled (no label, comment or status change)' '$SF/logs/factory.jsonl' && printf '%s\n' '$out' | grep -q '^cleanup: removed 1 workspace(s), 0 scoring folder(s), held 0, failed 0$'"

reset_fixtures
make_ws dev-702-done DEV-702 || exit 2
set_claim DEV-702 dev
set_ticket DEV-702 Done
set_pr_list DEV-702 '[]'
run_cleanup_659
ok "Done ticket without a merged change request releases its claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-702 (ticket Done)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-702/state.json' >/dev/null"
ok "Done ticket's clean workspace is removed as released-clean after the claim release" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-702-done (released-clean)$' && [ ! -e '$WORKSPACES/dev-702-done' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-702"

reset_fixtures
set_claim DEV-703 dev
set_pr_number DEV-703 703
set_ticket DEV-703 Done
set_pr_view 703 merged
set_pr_list DEV-703 '[{"number":703,"state":"merged"}]'
run_cleanup_659
ok "Done plus merged at dev releases its claim without bin/finish.sh" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-703 (ticket Done)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-703/state.json' >/dev/null && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG' && ! jq -s -e 'any(.[]; .stage==\"finish\")' '$SF/logs/factory.jsonl' >/dev/null"

for pair in claimed:730 triage:731 architect:732 spec:733 dev:734 qa:735 review:737; do
  st=${pair%%:*}; n=${pair##*:}; key="DEV-$n"
  reset_fixtures
  set_claim "$key" "$st"
  set_ticket "$key" Done
  set_pr_merged "$key" "$n"
  set_pr_number "$key" "$n"
  run_cleanup_659
  ok "Done plus merged at $st releases its claim without bin/finish.sh" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim $key (ticket Done)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/$key/state.json' >/dev/null && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG' && ! jq -s -e 'any(.[]; .stage==\"finish\")' '$SF/logs/factory.jsonl' >/dev/null"
done

reset_fixtures
set_claim DEV-738 review
set_ticket DEV-738 Done
set_pr_number DEV-738 738
set_pr_list DEV-738 '[{"number":738,"state":"merged","headSha":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"}]'
set_pr_view 738 merged
jq '.reviewApproved=true | .reviewPostedHead="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"' "$SF/state/claims/test-app/DEV-738/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-738/state.json"
run_cleanup_659
ok "Done plus merged at review with a stale approval releases its claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-738 (ticket Done)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-738/state.json' >/dev/null && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG'"

reset_fixtures
set_claim DEV-704 awaiting-approval
set_pr_number DEV-704 704
set_ticket DEV-704 Done
: > "$STUB_CTRL/view/704.fail"
claim_before DEV-704
run_cleanup_659
ok "Done ticket whose change request read fails is kept fail-closed" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim DEV-704: cannot read change request #704 state$' && claim_same DEV-704"

for pair in ci-wait:750 pr-maintenance:751 merge-queue:752 merging:753 fix:759; do
  st=${pair%%:*}; n=${pair##*:}; key="DEV-$n"
  reset_fixtures
  set_claim_fresh "$key" "$st"
  set_ticket "$key" Done
  set_pr_merged "$key" "$n"
  claim_before "$key"
  run_cleanup_659
  ok "Done plus merged at $st within the stage limit is left to bin/recover.sh" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim $key: change request #$n is merged, leaving it to bin/recover.sh$' && claim_same '$key'"
done

reset_fixtures
set_claim DEV-762 ci-wait
set_ticket DEV-762 Done
set_pr_merged DEV-762 762
run_cleanup_659 --pending
ok "pending exits 0 for Done plus merged at ci-wait older than the stage limit" "[ $rc = 0 ] && [ -z '$out' ] && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG'"
run_cleanup_659
ok "Done plus merged at ci-wait older than the stage limit is released" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-762 (ticket Done)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-762/state.json' >/dev/null && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG'"

reset_fixtures
set_claim_fresh DEV-765 ci-wait
set_ticket DEV-765 Done
set_pr_merged DEV-765 765
RWU_PAST=$(( $(date -u +%s) - 600 ))
jq --argjson u "$RWU_PAST" '.reviewWaitUntil=$u' "$SF/state/claims/test-app/DEV-765/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-765/state.json"
run_cleanup_659
ok "Done plus merged at ci-wait with a past reviewWaitUntil is released" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-765 (ticket Done)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-765/state.json' >/dev/null && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG'"

reset_fixtures
set_claim_fresh DEV-767 ci-wait
set_ticket DEV-767 Done
set_pr_merged DEV-767 767
jq '.onHold=true' "$SF/state/claims/test-app/DEV-767/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-767/state.json"
run_cleanup_659
ok "Done plus merged at ci-wait on hold is released" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-767 (ticket Done)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-767/state.json' >/dev/null"

reset_fixtures
set_claim DEV-754 merging
set_ticket DEV-754 Done
: > "$STUB_CTRL/list/factory_DEV-754.json.fail"
claim_before DEV-754
run_cleanup_659
ok "merge stage whose change request list fails is kept fail-closed" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim DEV-754: cannot read change requests for factory/DEV-754$' && claim_same DEV-754"

reset_fixtures
set_claim DEV-760 awaiting-approval
set_ticket DEV-760 Done
set_pr_number DEV-760 760
set_pr_view 760 merged
claim_before DEV-760
run_cleanup_659
ok "Done plus merged at awaiting-approval is left to bin/approvals.sh" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim DEV-760: change request #760 is merged, leaving it to bin/approvals.sh$' && claim_same DEV-760"

reset_fixtures
set_claim_fresh DEV-761 review
set_ticket DEV-761 Done
HEAD761=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
jq --arg h "$HEAD761" '.reviewApproved=true | .reviewPostedHead=$h | .prNumber=761' "$SF/state/claims/test-app/DEV-761/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-761/state.json"
set_pr_list DEV-761 "[{\"number\":761,\"state\":\"merged\",\"headSha\":\"$HEAD761\"}]"
set_pr_view 761 merged
claim_before DEV-761
run_cleanup_659
ok "Done plus merged with a review approved for the current head within the stage limit is left to bin/recover.sh" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim DEV-761: change request #761 is merged, leaving it to bin/recover.sh$' && claim_same DEV-761"

reset_fixtures
set_claim DEV-764 review
set_ticket DEV-764 Done
HEAD764=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
jq --arg h "$HEAD764" '.reviewApproved=true | .reviewPostedHead=$h | .prNumber=764' "$SF/state/claims/test-app/DEV-764/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-764/state.json"
set_pr_list DEV-764 "[{\"number\":764,\"state\":\"merged\",\"headSha\":\"$HEAD764\"}]"
set_pr_view 764 merged
run_cleanup_659 --pending
ok "pending exits 0 for Done plus merged with an approved review older than the stage limit" "[ $rc = 0 ] && [ -z '$out' ] && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG'"
run_cleanup_659
ok "Done plus merged with an approved review older than the stage limit is released" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-764 (ticket Done)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-764/state.json' >/dev/null && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG'"

reset_fixtures
set_claim_fresh DEV-766 review
set_ticket DEV-766 Done
HEAD766=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
jq --arg h "$HEAD766" '.reviewApproved=true | .reviewPostedHead=$h | .prNumber=766' "$SF/state/claims/test-app/DEV-766/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-766/state.json"
set_pr_list DEV-766 "[{\"number\":766,\"state\":\"merged\",\"headSha\":\"$HEAD766\"}]"
set_pr_view 766 merged
RWU_PAST=$(( $(date -u +%s) - 600 ))
jq --argjson u "$RWU_PAST" '.reviewWaitUntil=$u' "$SF/state/claims/test-app/DEV-766/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-766/state.json"
run_cleanup_659
ok "Done plus merged with an approved review and a past reviewWaitUntil is released" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-766 (ticket Done)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-766/state.json' >/dev/null && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-763 dev disp-63
set_ticket DEV-763 Done
set_pr_merged DEV-763 763
set_worker_show disp-63 "$(worker_show_json working "$(date -u +%FT%TZ)")"
claim_before DEV-763
run_cleanup_659
ok "live worker on Done plus merged at dev keeps the claim silently before any Linear read" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-763 && ! printf '%s\n' '$out' | grep -q 'DEV-763' && ! grep -q '^orca linear issue' '$STUB_LOG' && ! grep -q '^orca orchestration worker-stop' '$STUB_LOG'"

for shape in fail null; do
  if [ "$shape" = fail ]; then key=DEV-705; else key=DEV-706; fi
  reset_fixtures
  set_claim "$key" dev
  if [ "$shape" = fail ]; then
    : > "$STUB_CTRL/linear/$key.fail"
  else
    printf '{"result":{"issue":{"state":null}}}\n' > "$STUB_CTRL/linear/$key.raw"
  fi
  claim_before "$key"
  run_cleanup_659
  ok "unreadable ticket state ($shape): kept fail-closed, unchanged, one logged kept line, exit 0" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim $key: cannot read Linear issue $key$' && claim_same '$key' && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG' && [ \$(grep -c 'kept claim: cannot read Linear issue $key' '$SF/logs/factory.jsonl') = 1 ]"
done

reset_fixtures
set_claim_worker DEV-707 dev disp-7
set_ticket DEV-707 Done
set_pr_list DEV-707 '[]'
set_worker_show disp-7 "$(worker_show_json working "$(date -u +%FT%TZ)")"
claim_before DEV-707
run_cleanup_659
ok "live working worker on a Done ticket keeps the claim silently with no stop call" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-707 && ! printf '%s\n' '$out' | grep -q 'DEV-707' && ! grep -q '^orca orchestration worker-stop --dispatch disp-7 ' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-708 dev disp-8
set_ticket DEV-708 Canceled
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-8.fail"
claim_before DEV-708
run_cleanup_659
ok "unreadable worker status on a Canceled ticket keeps the claim silently with no logged kept line" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-708 && ! printf '%s\n' '$out' | grep -q 'DEV-708' && ! grep -q '^orca orchestration worker-stop' '$STUB_LOG' && ! grep -q 'kept claim' '$SF/logs/factory.jsonl'"

reset_fixtures
set_claim_worker DEV-709 dev disp-9
set_ticket DEV-709 Canceled
set_worker_show disp-9 "$(worker_show_json settled "$(date -u +%FT%TZ)")"
run_cleanup_659
ok "settled worker on a Canceled ticket: claim released and terminal closed by claimctl release" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-709 (ticket Canceled)$' && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-9\"' '$SF/state/claims/test-app/DEV-709/state.json' >/dev/null && grep -q '^orca orchestration worker-release --dispatch disp-9 ' '$STUB_LOG' && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-710 dev disp-10
set_ticket DEV-710 Canceled
set_worker_show disp-10 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-710 disp-10 "$OLD_IDLE_EPOCH"
run_cleanup_659
OUT1=$out
ok "live idle worker past threshold on a Canceled ticket is stopped and claim kept on first sweep" "[ $rc = 0 ] && printf '%s\n' '$OUT1' | grep -q '^stopped worker disp-10 for DEV-710 ' && jq -e '.stage==\"dev\" and .stoppedDispatchId==\"disp-10\"' '$SF/state/claims/test-app/DEV-710/state.json' >/dev/null && grep -q '^orca orchestration worker-stop --dispatch disp-10 ' '$STUB_LOG'"
run_cleanup_659
ok "the next sweep releases the stopped worker's Canceled claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-710 (ticket Canceled)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-710/state.json' >/dev/null && ! grep -qE '^orca linear (label|comment|status set) ' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-711 dev disp-11
set_ticket DEV-711 Canceled
set_worker_show disp-11 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-711 disp-11 "$YOUNG_IDLE_EPOCH"
claim_before DEV-711
run_cleanup_659
ok "live idle worker inside the threshold is not stopped and keeps the claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim DEV-711: worker disp-11 is live$' && claim_same DEV-711 && ! grep -q '^orca orchestration worker-stop' '$STUB_LOG'"

reset_fixtures
set_claim DEV-712 dev
set_pr_number DEV-712 712
set_ticket DEV-712 Done
set_pr_view 712 open
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" acquire pr-712 suite-owner 90 || exit 2
claim_before DEV-712
run_cleanup_659
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" release pr-712 suite-owner
ok "live pr-<N> lock keeps a finished ticket's claim silently" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-712 && ! grep -q '^orca linear issue' '$STUB_LOG'"

reset_fixtures
set_claim DEV-713 dev
set_ticket DEV-713 Canceled
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" acquire merge-queue merge-DEV-713-pr5 90 || exit 2
claim_before DEV-713
run_cleanup_659
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" release merge-queue merge-DEV-713-pr5
ok "merge queue lock owned by the ticket keeps its claim silently" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-713 && ! grep -q '^orca linear issue' '$STUB_LOG'"

reset_fixtures
set_claim DEV-714 dev
set_ticket DEV-714 Canceled
RWU_FUT=$(( $(date -u +%s) + 600 ))
jq --argjson u "$RWU_FUT" '.reviewWaitUntil=$u' "$SF/state/claims/test-app/DEV-714/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-714/state.json"
claim_before DEV-714
run_cleanup_659
ok "future review wait keeps a finished ticket's claim silently" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-714 && ! grep -q '^orca linear issue' '$STUB_LOG'"

reset_fixtures
set_claim DEV-715 dev
set_ticket DEV-715 Canceled
claim_before DEV-715
: > "$SF/logs/factory.jsonl"
run_cleanup_659 --dry
ok "dry run reports the claim release and changes nothing" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^would release claim DEV-715 (ticket Canceled)$' && claim_same DEV-715 && ! grep -q '^orca worktree rm' '$STUB_LOG' && [ ! -s '$SF/logs/factory.jsonl' ]"

reset_fixtures
set_claim DEV-716 dev
set_ticket DEV-716 Canceled
FACTORY_PROJECT="Test App" "$SF/bin/claimctl.sh" lock DEV-716 || exit 2
claim_before DEV-716
run_cleanup_659
FACTORY_PROJECT="Test App" "$SF/bin/claimctl.sh" unlock DEV-716
ok "busy claim lock keeps the claim with one line and no changes" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^kept claim DEV-716: claim lock busy$' && claim_same DEV-716"

reset_fixtures
set_claim DEV-718 released
FACTORY_PROJECT="Test App" "$SF/bin/claimctl.sh" lock DEV-718 || exit 2
claim_before DEV-718
run_cleanup_659
FACTORY_PROJECT="Test App" "$SF/bin/claimctl.sh" unlock DEV-718
ok "busy claim lock on a released claim stays silent and changes nothing" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -q '^kept claim ' && printf '%s\n' '$out' | grep -q '^cleanup: removed 0 workspace(s), 0 scoring folder(s), held 0, failed 0$' && claim_same DEV-718"

reset_fixtures
set_claim DEV-717 dev
set_ticket DEV-717 Canceled
run_cleanup_659 --pending
ok "pending exits 0 for a due finished-claim release with no write call" "[ $rc = 0 ] && [ -z '$out' ] && ! grep -qE '^orca (worktree rm|linear (label|comment|status set)|orchestration worker-(stop|release))' '$STUB_LOG'"

reset_fixtures
set_claim DEV-773 dev
set_ticket DEV-773 Done
set_pr_merged DEV-773 773
set_pr_number DEV-773 773
run_cleanup_659 --pending
ok "pending exits 0 for Done plus merged at dev (release case)" "[ $rc = 0 ] && [ -z '$out' ] && ! grep -qE '^orca (worktree rm|linear (label|comment|status set)|orchestration worker-(stop|release))' '$STUB_LOG'"

reset_fixtures
set_claim DEV-774 review
set_ticket DEV-774 Done
set_pr_merged DEV-774 774
set_pr_number DEV-774 774
run_cleanup_659 --pending
ok "pending exits 0 for Done plus merged at an unapproved review (release case)" "[ $rc = 0 ] && [ -z '$out' ] && ! grep -qE '^orca (worktree rm|linear (label|comment|status set)|orchestration worker-(stop|release))' '$STUB_LOG'"

reset_fixtures
set_claim_fresh DEV-718 merging
set_ticket DEV-718 Done
set_pr_merged DEV-718 718
run_cleanup_659 --pending
ok "pending exits 1 for a Done ticket left to bin/recover.sh" "[ $rc = 1 ] && [ -z '$out' ]"

reset_fixtures
set_claim_worker DEV-719 dev disp-19
set_ticket DEV-719 Canceled
set_worker_show disp-19 "$(worker_show_json working "$(date -u +%FT%TZ)")"
run_cleanup_659 --pending
ok "pending exits 1 for a live worker on a finished ticket before any Linear read" "[ $rc = 1 ] && [ -z '$out' ] && ! grep -q '^orca linear issue' '$STUB_LOG' && ! grep -q '^orca orchestration worker-stop' '$STUB_LOG'"

reset_fixtures
set_claim DEV-720 dev
: > "$STUB_CTRL/linear/DEV-720.fail"
run_cleanup_659 --pending
ok "pending exits 1 (not 2) for an unreadable ticket state" "[ $rc = 1 ] && [ -z '$out' ]"

reset_fixtures
set_claim DEV-770 dev
: > "$STUB_CTRL/linear/DEV-770.fail"
: > "$STUB_LOG"
T0=$(date -u +%s)
out=$(env -u GH_TRY_FAST "$CLEANUP" --pending 2>&1); rc=$?
ELAPSED=$(( $(date -u +%s) - T0 ))
cat "$STUB_LOG" >> "$DEV659_LOG"
ok "pending failed Linear read is tried once without retry sleeps and counts as nothing due" "[ $rc = 1 ] && [ -z '$out' ] && [ $ELAPSED -lt 5 ] && [ \"\$(grep -c '^orca linear issue DEV-770 --json$' '$STUB_LOG')\" = 1 ]"

reset_fixtures
set_claim DEV-771 dev
set_ticket DEV-771 Done
RWU_FUT=$(( $(date -u +%s) + 600 ))
jq --argjson u "$RWU_FUT" '.reviewWaitUntil=$u' "$SF/state/claims/test-app/DEV-771/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-771/state.json"
: > "$STUB_CTRL/linear/DEV-771.fail"
claim_before DEV-771
run_cleanup_659
ok "local review-wait guard keeps a Done claim silently without any Linear read even when Linear fails" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-771 && ! grep -q '^orca linear issue DEV-771' '$STUB_LOG'"

reset_fixtures
set_claim DEV-772 dev
set_ticket DEV-772 Done
RWU_FUT=$(( $(date -u +%s) + 600 ))
jq --argjson u "$RWU_FUT" '.reviewWaitUntil=$u' "$SF/state/claims/test-app/DEV-772/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-772/state.json"
: > "$STUB_CTRL/linear/DEV-772.fail"
: > "$STUB_LOG"
out=$(env -u GH_TRY_FAST "$CLEANUP" --pending 2>&1); rc=$?
ok "pending local review-wait guard exits 1 without any Linear read" "[ $rc = 1 ] && [ -z '$out' ] && [ ! -s '$STUB_LOG' ]"

reset_fixtures
set_claim DEV-721 dev
set_ticket DEV-721 "In Progress"
claim_before DEV-721
run_cleanup_659
ok "an In Progress active claim prints no kept or released line and is unchanged" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-721 && ! printf '%s\n' '$out' | grep -q 'DEV-721'"

reset_fixtures
set_claim_worker DEV-723 dev disp-723
set_ticket DEV-723 "In Progress"
set_worker_show disp-723 "$(worker_show_json working "$(date -u +%FT%TZ)")"
claim_before DEV-723
run_cleanup_659
ok "an In Progress claim with a working worker prints no kept or released line and is unchanged" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-723 && ! printf '%s\n' '$out' | grep -q 'DEV-723' && ! grep -q '^orca linear issue DEV-723' '$STUB_LOG' && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"

reset_fixtures
set_claim_worker DEV-724 dev disp-724
set_ticket DEV-724 "In Progress"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-724.fail"
claim_before DEV-724
run_cleanup_659
ok "an In Progress claim with an unreadable worker prints no kept line, logs nothing and is unchanged" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-724 && ! printf '%s\n' '$out' | grep -q 'DEV-724' && ! grep -q 'kept claim' '$SF/logs/factory.jsonl' && ! grep -q '^orca linear issue DEV-724' '$STUB_LOG' && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"

reset_fixtures
set_claim DEV-725 dev
set_ticket DEV-725 "In Progress"
RWU_FUT=$(( $(date -u +%s) + 600 ))
jq --argjson u "$RWU_FUT" '.reviewWaitUntil=$u' "$SF/state/claims/test-app/DEV-725/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-725/state.json"
claim_before DEV-725
run_cleanup_659
ok "an In Progress claim with a future review wait prints no kept line and is unchanged" "[ $rc = 0 ] && ! printf '%s\n' '$out' | grep -qE '^(kept|released) claim ' && claim_same DEV-725 && ! printf '%s\n' '$out' | grep -q 'DEV-725' && ! grep -q '^orca linear issue DEV-725' '$STUB_LOG'"

reset_fixtures
set_claim DEV-722 dev
jq '.kind="idea"' "$SF/state/claims/test-app/DEV-722/state.json" > "$T/dev659.tmp" && mv "$T/dev659.tmp" "$SF/state/claims/test-app/DEV-722/state.json"
set_ticket DEV-722 Canceled
run_cleanup_659
ok "idea claim with a Canceled ticket is released with no status change" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^released claim DEV-722 (ticket Canceled)$' && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-722/state.json' >/dev/null && ! grep -q '^orca linear status set' '$STUB_LOG'"

reset_fixtures
set_claim DEV-780 dev
set_ticket DEV-780 Canceled
set_claim DEV-781 dev
set_ticket DEV-781 Canceled
cp "$SF/bin/claimctl.sh" "$SF/bin/claimctl.real"
cat > "$SF/bin/claimctl.sh" <<'EOS'
#!/bin/bash
if [ "$1" = release ] && [ "$2" = DEV-780 ]; then echo "simulated release failure" >&2; exit 1; fi
exec "$(dirname "$0")/claimctl.real" "$@"
EOS
chmod +x "$SF/bin/claimctl.sh"
run_cleanup_659
mv "$SF/bin/claimctl.real" "$SF/bin/claimctl.sh"
ok "failed claim release is printed and logged as failed, never as released" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^failed to release claim DEV-780 (ticket Canceled)$' && ! printf '%s\n' '$out' | grep -q 'released claim DEV-780' && jq -s -e 'any(.[]; .issue==\"DEV-780\" and (.result|contains(\"release failed\"))) and all(.[]; (.issue!=\"DEV-780\") or (.result|contains(\"released claim\")|not))' '$SF/logs/factory.jsonl' >/dev/null"
ok "failed claim release leaves that claim active and the sweep still releases the next claim" "jq -e '.stage==\"dev\"' '$SF/state/claims/test-app/DEV-780/state.json' >/dev/null && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/DEV-781/state.json' >/dev/null && printf '%s\n' '$out' | grep -q '^released claim DEV-781 (ticket Canceled)$'"


ok "no cleanup sweep in the new section writes a Linear label, comment or status" "! grep -qE '^orca linear (label|comment|status set)' '$DEV659_LOG'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
