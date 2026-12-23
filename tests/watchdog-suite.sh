#!/bin/bash
# tests/watchdog-suite.sh [REPO_DIR]
# Stub test for progress timestamps shared by bin/watchdog.sh and bin/recover.sh.
# Uses a fake HOME, a local bare origin and stub gh/orca; real tools and network untouched.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-watchdog-suite.XXXXXX") || exit 2
. "$(dirname "$0")/portable.sh" || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/log"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SFT="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$*" in
  "auth status") echo "Logged in"; exit 0;;
  "pr list "*)
    [ "$STUB_PR_LIST_FAIL" = 1 ] && exit 1
    [ -n "$STUB_PR_LIST_JSON" ] && echo "$STUB_PR_LIST_JSON"; exit 0;;
  *"--json statusCheckRollup"*)
    [ -n "$STUB_CHECKS_RC" ] && exit "$STUB_CHECKS_RC"
    [ "$STUB_CHECKS_FAIL" = 1 ] && exit 1
    printf '%s\n' "$STUB_CHECKS_JSON"; exit 0;;
  *"--json headRefOid"*) printf '{"headSha":"%s"}\n' "${STUB_HEAD_SHA:-abc123}"; exit 0;;
  "api repos/"*"/activity"*) echo "$STUB_PUSHED_AT"; exit 0;;
esac
exit 0
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$*" in
  "linear issue "*) echo '{"result":{"issue":{"identifier":"ENG-1","labels":[],"title":"Stuck check","description":"Test claim."},"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}';;
  "orchestration worker-show "*)
    d=""; shift 2
    while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
    if [ -n "${WATCHDOG_WORKER_FAIL_AFTER:-}" ]; then
      c=$(cat "$STUB_LOG.ws-count" 2>/dev/null || echo 0)
      c=$((c + 1))
      printf '%s\n' "$c" > "$STUB_LOG.ws-count"
      if [ "$c" -gt "$WATCHDOG_WORKER_FAIL_AFTER" ]; then echo 'simulated worker-show failure' >&2; exit 1; fi
    fi
    case "${WATCHDOG_WORKER_MODE:-none}" in
      working)
        printf '{"ok":true,"result":{"dispatch":{"id":"%s","status":"dispatched","completedAt":null,"progressUpdatedAt":null},"worker":{"dispatchId":"%s","state":"ready","stage":"input_accepted","updatedAt":"2026-01-01T00:00:00Z"},"projection":{"stage":{"worker":"ready","dispatch":"dispatched","detail":"input_accepted","activity":"working"},"liveness":{"verdict":"live","source":"execution_host"},"resource":{"releaseState":"not_requested","terminalState":"active"},"nextAction":{"kind":"none","argv":[]}}}}' "$d" "$d";;
      settled)
        printf '{"ok":true,"result":{"dispatch":{"id":"%s","status":"completed","completedAt":"2026-01-01T00:00:00Z","progressUpdatedAt":null},"worker":{"dispatchId":"%s","state":"succeeded","stage":"settled","updatedAt":"2026-01-01T00:00:00Z"},"projection":{"stage":{"worker":"succeeded","dispatch":"completed","detail":"settled","activity":"unknown"},"liveness":{"verdict":"exited","source":"execution_host"},"resource":{"releaseState":"not_requested","terminalState":"reclaimable"},"nextAction":{"kind":"release","argv":["orchestration","worker-release","--dispatch","%s"]}},"terminalResource":{"releaseState":"not_requested"}}}' "$d" "$d" "$d";;
      *) echo '{"ok":false,"result":{"stage":"settled"}}';;
    esac;;
  "orchestration worker-stop "*)
    d=""; shift 2
    while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
    [ "${WATCHDOG_WORKER_STOP_FAIL:-0}" = 1 ] && { echo '{"ok":false,"error":"stub worker-stop failure"}'; exit 1; }
    case "${WATCHDOG_WORKER_STOP_RESULT:-closed}" in
      already) printf '{"ok":true,"result":{"dispatchId":"%s","state":"succeeded","alreadySettled":true,"processAction":"none"}}\n' "$d";;
      open) printf '{"ok":true,"result":{"dispatchId":"%s","state":"stopped","alreadySettled":false,"processAction":"none"}}\n' "$d";;
      *) printf '{"ok":true,"result":{"dispatchId":"%s","state":"stopped","alreadySettled":false,"processAction":"closed_agent_terminal"}}\n' "$d";;
    esac;;
  "orchestration worker-release "*)
    d=""; shift 2
    while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
    printf '{"ok":true,"result":{"dispatchId":"%s","state":"released","processAction":"none"}}\n' "$d";;
