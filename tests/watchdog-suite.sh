#!/bin/bash
# tests/watchdog-suite.sh [REPO_DIR]
# Stub test for progress timestamps shared by bin/watchdog.sh and bin/recover.sh.
# Uses a fake HOME, a local bare origin and stub gh/orca; real tools and network untouched.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-watchdog-suite.XXXXXX") || exit 2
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
esac
exit 0
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$*" in
  "linear issue "*) echo '{"result":{"issue":{"identifier":"ENG-1","labels":[],"title":"Stuck check","description":"Test claim."},"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}';;
  "orchestration worker-show "*) echo '{"ok":false,"result":{"stage":"settled"}}';;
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
OLD=$(date -u -v-120M +%FT%TZ)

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

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
