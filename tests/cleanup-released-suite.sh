#!/bin/bash
# shellcheck disable=SC2034,SC2154
# tests/cleanup-released-suite.sh [REPO_DIR]
# Released, no-code and re-merged workspaces.
# Stubbed suite for bin/cleanup.sh; uses the shared stubs and fixture in tests/cleanup-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/cleanup-lib.sh"

jq '.enabled=true' "$SF/intake-policy.json" > "$SF/intake-policy.json.tmp" && mv "$SF/intake-policy.json.tmp" "$SF/intake-policy.json"
echo "--- DEV-646: released, no-code and re-merged workspaces"
reset_fixtures
make_ws dev-301-released DEV-301 || exit 2
set_claim DEV-301 released
set_pr_list DEV-301 '[]'
set_ticket DEV-301 "In Progress"
run_cleanup
ok "released claim with clean branch and no worker is removed as released-clean" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-301-released (released-clean)$' && [ ! -e '$WORKSPACES/dev-301-released' ] && printf '%s\n' '$out' | grep -q '^cleanup: removed 1 workspace(s), 0 scoring folder(s), held 0, failed 0$'"
ok "released-clean removal deletes branch factory/DEV-301" "! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-301"
ok "released-clean removal logs the removal line" "jq -es 'map(select(.stage==\"cleanup\" and .issue==\"DEV-301\" and (.result|contains(\"removed workspace dev-301-released (released-clean)\"))))|length==1' '$SF/logs/factory.jsonl' >/dev/null"

reset_fixtures
make_ws dev-302-nocode DEV-302 || exit 2
set_claim DEV-302 "done"
set_pr_list DEV-302 '[]'
set_ticket DEV-302 Done
run_cleanup
ok "done claim with Done ticket and no change request is removed as done-no-change-request" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-302-nocode (done-no-change-request)$' && [ ! -e '$WORKSPACES/dev-302-nocode' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-302"

reset_fixtures
make_ws dev-303-noclaim DEV-303 || exit 2
set_pr_list DEV-303 '[]'
set_ticket DEV-303 Done
[ ! -d "$SF/state/claims/test-app/DEV-303" ] || exit 2
run_cleanup
ok "Done ticket with no claim directory and no change request is removed as done-no-change-request" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-303-noclaim (done-no-change-request)$' && [ ! -e '$WORKSPACES/dev-303-noclaim' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-303"

reset_fixtures
make_ws dev-304-remerged DEV-304 || exit 2
BASE_304=$(git -C "$WORKSPACES/dev-304-remerged" rev-parse HEAD)
printf 'temporary\n' > "$WORKSPACES/dev-304-remerged/temp.txt"
git -C "$WORKSPACES/dev-304-remerged" add temp.txt
git -C "$WORKSPACES/dev-304-remerged" commit -qm "add temporary file"
rm "$WORKSPACES/dev-304-remerged/temp.txt"
git -C "$WORKSPACES/dev-304-remerged" add -A
git -C "$WORKSPACES/dev-304-remerged" commit -qm "remove temporary file"
set_claim DEV-304 "done"
set_pr_merged DEV-304 304 "$BASE_304"
run_cleanup
ok "re-merged workspace with an identical tree is removed as merged-identical" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-304-remerged (merged-identical)$' && [ ! -e '$WORKSPACES/dev-304-remerged' ]"
ok "merged-identical removal deletes branch factory/DEV-304 and counts 1" "! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-304 && printf '%s\n' '$out' | grep -q '^cleanup: removed 1 workspace(s), 0 scoring folder(s), held 0, failed 0$'"

reset_fixtures
make_ws dev-305-changed DEV-305 1 || exit 2
set_claim DEV-305 "done"
BASE_305=$(git -C "$WORKSPACES/dev-305-changed" rev-parse HEAD~1)
set_pr_merged DEV-305 305 "$BASE_305"
run_cleanup
ok "merged change request with a later commit that changes content is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-305-changed: workspace HEAD has 1 commit(s) not in merged change request #305$' && [ -d '$WORKSPACES/dev-305-changed' ] && [ -z \"\$(ls -A '$SF/backups' 2>/dev/null)\" ]"

