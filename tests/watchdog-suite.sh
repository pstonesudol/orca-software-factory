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
  *"--json isDraft"*)
    [ "${STUB_IS_DRAFT_FAIL:-0}" = 1 ] && { echo "gh: simulated draft status read failure" >&2; exit 1; }
    printf '{"isDraft":%s}\n' "${STUB_IS_DRAFT:-false}"; exit 0;;
  *"--json state "*) echo '{"state":"merged"}'; exit 0;;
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
  "linear issue "*)
    [ "${STUB_LINEAR_FAIL:-0}" = 1 ] && { echo 'simulated linear read failure' >&2; exit 1; }
    ST="${STUB_LINEAR_STATE-In Progress}"
    STATE_JSON=",\"state\":{\"name\":\"$ST\"}"
    case "${STUB_LINEAR_STATE_MISSING:-0}" in
      1) STATE_JSON=',"state":null';;
      missing) STATE_JSON="";;
    esac
    printf '{"result":{"issue":{"identifier":"ENG-1","labels":[],"title":"Stuck check","description":"Test claim."%s},"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}\n' "$STATE_JSON";;
  "linear status set "*) echo "Set $4 to ${6:-Done}";;
  "orchestration worker-show "*)
    d=""; shift 2
    while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
    if [ -n "${WATCHDOG_WORKER_FAIL_AFTER:-}" ]; then
      c=$(cat "$STUB_LOG.ws-count" 2>/dev/null || echo 0)
      c=$((c + 1))
      printf '%s\n' "$c" > "$STUB_LOG.ws-count"
      if [ "$c" -gt "$WATCHDOG_WORKER_FAIL_AFTER" ]; then echo 'simulated worker-show failure' >&2; exit 1; fi
    fi
    case " ${STUB_WORKER_SHOW_FAIL_IDS:-} " in *" $d "*) echo "simulated worker-show failure for $d" >&2; exit 1;; esac
    for pair in ${STUB_HANDOVER_MAP:-}; do
      if [ "${pair%%=*}" = "$d" ]; then
        to=${pair#*=}
        case " ${STUB_HANDOVER_UNKNOWN:-} " in
          *" $d "*)
            printf '{"ok":true,"result":{"stage":"running","dispatch":{"status":"dispatched"},"worker":{"state":"running","stage":"running"},"projection":{"stage":{"detail":"running","activity":"working"},"liveness":{"verdict":"unknown"}},"handedOnTo":"%s"}}\n' "$to";;
          *)
            printf '{"ok":true,"result":{"stage":"settled","state":"succeeded","worker":{"state":"succeeded","stage":"settled"},"dispatch":{"status":"completed"},"projection":{"stage":{"detail":"settled"},"liveness":{"verdict":"exited"}},"handedOnTo":"%s"}}\n' "$to";;
        esac
        exit 0
      fi
    done
    case " ${STUB_HANDOVER_UNKNOWN_IDS:-} " in
      *" $d "*)
        printf '{"ok":true,"result":{"stage":"running","dispatch":{"status":"dispatched"},"worker":{"state":"running","stage":"running"},"projection":{"stage":{"detail":"running","activity":"working"},"liveness":{"verdict":"unknown"}}}}\n'
        exit 0;;
    esac
    case " ${STUB_HANDOVER_LIVE:-} " in
      *" $d "*)
        now_ms=$(( $(date +%s) * 1000 ))
        printf '{"ok":true,"result":{"stage":"running","dispatch":{"status":"dispatched"},"worker":{"state":"running","stage":"running"},"projection":{"stage":{"detail":"running","activity":"working"},"liveness":{"verdict":"live"},"evidence":{"lastObservedAt":%s}}}}\n' "$now_ms"
        exit 0;;
    esac
    if [ "$d" = disp-old-settled ]; then
      # A recorded dispatch that already settled before a later, killed-before-recording start
      # left its own mark: always exited here, regardless of STUB_WORKER_JSON, which answers for
      # whichever dispatch the mark itself resolves to instead.
      printf '{"ok":true,"result":{"dispatch":{"id":"%s","status":"completed","completedAt":"2026-01-01T00:00:00Z","progressUpdatedAt":null},"worker":{"dispatchId":"%s","state":"succeeded","stage":"settled","updatedAt":"2026-01-01T00:00:00Z"},"projection":{"stage":{"worker":"succeeded","dispatch":"completed","detail":"settled","activity":"unknown"},"liveness":{"verdict":"exited","source":"execution_host"},"resource":{"releaseState":"not_requested","terminalState":"reclaimable"},"nextAction":{"kind":"release","argv":["orchestration","worker-release","--dispatch","%s"]}},"terminalResource":{"releaseState":"not_requested"}}}' "$d" "$d" "$d"
    elif [ "$d" = disp-old-unreadable ]; then
      # A recorded dispatch whose own status cannot be read, with a mark also on the claim: always
      # a read failure here, regardless of STUB_WORKER_JSON.
      echo 'simulated worker-show failure for the recorded dispatch' >&2
      exit 1
    elif [ -n "$STUB_WORKER_JSON" ]; then
      printf '%s\n' "$STUB_WORKER_JSON"
    else
      case "${WATCHDOG_WORKER_MODE:-none}" in
        working)
          # lastObservedAt 0 makes this a stalled silent worker under the watchdog gate, so it
          # reaches the release path whose terminal stop the DEV-571 checks cover.
          printf '{"ok":true,"result":{"dispatch":{"id":"%s","status":"dispatched","completedAt":null,"progressUpdatedAt":null},"worker":{"dispatchId":"%s","state":"ready","stage":"input_accepted","updatedAt":"2026-01-01T00:00:00Z"},"projection":{"stage":{"worker":"ready","dispatch":"dispatched","detail":"input_accepted","activity":"working"},"liveness":{"verdict":"live","source":"execution_host"},"evidence":{"lastObservedAt":0},"resource":{"releaseState":"not_requested","terminalState":"active"},"nextAction":{"kind":"none","argv":[]}}}}' "$d" "$d";;
        settled)
          printf '{"ok":true,"result":{"dispatch":{"id":"%s","status":"completed","completedAt":"2026-01-01T00:00:00Z","progressUpdatedAt":null},"worker":{"dispatchId":"%s","state":"succeeded","stage":"settled","updatedAt":"2026-01-01T00:00:00Z"},"projection":{"stage":{"worker":"succeeded","dispatch":"completed","detail":"settled","activity":"unknown"},"liveness":{"verdict":"exited","source":"execution_host"},"resource":{"releaseState":"not_requested","terminalState":"reclaimable"},"nextAction":{"kind":"release","argv":["orchestration","worker-release","--dispatch","%s"]}},"terminalResource":{"releaseState":"not_requested"}}}' "$d" "$d" "$d";;
        *) echo '{"ok":false,"result":{"stage":"settled"}}';;
      esac
    fi
    [ -n "$STUB_WORKER_RC" ] && exit "$STUB_WORKER_RC";;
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
  "orchestration inbox "*)
    if [ "${STUB_QUESTION_FAIL:-0}" = 1 ]; then echo "inbox failed" >&2; exit 1; fi
    if [ -n "${STUB_QUESTION_JSON:-}" ]; then printf '%s\n' "$STUB_QUESTION_JSON"; exit 0; fi
    if [ "${STUB_QUESTION:-0}" = 1 ]; then echo '{"ok":true,"result":{"messages":[{"id":"q1","from":"disp-1","questionStatus":"pending"}]}}'; else echo '{"ok":true,"result":{"messages":[]}}'; fi; exit 0;;
  "orchestration worker-list "*)
    echo "worker-list-env ${ORCA_AGENT_SESSION_ID:-unset}" >> "$STUB_LOG"
    [ "${STUB_WORKER_LIST_FAIL:-0}" = 1 ] && exit 1
    if [ "${STUB_WORKER_LIST_RAW+set}" = set ]; then printf '%s\n' "$STUB_WORKER_LIST_RAW"; exit 0; fi
    if [ -n "${STUB_WORKER_LIST:-}" ]; then printf '%s\n' "$STUB_WORKER_LIST"; exit 0; fi
    printf '{"ok":true,"result":{"workers":[],"scope":{"source":"all"},"nextCursor":null}}\n';;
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

# 4b1a. A recorded wait names what it waits for and is never timed out, released or relaunched.
state review "$OLD" "$OLD" "$OLD"
"$C" set-field ENG-1 onHold true
"$C" set-field ENG-1 waitingForPr 144
watchdog && recover
ok "recorded PR wait: watchdog names PR 144 and never times out" "grep -q 'ok ENG-1: parked waiting for PR 144 (no timeout, no automatic release)' '$T/log/watchdog' && ! grep -q 'WOULD release ENG-1' '$T/log/watchdog' && ! grep -q 'parked on owner decision' '$T/log/watchdog'"
ok "recorded PR wait: recover names PR 144 and never relaunches" "grep -q 'skip ENG-1: parked waiting for PR 144 (no recovery, no automatic release)' '$T/log/recover' && ! grep -q 'bin/release-holds.sh handles it' '$T/log/recover' && ! grep -q 'WOULD resume ENG-1' '$T/log/recover' && ! grep -q 'parked on owner decision' '$T/log/recover'"
state review "$OLD" "$OLD" "$OLD"
"$C" set-field ENG-1 onHold true
"$C" set-field ENG-1 waitingForIssue DEV-9
watchdog && recover
ok "recorded ticket wait: watchdog names DEV-9 and never times out" "grep -q 'ok ENG-1: parked waiting for DEV-9 (no timeout, no automatic release)' '$T/log/watchdog' && ! grep -q 'WOULD release ENG-1' '$T/log/watchdog' && ! grep -q 'parked on owner decision' '$T/log/watchdog'"
ok "recorded ticket wait: recover names DEV-9 and never relaunches" "grep -q 'skip ENG-1: parked waiting for DEV-9 (no recovery, no automatic release)' '$T/log/recover' && ! grep -q 'bin/release-holds.sh handles it' '$T/log/recover' && ! grep -q 'WOULD resume ENG-1' '$T/log/recover' && ! grep -q 'parked on owner decision' '$T/log/recover'"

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
ok "recent push: not released and names the push age" "grep -q 'ok ENG-1: stage qa, PR 5 pushed [0-9]*m ago, not released' '$T/log/watchdog' && ! grep -q 'WOULD release' '$T/log/watchdog' && grep -q 'pushed [0-9]*m ago, not released' '$SFT/logs/factory.jsonl'"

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
ok "recover still releases at the cap once the CI wait bound is exceeded" "grep -q 'WOULD release ENG-1 with needs-human: 3 of 3 repair rounds for real problems used (limits.maxRemediationAttempts)' '$T/log/recover-ci-overdue' && ! grep -q 'waiting on CI' '$T/log/recover-ci-overdue'"

echo "--- DEV-584: a live, active worker is not stopped"
OLD240=$(utc_ago 240 M)
NOW_S=$(date -u +%s)
OBS1=$(( (NOW_S - 60) * 1000 ))
OBS2=$(( (NOW_S - 120) * 1000 ))
OBS10=$(( (NOW_S - 600) * 1000 ))
OBS90=$(( (NOW_S - 5400) * 1000 ))
set_dispatch() { jq --arg d "$1" '.dispatchId=$d' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"; }
worker_json() { # LIVENESS ACTIVITY LAST_OBSERVED_AT_MS [DISPATCH_STATUS]
  if [ -n "${4:-}" ]; then
    jq -nc --arg v "$1" --arg a "$2" --argjson o "$3" --arg d "$4" \
      '{ok:true,result:{stage:"running",dispatch:{status:$d},liveness:$v,activity:$a,projection:{liveness:{verdict:$v},stage:{activity:$a},evidence:{lastObservedAt:$o}}}}'
  else
    jq -nc --arg v "$1" --arg a "$2" --argjson o "$3" \
      '{ok:true,result:{stage:"running",liveness:$v,activity:$a,projection:{liveness:{verdict:$v},stage:{activity:$a},evidence:{lastObservedAt:$o}}}}'
  fi
}
worker_json_bg() { # LIVENESS ACTIVITY LAST_OBSERVED_AT_MS BACKGROUND_WAIT_JSON [DISPATCH_STATUS]
  jq -nc --arg v "$1" --arg a "$2" --argjson o "$3" --argjson bw "$4" --arg d "${5:-}" \
    '{ok:true,result:{stage:"running",liveness:$v,activity:$a,projection:{liveness:{verdict:$v},stage:{activity:$a,backgroundWait:$bw},evidence:{lastObservedAt:$o}}}}
     + (if $d == "" then {} else {dispatch:{status:$d}} end)'
}
set_default_limits() { jq '.limits.workerSilenceMinutes=30 | .limits.workerHardCapMinutes=180' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"; }

# 1. Past the timeout, live and active 2 minutes ago: dry and real keep the claim, no stop and no release.
state dev "$OLD" "$OLD" "$OLD"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working "$OBS2") "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-live-dry" 2>&1
ok "live active (dry): kept with reason naming dispatch and activity age" "grep -q 'ok ENG-1: stage dev idle [0-9]*m but worker disp-1 is live and active [0-9]*m ago, not released' '$T/log/watchdog-live-dry' && ! grep -q 'WOULD release' '$T/log/watchdog-live-dry' && ! grep -q '^released' '$T/log/watchdog-live-dry'"
ok "live active (dry): no worker-stop, no needs-human, reason logged" "! grep -q 'worker-stop' '$STUB_LOG' && ! grep -q 'needs-human' '$STUB_LOG' && grep -q 'worker disp-1 is live and active [0-9]*m ago, not released' '$SFT/logs/factory.jsonl'"
ok "live active (dry): stage and heartbeat unchanged" "jq -e --arg o '$OLD' '.stage==\"dev\" and .heartbeatAt == \$o' '$F' >/dev/null"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working "$OBS2") "$SFT/bin/watchdog.sh" > "$T/log/watchdog-live-real" 2>&1
ok "live active (real): kept, reason printed and logged, no stop or release" "grep -q 'ok ENG-1: stage dev idle [0-9]*m but worker disp-1 is live and active [0-9]*m ago, not released' '$T/log/watchdog-live-real' && grep -q 'worker disp-1 is live and active [0-9]*m ago, not released' '$SFT/logs/factory.jsonl' && ! grep -q 'worker-stop' '$STUB_LOG' && ! grep -q 'needs-human' '$STUB_LOG' && '$C' active all | grep -qx ENG-1"
ok "live active (real): stage and heartbeat unchanged" "jq -e --arg o '$OLD' '.stage==\"dev\" and .heartbeatAt == \$o' '$F' >/dev/null"

# 2. Exited worker: released with the same wording as today.
state fix "$OLD" "$OLD" "$OLD"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json exited unknown null) "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-exited-dry" 2>&1
ok "exited worker (dry): WOULD release with the old wording" "grep -q 'WOULD release ENG-1: stage fix idle [0-9]*m (limit 45m)' '$T/log/watchdog-exited-dry' && ! grep -q 'hard cap\|silent\|live and active' '$T/log/watchdog-exited-dry'"
state fix "$OLD" "$OLD" "$OLD"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json exited unknown null) "$SFT/bin/watchdog.sh" > "$T/log/watchdog-exited-real" 2>&1
ok "exited worker (real): released with needs-human and the old wording" "grep -q '^released ENG-1: stage fix idle [0-9]*m' '$T/log/watchdog-exited-real' && grep -q 'released with needs-human: stage fix made no progress for [0-9]* minutes (limit 45)' '$SFT/logs/factory.jsonl' && grep -q 'needs-human' '$STUB_LOG' && jq -e '.stage==\"released\"' '$F' >/dev/null"

