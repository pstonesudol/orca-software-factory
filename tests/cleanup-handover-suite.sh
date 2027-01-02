#!/bin/bash
# shellcheck disable=SC2034,SC2154
# tests/cleanup-handover-suite.sh [REPO_DIR]
# Handed-on workers.
# Stubbed suite for bin/cleanup.sh; uses the shared stubs and fixture in tests/cleanup-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/cleanup-lib.sh"

jq '.enabled=true' "$SF/intake-policy.json" > "$SF/intake-policy.json.tmp" && mv "$SF/intake-policy.json.tmp" "$SF/intake-policy.json"
echo "--- DEV-791: cleanup follows a worker whose dispatch handed on to a later one"
for kind in released "done"; do
  if [ "$kind" = released ]; then KN=791; else KN=811; fi

  num=$KN; key="DEV-$num"; name="dev-$num-livechain"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_claim_worker "$key" "$kind" disp-A
  set_worker_show disp-A "$(worker_show_json_handed_on disp-B)"
  set_worker_show disp-B "$(worker_show_json working 2026-01-01T00:01:00Z)"
  run_cleanup
  ok "$kind workspace with a live handed-on worker is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: worker is still running for $key$' && [ -d '$WORKSPACES/$name' ] && git -C '$CO' show-ref --verify --quiet refs/heads/factory/$key && ! printf '%s\n' '$out' | grep -q '^removed ' && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"

  num=$((KN + 1)); key="DEV-$num"; name="dev-$num-livechain2"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_claim_worker "$key" "$kind" disp-A
  set_worker_show disp-A "$(worker_show_json_handed_on disp-B)"
  set_worker_show disp-B "$(worker_show_json_handed_on disp-C)"
  set_worker_show disp-C "$(worker_show_json working 2026-01-01T00:01:00Z)"
  run_cleanup
  ok "$kind workspace with a live worker two hops into the chain is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: worker is still running for $key$' && [ -d '$WORKSPACES/$name' ] && git -C '$CO' show-ref --verify --quiet refs/heads/factory/$key && ! printf '%s\n' '$out' | grep -q '^removed ' && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"

  num=$((KN + 2)); key="DEV-$num"; name="dev-$num-settledchain"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_claim_worker "$key" "$kind" disp-A
  set_worker_show disp-A "$(worker_show_json_handed_on disp-B)"
  set_worker_show disp-B "$(worker_show_json settled 2026-01-01T00:01:00Z)"
  run_cleanup
  ok "$kind workspace with a settled handed-on chain is removed with its branch" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed $name ' && [ ! -e '$WORKSPACES/$name' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/$key"

  num=$((KN + 3)); key="DEV-$num"; name="dev-$num-chainfail"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_claim_worker "$key" "$kind" disp-A
  set_worker_show disp-A "$(worker_show_json_handed_on disp-B)"
  mkdir -p "$STUB_CTRL/worker-show"
  : > "$STUB_CTRL/worker-show/disp-B.fail"
  run_cleanup
  ok "$kind workspace with an unreadable handed-on chain is held and names the chain" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -qF 'hold $name: failed to read worker status for $key (worker disp-A chain could not be read)' && [ -d '$WORKSPACES/$name' ] && git -C '$CO' show-ref --verify --quiet refs/heads/factory/$key && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 4)); key="DEV-$num"; name="dev-$num-chainloop"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_claim_worker "$key" "$kind" disp-A
  set_worker_show disp-A "$(worker_show_json_handed_on disp-B)"
  set_worker_show disp-B "$(worker_show_json_handed_on disp-A)"
  run_cleanup
  ok "$kind workspace with a looping handed-on chain is held and names the chain" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -qF 'hold $name: failed to read worker status for $key (worker disp-A chain could not be read)' && [ -d '$WORKSPACES/$name' ] && git -C '$CO' show-ref --verify --quiet refs/heads/factory/$key && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 5)); key="DEV-$num"; name="dev-$num-chaincap"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_claim_worker "$key" "$kind" disp-A
  for hop in A B C D E F; do
    case "$hop" in
      A) nxt=B;; B) nxt=C;; C) nxt=D;; D) nxt=E;; E) nxt=F;; F) nxt=G;;
    esac
    set_worker_show "disp-$hop" "$(worker_show_json_handed_on "disp-$nxt")"
  done
  run_cleanup
  ok "$kind workspace with a handed-on chain past the hop cap is held and names the chain" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -qF 'hold $name: failed to read worker status for $key (worker disp-A chain could not be read)' && [ -d '$WORKSPACES/$name' ] && git -C '$CO' show-ref --verify --quiet refs/heads/factory/$key && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 6)); key="DEV-$num"; name="dev-$num-chaingone"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_claim_worker "$key" "$kind" disp-A
  set_worker_show disp-A "$(worker_show_json_handed_on disp-B)"
  mkdir -p "$STUB_CTRL/worker-show"
  : > "$STUB_CTRL/worker-show/disp-B.gone"
  run_cleanup
  ok "$kind workspace with a gone latest dispatch in the chain is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -qF 'hold $name: failed to read worker status for $key (worker disp-A chain could not be read)' && [ -d '$WORKSPACES/$name' ] && git -C '$CO' show-ref --verify --quiet refs/heads/factory/$key && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 7)); key="DEV-$num"; name="dev-$num-stalechain"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_claim_worker "$key" "$kind" "" 'del(.dispatchId) | .staleDispatchIds=["disp-S"]'
  set_worker_show disp-S "$(worker_show_json_handed_on disp-S2)"
  set_worker_show disp-S2 "$(worker_show_json working 2026-01-01T00:01:00Z)"
  run_cleanup
  ok "$kind stranded dispatch id chain to a live worker is held" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold $name: worker is still running for $key$' && [ -d '$WORKSPACES/$name' ] && git -C '$CO' show-ref --verify --quiet refs/heads/factory/$key && ! printf '%s\n' '$out' | grep -q '^removed '"

  num=$((KN + 8)); key="DEV-$num"; name="dev-$num-nohandover"
  dev646_make "$kind" "$name" "$key" || exit 2
  set_claim_worker "$key" "$kind" disp-X
  set_worker_show disp-X "$(worker_show_json settled 2999-01-01T00:01:00Z)"
  run_cleanup
  ok "$kind single dispatch with no handover is read once by each gate and adds no chain hop" "[ $rc = 0 ] && [ \"\$(grep -c '^orca orchestration worker-show --dispatch disp-X' '$STUB_LOG')\" = 2 ] && ! grep -q '^orca orchestration worker-release ' '$STUB_LOG'"
