#!/bin/bash
# tests/release-holds-suite.sh [REPO_DIR]
# Stub suite for bin/release-holds.sh: a claim parked by the overlap gate or waiting for another ticket is
# released when its blocker settles, the gate decides whether the developer starts, owner-decision holds are
# never touched, unreadable blockers fail closed, and two concurrent sweeps start exactly one worker.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-release-holds.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" STUB_LOG="$T/calls"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
JQEXPR=""; prev=""
for a in "$@"; do [ "$prev" = "--jq" ] && JQEXPR="$a"; prev="$a"; done
if [ "$1 $2" = "auth status" ]; then exit 0; fi
if [ "$1 $2" = "pr view" ]; then
  n=$3
  if [ "${STUB_STATE_FAIL:-0}" = 1 ]; then echo "gh: simulated PR state failure" >&2; exit 1; fi
  st=$(printf '%s\n' "${STUB_PR_STATES:-}" | jq -r --arg n "$n" '.[$n] // empty' 2>/dev/null)
  [ -n "$st" ] || { echo "gh: no state for PR $n" >&2; exit 1; }
  raw=$(jq -nc --arg s "$st" '{state:$s}')
  if [ -n "$JQEXPR" ]; then printf '%s' "$raw" | jq -c "$JQEXPR"; else printf '%s\n' "$raw"; fi
  exit 0
fi
if [ "$1" = "api" ]; then
  if [[ "$2" =~ ^repos/acme/test-app/pulls/([0-9]+)/files\?per_page=100$ ]]; then
    n="${BASH_REMATCH[1]}"
    if [ "${STUB_FILES_FAIL:-0}" = 1 ]; then echo "gh: simulated pull request files failure" >&2; exit 1; fi
    raw=$(printf '%s\n' "${STUB_PRS:-[]}" | jq -c --argjson n "$n" '[.[] | select(.number == $n) | .files[]? | {filename: .path, previous_filename: (.previousPath // null), additions: (.additions // 0), deletions: (.deletions // 0)}]')
    if [ -n "$JQEXPR" ]; then printf '%s' "$raw" | jq -c "$JQEXPR"; else printf '%s\n' "$raw"; fi
    exit 0
  fi
  echo "unexpected gh $*" >&2; exit 99
fi
if [ "$1 $2" = "pr list" ]; then
  if [ "${STUB_LIST_FAIL:-0}" = 1 ]; then echo "gh: simulated pull request list failure" >&2; exit 1; fi
  printf '%s\n' "${STUB_PRS:-[]}"; exit 0
fi
echo "unexpected gh $*" >&2; exit 99
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear issue")
    if [[ " $* " == *" --comments "* ]]; then
      jq --arg k "$3" '{result:{issue:{identifier:$k},comments:.,meta:{partial:false,includeErrors:[],sections:{comments:{hasMore:false,capReached:false}}}}}' "$T/comments.json"
      exit 0
    fi
    if [ "${STUB_LINEAR_FAIL:-0}" = 1 ]; then echo "orca: simulated Linear read failure" >&2; exit 1; fi
    st="${STUB_LINEAR_STATE:-In Progress}"
    if [ -n "${STUB_LINEAR_STATES:-}" ]; then
      m=$(printf '%s\n' "$STUB_LINEAR_STATES" | jq -r --arg k "$3" '.[$k] // empty' 2>/dev/null)
      [ -n "$m" ] && st="$m"
    fi
    printf '{"result":{"issue":{"identifier":"%s","title":"Release held claims","description":"A long enough description for stage.sh to accept this ticket and build the worker spec.","state":{"name":"%s"}}}}\n' "$3" "$st"
    exit 0;;
  "linear comment")
    if [ "$3" = add ] && [ "$5" = --body ]; then
      jq --arg b "$6" '. + [{body:$b}]' "$T/comments.json" > "$T/comments.tmp" && mv "$T/comments.tmp" "$T/comments.json"
      printf '%s\n' "$6" >> "$T/comment_bodies"
      exit 0
    fi
    exit 99;;
  "orchestration worker-start")
    echo '{"ok":true,"result":{"dispatchId":"disp-1"}}'
    exit 0;;
  "orchestration worker-list")
    [ "${STUB_WORKER_LIST_FAIL:-0}" = 1 ] && exit 1
    if [ -n "${STUB_WORKER_LIST_RAW:-}" ]; then printf '%s\n' "$STUB_WORKER_LIST_RAW"; exit 0; fi
    if [ -n "${STUB_WORKER_LIST:-}" ]; then printf '%s\n' "$STUB_WORKER_LIST"; exit 0; fi
    printf '{"ok":true,"result":{"workers":[],"scope":{"source":"all"},"nextCursor":null}}\n'; exit 0;;
esac
exit 99
EOS
chmod +x "$T/stub/"*
export T

git init -q -b main "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/init.log" 2>&1 || { cat "$T/init.log"; exit 1; }
SF="$HOME/.orca/software-factory"; P="$SF/intake-policy.json"
jq '.enabled=true | .models |= with_entries(.value=["stub/a","stub/b"])' "$P" > "$T/p" && mv "$T/p" "$P"