# 2a. A missing dispatch: worker-show exits 1 with error.code dispatch_not_found, which is gone, not unreadable.
GONE_JSON='{"ok":false,"error":{"code":"dispatch_not_found","message":"Worker Dispatch disp-gone was not found."}}'
state fix "$OLD" "$OLD" "$OLD"; set_dispatch disp-gone
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_RC=1 STUB_WORKER_JSON="$GONE_JSON" "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-gone-dry" 2>&1
ok "dispatch_not_found (dry): WOULD release with the old wording, not unreadable" "grep -q 'WOULD release ENG-1: stage fix idle [0-9]*m (limit 45m)' '$T/log/watchdog-gone-dry' && ! grep -q 'status could not be read\|workerProbeFails' '$T/log/watchdog-gone-dry' && jq -e 'has(\"workerProbeFails\") | not' '$F' >/dev/null"
state fix "$OLD" "$OLD" "$OLD"; set_dispatch disp-gone
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_RC=1 STUB_WORKER_JSON="$GONE_JSON" "$SFT/bin/watchdog.sh" > "$T/log/watchdog-gone-real" 2>&1
ok "dispatch_not_found (real): released with needs-human and the old wording" "grep -q '^released ENG-1: stage fix idle [0-9]*m' '$T/log/watchdog-gone-real' && grep -q 'released with needs-human: stage fix made no progress for [0-9]* minutes (limit 45)' '$SFT/logs/factory.jsonl' && grep -q 'needs-human' '$STUB_LOG' && jq -e '.stage==\"released\"' '$F' >/dev/null && ! grep -q 'status could not be read' '$SFT/logs/factory.jsonl'"

# 2b. A finished worker with an open terminal reads live with activity done and a completed dispatch: released, not reported live and active.
state fix "$OLD" "$OLD" "$OLD"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live "done" "$OBS2" completed) "$SFT/bin/watchdog.sh" > "$T/log/watchdog-done" 2>&1
ok "done activity worker with completed dispatch (real): finished and released, not reported live and active" "grep -q '^released ENG-1: stage fix idle [0-9]*m' '$T/log/watchdog-done' && ! grep -q 'live and active' '$T/log/watchdog-done' && grep -q 'worker disp-1 has finished (activity done)' '$SFT/logs/factory.jsonl' && grep -q 'needs-human' '$STUB_LOG' && jq -e '.stage==\"released\"' '$F' >/dev/null"

# 2b1. Activity done with a failed dispatch is also finished: released at once.
state fix "$OLD" "$OLD" "$OLD"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live "done" "$OBS2" failed) "$SFT/bin/watchdog.sh" > "$T/log/watchdog-done-failed" 2>&1
ok "done activity worker with failed dispatch (real): finished and released" "grep -q '^released ENG-1: stage fix idle [0-9]*m' '$T/log/watchdog-done-failed' && grep -q 'worker disp-1 has finished (activity done)' '$SFT/logs/factory.jsonl' && grep -q 'needs-human' '$STUB_LOG' && jq -e '.stage==\"released\"' '$F' >/dev/null"

# 2b2. Live with activity done but the dispatch still open: recent activity is kept, not released or stopped.
state fix "$OLD" "$OLD" "$OLD"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live "done" "$OBS2" dispatched) "$SFT/bin/watchdog.sh" > "$T/log/watchdog-done-open" 2>&1
ok "done activity with open dispatch and recent activity: kept as live and active" "grep -q 'ok ENG-1: stage fix idle [0-9]*m but worker disp-1 is live and active [0-9]*m ago, not released' '$T/log/watchdog-done-open' && ! grep -q 'has finished\|^released\|WOULD release' '$T/log/watchdog-done-open' && ! grep -q 'worker-stop' '$STUB_LOG' && ! grep -q 'needs-human' '$STUB_LOG' && '$C' active all | grep -qx ENG-1"
ok "done activity with open dispatch: stage unchanged" "jq -e '.stage==\"fix\"' '$F' >/dev/null"

# 2b3. Live with activity done and an open dispatch but silent: the silence limit still stops and releases it.
state fix "$OLD" "$OLD" "$OLD"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live "done" "$OBS90" dispatched) "$SFT/bin/watchdog.sh" > "$T/log/watchdog-done-open-silent" 2>&1
ok "done activity with open dispatch and silence past the limit: stopped and released" "grep -q 'live but silent for 9[0-9]m (silence limit 30m)' '$T/log/watchdog-done-open-silent' && grep -q 'orca orchestration worker-stop --dispatch disp-1' '$STUB_LOG' && grep -q 'needs-human' '$STUB_LOG' && jq -e '.stage==\"released\"' '$F' >/dev/null"

# 3. Past the timeout with no dispatch recorded: released as today, no probe.
state dev "$OLD" "$OLD" "$OLD"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-nodispatch-dry" 2>&1
ok "no dispatch (dry): WOULD release as today without probing" "grep -q 'WOULD release ENG-1: stage dev idle [0-9]*m (limit 45m)' '$T/log/watchdog-nodispatch-dry' && ! grep -q 'worker-show' '$STUB_LOG'"
state dev "$OLD" "$OLD" "$OLD"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/watchdog.sh" > "$T/log/watchdog-nodispatch-real" 2>&1
ok "no dispatch (real): released with needs-human as today" "grep -q '^released ENG-1: stage dev idle' '$T/log/watchdog-nodispatch-real' && grep -q 'needs-human' '$STUB_LOG' && jq -e '.stage==\"released\"' '$F' >/dev/null && ! grep -q 'worker-show' '$STUB_LOG'"

# 4. Live but silent for 90 minutes: stopped and released, log names the silence.
state dev "$OLD" "$OLD" "$OLD"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working "$OBS90") "$SFT/bin/watchdog.sh" > "$T/log/watchdog-silent" 2>&1
ok "live silent worker: stopped and released, log names the silence" "grep -q 'live but silent for 9[0-9]m (silence limit 30m)' '$T/log/watchdog-silent' && grep -q 'orca orchestration worker-stop --dispatch disp-1' '$STUB_LOG' && grep -q 'needs-human' '$STUB_LOG' && grep -q 'live but silent for 9[0-9]m (silence limit 30m)' '$SFT/logs/factory.jsonl' && jq -e '.stage==\"released\"' '$F' >/dev/null"

# 5. Live and active, but past the 180 minute hard cap: stopped and released.
state dev "$OLD240" "$OLD240" "$OLD240"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working "$OBS1") "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-hardcap-dry" 2>&1
ok "past hard cap (dry): reads the chain and WOULD release with the cap reason" "grep -q 'WOULD release ENG-1: stage dev idle .*ran 24[0-9]m, past the 180m hard cap' '$T/log/watchdog-hardcap-dry' && grep -q 'orca orchestration worker-show --dispatch disp-1' '$STUB_LOG'"
state dev "$OLD240" "$OLD240" "$OLD240"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working "$OBS1") "$SFT/bin/watchdog.sh" > "$T/log/watchdog-hardcap" 2>&1
ok "past hard cap: live active worker is stopped and released, line names the cap" "grep -q 'ran 24[0-9]m, past the 180m hard cap' '$T/log/watchdog-hardcap' && grep -q 'ran 24[0-9]m, past the 180m hard cap' '$SFT/logs/factory.jsonl' && grep -q 'orca orchestration worker-stop --dispatch disp-1' '$STUB_LOG' && grep -q 'needs-human' '$STUB_LOG' && jq -e '.stage==\"released\"' '$F' >/dev/null"

# 6. A failed read of the recorded dispatch is an unreadable chain: keeps the claim until the hard cap; dry writes nothing.
state dev "$OLD" "$OLD" "$OLD"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_RC=1 "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-probefail-dry" 2>&1
ok "failed read (dry): chain could not be read line, no counter written, not released" "grep -q 'ok ENG-1: stage dev idle [0-9]*m but the worker chain for disp-1 could not be read, not released' '$T/log/watchdog-probefail-dry' && ! grep -q 'WOULD release' '$T/log/watchdog-probefail-dry' && jq -e 'has(\"workerProbeFails\") | not' '$F' >/dev/null && '$C' active all | grep -qx ENG-1"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_RC=1 "$SFT/bin/watchdog.sh" > "$T/log/watchdog-probefail-1" 2>&1; rc=$?
ok "failed read (first sweep): exit 0, claim active, no counter written, one printed and logged line" "[ $rc = 0 ] && grep -q 'ok ENG-1: stage dev idle [0-9]*m but the worker chain for disp-1 could not be read, not released' '$T/log/watchdog-probefail-1' && [ \$(grep -c 'worker chain for disp-1 could not be read' '$SFT/logs/factory.jsonl') = 1 ] && jq -e '.stage==\"dev\" and (has(\"workerProbeFails\")|not)' '$F' >/dev/null && '$C' active all | grep -qx ENG-1 && ! grep -q 'needs-human' '$STUB_LOG'"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_RC=1 "$SFT/bin/watchdog.sh" > "$T/log/watchdog-probefail-2" 2>&1
ok "failed read (second sweep): still kept, not released before the hard cap" "grep -q 'ok ENG-1: stage dev idle [0-9]*m but the worker chain for disp-1 could not be read, not released' '$T/log/watchdog-probefail-2' && ! grep -q '^released ENG-1' '$T/log/watchdog-probefail-2' && ! grep -q 'needs-human' '$STUB_LOG' && jq -e '.stage==\"dev\"' '$F' >/dev/null"

# 6b. Ok true with liveness unknown and live with null lastObservedAt take the same first-try path.
state dev "$OLD" "$OLD" "$OLD"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json unknown unknown "$OBS2") "$SFT/bin/watchdog.sh" > "$T/log/watchdog-live-unknown" 2>&1
ok "unknown liveness verdict: first sweep keeps the claim and records one attempt" "grep -q 'skip ENG-1: .*status could not be read, not released' '$T/log/watchdog-live-unknown' && jq -e '.workerProbeFails==1 and .stage==\"dev\"' '$F' >/dev/null"
state dev "$OLD" "$OLD" "$OLD"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working null) "$SFT/bin/watchdog.sh" > "$T/log/watchdog-null-observed" 2>&1
ok "live with null lastObservedAt: first sweep keeps the claim and records one attempt" "grep -q 'skip ENG-1: .*status could not be read, not released' '$T/log/watchdog-null-observed' && jq -e '.workerProbeFails==1 and .stage==\"dev\"' '$F' >/dev/null"
state dev "$OLD" "$OLD" "$OLD"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working null dispatched) "$SFT/bin/watchdog.sh" > "$T/log/watchdog-null-observed-dispatched" 2>&1
ok "live with null lastObservedAt and a dispatch status: empty fields stay empty and the first sweep keeps the claim" "grep -q 'skip ENG-1: .*status could not be read, not released' '$T/log/watchdog-null-observed-dispatched' && ! grep -q 'silent\|^released' '$T/log/watchdog-null-observed-dispatched' && jq -e '.workerProbeFails==1 and .stage==\"dev\"' '$F' >/dev/null"

# 7. Probe failure past the hard cap: released on the first try, hard cap wins.
state dev "$OLD240" "$OLD240" "$OLD240"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_RC=1 "$SFT/bin/watchdog.sh" > "$T/log/watchdog-probefail-cap" 2>&1
ok "probe failure past hard cap: released first try, hard cap reason wins" "grep -q 'ran 24[0-9]m, past the 180m hard cap' '$T/log/watchdog-probefail-cap' && ! grep -q 'status could not be read' '$T/log/watchdog-probefail-cap' && grep -q 'needs-human' '$STUB_LOG' && grep -q 'orca orchestration worker-stop --dispatch disp-1' '$STUB_LOG' && jq -e '.stage==\"released\"' '$F' >/dev/null"

# 8. Exempt claims still never time out and are never probed.
for exempt in awaiting-approval owner overlap-pr overlap-issue blocker waiting-pr waiting-issue; do
  state review "$OLD" "$OLD" "$OLD"; set_dispatch disp-1
  case "$exempt" in
    awaiting-approval) jq '.stage="awaiting-approval"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F";;
    owner) "$C" set-field ENG-1 onHold true;;
    overlap-pr) "$C" set-field ENG-1 onHold true; "$C" set-field ENG-1 overlapPr 19;;
    overlap-issue) "$C" set-field ENG-1 onHold true; "$C" set-field ENG-1 overlapIssue DEV-9;;
    blocker) "$C" set-field ENG-1 onHold true; "$C" set-field ENG-1 blockerIssue DEV-9;;
    waiting-pr) "$C" set-field ENG-1 onHold true; "$C" set-field ENG-1 waitingForPr 144;;
    waiting-issue) "$C" set-field ENG-1 onHold true; "$C" set-field ENG-1 waitingForIssue DEV-9;;
  esac
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  STUB_WORKER_JSON=$(worker_json live working "$OBS2") "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-exempt-$exempt" 2>&1
  ok "exempt $exempt: no timeout, no release, no worker probe" "grep -q 'no timeout' '$T/log/watchdog-exempt-$exempt' && ! grep -q 'WOULD release' '$T/log/watchdog-exempt-$exempt' && ! grep -q 'worker-show' '$STUB_LOG'"
done
state ci-wait "$OLD" "$OLD" "$OLD"; set_dispatch disp-1; set_rw_claim "$RW_FUTURE"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working "$OBS2") "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-exempt-rw" 2>&1
ok "exempt reviewWaitUntil: not released and no worker probe" "grep -q 'WOULD rerun merge' '$T/log/watchdog-exempt-rw' && ! grep -q 'WOULD release' '$T/log/watchdog-exempt-rw' && ! grep -q 'worker-show' '$STUB_LOG'"

# 9. Policy keys: a 5 minute silence limit releases a worker silent for 10; missing keys fall back to 30 and 180.
jq '.limits.workerSilenceMinutes=5' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
state dev "$OLD" "$OLD" "$OLD"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working "$OBS10") "$SFT/bin/watchdog.sh" > "$T/log/watchdog-silence-5" 2>&1
ok "workerSilenceMinutes 5 releases a worker silent for 10m" "grep -q 'live but silent for 1[0-9]m (silence limit 5m)' '$T/log/watchdog-silence-5' && jq -e '.stage==\"released\"' '$F' >/dev/null"
set_default_limits
jq 'del(.limits.workerSilenceMinutes, .limits.workerHardCapMinutes)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
state dev "$OLD" "$OLD" "$OLD"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working "$OBS2") "$SFT/bin/watchdog.sh" > "$T/log/watchdog-defaults" 2>&1
ok "missing policy keys fall back to 30 and 180 and keep a live active claim" "grep -q 'worker disp-1 is live and active [0-9]*m ago, not released' '$T/log/watchdog-defaults' && '$C' active all | grep -qx ENG-1"
set_default_limits

# 10. Counter hygiene: a readable live probe clears workerProbeFails; set-stage drops it.
state dev "$OLD" "$OLD" "$OLD"; set_dispatch disp-1
jq '.workerProbeFails=1' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working "$OBS2") "$SFT/bin/watchdog.sh" > "$T/log/watchdog-counter-clear" 2>&1
ok "readable live probe clears workerProbeFails" "jq -e '(.workerProbeFails // 0) == 0 and .stage==\"dev\"' '$F' >/dev/null && '$C' active all | grep -qx ENG-1"
state dev "$OLD" "$OLD" "$OLD"; set_dispatch disp-1
jq '.workerProbeFails=1' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working "$OBS2") "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-counter-clear-dry" 2>&1
ok "dry healthy probe with a stale workerProbeFails prints WOULD clear and writes nothing" "grep -q 'WOULD clear stale worker probe failure for ENG-1: worker disp-1 is live and active [0-9]*m ago' '$T/log/watchdog-counter-clear-dry' && grep -q 'ok ENG-1: stage dev idle .*live and active [0-9]*m ago, not released' '$T/log/watchdog-counter-clear-dry' && jq -e '.workerProbeFails==1 and .stage==\"dev\"' '$F' >/dev/null && '$C' active all | grep -qx ENG-1"
jq '.workerProbeFails=1' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
"$C" set-stage ENG-1 dev
ok "set-stage drops workerProbeFails" "jq -e 'has(\"workerProbeFails\") | not' '$F' >/dev/null"