reset_fixtures
make_ws dev-306-closed DEV-306 || exit 2
set_claim DEV-306 "done"
set_pr_list DEV-306 '[{"number":306,"state":"closed"}]'
set_ticket DEV-306 Done
run_cleanup
ok "done workspace with only a closed change request is held as no merged change request" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-306-closed: claim stage done but no merged change request for factory/DEV-306$' && [ -d '$WORKSPACES/dev-306-closed' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

reset_fixtures
make_ws dev-307-prnum DEV-307 || exit 2
set_claim DEV-307 "done"
jq '.prNumber=307' "$SF/state/claims/test-app/DEV-307/state.json" > "$T/claim307" && mv "$T/claim307" "$SF/state/claims/test-app/DEV-307/state.json"
set_pr_list DEV-307 '[]'
set_ticket DEV-307 Done
run_cleanup
ok "done workspace whose claim records a prNumber is held as no merged change request" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-307-prnum: claim stage done but no merged change request for factory/DEV-307$' && [ -d '$WORKSPACES/dev-307-prnum' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

dev646_remerged() { # NAME KEY
  local name=$1 key=$2 base
  reset_fixtures
  make_ws "$name" "$key" || return 1
  base=$(git -C "$WORKSPACES/$name" rev-parse HEAD) || return 1
  printf 'temporary\n' > "$WORKSPACES/$name/temp.txt" || return 1
  git -C "$WORKSPACES/$name" add temp.txt || return 1
  git -C "$WORKSPACES/$name" commit -qm "add temporary file" || return 1
  rm "$WORKSPACES/$name/temp.txt" || return 1
  git -C "$WORKSPACES/$name" add -A || return 1
  git -C "$WORKSPACES/$name" commit -qm "remove temporary file" || return 1
  set_claim "$key" "done"
  set_pr_merged "$key" "${key#DEV-}" "$base"
}

reset_fixtures
make_ws dev-401-planrel DEV-401 || exit 2
set_claim DEV-401 released
set_pr_list DEV-401 '[]'
set_ticket DEV-401 "In Progress"
printf 'DEV-401 plan\n' > "$WORKSPACES/dev-401-planrel/FACTORY_PLAN.md"
run_cleanup
BK_401=$(ls -d "$SF"/backups/workspace-* 2>/dev/null | head -1)
ok "released-clean removal ignores only an untracked root FACTORY_PLAN.md and backs it up" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-401-planrel (released-clean)$' && [ ! -e '$WORKSPACES/dev-401-planrel' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-401 && [ -n '$BK_401' ] && grep -qx 'DEV-401 plan' '$BK_401/FACTORY_PLAN.md'"

reset_fixtures
make_ws dev-402-plandone DEV-402 || exit 2
set_claim DEV-402 "done"
set_pr_list DEV-402 '[]'
set_ticket DEV-402 Done
printf 'DEV-402 plan\n' > "$WORKSPACES/dev-402-plandone/FACTORY_PLAN.md"
run_cleanup
BK_402=$(ls -d "$SF"/backups/workspace-* 2>/dev/null | head -1)
ok "done-no-change-request removal ignores the root plan file and backs it up" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-402-plandone (done-no-change-request)$' && [ ! -e '$WORKSPACES/dev-402-plandone' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-402 && [ -n '$BK_402' ] && grep -qx 'DEV-402 plan' '$BK_402/FACTORY_PLAN.md'"

reset_fixtures
make_ws dev-403-planplus DEV-403 || exit 2
set_claim DEV-403 released
set_pr_list DEV-403 '[]'
set_ticket DEV-403 "In Progress"
printf 'DEV-403 plan\n' > "$WORKSPACES/dev-403-planplus/FACTORY_PLAN.md"
printf 'other untracked\n' > "$WORKSPACES/dev-403-planplus/other.txt"
run_cleanup
ok "workspace with FACTORY_PLAN.md plus another untracked file is still held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-403-planplus: workspace has uncommitted or untracked files$' && [ -d '$WORKSPACES/dev-403-planplus' ] && [ -f '$WORKSPACES/dev-403-planplus/FACTORY_PLAN.md' ] && [ -z \"\$(ls -A '$SF/backups' 2>/dev/null)\" ] && ! printf '%s\n' '$out' | grep -q '^removed '"