done

echo "--- DEV-791: claim_worker_running stoppedDispatchId and gone-chain checks stay fail-closed"

reset_fixtures
make_ws dev-795-f2gone DEV-795 || exit 2
set_claim_worker DEV-795 released "" 'del(.dispatchId) | .staleDispatchIds=["disp-f2-a"]'
set_pr_list DEV-795 '[]'
set_ticket DEV-795 "In Progress"
set_worker_show disp-f2-a "$(worker_show_json_handed_on disp-f2-b)"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-f2-b.gone"
run_cleanup
ok "a gone latest dispatch in a stale chain keeps the recorded id and the workspace with a chain reason" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -qF 'hold dev-795-f2gone: failed to read worker status for DEV-795 (worker disp-f2-a chain could not be read)' && jq -e '.staleDispatchIds==[\"disp-f2-a\"]' '$SF/state/claims/test-app/DEV-795/state.json' >/dev/null && [ -d '$WORKSPACES/dev-795-f2gone' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

reset_fixtures
make_ws dev-796-f3stopped DEV-796 || exit 2
set_claim_worker DEV-796 released disp-f3-a '.stoppedDispatchId="disp-f3-a"'
set_pr_list DEV-796 '[]'
set_ticket DEV-796 "In Progress"
set_worker_show disp-f3-a "$(worker_show_json_handed_on disp-f3-b)"
set_worker_show disp-f3-b "$(worker_show_json working "$(date -u +%FT%TZ)")"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-f3-a.fail"
run_cleanup
ok "a failed read of a stoppedDispatchId is unreadable and keeps the workspace" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-796-f3stopped: failed to read worker status for DEV-796$' && [ -d '$WORKSPACES/dev-796-f3stopped' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

reset_fixtures
make_ws dev-797-f3chain DEV-797 || exit 2
set_claim_worker DEV-797 released disp-f3c-a '.stoppedDispatchId="disp-f3c-a"'
set_pr_list DEV-797 '[]'
set_ticket DEV-797 "In Progress"
set_worker_show disp-f3c-a "$(worker_show_json_handed_on disp-f3c-b)"
set_worker_show disp-f3c-b "$(worker_show_json working "$(date -u +%FT%TZ)")"
run_cleanup
ok "a stoppedDispatchId that handed on to a live dispatch keeps the workspace" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^hold dev-797-f3chain: worker is still running for DEV-797$' && [ -d '$WORKSPACES/dev-797-f3chain' ] && ! printf '%s\n' '$out' | grep -q '^removed '"

echo "--- DEV-791: the idle pass leaves a handed-on chain alone unless the latest dispatch is settled"

reset_fixtures
make_ws dev-900-curlive DEV-900 || exit 2
set_claim_worker DEV-900 released disp-900-a
set_pr_list DEV-900 '[]'
set_ticket DEV-900 "In Progress"
set_worker_show disp-900-a "$(worker_show_json_handed_on disp-900-b)"
set_worker_show disp-900-b "$(worker_show_json working "$(date -u +%FT%TZ)")"
run_cleanup
run_cleanup
ok "a current dispatch handed on to a live latest dispatch is left alone" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.dispatchId==\"disp-900-a\" and (has(\"stoppedDispatchId\")|not)' '$SF/state/claims/test-app/DEV-900/state.json' >/dev/null && [ ! -e '$SF/state/claims/test-app/DEV-900/idle-worker-disp-900-a.json' ] && [ ! -e '$SF/state/claims/test-app/DEV-900/idle-worker-disp-900-b.json' ]"

reset_fixtures
make_ws dev-901-curidlelive DEV-901 || exit 2
set_claim_worker DEV-901 released disp-901-a
set_pr_list DEV-901 '[]'
set_ticket DEV-901 "In Progress"
set_worker_show disp-901-a "$(worker_show_json_handed_on disp-901-b)"
set_worker_show disp-901-b "$(worker_show_json idle "$(date -u +%FT%TZ)")"
run_cleanup
run_cleanup
ok "a current dispatch handed on to a live, idle latest dispatch is still left alone" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && jq -e '.dispatchId==\"disp-901-a\" and (has(\"stoppedDispatchId\")|not)' '$SF/state/claims/test-app/DEV-901/state.json' >/dev/null && [ ! -e '$SF/state/claims/test-app/DEV-901/idle-worker-disp-901-a.json' ] && [ ! -e '$SF/state/claims/test-app/DEV-901/idle-worker-disp-901-b.json' ]"

reset_fixtures
make_ws dev-902-curgone DEV-902 || exit 2
set_claim_worker DEV-902 released disp-902-a
set_pr_list DEV-902 '[]'
set_ticket DEV-902 "In Progress"
set_worker_show disp-902-a "$(worker_show_json_handed_on disp-902-b)"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-902-b.gone"
run_cleanup
run_cleanup
ok "a current dispatch handed on to a gone latest dispatch is left alone" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.dispatchId==\"disp-902-a\" and (has(\"stoppedDispatchId\")|not)' '$SF/state/claims/test-app/DEV-902/state.json' >/dev/null"

reset_fixtures
make_ws dev-903-curunreadable DEV-903 || exit 2
set_claim_worker DEV-903 released disp-903-a
set_pr_list DEV-903 '[]'
set_ticket DEV-903 "In Progress"
set_worker_show disp-903-a "$(worker_show_json_handed_on disp-903-b)"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-903-b.fail"
run_cleanup
run_cleanup
ok "a current dispatch handed on to an unreadable latest dispatch is left alone" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && jq -e '.dispatchId==\"disp-903-a\" and (has(\"stoppedDispatchId\")|not)' '$SF/state/claims/test-app/DEV-903/state.json' >/dev/null"

reset_fixtures
make_ws dev-904-staleleave DEV-904 || exit 2
set_claim_worker DEV-904 released "" 'del(.dispatchId) | .staleDispatchIds=["disp-904-a"]'
set_pr_list DEV-904 '[]'
set_ticket DEV-904 "In Progress"
set_worker_show disp-904-a "$(worker_show_json_handed_on disp-904-b)"
set_worker_show disp-904-b "$(worker_show_json working "$(date -u +%FT%TZ)")"
run_cleanup
run_cleanup
ok "a stale dispatch handed on to a live latest dispatch is left alone" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && jq -e '.staleDispatchIds==[\"disp-904-a\"]' '$SF/state/claims/test-app/DEV-904/state.json' >/dev/null && [ ! -e '$SF/state/claims/test-app/DEV-904/idle-worker-disp-904-a.json' ] && [ ! -e '$SF/state/claims/test-app/DEV-904/idle-worker-disp-904-b.json' ]"

reset_fixtures
make_ws dev-905-stalegone DEV-905 || exit 2
set_claim_worker DEV-905 released "" 'del(.dispatchId) | .staleDispatchIds=["disp-905-a"]'
set_pr_list DEV-905 '[]'
set_ticket DEV-905 "In Progress"
set_worker_show disp-905-a "$(worker_show_json_handed_on disp-905-b)"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-905-b.gone"
run_cleanup
run_cleanup
ok "a stale dispatch handed on to a gone latest dispatch keeps the stale id" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && jq -e '.staleDispatchIds==[\"disp-905-a\"]' '$SF/state/claims/test-app/DEV-905/state.json' >/dev/null"

reset_fixtures
make_ws dev-906-staleunreadable DEV-906 || exit 2
set_claim_worker DEV-906 released "" 'del(.dispatchId) | .staleDispatchIds=["disp-906-a"]'
set_pr_list DEV-906 '[]'
set_ticket DEV-906 "In Progress"
set_worker_show disp-906-a "$(worker_show_json_handed_on disp-906-b)"
mkdir -p "$STUB_CTRL/worker-show"; : > "$STUB_CTRL/worker-show/disp-906-b.fail"
run_cleanup
run_cleanup
ok "a stale dispatch handed on to an unreadable latest dispatch keeps the stale id" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && jq -e '.staleDispatchIds==[\"disp-906-a\"]' '$SF/state/claims/test-app/DEV-906/state.json' >/dev/null"

echo "--- DEV-791: a handed-on chain that fully settles is closed as on origin/main"

DEV791_SETTLE_OLD=$(utc_ago 7 H)
reset_fixtures
make_ws dev-907-cursettled DEV-907 || exit 2
set_claim_worker DEV-907 released disp-907-a
set_pr_list DEV-907 '[]'
set_ticket DEV-907 "In Progress"
set_worker_show disp-907-a "$(worker_show_json_handed_on disp-907-b "$DEV791_SETTLE_OLD")"
set_worker_show disp-907-b "$(worker_show_json settled "$(date -u +%FT%TZ)")"
run_cleanup
ok "a current dispatch whose whole handed-on chain is settled is released and recorded as stopped" "[ $rc = 0 ] && grep -q '^orca orchestration worker-release --dispatch disp-907-a ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-907-a\"' '$SF/state/claims/test-app/DEV-907/state.json' >/dev/null"

echo "--- DEV-791 (F10): a recorded dispatch without its own hand-over still ages under its own marker, even when a stale id hands on to it"

DEV791_F10_OLD=$(( $(date -u +%s) - 7 * 3600 ))
reset_fixtures
make_ws dev-910-f10 DEV-910 || exit 2
set_claim_worker DEV-910 released disp-910-b '.staleDispatchIds=["disp-910-a"]'
set_pr_list DEV-910 '[]'
set_ticket DEV-910 Done
set_worker_show disp-910-a "$(worker_show_json_handed_on disp-910-b)"
set_worker_show disp-910-b "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-910 disp-910-b "$DEV791_F10_OLD"
run_cleanup
ok "F10: a live idle dispatch that is also the target of a stale id's hand-over still ages and stops under its own marker" "[ $rc = 0 ] && grep -q '^orca orchestration worker-stop --dispatch disp-910-b ' '$STUB_LOG' && jq -e '.stoppedDispatchId==\"disp-910-b\"' '$SF/state/claims/test-app/DEV-910/state.json' >/dev/null && printf '%s\n' '$out' | grep -q '^stopped worker disp-910-b for DEV-910 ' && jq -e '.staleDispatchIds==[\"disp-910-a\"]' '$SF/state/claims/test-app/DEV-910/state.json' >/dev/null"

reset_fixtures
set_claim_worker DEV-891 released "" 'del(.dispatchId) | .stoppedDispatchId="disp-iso-1" | .staleDispatchIds=["disp-iso-1","disp-iso-2"]'
set_ticket DEV-891 "In Progress"
set_pr_list DEV-891 '[]'
set_worker_show disp-iso-2 "$(worker_show_json idle "$(date -u +%FT%TZ)")"
set_idle_marker DEV-891 disp-iso-1 "$(( $(date -u +%s) - 7 * 3600 ))"
set_idle_marker DEV-891 disp-iso-2 "$(date -u +%s)"
run_cleanup
ok "clearing one stopped stale dispatch's marker leaves another stale id's marker untouched" "[ $rc = 0 ] && [ ! -e '$SF/state/claims/test-app/DEV-891/idle-worker-disp-iso-1.json' ] && [ -f '$SF/state/claims/test-app/DEV-891/idle-worker-disp-iso-2.json' ] && jq -e '.staleDispatchIds==[\"disp-iso-2\"]' '$SF/state/claims/test-app/DEV-891/state.json' >/dev/null"

reset_fixtures
make_ws dev-361-dryrel DEV-361 || exit 2
set_claim DEV-361 released
set_pr_list DEV-361 '[]'
set_ticket DEV-361 "In Progress"
S0=$(snap); G0=$(snap_git "$CO")
run_cleanup --dry
S1=$(snap); G1=$(snap_git "$CO")
DRY_361_OUT=$out; DRY_361_RC=$rc
ok "dry run reports released-clean and changes nothing" "[ $DRY_361_RC = 0 ] && printf '%s\n' '$DRY_361_OUT' | grep -q '^removed dev-361-dryrel (released-clean)$' && [ -d '$WORKSPACES/dev-361-dryrel' ] && snap_diff \"home\" \"\$S0\" \"\$S1\" && snap_diff \"checkout .git\" \"\$G0\" \"\$G1\""
run_cleanup --pending
PENDING_361_OUT=$out; PENDING_361_RC=$rc; S2=$(snap); G2=$(snap_git "$CO")
ok "pending exits 0 for released-clean and changes nothing" "[ $PENDING_361_RC = 0 ] && [ -z '$PENDING_361_OUT' ] && snap_diff \"home\" \"\$S0\" \"\$S2\" && snap_diff \"checkout .git\" \"\$G0\" \"\$G2\""
DRY_361_DEC=$(printf '%s\n' "$DRY_361_OUT" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
run_cleanup
NORM_361_DEC=$(printf '%s\n' "$out" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
ok "released-clean dry and pending decisions match a real removal" "[ $rc = 0 ] && [ '$DRY_361_DEC' = '$NORM_361_DEC' ] && printf '%s\n' '$NORM_361_DEC' | grep -q '^removed dev-361-dryrel (released-clean)$' && [ ! -e '$WORKSPACES/dev-361-dryrel' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-361"

reset_fixtures
make_ws dev-362-dryid DEV-362 || exit 2
BASE_362=$(git -C "$WORKSPACES/dev-362-dryid" rev-parse HEAD)
printf 'temporary\n' > "$WORKSPACES/dev-362-dryid/temp.txt"
git -C "$WORKSPACES/dev-362-dryid" add temp.txt
git -C "$WORKSPACES/dev-362-dryid" commit -qm "add temporary file"
rm "$WORKSPACES/dev-362-dryid/temp.txt"
git -C "$WORKSPACES/dev-362-dryid" add -A
git -C "$WORKSPACES/dev-362-dryid" commit -qm "remove temporary file"
set_claim DEV-362 "done"
set_pr_merged DEV-362 362 "$BASE_362"
S0=$(snap); G0=$(snap_git "$CO")
run_cleanup --dry
S1=$(snap); G1=$(snap_git "$CO")
DRY_362_OUT=$out; DRY_362_RC=$rc
ok "dry run reports merged-identical and changes nothing" "[ $DRY_362_RC = 0 ] && printf '%s\n' '$DRY_362_OUT' | grep -q '^removed dev-362-dryid (merged-identical)$' && [ -d '$WORKSPACES/dev-362-dryid' ] && snap_diff \"home\" \"\$S0\" \"\$S1\" && snap_diff \"checkout .git\" \"\$G0\" \"\$G1\""
run_cleanup --pending
PENDING_362_OUT=$out; PENDING_362_RC=$rc
# shellcheck disable=SC2034 # S2 is referenced by the ok/eval assertion below
S2=$(snap)
# shellcheck disable=SC2034 # G2 is referenced by the ok/eval assertion below
G2=$(snap_git "$CO")
ok "pending exits 0 for merged-identical and changes nothing" "[ $PENDING_362_RC = 0 ] && [ -z '$PENDING_362_OUT' ] && snap_diff \"home\" \"\$S0\" \"\$S2\" && snap_diff \"checkout .git\" \"\$G0\" \"\$G2\""
DRY_362_DEC=$(printf '%s\n' "$DRY_362_OUT" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
run_cleanup
NORM_362_DEC=$(printf '%s\n' "$out" | grep -E '^(removed|hold|failed) ' | grep -v '^removed branch ')
ok "merged-identical dry and pending decisions match a real removal" "[ $rc = 0 ] && [ '$DRY_362_DEC' = '$NORM_362_DEC' ] && printf '%s\n' '$NORM_362_DEC' | grep -q '^removed dev-362-dryid (merged-identical)$' && [ ! -e '$WORKSPACES/dev-362-dryid' ] && ! git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-362"

reset_fixtures
make_ws dev-363-heldrel DEV-363 || exit 2
set_claim DEV-363 released
set_pr_list DEV-363 '[]'
set_ticket DEV-363 "In Progress"
printf 'dirty\n' > "$WORKSPACES/dev-363-heldrel/dirty.txt"
S0=$(snap); G0=$(snap_git "$CO")
run_cleanup --pending
S1=$(snap); G1=$(snap_git "$CO")
ok "pending exits 1 for a held released-clean variant and writes nothing" "[ $rc = 1 ] && [ -z '$out' ] && [ -d '$WORKSPACES/dev-363-heldrel' ] && snap_diff \"home\" \"\$S0\" \"\$S1\" && snap_diff \"checkout .git\" \"\$G0\" \"\$G1\""

reset_fixtures
make_ws dev-364-helddone DEV-364 || exit 2
set_claim DEV-364 "done"
set_pr_list DEV-364 '[{"number":364,"state":"closed"}]'
set_ticket DEV-364 Done
run_cleanup --pending
ok "pending exits 1 for a held done-no-change-request variant and writes nothing" "[ $rc = 1 ] && [ -z '$out' ] && [ -d '$WORKSPACES/dev-364-helddone' ]"

reset_fixtures
make_ws dev-365-heldid DEV-365 1 || exit 2
set_claim DEV-365 "done"
BASE_365=$(git -C "$WORKSPACES/dev-365-heldid" rev-parse HEAD~1)
set_pr_merged DEV-365 365 "$BASE_365"
S0=$(snap)
# shellcheck disable=SC2034 # G0 is referenced by the ok/eval assertion below
G0=$(snap_git "$CO")
run_cleanup --pending
S1=$(snap)
# shellcheck disable=SC2034 # G1 is referenced by the ok/eval assertion below
G1=$(snap_git "$CO")
ok "pending exits 1 for a held merged-identical variant and writes nothing" "[ $rc = 1 ] && [ -z '$out' ] && [ -d '$WORKSPACES/dev-365-heldid' ] && snap_diff \"home\" \"\$S0\" \"\$S1\" && snap_diff \"checkout .git\" \"\$G0\" \"\$G1\""

reset_fixtures
make_ws dev-381-reclaim DEV-381 || exit 2
set_claim DEV-381 released
set_pr_list DEV-381 '[]'
set_ticket DEV-381 "In Progress"
run_cleanup
ok "released-clean workspace removed before re-claim" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-381-reclaim (released-clean)$' && [ ! -e '$WORKSPACES/dev-381-reclaim' ]"
ok "removed workspace leaves no worktree entry" "! git -C '$CO' worktree list --porcelain | grep -qF '$WORKSPACES/dev-381-reclaim'"
printf '%s\n' '{"result":{"issue":{"identifier":"DEV-381","state":{"name":"In Progress"}},"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}' > "$STUB_CTRL/linear/DEV-381.raw"
FACTORY_PROJECT="Test App" "$SF/bin/claimctl.sh" claim DEV-381 > "$T/claim381.out" 2>&1; claim_rc=$?
ok "released ticket can be claimed again after removal" "[ $claim_rc = 0 ] && jq -e '.stage==\"claimed\"' '$SF/state/claims/test-app/DEV-381/state.json' >/dev/null"
: > "$STUB_LOG"
orca worktree create --repo name:test-app --name dev-381-fresh --base-branch origin/main --branch factory/DEV-381 --setup skip --json >/dev/null 2>&1; wrc=$?
ok "fresh worktree for factory/DEV-381 is created through orca worktree create after branch deletion" "[ $wrc = 0 ] && [ -d '$WORKSPACES/dev-381-fresh' ] && git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-381 && grep -q '^orca worktree create .*--branch factory/DEV-381' '$STUB_LOG' && [ \"\$(git -C '$WORKSPACES/dev-381-fresh' rev-parse --abbrev-ref HEAD)\" = 'factory/DEV-381' ]"

reset_fixtures
make_ws dev-382-reclaim DEV-382 || exit 2
set_claim DEV-382 released
set_pr_list DEV-382 '[]'
set_ticket DEV-382 "In Progress"
run_cleanup
ok "released-clean workspace removed before re-claim with old branch present" "[ $rc = 0 ] && printf '%s\n' '$out' | grep -q '^removed dev-382-reclaim (released-clean)$' && [ ! -e '$WORKSPACES/dev-382-reclaim' ]"
git -C "$CO" branch factory/DEV-382 origin/main || exit 2
ok "old local branch recreated after a simulated failed branch delete" "git -C '$CO' show-ref --verify --quiet refs/heads/factory/DEV-382"
printf '%s\n' '{"result":{"issue":{"identifier":"DEV-382","state":{"name":"In Progress"}},"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}' > "$STUB_CTRL/linear/DEV-382.raw"
FACTORY_PROJECT="Test App" "$SF/bin/claimctl.sh" claim DEV-382 > "$T/claim382.out" 2>&1; claim_rc=$?
ok "released ticket can be claimed again when its old local branch still exists" "[ $claim_rc = 0 ] && jq -e '.stage==\"claimed\"' '$SF/state/claims/test-app/DEV-382/state.json' >/dev/null"
: > "$STUB_LOG"
orca worktree create --repo name:test-app --name dev-382-fresh --base-branch origin/main --branch factory/DEV-382 --setup skip --json >/dev/null 2>&1; wrc=$?
ok "fresh worktree on the existing factory/DEV-382 branch is created through orca worktree create" "[ $wrc = 0 ] && [ -d '$WORKSPACES/dev-382-fresh' ] && grep -q '^orca worktree create .*--branch factory/DEV-382' '$STUB_LOG' && [ \"\$(git -C '$WORKSPACES/dev-382-fresh' rev-parse --abbrev-ref HEAD)\" = 'factory/DEV-382' ] && [ \"\$(git -C '$WORKSPACES/dev-382-fresh' rev-parse HEAD)\" = \"\$(git -C '$CO' rev-parse origin/main)\" ]"


echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