# 10b. A sweep that skips the worker probe clears a stale failure count, so a later unreadable probe is a first try.
state qa "$OLD" "$OLD" "$OLD"; set_pr 5; set_dispatch disp-1
jq '.workerProbeFails=1' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_PUSHED_AT="$PUSHED_RECENT" \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-probefail-skip-dry" 2>&1
ok "dry fresh-push sweep that skips the probe prints WOULD clear and writes nothing" "grep -q 'WOULD clear stale worker probe failure for ENG-1: worker probe skipped by this sweep' '$T/log/watchdog-probefail-skip-dry' && grep -q 'ok ENG-1: stage qa, PR 5 pushed [0-9]*m ago, not released' '$T/log/watchdog-probefail-skip-dry' && ! grep -q 'WOULD release' '$T/log/watchdog-probefail-skip-dry' && jq -e '.workerProbeFails==1 and .stage==\"qa\"' '$F' >/dev/null"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_PUSHED_AT="$PUSHED_RECENT" \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-probefail-skip" 2>&1
ok "fresh-push sweep that skips the probe clears stale workerProbeFails" "grep -q 'pushed [0-9]*m ago, not released' '$T/log/watchdog-probefail-skip' && jq -e '(.workerProbeFails // 0) == 0 and .stage==\"qa\"' '$F' >/dev/null"
STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_PUSHED_AT="$PUSHED_RECENT" \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-probefail-skip-cleared" 2>&1
ok "after the skipped probe clears the counter, a dry fresh-push sweep prints no WOULD clear" "grep -q 'ok ENG-1: stage qa, PR 5 pushed [0-9]*m ago, not released' '$T/log/watchdog-probefail-skip-cleared' && ! grep -q 'WOULD clear' '$T/log/watchdog-probefail-skip-cleared'"
state qa "$OLD" "$OLD" "$OLD"; set_pr 5; set_dispatch disp-1
jq '.workerProbeFails=1' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_MID" \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-probefail-pending-dry" 2>&1
ok "dry pending-CI sweep that skips the probe prints WOULD clear and writes nothing" "grep -q 'WOULD clear stale worker probe failure for ENG-1: worker probe skipped by this sweep' '$T/log/watchdog-probefail-pending-dry' && grep -q 'ok ENG-1: stage qa waiting on CI for PR 5 (1 checks running), not released' '$T/log/watchdog-probefail-pending-dry' && ! grep -q 'WOULD release' '$T/log/watchdog-probefail-pending-dry' && jq -e '.workerProbeFails==1 and .stage==\"qa\"' '$F' >/dev/null"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_MID" \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-probefail-pending" 2>&1
ok "pending-CI sweep that skips the probe clears stale workerProbeFails" "jq -e '(.workerProbeFails // 0) == 0 and .stage==\"qa\"' '$F' >/dev/null && '$C' active all | grep -qx ENG-1"
jq --arg o "$OLD" '.stage="dev" | .stageStartedAt=$o | .updatedAt=$o | .startedAt=$o | del(.heartbeatAt)' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_RC=1 STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-probefail-after-skip" 2>&1
ok "after a skipped probe, one unreadable chain keeps the claim instead of releasing" "grep -q 'ok ENG-1: stage dev idle [0-9]*m but the worker chain for disp-1 could not be read, not released' '$T/log/watchdog-probefail-after-skip' && ! grep -q '^released' '$T/log/watchdog-probefail-after-skip' && jq -e '(.workerProbeFails // 0)==0 and .stage==\"dev\"' '$F' >/dev/null && ! grep -q 'needs-human' '$STUB_LOG'"

# 11. CI paths ignore the live worker: pending past ciWaitMaxMinutes still releases, and permanent failure and fresh push are unchanged.
state qa "$OLD" "$OLD" "$OLD"; set_pr 5; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working "$OBS2") STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-live-ci-past" 2>&1
ok "pending CI past ciWaitMaxMinutes releases despite a live active worker" "grep -q '^released ENG-1: stage qa idle' '$T/log/watchdog-live-ci-past' && grep -q 'needs-human' '$STUB_LOG' && jq -e '.stage==\"released\"' '$F' >/dev/null && ! grep -q 'live and active' '$T/log/watchdog-live-ci-past'"
state qa "$OLD" "$OLD" "$OLD"; set_pr 5; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working "$OBS2") STUB_CHECKS_RC=3 STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-live-ci-permanent" 2>&1
ok "permanent CI failure releases despite a live active worker and dry reads the chain" "grep -q 'WOULD release ENG-1: stage qa idle' '$T/log/watchdog-live-ci-permanent' && grep -q 'orca orchestration worker-show --dispatch disp-1' '$STUB_LOG' && ! grep -q 'live and active' '$T/log/watchdog-live-ci-permanent'"
state qa "$OLD" "$OLD" "$OLD"; set_pr 5; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working "$OBS2") STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_PUSHED_AT="$PUSHED_RECENT" \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-live-fresh-push" 2>&1
ok "fresh push inside the window keeps the claim without probing the worker" "grep -q 'ok ENG-1: stage qa, PR 5 pushed [0-9]*m ago, not released' '$T/log/watchdog-live-fresh-push' && ! grep -q 'worker-show' '$STUB_LOG'"
state qa "$OLD240" "$OLD240" "$OLD240"; set_pr 5; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working "$OBS2") STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_PUSHED_AT="$PUSHED_RECENT" \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-fresh-push-hardcap" 2>&1
ok "fresh push past the hard cap is capped, not exempted" "grep -q 'WOULD release ENG-1: stage qa idle [0-9]*m (limit 45m; stage qa ran 24[0-9]m, past the 180m hard cap)' '$T/log/watchdog-fresh-push-hardcap' && ! grep -q 'pushed 5m ago' '$T/log/watchdog-fresh-push-hardcap'"
state qa "$OLD240" "$OLD240" "$OLD240"; set_pr 5; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working "$OBS1") STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_MID" \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-pending-ci-hardcap" 2>&1
ok "pending CI within ciWaitMaxMinutes past the hard cap is capped, not exempted" "grep -q 'WOULD release ENG-1: stage qa idle [0-9]*m (limit 45m; stage qa ran 24[0-9]m, past the 180m hard cap)' '$T/log/watchdog-pending-ci-hardcap' && ! grep -q 'waiting on CI' '$T/log/watchdog-pending-ci-hardcap'"
state qa "$OLD240" "$OLD240" "$OLD240"; set_pr 5; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working "$OBS1") STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_MID" \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-pending-ci-hardcap-real" 2>&1
ok "pending CI within ciWaitMaxMinutes past the hard cap is stopped and released without a heartbeat" "grep -q '^released ENG-1: stage qa idle [0-9]*m (stage qa ran 24[0-9]m, past the 180m hard cap)' '$T/log/watchdog-pending-ci-hardcap-real' && grep -q 'orca orchestration worker-stop --dispatch disp-1' '$STUB_LOG' && grep -q 'needs-human' '$STUB_LOG' && jq -e --arg h '$OLD240' '.stage==\"released\" and .heartbeatAt == \$h' '$F' >/dev/null"

# 4a. Old lastObservedAt plus a non-empty backgroundWait on a live working worker: kept, not stopped, reason logged.
BGW_NOW=$(date -u +%s)
BGW_OBS90=$(( (BGW_NOW - 5400) * 1000 ))
BG_WAIT="{\"since\":$BGW_OBS90,\"commands\":[\"bash tests/merge-suite.sh\"]}"
state dev "$OLD" "$OLD" "$OLD"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json_bg live working "$BGW_OBS90" "$BG_WAIT") "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-bgwait-dry" 2>&1
ok "backgroundWait (dry): old lastObservedAt on a live working worker is kept, not stopped, reason logged" "grep -q 'ok ENG-1: stage dev idle [0-9]*m but worker disp-1 is live and active on backgroundWait, not released' '$T/log/watchdog-bgwait-dry' && ! grep -q 'WOULD release' '$T/log/watchdog-bgwait-dry' && ! grep -q 'worker-stop' '$STUB_LOG' && ! grep -q 'needs-human' '$STUB_LOG' && grep -q 'live and active on backgroundWait' '$SFT/logs/factory.jsonl' && '$C' active all | grep -qx ENG-1"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json_bg live working "$BGW_OBS90" "$BG_WAIT") "$SFT/bin/watchdog.sh" > "$T/log/watchdog-bgwait-real" 2>&1
ok "backgroundWait (real): old lastObservedAt on a live working worker is kept, not stopped, reason logged" "grep -q 'ok ENG-1: stage dev idle [0-9]*m but worker disp-1 is live and active on backgroundWait, not released' '$T/log/watchdog-bgwait-real' && grep -q 'live and active on backgroundWait' '$SFT/logs/factory.jsonl' && ! grep -q 'worker-stop' '$STUB_LOG' && ! grep -q 'needs-human' '$STUB_LOG' && '$C' active all | grep -qx ENG-1 && jq -e '.stage==\"dev\"' '$F' >/dev/null"

# 4b. Same backgroundWait past the hard cap: released by the hard cap before any probe.
state dev "$OLD240" "$OLD240" "$OLD240"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json_bg live working "$BGW_OBS90" "$BG_WAIT") "$SFT/bin/watchdog.sh" > "$T/log/watchdog-bgwait-hardcap" 2>&1
ok "backgroundWait past the hard cap: released, log names the cap, backgroundWait not consulted" "grep -q 'ran 24[0-9]m, past the 180m hard cap' '$T/log/watchdog-bgwait-hardcap' && grep -q 'orca orchestration worker-stop --dispatch disp-1' '$STUB_LOG' && grep -q 'needs-human' '$STUB_LOG' && jq -e '.stage==\"released\"' '$F' >/dev/null && ! grep -q 'backgroundWait' '$T/log/watchdog-bgwait-hardcap'"

# 4c. Old lastObservedAt without backgroundWait: stopped and released as today.
state dev "$OLD" "$OLD" "$OLD"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working "$BGW_OBS90") "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-nobgwait-dry" 2>&1
ok "no backgroundWait (dry): old lastObservedAt is still stopped and released as today" "grep -q 'WOULD release ENG-1: stage dev idle [0-9]*m (limit 45m' '$T/log/watchdog-nobgwait-dry' && grep -q 'live but silent for [0-9]*m (silence limit 30m)' '$T/log/watchdog-nobgwait-dry' && ! grep -q 'backgroundWait' '$T/log/watchdog-nobgwait-dry'"
badi=0
for bad in 'null' '{}' '[]' '"busy"' '{"commands":[]}' '{"since":"soon"}' '{"commands":"not-an-array"}'; do
  badi=$((badi + 1))
  state dev "$OLD" "$OLD" "$OLD"; set_dispatch disp-1
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  STUB_WORKER_JSON=$(worker_json_bg live working "$BGW_OBS90" "$bad") "$SFT/bin/watchdog.sh" > "$T/log/watchdog-badbg-$badi" 2>&1
  ok "backgroundWait $bad: treated as absent, silent worker stopped and released" "grep -q 'live but silent for [0-9]*m (silence limit 30m)' '$T/log/watchdog-badbg-$badi' && ! grep -q 'backgroundWait' '$T/log/watchdog-badbg-$badi' && grep -q 'orca orchestration worker-stop --dispatch disp-1' '$STUB_LOG' && grep -q 'needs-human' '$STUB_LOG' && jq -e '.stage==\"released\"' '$F' >/dev/null"
done

# 4d. BackgroundWait on a worker that is not live: released as today.
state fix "$OLD" "$OLD" "$OLD"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json_bg exited working "$BGW_OBS90" "$BG_WAIT") "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-bgwait-exited-dry" 2>&1
ok "backgroundWait on an exited worker (dry): released with the old wording" "grep -q 'WOULD release ENG-1: stage fix idle [0-9]*m (limit 45m)' '$T/log/watchdog-bgwait-exited-dry' && ! grep -q 'backgroundWait\|live and active' '$T/log/watchdog-bgwait-exited-dry'"
state fix "$OLD" "$OLD" "$OLD"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json_bg exited working "$BGW_OBS90" "$BG_WAIT") "$SFT/bin/watchdog.sh" > "$T/log/watchdog-bgwait-exited-real" 2>&1
ok "backgroundWait on an exited worker (real): released with needs-human as today" "grep -q '^released ENG-1: stage fix idle [0-9]*m' '$T/log/watchdog-bgwait-exited-real' && grep -q 'needs-human' '$STUB_LOG' && jq -e '.stage==\"released\"' '$F' >/dev/null && ! grep -q 'backgroundWait\|live and active' '$SFT/logs/factory.jsonl'"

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
state qa "$OLD240" "$OLD240" "$OLD240"
jq '.dispatchId="disp-unreadable"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=none "$SFT/bin/watchdog.sh" > "$T/log/watchdog-worker-unreadable" 2>&1
ok "a stalled worker whose status is unreadable still gets worker-stop on watchdog release past the hard cap" "grep -q '^orca orchestration worker-stop --dispatch disp-unreadable ' '$STUB_LOG' && [ \"\$(grep -c '^orca orchestration worker-stop ' '$STUB_LOG')\" = 1 ] && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-unreadable\"' '$F' >/dev/null && grep -q 'stopped worker disp-unreadable (watchdog released the claim)' '$SFT/logs/factory.jsonl'"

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

echo "--- DEV-658: a stalled marked claim adopts a live worker before the stage timeout release"
WT="$HOME/orca/workspaces/test-app/eng-1-wt"
mark_claim() { # STAGE TIMESTAMP
  state "$1" "$2" "$2" "$2"
  "$C" set-json ENG-1 startInProgress "$(jq -nc --arg s "$1" --arg w "$WT" --arg at "2026-12-25T17:00:00Z" --arg by "run-ENG-1-1" '{stage:$s,worktree:$w,at:$at,by:$by}')"
  jq --arg t "$2" '.updatedAt=$t' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
}
mark_row() { # LIVENESS DISPATCH
  jq -nc --arg w "repo-id::$WT" --arg l "$1" --arg d "$2" '{workspace:$w,liveness:$l,dispatchId:$d,terminalState:"active"}'
}
mark_list() { # ROWS_JSON
  jq -nc --argjson rows "$1" '{ok:true,result:{workers:$rows,scope:{source:"all"},nextCursor:null}}'
}

mark_claim dev "$OLD"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(mark_list "[$(mark_row live disp-adopt-silent)]")" STUB_WORKER_JSON=$(worker_json live working "$BGW_OBS90") \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-mark-silent" 2>&1
ok "marked silent worker: dispatch adopted, stopped once and claim released" "grep -q '^orca orchestration worker-stop --dispatch disp-adopt-silent ' '$STUB_LOG' && [ \$(grep -c '^orca orchestration worker-stop ' '$STUB_LOG') = 1 ] && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-adopt-silent\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"
ok "marked silent worker: adoption is logged and the release names the silence limit" "grep -q 'adopted live dispatch disp-adopt-silent for stage dev start in progress' '$SFT/logs/factory.jsonl' && grep -q 'live but silent for [0-9]*m (silence limit 30m)' '$T/log/watchdog-mark-silent' && grep -q 'needs-human' '$STUB_LOG'"

mark_claim dev "$OLD"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(mark_list "[$(mark_row live disp-adopt-active)]")" STUB_WORKER_JSON=$(worker_json live working "$OBS2") \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-mark-active" 2>&1
ok "marked recently active worker: dispatch adopted and claim kept active" "jq -e '.stage==\"dev\" and .dispatchId==\"disp-adopt-active\" and (has(\"startInProgress\")|not)' '$F' >/dev/null && '$C' active all | grep -qx ENG-1"
ok "marked recently active worker: no stop, no needs-human, reason names the dispatch" "! grep -q 'worker-stop' '$STUB_LOG' && ! grep -q 'needs-human' '$STUB_LOG' && grep -q 'ok ENG-1: stage dev idle [0-9]*m but worker disp-adopt-active is live and active [0-9]*m ago, not released' '$T/log/watchdog-mark-active' && grep -q 'adopted live dispatch disp-adopt-active' '$SFT/logs/factory.jsonl'"

echo "--- DEV-818 F11: watchdog adopting a live root-cause start keeps factoryReleaseReason"
state fix "$OLD" "$OLD" "$OLD"
"$C" set-json ENG-1 startInProgress "$(jq -nc --arg w "$WT" --arg at "2026-12-25T17:00:00Z" '{stage:"root-cause",worktree:$w,at:$at,by:"run-ENG-1-1",pr:5,cause:"failed_check",head:"def456"}')"
"$C" set-field ENG-1 factoryReleaseReason "stage fix made no progress"
jq --arg t "$OLD" '.updatedAt=$t' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(mark_list "[$(mark_row live disp-rc-adopt-f11)]")" STUB_WORKER_JSON=$(worker_json live working "$OBS2") \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-rc-adopt-f11" 2>&1
ok "DEV-818 F11: a root-cause mark adopted by watchdog keeps factoryReleaseReason and records the root-cause try" "jq -e '.stage==\"fix\" and .dispatchStage==\"root-cause\" and .dispatchId==\"disp-rc-adopt-f11\" and .factoryReleaseReason==\"stage fix made no progress\" and .rootCause.dispatch==\"disp-rc-adopt-f11\" and (has(\"startInProgress\")|not)' '$F' >/dev/null && grep -q 'adopted live dispatch disp-rc-adopt-f11 for stage root-cause start in progress' '$SFT/logs/factory.jsonl'"

