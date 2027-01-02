#!/bin/bash
# tests/sweep-start-suite.sh [REPO_DIR]
# Stub suite for DEV-904: a script-run sweep with ORCA_AGENT_SESSION_ID set starts workers through the
# script runner identity, and a failed start recorded by bin/run.sh turns the sweep into a failure.
# Uses a fake HOME, setup/init.sh, a fencing orca stub that refuses --from like real Orca, and stub gates.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-sweep-start.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/log" "$T/co"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
export STUB_LOG="$T/calls" STUB_HGATE="$T/hgate" GH_TRY_FAST=1
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$*" in
  "auth status") echo "Logged in"; exit 0;;
  "api user "*) echo "factory-bot"; exit 0;;
  "api graphql"*)
    case "$*" in
      *mutation*)
        echo '{"data":{"resolveReviewThread":{"thread":{"isResolved":true}}}}'; exit 0;;
      *"pageInfo{hasNextPage"*)
        echo '{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[]}'; exit 0;;
      *)
        echo "0"; exit 0;;
    esac;;
  "api "*"/pulls/"*"/reviews "*)
    exit 0;;
  "api "*"/issues/"*"/comments"*)
    exit 0;;
  "pr list "*)
    echo '[]'; exit 0;;
  *"--json mergeStateStatus,mergeable"*)
    echo '{"mergeable":"clean"}'; exit 0;;
  *"--json headRefOid"*)
    echo '{"headSha":"def456"}'; exit 0;;
  *"--json statusCheckRollup"*)
    echo '[{"name":"build","state":"pass","queued":false,"at":null}]'; exit 0;;
  *"--json labels "*) echo '{"labels":[]}'; exit 0;;
  *"--json isDraft"*) echo '{"isDraft":false}'; exit 0;;
  "pr view "*"--json state"*) echo '{"state":"open"}'; exit 0;;
  "pr diff"*) echo "diff --git a b"; exit 0;;
esac
exit 0
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
echo "orca-env ${ORCA_AGENT_SESSION_ID:-unset}" >> "$STUB_LOG"
case "$1 $2" in
  "terminal create")
    [ "${STUB_TERM_FAIL:-0}" = 1 ] && { echo "terminal failed" >&2; exit 1; }
    echo '{"ok":true,"result":{"terminal":{"handle":"term_s"}}}'; exit 0;;
  "terminal show") echo '{"ok":true,"result":{"terminal":{"handle":"term_s","connected":true,"writable":true}}}'; exit 0;;
  "orchestration worker-start")
    FROM=""
    PREV=""
    for a in "$@"; do
      [ "$PREV" = "--from" ] && FROM=$a
      PREV=$a
    done
    echo "worker-start-env ${ORCA_AGENT_SESSION_ID:-unset}" >> "$STUB_LOG"
    if [ -n "${ORCA_AGENT_SESSION_ID:-}" ] && [ -n "$FROM" ] && [ "$FROM" != "$ORCA_AGENT_SESSION_ID" ] && [[ "$FROM" != orca_session_id:* ]]; then
      echo "{\"ok\":false,\"error\":{\"code\":\"consumer_fenced\",\"message\":\"This command runs as agent session $ORCA_AGENT_SESSION_ID, so --from $FROM would act as a different caller. Drop --from: this session's orchestration commands already act as this session. No request was sent.\"}}"
      echo "error: consumer_fenced: This command runs as agent session $ORCA_AGENT_SESSION_ID, so --from $FROM would act as a different caller. Drop --from: this session's orchestration commands already act as this session. No request was sent." >&2
      exit 1
    fi
    if [ "${STUB_START_FAIL:-0}" = 1 ]; then
      echo '{"ok":false,"error":{"code":"model_unavailable","message":"simulated start refusal"}}'
      echo 'error: model_unavailable: simulated start refusal' >&2
      exit 1
    fi
    if [ "${STUB_START_UNKNOWN:-0}" = 1 ]; then
      echo '{"ok":false,"error":{"code":"outcome_unknown","message":"worker start outcome unknown"}}'
      echo 'error: outcome_unknown: worker start outcome unknown' >&2
      exit 1
    fi
    echo '{"ok":true,"result":{"dispatchId":"disp-run-1"}}'; exit 0;;
  "orchestration worker-show")
    echo '{"ok":true,"result":{"stage":"settled","state":"succeeded","worker":{"state":"succeeded","stage":"settled"},"projection":{"stage":{"detail":"settled"},"resource":{"terminalState":"released"},"liveness":{"verdict":"exited"}}}}'
    exit 0;;
  "orchestration worker-list") echo '{"ok":true,"result":{"workers":[],"scope":{"source":"all"},"nextCursor":null}}'; exit 0;;
  "orchestration worker-release") echo '{"ok":true,"result":{"state":"released"}}'; exit 0;;
  "orchestration worker-stop") echo '{"ok":true,"result":{"state":"stopped","processAction":"closed_exited_terminal"}}'; exit 0;;
  "orchestration inbox") echo '{"ok":true,"result":{"messages":[]}}'; exit 0;;
  "linear issue")
    key=$3
    st="In Progress"
    case " ${STUB_DONE_KEYS:-} " in *" $key "*) st="Done";; esac
    printf '{"ok":true,"result":{"issue":{"identifier":"%s","title":"Test ticket %s","description":"A description long enough for stage.sh to accept this ticket in a worker spec.","labels":[],"state":{"name":"%s"}},"relations":[],"comments":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false},"comments":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}\n' "$key" "$key" "$st"
    exit 0;;
  "linear status"|"linear label"|"linear comment") exit 0;;
  "worktree create") exit 0;;
  "worktree set") exit 0;;