state_file() { printf '%s\n' "$SF/state/claims/test-app/DEV-254/state.json"; }
claim_state() { printf '%s\n' "$SF/state/claims/test-app/$1/state.json"; }
new_claim() {
  rm -rf "$SF/state/claims/test-app"; mkdir -p "$SF/state/claims/test-app/DEV-254"
  printf '%s\n' '{"issue":"DEV-254","repo":"acme/test-app","stage":"spec","startedAt":"2026-01-01T00:00:00Z","stageStartedAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z"}' > "$(state_file)"
}
add_claim() { # KEY STAGE
  mkdir -p "$SF/state/claims/test-app/$1"
  printf '{"issue":"%s","repo":"acme/test-app","stage":"%s","startedAt":"2026-01-01T00:00:00Z","stageStartedAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z"}\n' "$1" "$2" > "$(claim_state "$1")"
}
reset_comments() { printf '[]\n' > "$T/comments.json"; : > "$T/comment_bodies"; }
write_plan() {
  mkdir -p "$HOME/orca/workspaces/test-app/dev-254-test"
  printf '# Plan\n\n## Files to change\n\n```text\n%s\n```\n\n## Size\nEstimated changed lines: 10\nDecision: one change\n' "$1" > "$HOME/orca/workspaces/test-app/dev-254-test/FACTORY_PLAN.md"
}
write_claim_plan() { # KEY FILES
  local d
  d="$HOME/orca/workspaces/test-app/$(printf '%s' "$1" | tr 'A-Z' 'a-z')-other"
  mkdir -p "$d"
  printf '# Plan\n\n## Files to change\n\n```text\n%s\n```\n\n## Size\nEstimated changed lines: 10\nDecision: one change\n' "$2" > "$d/FACTORY_PLAN.md"
}
clear_logs() { : > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"; }
defaults() { unset STUB_LIST_FAIL STUB_STATE_FAIL STUB_LINEAR_FAIL STUB_FILES_FAIL STUB_LINEAR_STATE STUB_LINEAR_STATES; export STUB_PRS='[]' STUB_PR_STATES='{"19":"open"}'; }
run_release() {
  rc=0; : > "$STUB_LOG"
  env GH_TRY_FAST=1 "$@" "$SF/bin/release-holds.sh" > "$T/out" 2> "$T/err" || rc=$?
}
worker_count() { grep -c '^orca orchestration worker-start ' "$STUB_LOG" || true; }
release_log_count() { grep -c '"stage":"release-holds"' "$SF/logs/factory.jsonl" || true; }
set_field() { "$SF/bin/claimctl.sh" set-field DEV-254 "$1" "$2"; }

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
run_release STUB_PR_STATES='{"19":"merged"}'
ok "merged blocker PR releases the hold, moves to dev and starts one developer worker" "[ \$rc = 0 ] && jq -e '.onHold==false and .overlapPr==null and .overlapFiles==null and .stage==\"dev\"' '$(state_file)' >/dev/null && [ \$(worker_count) = 1 ] && grep -q '^orca orchestration worker-start .*--model stub/a ' '$STUB_LOG' && grep -q '^gh pr list ' '$STUB_LOG'"
ok "merged blocker PR writes exactly one release-holds log line" "[ \$(release_log_count) = 1 ] && grep -q '\"stage\":\"release-holds\"' '$SF/logs/factory.jsonl'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
run_release STUB_PR_STATES='{"19":"closed"}'
ok "closed blocker PR releases the hold and starts the developer" "[ \$rc = 0 ] && jq -e '.onHold==false and .overlapPr==null and .overlapFiles==null and .stage==\"dev\"' '$(state_file)' >/dev/null && [ \$(worker_count) = 1 ]"
ok "closed blocker PR writes exactly one release-holds log line" "[ \$(release_log_count) = 1 ]"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
"$SF/bin/claimctl.sh" set-stage DEV-254 architect
"$SF/bin/claimctl.sh" set-json DEV-254 skipped '["spec"]'
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
run_release STUB_PR_STATES='{"19":"merged"}'
ok "merged overlap PR honours the claim's recorded spec skip and resumes at dev, not spec" "[ \$rc = 0 ] && jq -e '.onHold==false and .overlapPr==null and .overlapFiles==null and .stage==\"dev\"' '$(state_file)' >/dev/null && [ \$(worker_count) = 1 ] && grep -q '^orca orchestration worker-start .*--model stub/a ' '$STUB_LOG'"
ok "merged overlap PR with a recorded skip logs one release-holds line naming dev" "[ \$(release_log_count) = 1 ] && grep -q 'next stage dev' '$SF/logs/factory.jsonl'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
cp "$(state_file)" "$T/before.json"
run_release STUB_PR_STATES='{"19":"open"}'
ok "open blocker PR leaves the claim untouched with no worker" "[ \$rc = 0 ] && cmp -s '$(state_file)' '$T/before.json' && [ \$(worker_count) = 0 ]"
ok "open blocker PR output names PR 19 and logs nothing" "grep -q 'waiting for PR 19' '$T/out' && [ \$(release_log_count) = 0 ]"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
run_release STUB_PR_STATES='{"19":"merged"}' STUB_PRS='[{"number":20,"state":"open","headBranch":"outside/new","files":[{"path":"bin/merge.sh"}]}]'
ok "a new overlapping open PR keeps the claim held behind PR 20 with no worker" "[ \$rc = 0 ] && jq -e '.onHold==true and .overlapPr==20 and .overlapFiles==\"bin/merge.sh\"' '$(state_file)' >/dev/null && [ \$(worker_count) = 0 ]"
ok "re-held claim output names PR 20 and logs one release-holds line" "grep -q 'held DEV-254: now waiting for PR 20' '$T/out' && [ \$(release_log_count) = 1 ] && grep -q 'now waiting for PR 20' '$SF/logs/factory.jsonl'"
ok "release-holds posts no comment of its own" "[ \$(grep -c '^orca linear comment add ' '$STUB_LOG') = 1 ] && grep -q 'PR 20' '$T/comment_bodies'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
cp "$(state_file)" "$T/before.json"
run_release STUB_PR_STATES='{"19":"merged"}' STUB_LIST_FAIL=1
ok "gate exit 2 leaves the hold unchanged with no worker" "[ \$rc = 0 ] && cmp -s '$(state_file)' '$T/before.json' && [ \$(worker_count) = 0 ]"
ok "gate exit 2 prints and logs the reason" "grep -q 'skip DEV-254: gate could not decide (overlap: cannot list open pull requests' '$T/out' && grep -q 'gate could not decide' '$SF/logs/factory.jsonl' && [ \$(release_log_count) = 1 ]"

defaults; new_claim; reset_comments; clear_logs
set_field onHold true
cp "$(state_file)" "$T/before.json"
run_release
ok "an owner decision hold is never released" "[ \$rc = 0 ] && cmp -s '$(state_file)' '$T/before.json' && grep -q 'ok DEV-254: parked on an owner decision' '$T/out'"
ok "owner decision hold makes no forge or Linear call and starts nothing" "[ ! -s '$STUB_LOG' ] && [ \$(worker_count) = 0 ] && [ \$(release_log_count) = 0 ]"

defaults; new_claim; reset_comments; clear_logs
set_field onHold true; set_field waitingForPr 144
cp "$(state_file)" "$T/before.json"
run_release STUB_PR_STATES='{"144":"merged"}'
ok "a recorded waitingForPr hold is never released even when the PR settles" "[ \$rc = 0 ] && cmp -s '$(state_file)' '$T/before.json' && grep -q 'ok DEV-254: parked waiting for PR 144 (no automatic release)' '$T/out'"
ok "waitingForPr hold makes no forge or Linear call, starts nothing and logs no release line" "[ ! -s '$STUB_LOG' ] && [ \$(worker_count) = 0 ] && [ \$(release_log_count) = 0 ]"

defaults; new_claim; reset_comments; clear_logs
set_field onHold true; set_field waitingForIssue DEV-271
cp "$(state_file)" "$T/before.json"
run_release STUB_LINEAR_STATES='{"DEV-271":"Done"}'
ok "a recorded waitingForIssue hold is never released even when the ticket is Done" "[ \$rc = 0 ] && cmp -s '$(state_file)' '$T/before.json' && grep -q 'ok DEV-254: parked waiting for DEV-271 (no automatic release)' '$T/out'"
ok "waitingForIssue hold makes no forge or Linear call, starts nothing and logs no release line" "[ ! -s '$STUB_LOG' ] && [ \$(worker_count) = 0 ] && [ \$(release_log_count) = 0 ]"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapIssue DEV-255; set_field overlapFiles bin/merge.sh
run_release
ok "overlapIssue hold with no active blocking claim is released and starts the developer" "[ \$rc = 0 ] && jq -e '.onHold==false and .overlapIssue==null and .overlapFiles==null and .stage==\"dev\"' '$(state_file)' >/dev/null && [ \$(worker_count) = 1 ] && ! grep -q '^orca linear issue DEV-255 ' '$STUB_LOG'"
ok "overlapIssue absence release logs one release-holds line" "[ \$(release_log_count) = 1 ]"

echo "--- DEV-658 PR 153 (B1): the overlap-gate set-stage also probes a startInProgress mark first"
defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
WT="$HOME/orca/workspaces/test-app/dev-254-test"
"$SF/bin/claimctl.sh" set-json DEV-254 startInProgress "$(jq -nc --arg s fix --arg w "$WT" --arg at "2026-12-25T17:00:00Z" --arg by run-DEV-254-1 '{stage:$s,worktree:$w,at:$at,by:$by}')"
set_field onHold true; set_field overlapIssue DEV-255; set_field overlapFiles bin/merge.sh
cp "$(state_file)" "$T/before.json"
rh_row() { jq -nc --arg w "$1" --arg l "$2" --arg d "$3" '{workspace:$w,liveness:$l,dispatchId:$d,terminalState:"active"}'; }
rh_list() { jq -nc --argjson rows "$1" '{ok:true,result:{workers:$rows,scope:{source:"all"},nextCursor:null}}'; }
run_release STUB_WORKER_LIST="$(rh_list "[$(rh_row "repo-id::${WT}" live disp-rh2-live)]")"
ok "a live mark at the overlap-gate release: the mark survives and the claim stays at its old stage with no worker started" "[ \$rc = 0 ] && [ \$(worker_count) = 0 ] && grep -q 'start in progress for DEV-254 (live dispatch disp-rh2-live for stage fix); not touching the claim' '$T/out' && jq -e '.stage==\"spec\" and .startInProgress.stage==\"fix\" and .startInProgress.worktree==\"'\"$WT\"'\"' '$(state_file)' >/dev/null"
"$SF/bin/claimctl.sh" set-field DEV-254 startInProgress null

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
add_claim DEV-255 dev
set_field onHold true; set_field overlapIssue DEV-255; set_field overlapFiles bin/merge.sh
cp "$(state_file)" "$T/before.json"
run_release STUB_LINEAR_STATE='In Progress'
ok "overlapIssue hold with the blocking claim still active changes nothing" "[ \$rc = 0 ] && cmp -s '$(state_file)' '$T/before.json' && [ \$(worker_count) = 0 ] && grep -q 'waiting for DEV-255' '$T/out'"
ok "overlapIssue active check reads Linear and logs nothing" "grep -q '^orca linear issue DEV-255 --json' '$STUB_LOG' && [ \$(release_log_count) = 0 ]"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
add_claim DEV-271 dev
set_field onHold true; set_field blockerIssue DEV-271
run_release STUB_LINEAR_STATES='{"DEV-271":"Done"}'
ok "blockerIssue Done at spec with a plan releases the hold and starts the developer" "[ \$rc = 0 ] && jq -e '.onHold==false and (.blockerIssue // null)==null and .stage==\"dev\"' '$(state_file)' >/dev/null && [ \$(worker_count) = 1 ] && grep -q '^orca orchestration worker-start .*--model stub/a ' '$STUB_LOG'"
ok "blockerIssue Done release logs one release-holds line" "[ \$(release_log_count) = 1 ] && grep -q 'DEV-271' '$SF/logs/factory.jsonl'"

defaults; new_claim; reset_comments; rm -rf "$HOME/orca/workspaces/test-app/dev-254-test"; mkdir -p "$HOME/orca/workspaces/test-app/dev-254-test"; clear_logs
"$SF/bin/claimctl.sh" set-stage DEV-254 triage
set_field onHold true; set_field blockerIssue DEV-271
run_release STUB_LINEAR_STATES='{"DEV-271":"Done"}'
ok "blockerIssue Done at triage with no plan resumes at the next stage and starts one worker" "[ \$rc = 0 ] && jq -e '.onHold==false and (.blockerIssue // null)==null and .stage==\"architect\"' '$(state_file)' >/dev/null && [ \$(worker_count) = 1 ] && grep -q '^orca orchestration worker-start .*--model stub/a ' '$STUB_LOG'"
ok "blockerIssue no-plan release logs one release-holds line naming the next stage" "[ \$(release_log_count) = 1 ] && grep -q 'next stage architect' '$SF/logs/factory.jsonl'"

echo "--- DEV-658 PR 153 (B1): the next-stage set-stage probes a startInProgress mark first (bin/claimctl.sh set-stage deletes it unconditionally)"
defaults; new_claim; reset_comments; rm -rf "$HOME/orca/workspaces/test-app/dev-254-test"; mkdir -p "$HOME/orca/workspaces/test-app/dev-254-test"; clear_logs
"$SF/bin/claimctl.sh" set-stage DEV-254 triage
WT="$HOME/orca/workspaces/test-app/dev-254-test"
"$SF/bin/claimctl.sh" set-json DEV-254 startInProgress "$(jq -nc --arg s fix --arg w "$WT" --arg at "2026-12-25T17:00:00Z" --arg by run-DEV-254-1 '{stage:$s,worktree:$w,at:$at,by:$by}')"
set_field onHold true; set_field blockerIssue DEV-271
cp "$(state_file)" "$T/before.json"
rh_row() { jq -nc --arg w "$1" --arg l "$2" --arg d "$3" '{workspace:$w,liveness:$l,dispatchId:$d,terminalState:"active"}'; }
rh_list() { jq -nc --argjson rows "$1" '{ok:true,result:{workers:$rows,scope:{source:"all"},nextCursor:null}}'; }
run_release STUB_LINEAR_STATES='{"DEV-271":"Done"}' STUB_WORKER_LIST="$(rh_list "[$(rh_row "repo-id::${WT}" live disp-rh1-live)]")"
ok "a live mark at the no-plan next-stage release: the claim, including the hold, is left untouched and no worker starts" "[ \$rc = 0 ] && cmp -s '$(state_file)' '$T/before.json' && [ \$(worker_count) = 0 ] && grep -q 'start in progress for DEV-254 (live dispatch disp-rh1-live for stage fix); not touching the claim' '$T/out'"
run_release STUB_LINEAR_STATES='{"DEV-271":"Done"}' STUB_WORKER_LIST_RAW='not json'
ok "an unreadable mark at the no-plan next-stage release: the claim is also left untouched and no worker starts" "[ \$rc = 0 ] && cmp -s '$(state_file)' '$T/before.json' && [ \$(worker_count) = 0 ] && grep -q 'start in progress for DEV-254 and Orca could not be read; not touching the claim' '$T/out'"
"$SF/bin/claimctl.sh" set-field DEV-254 startInProgress null

defaults; new_claim; reset_comments; rm -rf "$HOME/orca/workspaces/test-app/dev-254-test"; mkdir -p "$HOME/orca/workspaces/test-app/dev-254-test"; clear_logs
"$SF/bin/claimctl.sh" set-stage DEV-254 fix
set_field onHold true; set_field blockerIssue DEV-271
run_release STUB_LINEAR_STATES='{"DEV-271":"Done"}'
ok "blockerIssue Done at fix clears the hold and keeps the claim at stage fix for remediation" "[ \$rc = 0 ] && jq -e '.onHold==false and (.blockerIssue // null)==null and .stage==\"fix\"' '$(state_file)' >/dev/null && [ \$(worker_count) = 0 ]"
ok "blockerIssue Done at fix prints and logs the bin/remediate.sh wording" "grep -q 'released DEV-254: DEV-271 settled, stage fix is handled by bin/remediate.sh' '$T/out' && [ \$(release_log_count) = 1 ] && grep -q 'stage fix is handled by bin/remediate.sh' '$SF/logs/factory.jsonl' && ! grep -q 'did not start a worker' '$T/out' && ! grep -q 'did not start a worker' '$SF/logs/factory.jsonl'"

defaults; new_claim; reset_comments; rm -rf "$HOME/orca/workspaces/test-app/dev-254-test"; mkdir -p "$HOME/orca/workspaces/test-app/dev-254-test"; clear_logs
"$SF/bin/claimctl.sh" set-stage DEV-254 fix
set_field onHold true; set_field blockerIssue DEV-271
cp "$(state_file)" "$T/before.json"
env GH_TRY_FAST=1 STUB_LINEAR_STATES='{"DEV-271":"Done"}' "$SF/bin/release-holds.sh" --dry > "$T/dry-fix" 2>&1
ok "--dry on a settled blocker hold at fix prints the WOULD release line naming remediation and changes nothing" "grep -q 'WOULD release DEV-254: DEV-271 settled (stage fix handed to bin/remediate.sh)' '$T/dry-fix' && cmp -s '$(state_file)' '$T/before.json' && [ \$(worker_count) = 0 ] && [ \$(release_log_count) = 0 ]"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
"$SF/bin/claimctl.sh" set-stage DEV-254 architect
"$SF/bin/claimctl.sh" set-json DEV-254 skipped '["spec"]'
set_field onHold true; set_field blockerIssue DEV-271
run_release STUB_LINEAR_STATES='{"DEV-271":"Done"}'
ok "blockerIssue Done at architect honours the claim's recorded spec skip and resumes at dev, not spec" "[ \$rc = 0 ] && jq -e '.onHold==false and (.blockerIssue // null)==null and .stage==\"dev\"' '$(state_file)' >/dev/null && [ \$(worker_count) = 1 ] && grep -q '^orca orchestration worker-start .*--model stub/a ' '$STUB_LOG'"
ok "blockerIssue Done at architect with a recorded skip logs one release-holds line naming dev" "[ \$(release_log_count) = 1 ] && grep -q 'next stage dev' '$SF/logs/factory.jsonl'"

defaults; new_claim; reset_comments; rm -rf "$HOME/orca/workspaces/test-app/dev-254-test"; mkdir -p "$HOME/orca/workspaces/test-app/dev-254-test"; clear_logs
"$SF/bin/claimctl.sh" set-stage DEV-254 triage
set_field onHold true; set_field blockerIssue DEV-271
cp "$(state_file)" "$T/before.json"; cp "$P" "$T/pol.bak"
add_claim DEV-255 dev
jq '.limits.maxConcurrentImplementations=1' "$P" > "$T/p" && mv "$T/p" "$P"
run_release STUB_LINEAR_STATES='{"DEV-271":"Done"}'
ok "a full global implementation cap leaves a settled no-plan blocker hold parked with no worker" "[ \$rc = 0 ] && cmp -s '$(state_file)' '$T/before.json' && [ \$(worker_count) = 0 ] && grep -q 'waiting for a free implementation slot (1 active, limit 1)' '$T/out'"
rm -rf "$SF/state/claims/test-app/DEV-255"
run_release STUB_LINEAR_STATES='{"DEV-271":"Done"}'
ok "a free global implementation slot releases the parked no-plan blocker hold and starts one worker" "[ \$rc = 0 ] && jq -e '.onHold==false and .stage==\"architect\"' '$(state_file)' >/dev/null && [ \$(worker_count) = 1 ]"
mv "$T/pol.bak" "$P"

defaults; new_claim; reset_comments; rm -rf "$HOME/orca/workspaces/test-app/dev-254-test"; mkdir -p "$HOME/orca/workspaces/test-app/dev-254-test"; clear_logs
"$SF/bin/claimctl.sh" set-stage DEV-254 triage
set_field onHold true; set_field blockerIssue DEV-271
cp "$(state_file)" "$T/before.json"
env GH_TRY_FAST=1 STUB_LINEAR_STATES='{"DEV-271":"Done"}' "$SF/bin/release-holds.sh" --dry > "$T/dry-no-plan" 2>&1
ok "--dry on a settled no-plan blocker hold names the resumed stage and changes nothing" "grep -q 'WOULD release DEV-254: DEV-271 settled (resume stage architect)' '$T/dry-no-plan' && cmp -s '$(state_file)' '$T/before.json' && [ \$(worker_count) = 0 ]"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
add_claim DEV-271 dev
set_field onHold true; set_field blockerIssue DEV-271
cp "$(state_file)" "$T/before.json"
run_release STUB_LINEAR_STATE='In Progress'
ok "blockerIssue still In Progress leaves the hold and starts nothing" "[ \$rc = 0 ] && cmp -s '$(state_file)' '$T/before.json' && [ \$(worker_count) = 0 ] && grep -q 'waiting for DEV-271' '$T/out'"
ok "blockerIssue In Progress logs nothing" "[ \$(release_log_count) = 0 ] && grep -q '^orca linear issue DEV-271 --json' '$STUB_LOG'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field blockerIssue DEV-271
cp "$(state_file)" "$T/before.json"
run_release STUB_LINEAR_STATE='In Progress'
ok "blockerIssue In Progress with no active claim changes nothing and starts no worker" "[ \$rc = 0 ] && cmp -s '$(state_file)' '$T/before.json' && [ \$(worker_count) = 0 ] && grep -q 'waiting for DEV-271' '$T/out'"
ok "blockerIssue In Progress with no active claim reads Linear and logs nothing" "[ \$(release_log_count) = 0 ] && grep -q '^orca linear issue DEV-271 --json' '$STUB_LOG'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field blockerIssue DEV-271
cp "$(state_file)" "$T/before.json"
run_release STUB_LINEAR_STATE='Todo'
ok "blockerIssue Todo with no active claim changes nothing and starts no worker" "[ \$rc = 0 ] && cmp -s '$(state_file)' '$T/before.json' && [ \$(worker_count) = 0 ] && grep -q 'waiting for DEV-271' '$T/out'"
ok "blockerIssue Todo with no active claim reads Linear and logs nothing" "[ \$(release_log_count) = 0 ] && grep -q '^orca linear issue DEV-271 --json' '$STUB_LOG'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
cp "$(state_file)" "$T/before.json"
run_release STUB_STATE_FAIL=1
ok "unreadable PR state leaves the hold and starts nothing" "[ \$rc = 0 ] && cmp -s '$(state_file)' '$T/before.json' && [ \$(worker_count) = 0 ] && grep -q 'skip DEV-254: cannot read state for PR 19' '$T/out' && grep -q 'simulated PR state failure' '$T/out'"
ok "unreadable PR state logs the reason once" "[ \$(release_log_count) = 1 ] && grep -q 'cannot read state for PR 19' '$SF/logs/factory.jsonl'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
add_claim DEV-271 dev
set_field onHold true; set_field blockerIssue DEV-271
cp "$(state_file)" "$T/before.json"
run_release STUB_LINEAR_FAIL=1
ok "unreadable Linear blocker leaves the hold and starts nothing" "[ \$rc = 0 ] && cmp -s '$(state_file)' '$T/before.json' && [ \$(worker_count) = 0 ] && grep -q 'skip DEV-254: cannot read Linear issue DEV-271' '$T/out' && grep -q 'simulated Linear read failure' '$T/out'"
ok "unreadable Linear blocker logs the reason once" "[ \$(release_log_count) = 1 ] && grep -q 'cannot read Linear issue DEV-271' '$SF/logs/factory.jsonl'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
env GH_TRY_FAST=1 STUB_PR_STATES='{"19":"merged"}' "$SF/bin/release-holds.sh" > "$T/out-a" 2>&1 & p1=$!
env GH_TRY_FAST=1 STUB_PR_STATES='{"19":"merged"}' "$SF/bin/release-holds.sh" > "$T/out-b" 2>&1 & p2=$!
wait $p1; r1=$?; wait $p2; r2=$?
conc_ok=0
if [ "$r1" = 0 ] && [ "$r2" = 0 ] && [ "$(worker_count)" = 1 ] && [ "$(release_log_count)" = 1 ] && jq -e '.onHold==false and .stage=="dev"' "$(state_file)" >/dev/null; then conc_ok=1; fi
if [ "$conc_ok" != 1 ]; then
  echo "--- concurrent sweep failure diagnostics"
  echo "sweep a exit $r1:"
  cat "$T/out-a"
  echo "sweep b exit $r2:"
  cat "$T/out-b"
  echo "worker count: $(worker_count)"
  echo "release log count: $(release_log_count)"
fi
ok "two concurrent sweeps start exactly one worker and log one release" "[ $conc_ok = 1 ]"

# 5b. Force a second sweep into the gap between releasing the hold and starting run.sh.
# The installed run.sh wrapper starts a second sweep and waits for it to either fail to take
# the claim lock (the lock was handed over) or take it and hold it (the old gap). Deterministic
# handshake through two FIFOs, no timing.
defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
cp "$SF/bin/run.sh" "$SF/bin/run.real"; cp "$SF/bin/claimctl.sh" "$SF/bin/claimctl.real"
mkfifo "$T/gap-go.fifo" "$T/gap-release.fifo"
cat > "$SF/bin/claimctl.sh" <<EOS
#!/bin/bash
if [ "\${GAP_SECOND_SWEEP:-0}" = 1 ] && [ "\$1" = lock ]; then
  "$SF/bin/claimctl.real" "\$@"; rc=\$?
  if [ "\$rc" != 0 ]; then printf 'go\n' > "$T/gap-go.fifo"; exit "\$rc"; fi
  exit 0
fi
if [ "\${GAP_SECOND_SWEEP:-0}" = 1 ] && [ "\$1" = unlock ] && [ -f "$T/gap-hold-request" ]; then
  : > "$T/gap-b-holding"
  printf 'go\n' > "$T/gap-go.fifo"
  read -r _ < "$T/gap-release.fifo"
  "$SF/bin/claimctl.real" "\$@"
  exit \$?
fi
exec "$SF/bin/claimctl.real" "\$@"
EOS
cat > "$SF/bin/run.sh" <<EOS
#!/bin/bash
if [ ! -f "$T/gap-triggered" ]; then
  : > "$T/gap-triggered"
  : > "$T/gap-hold-request"
  GAP_SECOND_SWEEP=1 "$SF/bin/release-holds.sh" > "$T/gap-out-b" 2>&1 &
  bpid=\$!
  read -r _ < "$T/gap-go.fifo"
  "$SF/bin/run.real" "\$@"; rc=\$?
  if [ -f "$T/gap-b-holding" ]; then printf 'release\n' > "$T/gap-release.fifo"; fi
  wait "\$bpid" 2>/dev/null || true
  exit "\$rc"
fi
exec "$SF/bin/run.real" "\$@"
EOS
chmod +x "$SF/bin/claimctl.sh" "$SF/bin/run.sh"
gap_rc=0; env GH_TRY_FAST=1 STUB_PR_STATES='{"19":"merged"}' "$SF/bin/release-holds.sh" > "$T/gap-out-a" 2>&1 || gap_rc=$?
mv "$SF/bin/run.real" "$SF/bin/run.sh"; chmod +x "$SF/bin/run.sh"
mv "$SF/bin/claimctl.real" "$SF/bin/claimctl.sh"; chmod +x "$SF/bin/claimctl.sh"
gap_ok=0
if [ "$gap_rc" = 0 ] && [ "$(worker_count)" = 1 ] && [ "$(release_log_count)" = 1 ] && [ ! -d "$SF/state/locks/claim-test-app-DEV-254" ] && jq -e '.onHold==false and .stage=="dev"' "$(state_file)" >/dev/null; then gap_ok=1; fi
if [ "$gap_ok" != 1 ]; then
  echo "--- gap sweep failure diagnostics"
  cat "$T/gap-out-a"
  echo "second sweep:"
  cat "$T/gap-out-b" 2>/dev/null || true
  echo "worker count: $(worker_count)"
  echo "release log count: $(release_log_count)"
fi
ok "a second sweep forced into the handover gap still starts exactly one worker" "[ $gap_ok = 1 ]"
ok "the forced second sweep saw the handed-over claim lock held and skipped" "grep -q 'skip DEV-254: claim busy (lock held)' '$T/gap-out-b'"

# 5c. Force a second sweep into the no-plan blocker handover gap. Same two-FIFO handshake as 5b
# with fresh marker names, set up at stage triage with no FACTORY_PLAN.md so the no-plan path runs.
defaults; new_claim; reset_comments; rm -rf "$HOME/orca/workspaces/test-app/dev-254-test"; mkdir -p "$HOME/orca/workspaces/test-app/dev-254-test"; clear_logs
"$SF/bin/claimctl.sh" set-stage DEV-254 triage
set_field onHold true; set_field blockerIssue DEV-271
cp "$SF/bin/run.sh" "$SF/bin/run.real"; cp "$SF/bin/claimctl.sh" "$SF/bin/claimctl.real"
mkfifo "$T/gap2-go.fifo" "$T/gap2-release.fifo"
cat > "$SF/bin/claimctl.sh" <<EOS
#!/bin/bash
if [ "\${GAP_SECOND_SWEEP:-0}" = 1 ] && [ "\$1" = lock ]; then
  "$SF/bin/claimctl.real" "\$@"; rc=\$?
  if [ "\$rc" != 0 ]; then printf 'go\n' > "$T/gap2-go.fifo"; exit "\$rc"; fi
  exit 0
fi
if [ "\${GAP_SECOND_SWEEP:-0}" = 1 ] && [ "\$1" = unlock ] && [ -f "$T/gap2-hold-request" ]; then
  : > "$T/gap2-b-holding"
  printf 'go\n' > "$T/gap2-go.fifo"
  read -r _ < "$T/gap2-release.fifo"
  "$SF/bin/claimctl.real" "\$@"
  exit \$?
fi
exec "$SF/bin/claimctl.real" "\$@"
EOS
cat > "$SF/bin/run.sh" <<EOS
#!/bin/bash
if [ ! -f "$T/gap2-triggered" ]; then
  : > "$T/gap2-triggered"
  : > "$T/gap2-hold-request"
  GAP_SECOND_SWEEP=1 "$SF/bin/release-holds.sh" > "$T/gap2-out-b" 2>&1 &
  bpid=\$!
  read -r _ < "$T/gap2-go.fifo"
  "$SF/bin/run.real" "\$@"; rc=\$?
  if [ -f "$T/gap2-b-holding" ]; then printf 'release\n' > "$T/gap2-release.fifo"; fi
  wait "\$bpid" 2>/dev/null || true
  exit "\$rc"
fi
exec "$SF/bin/run.real" "\$@"
EOS
chmod +x "$SF/bin/claimctl.sh" "$SF/bin/run.sh"
gap2_rc=0; env GH_TRY_FAST=1 STUB_LINEAR_STATES='{"DEV-271":"Done"}' "$SF/bin/release-holds.sh" > "$T/gap2-out-a" 2>&1 || gap2_rc=$?
mv "$SF/bin/run.real" "$SF/bin/run.sh"; chmod +x "$SF/bin/run.sh"
mv "$SF/bin/claimctl.real" "$SF/bin/claimctl.sh"; chmod +x "$SF/bin/claimctl.sh"
gap2_ok=0
if [ "$gap2_rc" = 0 ] && [ "$(worker_count)" = 1 ] && [ "$(release_log_count)" = 1 ] && [ ! -d "$SF/state/locks/claim-test-app-DEV-254" ] && jq -e '.onHold==false and .stage=="architect"' "$(state_file)" >/dev/null; then gap2_ok=1; fi
if [ "$gap2_ok" != 1 ]; then
  echo "--- no-plan gap sweep failure diagnostics"
  echo "sweep a exit $gap2_rc:"
  cat "$T/gap2-out-a"
  echo "sweep b:"
  cat "$T/gap2-out-b" 2>/dev/null || true
  echo "worker count: $(worker_count)"
  echo "release log count: $(release_log_count)"
fi
ok "a second sweep forced into the no-plan blocker handover gap still starts exactly one worker" "[ $gap2_ok = 1 ]"
ok "the forced no-plan gap second sweep saw the handed-over claim lock held and skipped" "grep -q 'skip DEV-254: claim busy (lock held)' '$T/gap2-out-b'"

# 5d. A released claim whose worker start fails cleanly is reported and left for recover.
defaults; new_claim; reset_comments; rm -rf "$HOME/orca/workspaces/test-app/dev-254-test"; mkdir -p "$HOME/orca/workspaces/test-app/dev-254-test"; clear_logs
"$SF/bin/claimctl.sh" set-stage DEV-254 triage
set_field onHold true; set_field blockerIssue DEV-271
cp "$SF/bin/run.sh" "$T/run.sh.real"
cat > "$SF/bin/run.sh" <<EOS
#!/bin/bash
"$SF/bin/claimctl.sh" unlock "\$1"
exit 1
EOS
chmod +x "$SF/bin/run.sh"
run_release STUB_LINEAR_STATES='{"DEV-271":"Done"}'
cp "$T/run.sh.real" "$SF/bin/run.sh"; chmod +x "$SF/bin/run.sh"
"$SF/bin/recover.sh" --dry > "$T/recover-fail-noplan" 2>&1
ok "no-plan released claim whose worker start fails stays active at the new stage with no lock" "[ \$rc = 0 ] && [ \$(worker_count) = 0 ] && jq -e '.onHold==false and .stage==\"architect\" and (.blockerIssue // null)==null' '$(state_file)' >/dev/null && [ ! -d '$SF/state/locks/claim-test-app-DEV-254' ]"
ok "no-plan failed start prints and logs one did not start a worker line and recover resumes it" "grep -q 'skip DEV-254: DEV-271 settled, stage architect did not start a worker (bin/recover.sh retries it next sweep)' '$T/out' && [ \$(grep -c 'did not start a worker' '$SF/logs/factory.jsonl') = 1 ] && grep -q 'WOULD resume DEV-254' '$T/recover-fail-noplan'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
cp "$SF/bin/run.sh" "$T/run.sh.real"
cat > "$SF/bin/run.sh" <<EOS
#!/bin/bash
"$SF/bin/claimctl.sh" unlock "\$1"
exit 1
EOS
chmod +x "$SF/bin/run.sh"
run_release STUB_PR_STATES='{"19":"merged"}'
cp "$T/run.sh.real" "$SF/bin/run.sh"; chmod +x "$SF/bin/run.sh"
"$SF/bin/recover.sh" --dry > "$T/recover-fail-gate" 2>&1
ok "gate released claim whose worker start fails stays active at dev with no lock" "[ \$rc = 0 ] && [ \$(worker_count) = 0 ] && jq -e '.onHold==false and .stage==\"dev\" and (.overlapPr // null)==null and (.overlapFiles // null)==null and (.blockerIssue // null)==null' '$(state_file)' >/dev/null && [ ! -d '$SF/state/locks/claim-test-app-DEV-254' ]"
ok "gate failed start prints and logs one did not start a worker line and recover resumes it" "grep -q 'skip DEV-254: PR 19 settled, stage dev did not start a worker (bin/recover.sh retries it next sweep)' '$T/out' && [ \$(grep -c 'did not start a worker' '$SF/logs/factory.jsonl') = 1 ] && grep -q 'WOULD resume DEV-254' '$T/recover-fail-gate'"

# 5e. Safety net: an exit 5 stub that leaves the lock behind (the handover-check shape run.sh has before
# its trap) must still end with the lock gone and recovery able to resume.
defaults; new_claim; reset_comments; rm -rf "$HOME/orca/workspaces/test-app/dev-254-test"; mkdir -p "$HOME/orca/workspaces/test-app/dev-254-test"; clear_logs
"$SF/bin/claimctl.sh" set-stage DEV-254 triage
set_field onHold true; set_field blockerIssue DEV-271
cp "$SF/bin/run.sh" "$T/run.sh.real"
printf '#!/bin/bash\nexit 5\n' > "$SF/bin/run.sh"; chmod +x "$SF/bin/run.sh"
run_release STUB_LINEAR_STATES='{"DEV-271":"Done"}'
cp "$T/run.sh.real" "$SF/bin/run.sh"; chmod +x "$SF/bin/run.sh"
"$SF/bin/recover.sh" --dry > "$T/recover-busy-noplan" 2>&1
ok "safety net: no-plan rejected handover releases the claim lock instead of leaking it" "[ \$rc = 0 ] && [ \$(worker_count) = 0 ] && grep -q 'skip DEV-254: stage architect busy; bin/recover.sh retries it on the next sweep' '$T/out' && grep -q 'stage architect busy; bin/recover.sh retries it on the next sweep' '$SF/logs/factory.jsonl' && [ ! -d '$SF/state/locks/claim-test-app-DEV-254' ] && jq -e '.onHold==false and .stage==\"architect\"' '$(state_file)' >/dev/null"
ok "safety net: no-plan exit 5 leaves the claim for recover to resume" "grep -q 'WOULD resume DEV-254' '$T/recover-busy-noplan'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
cp "$SF/bin/run.sh" "$T/run.sh.real"
printf '#!/bin/bash\nexit 5\n' > "$SF/bin/run.sh"; chmod +x "$SF/bin/run.sh"
run_release STUB_PR_STATES='{"19":"merged"}'
cp "$T/run.sh.real" "$SF/bin/run.sh"; chmod +x "$SF/bin/run.sh"
"$SF/bin/recover.sh" --dry > "$T/recover-busy-gate" 2>&1
ok "safety net: gate rejected handover releases the claim lock instead of leaking it" "[ \$rc = 0 ] && [ \$(worker_count) = 0 ] && grep -q 'skip DEV-254: stage dev busy; bin/recover.sh retries it on the next sweep' '$T/out' && grep -q 'stage dev busy; bin/recover.sh retries it on the next sweep' '$SF/logs/factory.jsonl' && [ ! -d '$SF/state/locks/claim-test-app-DEV-254' ] && jq -e '.onHold==false and .stage==\"dev\"' '$(state_file)' >/dev/null"
ok "safety net: gate exit 5 leaves the claim for recover to resume" "grep -q 'WOULD resume DEV-254' '$T/recover-busy-gate'"

# 5e-bis. Exit 5 after run.sh already released the claim lock, as the real busy install or start lock path does.
defaults; new_claim; reset_comments; rm -rf "$HOME/orca/workspaces/test-app/dev-254-test"; mkdir -p "$HOME/orca/workspaces/test-app/dev-254-test"; clear_logs
"$SF/bin/claimctl.sh" set-stage DEV-254 triage
set_field onHold true; set_field blockerIssue DEV-271
cp "$SF/bin/run.sh" "$T/run.sh.real"
cat > "$SF/bin/run.sh" <<EOS
#!/bin/bash
"$SF/bin/claimctl.sh" unlock "\$1" "\${RUN_SH_LOCK_OWNER:-}"
exit 5
EOS
chmod +x "$SF/bin/run.sh"
run_release STUB_LINEAR_STATES='{"DEV-271":"Done"}'
cp "$T/run.sh.real" "$SF/bin/run.sh"; chmod +x "$SF/bin/run.sh"
"$SF/bin/recover.sh" --dry > "$T/recover-exit5-noplan" 2>&1
ok "no-plan exit 5 from a busy lock reports the busy stage and logs it, leaving no lock" "[ \$rc = 0 ] && [ \$(worker_count) = 0 ] && grep -q 'skip DEV-254: stage architect busy; bin/recover.sh retries it on the next sweep' '$T/out' && grep -q 'stage architect busy; bin/recover.sh retries it on the next sweep' '$SF/logs/factory.jsonl' && [ ! -d '$SF/state/locks/claim-test-app-DEV-254' ] && jq -e '.onHold==false and .stage==\"architect\"' '$(state_file)' >/dev/null"
ok "no-plan exit 5 leaves the claim for recover to resume" "grep -q 'WOULD resume DEV-254' '$T/recover-exit5-noplan'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
cp "$SF/bin/run.sh" "$T/run.sh.real"
cat > "$SF/bin/run.sh" <<EOS
#!/bin/bash
"$SF/bin/claimctl.sh" unlock "\$1" "\${RUN_SH_LOCK_OWNER:-}"
exit 5
EOS
chmod +x "$SF/bin/run.sh"
run_release STUB_PR_STATES='{"19":"merged"}'
cp "$T/run.sh.real" "$SF/bin/run.sh"; chmod +x "$SF/bin/run.sh"
"$SF/bin/recover.sh" --dry > "$T/recover-exit5-gate" 2>&1
ok "gate exit 5 from a busy lock reports the busy stage and logs it, leaving no lock" "[ \$rc = 0 ] && [ \$(worker_count) = 0 ] && grep -q 'skip DEV-254: stage dev busy; bin/recover.sh retries it on the next sweep' '$T/out' && grep -q 'stage dev busy; bin/recover.sh retries it on the next sweep' '$SF/logs/factory.jsonl' && [ ! -d '$SF/state/locks/claim-test-app-DEV-254' ] && jq -e '.onHold==false and .stage==\"dev\"' '$(state_file)' >/dev/null"
ok "gate exit 5 leaves the claim for recover to resume" "grep -q 'WOULD resume DEV-254' '$T/recover-exit5-gate'"

# 5f. A run.sh stub that dies before releasing the claim lock: release-holds must release it, report the failure
# and leave the claim for recover, while a lock another sweep now owns must stay.
defaults; new_claim; reset_comments; rm -rf "$HOME/orca/workspaces/test-app/dev-254-test"; mkdir -p "$HOME/orca/workspaces/test-app/dev-254-test"; clear_logs
"$SF/bin/claimctl.sh" set-stage DEV-254 triage
set_field onHold true; set_field blockerIssue DEV-271
cp "$SF/bin/run.sh" "$T/run.sh.real"
printf '#!/bin/bash\nexit 1\n' > "$SF/bin/run.sh"; chmod +x "$SF/bin/run.sh"
run_release STUB_LINEAR_STATES='{"DEV-271":"Done"}'
cp "$T/run.sh.real" "$SF/bin/run.sh"; chmod +x "$SF/bin/run.sh"
"$SF/bin/recover.sh" --dry > "$T/recover-died-noplan" 2>&1
ok "no-plan stub that dies without releasing the lock leaves no lock and recover resumes it" "[ \$rc = 0 ] && [ \$(worker_count) = 0 ] && grep -q 'skip DEV-254: DEV-271 settled, stage architect did not start a worker (bin/recover.sh retries it next sweep)' '$T/out' && grep -q 'did not start a worker' '$SF/logs/factory.jsonl' && [ ! -d '$SF/state/locks/claim-test-app-DEV-254' ] && jq -e '.onHold==false and .stage==\"architect\"' '$(state_file)' >/dev/null && grep -q 'WOULD resume DEV-254' '$T/recover-died-noplan'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
cp "$SF/bin/run.sh" "$T/run.sh.real"
printf '#!/bin/bash\nexit 1\n' > "$SF/bin/run.sh"; chmod +x "$SF/bin/run.sh"
run_release STUB_PR_STATES='{"19":"merged"}'
cp "$T/run.sh.real" "$SF/bin/run.sh"; chmod +x "$SF/bin/run.sh"
"$SF/bin/recover.sh" --dry > "$T/recover-died-gate" 2>&1
ok "gate stub that dies without releasing the lock leaves no lock and recover resumes it" "[ \$rc = 0 ] && [ \$(worker_count) = 0 ] && grep -q 'skip DEV-254: PR 19 settled, stage dev did not start a worker (bin/recover.sh retries it next sweep)' '$T/out' && grep -q 'did not start a worker' '$SF/logs/factory.jsonl' && [ ! -d '$SF/state/locks/claim-test-app-DEV-254' ] && jq -e '.onHold==false and .stage==\"dev\"' '$(state_file)' >/dev/null && grep -q 'WOULD resume DEV-254' '$T/recover-died-gate'"

defaults; new_claim; reset_comments; rm -rf "$HOME/orca/workspaces/test-app/dev-254-test"; mkdir -p "$HOME/orca/workspaces/test-app/dev-254-test"; clear_logs
"$SF/bin/claimctl.sh" set-stage DEV-254 triage
set_field onHold true; set_field blockerIssue DEV-271
cp "$SF/bin/run.sh" "$T/run.sh.real"
cat > "$SF/bin/run.sh" <<EOS
#!/bin/bash
"$SF/bin/claimctl.sh" unlock "\$1" "\$RUN_SH_LOCK_OWNER"
CLAIM_LOCK_OWNER=other-sweep "$SF/bin/claimctl.sh" lock "\$1"
exit 1
EOS
chmod +x "$SF/bin/run.sh"
run_release STUB_LINEAR_STATES='{"DEV-271":"Done"}'
cp "$T/run.sh.real" "$SF/bin/run.sh"; chmod +x "$SF/bin/run.sh"
ok "no-plan failed start keeps a claim lock another sweep owns" "[ \$rc = 0 ] && [ \$(worker_count) = 0 ] && [ -d '$SF/state/locks/claim-test-app-DEV-254' ] && [ \"\$(jq -r .owner '$SF/state/locks/claim-test-app-DEV-254/owner.json')\" = other-sweep ] && grep -q 'did not start a worker' '$T/out'"
rm -rf "$SF/state/locks/claim-test-app-DEV-254"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
cp "$SF/bin/run.sh" "$T/run.sh.real"
cat > "$SF/bin/run.sh" <<EOS
#!/bin/bash
"$SF/bin/claimctl.sh" unlock "\$1" "\$RUN_SH_LOCK_OWNER"
CLAIM_LOCK_OWNER=other-sweep "$SF/bin/claimctl.sh" lock "\$1"
exit 1
EOS
chmod +x "$SF/bin/run.sh"
run_release STUB_PR_STATES='{"19":"merged"}'
cp "$T/run.sh.real" "$SF/bin/run.sh"; chmod +x "$SF/bin/run.sh"
ok "gate failed start keeps a claim lock another sweep owns" "[ \$rc = 0 ] && [ \$(worker_count) = 0 ] && [ -d '$SF/state/locks/claim-test-app-DEV-254' ] && [ \"\$(jq -r .owner '$SF/state/locks/claim-test-app-DEV-254/owner.json')\" = other-sweep ] && grep -q 'did not start a worker' '$T/out'"
rm -rf "$SF/state/locks/claim-test-app-DEV-254"

# 5g. A run.sh killed by a signal (exit 143) is an unknown start result: keep the claim active at
# the new stage with the hold cleared, start nothing else, and never report a clean failure.
defaults; new_claim; reset_comments; rm -rf "$HOME/orca/workspaces/test-app/dev-254-test"; mkdir -p "$HOME/orca/workspaces/test-app/dev-254-test"; clear_logs
"$SF/bin/claimctl.sh" set-stage DEV-254 triage
set_field onHold true; set_field blockerIssue DEV-271
cp "$SF/bin/run.sh" "$T/run.sh.real"
cat > "$SF/bin/run.sh" <<EOS
#!/bin/bash
"$SF/bin/claimctl.sh" unlock "\$1" "\${RUN_SH_LOCK_OWNER:-}"
exit 143
EOS
chmod +x "$SF/bin/run.sh"
run_release STUB_LINEAR_STATES='{"DEV-271":"Done"}'
cp "$T/run.sh.real" "$SF/bin/run.sh"; chmod +x "$SF/bin/run.sh"
ok "no-plan signal exit 143 keeps the claim active at architect with the hold cleared and no worker started" "[ \$rc = 0 ] && [ \$(worker_count) = 0 ] && jq -e '.onHold==false and .stage==\"architect\" and (.blockerIssue // null)==null' '$(state_file)' >/dev/null && [ ! -d '$SF/state/locks/claim-test-app-DEV-254' ]"
ok "no-plan signal exit 143 prints and logs one unknown start line naming a possibly running worker" "grep -q 'skip DEV-254: stage architect start result unknown (killed by signal, exit 143; worker may be running); leaving the claim active for the next sweep' '$T/out' && [ \$(grep -c 'start result unknown (killed by signal, exit 143; worker may be running)' '$SF/logs/factory.jsonl') = 1 ]"
ok "no-plan signal exit 143 prints and logs no did not start a worker line" "! grep -q 'did not start a worker' '$T/out' && ! grep -q 'did not start a worker' '$SF/logs/factory.jsonl'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
cp "$SF/bin/run.sh" "$T/run.sh.real"
cat > "$SF/bin/run.sh" <<EOS
#!/bin/bash
"$SF/bin/claimctl.sh" unlock "\$1" "\${RUN_SH_LOCK_OWNER:-}"
exit 143
EOS
chmod +x "$SF/bin/run.sh"
run_release STUB_PR_STATES='{"19":"merged"}'
cp "$T/run.sh.real" "$SF/bin/run.sh"; chmod +x "$SF/bin/run.sh"
ok "gate signal exit 143 keeps the claim active at dev with the hold cleared and no worker started" "[ \$rc = 0 ] && [ \$(worker_count) = 0 ] && jq -e '.onHold==false and .stage==\"dev\" and (.overlapPr // null)==null and (.overlapFiles // null)==null' '$(state_file)' >/dev/null && [ ! -d '$SF/state/locks/claim-test-app-DEV-254' ]"
ok "gate signal exit 143 prints and logs one unknown start line naming a possibly running worker" "grep -q 'skip DEV-254: stage dev start result unknown (killed by signal, exit 143; worker may be running); leaving the claim active for the next sweep' '$T/out' && [ \$(grep -c 'start result unknown (killed by signal, exit 143; worker may be running)' '$SF/logs/factory.jsonl') = 1 ]"
ok "gate signal exit 143 prints and logs no did not start a worker line" "! grep -q 'did not start a worker' '$T/out' && ! grep -q 'did not start a worker' '$SF/logs/factory.jsonl'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
cp "$(state_file)" "$T/before.json"
: > "$STUB_LOG"
env GH_TRY_FAST=1 STUB_PR_STATES='{"19":"merged"}' "$SF/bin/release-holds.sh" --dry > "$T/out" 2> "$T/err"; rc=$?
ok "--dry on a releasable claim changes nothing and starts nothing" "[ $rc = 0 ] && cmp -s '$(state_file)' '$T/before.json' && [ \$(worker_count) = 0 ] && [ \$(release_log_count) = 0 ] && grep -q 'WOULD release DEV-254' '$T/out'"
ok "--dry does not rerun the overlap gate" "! grep -q '^gh pr list ' '$STUB_LOG'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
"$SF/bin/claimctl.sh" set-stage DEV-254 qa
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
cp "$P" "$T/pol.bak"
jq '.models["code-reviewer"]=["stub/reviewer-model","stub/b"]' "$P" > "$T/p" && mv "$T/p" "$P"
run_release STUB_PR_STATES='{"19":"merged"}'
ok "release starts the next stage with that stage's model" "[ \$rc = 0 ] && jq -e '.onHold==false and .stage==\"review\"' '$(state_file)' >/dev/null && [ \$(worker_count) = 1 ] && grep -q '^orca orchestration worker-start .*--model stub/reviewer-model ' '$STUB_LOG'"
mv "$T/pol.bak" "$P"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
add_claim DEV-271 dev
set_field onHold true; set_field blockerIssue DEV-271
cp "$(state_file)" "$T/before.json"
run_release STUB_LINEAR_STATES='{"DEV-271":"Done"}' STUB_LIST_FAIL=1
ok "blocker gate exit 2 leaves blockerIssue and onHold untouched with no worker" "[ \$rc = 0 ] && cmp -s '$(state_file)' '$T/before.json' && jq -e '.onHold==true and .blockerIssue==\"DEV-271\" and .stage==\"spec\"' '$(state_file)' >/dev/null && [ \$(worker_count) = 0 ]"
ok "blocker gate exit 2 logs one skip, never a release" "grep -q 'skip DEV-254: gate could not decide' '$T/out' && [ \$(release_log_count) = 1 ] && ! grep -q '\"result\":\"released' '$SF/logs/factory.jsonl'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
add_claim DEV-271 dev
set_field onHold true; set_field blockerIssue DEV-271
run_release STUB_LINEAR_STATES='{"DEV-271":"Done"}' STUB_PRS='[{"number":20,"state":"open","headBranch":"outside/new","files":[{"path":"bin/merge.sh"}]}]'
ok "settled blocker hold re-held by the gate names the new blocker and clears stale blockerIssue" "[ \$rc = 0 ] && jq -e '.onHold==true and (.blockerIssue // null)==null and .overlapPr==20 and .overlapFiles==\"bin/merge.sh\"' '$(state_file)' >/dev/null && [ \$(worker_count) = 0 ] && grep -q 'held DEV-254: now waiting for PR 20' '$T/out'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; write_claim_plan DEV-271 'bin/merge.sh'; clear_logs
add_claim DEV-271 dev
set_field onHold true; set_field overlapIssue DEV-271; set_field overlapFiles bin/merge.sh
run_release STUB_LINEAR_STATES='{"DEV-271":"Done"}'
ok "settled blocker with an active local overlapping claim releases and starts the developer" "[ \$rc = 0 ] && jq -e '.onHold==false and (.overlapIssue // null)==null and (.overlapFiles // null)==null and .stage==\"dev\"' '$(state_file)' >/dev/null && [ \$(worker_count) = 1 ] && grep -q 'released DEV-254: DEV-271 settled, starting dev' '$T/out'"
ok "settled blocker with an active local claim logs one release line" "[ \$(release_log_count) = 1 ]"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
add_claim DEV-255 dev
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
cp "$(state_file)" "$T/before.json"; cp "$P" "$T/pol.bak"
jq '.limits.maxConcurrentImplementations=1' "$P" > "$T/p" && mv "$T/p" "$P"
run_release STUB_PR_STATES='{"19":"merged"}'
ok "a full global implementation cap leaves a settled hold parked with no worker" "[ \$rc = 0 ] && cmp -s '$(state_file)' '$T/before.json' && [ \$(worker_count) = 0 ] && grep -q 'waiting for a free implementation slot (1 active, limit 1)' '$T/out'"
ok "a claim parked for capacity does not rerun the gate or log a release" "! grep -q '^gh pr list ' '$STUB_LOG' && [ \$(release_log_count) = 0 ]"
rm -rf "$SF/state/claims/test-app/DEV-255"
run_release STUB_PR_STATES='{"19":"merged"}'
ok "a free global implementation slot releases the parked hold and starts one worker" "[ \$rc = 0 ] && jq -e '.onHold==false and .stage==\"dev\"' '$(state_file)' >/dev/null && [ \$(worker_count) = 1 ] && [ \$(release_log_count) = 1 ]"
mv "$T/pol.bak" "$P"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
add_claim DEV-255 dev
"$SF/bin/claimctl.sh" set-field DEV-255 onHold true; "$SF/bin/claimctl.sh" set-field DEV-255 overlapPr 19; "$SF/bin/claimctl.sh" set-field DEV-255 overlapFiles bin/merge.sh
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
cp "$P" "$T/pol.bak"
jq '.limits.maxConcurrentImplementations=1' "$P" > "$T/p" && mv "$T/p" "$P"
run_release STUB_PR_STATES='{"19":"merged"}'
ok "two settled holds under a cap of one release only one and leave the other held" "[ \$rc = 0 ] && [ \$(worker_count) = 1 ] && jq -e '.onHold==false and .stage==\"dev\"' '$(state_file)' >/dev/null && jq -e '.onHold==true and .overlapPr==19' '$(claim_state DEV-255)' >/dev/null && [ \$(release_log_count) = 1 ]"
mv "$T/pol.bak" "$P"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
add_claim DEV-271 dev
set_field onHold true; set_field blockerIssue DEV-271
cp "$P" "$T/pol.bak"
jq '.repositories["Second App"] = (.repositories["Test App"] + {github:"acme/second-app", slug:"second-app"})' "$P" > "$T/p" && mv "$T/p" "$P"
mkdir -p "$SF/state/claims/second-app"
mv "$SF/state/claims/test-app/DEV-271" "$SF/state/claims/second-app/DEV-271"
jq '.repo="acme/second-app"' "$SF/state/claims/second-app/DEV-271/state.json" > "$T/s2" && mv "$T/s2" "$SF/state/claims/second-app/DEV-271/state.json"
cp "$(state_file)" "$T/before.json"
run_release STUB_LINEAR_STATE='In Progress'
ok "a blocker active in another repository is not released before Linear says it settled" "[ \$rc = 0 ] && cmp -s '$(state_file)' '$T/before.json' && [ \$(worker_count) = 0 ] && grep -q 'waiting for DEV-271' '$T/out' && grep -q '^orca linear issue DEV-271 --json' '$STUB_LOG'"
rm -rf "$SF/state/claims/second-app"; mv "$T/pol.bak" "$P"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapIssue DEV-271; set_field overlapFiles bin/merge.sh
cp "$P" "$T/pol.bak"
jq '.repositories["Second App"] = (.repositories["Test App"] + {github:"acme/second-app", slug:"second-app"})' "$P" > "$T/p" && mv "$T/p" "$P"
mkdir -p "$SF/state/claims/second-app/DEV-271"
printf '%s\n' '{"issue":"DEV-271","repo":"acme/second-app","stage":"dev","startedAt":"2026-01-01T00:00:00Z","stageStartedAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z"}' > "$SF/state/claims/second-app/DEV-271/state.json"
cp "$(state_file)" "$T/before.json"
run_release STUB_LINEAR_STATE='In Progress'
ok "an overlap hold on a ticket active in another repository waits for Linear state" "[ \$rc = 0 ] && cmp -s '$(state_file)' '$T/before.json' && [ \$(worker_count) = 0 ] && grep -q 'waiting for DEV-271' '$T/out' && grep -q '^orca linear issue DEV-271 --json' '$STUB_LOG'"
run_release STUB_LINEAR_STATES='{"DEV-271":"Done"}'
ok "an overlap hold on a Done ticket active in another repository releases and starts the developer" "[ \$rc = 0 ] && jq -e '.onHold==false and (.overlapIssue // null)==null and .stage==\"dev\"' '$(state_file)' >/dev/null && [ \$(worker_count) = 1 ]"
rm -rf "$SF/state/claims/second-app"; mv "$T/pol.bak" "$P"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
cp "$(state_file)" "$T/before.json"
run_release STUB_PR_STATES='{"19":"merged"}' STUB_LINEAR_STATE='Done'
ok "a Done held ticket keeps its hold and starts no worker" "[ \$rc = 0 ] && cmp -s '$(state_file)' '$T/before.json' && [ \$(worker_count) = 0 ] && ! grep -q '^gh pr list ' '$STUB_LOG'"
ok "a Done held ticket logs one cleanup skip line" "grep -q 'skip DEV-254: ticket is Done' '$T/out' && grep -q 'cleanup/finish' '$T/out' && [ \$(release_log_count) = 1 ] && ! grep -q '\"result\":\"released' '$SF/logs/factory.jsonl'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
cp "$(state_file)" "$T/before.json"
run_release STUB_PR_STATES='{"19":"merged"}' STUB_LINEAR_STATE='Canceled'
ok "a Canceled held ticket keeps its hold and starts no worker" "[ \$rc = 0 ] && cmp -s '$(state_file)' '$T/before.json' && [ \$(worker_count) = 0 ] && grep -q 'skip DEV-254: ticket is Canceled' '$T/out' && [ \$(release_log_count) = 1 ]"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
cp "$(state_file)" "$T/before.json"
run_release STUB_PR_STATES='{"19":"merged"}' STUB_LINEAR_FAIL=1
ok "unreadable held ticket state fails closed with no worker" "[ \$rc = 0 ] && cmp -s '$(state_file)' '$T/before.json' && [ \$(worker_count) = 0 ] && grep -q 'skip DEV-254: cannot read Linear issue DEV-254' '$T/out' && grep -q 'simulated Linear read failure' '$T/out' && [ \$(release_log_count) = 1 ]"

summary_check() { # NAME EXPECT_WD EXPECT_RC [FIELD VALUE]...
  local name=$1 exp_w=$2 exp_r=$3; shift 3
  new_claim; clear_logs
  "$SF/bin/claimctl.sh" set-field DEV-254 onHold true
  while [ $# -gt 0 ]; do "$SF/bin/claimctl.sh" set-field DEV-254 "$1" "$2"; shift 2; done
  "$SF/bin/watchdog.sh" --dry > "$T/wd" 2>&1
  "$SF/bin/recover.sh" --dry > "$T/rc" 2>&1
  ok "$name watchdog names the blocker and never times out" "grep -qF '$exp_w' '$T/wd' && ! grep -q 'WOULD release DEV-254' '$T/wd'"
  case "$exp_w" in
    *"parked on owner decision"*) ok "$name recover keeps the owner decision hold" "grep -qF '$exp_r' '$T/rc' && ! grep -q 'WOULD resume DEV-254' '$T/rc' && ! grep -q 'WOULD reset DEV-254' '$T/rc' && ! grep -q 'WOULD release DEV-254' '$T/rc'";;
    *"no automatic release"*) ok "$name recover names the recorded wait and never relaunches" "grep -qF '$exp_r' '$T/rc' && ! grep -q 'parked on owner decision' '$T/wd' && ! grep -q 'parked on owner decision' '$T/rc' && ! grep -q 'bin/release-holds.sh handles it' '$T/rc' && ! grep -q 'WOULD resume DEV-254' '$T/rc' && ! grep -q 'WOULD reset DEV-254' '$T/rc' && ! grep -q 'WOULD release DEV-254' '$T/rc'";;
    *) ok "$name recover names the blocker and never relaunches" "grep -qF '$exp_r' '$T/rc' && ! grep -q 'parked on owner decision' '$T/wd' && ! grep -q 'parked on owner decision' '$T/rc' && ! grep -q 'WOULD resume DEV-254' '$T/rc' && ! grep -q 'WOULD reset DEV-254' '$T/rc' && ! grep -q 'WOULD release DEV-254' '$T/rc'";;
  esac
}
summary_check "overlap PR hold" "ok DEV-254: waiting for PR 19 (no timeout)" "skip DEV-254: waiting for PR 19 (bin/release-holds.sh handles it)" overlapPr 19 overlapFiles bin/merge.sh
summary_check "overlap ticket hold" "ok DEV-254: waiting for DEV-255 (no timeout)" "skip DEV-254: waiting for DEV-255 (bin/release-holds.sh handles it)" overlapIssue DEV-255 overlapFiles bin/merge.sh
summary_check "blocker ticket hold" "ok DEV-254: waiting for DEV-271 (no timeout)" "skip DEV-254: waiting for DEV-271 (bin/release-holds.sh handles it)" blockerIssue DEV-271
summary_check "owner decision hold" "ok DEV-254: parked on owner decision (no timeout)" "skip DEV-254: parked on owner decision (no recovery)"
summary_check "recorded PR wait hold" "ok DEV-254: parked waiting for PR 19 (no timeout, no automatic release)" "skip DEV-254: parked waiting for PR 19 (no recovery, no automatic release)" waitingForPr 19
summary_check "recorded ticket wait hold" "ok DEV-254: parked waiting for DEV-271 (no timeout, no automatic release)" "skip DEV-254: parked waiting for DEV-271 (no recovery, no automatic release)" waitingForIssue DEV-271

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
cp "$SF/bin/claimctl.sh" "$T/claimctl.real"
printf '#!/bin/bash\n[ "$1" = active ] && [ "$#" = 1 ] && [ -n "${FACTORY_PROJECT:-}" ] && { echo "simulated claimctl active failure" >&2; exit 1; }\nexec "%s" "$@"\n' "$T/claimctl.real" > "$SF/bin/claimctl.sh"; chmod +x "$SF/bin/claimctl.sh"
rc=0; env GH_TRY_FAST=1 "$SF/bin/release-holds.sh" > "$T/active-fail-out" 2> "$T/active-fail-err" || rc=$?
mv "$T/claimctl.real" "$SF/bin/claimctl.sh"
ok "a failed claimctl.sh active exits 2, never a quiet no held claims" "[ \$rc = 2 ] && grep -q 'cannot list active claims' '$T/active-fail-err' && ! grep -q 'no held claims' '$T/active-fail-out'"