mark_claim_mismatch() { # CLAIM_STAGE MARK_STAGE TIMESTAMP
  state "$1" "$3" "$3" "$3"
  "$C" set-json ENG-1 startInProgress "$(jq -nc --arg s "$2" --arg w "$WT" --arg at "2026-12-25T17:00:00Z" --arg by "run-ENG-1-1" '{stage:$s,worktree:$w,at:$at,by:$by}')"
  jq --arg t "$3" '.updatedAt=$t' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
}
mark_claim_mismatch dev qa "$OLD"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(mark_list "[$(mark_row live disp-adopt-mismatch)]")" STUB_WORKER_JSON=$(worker_json live working "$OBS2") \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-mark-mismatch" 2>&1
ok "marked claim with a mismatched mark stage: adopts under the mark's stage qa, not the claim's own dev" "jq -e '.stage==\"qa\" and .dispatchId==\"disp-adopt-mismatch\" and (has(\"startInProgress\")|not)' '$F' >/dev/null && '$C' active all | grep -qx ENG-1"
ok "marked claim with a mismatched mark stage: no stop, no needs-human, reason names the dispatch and the mark's stage" "! grep -q 'worker-stop' '$STUB_LOG' && ! grep -q 'needs-human' '$STUB_LOG' && grep -q 'adopted live dispatch disp-adopt-mismatch for stage qa start in progress' '$SFT/logs/factory.jsonl'"

for variant in fail raw; do
  mark_claim dev "$OLD"
  cp "$F" "$T/watchdog-mark-unreadable-$variant.before"
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  if [ "$variant" = fail ]; then
    STUB_WORKER_LIST_FAIL=1 "$SFT/bin/watchdog.sh" > "$T/log/watchdog-mark-unreadable-$variant" 2>&1
  else
    STUB_WORKER_LIST_RAW='not json' "$SFT/bin/watchdog.sh" > "$T/log/watchdog-mark-unreadable-$variant" 2>&1
  fi
  ok "DEV-658 (F6): marked claim with unreadable list ($variant): kept, not released, claim byte-for-byte unchanged" "grep -qx 'ok ENG-1: stage dev idle [0-9]*m but a start is in progress and Orca could not be read, not released' '$T/log/watchdog-mark-unreadable-$variant' && ! grep -q '^released ENG-1' '$T/log/watchdog-mark-unreadable-$variant' && ! grep -q 'needs-human' '$STUB_LOG' && cmp -s '$F' '$T/watchdog-mark-unreadable-$variant.before'"
  ok "marked claim with unreadable list ($variant): no worker is adopted or stopped" "! grep -q 'worker-stop' '$STUB_LOG' && ! grep -q 'adopted live dispatch' '$SFT/logs/factory.jsonl'"
done

echo "--- DEV-658: an unreadable mark stays the way out only up to the hard cap"
CAP=$(jq -r '.limits.workerHardCapMinutes // 180' "$SFT/intake-policy.json")
PASTCAP=$(utc_ago $((CAP + 20)) M)
for variant in fail raw; do
  mark_claim dev "$PASTCAP"
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  if [ "$variant" = fail ]; then
    STUB_WORKER_LIST_FAIL=1 "$SFT/bin/watchdog.sh" > "$T/log/watchdog-mark-cap-$variant" 2>&1
  else
    STUB_WORKER_LIST_RAW='not json' "$SFT/bin/watchdog.sh" > "$T/log/watchdog-mark-cap-$variant" 2>&1
  fi
  ok "DEV-658: past the hard cap ($variant) releases with needs-human, naming the unreadable start" "grep -qE \"^released ENG-1: stage dev idle [0-9]+m \\(stage dev start in progress and Orca could not be read, ran [0-9]+m past the ${CAP}m hard cap; check for a running worker\\)\\$\" '$T/log/watchdog-mark-cap-$variant' && grep -q 'needs-human' '$STUB_LOG' && jq -e '.stage==\"released\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"
  ok "past the hard cap ($variant): no worker is adopted or stopped (the mark names no dispatch to stop)" "! grep -q 'worker-stop' '$STUB_LOG' && ! grep -q 'adopted live dispatch' '$SFT/logs/factory.jsonl'"
done

echo "--- DEV-658: a mark with no usable stage is unreadable too, kept under the cap and released past it, with no Orca call"
mark_claim_no_stage() { # TIMESTAMP
  state dev "$1" "$1" "$1"
  "$C" set-json ENG-1 startInProgress "$(jq -nc --arg w "$WT" --arg at "2026-12-25T17:00:00Z" --arg by "run-ENG-1-1" '{worktree:$w,at:$at,by:$by}')"
  jq --arg t "$1" '.updatedAt=$t' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
}
mark_claim_no_stage "$OLD"
cp "$F" "$T/watchdog-mark-no-stage.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/watchdog.sh" > "$T/log/watchdog-mark-no-stage" 2>&1
ok "a mark with no stage under the cap: kept, not released, no Orca worker-list call" "grep -qx 'ok ENG-1: stage dev idle [0-9]*m but a start is in progress and Orca could not be read, not released' '$T/log/watchdog-mark-no-stage' && ! grep -q 'orca orchestration worker-list' '$STUB_LOG' && cmp -s '$F' '$T/watchdog-mark-no-stage.before'"
mark_claim_no_stage "$PASTCAP"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/watchdog.sh" > "$T/log/watchdog-mark-no-stage-cap" 2>&1
ok "a mark with no stage past the cap: released with needs-human, no Orca worker-list call" "grep -qE \"^released ENG-1: stage dev idle [0-9]+m \\(stage dev start in progress and Orca could not be read, ran [0-9]+m past the ${CAP}m hard cap; check for a running worker\\)\\$\" '$T/log/watchdog-mark-no-stage-cap' && ! grep -q 'orca orchestration worker-list' '$STUB_LOG' && grep -q 'needs-human' '$STUB_LOG' && jq -e '.stage==\"released\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"

echo "--- DEV-658 (F11): the CI release path probes the mark too, the one place every release in this file goes through"
mark_claim qa "$OLD"; set_pr 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(mark_list "[$(mark_row live disp-ci-wait-live)]")" STUB_WORKER_JSON=$(worker_json live working "$OBS2") \
  STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-ci-wait-mark-live" 2>&1
ok "CI wait limit with a live mark: adopts the dispatch, stops it and releases" "grep -q 'adopted live dispatch disp-ci-wait-live for stage qa start in progress' '$SFT/logs/factory.jsonl' && grep -q '^orca orchestration worker-stop --dispatch disp-ci-wait-live ' '$STUB_LOG' && grep -q '^released ENG-1: stage qa idle' '$T/log/watchdog-ci-wait-mark-live' && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-ci-wait-live\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"

mark_claim qa "$OLD"; set_pr 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST_FAIL=1 STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-ci-wait-mark-unreadable" 2>&1
ok "CI wait limit with an unreadable mark: kept, not released, the mark is still there" "grep -qx 'ok ENG-1: stage qa idle [0-9]*m but a start is in progress and Orca could not be read, not released' '$T/log/watchdog-ci-wait-mark-unreadable' && ! grep -q '^released ENG-1' '$T/log/watchdog-ci-wait-mark-unreadable' && ! grep -q 'needs-human' '$STUB_LOG' && jq -e '.stage==\"qa\" and (has(\"dispatchId\")|not) and (has(\"stoppedDispatchId\")|not) and .startInProgress.stage==\"qa\"' '$F' >/dev/null"

mark_claim qa "$OLD"; set_pr 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(mark_list "[$(mark_row live disp-ci-permanent-live)]")" STUB_WORKER_JSON=$(worker_json live working "$OBS2") \
  STUB_CHECKS_RC=3 STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-ci-permanent-mark-live" 2>&1
ok "permanent check failure with a live mark: adopts the dispatch, stops it and releases" "grep -q 'adopted live dispatch disp-ci-permanent-live for stage qa start in progress' '$SFT/logs/factory.jsonl' && grep -q '^orca orchestration worker-stop --dispatch disp-ci-permanent-live ' '$STUB_LOG' && grep -q '^released ENG-1: stage qa idle' '$T/log/watchdog-ci-permanent-mark-live' && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-ci-permanent-live\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"

mark_claim qa "$OLD"; set_pr 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST_RAW='not json' STUB_CHECKS_RC=3 STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-ci-permanent-mark-unreadable" 2>&1
ok "permanent check failure with an unreadable mark: kept, not released, the mark is still there" "grep -qx 'ok ENG-1: stage qa idle [0-9]*m but a start is in progress and Orca could not be read, not released' '$T/log/watchdog-ci-permanent-mark-unreadable' && ! grep -q '^released ENG-1' '$T/log/watchdog-ci-permanent-mark-unreadable' && ! grep -q 'needs-human' '$STUB_LOG' && jq -e '.stage==\"qa\" and (has(\"dispatchId\")|not) and (has(\"stoppedDispatchId\")|not) and .startInProgress.stage==\"qa\"' '$F' >/dev/null"

echo "--- DEV-658 (F11): a settled dispatchId claimctl.sh set-stage left behind does not rule out a mark; probe it the same as an empty one, on every release path"
mark_claim_with_dispatch() { # STAGE TIMESTAMP DISPATCH
  mark_claim "$1" "$2"
  set_dispatch "$3"
}

mark_claim_with_dispatch dev "$OLD" disp-old-settled
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(mark_list "[$(mark_row live disp-stale-timeout-live)]")" STUB_WORKER_JSON=$(worker_json live working "$BGW_OBS90") \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-stale-timeout-live" 2>&1
ok "settled dispatchId, stage timeout, live mark: adopts, stops it and releases" "grep -q 'adopted live dispatch disp-stale-timeout-live for stage dev start in progress' '$SFT/logs/factory.jsonl' && grep -q '^orca orchestration worker-stop --dispatch disp-stale-timeout-live ' '$STUB_LOG' && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-stale-timeout-live\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"

mark_claim_with_dispatch dev "$OLD" disp-old-settled
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST_FAIL=1 "$SFT/bin/watchdog.sh" > "$T/log/watchdog-stale-timeout-unreadable" 2>&1
ok "settled dispatchId, stage timeout, unreadable mark: kept, not released, the mark is still there" "grep -qx 'ok ENG-1: stage dev idle [0-9]*m but a start is in progress and Orca could not be read, not released' '$T/log/watchdog-stale-timeout-unreadable' && ! grep -q '^released ENG-1' '$T/log/watchdog-stale-timeout-unreadable' && ! grep -q 'needs-human' '$STUB_LOG' && jq -e '.dispatchId==\"disp-old-settled\" and .startInProgress.stage==\"dev\"' '$F' >/dev/null"

mark_claim_with_dispatch dev "$OLD" disp-old-settled
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(mark_list '[]')" "$SFT/bin/watchdog.sh" > "$T/log/watchdog-stale-timeout-none" 2>&1
ok "settled dispatchId, stage timeout, no worker found for the mark: still releases (the reported bug)" "grep -q '^released ENG-1: stage dev idle [0-9]*m' '$T/log/watchdog-stale-timeout-none' && grep -q 'needs-human' '$STUB_LOG' && jq -e '.stage==\"released\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"

mark_claim_with_dispatch qa "$OLD" disp-old-settled; set_pr 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(mark_list "[$(mark_row live disp-stale-ciwait-live)]")" STUB_WORKER_JSON=$(worker_json live working "$OBS2") \
  STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-stale-ciwait-live" 2>&1
ok "settled dispatchId, CI wait limit, live mark: adopts, stops it and releases" "grep -q 'adopted live dispatch disp-stale-ciwait-live for stage qa start in progress' '$SFT/logs/factory.jsonl' && grep -q '^orca orchestration worker-stop --dispatch disp-stale-ciwait-live ' '$STUB_LOG' && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-stale-ciwait-live\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"

mark_claim_with_dispatch qa "$OLD" disp-old-settled; set_pr 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST_FAIL=1 STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-stale-ciwait-unreadable" 2>&1
ok "settled dispatchId, CI wait limit, unreadable mark: kept, not released, the mark is still there" "grep -qx 'ok ENG-1: stage qa idle [0-9]*m but a start is in progress and Orca could not be read, not released' '$T/log/watchdog-stale-ciwait-unreadable' && ! grep -q '^released ENG-1' '$T/log/watchdog-stale-ciwait-unreadable' && ! grep -q 'needs-human' '$STUB_LOG' && jq -e '.dispatchId==\"disp-old-settled\" and .startInProgress.stage==\"qa\"' '$F' >/dev/null"

mark_claim_with_dispatch qa "$OLD" disp-old-settled; set_pr 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(mark_list '[]')" STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-stale-ciwait-none" 2>&1
ok "settled dispatchId, CI wait limit, no worker found for the mark: still releases" "grep -q '^released ENG-1: stage qa idle' '$T/log/watchdog-stale-ciwait-none' && grep -q 'needs-human' '$STUB_LOG' && jq -e '.stage==\"released\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"

mark_claim_with_dispatch qa "$OLD" disp-old-settled; set_pr 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(mark_list "[$(mark_row live disp-stale-permanent-live)]")" STUB_WORKER_JSON=$(worker_json live working "$OBS2") \
  STUB_CHECKS_RC=3 STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-stale-permanent-live" 2>&1
ok "settled dispatchId, permanent check failure, live mark: adopts, stops it and releases" "grep -q 'adopted live dispatch disp-stale-permanent-live for stage qa start in progress' '$SFT/logs/factory.jsonl' && grep -q '^orca orchestration worker-stop --dispatch disp-stale-permanent-live ' '$STUB_LOG' && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-stale-permanent-live\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"

mark_claim_with_dispatch qa "$OLD" disp-old-settled; set_pr 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST_RAW='not json' STUB_CHECKS_RC=3 STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-stale-permanent-unreadable" 2>&1
ok "settled dispatchId, permanent check failure, unreadable mark: kept, not released, the mark is still there" "grep -qx 'ok ENG-1: stage qa idle [0-9]*m but a start is in progress and Orca could not be read, not released' '$T/log/watchdog-stale-permanent-unreadable' && ! grep -q '^released ENG-1' '$T/log/watchdog-stale-permanent-unreadable' && ! grep -q 'needs-human' '$STUB_LOG' && jq -e '.dispatchId==\"disp-old-settled\" and .startInProgress.stage==\"qa\"' '$F' >/dev/null"

mark_claim_with_dispatch qa "$OLD" disp-old-settled; set_pr 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(mark_list '[]')" STUB_CHECKS_RC=3 STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-stale-permanent-none" 2>&1
ok "settled dispatchId, permanent check failure, no worker found for the mark: still releases" "grep -q '^released ENG-1: stage qa idle' '$T/log/watchdog-stale-permanent-none' && grep -q 'needs-human' '$STUB_LOG' && jq -e '.stage==\"released\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"

echo "--- DEV-658 (F11): a confirmed-live recorded dispatch is left alone when the mark finds no other worker"
mark_claim_with_dispatch dev "$OLD" disp-live-recorded
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(mark_list '[]')" STUB_WORKER_JSON=$(worker_json live working "$BGW_OBS90") "$SFT/bin/watchdog.sh" > "$T/log/watchdog-live-recorded-with-mark" 2>&1
ok "a live recorded dispatch with a mark present but no other worker: the mark is probed, finds nothing new, and the recorded worker decides" "grep -q 'orca orchestration worker-list' '$STUB_LOG' && ! grep -q 'adopted live dispatch' '$SFT/logs/factory.jsonl' && grep -q '^orca orchestration worker-stop --dispatch disp-live-recorded ' '$STUB_LOG' && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-live-recorded\"' '$F' >/dev/null"