esac
exit 0
EOS
chmod +x "$T/stub/"*

git init -q -b main "$T/co"
git -C "$T/co" -c user.email=factory@example.com -c user.name="Software Factory" commit -q --allow-empty -m init
git init -q --bare -b main "$T/origin.git"
git -C "$T/co" remote add origin "$T/origin.git"
git -C "$T/co" push -q origin main
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/init.log" 2>&1 || { cat "$T/init.log"; exit 1; }
SF="$HOME/.orca/software-factory"; P="$SF/intake-policy.json"
jq '.enabled=true | .models |= with_entries(.value=["stub/a"]) | .limits.maxConcurrentImplementations=5 | .limits.maxRemediationAttempts=3 | .limits.maxClashRounds=10 | .limits.maxReviewRounds=3 | .limits.autoExtraReviewRounds=0' "$P" > "$T/p" && mv "$T/p" "$P"

cat > "$SF/precheck-health.sh" <<'EOS'
#!/bin/bash
echo "precheck-health $*" >> "$STUB_LOG"
[ "${PRECHECK_HEALTH_COLLECT:-0}" = 1 ] && exit 1
exit 0
EOS
cat > "$SF/precheck-intake.sh" <<'EOS'
#!/bin/bash
echo "precheck-intake $*" >> "$STUB_LOG"
n=0; [ -f "$STUB_HGATE" ] && n=$(cat "$STUB_HGATE")
n=$((n+1)); echo "$n" > "$STUB_HGATE"
[ "$n" = 1 ] && exit 0
exit 1
EOS
printf '%s\n' '#!/bin/bash' 'exit 1' > "$SF/precheck-ideas.sh"
printf '%s\n' '#!/bin/bash' 'exit 1' > "$SF/precheck-approvals.sh"
chmod +x "$SF/precheck-health.sh" "$SF/precheck-intake.sh" "$SF/precheck-ideas.sh" "$SF/precheck-approvals.sh"