dev646_remerged dev-404-idworker DEV-404 || exit 2
set_claim_worker DEV-404 "done" disp-404
set_worker_show disp-404 "$(worker_show_json working 2026-01-01T00:00:00Z)"
run_cleanup
ok "merged-identical with a running worker is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-404-idworker: worker is still running for DEV-404$' && [ -d '$WORKSPACES/dev-404-idworker' ] && git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-404 && ! printf '%s\n' '$out' | grep -q '^removed '"

dev646_remerged dev-405-idopen DEV-405 || exit 2
set_pr_list DEV-405 '[{"number":405,"state":"merged"},{"number":406,"state":"open"}]'
run_cleanup
ok "merged-identical with an open change request is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-405-idopen: open pull request on factory/DEV-405$' && [ -d '$WORKSPACES/dev-405-idopen' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

dev646_remerged dev-406-idbackupfail DEV-406 || exit 2
cp "$SF/bin/backup-worktree.sh" "$T/backup-dev646-id.real"
printf '#!/bin/bash\necho "backup-worktree: simulated failure" >&2\nexit 1\n' > "$SF/bin/backup-worktree.sh"
chmod +x "$SF/bin/backup-worktree.sh"
run_cleanup
cp "$T/backup-dev646-id.real" "$SF/bin/backup-worktree.sh"
chmod +x "$SF/bin/backup-worktree.sh"
ok "merged-identical is kept with a failed backup" "[ $rc = 1 ] && printf '%s\n' '$out' | grep -q '^failed dev-406-idbackupfail: backup failed' && [ -d '$WORKSPACES/dev-406-idbackupfail' ] && git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-406 && grep -q 'REMOVAL FAILED: backup failed' '$SF/logs/factory.jsonl'"

dev646_remerged dev-407-idworkerfail DEV-407 || exit 2
set_claim_worker DEV-407 "done" disp-407
mkdir -p "$STUB_CTRL/worker-show"
: > "$STUB_CTRL/worker-show/disp-407.fail"
run_cleanup
ok "merged-identical with unreadable worker status is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-407-idworkerfail: failed to read worker status for DEV-407$' && [ -d '$WORKSPACES/dev-407-idworkerfail' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

dev646_remerged dev-408-idviewfail DEV-408 || exit 2
printf 'fail\n' > "$STUB_CTRL/view/408.fail"
run_cleanup
ok "merged-identical with unreadable change request state is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-408-idviewfail: failed to read change request #408 state for factory/DEV-408$' && [ -d '$WORKSPACES/dev-408-idviewfail' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

dev646_remerged dev-409-idlistfail DEV-409 || exit 2
printf 'fail\n' > "$STUB_CTRL/list/factory_DEV-409.json.fail"
run_cleanup
ok "merged-identical with unreadable change request list is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-409-idlistfail: failed to read change requests for factory/DEV-409$' && [ -d '$WORKSPACES/dev-409-idlistfail' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

reset_fixtures
make_ws dev-410-mdoneworker DEV-410 || exit 2
HEAD_410=$(git -C "$WORKSPACES/dev-410-mdoneworker" rev-parse HEAD)
set_claim_worker DEV-410 "done" disp-410
set_pr_merged DEV-410 410 "$HEAD_410"
set_worker_show disp-410 "$(worker_show_json working 2026-01-01T00:00:00Z)"
run_cleanup
ok "merged-done still removes with a running worker" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-410-mdoneworker (merged-done)$' && [ ! -e '$WORKSPACES/dev-410-mdoneworker' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-410"

reset_fixtures
make_ws dev-411-mdoneworkerfail DEV-411 || exit 2
HEAD_411=$(git -C "$WORKSPACES/dev-411-mdoneworkerfail" rev-parse HEAD)
set_claim_worker DEV-411 "done" disp-411
set_pr_merged DEV-411 411 "$HEAD_411"
mkdir -p "$STUB_CTRL/worker-show"
: > "$STUB_CTRL/worker-show/disp-411.fail"
run_cleanup
ok "merged-done still removes with unreadable worker status" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-411-mdoneworkerfail (merged-done)$' && [ ! -e '$WORKSPACES/dev-411-mdoneworkerfail' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-411"