echo "--- DEV-658 PR 153: a live recorded dispatch is excluded from the mark's own search, so it is not mistaken for the mark's worker"
mark_claim_with_dispatch dev "$OLD" disp-live-recorded
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(mark_list "[$(mark_row live disp-live-recorded)]")" STUB_WORKER_JSON=$(worker_json live working "$BGW_OBS90") \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-live-recorded-is-only-row" 2>&1
ok "a live recorded dispatch as the only worker-list row: excluded from the mark's search, result none, the recorded worker still decides" "grep -q 'orca orchestration worker-list' '$STUB_LOG' && ! grep -q 'adopted live dispatch' '$SFT/logs/factory.jsonl' && grep -q '^orca orchestration worker-stop --dispatch disp-live-recorded ' '$STUB_LOG' && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-live-recorded\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"

echo "--- DEV-658 (F11): an unreadable recorded dispatch, with a mark present, is probed the same as a settled one"
mark_claim_with_dispatch dev "$OLD" disp-old-unreadable
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(mark_list "[$(mark_row live disp-stale-unreadable-recorded-live)]")" STUB_WORKER_JSON=$(worker_json live working "$BGW_OBS90") \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-unreadable-recorded-live-mark" 2>&1
ok "an unreadable recorded dispatch with a live mark: adopts the mark's dispatch, stops it and releases" "grep -q 'adopted live dispatch disp-stale-unreadable-recorded-live for stage dev start in progress' '$SFT/logs/factory.jsonl' && grep -q '^orca orchestration worker-stop --dispatch disp-stale-unreadable-recorded-live ' '$STUB_LOG' && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-stale-unreadable-recorded-live\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"

echo "--- DEV-658 PR 153: the mark's own search excludes the recorded dispatch even when it also reads live (terminal open, task done), so a second, genuinely new worker beside it is still found and adopted, and the old one is not lost"
mark_claim_with_dispatch dev "$OLD" disp-old-settled
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(mark_list "[$(mark_row live disp-old-settled), $(mark_row live disp-two-row-timeout-new)]")" STUB_WORKER_JSON=$(worker_json live working "$BGW_OBS90") \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-two-row-timeout" 2>&1
ok "stage timeout, two rows (recorded then new): the recorded dispatch is excluded, the new one is adopted, stopped and released, the old one released too" "grep -q 'adopted live dispatch disp-two-row-timeout-new for stage dev start in progress' '$SFT/logs/factory.jsonl' && grep -q '^orca orchestration worker-stop --dispatch disp-two-row-timeout-new ' '$STUB_LOG' && grep -q '^orca orchestration worker-release --dispatch disp-old-settled ' '$STUB_LOG' && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-two-row-timeout-new\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"

mark_claim_with_dispatch dev "$OLD" disp-old-settled
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(mark_list "[$(mark_row live disp-two-row-timeout-new2), $(mark_row live disp-old-settled)]")" STUB_WORKER_JSON=$(worker_json live working "$BGW_OBS90") \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-two-row-timeout-reversed" 2>&1
ok "stage timeout, the same two rows in the opposite order: the recorded dispatch is excluded by identity, not position, the new one is adopted" "grep -q 'adopted live dispatch disp-two-row-timeout-new2 for stage dev start in progress' '$SFT/logs/factory.jsonl' && grep -q '^orca orchestration worker-stop --dispatch disp-two-row-timeout-new2 ' '$STUB_LOG' && grep -q '^orca orchestration worker-release --dispatch disp-old-settled ' '$STUB_LOG' && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-two-row-timeout-new2\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"

mark_claim_with_dispatch qa "$OLD" disp-old-settled; set_pr 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(mark_list "[$(mark_row live disp-old-settled), $(mark_row live disp-two-row-ciwait-new)]")" STUB_WORKER_JSON=$(worker_json live working "$OBS2") \
  STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-two-row-ciwait" 2>&1
ok "CI wait limit, two rows: the recorded dispatch is excluded, the new one is adopted, stopped and released, the old one released too" "grep -q 'adopted live dispatch disp-two-row-ciwait-new for stage qa start in progress' '$SFT/logs/factory.jsonl' && grep -q '^orca orchestration worker-stop --dispatch disp-two-row-ciwait-new ' '$STUB_LOG' && grep -q '^orca orchestration worker-release --dispatch disp-old-settled ' '$STUB_LOG' && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-two-row-ciwait-new\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"

mark_claim_with_dispatch qa "$OLD" disp-old-settled; set_pr 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(mark_list "[$(mark_row live disp-old-settled), $(mark_row live disp-two-row-permanent-new)]")" STUB_WORKER_JSON=$(worker_json live working "$OBS2") \
  STUB_CHECKS_RC=3 STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-two-row-permanent" 2>&1
ok "permanent check failure, two rows: the recorded dispatch is excluded, the new one is adopted, stopped and released, the old one released too" "grep -q 'adopted live dispatch disp-two-row-permanent-new for stage qa start in progress' '$SFT/logs/factory.jsonl' && grep -q '^orca orchestration worker-stop --dispatch disp-two-row-permanent-new ' '$STUB_LOG' && grep -q '^orca orchestration worker-release --dispatch disp-old-settled ' '$STUB_LOG' && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-two-row-permanent-new\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"

mark_claim_with_dispatch dev "$PASTCAP" disp-old-settled
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(mark_list "[$(mark_row live disp-old-settled), $(mark_row live disp-two-row-hardcap-new)]")" STUB_WORKER_JSON=$(worker_json live working "$BGW_OBS90") \
  "$SFT/bin/watchdog.sh" > "$T/log/watchdog-two-row-hardcap" 2>&1
ok "past the hard cap, two rows: the new worker is still adopted first, then force-released by the cap, not left under the excluded recorded dispatch" "grep -q 'adopted live dispatch disp-two-row-hardcap-new for stage dev start in progress' '$SFT/logs/factory.jsonl' && grep -q \"ran [0-9]*m, past the ${CAP}m hard cap\" '$T/log/watchdog-two-row-hardcap' && grep -q '^orca orchestration worker-stop --dispatch disp-two-row-hardcap-new ' '$STUB_LOG' && grep -q '^orca orchestration worker-release --dispatch disp-old-settled ' '$STUB_LOG' && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-two-row-hardcap-new\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"

echo "--- DEV-659: the watchdog leaves a finished ticket alone"
state dev "$OLD" "$OLD" "$OLD"
cp "$F" "$T/wd-before.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_LINEAR_STATE=Done "$SFT/bin/watchdog.sh" > "$T/log/wd-finished-done" 2>&1; rc=$?
ok "Done ticket: skip line, exit 0, claim unchanged, no label/comment/status/stop, one log line" "[ $rc = 0 ] && grep -q '^skip ENG-1: ticket is Done, leaving the claim for cleanup/finish$' '$T/log/wd-finished-done' && cmp -s '$F' '$T/wd-before.json' && ! grep -qE '^(orca linear (label|comment|status set)|orca orchestration worker-stop)' '$STUB_LOG' && [ \$(grep -c 'skip: ticket is Done, leaving the claim for cleanup/finish' '$SFT/logs/factory.jsonl') = 1 ]"
ok "Done ticket: no worker probe, heartbeat or claim release call" "! grep -qE 'orca orchestration worker-show|orca orchestration worker-stop|orca linear heartbeat' '$STUB_LOG' && jq -e '.stage==\"dev\"' '$F' >/dev/null"

state dev "$OLD" "$OLD" "$OLD"
jq '.workerProbeFails=1' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
cp "$F" "$T/wd-before.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_LINEAR_STATE=Done "$SFT/bin/watchdog.sh" > "$T/log/wd-finished-probefails" 2>&1; rc=$?
ok "Done ticket with a stale workerProbeFails leaves the counter unchanged and prints no clear line" "[ $rc = 0 ] && grep -q '^skip ENG-1: ticket is Done, leaving the claim for cleanup/finish$' '$T/log/wd-finished-probefails' && cmp -s '$F' '$T/wd-before.json' && ! grep -q 'WOULD clear' '$T/log/wd-finished-probefails'"

state dev "$OLD" "$OLD" "$OLD"
jq '.workerProbeFails=1' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
cp "$F" "$T/wd-before.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_LINEAR_STATE=Done "$SFT/bin/watchdog.sh" --dry > "$T/log/wd-finished-probefails-dry" 2>&1; rc=$?
ok "dry Done ticket with a stale workerProbeFails leaves the claim unchanged and prints no WOULD clear" "[ $rc = 0 ] && grep -q '^skip ENG-1: ticket is Done, leaving the claim for cleanup/finish$' '$T/log/wd-finished-probefails-dry' && ! grep -q 'WOULD clear' '$T/log/wd-finished-probefails-dry' && cmp -s '$F' '$T/wd-before.json'"

state dev "$OLD" "$OLD" "$OLD"
jq '.workerProbeFails=1' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
cp "$F" "$T/wd-before.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_LINEAR_STATE_MISSING=1 "$SFT/bin/watchdog.sh" > "$T/log/wd-unreadable-probefails" 2>&1; rc=$?
ok "unreadable state with a stale workerProbeFails leaves the counter unchanged" "[ $rc = 0 ] && grep -q '^skip ENG-1: cannot read Linear issue ENG-1' '$T/log/wd-unreadable-probefails' && cmp -s '$F' '$T/wd-before.json'"

state dev "$OLD" "$OLD" "$OLD"
jq '.workerProbeFails=1' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
cp "$F" "$T/wd-before.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_LINEAR_STATE_MISSING=1 "$SFT/bin/watchdog.sh" --dry > "$T/log/wd-unreadable-probefails-dry" 2>&1; rc=$?
ok "dry unreadable state with a stale workerProbeFails prints no WOULD clear and changes nothing" "[ $rc = 0 ] && grep -q '^skip ENG-1: cannot read Linear issue ENG-1' '$T/log/wd-unreadable-probefails-dry' && ! grep -q 'WOULD clear' '$T/log/wd-unreadable-probefails-dry' && cmp -s '$F' '$T/wd-before.json'"

state dev "$OLD" "$OLD" "$OLD"
cp "$F" "$T/wd-before.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_LINEAR_STATE=Canceled "$SFT/bin/watchdog.sh" > "$T/log/wd-finished-canceled" 2>&1; rc=$?
ok "Canceled ticket: skip line, exit 0, claim unchanged, no label/comment/status/stop, one log line" "[ $rc = 0 ] && grep -q '^skip ENG-1: ticket is Canceled, leaving the claim for cleanup/finish$' '$T/log/wd-finished-canceled' && cmp -s '$F' '$T/wd-before.json' && ! grep -qE '^(orca linear (label|comment|status set)|orca orchestration worker-stop)' '$STUB_LOG' && [ \$(grep -c 'skip: ticket is Canceled, leaving the claim for cleanup/finish' '$SFT/logs/factory.jsonl') = 1 ]"

for shape in null missing fail; do
  state dev "$OLD" "$OLD" "$OLD"
  cp "$F" "$T/wd-before.json"
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  case "$shape" in
    null) STUB_LINEAR_STATE_MISSING=1 "$SFT/bin/watchdog.sh" > "$T/log/wd-unreadable-$shape" 2>&1; rc=$?;;
    missing) STUB_LINEAR_STATE_MISSING=missing "$SFT/bin/watchdog.sh" > "$T/log/wd-unreadable-$shape" 2>&1; rc=$?;;
    fail) STUB_LINEAR_FAIL=1 "$SFT/bin/watchdog.sh" > "$T/log/wd-unreadable-$shape" 2>&1; rc=$?;;
  esac
  ok "unreadable state ($shape): skipped, exit 0, claim unchanged, no writes, one log line" "[ $rc = 0 ] && grep -q '^skip ENG-1: cannot read Linear issue ENG-1' '$T/log/wd-unreadable-$shape' && cmp -s '$F' '$T/wd-before.json' && ! grep -qE '^(orca linear (label|comment|status set)|orca orchestration worker-stop)' '$STUB_LOG' && [ \$(grep -c 'skip: cannot read Linear issue ENG-1' '$SFT/logs/factory.jsonl') = 1 ]"
  if [ "$shape" = fail ]; then
    ok "failed read shows the stub error text" "grep -q 'simulated linear read failure' '$T/log/wd-unreadable-$shape'"
  fi
done

for shape in Done Canceled null; do
  state dev "$OLD" "$OLD" "$OLD"
  cp "$F" "$T/wd-before.json"
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  case "$shape" in
    null) STUB_LINEAR_STATE_MISSING=1 "$SFT/bin/watchdog.sh" --dry > "$T/log/wd-dry-$shape" 2>&1; rc=$?;;
    *) STUB_LINEAR_STATE=$shape "$SFT/bin/watchdog.sh" --dry > "$T/log/wd-dry-$shape" 2>&1; rc=$?;;
  esac
  if [ "$shape" = null ]; then
    DRY_PAT='skip ENG-1: cannot read Linear issue ENG-1'
  else
    DRY_PAT="skip ENG-1: ticket is $shape, leaving the claim for cleanup/finish"
  fi
  ok "dry $shape: same skip line, no WOULD release, claim unchanged, no log line" "[ $rc = 0 ] && grep -q '$DRY_PAT' '$T/log/wd-dry-$shape' && ! grep -q 'WOULD release' '$T/log/wd-dry-$shape' && cmp -s '$F' '$T/wd-before.json' && [ ! -s '$SFT/logs/factory.jsonl' ]"
done

state dev "$OLD" "$OLD" "$OLD"; set_dispatch disp-1
cp "$F" "$T/wd-before.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_LINEAR_STATE=Done WATCHDOG_WORKER_MODE=working "$SFT/bin/watchdog.sh" > "$T/log/wd-finished-live" 2>&1; rc=$?
ok "live worker on a Done ticket is left alone: no probe or stop, claim unchanged" "[ $rc = 0 ] && grep -q '^skip ENG-1: ticket is Done, leaving the claim for cleanup/finish$' '$T/log/wd-finished-live' && ! grep -q 'orca orchestration worker-show --dispatch disp-1' '$STUB_LOG' && ! grep -q 'orca orchestration worker-stop --dispatch disp-1' '$STUB_LOG' && cmp -s '$F' '$T/wd-before.json'"

state ci-wait "$OLD" "$OLD" "$OLD"; set_rw_claim "$RW_FUTURE"
cp "$F" "$T/wd-before.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"; rm -f "$SFT/logs/merge-ENG-1.log"
STUB_LINEAR_STATE=Done "$SFT/bin/watchdog.sh" > "$T/log/wd-finished-rw" 2>&1; rc=$?
ok "finished ticket with reviewWaitUntil skips before the merge rerun" "[ $rc = 0 ] && grep -q '^skip ENG-1: ticket is Done, leaving the claim for cleanup/finish$' '$T/log/wd-finished-rw' && ! grep -q 'rerun merge for ENG-1' '$T/log/wd-finished-rw' && [ ! -e '$SFT/logs/merge-ENG-1.log' ] && cmp -s '$F' '$T/wd-before.json'"

state dev "$NOW" "" "$NOW"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/watchdog.sh" --dry > "$T/log/wd-healthy" 2>&1; rc=$?
ok "healthy claim inside the stage limit makes no Linear read" "[ $rc = 0 ] && grep -q '^ok ENG-1: stage dev, [0-9]*m of 45m$' '$T/log/wd-healthy' && ! grep -q 'orca linear issue ENG-1' '$STUB_LOG'"

state dev "$NOW" "" "$NOW"; set_rw_claim "$RW_FUTURE"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_LINEAR_STATE=Done "$SFT/bin/watchdog.sh" --dry > "$T/log/wd-review-wait-fresh" 2>&1; rc=$?
ok "claim with reviewWaitUntil is read inside the stage limit and a Done ticket is skipped before the rerun" "[ $rc = 0 ] && grep -q '^skip ENG-1: ticket is Done, leaving the claim for cleanup/finish$' '$T/log/wd-review-wait-fresh' && grep -q '^orca linear issue ENG-1 --json$' '$STUB_LOG' && ! grep -q 'rerun merge for ENG-1' '$T/log/wd-review-wait-fresh'"

