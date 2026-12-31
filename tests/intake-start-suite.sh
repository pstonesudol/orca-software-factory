#!/bin/bash
# tests/intake-start-suite.sh [REPO_DIR]
# Stub suite for bin/eligible.sh and bin/intake-start.sh: one claim, one worktree and one worker by script,
# priority order, both caps, excluded/blocked/unreadable/paused tickets, parallel claims and every run.sh exit code.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-intake-start.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co" "$T/issues"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" STUB_LOG="$T/calls" GH_TRY_FAST=1
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
case "$1 $2" in "auth status") exit 0;; esac
echo '[]'
exit 0
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "terminal show") echo '{"ok":true,"result":{"terminal":{"connected":true,"writable":true}}}'; exit 0;;
  "terminal create") echo '{"ok":true,"result":{"terminal":{"handle":"term_t"}}}'; exit 0;;
  "linear list-issues")
    prev=""; proj=""
    for a in "$@"; do [ "$prev" = --project ] && proj="$a"; prev="$a"; done
    if [ -n "${STUB_LIST_FAIL_PROJECT:-}" ] && [ "$proj" = "$STUB_LIST_FAIL_PROJECT" ]; then echo "simulated list failure" >&2; exit 1; fi
    if [ -n "${STUB_ISSUES_FILE:-}" ] && [ -f "$STUB_ISSUES_FILE" ]; then cat "$STUB_ISSUES_FILE"; else echo '{"result":{"issues":[]}}'; fi; exit 0;;
  "linear issue")
    key="$3"
    if [ "$key" = "${STUB_UNREADABLE_KEY:-}" ]; then echo "simulated read failure" >&2; exit 1; fi
    rel='[]'
    if [ -f "$STUB_REL_DIR/$key.json" ]; then rel=$(cat "$STUB_REL_DIR/$key.json"); fi
    echo '{"result":{"issue":{"identifier":"'"$key"'","title":"A clear ticket title for testing","description":"A clear ticket description long enough for the stage spec builder to accept it.","state":{"name":"Todo"},"labels":[],"assignee":{"name":"Owner"}},"relations":'"$rel"',"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}'; exit 0;;
  "linear status")
    if [ "${STUB_STATUS_FAIL:-0}" = 1 ]; then echo "status write failed" >&2; exit 1; fi
    echo "Set $3 to ${5:-Done}"; exit 0;;
  "linear comment")
    if [ "${STUB_RECOVER_ON_COMMENT:-0}" = 1 ]; then
      SF="$HOME/.orca/software-factory"
      "$SF/bin/recover.sh" > "${STUB_RECOVER_LOG:-/dev/null}" 2>&1 || true
    fi
    if [ "${STUB_COMMENT_FAIL:-0}" = 1 ]; then echo "comment write failed" >&2; exit 1; fi
    exit 0;;
  "linear label")
    if [ "${STUB_LABEL_FAIL:-0}" = 1 ]; then echo "label write failed" >&2; exit 1; fi
    exit 0;;
  "worktree create")
    [ "${STUB_WORKTREE_FAIL:-0}" = 1 ] && { echo "create failed" >&2; exit 1; }
    name=""; prev=""
    for a in "$@"; do [ "$prev" = --name ] && name="$a"; prev="$a"; done
    mkdir -p "$HOME/orca/workspaces/test-app/$name"; exit 0;;
  "worktree set") exit 0;;
  "orchestration worker-list") echo '{"ok":true,"result":{"workers":[],"scope":{"source":"all"},"nextCursor":null}}'; exit 0;;
  "orchestration worker-start") echo '{"ok":true,"result":{"dispatchId":"disp-intake-1"}}'; exit 0;;
esac
exit 0
EOS
chmod +x "$T/stub/"*
git init -q -b main "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/init.log" 2>&1 || { cat "$T/init.log"; exit 1; }
SF="$HOME/.orca/software-factory"; P="$SF/intake-policy.json"
jq '.enabled=true | .models |= with_entries(.value=["stub/dev"]) | .limits.maxConcurrentImplementations=5 | .limits.maxHeldClaims=10 | .linear.excludedTitlePrefixes=["[TEST]"]' "$P" > "$T/p" && mv "$T/p" "$P"
cp "$P" "$T/policy.base"
# stub run.sh and skip.sh so no worker is really started
cat > "$SF/bin/run.sh" <<'EOS'
#!/bin/bash
echo "run.sh $* rc=${STUB_RUN_RC:-0} handover=${RUN_SH_LOCK_OWNER:-}" >> "$STUB_LOG"
if [ -n "${RUN_SH_LOCK_OWNER:-}" ]; then
  "$HOME/.orca/software-factory/bin/claimctl.sh" unlock "$1" "$RUN_SH_LOCK_OWNER" >/dev/null 2>&1 || true