quiet_stub() {
  cat > "$SF/bin/$1.sh" <<EOS
#!/bin/bash
echo "$1 \$*" >> "\$STUB_LOG"
exit 0
EOS
  chmod +x "$SF/bin/$1.sh"
}
use_real() {
  cp "$D/bin/$1.sh" "$SF/bin/$1.sh"
  chmod +x "$SF/bin/$1.sh"
}
reset_case() {
  rm -rf "$SF/state/claims" "$SF/state/locks" "$SF/state/sweeps" "$SF/state/running"
  rm -f "$SF/state/intake-pause.json" "$SF/state/intake-start-backoff.json" "$T/hgate"
  mkdir -p "$SF/state/claims" "$SF/state/locks" "$SF/logs" "$SF/tmp"
  : > "$SF/logs/factory.jsonl"; : > "$T/calls"
  for s in approvals watchdog cleanup score-failures score-summary intake-start; do quiet_stub "$s"; done
  for s in sweep run recover release-holds remediate claimctl lib handoffs memory-size; do use_real "$s"; done
}
now_iso() { date -u +%FT%TZ; }
report() { printf '%s/state/sweeps/%s/report.json\n' "$SF" "$1"; }
sweep_with_env() { # KIND [VAR=VAL ...]
  local kind=$1; shift
  rc=0; env "$@" "$SF/bin/sweep.sh" "$kind" > "$T/out" 2> "$T/err" </dev/null || rc=$?
}
small_plan() { # WORKTREE
  printf '# Plan\n\n## Files to change\n\n```text\nbin/a.sh\n```\n\n## Size\nEstimated changed lines: 10\nDecision: one change\n' > "$1/FACTORY_PLAN.md"
}
make_dev_claim() { # KEY
  local key=$1 now wt; now=$(now_iso)
  wt="$HOME/orca/workspaces/test-app/$(echo "$key" | tr A-Z a-z)-wt"
  mkdir -p "$SF/state/claims/test-app/$key" "$wt"
  small_plan "$wt"
  jq -n --arg k "$key" --arg t "$now" \
    '{issue:$k,repo:"acme/test-app",stage:"dev",dispatchId:"disp-old",attempts:0,clashRounds:0,extraReviewRounds:0,extraReviewRetries:0,stageStartedAt:$t,updatedAt:$t,startedAt:$t}' \
    > "$SF/state/claims/test-app/$key/state.json"
}
make_held_claim() { # KEY BLOCKER
  local key=$1 blocker=$2 now wt; now=$(now_iso)
  wt="$HOME/orca/workspaces/test-app/$(echo "$key" | tr A-Z a-z)-wt"
  mkdir -p "$SF/state/claims/test-app/$key" "$wt"
  small_plan "$wt"
  jq -n --arg k "$key" --arg b "$blocker" --arg t "$now" \
    '{issue:$k,repo:"acme/test-app",stage:"spec",onHold:true,blockerIssue:$b,attempts:0,clashRounds:0,extraReviewRounds:0,extraReviewRetries:0,stageStartedAt:$t,updatedAt:$t,startedAt:$t}' \
    > "$SF/state/claims/test-app/$key/state.json"
}
make_fix_claim() { # KEY
  local key=$1 now wt; now=$(now_iso)
  wt="$HOME/orca/workspaces/test-app/$(echo "$key" | tr A-Z a-z)-wt"
  mkdir -p "$SF/state/claims/test-app/$key" "$wt"
  small_plan "$wt"
  jq -n --arg k "$key" --arg t "$now" \
    '{issue:$k,repo:"acme/test-app",stage:"fix",prNumber:5,attempts:0,clashRounds:0,extraReviewRounds:0,extraReviewRetries:0,stageStartedAt:$t,updatedAt:$t,startedAt:$t}' \
    > "$SF/state/claims/test-app/$key/state.json"
}