state dev "$OLD" "$OLD" "$OLD"
cp "$F" "$T/wd-before.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_LINEAR_STATE=Done "$SFT/bin/watchdog.sh" --dry > "$T/log/wd-merged-done-skip" 2>&1
ok "merged-done path: the watchdog skips the Done claim and leaves it at dev" "grep -q '^skip ENG-1: ticket is Done, leaving the claim for cleanup/finish$' '$T/log/wd-merged-done-skip' && cmp -s '$F' '$T/wd-before.json' && jq -e '.stage==\"dev\"' '$F' >/dev/null"
STUB_LINEAR_STATE=Done "$SFT/bin/finish.sh" ENG-1 7 > "$T/log/wd-finish" 2>&1 || true
ok "merged-done path: the stage-done claim here comes from calling finish.sh by hand, not from a sweep" "jq -e '.stage==\"done\"' '$F' >/dev/null"
: > "$STUB_LOG"
STUB_LINEAR_STATE=Done "$SFT/bin/watchdog.sh" --dry > "$T/log/wd-after-finish" 2>&1; rc=$?
ok "merged-done path: a stage-done claim gets no watchdog line (cleanup owns other finished stages; see cleanup-suite)" "[ $rc = 0 ] && ! grep -q 'ENG-1' '$T/log/wd-after-finish'"

state dev "$OLD" "$OLD" "$OLD"
jq '.kind="idea"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
cp "$F" "$T/wd-before.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_LINEAR_STATE=Done "$SFT/bin/watchdog.sh" > "$T/log/wd-finished-idea" 2>&1; rc=$?
ok "idea claim with a Done ticket gets the same skip and no status change" "[ $rc = 0 ] && grep -q '^skip ENG-1: ticket is Done, leaving the claim for cleanup/finish$' '$T/log/wd-finished-idea' && ! grep -q 'orca linear status set' '$STUB_LOG' && cmp -s '$F' '$T/wd-before.json'"

echo "--- DEV-658/DEV-659 PR 154: a startInProgress mark on a claim whose ticket is finished is left untouched; the ticket-state gate runs first and never reaches the mark probe"
mark_claim_with_dispatch dev "$OLD" disp-old-settled
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_LINEAR_STATE=Done STUB_WORKER_LIST="$(mark_list "[$(mark_row live disp-mark-on-done-ticket)]")" "$SFT/bin/watchdog.sh" > "$T/log/watchdog-mark-on-done-ticket" 2>&1; rc=$?
ok "a marked claim whose ticket is Done: skip line, exit 0, the mark and claim are left exactly as they were, no worker-list or worker-show call" "[ $rc = 0 ] && grep -q '^skip ENG-1: ticket is Done, leaving the claim for cleanup/finish$' '$T/log/watchdog-mark-on-done-ticket' && ! grep -q 'orca orchestration worker-list' '$STUB_LOG' && ! grep -q 'orca orchestration worker-show' '$STUB_LOG' && ! grep -q 'adopted live dispatch' '$SFT/logs/factory.jsonl' && jq -e '.stage==\"dev\" and .dispatchId==\"disp-old-settled\" and .startInProgress.stage==\"dev\"' '$F' >/dev/null"


echo "--- DEV-756: follow handedOnTo before the watchdog release decision"
set_default_limits
HO_OLD=$(utc_ago 120 M)
HO_CAP=$(jq -r '.limits.workerHardCapMinutes // 180' "$SFT/intake-policy.json")
HO_PAST=$(utc_ago $((HO_CAP + 20)) M)
ho_wd_claim() { # DISPATCH
  state dev "$HO_OLD" "$HO_OLD" "$HO_OLD"
  set_dispatch "$1"
}

ho_wd_claim disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_LIVE="disp-2" "$SFT/bin/watchdog.sh" > "$T/log/wd-ho-live" 2>&1; rc=$?
ok "watchdog live handover: kept, no stop or release, claim records disp-2" "[ $rc = 0 ] && grep -q 'ok ENG-1: stage dev idle [0-9]*m but worker disp-2 is live and active [0-9]*m ago, not released' '$T/log/wd-ho-live' && ! grep -q '^released ENG-1' '$T/log/wd-ho-live' && ! grep -q '^orca orchestration worker-stop\|^orca orchestration worker-release\|needs-human' '$STUB_LOG' && grep -q 'followed handover from disp-1 to disp-2' '$SFT/logs/factory.jsonl' && jq -e '.stage==\"dev\" and .dispatchId==\"disp-2\"' '$F' >/dev/null"

ho_wd_claim disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_HANDOVER_MAP="disp-1=disp-2 disp-2=disp-3" STUB_HANDOVER_LIVE="disp-3" "$SFT/bin/watchdog.sh" > "$T/log/wd-ho-two" 2>&1; rc=$?
ok "watchdog two handovers to a live worker: kept and claim records disp-3" "[ $rc = 0 ] && grep -q 'ok ENG-1: stage dev idle [0-9]*m but worker disp-3 is live and active' '$T/log/wd-ho-two' && ! grep -q '^released ENG-1' '$T/log/wd-ho-two' && ! grep -q '^orca orchestration worker-stop\|needs-human' '$STUB_LOG' && grep -q 'followed handover from disp-1 to disp-3' '$SFT/logs/factory.jsonl' && jq -e '.stage==\"dev\" and .dispatchId==\"disp-3\"' '$F' >/dev/null"

ho_wd_claim disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_HANDOVER_MAP="disp-1=disp-2" WATCHDOG_WORKER_MODE=settled "$SFT/bin/watchdog.sh" > "$T/log/wd-ho-settled" 2>&1; rc=$?
ok "watchdog settled last worker: released as today" "[ $rc = 0 ] && grep -q '^released ENG-1: stage dev idle [0-9]*m' '$T/log/wd-ho-settled' && grep -q 'needs-human' '$STUB_LOG' && jq -e '.stage==\"released\" and .dispatchId==\"disp-1\"' '$F' >/dev/null && ! grep -q 'followed handover' '$SFT/logs/factory.jsonl'"

ho_wd_claim disp-1
cp "$F" "$T/wd-ho-loop.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_HANDOVER_MAP="disp-1=disp-2 disp-2=disp-1" "$SFT/bin/watchdog.sh" > "$T/log/wd-ho-loop" 2>&1; rc=$?
ok "watchdog handover loop: keeps the claim unchanged, nothing released or stopped" "[ $rc = 0 ] && cmp -s '$F' '$T/wd-ho-loop.before' && ! grep -q '^orca orchestration worker-stop\|^orca orchestration worker-release\|needs-human' '$STUB_LOG' && grep -q 'ok ENG-1: stage dev idle [0-9]*m but the worker chain for disp-1 could not be read, not released' '$T/log/wd-ho-loop'"
ok "watchdog handover loop: logged line says the chain could not be read" "grep -q 'worker chain for disp-1 could not be read' '$SFT/logs/factory.jsonl'"

ho_wd_claim disp-1
cp "$F" "$T/wd-ho-unread.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_HANDOVER_MAP="disp-1=disp-2" STUB_WORKER_SHOW_FAIL_IDS="disp-2" "$SFT/bin/watchdog.sh" > "$T/log/wd-ho-unread" 2>&1; rc=$?
ok "watchdog handover unreadable reply: keeps the claim unchanged, nothing released or stopped" "[ $rc = 0 ] && cmp -s '$F' '$T/wd-ho-unread.before' && ! grep -q '^orca orchestration worker-stop\|^orca orchestration worker-release\|needs-human' '$STUB_LOG' && grep -q 'ok ENG-1: stage dev idle [0-9]*m but the worker chain for disp-1 could not be read, not released' '$T/log/wd-ho-unread'"
ok "watchdog handover unreadable reply: logged line says the chain could not be read" "grep -q 'worker chain for disp-1 could not be read' '$SFT/logs/factory.jsonl'"

state dev "$HO_PAST" "$HO_PAST" "$HO_PAST"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_LIVE="disp-2" "$SFT/bin/watchdog.sh" > "$T/log/wd-ho-cap" 2>&1; rc=$?
ok "watchdog live handover past the hard cap: still released and stops the latest worker" "[ $rc = 0 ] && grep -q '^released ENG-1: stage dev idle .*ran [0-9]*m, past the ${HO_CAP}m hard cap' '$T/log/wd-ho-cap' && grep -q '^orca orchestration worker-stop --dispatch disp-2 ' '$STUB_LOG' && ! grep -q '^orca orchestration worker-stop --dispatch disp-1 ' '$STUB_LOG' && jq -e '.stage==\"released\" and .dispatchId==\"disp-2\"' '$F' >/dev/null"

state dev "$HO_PAST" "$HO_PAST" "$HO_PAST"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_HANDOVER_MAP="disp-1=disp-2" STUB_WORKER_SHOW_FAIL_IDS="disp-2" "$SFT/bin/watchdog.sh" > "$T/log/wd-ho-unread-cap" 2>&1; rc=$?
ok "watchdog unreadable handover past the hard cap: released, and the reason names the recorded and last known dispatch" "[ $rc = 0 ] && grep -q '^released ENG-1: stage dev idle .*stage dev worker chain for disp-1 (last known dispatch disp-2) could not be read, ran [0-9]*m, past the ${HO_CAP}m hard cap' '$T/log/wd-ho-unread-cap' && grep -q 'stage dev worker chain for disp-1 (last known dispatch disp-2) could not be read' '$SFT/logs/factory.jsonl' && jq -e '.stage==\"released\"' '$F' >/dev/null"

ho_wd_claim disp-1
cp "$F" "$T/wd-ho-dry.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_LIVE="disp-2" "$SFT/bin/watchdog.sh" --dry > "$T/log/wd-ho-dry" 2>&1; rc=$?
ok "watchdog live handover --dry prints a WOULD line and writes nothing" "[ $rc = 0 ] && grep -q 'WOULD record dispatch disp-2 on ENG-1' '$T/log/wd-ho-dry' && cmp -s '$F' '$T/wd-ho-dry.before' && ! grep -q '^orca orchestration worker-stop\|^orca orchestration worker-release' '$STUB_LOG' && ! grep -q 'WOULD release' '$T/log/wd-ho-dry'"

echo "--- DEV-756 F14: a mark probe hit that is a later step of the recorded chain is recorded only"
F14_OLD="$HO_OLD"
state fix "$F14_OLD" "" "$F14_OLD"
set_dispatch disp-1
"$C" set-json ENG-1 startInProgress "$(jq -nc --arg s fix --arg w "$WT" --arg at "2026-12-25T17:00:00Z" --arg by "run-ENG-1-1" '{stage:$s,worktree:$w,at:$at,by:$by}')"
jq '.attempts=2 | .stageStartedAt=$t | .updatedAt=$t' --arg t "$F14_OLD" "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(mark_list "[$(mark_row live disp-2)]")" \
  STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_LIVE="disp-2" \
  "$SFT/bin/watchdog.sh" > "$T/log/wd-f14-mark-chain" 2>&1; rc=$?
ok "F14 mark probe hit later in the recorded chain: records disp-2 only, no adoption, no attempt and no stage reset" "[ $rc = 0 ] && [ \"\$(jq -r .dispatchId '$F')\" = disp-2 ] && [ \"\$(jq -r .attempts '$F')\" = 2 ] && [ \"\$(jq -r .stageStartedAt '$F')\" = '$F14_OLD' ] && [ \"\$(jq -r .stage '$F')\" = fix ] && jq -e '.startInProgress.stage==\"fix\"' '$F' >/dev/null && ! grep -q 'adopted live dispatch\|WOULD adopt' '$T/log/wd-f14-mark-chain' '$SFT/logs/factory.jsonl' && grep -q 'followed handover from disp-1 to disp-2' '$SFT/logs/factory.jsonl' && ! grep -q '^orca orchestration worker-stop\|^orca orchestration worker-release\|^orca orchestration worker-start\|needs-human' '$STUB_LOG'"
ok "F14 mark probe hit later in the recorded chain: the chain block keeps the claim as a live worker" "grep -q 'ok ENG-1: stage fix idle [0-9]*m but worker disp-2 is live and active' '$T/log/wd-f14-mark-chain'"

echo "--- DEV-756 F1: a failed first read of the recorded dispatch is an unreadable chain"
ho_wd_claim disp-1
cp "$F" "$T/wd-f1-fail.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_SHOW_FAIL_IDS="disp-1" "$SFT/bin/watchdog.sh" > "$T/log/wd-f1-fail" 2>&1; rc=$?
ok "F1 first read fails on the stage timeout path: kept, nothing stopped or released, claim unchanged" "[ $rc = 0 ] && cmp -s '$F' '$T/wd-f1-fail.before' && ! grep -q '^orca orchestration worker-stop\|^orca orchestration worker-release\|needs-human' '$STUB_LOG' && grep -q 'ok ENG-1: stage dev idle [0-9]*m but the worker chain for disp-1 could not be read, not released' '$T/log/wd-f1-fail'"
ok "F1 first read fails: one logged line says the chain could not be read" "[ \$(grep -c 'worker chain for disp-1 could not be read' '$SFT/logs/factory.jsonl') = 1 ]"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_SHOW_FAIL_IDS="disp-1" "$SFT/bin/watchdog.sh" > "$T/log/wd-f1-fail-2" 2>&1; rc=$?
ok "F1 first read fails again on the next sweep: still kept before the hard cap" "[ $rc = 0 ] && cmp -s '$F' '$T/wd-f1-fail.before' && ! grep -q '^released ENG-1' '$T/log/wd-f1-fail-2' && ! grep -q 'needs-human' '$STUB_LOG'"

state qa "$OLD" "$OLD" "$OLD"; set_pr 5; set_dispatch disp-1
cp "$F" "$T/wd-f1-ci.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_SHOW_FAIL_IDS="disp-1" STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" > "$T/log/wd-f1-ci" 2>&1; rc=$?
ok "F1 first read fails on the CI wait limit path: kept, nothing stopped or released" "[ $rc = 0 ] && jq -e '.stage==\"qa\" and .dispatchId==\"disp-1\" and (has(\"stoppedDispatchId\")|not) and .attempts==0' '$F' >/dev/null && ! grep -q '^orca orchestration worker-stop\|^orca orchestration worker-release\|needs-human' '$STUB_LOG' && grep -q 'ok ENG-1: stage qa idle [0-9]*m but the worker chain for disp-1 could not be read, not released' '$T/log/wd-f1-ci'"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_SHOW_FAIL_IDS="disp-1" STUB_CHECKS_RC=3 STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" > "$T/log/wd-f1-permanent" 2>&1; rc=$?
ok "F1 first read fails on the permanent check failure path: kept, nothing stopped or released" "[ $rc = 0 ] && jq -e '.stage==\"qa\" and .dispatchId==\"disp-1\" and (has(\"stoppedDispatchId\")|not) and .attempts==0' '$F' >/dev/null && ! grep -q '^orca orchestration worker-stop\|^orca orchestration worker-release\|needs-human' '$STUB_LOG' && grep -q 'ok ENG-1: stage qa idle [0-9]*m but the worker chain for disp-1 could not be read, not released' '$T/log/wd-f1-permanent'"

state dev "$HO_PAST" "$HO_PAST" "$HO_PAST"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_SHOW_FAIL_IDS="disp-1" "$SFT/bin/watchdog.sh" > "$T/log/wd-f1-cap" 2>&1; rc=$?
ok "F1 first read fails past the hard cap: hard cap still releases and stops disp-1" "[ $rc = 0 ] && grep -q '^released ENG-1: stage dev idle .*ran [0-9]*m, past the ${HO_CAP}m hard cap' '$T/log/wd-f1-cap' && grep -q '^orca orchestration worker-stop --dispatch disp-1 ' '$STUB_LOG' && jq -e '.stage==\"released\"' '$F' >/dev/null"

ho_wd_claim disp-1
cp "$F" "$T/wd-f1-unparseable.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON='not json' "$SFT/bin/watchdog.sh" > "$T/log/wd-f1-unparseable" 2>&1; rc=$?
ok "F1 unparseable reply is an unreadable chain: kept, claim unchanged, nothing stopped or released" "[ $rc = 0 ] && cmp -s '$F' '$T/wd-f1-unparseable.before' && ! grep -q '^orca orchestration worker-stop\|^orca orchestration worker-release\|needs-human' '$STUB_LOG' && grep -q 'ok ENG-1: stage dev idle [0-9]*m but the worker chain for disp-1 could not be read, not released' '$T/log/wd-f1-unparseable'"