esac
exit 0
EOF
chmod +x "$T/stub/"*
export STUB_LOG="$T/log/calls"

# A real checkout with a local bare origin so recover.sh's fetch succeeds without the network.
git init -q -b main "$T/co"
git -C "$T/co" -c user.email=factory@example.com -c user.name="Software Factory" commit -q --allow-empty -m init
git init -q --bare -b main "$T/origin.git"
git -C "$T/co" remote add origin "$T/origin.git"
git -C "$T/co" push -q origin main

env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/log/init" 2>&1 || { cat "$T/log/init"; exit 2; }
jq '.enabled=true | .models |= with_entries(.value=["stub/a","stub/b"]) | .limits.stageTimeoutMinutes=45' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
C="$SFT/bin/claimctl.sh"
"$C" claim ENG-1 || exit 1
F="$SFT/state/claims/test-app/ENG-1/state.json"
NOW=$(date -u +%FT%TZ)
OLD=$(utc_ago 120 M)

state() { # STAGE STAGE_STARTED HEARTBEAT_OR_EMPTY UPDATED
  jq -n --arg k ENG-1 --arg r acme/test-app --arg s "$1" --arg ss "$2" --arg hb "$3" --arg u "$4" \
    '{issue:$k,repo:$r,owner:"factory-lead",startedAt:$ss,attempts:0,stage:$s,stageStartedAt:$ss,updatedAt:$u}
     + (if $hb != "" then {heartbeatAt:$hb} else {} end)' > "$F"
}
watchdog() { "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog" 2>&1; }
recover() { "$SFT/bin/recover.sh" --dry > "$T/log/recover" 2>&1; }
both_healthy() { watchdog && recover; grep -q 'ok ENG-1:' "$T/log/watchdog" && ! grep -q 'idle' "$T/log/recover"; }

# 1. Old heartbeatAt plus fresh stageStartedAt (the reworked ticket) is healthy for both.
state dev "$NOW" "$OLD" "$NOW"
both_healthy; rc=$?
ok "old heartbeat, fresh stage is healthy for watchdog and recover" "[ $rc = 0 ]"

# 2. Old stageStartedAt plus fresh heartbeatAt is healthy.
state dev "$OLD" "$NOW" "$OLD"
both_healthy; rc=$?
ok "old stage, fresh heartbeat is healthy for watchdog and recover" "[ $rc = 0 ]"

# 3. Both older than the limit is still released (watchdog) and skipped by recover.
state dev "$OLD" "$OLD" "$OLD"
watchdog && recover
ok "both old: watchdog would release" "grep -q 'WOULD release ENG-1: stage dev idle .*m (limit 45m)' '$T/log/watchdog'"
ok "both old: recover defers to the watchdog" "grep -q 'skip ENG-1: idle .*the watchdog handles it' '$T/log/recover'"

# 4. Stage awaiting-approval never times out even with old timestamps.
state awaiting-approval "$OLD" "$OLD" "$OLD"
watchdog && recover
ok "awaiting-approval: watchdog keeps it" "grep -q 'ok ENG-1: awaiting owner merge approval' '$T/log/watchdog'"
ok "awaiting-approval: recover skips it" "grep -q 'skip ENG-1: awaiting owner merge approval' '$T/log/recover'"

# 4b. A claim parked on an owner decision (onHold true) is exempt even with old timestamps.
state review "$OLD" "$OLD" "$OLD"
"$C" set-field ENG-1 onHold true
watchdog && recover
ok "onHold: watchdog keeps it" "grep -q 'ok ENG-1: parked on owner decision (no timeout)' '$T/log/watchdog' && ! grep -q 'WOULD release ENG-1' '$T/log/watchdog'"
ok "onHold: recover skips it" "grep -q 'skip ENG-1: parked on owner decision (no recovery)' '$T/log/recover'"