reset_fixtures
make_ws dev-412-stalearray DEV-412 || exit 2
set_claim DEV-412 released
set_pr_list DEV-412 '[]'
set_ticket DEV-412 "In Progress"
set_claim_worker DEV-412 released disp-412cur
jq '.staleDispatchIds=["disp-412stale"]' "$SF/state/claims/test-app/DEV-412/state.json" > "$T/state-dev646.json" && mv "$T/state-dev646.json" "$SF/state/claims/test-app/DEV-412/state.json"
set_worker_show disp-412stale "$(worker_show_json working 2026-01-01T00:00:00Z)"
run_cleanup
ok "released-clean with a live worker in staleDispatchIds is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-412-stalearray: worker is still running for DEV-412$' && [ -d '$WORKSPACES/dev-412-stalearray' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

reset_fixtures
make_ws dev-413-stalelegacy DEV-413 || exit 2
set_claim DEV-413 released
set_pr_list DEV-413 '[]'
set_ticket DEV-413 "In Progress"
set_claim_worker DEV-413 released disp-413cur
jq '.staleDispatchId="disp-413old"' "$SF/state/claims/test-app/DEV-413/state.json" > "$T/state-dev646.json" && mv "$T/state-dev646.json" "$SF/state/claims/test-app/DEV-413/state.json"
set_worker_show disp-413old "$(worker_show_json working 2026-01-01T00:00:00Z)"
run_cleanup
ok "released-clean with a live legacy staleDispatchId worker is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-413-stalelegacy: worker is still running for DEV-413$' && [ -d '$WORKSPACES/dev-413-stalelegacy' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

reset_fixtures
make_ws dev-414-stalefail DEV-414 || exit 2
set_claim DEV-414 released
set_pr_list DEV-414 '[]'
set_ticket DEV-414 "In Progress"
set_claim_worker DEV-414 released disp-414cur
jq '.staleDispatchIds=["disp-414stale"]' "$SF/state/claims/test-app/DEV-414/state.json" > "$T/state-dev646.json" && mv "$T/state-dev646.json" "$SF/state/claims/test-app/DEV-414/state.json"
mkdir -p "$STUB_CTRL/worker-show"
: > "$STUB_CTRL/worker-show/disp-414stale.fail"
run_cleanup
ok "released-clean with unreadable stale worker status is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-414-stalefail: failed to read worker status for DEV-414$' && [ -d '$WORKSPACES/dev-414-stalefail' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

reset_fixtures
make_ws dev-415-stalelegacyfail DEV-415 || exit 2
set_claim DEV-415 released
set_pr_list DEV-415 '[]'
set_ticket DEV-415 "In Progress"
set_claim_worker DEV-415 released disp-415cur
jq '.staleDispatchId="disp-415old"' "$SF/state/claims/test-app/DEV-415/state.json" > "$T/state-dev646.json" && mv "$T/state-dev646.json" "$SF/state/claims/test-app/DEV-415/state.json"
mkdir -p "$STUB_CTRL/worker-show"
: > "$STUB_CTRL/worker-show/disp-415old.fail"
run_cleanup
ok "released-clean with unreadable legacy stale worker status is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-415-stalelegacyfail: failed to read worker status for DEV-415$' && [ -d '$WORKSPACES/dev-415-stalelegacyfail' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

reset_fixtures
make_ws dev-416-stalesettled DEV-416 || exit 2
set_claim DEV-416 released
set_pr_list DEV-416 '[]'
set_ticket DEV-416 "In Progress"
set_claim_worker DEV-416 released disp-416cur
jq '.staleDispatchIds=["disp-416stale"]' "$SF/state/claims/test-app/DEV-416/state.json" > "$T/state-dev646.json" && mv "$T/state-dev646.json" "$SF/state/claims/test-app/DEV-416/state.json"
run_cleanup
ok "released-clean removes when recorded stale dispatch workers are settled" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-416-stalesettled (released-clean)$' && [ ! -e '$WORKSPACES/dev-416-stalesettled' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-416 && grep -q 'worker-show --dispatch disp-416stale' '$STUB_LOG'"

dev646_remerged dev-417-relid DEV-417 || exit 2
set_claim DEV-417 released
set_ticket DEV-417 "In Progress"
run_cleanup
ok "released claim with merged change request and identical tree is removed as merged-identical" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-417-relid (merged-identical)$' && [ ! -e '$WORKSPACES/dev-417-relid' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-417"