fi
exit "${STUB_RUN_RC:-0}"
EOS
cat > "$SF/bin/skip.sh" <<'EOS'
#!/bin/bash
echo "skip.sh $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SF/bin/run.sh" "$SF/bin/skip.sh"
cp "$SF/bin/run.sh" "$T/run.stub"
reset_case() {
  cp "$T/policy.base" "$P"
  rm -rf "$SF/state/claims" "$SF/state/sweeps" "$HOME/orca" "$SF/state/ideas"
  rm -f "$SF/state/intake-pause.json" "$SF/state/projects.json" "$SF/state/intake-start-backoff.json"
  export STUB_REL_DIR="$T/rels"; mkdir -p "$STUB_REL_DIR"; rm -f "$STUB_REL_DIR"/*.json
  unset STUB_ISSUES_FILE STUB_UNREADABLE_KEY STUB_RUN_RC STUB_WORKTREE_FAIL STUB_STATUS_FAIL STUB_COMMENT_FAIL STUB_LABEL_FAIL STUB_LIST_FAIL_PROJECT STUB_RECOVER_ON_COMMENT STUB_RECOVER_LOG
  : > "$STUB_LOG"
}
issues() { printf '%s\n' "$1" > "$T/issues/current.json"; export STUB_ISSUES_FILE="$T/issues/current.json"; }
ISSUE1='{"identifier":"ENG-1","priority":2,"createdAt":"2026-01-02T00:00:00Z","labels":[],"title":"First"}'
ISSUE2='{"identifier":"ENG-2","priority":0,"createdAt":"2026-01-01T00:00:00Z","labels":[],"title":"Second"}'
run() { rc=0; "$SF/bin/intake-start.sh" > "$T/out" 2> "$T/err" || rc=$?; }

reset_case; issues '{"result":{"issues":['"$ISSUE2"','"$ISSUE1"']}}'
run
ok "eligible tickets are ordered by priority with none last" "[ \"\$(grep '^claimed ' '$T/out' | tr '\\n' ' ')\" = 'claimed ENG-1 claimed ENG-2 ' ]"
ok "each clear ticket gets one worktree and one first stage worker with no session" "[ $rc = 0 ] && grep -q '^orca worktree create .*--name eng-1-work .*--branch factory/ENG-1' '$STUB_LOG' && grep -q '^run.sh ENG-1 triage stub/dev rc=0' '$STUB_LOG' && grep -q '^run.sh ENG-2 triage stub/dev rc=0' '$STUB_LOG' && [ \$(grep -c '^orca linear comment add ENG-1 --body Claimed by Software Factory' '$STUB_LOG') = 1 ] && [ -d '$SF/state/claims/test-app/ENG-1' ]"
ok "started counts are printed for the sweep log" "[ \$(grep -c '^started ' '$T/out') = 2 ]"
ok "intake hands its per-ticket claim lock to run.sh and the start releases it" "grep -q '^run.sh ENG-1 triage stub/dev rc=0 handover=intake-start-ENG-1-' '$STUB_LOG' && [ ! -d '$SF/state/locks/claim-test-app-ENG-1' ]"

reset_case; issues '{"result":{"issues":['"$ISSUE1"','"$ISSUE2"']}}'
jq '.limits.maxConcurrentImplementations=1' "$P" > "$T/p" && mv "$T/p" "$P"
run
ok "the concurrency cap stops and claims only one ticket" "[ $rc = 0 ] && [ \$(grep -c '^claimed ' '$T/out') = 1 ] && grep -q '^claimed ENG-1' '$T/out' && [ ! -d '$SF/state/claims/test-app/ENG-2' ]"

reset_case; issues '{"result":{"issues":['"$ISSUE1"']}}'
jq '.limits.maxHeldClaims=1' "$P" > "$T/p" && mv "$T/p" "$P"
mkdir -p "$SF/state/claims/test-app/ENG-9"; printf '%s\n' '{"issue":"ENG-9","repo":"acme/test-app","stage":"dev","onHold":true,"attempts":0,"stageStartedAt":"2026-01-01T00:00:00Z"}' > "$SF/state/claims/test-app/ENG-9/state.json"
run
ok "the held cap stops and claims nothing" "[ $rc = 0 ] && ! grep -q '^claimed ' '$T/out' && [ ! -d '$SF/state/claims/test-app/ENG-1' ]"

reset_case; issues '{"result":{"issues":[{"identifier":"ENG-1","priority":1,"createdAt":"2026-01-01T00:00:00Z","labels":[],"title":"Blocked"},{"identifier":"ENG-2","priority":2,"createdAt":"2026-01-01T00:00:00Z","labels":[{"name":"needs-human"}],"title":"Excluded label"},{"identifier":"ENG-3","priority":2,"createdAt":"2026-01-01T00:00:00Z","labels":[],"title":"[TEST] Excluded prefix"},{"identifier":"ENG-4","priority":2,"createdAt":"2026-01-01T00:00:00Z","labels":[],"title":"Unreadable"}]}}'
export STUB_UNREADABLE_KEY=ENG-4
printf '%s\n' '[{"type":"blocks","direction":"inbound","relatedIssue":{"identifier":"ENG-10","state":{"name":"In Progress"}}}]' > "$STUB_REL_DIR/ENG-1.json"
run
ok "blocked, excluded and unreadable tickets are not claimed" "! grep -q '^claimed ' '$T/out' && [ ! -d '$SF/state/claims/test-app/ENG-1' ] && [ ! -d '$SF/state/claims/test-app/ENG-2' ] && [ ! -d '$SF/state/claims/test-app/ENG-3' ] && [ ! -d '$SF/state/claims/test-app/ENG-4' ]"

reset_case; issues '{"result":{"issues":['"$ISSUE1"']}}'
"$SF/bin/intake-pause.sh" set suite "paused test" 60 >/dev/null 2>&1
run
ok "a live intake pause claims nothing" "[ $rc = 0 ] && ! grep -q '^claimed ' '$T/out' && [ ! -d '$SF/state/claims/test-app/ENG-1' ]"

reset_case; issues '{"result":{"issues":['"$ISSUE1"']}}'
"$SF/bin/intake-start.sh" > "$T/par1" 2>&1 &
p1=$!
"$SF/bin/intake-start.sh" > "$T/par2" 2>&1 &
p2=$!
wait "$p1"; wait "$p2"
ok "two parallel runs give one claim and one worker start" "[ \$(cat '$T/par1' '$T/par2' | grep -c '^claimed ') = 1 ] && [ \$(grep -c '^run.sh ' '$STUB_LOG') = 1 ]"

reset_case; issues '{"result":{"issues":['"$ISSUE1"']}}'
export STUB_RECOVER_ON_COMMENT=1 STUB_RECOVER_LOG="$T/recover-race.log"
run
unset STUB_RECOVER_ON_COMMENT STUB_RECOVER_LOG
ok "a recovery during claim initialization is blocked by the claim lock and starts no second worker" "[ $rc = 0 ] && grep -q '^claimed ENG-1' '$T/out' && grep -q 'skip ENG-1: claim busy (lock held)' '$T/recover-race.log' && [ \$(grep -c '^run.sh ' '$STUB_LOG') = 1 ] && [ ! -d '$SF/state/locks/claim-test-app-ENG-1' ]"

reset_case; issues '{"result":{"issues":['"$ISSUE1"']}}'
cp "$D/bin/run.sh" "$SF/bin/run.sh" && chmod +x "$SF/bin/run.sh"
export STUB_RECOVER_ON_COMMENT=1 STUB_RECOVER_LOG="$T/recover-race-real.log"
run
cp "$T/run.stub" "$SF/bin/run.sh" && chmod +x "$SF/bin/run.sh"
unset STUB_RECOVER_ON_COMMENT STUB_RECOVER_LOG
ok "real run.sh with recovery during the claim comment starts one worker and records one dispatch" "[ $rc = 0 ] && grep -q 'skip ENG-1: claim busy (lock held)' '$T/recover-race-real.log' && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && jq -e '.dispatchId==\"disp-intake-1\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null && [ ! -d '$SF/state/locks/claim-test-app-ENG-1' ]"

reset_case; issues '{"result":{"issues":['"$ISSUE1"']}}'; export STUB_RUN_RC=5
run
ok "run.sh exit 5 leaves the claim for recovery without a failure" "[ $rc = 0 ] && grep -q '^claimed ENG-1' '$T/out' && [ -d '$SF/state/claims/test-app/ENG-1' ] && ! grep -q '^failure' '$T/out'"
reset_case; issues '{"result":{"issues":['"$ISSUE1"']}}'; export STUB_RUN_RC=7
run
ok "run.sh exit 7 keeps the claim active and starts nothing else" "[ $rc = 0 ] && grep -q '^claimed ENG-1' '$T/out' && [ -d '$SF/state/claims/test-app/ENG-1' ] && ! grep -q '^failure' '$T/out'"
reset_case; issues '{"result":{"issues":['"$ISSUE1"']}}'; export STUB_RUN_RC=1
run
ok "other run.sh nonzero keeps the claim and records a failure" "[ $rc = 1 ] && grep -q '^failure: ENG-1' '$T/out' && [ -d '$SF/state/claims/test-app/ENG-1' ]"
reset_case; issues '{"result":{"issues":['"$ISSUE1"']}}'; export STUB_WORKTREE_FAIL=1
run
ok "a worktree failure releases the claim with a needs-human label, comment and reset state" "[ $rc = 1 ] && jq -e '.stage==\"released\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null && grep -q '^orca linear status set ENG-1 --to Todo' '$STUB_LOG' && grep -q '^orca linear label add ENG-1 --label needs-human' '$STUB_LOG' && grep -q 'could not create a worktree for ENG-1' '$STUB_LOG' && ! grep -q '^run.sh ' '$STUB_LOG'"
reset_case; issues '{"result":{"issues":['"$ISSUE1"']}}'; export STUB_WORKTREE_FAIL=1 STUB_LABEL_FAIL=1
run
ok "a worktree failure whose label add fails adds the label before the comment and words the comment from the failure" "[ $rc = 1 ] && [ \$(grep -c '^failure: ENG-1' '$T/out') = 1 ] && [ \$(grep -n '^orca linear label add ENG-1 --label needs-human' '$STUB_LOG' | head -1 | cut -d: -f1) -lt \$(grep -n 'could not create a worktree for ENG-1' '$STUB_LOG' | head -1 | cut -d: -f1) ] && grep -q 'could not add needs-human' '$STUB_LOG' && ! grep -q 'added needs-human' '$STUB_LOG'"
ok "a worktree failure whose label add fails keeps the claim and the issue out of Todo" "jq -e '.stage!=\"released\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null && ! grep -q '^orca linear status set ENG-1 --to Todo' '$STUB_LOG' && ! grep -q '^run.sh ' '$STUB_LOG'"
: > "$STUB_LOG"
rc=0; "$SF/bin/intake-start.sh" "Test App"$'\t'"ENG-1" > "$T/out" 2> "$T/err" || rc=$?
ok "a worktree failure whose label add fails backs off so the retry posts no second comment" "[ $rc = 0 ] && grep -q '^skip ENG-1: intake start failed recently; waiting before retry' '$T/out' && ! grep -q '^orca linear comment add ENG-1' '$STUB_LOG' && ! grep -q '^orca linear label add ENG-1' '$STUB_LOG' && ! grep -q '^run.sh ' '$STUB_LOG'"
reset_case; issues '{"result":{"issues":['"$ISSUE1"']}}'; export STUB_WORKTREE_FAIL=1
run
: > "$STUB_LOG"
run
ok "a worktree failure backs off so the next sweep posts no claim comment and starts nothing" "[ $rc = 0 ] && grep -q '^skip ENG-1: intake start failed recently; waiting before retry' '$T/out' && ! grep -q '^orca linear comment add ENG-1' '$STUB_LOG' && ! grep -q '^orca linear status set ENG-1' '$STUB_LOG' && ! grep -q '^orca linear label add ENG-1' '$STUB_LOG' && ! grep -q '^run.sh ' '$STUB_LOG'"
reset_case; issues '{"result":{"issues":['"$ISSUE1"']}}'; export STUB_STATUS_FAIL=1
run
ok "a failed Linear status write is a failure and never a second claim" "[ $rc = 1 ] && grep -q '^failure: ENG-1' '$T/out' && [ \$(grep -c '^orca linear comment add ENG-1 --body Claimed by Software Factory' '$STUB_LOG') = 1 ] && [ \$(grep -c '^orca linear status set ENG-1 --to In Progress' '$STUB_LOG') -ge 1 ] && ! grep -q '^run.sh ' '$STUB_LOG'"

reset_case
jq '.linear.teams=["WRONG"] | .repositories["Test App"].team="ENG"' "$P" > "$T/p" && mv "$T/p" "$P"
mkdir -p "$SF/state/ideas"
printf '%s\n' '[{"name":"Inherited App","repository":"Test App","idea":"ENG-50","createdAt":"2026-01-01T00:00:00Z"}]' > "$SF/state/projects.json"
cat > "$SF/state/ideas/ENG-50.project.json" <<'EOS'
{"repository":"Test App","github":"acme/test-app","plan":{"project":{"name":"Inherited App"}},"registration":{"name":"Inherited App","repository":"Test App","idea":"ENG-50","createdAt":"2026-01-01T00:00:00Z"}}
EOS
issues '{"result":{"issues":['"$ISSUE1"']}}'
erc=0; "$SF/bin/eligible.sh" > "$T/out" 2> "$T/err" || erc=$?
ok "a verified inherited project uses its source repository team, not linear.teams[0]" "[ $erc = 0 ] && grep -q '^orca linear list-issues --team ENG --project Inherited App ' '$STUB_LOG' && ! grep -q -- '--team WRONG' '$STUB_LOG' && grep -q '^Inherited App' '$T/out'"

reset_case
jq '.repositories["Second App"]=(.repositories["Test App"]|.github="acme/second-app"|.slug="second-app") | .linear.projects += ["Second App"]' "$P" > "$T/p" && mv "$T/p" "$P"
issues '{"result":{"issues":['"$ISSUE1"']}}'
export STUB_LIST_FAIL_PROJECT="Second App"
run
unset STUB_LIST_FAIL_PROJECT
ok "intake-start reports a failed eligible read even when another project listed a ticket" "[ $rc = 1 ] && grep -q '^failure: eligible ticket read problem' '$T/out' && grep -q 'simulated list failure' '$T/out' && grep -q '^claimed ENG-1' '$T/out'"

# DEV-816 safety, driven through bin/sweep.sh intake with the real gate, eligible.sh, claimctl.sh, approvals.sh,
# release-holds.sh and intake-start.sh. Only run.sh and skip.sh are the recording stubs from above.
SWR="$SF/state/sweeps/intake/report.json"
sweep_intake() { rc=0; "$SF/bin/sweep.sh" intake > "$T/out" 2> "$T/err" </dev/null || rc=$?; }
HELD_ISSUES='{"result":{"issues":['"$ISSUE1"',{"identifier":"ENG-2","priority":1,"createdAt":"2026-01-01T00:00:00Z","labels":[{"name":"needs-human"}],"title":"Needs a human"},{"identifier":"ENG-3","priority":1,"createdAt":"2026-01-01T00:00:00Z","labels":[{"name":"security"}],"title":"Security work"},{"identifier":"ENG-5","priority":1,"createdAt":"2026-01-01T00:00:00Z","labels":[],"title":"Parked on a hold"}]}}'
hold_claim() {
  mkdir -p "$SF/state/claims/test-app/ENG-5"
  printf '%s\n' '{"issue":"ENG-5","repo":"acme/test-app","stage":"dev","onHold":true,"waitingForIssue":"ENG-99","attempts":0,"stageStartedAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z"}' > "$SF/state/claims/test-app/ENG-5/state.json"
  cp "$SF/state/claims/test-app/ENG-5/state.json" "$T/eng5.before"
}
ok "the test policy excludes needs-human and security tickets from intake" "jq -e '(.linear.excludedLabels|index(\"needs-human\") != null) and (.linear.excludedLabels|index(\"security\") != null)' '$P' >/dev/null"

reset_case; issues "$HELD_ISSUES"; hold_claim
sweep_intake
ok "sweep: a clear, unblocked, released ticket is claimed and its first stage started with no session" "[ $rc = 1 ] && [ ! -s '$T/out' ] && grep -q '^run.sh ENG-1 triage stub/dev rc=0' '$STUB_LOG' && [ \$(grep -c '^run.sh ' '$STUB_LOG') = 1 ] && jq -e '.stage != \"released\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null && jq -e '.outcome==\"quiet\" and .claimed==1 and .started==1' '$SWR' >/dev/null"
ok "sweep: needs-human and security tickets get no claim and no worker" "[ ! -d '$SF/state/claims/test-app/ENG-2' ] && [ ! -d '$SF/state/claims/test-app/ENG-3' ] && ! grep -q '^run.sh ENG-[235] ' '$STUB_LOG'"
ok "sweep: an onHold claim gets no worker and its state is unchanged" "cmp -s '$SF/state/claims/test-app/ENG-5/state.json' '$T/eng5.before'"
ok "sweep: no label is added or removed anywhere and held tickets get no comment or status write" "! grep -qE '^orca linear label |--add-label|--remove-label' '$STUB_LOG' && ! grep -qE '^orca linear (comment add|status set) ENG-[235] ' '$STUB_LOG'"
ok "sweep: the script start runs with the caller terminal handle" "grep -q '^orca terminal create .*--title Factory script runner --command exec tail -f /dev/null' '$STUB_LOG'"

reset_case; issues '{"result":{"issues":[{"identifier":"ENG-2","priority":1,"createdAt":"2026-01-01T00:00:00Z","labels":[{"name":"needs-human"}],"title":"Needs a human"},{"identifier":"ENG-3","priority":1,"createdAt":"2026-01-01T00:00:00Z","labels":[{"name":"security"}],"title":"Security work"}]}}'; hold_claim
sweep_intake
ok "sweep: with only held tickets nothing is claimed, nothing is started and no session starts" "[ $rc = 1 ] && [ ! -s '$T/out' ] && ! grep -q '^run.sh ' '$STUB_LOG' && ! grep -qE '^orca linear (label|comment add|status set) ' '$STUB_LOG' && [ ! -d '$SF/state/claims/test-app/ENG-2' ] && [ ! -d '$SF/state/claims/test-app/ENG-3' ] && cmp -s '$SF/state/claims/test-app/ENG-5/state.json' '$T/eng5.before'"

reset_case; issues '{"result":{"issues":['"$ISSUE1"']}}'
"$SF/bin/lock.sh" acquire install other-owner >/dev/null 2>&1
sweep_intake
"$SF/bin/lock.sh" release install other-owner >/dev/null 2>&1
ok "sweep: a held install lock claims nothing and starts no session" "[ $rc = 1 ] && [ ! -d '$SF/state/claims/test-app/ENG-1' ] && ! grep -q '^run.sh ' '$STUB_LOG'"

reset_case; issues '{"result":{"issues":['"$ISSUE1"']}}'
mkdir -p "$SF/state/claims/test-app/ENG-1"
printf '%s\n' '{"issue":"ENG-1","repo":"acme/test-app","stage":"released","attempts":1,"stageStartedAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z","releasedAt":"2026-01-01T00:00:00Z"}' > "$SF/state/claims/test-app/ENG-1/state.json"
cp "$SF/state/claims/test-app/ENG-1/state.json" "$T/eng1.before"
"$SF/bin/lock.sh" acquire claim-test-app-ENG-1 other-owner 600 >/dev/null 2>&1; lrc=$?
sweep_intake
"$SF/bin/lock.sh" release claim-test-app-ENG-1 other-owner >/dev/null 2>&1
ok "sweep: a held claim lock blocks the re-claim and the worker start" "[ $lrc = 0 ] && ! grep -q '^run.sh ' '$STUB_LOG' && ! grep -q '^orca linear status set ENG-1 ' '$STUB_LOG' && cmp -s '$SF/state/claims/test-app/ENG-1/state.json' '$T/eng1.before'"

reset_case; issues '{"result":{"issues":['"$ISSUE1"']}}'; export STUB_STATUS_FAIL=1
sweep_intake
ok "sweep: a failed script start is a failure report that starts a session, never silent" "[ $rc = 0 ] && grep -q 'Outcome: failure' '$T/out' && jq -e '.outcome==\"failure\" and ([.failures[]|select(.script==\"intake-start.sh\")]|length)==1' '$SWR' >/dev/null"
unset STUB_STATUS_FAIL
echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