defaults; new_claim; reset_comments; rm -rf "$HOME/orca/workspaces/test-app/dev-254-test"; mkdir -p "$HOME/orca/workspaces/test-app/dev-254-test"; clear_logs
"$SF/bin/claimctl.sh" set-stage DEV-254 triage
set_field onHold true; set_field blockerIssue DEV-271; set_field attempts 1
cp "$SF/bin/run.sh" "$T/run.sh.real"
rm -f "$T/run-called"
cat > "$SF/bin/run.sh" <<EOS
#!/bin/bash
: > "$T/run-called"
"$SF/bin/claimctl.sh" unlock "\$1"
exit 6
EOS
chmod +x "$SF/bin/run.sh"
run_release STUB_LINEAR_STATES='{"DEV-271":"Done"}'
cp "$T/run.sh.real" "$SF/bin/run.sh"; chmod +x "$SF/bin/run.sh"
ok "no-plan release exit 6: sweep exits 0 and calls run.sh with no worker started" "[ \$rc = 0 ] && [ -f '$T/run-called' ] && [ \$(worker_count) = 0 ]"
ok "no-plan release exit 6: charges no attempt and parks the claim onHold at the next stage" "jq -e '.attempts==1 and .stage==\"architect\" and .onHold==true and (.blockerIssue // null)==null' '$(state_file)' >/dev/null"
ok "no-plan release exit 6: releases the claim lock and logs no failure" "[ ! -d '$SF/state/locks/claim-test-app-DEV-254' ] && grep -q 'skip DEV-254: stage architect at the review round limit' '$T/out' && ! grep -qi 'failed' '$T/out' && ! grep -qi 'failed' '$SF/logs/factory.jsonl'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh; set_field attempts 1
cp "$SF/bin/run.sh" "$T/run.sh.real"
rm -f "$T/run-called"
cat > "$SF/bin/run.sh" <<EOS
#!/bin/bash
: > "$T/run-called"
"$SF/bin/claimctl.sh" unlock "\$1"
exit 6
EOS
chmod +x "$SF/bin/run.sh"
run_release STUB_PR_STATES='{"19":"merged"}'
cp "$T/run.sh.real" "$SF/bin/run.sh"; chmod +x "$SF/bin/run.sh"
ok "gate release exit 6: sweep exits 0 and calls run.sh with no worker started" "[ \$rc = 0 ] && [ -f '$T/run-called' ] && [ \$(worker_count) = 0 ]"
ok "gate release exit 6: charges no attempt and parks the claim onHold at dev" "jq -e '.attempts==1 and .stage==\"dev\" and .onHold==true and (.overlapPr // null)==null and (.overlapFiles // null)==null' '$(state_file)' >/dev/null"
ok "gate release exit 6: releases the claim lock and logs no failure" "[ ! -d '$SF/state/locks/claim-test-app-DEV-254' ] && grep -q 'skip DEV-254: stage dev at the review round limit' '$T/out' && ! grep -qi 'failed' '$T/out' && ! grep -qi 'failed' '$SF/logs/factory.jsonl'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh; set_field attempts 1
cp "$SF/bin/run.sh" "$T/run.sh.real"
rm -f "$T/run-called"
cat > "$SF/bin/run.sh" <<EOS
#!/bin/bash
: > "$T/run-called"
"$SF/bin/claimctl.sh" unlock "\$1"
exit 10
EOS
chmod +x "$SF/bin/run.sh"
run_release STUB_PR_STATES='{"19":"merged"}'
cp "$T/run.sh.real" "$SF/bin/run.sh"; chmod +x "$SF/bin/run.sh"
ok "gate release exit 10: sweep exits 0 and calls run.sh with no worker started" "[ \$rc = 0 ] && [ -f '$T/run-called' ] && [ \$(worker_count) = 0 ]"
ok "gate release exit 10: charges no attempt, clears the hold and does not park onHold" "jq -e '.attempts==1 and .stage==\"dev\" and (.onHold // false)==false and (.overlapPr // null)==null and (.overlapFiles // null)==null' '$(state_file)' >/dev/null"
ok "gate release exit 10: releases the claim lock, prints and logs a skip and reports no failure" "[ ! -d '$SF/state/locks/claim-test-app-DEV-254' ] && grep -q 'skip DEV-254: stage dev handled by the plan size check' '$T/out' && grep -q 'handled by the plan size check' '$SF/logs/factory.jsonl' && ! grep -qi 'failed' '$T/out' && ! grep -qi 'failed' '$SF/logs/factory.jsonl'"