dev646_remerged dev-418-noclaimid DEV-418 || exit 2
rm -rf "$SF/state/claims/test-app/DEV-418"
run_cleanup
ok "claimless workspace with merged change request and identical tree is removed as merged-identical" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-418-noclaimid (merged-identical)$' && [ ! -e '$WORKSPACES/dev-418-noclaimid' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-418"

dev646_remerged dev-419-relidworker DEV-419 || exit 2
set_claim DEV-419 released
set_ticket DEV-419 "In Progress"
set_claim_worker DEV-419 released disp-419
set_worker_show disp-419 "$(worker_show_json working 2026-01-01T00:00:00Z)"
run_cleanup
ok "released merged-identical with a running worker is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-419-relidworker: worker is still running for DEV-419$' && [ -d '$WORKSPACES/dev-419-relidworker' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

dev646_remerged dev-420-noclaimviewfail DEV-420 || exit 2
rm -rf "$SF/state/claims/test-app/DEV-420"
printf 'fail\n' > "$STUB_CTRL/view/420.fail"
run_cleanup
ok "claimless merged-identical with unreadable change request state is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-420-noclaimviewfail: failed to read change request #420 state for factory/DEV-420$' && [ -d '$WORKSPACES/dev-420-noclaimviewfail' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

dev646_remerged dev-421-activeclaim DEV-421 || exit 2
set_claim DEV-421 review
run_cleanup
ok "active claim on any other stage always holds a merged-identical workspace" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-421-activeclaim: active claim (stage review)$' && [ -d '$WORKSPACES/dev-421-activeclaim' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

reset_fixtures
make_ws dev-422-noclaimchanged DEV-422 1 || exit 2
BASE_422=$(git -C "$WORKSPACES/dev-422-noclaimchanged" rev-parse HEAD~1)
set_pr_merged DEV-422 422 "$BASE_422"
run_cleanup
ok "claimless workspace whose later merged commit changes content is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-422-noclaimchanged: .*unmerged commit' && [ -d '$WORKSPACES/dev-422-noclaimchanged' ] && ! printf '%s\n' '$out' | grep -q '^removed '"