# 4b1. An overlap hold or a blocker hold names the blocker it waits for.
state review "$OLD" "$OLD" "$OLD"
"$C" set-field ENG-1 onHold true
"$C" set-field ENG-1 overlapPr 19
watchdog && recover
ok "overlap hold: watchdog names PR 19" "grep -q 'ok ENG-1: waiting for PR 19 (no timeout)' '$T/log/watchdog' && ! grep -q 'parked on owner decision' '$T/log/watchdog'"
ok "overlap hold: recover names PR 19" "grep -q 'skip ENG-1: waiting for PR 19 (bin/release-holds.sh handles it)' '$T/log/recover' && ! grep -q 'parked on owner decision' '$T/log/recover'"
state review "$OLD" "$OLD" "$OLD"
"$C" set-field ENG-1 onHold true
"$C" set-field ENG-1 blockerIssue DEV-9
watchdog && recover
ok "blocker hold: watchdog names DEV-9" "grep -q 'ok ENG-1: waiting for DEV-9 (no timeout)' '$T/log/watchdog' && ! grep -q 'parked on owner decision' '$T/log/watchdog'"
ok "blocker hold: recover names DEV-9" "grep -q 'skip ENG-1: waiting for DEV-9 (bin/release-holds.sh handles it)' '$T/log/recover' && ! grep -q 'parked on owner decision' '$T/log/recover'"

# 4b2. Clearing onHold after a 120 minute park refreshes progress, so neither watchdog nor recover treats it as stale.
state review "$OLD" "$OLD" "$OLD"
"$C" set-field ENG-1 onHold true
"$C" set-field ENG-1 onHold false
watchdog && recover
ok "clearing onHold refreshes stageStartedAt" "jq -e --arg o '$OLD' '.stageStartedAt != \$o and .stageStartedAt != null' '$F' >/dev/null"
ok "clearing onHold: watchdog does not release the resumed claim" "grep -q 'ok ENG-1: stage review, .*m of 45m' '$T/log/watchdog' && ! grep -q 'WOULD release ENG-1' '$T/log/watchdog'"
ok "clearing onHold: recover does not refuse it for being stale" "! grep -q 'skip ENG-1: idle .*the watchdog handles it' '$T/log/recover' && grep -q 'WOULD resume ENG-1: relaunch stage review' '$T/log/recover'"

# 4c. Control: onHold false (or absent) still releases a stale claim.
state review "$OLD" "$OLD" "$OLD"
"$C" set-field ENG-1 onHold false
watchdog
ok "onHold false: watchdog would release" "grep -q 'WOULD release ENG-1: stage review idle .*m (limit 45m)' '$T/log/watchdog'"

# 5. No heartbeatAt behaves as before.
state dev "$NOW" "" "$NOW"
both_healthy; rc=$?
ok "no heartbeat, fresh stage is healthy for watchdog and recover" "[ $rc = 0 ]"
state dev "$OLD" "" "$OLD"
watchdog && recover
ok "no heartbeat, old stage: watchdog would release" "grep -q 'WOULD release ENG-1' '$T/log/watchdog'"
ok "no heartbeat, old stage: recover defers to the watchdog" "grep -q 'skip ENG-1: idle .*the watchdog handles it' '$T/log/recover'"

# 6. set-stage after a heartbeat drops heartbeatAt from the claim.
"$C" heartbeat ENG-1
ok "heartbeat writes heartbeatAt" "jq -e '.heartbeatAt != null' '$F' >/dev/null"
"$C" set-stage ENG-1 dev
ok "set-stage removes heartbeatAt" "jq -e 'has(\"heartbeatAt\") | not' '$F' >/dev/null"