ho_wd_claim disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_UNKNOWN="disp-1" STUB_HANDOVER_LIVE="disp-2" "$SFT/bin/watchdog.sh" > "$T/log/wd-f1-unknown-handover" 2>&1; rc=$?
ok "F1 unknown liveness with handedOnTo: follows to live disp-2, records it, keeps the claim and uses no counter" "[ $rc = 0 ] && grep -q 'ok ENG-1: stage dev idle [0-9]*m but worker disp-2 is live and active [0-9]*m ago, not released' '$T/log/wd-f1-unknown-handover' && ! grep -q '^released ENG-1' '$T/log/wd-f1-unknown-handover' && grep -q 'followed handover from disp-1 to disp-2' '$SFT/logs/factory.jsonl' && jq -e '.stage==\"dev\" and .dispatchId==\"disp-2\" and (has(\"workerProbeFails\")|not)' '$F' >/dev/null && ! grep -q '^orca orchestration worker-stop\|^orca orchestration worker-release\|needs-human' '$STUB_LOG'"

echo "--- DEV-756 F10: a latest dispatch with unknown liveness is recorded and is the release and stop target"
ho_wd_claim disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_UNKNOWN_IDS="disp-2" "$SFT/bin/watchdog.sh" > "$T/log/wd-f10-1" 2>&1; rc=$?
ok "F10 unknown-liveness handover sweep 1: keeps the claim, records disp-2 and records one retry" "[ $rc = 0 ] && grep -q 'skip ENG-1: stage dev idle [0-9]*m but worker disp-2 status could not be read, not released' '$T/log/wd-f10-1' && grep -q 'followed handover from disp-1 to disp-2' '$SFT/logs/factory.jsonl' && jq -e '.stage==\"dev\" and .dispatchId==\"disp-2\" and .workerProbeFails==1' '$F' >/dev/null && ! grep -q '^orca orchestration worker-stop\|needs-human' '$STUB_LOG'"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_HANDOVER_UNKNOWN_IDS="disp-2" "$SFT/bin/watchdog.sh" > "$T/log/wd-f10-2" 2>&1; rc=$?
ok "F10 unknown-liveness handover sweep 2: releases and stops disp-2, never disp-1" "[ $rc = 0 ] && grep -q '^released ENG-1: stage dev idle [0-9]*m (worker disp-2 status could not be read)' '$T/log/wd-f10-2' && grep -q '^orca orchestration worker-stop --dispatch disp-2 ' '$STUB_LOG' && ! grep -q 'orca orchestration worker-stop --dispatch disp-1 ' '$STUB_LOG' && jq -e '.stage==\"released\" and .dispatchId==\"disp-2\" and .stoppedDispatchId==\"disp-2\"' '$F' >/dev/null"

echo "--- DEV-756 F11: --dry reads the chain on every path and matches the real sweep"
normalize_wd() { sed -E -e 's/stage (dev|qa) idle [0-9]+m/stage \1 idle Nm/g' -e 's/live and active [0-9]+m ago/live and active Nm ago/g' "$1"; }
dry_as_real_wd() {
  sed -E \
    -e 's/^(WOULD release .* idle [0-9]+m) \(limit [0-9]+m\)$/\1/' \
    -e 's/^(WOULD release .* idle [0-9]+m) \(limit [0-9]+m; (.*)\)$/\1 (\2)/' \
    -e 's/^WOULD record dispatch ([^ ]+) on ([^ ]+) for stage ([^ ]+) \(worker ([^ ]+) handed on\)$/followed \2: worker \4 handed on to \1, recorded dispatch \1 for stage \3/' \
    -e 's/^WOULD release /released /' \
    -e 's/^WOULD keep (.*) \(retrying next sweep\)$/skip \1/' \
    "$1" | sed -E -e 's/stage (dev|qa) idle [0-9]+m/stage \1 idle Nm/g' -e 's/live and active [0-9]+m ago/live and active Nm ago/g'
}
f11_ci_base() {
  state qa "$HO_OLD" "$HO_OLD" "$HO_OLD"
  set_pr 5
  set_dispatch disp-1
  cp "$F" "$T/wd-f11-base.json"
}
F11_CI_CHECKS='[{"name":"build","state":"pending"}]'

# Failed call on the CI release path: both keep the unreadable chain claim unchanged; --dry reads disp-1.
f11_ci_base
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
env STUB_CHECKS_JSON="$F11_CI_CHECKS" STUB_PUSHED_AT="$PUSHED_OLD" STUB_WORKER_SHOW_FAIL_IDS="disp-1" \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/wd-f11-fail-dry" 2>&1; rc=$?
ok "F11 failed call on the CI release path --dry reads the chain, keeps the claim and writes nothing" "[ $rc = 0 ] && grep -q '^orca orchestration worker-show --dispatch disp-1 ' '$STUB_LOG' && grep -q 'ok ENG-1: stage qa idle [0-9]*m but the worker chain for disp-1 could not be read, not released' '$T/log/wd-f11-fail-dry' && ! grep -q 'WOULD release' '$T/log/wd-f11-fail-dry' && cmp -s '$F' '$T/wd-f11-base.json'"
cp "$T/wd-f11-base.json" "$F"; : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
env STUB_CHECKS_JSON="$F11_CI_CHECKS" STUB_PUSHED_AT="$PUSHED_OLD" STUB_WORKER_SHOW_FAIL_IDS="disp-1" \
  "$SFT/bin/watchdog.sh" > "$T/log/wd-f11-fail-real" 2>&1; rc=$?
ok "F11 failed call on the CI release path dry and real agree and the real sweep keeps the claim unreleased" "[ $rc = 0 ] && diff -u <(dry_as_real_wd '$T/log/wd-f11-fail-dry') <(normalize_wd '$T/log/wd-f11-fail-real') >/dev/null && jq -e '.stage==\"qa\" and .dispatchId==\"disp-1\" and (has(\"stoppedDispatchId\")|not) and (has(\"workerProbeFails\")|not)' '$F' >/dev/null && ! grep -q '^orca orchestration worker-stop\|^orca orchestration worker-release\|needs-human' '$STUB_LOG'"

# Live handed-on worker on the CI release path: both read the chain, print the record, and release/stop disp-2.
f11_ci_base
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
env STUB_CHECKS_JSON="$F11_CI_CHECKS" STUB_PUSHED_AT="$PUSHED_OLD" STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_LIVE="disp-2" \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/wd-f11-live-dry" 2>&1; rc=$?
ok "F11 live handed-on worker on the CI release path --dry reads the chain, prints WOULD record and WOULD release, and writes nothing" "[ $rc = 0 ] && grep -q '^orca orchestration worker-show --dispatch disp-1 ' '$STUB_LOG' && grep -q '^orca orchestration worker-show --dispatch disp-2 ' '$STUB_LOG' && grep -q 'WOULD record dispatch disp-2 on ENG-1 for stage qa (worker disp-1 handed on)' '$T/log/wd-f11-live-dry' && grep -q 'WOULD release ENG-1: stage qa idle [0-9]*m (limit 45m)' '$T/log/wd-f11-live-dry' && cmp -s '$F' '$T/wd-f11-base.json' && ! grep -q '^orca orchestration worker-stop' '$STUB_LOG'"
cp "$T/wd-f11-base.json" "$F"; : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
env STUB_CHECKS_JSON="$F11_CI_CHECKS" STUB_PUSHED_AT="$PUSHED_OLD" STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_LIVE="disp-2" \
  "$SFT/bin/watchdog.sh" > "$T/log/wd-f11-live-real" 2>&1; rc=$?
ok "F11 live handed-on worker on the CI release path dry and real agree and the real sweep releases and stops disp-2" "[ $rc = 0 ] && diff -u <(dry_as_real_wd '$T/log/wd-f11-live-dry') <(normalize_wd '$T/log/wd-f11-live-real') >/dev/null && jq -e '.stage==\"released\" and .dispatchId==\"disp-2\" and .stoppedDispatchId==\"disp-2\"' '$F' >/dev/null && grep -q '^orca orchestration worker-stop --dispatch disp-2 ' '$STUB_LOG' && ! grep -q 'worker-stop --dispatch disp-1 ' '$STUB_LOG'"

# Settled handed-on worker on the CI release path: both read the chain to disp-2 and release disp-1 as today.
f11_ci_base
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
env STUB_CHECKS_JSON="$F11_CI_CHECKS" STUB_PUSHED_AT="$PUSHED_OLD" STUB_HANDOVER_MAP="disp-1=disp-2" WATCHDOG_WORKER_MODE=settled \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/wd-f11-settled-dry" 2>&1; rc=$?
ok "F11 settled handed-on worker on the CI release path --dry reads the chain to disp-2 and WOULD release disp-1" "[ $rc = 0 ] && grep -q '^orca orchestration worker-show --dispatch disp-1 ' '$STUB_LOG' && grep -q '^orca orchestration worker-show --dispatch disp-2 ' '$STUB_LOG' && grep -q 'WOULD release ENG-1: stage qa idle [0-9]*m (limit 45m)' '$T/log/wd-f11-settled-dry' && ! grep -q 'WOULD record' '$T/log/wd-f11-settled-dry' && cmp -s '$F' '$T/wd-f11-base.json'"
cp "$T/wd-f11-base.json" "$F"; : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
env STUB_CHECKS_JSON="$F11_CI_CHECKS" STUB_PUSHED_AT="$PUSHED_OLD" STUB_HANDOVER_MAP="disp-1=disp-2" WATCHDOG_WORKER_MODE=settled \
  "$SFT/bin/watchdog.sh" > "$T/log/wd-f11-settled-real" 2>&1; rc=$?
ok "F11 settled handed-on worker on the CI release path dry and real agree and the real sweep releases disp-1" "[ $rc = 0 ] && diff -u <(dry_as_real_wd '$T/log/wd-f11-settled-dry') <(normalize_wd '$T/log/wd-f11-settled-real') >/dev/null && jq -e '.stage==\"released\" and .dispatchId==\"disp-1\"' '$F' >/dev/null && grep -q '^orca orchestration worker-release --dispatch disp-1 ' '$STUB_LOG' && ! grep -q 'orca orchestration worker-\(stop\|release\) --dispatch disp-2 ' '$STUB_LOG'"

# Unknown liveness on the CI release path: both read the chain, record disp-2, and release/stop disp-2.
f11_ci_base
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
env STUB_CHECKS_JSON="$F11_CI_CHECKS" STUB_PUSHED_AT="$PUSHED_OLD" STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_UNKNOWN_IDS="disp-2" \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/wd-f11-unknown-dry" 2>&1; rc=$?
ok "F11 unknown liveness on the CI release path --dry reads the chain, prints WOULD record and WOULD release, and writes nothing" "[ $rc = 0 ] && grep -q 'WOULD record dispatch disp-2 on ENG-1 for stage qa (worker disp-1 handed on)' '$T/log/wd-f11-unknown-dry' && grep -q 'WOULD release ENG-1: stage qa idle [0-9]*m (limit 45m)' '$T/log/wd-f11-unknown-dry' && cmp -s '$F' '$T/wd-f11-base.json'"
cp "$T/wd-f11-base.json" "$F"; : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
env STUB_CHECKS_JSON="$F11_CI_CHECKS" STUB_PUSHED_AT="$PUSHED_OLD" STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_UNKNOWN_IDS="disp-2" \
  "$SFT/bin/watchdog.sh" > "$T/log/wd-f11-unknown-real" 2>&1; rc=$?
ok "F11 unknown liveness on the CI release path dry and real agree and the real sweep releases and stops disp-2" "[ $rc = 0 ] && diff -u <(dry_as_real_wd '$T/log/wd-f11-unknown-dry') <(normalize_wd '$T/log/wd-f11-unknown-real') >/dev/null && jq -e '.stage==\"released\" and .dispatchId==\"disp-2\" and .stoppedDispatchId==\"disp-2\" and (has(\"workerProbeFails\")|not)' '$F' >/dev/null && grep -q '^orca orchestration worker-stop --dispatch disp-2 ' '$STUB_LOG' && ! grep -q 'worker-stop --dispatch disp-1 ' '$STUB_LOG'"

# Unknown liveness on the ordinary timeout path: both agree on the keep, then the next dry agrees with the release sweep.
ho_wd_claim disp-1
cp "$F" "$T/wd-f11-unknown-base.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_UNKNOWN_IDS="disp-2" "$SFT/bin/watchdog.sh" --dry > "$T/log/wd-f11-unknown-dry2" 2>&1; rc=$?
ok "F11 unknown liveness on the ordinary timeout path --dry reads the chain, prints WOULD record and WOULD keep, and writes nothing" "[ $rc = 0 ] && grep -q 'WOULD record dispatch disp-2 on ENG-1 for stage dev (worker disp-1 handed on)' '$T/log/wd-f11-unknown-dry2' && grep -q 'WOULD keep ENG-1: stage dev idle [0-9]*m but worker disp-2 status could not be read, not released (retrying next sweep)' '$T/log/wd-f11-unknown-dry2' && cmp -s '$F' '$T/wd-f11-unknown-base.json'"
cp "$T/wd-f11-unknown-base.json" "$F"; : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_UNKNOWN_IDS="disp-2" "$SFT/bin/watchdog.sh" > "$T/log/wd-f11-unknown-real2" 2>&1; rc=$?
ok "F11 unknown liveness on the ordinary timeout path dry and real agree and the real sweep records disp-2 and the retry" "[ $rc = 0 ] && diff -u <(dry_as_real_wd '$T/log/wd-f11-unknown-dry2') <(normalize_wd '$T/log/wd-f11-unknown-real2') >/dev/null && jq -e '.stage==\"dev\" and .dispatchId==\"disp-2\" and .workerProbeFails==1' '$F' >/dev/null"
cp "$F" "$T/wd-f11-unknown-kept.json"; : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_HANDOVER_UNKNOWN_IDS="disp-2" "$SFT/bin/watchdog.sh" --dry > "$T/log/wd-f11-unknown-dry3" 2>&1; rc=$?
ok "F11 unknown liveness next dry matches the real release sweep and writes nothing" "[ $rc = 0 ] && grep -q 'WOULD release ENG-1: stage dev idle [0-9]*m (limit 45m; worker disp-2 status could not be read)' '$T/log/wd-f11-unknown-dry3' && cmp -s '$F' '$T/wd-f11-unknown-kept.json'"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_HANDOVER_UNKNOWN_IDS="disp-2" "$SFT/bin/watchdog.sh" > "$T/log/wd-f11-unknown-real3" 2>&1; rc=$?
ok "F11 unknown liveness next real sweep releases disp-2 and agrees with that dry run" "[ $rc = 0 ] && diff -u <(dry_as_real_wd '$T/log/wd-f11-unknown-dry3') <(normalize_wd '$T/log/wd-f11-unknown-real3') >/dev/null && jq -e '.stage==\"released\" and .dispatchId==\"disp-2\" and .stoppedDispatchId==\"disp-2\"' '$F' >/dev/null && grep -q '^orca orchestration worker-stop --dispatch disp-2 ' '$STUB_LOG' && ! grep -q 'worker-stop --dispatch disp-1 ' '$STUB_LOG'"

echo "--- DEV-756 F4: no extra worker-show call for a claim without a handover"
ho_wd_claim disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=settled "$SFT/bin/watchdog.sh" > "$T/log/wd-f4-timeout" 2>&1; rc=$?
ok "F4 ordinary timeout, settled worker, no handover: four calls as before (chain read replaces gate read, stop path unchanged)" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-show ' '$STUB_LOG') = 4 ] && grep -q '^released ENG-1: stage dev idle' '$T/log/wd-f4-timeout'"

state dev "$HO_PAST" "$HO_PAST" "$HO_PAST"; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=settled "$SFT/bin/watchdog.sh" > "$T/log/wd-f4-cap" 2>&1; rc=$?
ok "F4 hard cap, settled worker, no handover: three calls as before, no extra probe" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-show ' '$STUB_LOG') = 3 ] && grep -q '^released ENG-1: stage dev idle .*ran [0-9]*m, past the ${HO_CAP}m hard cap' '$T/log/wd-f4-cap'"

state qa "$OLD" "$OLD" "$OLD"; set_pr 5; set_dispatch disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=settled STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" > "$T/log/wd-f4-ci" 2>&1; rc=$?
ok "F4 CI release path, settled worker, no handover: same three calls as before, no extra probe" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-show ' '$STUB_LOG') = 3 ] && grep -q '^released ENG-1: stage qa idle' '$T/log/wd-f4-ci'"