echo "--- 1: health sweep with ORCA_AGENT_SESSION_ID starts a dev worker with --from"
reset_case
make_dev_claim ENG-1
sweep_with_env health ORCA_AGENT_SESSION_ID=session-1
ok "case 1: health sweep is quiet with no failures" "[ $rc = 1 ] && jq -e '.outcome==\"quiet\" and (.failures|length)==0' '$(report health)' >/dev/null"
ok "case 1: one worker-start with --from term_s and ORCA_AGENT_SESSION_ID unset for every Orca call" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && grep -q '^orca orchestration worker-start .* --from term_s ' '$STUB_LOG' && grep -qx 'worker-start-env unset' '$STUB_LOG' && ! grep -qx 'orca-env session-1' '$STUB_LOG' && ! grep -q 'consumer_fenced' '$T/out' '$T/err'"
ok "case 1: the new dispatch is on the claim" "jq -e '.stage==\"dev\" and .dispatchId==\"disp-run-1\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"

echo "--- 2: intake sweep with ORCA_AGENT_SESSION_ID starts a worker from a settled hold"
reset_case
make_held_claim ENG-2 ENG-99
sweep_with_env intake ORCA_AGENT_SESSION_ID=session-1 STUB_DONE_KEYS="ENG-99"
ok "case 2: intake sweep is quiet with no failures" "[ $rc = 1 ] && jq -e '.outcome==\"quiet\" and (.failures|length)==0' '$(report intake)' >/dev/null"
ok "case 2: one worker-start with --from term_s and ORCA_AGENT_SESSION_ID unset for every Orca call" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && grep -q '^orca orchestration worker-start .* --from term_s ' '$STUB_LOG' && grep -qx 'worker-start-env unset' '$STUB_LOG' && ! grep -qx 'orca-env session-1' '$STUB_LOG' && ! grep -q 'consumer_fenced' '$T/out' '$T/err'"
ok "case 2: the new dispatch is on the claim and the hold is cleared" "jq -e '.stage==\"dev\" and .dispatchId==\"disp-run-1\" and (.onHold // false)==false and ((.blockerIssue // null)==null)' '$SF/state/claims/test-app/ENG-2/state.json' >/dev/null"

echo "--- 3: a refused start makes the health sweep a failure"
reset_case
make_dev_claim ENG-3
sweep_with_env health ORCA_AGENT_SESSION_ID=session-1 STUB_START_FAIL=1
ok "case 3: health sweep exits 0 with outcome failure and one run.sh failure" "[ $rc = 0 ] && jq -e '.outcome==\"failure\" and (.failures|length)==1 and .failures[0].script==\"run.sh\" and .failures[0].exitCode==1' '$(report health)' >/dev/null"
ok "case 3: the failure names the ticket, stage, exit code and reason" "jq -e '.failures[0].lines|index(\"ENG-3 dev: worker did not start (run.sh exit 1): simulated start refusal\") != null' '$(report health)' >/dev/null"
ok "case 3: the failure report is printed for a session" "grep -q 'ENG-3 dev: worker did not start (run.sh exit 1): simulated start refusal' '$T/out'"

echo "--- 4: a failed fix start from remediate.sh makes the health sweep a failure"
reset_case
quiet_stub recover
cat > "$SF/bin/remediate.sh" <<EOS
#!/bin/bash
echo "remediate \$*" >> "\$STUB_LOG"
"$SF/bin/run.sh" ENG-4 fix stub/a >/dev/null 2>&1 || true
exit 0
EOS
chmod +x "$SF/bin/remediate.sh"
make_fix_claim ENG-4
sweep_with_env health ORCA_AGENT_SESSION_ID=session-1 STUB_START_FAIL=1
ok "case 4: failed fix start makes the outcome failure with one run.sh line" "[ $rc = 0 ] && jq -e '.outcome==\"failure\" and (.failures|length)==1 and .failures[0].script==\"run.sh\" and (.failures[0].lines|index(\"ENG-4 fix: worker did not start (run.sh exit 1): simulated start refusal\") != null)' '$(report health)' >/dev/null"