defaults; new_claim; reset_comments; rm -rf "$HOME/orca/workspaces/test-app/dev-254-test"; mkdir -p "$HOME/orca/workspaces/test-app/dev-254-test"; clear_logs
"$SF/bin/claimctl.sh" set-stage DEV-254 triage
set_field onHold true; set_field blockerIssue DEV-271; set_field attempts 1
cp "$SF/bin/run.sh" "$T/run.sh.real"
rm -f "$T/run-called"
cat > "$SF/bin/run.sh" <<EOS
#!/bin/bash
: > "$T/run-called"
"$SF/bin/claimctl.sh" unlock "\$1"
exit 10
EOS
chmod +x "$SF/bin/run.sh"
run_release STUB_LINEAR_STATES='{"DEV-271":"Done"}'
cp "$T/run.sh.real" "$SF/bin/run.sh"; chmod +x "$SF/bin/run.sh"
ok "no-plan release exit 10: sweep exits 0 and calls run.sh with no worker started" "[ \$rc = 0 ] && [ -f '$T/run-called' ] && [ \$(worker_count) = 0 ]"
ok "no-plan release exit 10: charges no attempt and does not park onHold" "jq -e '.attempts==1 and .stage==\"architect\" and (.onHold // false)==false and (.blockerIssue // null)==null' '$(state_file)' >/dev/null"
ok "no-plan release exit 10: releases the claim lock, prints and logs a skip and reports no failure" "[ ! -d '$SF/state/locks/claim-test-app-DEV-254' ] && grep -q 'skip DEV-254: stage architect handled by the plan size check' '$T/out' && grep -q 'handled by the plan size check' '$SF/logs/factory.jsonl' && ! grep -qi 'failed' '$T/out' && ! grep -qi 'failed' '$SF/logs/factory.jsonl'"