ho_wd_claim disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working "$OBS2") "$SFT/bin/watchdog.sh" > "$T/log/wd-f4-live" 2>&1; rc=$?
ok "F4 ordinary timeout, live active worker, no handover: one worker-show call as before" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-show ' '$STUB_LOG') = 1 ] && grep -q 'ok ENG-1: stage dev idle .*live and active' '$T/log/wd-f4-live'"

echo "--- draft during QA never triggers a CI release but still obeys the QA worker timeout and hard cap"
jq '.repositories["Test App"].draftDuringQa=true' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
state qa "$OLD" "$NOW" "$OLD"; set_pr 5
jq '.draftOpen=true' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_IS_DRAFT=true STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-draft-qa" 2>&1; rc=$?
ok "draft in QA: old pending checks do not trigger a CI release or a check read" "[ $rc = 0 ] && grep -q 'ok ENG-1: stage qa, [0-9]*m of 45m (draft pull request PR 5 in QA)' '$T/log/watchdog-draft-qa' && ! grep -q 'WOULD release\|waiting on CI' '$T/log/watchdog-draft-qa' && ! grep -q 'statusCheckRollup' '$STUB_LOG'"
state qa "$OLD240" "$OLD240" "$OLD240"; set_pr 5
jq '.draftOpen=true' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_IS_DRAFT=true STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-draft-qa-cap" 2>&1; rc=$?
ok "draft in QA past the QA worker hard cap: still WOULD release" "[ $rc = 0 ] && grep -q 'WOULD release ENG-1: stage qa idle [0-9]*m (limit 45m; stage qa ran 24[0-9]m, past the 180m hard cap)' '$T/log/watchdog-draft-qa-cap'"
state qa "$OLD" "$NOW" "$OLD"; set_pr 5
jq '.draftOpen=true' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_IS_DRAFT_FAIL=1 STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_PUSHED_AT="$PUSHED_OLD" \
  "$SFT/bin/watchdog.sh" --dry > "$T/log/watchdog-draft-qa-fail" 2>&1; rc=$?
ok "unreadable draft status: watchdog skips the claim without releasing, exits 2 and reads no checks" "[ $rc = 2 ] && grep -q 'could not read whether PR 5 is a draft' '$T/log/watchdog-draft-qa-fail' && ! grep -q 'WOULD release\|waiting on CI' '$T/log/watchdog-draft-qa-fail' && ! grep -q 'statusCheckRollup' '$STUB_LOG'"
jq 'del(.repositories["Test App"].draftDuringQa)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"

echo "--- DEV-816: a script-started worker waiting for a session handoff is kept, then released"
set_lead() { # DISPATCH [READY_AT]
  jq --arg d "$1" --arg r "${2:-}" '.leadPending=$d | (if $r != "" then .leadReadyAt=$r else . end)' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
}
READY10=$(utc_ago 10 M); READY60=$(utc_ago 60 M)
# DEV-816 F23: a live script-started worker with no pending question keeps the usual live-worker checks.
state dev "$OLD" "" "$OLD"; set_dispatch disp-1; set_lead disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working "$OBS2") "$SFT/bin/watchdog.sh" > "$T/log/wd-lead-live-active" 2>&1; rc=$?
ok "live active script-started worker keeps the usual live-worker check, not the handoff wait" "[ $rc = 0 ] && grep -q 'ok ENG-1: stage dev idle [0-9]*m but worker disp-1 is live and active' '$T/log/wd-lead-live-active' && ! grep -q 'session handoff' '$T/log/wd-lead-live-active' && jq -e '.stage==\"dev\" and .leadPending==\"disp-1\"' '$F' >/dev/null"
state dev "$OLD" "" "$OLD"; set_dispatch disp-1; set_lead disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working "$OBS90") "$SFT/bin/watchdog.sh" > "$T/log/wd-lead-live-silent" 2>&1; rc=$?
ok "live silent script-started worker is released at the stage timeout as today" "[ $rc = 0 ] && grep -q 'live but silent for 9[0-9]m (silence limit 30m)' '$T/log/wd-lead-live-silent' && grep -q '^released ENG-1' '$T/log/wd-lead-live-silent' && grep -q 'needs-human' '$STUB_LOG' && ! grep -q 'session handoff' '$T/log/wd-lead-live-silent'"
state dev "$OLD" "" "$OLD"; set_dispatch disp-1; set_lead disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working "$OBS2") STUB_QUESTION=1 "$SFT/bin/watchdog.sh" > "$T/log/wd-lead-question" 2>&1; rc=$?
ok "a live script-started worker with a pending question waits for a session handoff" "[ $rc = 0 ] && grep -q 'ok ENG-1: waiting for a script-started worker to finish and a session handoff (hard cap 180m)' '$T/log/wd-lead-question' && ! grep -q 'worker-stop\|needs-human' '$STUB_LOG' && jq -e '.stage==\"dev\" and .leadPending==\"disp-1\"' '$F' >/dev/null"

state dev "$OLD" "" "$OLD"; set_dispatch disp-1; set_lead disp-1
jq --arg t "$TAKEN60" '.leadTakenAt=$t | .leadTakenFor="question:1:q1"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_JSON=$(worker_json live working "$OBS2") STUB_QUESTION_JSON='{"ok":true,"result":{"messages":[{"id":"q2","from":"disp-1","questionStatus":"pending"}]}}' "$SFT/bin/watchdog.sh" > "$T/log/wd-lead-second-question" 2>&1; rc=$?
ok "a second question after an old take is not timed from the old leadTakenAt" "[ $rc = 0 ] && grep -q 'ok ENG-1: waiting for a script-started worker to finish and a session handoff (hard cap 180m)' '$T/log/wd-lead-second-question' && ! grep -q '^released' '$T/log/wd-lead-second-question' && ! grep -q 'worker-stop\|needs-human' '$STUB_LOG' && jq -e '.stage==\"dev\" and .leadTakenAt==\"$TAKEN60\" and .leadTakenFor==\"question:1:q1\"' '$F' >/dev/null"
state dev "$OLD" "" "$OLD"; set_dispatch disp-1; set_lead disp-1
cp "$F" "$T/lead.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=settled "$SFT/bin/watchdog.sh" --dry > "$T/log/wd-lead-dry" 2>&1; rc=$?
ok "handoff not ready yet (dry): kept until the hard cap, nothing written" "[ $rc = 0 ] && grep -q 'ok ENG-1: waiting for a script-started worker to finish and a session handoff (hard cap 180m)' '$T/log/wd-lead-dry' && ! grep -q 'WOULD release' '$T/log/wd-lead-dry' && cmp -s '$F' '$T/lead.before'"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=settled "$SFT/bin/watchdog.sh" > "$T/log/wd-lead-real" 2>&1; rc=$?
ok "handoff not ready yet (real): kept past the stage timeout with no stop, no release and no label" "[ $rc = 0 ] && grep -q 'ok ENG-1: waiting for a script-started worker to finish and a session handoff' '$T/log/wd-lead-real' && ! grep -q 'worker-stop\|worker-release\|needs-human' '$STUB_LOG' && jq -e '.stage==\"dev\" and .leadPending==\"disp-1\"' '$F' >/dev/null && [ ! -d '$SFT/state/locks/claim-test-app-ENG-1' ]"
state dev "$OLD" "" "$OLD"; set_dispatch disp-1; set_lead disp-1 "$READY10"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=settled "$SFT/bin/watchdog.sh" > "$T/log/wd-lead-ready" 2>&1; rc=$?
ok "handoff ready inside stageTimeoutMinutes: kept with the wait shown and logged" "[ $rc = 0 ] && grep -q 'ok ENG-1: waiting for a session handoff (1[0-9]m of 45m)' '$T/log/wd-lead-ready' && grep -q 'kept: script-started worker disp-1 is waiting for a session handoff' '$SFT/logs/factory.jsonl' && ! grep -q 'worker-stop\|needs-human' '$STUB_LOG' && jq -e '.stage==\"dev\"' '$F' >/dev/null"
TAKEN10=$(utc_ago 10 M); TAKEN60=$(utc_ago 60 M)
state dev "$OLD" "" "$OLD"; set_dispatch disp-1; set_lead disp-1 "$READY60"
jq --arg t "$TAKEN10" '.leadTakenAt=$t | .leadTakenFor="settled"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=settled "$SFT/bin/watchdog.sh" > "$T/log/wd-lead-taken-late" 2>&1; rc=$?
ok "handoff ready an hour ago but taken 10 minutes ago: kept for the session that took it" "[ $rc = 0 ] && grep -q 'ok ENG-1: waiting for a session handoff (1[0-9]m of 45m)' '$T/log/wd-lead-taken-late' && ! grep -q 'worker-stop\|needs-human' '$STUB_LOG' && jq -e '.stage==\"dev\" and .leadTakenAt==\"$TAKEN10\"' '$F' >/dev/null"
state dev "$OLD" "" "$OLD"; set_dispatch disp-1; set_lead disp-1 "$READY60"
jq --arg t "$TAKEN60" '.leadTakenAt=$t | .leadTakenFor="settled"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=settled "$SFT/bin/watchdog.sh" > "$T/log/wd-lead-taken-old" 2>&1; rc=$?
ok "a taken handoff past stageTimeoutMinutes from leadTakenAt still releases with needs-human" "[ $rc = 0 ] && grep -q '^released ENG-1: script-started worker disp-1 waited 6[0-9]m for a session handoff' '$T/log/wd-lead-taken-old' && grep -q 'needs-human' '$STUB_LOG' && jq -e '.stage==\"released\"' '$F' >/dev/null"
state dev "$OLD" "" "$OLD"; set_dispatch disp-1; set_lead disp-1 "$READY60"
cp "$F" "$T/lead.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=settled "$SFT/bin/watchdog.sh" --dry > "$T/log/wd-lead-late-dry" 2>&1; rc=$?
ok "handoff ready past stageTimeoutMinutes (dry): WOULD release and writes nothing" "[ $rc = 0 ] && grep -q 'WOULD release ENG-1: script-started worker disp-1 waited 6[0-9]m for a session handoff (limit 45m)' '$T/log/wd-lead-late-dry' && cmp -s '$F' '$T/lead.before' && ! grep -q 'needs-human' '$STUB_LOG'"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=settled "$SFT/bin/watchdog.sh" > "$T/log/wd-lead-late" 2>&1; rc=$?
ok "handoff ready past stageTimeoutMinutes: released with needs-human as today and the handoff fields cleared" "[ $rc = 0 ] && grep -q '^released ENG-1: script-started worker disp-1 waited 6[0-9]m for a session handoff' '$T/log/wd-lead-late' && grep -q 'needs-human' '$STUB_LOG' && jq -e '.stage==\"released\" and (has(\"leadPending\")|not) and (has(\"leadReadyAt\")|not)' '$F' >/dev/null"
state dev "$OLD240" "" "$OLD240"; set_dispatch disp-1; set_lead disp-1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=settled "$SFT/bin/watchdog.sh" > "$T/log/wd-lead-cap" 2>&1; rc=$?
ok "handoff never ready past the hard cap: released as today" "[ $rc = 0 ] && grep -q '^released ENG-1' '$T/log/wd-lead-cap' && grep -q 'needs-human' '$STUB_LOG' && jq -e '.stage==\"released\"' '$F' >/dev/null"
state dev "$OLD" "" "$OLD"; set_dispatch disp-2; set_lead disp-1 "$READY10"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=settled "$SFT/bin/watchdog.sh" > "$T/log/wd-lead-moved" 2>&1; rc=$?
ok "a leadPending that names an older dispatch gives no handoff wait" "[ $rc = 0 ] && ! grep -q 'session handoff' '$T/log/wd-lead-moved' && grep -q '^released ENG-1' '$T/log/wd-lead-moved'"
state dev "$NOW" "" "$NOW"; set_dispatch disp-1; set_lead disp-1 "$READY60"
"$SFT/bin/handoffs.sh" take ENG-1 disp-1 > "$T/log/wd-lead-take" 2>&1; rc=$?
ok "a script-started handoff is taken under the claim lock" "[ $rc = 0 ] && jq -e '(.leadTakenAt // \"\") != \"\"' '$F' >/dev/null"
env -u FACTORY_SCRIPT_START FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" set-stage ENG-1 qa >/dev/null 2>&1
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=settled "$SFT/bin/watchdog.sh" > "$T/log/wd-lead-taken-moved" 2>&1; rc=$?
ok "after take and a move, a handoff ready an hour ago no longer releases the claim" "[ $rc = 0 ] && ! grep -q 'session handoff' '$T/log/wd-lead-taken-moved' && ! grep -q 'worker-release\|needs-human' '$STUB_LOG' && jq -e '.stage==\"qa\" and (has(\"leadPending\")|not) and (has(\"leadReadyAt\")|not) and (has(\"leadTakenAt\")|not)' '$F' >/dev/null"

echo "--- DEV-866: a held short review is review work in flight and parks on timeout"
state review "$NOW" "" "$NOW"
jq '.shortReviewPending={head:"aaaa1111",shortBase:"bbbb2222",verdict:"APPROVED",findingsFile:"/dev/null",at:"2026-01-01T00:00:00Z"} | .reviewMode="full" | .reviewScopeHead="aaaa1111"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=settled "$SFT/bin/watchdog.sh" > "$T/log/wd-short-held" 2>&1; rc=$?
ok "held short review: watchdog keeps it as review work in flight and probes no worker" "[ $rc = 0 ] && grep -q 'ok ENG-1: review work in flight' '$T/log/wd-short-held' && ! grep -q 'WOULD release' '$T/log/wd-short-held' && ! grep -q 'worker-show\|worker-stop\|needs-human' '$STUB_LOG' && jq -e '.stage==\"review\" and .shortReviewPending.head==\"aaaa1111\"' '$F' >/dev/null"
state review "$OLD" "" "$OLD"
jq '.shortReviewPending={head:"aaaa1111",shortBase:"bbbb2222",verdict:"APPROVED",findingsFile:"/dev/null",at:"2026-01-01T00:00:00Z"} | .reviewMode="full" | .reviewScopeHead="aaaa1111"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
cp "$F" "$T/wd-short-before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=settled "$SFT/bin/watchdog.sh" --dry > "$T/log/wd-short-dry" 2>&1; rc=$?
ok "held short review on timeout --dry: WOULD park, no release and no change" "[ $rc = 0 ] && grep -q 'WOULD park ENG-1: review work in flight' '$T/log/wd-short-dry' && ! grep -q 'WOULD release' '$T/log/wd-short-dry' && cmp -s '$F' '$T/wd-short-before'"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=settled "$SFT/bin/watchdog.sh" > "$T/log/wd-short-timeout" 2>&1; rc=$?
ok "held short review on timeout: parked without release or needs-human" "[ $rc = 0 ] && grep -q '^parked ENG-1: review work in flight' '$T/log/wd-short-timeout' && ! grep -q 'needs-human\|worker-stop' '$STUB_LOG' && jq -e '.stage==\"review\" and .shortReviewPending.head==\"aaaa1111\"' '$F' >/dev/null"
state review "$NOW" "" "$NOW"
jq '.reviewNeedsFullHead="cccc3333" | .reviewMode="full" | .reviewScopeHead="cccc3333"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=settled "$SFT/bin/watchdog.sh" > "$T/log/wd-short-discarded" 2>&1; rc=$?
ok "discarded short verdict is review work in flight, never settled" "[ $rc = 0 ] && grep -q 'ok ENG-1: review work in flight' '$T/log/wd-short-discarded' && ! grep -q 'WOULD release' '$T/log/wd-short-discarded' && ! grep -q 'worker-show\|needs-human' '$STUB_LOG'"
state review "$NOW" "" "$NOW"
jq '.reviewApproved=true | .reviewPostedHead="cccc3333" | .reviewNeedsFullHead="cccc3333" | .reviewMode="full" | .reviewScopeHead="cccc3333"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WATCHDOG_WORKER_MODE=settled "$SFT/bin/watchdog.sh" > "$T/log/wd-short-posted" 2>&1; rc=$?
ok "a needs full marker already satisfied by a posted head is not review work in flight" "[ $rc = 0 ] && ! grep -q 'review work in flight' '$T/log/wd-short-posted' && grep -q 'ok ENG-1: stage review' '$T/log/wd-short-posted' && ! grep -q 'WOULD release' '$T/log/wd-short-posted'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