echo "--- 5: release-holds.sh failing to start a worker makes the intake sweep a failure while it exits 0"
reset_case
make_held_claim ENG-5 ENG-99
sweep_with_env intake ORCA_AGENT_SESSION_ID=session-1 STUB_DONE_KEYS="ENG-99" STUB_START_FAIL=1
ok "case 5: intake sweep exits 0 with outcome failure from run.sh, not release-holds" "[ $rc = 0 ] && jq -e '.outcome==\"failure\" and ([.failures[]|select(.script==\"run.sh\")]|length)==1 and ([.failures[]|select(.script==\"release-holds.sh\")]|length)==0' '$(report intake)' >/dev/null"
ok "case 5: the failure names the ticket and stage and release-holds exited 0 with its skip line" "jq -e '(.failures[]|select(.script==\"run.sh\")|.lines|index(\"ENG-5 dev: worker did not start (run.sh exit 1): simulated start refusal\")) != null' '$(report intake)' >/dev/null && jq -e '[.outputs[]|select(.script==\"release-holds.sh\" and .exitCode==0)|.lines[]|select(test(\"skip ENG-5: ENG-99 settled, stage dev did not start a worker\"))]|length==1' '$(report intake)' >/dev/null && jq -e '.stage==\"dev\" and ((.onHold // false)==false)' '$SF/state/claims/test-app/ENG-5/state.json' >/dev/null"

echo "--- 6: unknown (7) and busy (5) start results record no run.sh failure"
reset_case
make_dev_claim ENG-6
sweep_with_env health ORCA_AGENT_SESSION_ID=session-1 STUB_START_UNKNOWN=1
ok "case 6: unknown start result leaves the sweep quiet with no run.sh failure" "[ $rc = 1 ] && jq -e '.outcome==\"quiet\" and (.failures|length)==0' '$(report health)' >/dev/null && jq -e '[.outputs[]|select(.script==\"recover.sh\")|.lines[]|select(test(\"stage dev start result unknown\"))]|length==1' '$(report health)' >/dev/null && jq -e '.startInProgress.stage==\"dev\"' '$SF/state/claims/test-app/ENG-6/state.json' >/dev/null"
reset_case
make_dev_claim ENG-7
"$SF/bin/lock.sh" acquire start-test-app-ENG-7 test-holder 90 >/dev/null 2>&1 || exit 1
sweep_with_env health ORCA_AGENT_SESSION_ID=session-1
"$SF/bin/lock.sh" release start-test-app-ENG-7 test-holder >/dev/null 2>&1 || true
ok "case 6: busy start result leaves the sweep quiet with no run.sh failure" "[ $rc = 1 ] && jq -e '.outcome==\"quiet\" and (.failures|length)==0' '$(report health)' >/dev/null && jq -e '[.outputs[]|select(.script==\"recover.sh\")|.lines[]|select(test(\"stage dev busy\"))]|length==1' '$(report health)' >/dev/null"

echo "--- 7: two identical failed start lines are reported once"
reset_case
cat > "$SF/bin/remediate.sh" <<EOS
#!/bin/bash
echo "remediate \$*" >> "\$STUB_LOG"
"$SF/bin/run.sh" ENG-8 dev stub/a >/dev/null 2>&1 || true
exit 0
EOS
chmod +x "$SF/bin/remediate.sh"
make_dev_claim ENG-8
sweep_with_env health ORCA_AGENT_SESSION_ID=session-1 STUB_START_FAIL=1
ok "case 7: both starts failed with the same line" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 2 ]"
ok "case 7: the report has one run.sh failure with the line once" "jq -e '.outcome==\"failure\" and (.failures|length)==1 and .failures[0].script==\"run.sh\" and (.failures[0].lines|length)==1 and .failures[0].lines[0]==\"ENG-8 dev: worker did not start (run.sh exit 1): simulated start refusal\"' '$(report health)' >/dev/null"

echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