echo "--- DEV-255: reviewWait claims are owned by watchdog.sh, never released"
NOW_S=$(date -u +%s); RW_FUTURE=$((NOW_S+600)); RW_PAST=$((NOW_S-600))
set_rw_claim() { jq --arg u "$1" '.reviewWaitUntil=$u | .prNumber=5 | .mergeSubject="Test (#5)"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"; }

state ci-wait "$OLD" "$OLD" "$OLD"; set_rw_claim "$RW_FUTURE"
watchdog
ok "reviewWait in the future: watchdog would rerun merge to recheck, not release" "grep -q 'WOULD rerun merge for ENG-1: rechecking automated reviews before' '$T/log/watchdog' && ! grep -q 'WOULD release' '$T/log/watchdog'"
recover
ok "reviewWait in the future: recover skips with no attempt" "grep -q 'skip ENG-1: waiting for automated reviews' '$T/log/recover' && jq -e '.attempts==0' '$F' >/dev/null"

state ci-wait "$OLD" "$OLD" "$OLD"; set_rw_claim "$RW_PAST"
watchdog
ok "reviewWait in the past (dry): watchdog would rerun merge, not release" "grep -q 'WOULD rerun merge for ENG-1: review wait window passed' '$T/log/watchdog' && ! grep -q 'WOULD release' '$T/log/watchdog'"
recover
ok "reviewWait in the past: recover still skips, no attempt and no rerun" "grep -q 'skip ENG-1: waiting for automated reviews' '$T/log/recover' && ! grep -q 'merge' '$T/log/recover' && jq -e '.attempts==0' '$F' >/dev/null"

# Real watchdog run: replace installed merge.sh with a logging stub and confirm it is invoked (not released).
cp "$SFT/bin/merge.sh" "$T/merge.sh.real"
cat > "$SFT/bin/merge.sh" <<EOS
#!/bin/bash
echo "stub merge \$*" >> "$T/wd-merge-called"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
state ci-wait "$OLD" "$OLD" "$OLD"; set_rw_claim "$RW_PAST"
: > "$STUB_LOG"; rm -f "$T/wd-merge-called"
"$SFT/bin/watchdog.sh" > "$T/log/watchdog-past" 2>&1
for _ in $(seq 1 30); do [ -f "$T/wd-merge-called" ] && break; sleep 0.1; done
ok "reviewWait in the past (real run): watchdog reruns merge.sh for the claim" "grep -q 'rerun merge for ENG-1 PR 5' '$T/log/watchdog-past' && grep -qx 'stub merge ENG-1 5 Test (#5)' '$T/wd-merge-called'"
ok "reviewWait in the past (real run): the claim is not released or marked needs-human" "jq -e '.stage==\"ci-wait\"' '$F' >/dev/null && ! grep -q 'needs-human' '$STUB_LOG'"

# Real watchdog run inside the window: it still reruns merge.sh so a review landing mid-window parks immediately, without
# charging an attempt or releasing the claim.
state ci-wait "$OLD" "$OLD" "$OLD"; set_rw_claim "$RW_FUTURE"
: > "$STUB_LOG"; rm -f "$T/wd-merge-called"
"$SFT/bin/watchdog.sh" > "$T/log/watchdog-future" 2>&1
for _ in $(seq 1 30); do [ -f "$T/wd-merge-called" ] && break; sleep 0.1; done
ok "reviewWait inside the window (real run): watchdog reruns merge.sh to recheck settlement" "grep -q 'rerun merge for ENG-1 PR 5' '$T/log/watchdog-future' && grep -qx 'stub merge ENG-1 5 Test (#5)' '$T/wd-merge-called'"
ok "reviewWait inside the window (real run): no attempt is charged and the claim is not released" "jq -e '.stage==\"ci-wait\" and .attempts==0' '$F' >/dev/null && ! grep -q 'needs-human' '$STUB_LOG'"
cp "$T/merge.sh.real" "$SFT/bin/merge.sh"

echo "--- DEV-547: CI wait is not a stall"
export GH_TRY_FAST=1
PUSHED_RECENT=$(utc_ago 5 M)
PUSHED_MID=$(utc_ago 50 M)
PUSHED_OLD=$(utc_ago 120 M)
set_pr() { jq --argjson n "$1" '.prNumber=$n' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"; }

# 1. Running checks with a recorded prNumber, dry run: waiting on CI, never released.
state qa "$OLD" "$OLD" "$OLD"; set_pr 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_MID" \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog" 2>&1
ok "running checks (dry): waiting on CI for PR 5, not released" "grep -q 'ok ENG-1: stage qa waiting on CI for PR 5 (1 checks running), not released' '$T/log/watchdog' && ! grep -q 'WOULD release' '$T/log/watchdog' && grep -q 'waiting on CI for PR 5' '$SFT/logs/factory.jsonl'"
ok "running checks (dry): no heartbeat is written" "jq -e --arg o '$OLD' '.heartbeatAt == \$o' '$F' >/dev/null"

# 2. Running checks, real run: heartbeat refreshes, stage stays, claim stays active, never needs-human.
state qa "$OLD" "$OLD" "$OLD"; set_pr 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_CHECKS_JSON='[{"name":"build","state":"pending"},{"name":"test","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_MID" \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-real" 2>&1
ok "running checks (real): heartbeat written newer than the old timestamps" "jq -e --arg o '$OLD' '.heartbeatAt != null and .heartbeatAt > \$o' '$F' >/dev/null"
ok "running checks (real): stage unchanged, claim active, needs-human never called" "jq -e '.stage==\"qa\"' '$F' >/dev/null && '$C' active all | grep -qx ENG-1 && ! grep -q 'needs-human' '$STUB_LOG'"
ok "running checks (real): output says waiting on CI for PR 5" "grep -q 'ok ENG-1: stage qa waiting on CI for PR 5 (2 checks running), not released' '$T/log/watchdog-real'"

# 3. No prNumber, but an open change request on factory/ENG-1 from pr list, running checks: fallback lookup.
state fix "$OLD" "$OLD" "$OLD"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_PR_LIST_JSON='[{"number":5,"state":"open"}]' STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_MID" \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog" 2>&1
ok "no prNumber: fallback lists factory/ENG-1 and keeps the claim while checks run" "grep -q 'gh pr list .*--head factory/ENG-1 --state open' '$STUB_LOG' && grep -q 'ok ENG-1: stage fix waiting on CI for PR 5 (1 checks running), not released' '$T/log/watchdog' && ! grep -q 'WOULD release' '$T/log/watchdog'"

# 4. All checks terminal plus a push 5 minutes ago: recent push is progress, not released.
state qa "$OLD" "$OLD" "$OLD"; set_pr 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_PUSHED_AT="$PUSHED_RECENT" \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog" 2>&1
ok "recent push: not released and names the push age" "grep -q 'ok ENG-1: stage qa, PR 5 pushed 5m ago, not released' '$T/log/watchdog' && ! grep -q 'WOULD release' '$T/log/watchdog' && grep -q 'pushed 5m ago, not released' '$SFT/logs/factory.jsonl'"

# 5. Control: all checks terminal and the push is old, so it still releases exactly as before.
state qa "$OLD" "$OLD" "$OLD"; set_pr 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog" 2>&1
ok "terminal checks, old push: still WOULD release as today" "grep -q 'WOULD release ENG-1: stage qa idle .*m (limit 45m)' '$T/log/watchdog'"

# 6. Unreadable checks: fail closed, no release and no heartbeat written.
state qa "$OLD" "" "$OLD"; set_pr 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_CHECKS_FAIL=1 STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-unreadable" 2>&1
ok "unreadable checks: printed and logged, not released, no heartbeat" "grep -q 'skip ENG-1: stage qa idle .*m but PR 5 checks could not be read, not released' '$T/log/watchdog-unreadable' && grep -q 'PR 5 checks could not be read, not released' '$SFT/logs/factory.jsonl' && ! grep -q 'WOULD release' '$T/log/watchdog-unreadable' && jq -e '.stage==\"qa\" and (has(\"heartbeatAt\") | not)' '$F' >/dev/null && ! grep -q 'needs-human' '$STUB_LOG'"

# 7. Pending checks older than limits.ciWaitMaxMinutes: stop heartbeating and release (dry and real).
state qa "$OLD" "$OLD" "$OLD"; set_pr 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-ci-exceeded-dry" 2>&1
ok "pending checks past ciWaitMaxMinutes (dry): WOULD release, no CI wait, no heartbeat write" "grep -q 'WOULD release ENG-1: stage qa idle .*m (limit 45m)' '$T/log/watchdog-ci-exceeded-dry' && ! grep -q 'waiting on CI' '$T/log/watchdog-ci-exceeded-dry' && jq -e --arg o '$OLD' '.heartbeatAt == \$o' '$F' >/dev/null"

state qa "$OLD" "$OLD" "$OLD"; set_pr 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-ci-exceeded-real" 2>&1
ok "pending checks past ciWaitMaxMinutes (real): released with needs-human, no heartbeat refresh" "grep -q 'released ENG-1: stage qa idle .*m' '$T/log/watchdog-ci-exceeded-real' && ! grep -q 'waiting on CI' '$T/log/watchdog-ci-exceeded-real' && jq -e --arg o '$OLD' '.stage==\"released\" and .heartbeatAt == \$o' '$F' >/dev/null && grep -q 'needs-human' '$STUB_LOG'"

# 8. limits.ciWaitMaxMinutes from policy bounds the wait (30m limit with a 50m old push releases).
jq '.limits.ciWaitMaxMinutes=30' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
state qa "$OLD" "$OLD" "$OLD"; set_pr 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_MID" \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-ci-policy" 2>&1
ok "configured ciWaitMaxMinutes 30: pending checks on a 50m old push would release" "grep -q 'WOULD release ENG-1: stage qa idle .*m (limit 45m)' '$T/log/watchdog-ci-policy' && ! grep -q 'waiting on CI' '$T/log/watchdog-ci-policy'"
jq '.limits.ciWaitMaxMinutes=60' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"

# 9. Unreadable push time falls back to the ciWaitStartedAt claim field for the bound.
state qa "$OLD" "$OLD" "$OLD"; set_pr 5
jq --arg t "$PUSHED_OLD" '.ciWaitStartedAt=$t' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="" \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-ci-field" 2>&1
ok "unreadable push time: old ciWaitStartedAt bounds pending checks and would release" "grep -q 'WOULD release ENG-1: stage qa idle .*m (limit 45m)' '$T/log/watchdog-ci-field' && ! grep -q 'waiting on CI' '$T/log/watchdog-ci-field'"

state qa "$OLD" "$OLD" "$OLD"; set_pr 5
jq --arg t "$PUSHED_RECENT" '.ciWaitStartedAt=$t' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="" \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-ci-field-recent" 2>&1
ok "unreadable push time: recent ciWaitStartedAt keeps waiting on CI" "grep -q 'ok ENG-1: stage qa waiting on CI for PR 5 (1 checks running), not released' '$T/log/watchdog-ci-field-recent' && ! grep -q 'WOULD release' '$T/log/watchdog-ci-field-recent'"

# 10. Failed open PR lookup: fail closed, log, unlock and continue; no release or heartbeat.
state qa "$OLD" "" "$OLD"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_PR_LIST_FAIL=1 STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-prlistfail" 2>&1
ok "failed PR lookup: printed and logged, not released, no heartbeat or needs-human" "grep -q 'skip ENG-1: stage qa idle .*m but open PR list for factory/ENG-1 could not be read, not released' '$T/log/watchdog-prlistfail' && grep -q 'open PR list for factory/ENG-1 could not be read, not released' '$SFT/logs/factory.jsonl' && jq -e '.stage==\"qa\" and (has(\"heartbeatAt\") | not)' '$F' >/dev/null && ! grep -q 'needs-human' '$STUB_LOG'"
ok "failed PR lookup: per-ticket lock is released" "! '$SFT/bin/lock.sh' show claim-test-app-ENG-1 >/dev/null 2>&1"

# 11. A fresh heartbeat cannot hide the CI wait deadline past ciWaitMaxMinutes.
state qa "$OLD" "$NOW" "$OLD"; set_pr 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-ci-hb-exceeded" 2>&1
ok "fresh heartbeat, stale stage, pending checks past ciWaitMaxMinutes: WOULD release" "grep -q 'WOULD release ENG-1: stage qa idle .*m (limit 45m)' '$T/log/watchdog-ci-hb-exceeded' && ! grep -q 'waiting on CI' '$T/log/watchdog-ci-hb-exceeded'"

state qa "$OLD" "$OLD" "$OLD"; set_pr 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_MID" \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-ci-hb" 2>&1
ok "fresh heartbeat, pending checks within ciWaitMaxMinutes: still waiting on CI" "grep -q 'ok ENG-1: stage qa waiting on CI for PR 5 (1 checks running), not released' '$T/log/watchdog-ci-hb' && jq -e '.heartbeatAt != null and .heartbeatAt > \"$OLD\"' '$F' >/dev/null"

# 12. A permanent cr_checks failure (GitLab exit 3) reaches stalled-claim handling instead of failing closed.
state qa "$OLD" "$OLD" "$OLD"; set_pr 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_CHECKS_RC=3 STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-checks-permanent" 2>&1
ok "permanent cr_checks failure (exit 3): WOULD release, not treated as unreadable" "grep -q 'WOULD release ENG-1: stage qa idle .*m (limit 45m)' '$T/log/watchdog-checks-permanent' && ! grep -q 'checks could not be read' '$T/log/watchdog-checks-permanent'"

# 13. The fallback CI timer is scoped to the current head and cleared on stage change and reclaim.
state qa "$OLD" "$OLD" "$OLD"; set_pr 5
jq --arg t "$PUSHED_OLD" '.ciWaitStartedAt=$t | .ciWaitHead="deadbeef"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="" STUB_HEAD_SHA=abc123 \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-ci-newhead" 2>&1
ok "new head resets the old ciWaitStartedAt timer and keeps waiting on CI" "grep -q 'ok ENG-1: stage qa waiting on CI for PR 5 (1 checks running), not released' '$T/log/watchdog-ci-newhead' && ! grep -q 'WOULD release\|^released ' '$T/log/watchdog-ci-newhead' && jq -e --arg o '$PUSHED_OLD' '.ciWaitHead==\"abc123\" and .ciWaitStartedAt != \$o' '$F' >/dev/null"

state qa "$OLD" "$OLD" "$OLD"; set_pr 5
jq --arg t "$PUSHED_OLD" '.ciWaitStartedAt=$t | .ciWaitHead="abc123"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
"$C" set-stage ENG-1 qa
ok "set-stage clears ciWaitStartedAt and ciWaitHead" "jq -e '(has(\"ciWaitStartedAt\")|not) and (has(\"ciWaitHead\")|not)' '$F' >/dev/null"

state qa "$OLD" "$OLD" "$OLD"; set_pr 5
jq --arg t "$PUSHED_OLD" '.ciWaitStartedAt=$t | .ciWaitHead="abc123"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
"$C" release ENG-1 released
"$C" claim ENG-1 || exit 1
ok "reclaiming a released ticket clears ciWaitStartedAt and ciWaitHead" "jq -e '(has(\"ciWaitStartedAt\")|not) and (has(\"ciWaitHead\")|not)' '$F' >/dev/null"

# 14. Recovery keeps the same bounded pending-CI exemption before releasing at the attempt cap.
state qa "$OLD" "$OLD" "$OLD"; set_pr 5
jq '.attempts=3' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_MID" \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-ci-sweep" 2>&1
ok "watchdog keeps the pending-CI claim at the attempts cap" "grep -q 'ok ENG-1: stage qa waiting on CI for PR 5' '$T/log/watchdog-ci-sweep' && ! grep -q 'WOULD release\|^released ' '$T/log/watchdog-ci-sweep'"
STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_MID" \
  "$SFT/bin/recover.sh" --dry > "$T/log/recover-ci-wait" 2>&1
ok "recover preserves the pending-CI exemption after the watchdog heartbeat" "grep -q 'skip ENG-1: waiting on CI for PR 5 (1 checks running), not released' '$T/log/recover-ci-wait' && ! grep -q 'WOULD release' '$T/log/recover-ci-wait' && jq -e '.stage==\"qa\" and .attempts==3' '$F' >/dev/null"

state qa "$OLD" "$NOW" "$OLD"; set_pr 5
jq '.attempts=3' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/recover.sh" --dry > "$T/log/recover-ci-overdue" 2>&1
ok "recover still releases at the cap once the CI wait bound is exceeded" "grep -q 'WOULD release ENG-1 with needs-human: 3 recovery attempts used' '$T/log/recover-ci-overdue' && ! grep -q 'waiting on CI' '$T/log/recover-ci-overdue'"

echo "--- DEV-571: watchdog releases the terminal of its own released worker"
state qa "$OLD" "$OLD" "$OLD"
jq '.dispatchId="disp-live"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=working "$SFT/bin/watchdog.sh" > "$T/log/watchdog-worker-live" 2>&1
ok "a stalled live worker is stopped once through the shared helper" "grep -q '^orca orchestration worker-stop --dispatch disp-live ' '$STUB_LOG' && [ \"\$(grep -c '^orca orchestration worker-stop ' '$STUB_LOG')\" = 1 ] && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-live\"' '$F' >/dev/null"
ok "the watchdog stop is logged once as a stopped worker" "grep -q 'stopped worker disp-live (watchdog released the claim)' '$SFT/logs/factory.jsonl'"
state qa "$OLD" "$OLD" "$OLD"
jq '.dispatchId="disp-settled"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=settled "$SFT/bin/watchdog.sh" > "$T/log/watchdog-worker-settled" 2>&1
ok "a stalled settled worker has its open terminal released instead of a worker-stop" "grep -q '^orca orchestration worker-release --dispatch disp-settled ' '$STUB_LOG' && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-settled\"' '$F' >/dev/null"
state qa "$OLD" "$OLD" "$OLD"
jq '.dispatchId="disp-unreadable"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=none "$SFT/bin/watchdog.sh" > "$T/log/watchdog-worker-unreadable" 2>&1
ok "a stalled worker whose status is unreadable still gets worker-stop on watchdog release" "grep -q '^orca orchestration worker-stop --dispatch disp-unreadable ' '$STUB_LOG' && [ \"\$(grep -c '^orca orchestration worker-stop ' '$STUB_LOG')\" = 1 ] && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-unreadable\"' '$F' >/dev/null && grep -q 'stopped worker disp-unreadable (watchdog released the claim)' '$SFT/logs/factory.jsonl'"

echo "--- DEV-571: an unreadable refreshed worker-show still attempts the stop on watchdog release"
rm -f "$STUB_LOG.ws-count"
state qa "$OLD" "$OLD" "$OLD"
jq '.dispatchId="disp-refresh-1"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=working WATCHDOG_WORKER_FAIL_AFTER=1 "$SFT/bin/watchdog.sh" > "$T/log/watchdog-worker-refresh-1" 2>&1
ok "a refreshed unreadable status in worker_close_dispatch stops the watchdog worker once and records it" "grep -q '^orca orchestration worker-stop --dispatch disp-refresh-1 ' '$STUB_LOG' && [ \"\$(grep -c '^orca orchestration worker-stop ' '$STUB_LOG')\" = 1 ] && ! grep -q '^orca orchestration worker-release ' '$STUB_LOG' && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-refresh-1\"' '$F' >/dev/null && grep -q 'stopped worker disp-refresh-1 (watchdog released the claim)' '$SFT/logs/factory.jsonl' && ! grep -q 'WARNING' '$SFT/logs/factory.jsonl'"

rm -f "$STUB_LOG.ws-count"
state qa "$OLD" "$OLD" "$OLD"
jq '.dispatchId="disp-refresh-2"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=working WATCHDOG_WORKER_FAIL_AFTER=2 "$SFT/bin/watchdog.sh" > "$T/log/watchdog-worker-refresh-2" 2>&1
ok "a refreshed unreadable status in worker_stop_running stops the watchdog worker once and records it" "grep -q '^orca orchestration worker-stop --dispatch disp-refresh-2 ' '$STUB_LOG' && [ \"\$(grep -c '^orca orchestration worker-stop ' '$STUB_LOG')\" = 1 ] && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-refresh-2\"' '$F' >/dev/null && grep -q 'stopped worker disp-refresh-2 (watchdog released the claim)' '$SFT/logs/factory.jsonl'"

rm -f "$STUB_LOG.ws-count"
state qa "$OLD" "$OLD" "$OLD"
jq '.dispatchId="disp-refresh-fail"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=working WATCHDOG_WORKER_FAIL_AFTER=1 WATCHDOG_WORKER_STOP_FAIL=1 "$SFT/bin/watchdog.sh" > "$T/log/watchdog-worker-refresh-fail" 2>&1
ok "a failed watchdog stop after a refreshed unreadable status records nothing and warns once" "grep -q '^orca orchestration worker-stop --dispatch disp-refresh-fail ' '$STUB_LOG' && [ \"\$(grep -c '^orca orchestration worker-stop ' '$STUB_LOG')\" = 1 ] && jq -e '.stage==\"released\" and (has(\"stoppedDispatchId\")|not)' '$F' >/dev/null && grep -q 'WARNING: worker stop failed for disp-refresh-fail' '$SFT/logs/factory.jsonl'"

for kind in open already; do
  rm -f "$STUB_LOG.ws-count"
  state qa "$OLD" "$OLD" "$OLD"
  jq --arg d "disp-refresh-$kind" '.dispatchId=$d' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  WATCHDOG_WORKER_MODE=working WATCHDOG_WORKER_FAIL_AFTER=3 WATCHDOG_WORKER_STOP_RESULT=$kind "$SFT/bin/watchdog.sh" > "$T/log/watchdog-worker-refresh-$kind" 2>&1
  ok "an unreadable status after the watchdog worker-stop ($kind) releases without a second stop" "grep -q '^orca orchestration worker-stop --dispatch disp-refresh-$kind ' '$STUB_LOG' && [ \"\$(grep -c '^orca orchestration worker-stop ' '$STUB_LOG')\" = 1 ] && grep -q '^orca orchestration worker-release --dispatch disp-refresh-$kind ' '$STUB_LOG' && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-refresh-'$kind'\"' '$F' >/dev/null"
done

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