for kind in released "done"; do
  if [ "$kind" = released ]; then KN=321; else KN=341; fi

  num=$KN; key="DEV-$num"; name="dev-$num-unmerged"
  dev646_make "$kind" "$name" "$key" 1 || exit 2
  run_cleanup
  ok "$kind workspace with an extra commit and real changes is held with unmerged commits" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: .*unmerged commit' && [ -d '$WORKSPACES/$name' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 1)); key="DEV-$num"; name="dev-$num-modified"
  dev646_make "$kind" "$name" "$key" || exit 2
  printf 'modified\n' > "$WORKSPACES/$name/src/mod.txt"
  run_cleanup
  ok "$kind workspace with an uncommitted tracked file is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: workspace has uncommitted or untracked files$' && [ -d '$WORKSPACES/$name' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 2)); key="DEV-$num"; name="dev-$num-untracked"
  dev646_make "$kind" "$name" "$key" || exit 2
  printf 'untracked\n' > "$WORKSPACES/$name/untracked.txt"
  run_cleanup
  ok "$kind workspace with an untracked file is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: workspace has uncommitted or untracked files$' && [ -d '$WORKSPACES/$name' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 3)); key="DEV-$num"; name="dev-$num-openpr"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_pr_list "$key" "[{\"number\":$num,\"state\":\"open\"}]"
  run_cleanup
  ok "$kind workspace with an open change request is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: open pull request on factory/$key$' && [ -d '$WORKSPACES/$name' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 4)); key="DEV-$num"; name="dev-$num-worker"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_claim_worker "$key" "$kind" "disp-$num"
  set_worker_show "disp-$num" "$(worker_show_json working 2026-01-01T00:00:00Z)"
  run_cleanup
  ok "$kind workspace with a running worker is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: worker is still running for $key$' && [ -d '$WORKSPACES/$name' ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"

  num=$((KN + 5)); key="DEV-$num"; name="dev-$num-backupfail"
  dev646_make "$kind" "$name" "$key" || exit 2
  cp "$SF/bin/backup-worktree.sh" "$T/backup-dev646.real"
  printf '#!/bin/bash\necho "backup-worktree: simulated failure" >&2\nexit 1\n' > "$SF/bin/backup-worktree.sh"
  chmod +x "$SF/bin/backup-worktree.sh"
  run_cleanup
  cp "$T/backup-dev646.real" "$SF/bin/backup-worktree.sh"
  chmod +x "$SF/bin/backup-worktree.sh"
  ok "$kind workspace kept with a failed backup exits 1 and logs REMOVAL FAILED" "[ $rc = 1 ] && printf '%s\n' '$out' | grep -q '^failed $name: backup failed' && [ -d '$WORKSPACES/$name' ] && git -C '$CO' show-ref --verify --quiet refs/heads/factory/$key && grep -q 'REMOVAL FAILED: backup failed' '$SF/logs/factory.jsonl' && printf '%s\n' '$out' | grep -q '^cleanup: removed 0 workspace(s), 0 scoring folder(s), held 0, failed 1$'"

  num=$((KN + 6)); key="DEV-$num"; name="dev-$num-linearfail"
  dev646_make "$kind" "$name" "$key" || exit 2
  printf 'fail\n' > "$STUB_CTRL/linear/$key.fail"
  run_cleanup
  ok "$kind workspace with an unreadable ticket read is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: failed to read Linear ticket $key$' && [ -d '$WORKSPACES/$name' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 7)); key="DEV-$num"; name="dev-$num-workerfail"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_claim_worker "$key" "$kind" "disp-$num"
  mkdir -p "$STUB_CTRL/worker-show"
  : > "$STUB_CTRL/worker-show/disp-$num.fail"
  run_cleanup
  ok "$kind workspace with unreadable worker-show status is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: failed to read worker status for $key$' && [ -d '$WORKSPACES/$name' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 8)); key="DEV-$num"; name="dev-$num-nogit"
  reset_fixtures
  mkdir -p "$WORKSPACES/$name"
  if [ "$kind" = released ]; then
    set_claim "$key" released
    set_ticket "$key" "In Progress"
  else
    set_claim "$key" "done"
    set_ticket "$key" Done
  fi
  set_pr_list "$key" '[]'
  run_cleanup
  ok "$kind workspace that is not a git directory is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: failed to read unmerged commits of workspace HEAD$' && [ -d '$WORKSPACES/$name' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 9)); key="DEV-$num"; name="dev-$num-statusfail"
  dev646_make "$kind" "$name" "$key" || exit 2
  REAL_GIT=$(command -v git)
  mkdir -p "$T/gitstub-dev646"
  cat > "$T/gitstub-dev646/git" <<EOS
#!/bin/bash
if [ "\$1" = "-C" ] && [ "\$2" = "$WORKSPACES/$name" ] && [ "\$3" = "status" ]; then exit 1; fi
exec "$REAL_GIT" "\$@"
EOS
  chmod +x "$T/gitstub-dev646/git"
  : > "$STUB_LOG"
  out=$(PATH="$T/gitstub-dev646:$PATH" "$CLEANUP" 2>&1); rc=$?
  rm -rf "$T/gitstub-dev646"
  ok "$kind workspace with unreadable git status is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: failed to read workspace status$' && [ -d '$WORKSPACES/$name' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 10)); key="DEV-$num"; name="dev-$num-claimfail"
  reset_fixtures
  make_ws "$name" "$key" || exit 2
  mkdir -p "$SF/state/claims/test-app/$key"
  printf '{broken\n' > "$SF/state/claims/test-app/$key/state.json"
  run_cleanup
  ok "$kind workspace with an unreadable claim is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: failed to read claim $key$' && [ -d '$WORKSPACES/$name' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 11)); key="DEV-$num"; name="dev-$num-forgefail"
  dev646_make "$kind" "$name" "$key" || exit 2
  printf 'fail\n' > "$STUB_CTRL/list/factory_${key}.json.fail"
  run_cleanup
  ok "$kind workspace with an unreadable change request list is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: failed to read change requests for factory/$key$' && [ -d '$WORKSPACES/$name' ] && ! printf '%s\n' '$out' | grep -q '^removed '"
done


echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
