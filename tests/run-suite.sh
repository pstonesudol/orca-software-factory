#!/bin/bash
# tests/run-suite.sh [REPO_DIR]
# Stub test for bin/run.sh: two concurrent starts for one ticket start exactly one worker,
# and a run.sh whose per-ticket claim lock is already held exits 5 and starts no worker.
# This is the sweep-against-wake-up case. Uses a fake HOME, a local bare remote and stub gh and orca.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-run-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/log" "$T/hold"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SFT="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$*" in
  "auth status") echo "Logged in"; exit 0;;
esac
exit 0
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear issue") echo '{"result":{"issue":{"identifier":"ENG-1","title":"Run one stage worker","description":"A description long enough for the run stage stub to accept."},"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}';;
  "orchestration worker-start")
    if [ -n "${WORKER_HOLD_DIR:-}" ]; then
      touch "$WORKER_HOLD_DIR/started"
      i=0
      while [ ! -f "$WORKER_HOLD_DIR/release" ] && [ "$i" -lt 100 ]; do sleep 0.05; i=$((i+1)); done
    fi
    if [ -n "${WORKER_ASYNC:-}" ]; then
      touch "$WORKER_ASYNC/worker-started"
      ( while [ ! -f "$WORKER_ASYNC/release-worker" ]; do sleep 0.05; done; touch "$WORKER_ASYNC/worker-done" ) >/dev/null 2>&1 &
    fi
    if [ -n "${WORKER_COST:-}" ]; then echo "{\"ok\":true,\"result\":{\"dispatchId\":\"disp-run-1\",\"usage\":{\"cost\":$WORKER_COST}}}"
    else echo '{"ok":true,"result":{"dispatchId":"disp-run-1"}}'; fi;;
esac
exit 0
EOF
chmod +x "$T/stub/"*
export STUB_LOG="$T/log/calls"

# A real checkout with a local bare origin so init and worktree lookups need no network.
git init -q -b main "$T/co"
git -C "$T/co" -c user.email=factory@example.com -c user.name="Software Factory" commit -q --allow-empty -m init
git init -q --bare -b main "$T/origin.git"
git -C "$T/co" remote add origin "$T/origin.git"
git -C "$T/co" push -q origin main

env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/log/init" 2>&1; rc=$?
ok "install exits 0" "[ $rc = 0 ]"
jq '.enabled=true | .models |= with_entries(.value=["stub/a","stub/b"])' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
mkdir -p "$HOME/orca/workspaces/test-app/eng-1-wt"
F="$SFT/state/claims/test-app/ENG-1/state.json"
LOCK="$SFT/state/locks/claim-test-app-ENG-1"

: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WORKER_HOLD_DIR="$T/hold" "$SFT/bin/run.sh" ENG-1 dev stub/model > "$T/run1.out" 2>&1 &
p1=$!
i=0
until [ -f "$T/hold/started" ] || [ "$i" -ge 100 ]; do sleep 0.1; i=$((i+1)); done
rc2=0
WORKER_HOLD_DIR="$T/hold" "$SFT/bin/run.sh" ENG-1 dev stub/model > "$T/run2.out" 2>&1 || rc2=$?
touch "$T/hold/release"
rc1=0; wait "$p1" || rc1=$?
ok "the first concurrent run.sh succeeds" "[ $rc1 = 0 ]"
ok "the second concurrent run.sh exits 5 without starting a worker" "[ $rc2 = 5 ] && grep -q 'claim busy' '$T/run2.out'"
ok "two concurrent run.sh calls make exactly one worker-start" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ]"
ok "the stage worker start records one dispatch on the claim" "jq -e '.dispatchId==\"disp-run-1\"' '$F' >/dev/null"
ok "the concurrent attempts log one worker start" "[ \$(grep -c 'worker started' '$SFT/logs/factory.jsonl') = 1 ]"
ok "the worker start line has event, ticket, stage and model and no cost key" "jq -se 'map(select(.event==\"worker_start\")) | length==1 and (.[0] | .issue==\"ENG-1\" and .stage==\"dev\" and .model==\"stub/model\" and .dispatch==\"disp-run-1\" and (has(\"cost\")|not))' '$SFT/logs/factory.jsonl' >/dev/null"
ok "the per-ticket claim lock is released after the worker start" "[ ! -d '$LOCK' ]"

: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/claimctl.sh" lock ENG-1 || exit 1
rc=0; "$SFT/bin/run.sh" ENG-1 dev stub/model > "$T/run3.out" 2>&1 || rc=$?
ok "run.sh with the claim lock already held exits 5" "[ $rc = 5 ]"
ok "run.sh with the claim lock already held reports claim busy" "grep -q 'claim busy' '$T/run3.out'"
ok "run.sh with the claim lock already held starts no worker" "! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
ok "run.sh leaves the held claim lock in place" "[ -d '$LOCK' ]"
ok "run.sh with the claim lock already held keeps the claim state" "jq -e '.stage==\"dev\" and .dispatchId==\"disp-run-1\"' '$F' >/dev/null"
"$SFT/bin/claimctl.sh" unlock ENG-1

# worker-start returns at once ("ready"), so the claim lock is released before the worker's task finishes:
# prove the lock is not held for the whole worker lifetime. The stub worker-start returns a dispatch id
# immediately and simulates the still-running worker with a background marker gated on a release file.
"$SFT/bin/claimctl.sh" claim ENG-2 || exit 1
mkdir -p "$HOME/orca/workspaces/test-app/eng-2-wt"
LOCK2="$SFT/state/locks/claim-test-app-ENG-2"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
mkdir -p "$T/async"
rc=0; WORKER_ASYNC="$T/async" "$SFT/bin/run.sh" ENG-2 dev stub/model > "$T/run4.out" 2>&1 || rc=$?
ok "worker-start returns at once: run.sh exits 0" "[ $rc = 0 ]"
ok "worker-start returns at once: releases the claim lock immediately" "[ ! -d '$LOCK2' ]"
ok "worker-start returns at once: records the dispatch on the claim" "jq -e '.dispatchId==\"disp-run-1\"' '$SFT/state/claims/test-app/ENG-2/state.json' >/dev/null"
ok "worker-start returns at once: the worker is still running after run.sh returned" "[ -f '$T/async/worker-started' ] && [ ! -f '$T/async/worker-done' ]"
touch "$T/async/release-worker"
i=0; while [ ! -f "$T/async/worker-done" ] && [ "$i" -lt 40 ]; do sleep 0.05; i=$((i+1)); done
ok "worker-start returns at once: the worker finishes on its own afterwards" "[ -f '$T/async/worker-done' ]"

# A provider-reported cost lands in the worker_start line.
"$SFT/bin/claimctl.sh" claim ENG-3 || exit 1
mkdir -p "$HOME/orca/workspaces/test-app/eng-3-wt"
: > "$SFT/logs/factory.jsonl"
WORKER_COST=0.42 "$SFT/bin/run.sh" ENG-3 dev stub/model > "$T/run5.out" 2>&1
ok "a reported cost is recorded on the worker_start line" "jq -se 'map(select(.event==\"worker_start\")) | length==1 and .[0].cost==0.42 and .[0].issue==\"ENG-3\"' '$SFT/logs/factory.jsonl' >/dev/null"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