echo "--- the install lock fences parked claim resumes"
defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'; clear_logs
set_field onHold true; set_field overlapPr 19; set_field overlapFiles bin/merge.sh
cp "$(state_file)" "$T/before.json"
"$SF/bin/lock.sh" acquire install suite-owner 90 || exit 2
run_release STUB_PR_STATES='{"19":"merged"}'
ok "install lock held: release-holds skips the parked claim and starts no worker" "[ \$rc = 0 ] && cmp -s '$(state_file)' '$T/before.json' && [ \$(worker_count) = 0 ] && grep -q 'skip DEV-254: capacity lock busy' '$T/out'"
rc=0; "$SF/bin/lock.sh" acquire start-test-app-DEV-254 runactor >/dev/null 2>&1 || rc=$?
ok "worker start lock acquisition refuses while the install lock is held" "[ $rc = 1 ] && [ ! -d '$SF/state/locks/start-test-app-DEV-254' ]"
rc=0; "$SF/bin/lock.sh" acquire capacity cap-actor >/dev/null 2>&1 || rc=$?
ok "capacity lock acquisition refuses while the install lock is held" "[ $rc = 1 ] && [ ! -d '$SF/state/locks/capacity' ]"
"$SF/bin/lock.sh" release install suite-owner
run_release STUB_PR_STATES='{"19":"merged"}'
ok "install lock released: the parked claim resumes and starts one worker" "[ \$rc = 0 ] && jq -e '.onHold==false and .stage==\"dev\"' '$(state_file)' >/dev/null && [ \$(worker_count) = 1 ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
