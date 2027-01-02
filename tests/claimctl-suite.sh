#!/bin/bash
# tests/claimctl-suite.sh [REPO_DIR]
# Stub test for bin/claimctl.sh claim state: typed set-field values, fresh claims,
# re-claiming released or done claims in place, and refusing active claims.
# Uses a fake HOME, a local bare remote and stub gh and orca. Real tools and network untouched.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-claimctl-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
. "$(dirname "$0")/portable.sh" || exit 2
mkdir -p "$T/home" "$T/stub" "$T/log"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SFT="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
state() { printf '%s\n' "$SFT/state/claims/test-app/$1/state.json"; }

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
  "linear issue")
    case "$*" in
      *--relations*)
        if [ -n "${STUB_PAUSE_FILE:-}" ]; then printf '%s\n' "$STUB_PAUSE_JSON" > "$STUB_PAUSE_FILE"; fi;;
    esac
    echo '{"result":{"issue":{"identifier":"ENG-1","title":"Claim state","description":"Test claim state writes."},"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}';;
  "orchestration worker-show")
    shift 2; d=""
    while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
    if [ -n "${WORKER_SHOW_FAIL_AFTER:-}" ]; then
      c=$(cat "$STUB_LOG.ws-count" 2>/dev/null || echo 0)
      c=$((c + 1))
      printf '%s\n' "$c" > "$STUB_LOG.ws-count"
      if [ "$c" -gt "$WORKER_SHOW_FAIL_AFTER" ]; then echo "simulated worker-show failure" >&2; exit 1; fi
    fi
    case "${WORKER_SHOW_MODE:-live-working}" in
      settled-reclaimable)
        printf '{"ok":true,"result":{"dispatch":{"id":"%s","status":"completed","completedAt":"%s","progressUpdatedAt":null},"worker":{"dispatchId":"%s","state":"succeeded","stage":"settled","updatedAt":"%s"},"projection":{"stage":{"worker":"succeeded","dispatch":"completed","detail":"settled","activity":"unknown"},"liveness":{"verdict":"exited","source":"execution_host"},"resource":{"releaseState":"not_requested","terminalState":"reclaimable"},"nextAction":{"kind":"release","argv":["orchestration","worker-release","--dispatch","%s"]}},"terminalResource":{"releaseState":"not_requested"}},"_meta":{"runtimeId":"stub"}}' "$d" "${WORKER_SHOW_AT:-2026-01-01T00:00:00Z}" "$d" "${WORKER_SHOW_AT:-2026-01-01T00:00:00Z}" "$d";;
      settled-released)
        printf '{"ok":true,"result":{"dispatch":{"id":"%s","status":"completed","completedAt":"%s","progressUpdatedAt":null},"worker":{"dispatchId":"%s","state":"succeeded","stage":"settled","updatedAt":"%s"},"projection":{"stage":{"worker":"succeeded","dispatch":"completed","detail":"settled","activity":"unknown"},"liveness":{"verdict":"exited","source":"resource_release"},"resource":{"releaseState":"released","terminalState":"released"},"nextAction":{"kind":"none","argv":[]}},"terminalResource":{"releaseState":"released"}}}' "$d" "${WORKER_SHOW_AT:-2026-01-01T00:00:00Z}" "$d" "${WORKER_SHOW_AT:-2026-01-01T00:00:00Z}";;
      live-working|live-idle)
        act=working; [ "${WORKER_SHOW_MODE:-live-working}" = live-idle ] && act=done
        printf '{"ok":true,"result":{"dispatch":{"id":"%s","status":"dispatched","completedAt":null,"progressUpdatedAt":null},"worker":{"dispatchId":"%s","state":"ready","stage":"input_accepted","updatedAt":"%s"},"projection":{"stage":{"worker":"ready","dispatch":"dispatched","detail":"input_accepted","activity":"%s"},"liveness":{"verdict":"live","source":"execution_host"},"resource":{"releaseState":"not_requested","terminalState":"active"},"nextAction":{"kind":"none","argv":[]}}}}' "$d" "$d" "${WORKER_SHOW_AT:-2026-01-01T00:00:00Z}" "$act";;
      settled-only) echo '{"ok":true,"result":{"stage":"settled"}}';;
      running) echo '{"ok":true,"result":{"stage":"running"}}';;
      *) echo '{"ok":true,"result":{"stage":"running"}}';;
    esac;;
  "orchestration worker-stop")
    shift 2; d=""
    while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
    if [ -n "${WORKER_STOP_FAIL:-}" ] && [ "$d" = "$WORKER_STOP_FAIL" ]; then
      echo '{"ok":false,"error":"stub worker-stop failed"}'; exit 1
    fi
    printf '{"ok":true,"result":{"dispatchId":"%s","state":"stopped","alreadySettled":false,"processAction":"closed_agent_terminal"}}' "$d";;
  "orchestration worker-release")
    shift 2; d=""
    while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
    if [ -n "${WORKER_RELEASE_FAIL:-}" ] && [ "$d" = "$WORKER_RELEASE_FAIL" ]; then
      echo '{"ok":false,"error":"stub worker-release failed"}'; exit 1
    fi
    printf '{"ok":true,"result":{"dispatchId":"%s","state":"released","processAction":"none"}}' "$d";;
esac
exit 0
EOF
chmod +x "$T/stub/"*
export STUB_LOG="$T/log/calls"

# A real checkout with a local bare origin so install and git checks need no network.
git init -q -b main "$T/co"
git -C "$T/co" -c user.email=factory@example.com -c user.name="Software Factory" commit -q --allow-empty -m init
git init -q --bare -b main "$T/origin.git"
git -C "$T/co" remote add origin "$T/origin.git"
git -C "$T/co" push -q origin main

env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/log/init" 2>&1; rc=$?
ok "install exits 0" "[ $rc = 0 ]"
jq '.enabled=true | .models |= with_entries(.value=["stub/a","stub/b"])' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"

# 3. Fresh claim keeps the existing behavior.
rc=0; "$SFT/bin/claimctl.sh" claim ENG-1 > "$T/log/claim-fresh" 2>&1 || rc=$?
ok "claim on a fresh key exits 0" "[ $rc = 0 ]"
ok "fresh claim records attempts 0 and clashRounds 0 as numbers and stage claimed" "jq -e '(.attempts|type)==\"number\" and .attempts==0 and (.clashRounds|type)==\"number\" and .clashRounds==0 and .stage==\"claimed\"' '$(state ENG-1)' >/dev/null"

# 1. set-field stores integers as JSON numbers.
"$SFT/bin/claimctl.sh" set-field ENG-1 attempts 3
ok "set-field stores an integer as a JSON number" "jq -e '(.attempts|type)==\"number\" and .attempts==3' '$(state ENG-1)' >/dev/null"

# 2. set-field keeps strings and booleans typed, and supports null.
"$SFT/bin/claimctl.sh" set-field ENG-1 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-1 botSentAt "2026-12-14T10:00:00Z"
"$SFT/bin/claimctl.sh" set-field ENG-1 flag true
"$SFT/bin/claimctl.sh" set-field ENG-1 note null
ok "set-field keeps a slug and an ISO timestamp as strings" "jq -e '(.reviewRoute|type)==\"string\" and .reviewRoute==\"bot\" and (.botSentAt|type)==\"string\" and .botSentAt==\"2026-12-14T10:00:00Z\"' '$(state ENG-1)' >/dev/null"
ok "set-field keeps true as a boolean" "jq -e '(.flag|type)==\"boolean\" and .flag==true' '$(state ENG-1)' >/dev/null"
ok "set-field stores null as null" "jq -e '.note==null and (has(\"note\"))' '$(state ENG-1)' >/dev/null"
"$SFT/bin/claimctl.sh" set-field ENG-1 sha 0123
ok "set-field keeps a leading-zero digit string as a string" "jq -e '(.sha|type)==\"string\" and .sha==\"0123\"' '$(state ENG-1)' >/dev/null"
"$SFT/bin/claimctl.sh" set-field ENG-1 updatedAt "2026-01-02T03:04:05Z"
"$SFT/bin/claimctl.sh" set-field ENG-1 reviewRoute worker-fallback
ok "set-field reviewRoute on a changed value records reviewRouteAt and leaves updatedAt untouched" "jq -e '.reviewRoute==\"worker-fallback\" and (.reviewRouteAt|type)==\"string\" and (.reviewRouteAt|test(\"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$\")) and .updatedAt==\"2026-01-02T03:04:05Z\"' '$(state ENG-1)' >/dev/null"
"$SFT/bin/claimctl.sh" set-field ENG-1 reviewRouteAt "2000-01-01T00:00:00Z"
"$SFT/bin/claimctl.sh" set-field ENG-1 reviewRoute worker-fallback
ok "set-field reviewRoute with the same value writes no new reviewRouteAt" "jq -e '.reviewRouteAt==\"2000-01-01T00:00:00Z\"' '$(state ENG-1)' >/dev/null"

# 4. claim re-claims a released claim in place, keeping history.
"$SFT/bin/claimctl.sh" claim ENG-2 || exit 1
"$SFT/bin/claimctl.sh" set-field ENG-2 attempts 2
"$SFT/bin/claimctl.sh" set-field ENG-2 startedAt "2026-01-02T03:04:05Z"
"$SFT/bin/claimctl.sh" set-field ENG-2 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-2 dispatchId disp-old
"$SFT/bin/claimctl.sh" set-field ENG-2 heartbeatAt "2026-01-02T03:04:06Z"
"$SFT/bin/claimctl.sh" set-json ENG-2 shortPlan true
"$SFT/bin/claimctl.sh" set-json ENG-2 planKind '"short"'
export WORKER_SHOW_MODE=settled-reclaimable
"$SFT/bin/claimctl.sh" release ENG-2 released
unset WORKER_SHOW_MODE
rc=0; "$SFT/bin/claimctl.sh" claim ENG-2 > "$T/log/claim-released" 2>&1 || rc=$?
ok "claim on a released claim succeeds" "[ $rc = 0 ]"
ok "re-claim sets stage claimed" "jq -e '.stage==\"claimed\"' '$(state ENG-2)' >/dev/null"
ok "re-claim keeps attempts as a number and startedAt" "jq -e '(.attempts|type)==\"number\" and .attempts==2 and .startedAt==\"2026-01-02T03:04:05Z\"' '$(state ENG-2)' >/dev/null"
ok "re-claim keeps issue, owner and repo history" "jq -e '.issue==\"ENG-2\" and .owner==\"factory-lead\" and .repo==\"acme/test-app\"' '$(state ENG-2)' >/dev/null"
ok "re-claim clears releasedAt, dispatchId and heartbeatAt" "jq -e '(has(\"releasedAt\")|not) and (has(\"dispatchId\")|not) and (has(\"heartbeatAt\")|not)' '$(state ENG-2)' >/dev/null"
ok "re-claim clears stale shortPlan and planKind marks" "jq -e '(has(\"shortPlan\")|not) and (has(\"planKind\")|not)' '$(state ENG-2)' >/dev/null"
ok "re-claim releases its claim lock" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-2' ]"
ok "re-claim with an already-stopped worker leaves no staleDispatchIds behind" "jq -e 'has(\"staleDispatchIds\")|not' '$(state ENG-2)' >/dev/null"

# 5. claim re-claims a done claim with the same history-keeping rules.
"$SFT/bin/claimctl.sh" claim ENG-3 || exit 1
"$SFT/bin/claimctl.sh" set-field ENG-3 attempts 1
"$SFT/bin/claimctl.sh" set-field ENG-3 startedAt "2026-02-03T04:05:06Z"
"$SFT/bin/claimctl.sh" set-field ENG-3 dispatchId disp-done
"$SFT/bin/claimctl.sh" set-field ENG-3 heartbeatAt "2026-02-03T04:05:07Z"
export WORKER_SHOW_MODE=settled-reclaimable
"$SFT/bin/claimctl.sh" release ENG-3 'done'
unset WORKER_SHOW_MODE
rc=0; "$SFT/bin/claimctl.sh" claim ENG-3 > "$T/log/claim-done" 2>&1 || rc=$?
ok "claim on a done claim succeeds" "[ $rc = 0 ]"
ok "done re-claim keeps attempts and startedAt and sets stage claimed" "jq -e '.stage==\"claimed\" and (.attempts|type)==\"number\" and .attempts==1 and .startedAt==\"2026-02-03T04:05:06Z\"' '$(state ENG-3)' >/dev/null"
ok "done re-claim clears releasedAt, dispatchId and heartbeatAt" "jq -e '(has(\"releasedAt\")|not) and (has(\"dispatchId\")|not) and (has(\"heartbeatAt\")|not)' '$(state ENG-3)' >/dev/null"

# 6. claim still refuses an active claim and leaves its state untouched.
"$SFT/bin/claimctl.sh" claim ENG-4 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-4 dev
cp "$(state ENG-4)" "$T/eng4-before"
rc=0; "$SFT/bin/claimctl.sh" claim ENG-4 > "$T/log/claim-active" 2>&1 || rc=$?
ok "claim on an active claim exits 1" "[ $rc = 1 ]"
ok "claim on an active claim leaves state.json unchanged" "cmp -s '$(state ENG-4)' '$T/eng4-before'"

# 7. Re-claim is not a wipe: prior stage fields survive.
ok "re-claim keeps a prior stage-specific field" "jq -e '.reviewRoute==\"bot\"' '$(state ENG-2)' >/dev/null"

# 8. Re-claiming an idea-lane claim switches it to the implementation lane.
"$SFT/bin/idea-claim.sh" ENG-5 > "$T/log/idea-claim-released" 2>&1 || exit 1
ok "idea-claim creates a kind idea claim" "jq -e '.kind==\"idea\" and .stage==\"idea-design\"' '$(state ENG-5)' >/dev/null"
"$SFT/bin/claimctl.sh" release ENG-5 released
rc=0; "$SFT/bin/claimctl.sh" claim ENG-5 > "$T/log/claim-idea-released" 2>&1 || rc=$?
ok "claim on a released idea claim succeeds" "[ $rc = 0 ]"
ok "released idea re-claim sets kind impl and stage claimed" "jq -e '.kind==\"impl\" and .stage==\"claimed\"' '$(state ENG-5)' >/dev/null"
ok "released idea re-claim counts in implementation active claims" "'$SFT/bin/claimctl.sh' active | grep -qx ENG-5"
ok "released idea re-claim is not in idea active claims" "! '$SFT/bin/claimctl.sh' active idea | grep -qx ENG-5"

"$SFT/bin/idea-claim.sh" ENG-6 > "$T/log/idea-claim-done" 2>&1 || exit 1
"$SFT/bin/claimctl.sh" release ENG-6 'done'
rc=0; "$SFT/bin/claimctl.sh" claim ENG-6 > "$T/log/claim-idea-done" 2>&1 || rc=$?
ok "claim on a done idea claim succeeds" "[ $rc = 0 ]"
ok "done idea re-claim sets kind impl and stage claimed" "jq -e '.kind==\"impl\" and .stage==\"claimed\"' '$(state ENG-6)' >/dev/null"
ok "done idea re-claim counts in implementation active claims" "'$SFT/bin/claimctl.sh' active | grep -qx ENG-6"

# 9. Release and re-claim clear a stale onHold exemption.
"$SFT/bin/claimctl.sh" claim ENG-7 || exit 1
"$SFT/bin/claimctl.sh" set-field ENG-7 onHold true
"$SFT/bin/claimctl.sh" release ENG-7 released
ok "release clears onHold" "jq -e '.onHold != true' '$(state ENG-7)' >/dev/null"
rc=0; "$SFT/bin/claimctl.sh" claim ENG-7 > "$T/log/claim-onhold-released" 2>&1 || rc=$?
ok "claim on a released onHold claim succeeds" "[ $rc = 0 ]"
ok "re-claim after release has onHold not true" "jq -e '.stage==\"claimed\" and (.onHold != true)' '$(state ENG-7)' >/dev/null"

"$SFT/bin/claimctl.sh" release ENG-7 'done'
jq '.onHold=true' "$(state ENG-7)" > "$T/eng7-held" && mv "$T/eng7-held" "$(state ENG-7)"
rc=0; "$SFT/bin/claimctl.sh" claim ENG-7 > "$T/log/claim-onhold-done" 2>&1 || rc=$?
ok "re-claim of a done onHold claim clears onHold" "jq -e '.stage==\"claimed\" and (.onHold != true)' '$(state ENG-7)' >/dev/null"

# 9b. Release and re-claim clear stale overlap, blocker and recorded wait fields so a later owner hold stays owner.
"$SFT/bin/claimctl.sh" claim ENG-8 || exit 1
"$SFT/bin/claimctl.sh" set-field ENG-8 onHold true
"$SFT/bin/claimctl.sh" set-field ENG-8 overlapPr 19
"$SFT/bin/claimctl.sh" set-field ENG-8 overlapIssue ENG-2
"$SFT/bin/claimctl.sh" set-field ENG-8 blockerIssue ENG-3
"$SFT/bin/claimctl.sh" set-field ENG-8 waitingForPr 144
"$SFT/bin/claimctl.sh" set-field ENG-8 waitingForIssue DEV-271
"$SFT/bin/claimctl.sh" release ENG-8 released
ok "release clears stale overlap, blocker and recorded wait fields" "jq -e '(.onHold != true) and (.overlapPr // null) == null and (.overlapIssue // null) == null and (.blockerIssue // null) == null and (.waitingForPr // null) == null and (.waitingForIssue // null) == null' '$(state ENG-8)' >/dev/null"
jq '.onHold=true | .overlapPr=19 | .overlapIssue="ENG-2" | .blockerIssue="ENG-3" | .waitingForPr=144 | .waitingForIssue="DEV-271"' "$(state ENG-8)" > "$T/eng8-stale" && mv "$T/eng8-stale" "$(state ENG-8)"
rc=0; "$SFT/bin/claimctl.sh" claim ENG-8 > "$T/log/claim-stale-fields" 2>&1 || rc=$?
ok "re-claim clears stale overlap, blocker and recorded wait fields" "[ $rc = 0 ] && jq -e '(.overlapPr // null) == null and (.overlapIssue // null) == null and (.blockerIssue // null) == null and (.waitingForPr // null) == null and (.waitingForIssue // null) == null' '$(state ENG-8)' >/dev/null"
"$SFT/bin/claimctl.sh" set-field ENG-8 onHold true
hk=$(env FACTORY_READONLY=1 bash -c '. "$1/bin/lib.sh"; hold_kind "$2"' _ "$SFT" "$(state ENG-8)")
ok "a new hold after re-claim is classified as an owner hold" "[ \"$hk\" = owner ]"

# 9c. Setting onHold true starts a fresh hold: a stale overlapPr, overlapIssue, blockerIssue,
# waitingForPr or waitingForIssue left by a direct onHold false (not a release or a re-claim) does not
# survive it, so a later owner hold is never misread as an overlap, blocker or recorded wait hold.
# Clearing onHold resumes the claim, so it deletes waitingForPr and waitingForIssue at once.
"$SFT/bin/claimctl.sh" claim ENG-9 || exit 1
"$SFT/bin/claimctl.sh" set-field ENG-9 onHold true
"$SFT/bin/claimctl.sh" set-field ENG-9 overlapPr 30
"$SFT/bin/claimctl.sh" set-field ENG-9 overlapIssue ENG-2
"$SFT/bin/claimctl.sh" set-field ENG-9 blockerIssue ENG-3
"$SFT/bin/claimctl.sh" set-field ENG-9 waitingForPr 144
"$SFT/bin/claimctl.sh" set-field ENG-9 waitingForIssue DEV-272
"$SFT/bin/claimctl.sh" set-field ENG-9 onHold false
ok "a direct onHold false clears recorded wait fields and leaves overlap and blocker fields stale" "jq -e '.overlapPr==30 and .overlapIssue==\"ENG-2\" and .blockerIssue==\"ENG-3\" and (.waitingForPr // null)==null and (.waitingForIssue // null)==null' '$(state ENG-9)' >/dev/null"
"$SFT/bin/claimctl.sh" set-field ENG-9 onHold true
ok "setting onHold true again clears the stale fields before the new hold starts" "jq -e '(.overlapPr // null) == null and (.overlapIssue // null) == null and (.blockerIssue // null) == null and (.waitingForPr // null) == null and (.waitingForIssue // null) == null and .onHold==true' '$(state ENG-9)' >/dev/null"
hk9=$(env FACTORY_READONLY=1 bash -c '. "$1/bin/lib.sh"; hold_kind "$2"' _ "$SFT" "$(state ENG-9)")
ok "the new hold is classified as an owner hold, not an overlap, blocker or recorded wait hold" "[ \"$hk9\" = owner ]"

# 9d. hold_kind and hold_label read the recorded wait fields, and an overlap field wins over a record.
"$SFT/bin/claimctl.sh" claim ENG-10 || exit 1
"$SFT/bin/claimctl.sh" set-field ENG-10 onHold true
"$SFT/bin/claimctl.sh" set-field ENG-10 waitingForPr 144
hk10=$(env FACTORY_READONLY=1 bash -c '. "$1/bin/lib.sh"; hold_kind "$2"' _ "$SFT" "$(state ENG-10)")
hl10=$(env FACTORY_READONLY=1 bash -c '. "$1/bin/lib.sh"; hold_label "$2"' _ "$SFT" "$(state ENG-10)")
ok "hold_kind returns waiting-pr for waitingForPr and hold_label names PR 144" "[ \"$hk10\" = waiting-pr ] && [ \"$hl10\" = 'PR 144' ]"
"$SFT/bin/claimctl.sh" set-field ENG-10 waitingForPr null
"$SFT/bin/claimctl.sh" set-field ENG-10 waitingForIssue DEV-271
hk10i=$(env FACTORY_READONLY=1 bash -c '. "$1/bin/lib.sh"; hold_kind "$2"' _ "$SFT" "$(state ENG-10)")
hl10i=$(env FACTORY_READONLY=1 bash -c '. "$1/bin/lib.sh"; hold_label "$2"' _ "$SFT" "$(state ENG-10)")
ok "hold_kind returns waiting-issue for waitingForIssue and hold_label names DEV-271" "[ \"$hk10i\" = waiting-issue ] && [ \"$hl10i\" = DEV-271 ]"
"$SFT/bin/claimctl.sh" set-field ENG-10 overlapPr 19
hk10o=$(env FACTORY_READONLY=1 bash -c '. "$1/bin/lib.sh"; hold_kind "$2"' _ "$SFT" "$(state ENG-10)")
hl10o=$(env FACTORY_READONLY=1 bash -c '. "$1/bin/lib.sh"; hold_label "$2"' _ "$SFT" "$(state ENG-10)")
ok "hold_kind still returns overlap-pr when both an overlap field and a recorded wait are set" "[ \"$hk10o\" = overlap-pr ] && [ \"$hl10o\" = 'PR 19' ]"

# 10. Per-ticket claim lock subcommands: acquire, refuse while held, unlock.
rc=0; "$SFT/bin/claimctl.sh" lock ENG-7 || rc=$?
ok "claimctl.sh lock exits 0 on a free claim" "[ $rc = 0 ] && [ -d '$SFT/state/locks/claim-test-app-ENG-7' ]"
rc=0; "$SFT/bin/claimctl.sh" lock ENG-7 || rc=$?
ok "claimctl.sh lock exits 1 while the claim lock is held" "[ $rc = 1 ]"
rc=0; "$SFT/bin/claimctl.sh" unlock ENG-7 || rc=$?
ok "claimctl.sh unlock releases the claim lock" "[ $rc = 0 ] && [ ! -d '$SFT/state/locks/claim-test-app-ENG-7' ]"
rc=0; "$SFT/bin/claimctl.sh" lock ENG-7 || rc=$?
ok "claimctl.sh lock can be acquired again after unlock" "[ $rc = 0 ]"
"$SFT/bin/claimctl.sh" unlock ENG-7

# 10b. On current Linux a system mkdir can exit 0 for two processes creating one directory.
# With a stub mkdir that always exits 0, the exclusive token file still lets only one win,
# for both lock.sh and claimctl.sh claim, and the loser removes nothing.
REAL_MKDIR="$(command -v mkdir)"
mkdir -p "$T/mkdir-stub"
cat > "$T/mkdir-stub/mkdir" <<EOS
#!/bin/bash
"$REAL_MKDIR" "\$@" 2>/dev/null || true
exit 0
EOS
chmod +x "$T/mkdir-stub/mkdir"
OLDPATH="$PATH"
export PATH="$T/mkdir-stub:$PATH"
"$SFT/bin/lock.sh" release spurious-mkdir-lock >/dev/null 2>&1 || true
rc1=0; "$SFT/bin/lock.sh" acquire spurious-mkdir-lock owner-one 90 || rc1=$?
rc2=0; "$SFT/bin/lock.sh" acquire spurious-mkdir-lock owner-two 90 || rc2=$?
ok "two lock.sh acquires with a mkdir that always exits 0: only the first wins" "[ $rc1 = 0 ] && [ $rc2 = 1 ]"
ok "the losing lock.sh acquire leaves the first owner and token in place" "[ \"\$(jq -r .owner '$SFT/state/locks/spurious-mkdir-lock/owner.json')\" = owner-one ] && [ -f '$SFT/state/locks/spurious-mkdir-lock/token' ]"
"$SFT/bin/lock.sh" release spurious-mkdir-lock owner-one
rm -rf "$SFT/state/claims/test-app/ENG-50"
rc1=0; "$SFT/bin/claimctl.sh" claim ENG-50 > "$T/log/claim-stub-1" 2>&1 || rc1=$?
rc2=0; "$SFT/bin/claimctl.sh" claim ENG-50 > "$T/log/claim-stub-2" 2>&1 || rc2=$?
ok "two claimctl.sh claim calls with a mkdir that always exits 0: only the first wins" "[ $rc1 = 0 ] && [ $rc2 = 1 ]"
ok "the winning claim is active with its token present and its claim lock released" "jq -e '.stage==\"claimed\"' '$(state ENG-50)' >/dev/null && [ -f '$SFT/state/claims/test-app/ENG-50/token' ] && [ ! -d '$SFT/state/locks/claim-test-app-ENG-50' ]"
export PATH="$OLDPATH"
rm -rf "$SFT/state/claims/test-app/ENG-50"

# 11. DEV-544: held claims do not count as active; active --summary and held report the split.
fresh_claims() { rm -rf "$SFT/state/claims/test-app"; mkdir -p "$SFT/state/claims/test-app"; }
mk_claim() { # KEY STAGE [ONHOLD]
  mkdir -p "$SFT/state/claims/test-app/$1"
  if [ "${3:-}" = true ]; then
    printf '{"issue":"%s","repo":"acme/test-app","stage":"%s","onHold":true}\n' "$1" "$2" > "$(state "$1")"
  else
    printf '{"issue":"%s","repo":"acme/test-app","stage":"%s"}\n' "$1" "$2" > "$(state "$1")"
  fi
}
fresh_claims
mk_claim ENG-11 dev true
mk_claim ENG-12 dev
mk_claim ENG-13 claimed
ok "active still lists a held claim" "'$SFT/bin/claimctl.sh' active | grep -qx ENG-11"
ok "held lists only the held claim" "[ \"\$('$SFT/bin/claimctl.sh' held)\" = ENG-11 ]"
ok "active --summary prints 2 active, 1 held" "[ \"\$('$SFT/bin/claimctl.sh' active --summary)\" = '2 active, 1 held' ]"
ok "active all --summary accepts the filter and the flag together" "[ \"\$('$SFT/bin/claimctl.sh' active all --summary)\" = '2 active, 1 held' ]"

fresh_claims
mk_claim ENG-14 dev true
ok "one held claim alone is 0 active, 1 held" "[ \"\$('$SFT/bin/claimctl.sh' active --summary)\" = '0 active, 1 held' ]"
"$SFT/bin/claimctl.sh" set-field ENG-14 onHold false
ok "clearing onHold moves the claim back into the active count at once" "[ \"\$('$SFT/bin/claimctl.sh' active --summary)\" = '1 active, 0 held' ]"
"$SFT/bin/claimctl.sh" set-field ENG-14 onHold true
ok "held lists the claim while it is parked" "[ \"\$('$SFT/bin/claimctl.sh' held)\" = ENG-14 ]"

fresh_claims
mk_claim ENG-15 "done" true
mk_claim ENG-16 released true
ok "done and released claims are in neither count, held or not" "[ \"\$('$SFT/bin/claimctl.sh' active --summary)\" = '0 active, 0 held' ]"
ok "held with no held claim prints nothing and exits 0" "out=\$('$SFT/bin/claimctl.sh' held); rc=\$?; [ -z \"\$out\" ] && [ \$rc = 0 ]"

# 12. DEV-544: with two repositories and FACTORY_PROJECT unset, active --summary
# aggregates every repository into one global line; setting it keeps one project.
env PROJECT_NAME="Second App" GITHUB_REPO=acme/second-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^build' "$D/setup/init.sh" add-repo </dev/null > "$T/log/add-repo" 2>&1 || { cat "$T/log/add-repo"; exit 1; }
mk_repo_claim() { # SLUG KEY STAGE [ONHOLD]
  mkdir -p "$SFT/state/claims/$1/$2"
  if [ "${4:-}" = true ]; then
    printf '{"issue":"%s","repo":"acme/%s","stage":"%s","onHold":true}\n' "$2" "$1" "$3" > "$SFT/state/claims/$1/$2/state.json"
  else
    printf '{"issue":"%s","repo":"acme/%s","stage":"%s"}\n' "$2" "$1" "$3" > "$SFT/state/claims/$1/$2/state.json"
  fi
}
fresh_both() { rm -rf "$SFT/state/claims/test-app" "$SFT/state/claims/second-app"; mkdir -p "$SFT/state/claims/test-app" "$SFT/state/claims/second-app"; }

fresh_both
mk_repo_claim test-app ENG-21 dev
mk_repo_claim second-app ENG-22 claimed
ok "two repositories with one running claim each print one global summary" "[ \"\$(FACTORY_PROJECT='' '$SFT/bin/claimctl.sh' active --summary)\" = '2 active, 0 held' ]"
ok "FACTORY_PROJECT set keeps the per-project summary for Test App" "[ \"\$(FACTORY_PROJECT='Test App' '$SFT/bin/claimctl.sh' active --summary)\" = '1 active, 0 held' ]"
ok "FACTORY_PROJECT set keeps the per-project summary for Second App" "[ \"\$(FACTORY_PROJECT='Second App' '$SFT/bin/claimctl.sh' active --summary)\" = '1 active, 0 held' ]"
mk_repo_claim second-app ENG-23 spec true
ok "global summary sums held claims across repositories" "[ \"\$(FACTORY_PROJECT='' '$SFT/bin/claimctl.sh' active --summary)\" = '2 active, 1 held' ]"
ok "per-project summary keeps that project's held count" "[ \"\$(FACTORY_PROJECT='Second App' '$SFT/bin/claimctl.sh' active --summary)\" = '1 active, 1 held' ]"
ok "plain active output still lists claims from both repositories" "out=\$(FACTORY_PROJECT='' '$SFT/bin/claimctl.sh' active); printf '%s\n' \"\$out\" | grep -qx ENG-21 && printf '%s\n' \"\$out\" | grep -qx ENG-22 && printf '%s\n' \"\$out\" | grep -qx ENG-23"

# 13. DEV-571: release releases the open terminal of a settled worker once and records it.
CC() { FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" "$@"; }
# Validate the live-worker fixture output before relying on the live-worker guard assertions below,
# so malformed fixture JSON fails the suite instead of silently taking the unreadable-status path.
live_fixture_ok() { # MODE ACTIVITY
  local out
  out=$(WORKER_SHOW_MODE="$1" "$T/stub/orca" orchestration worker-show --dispatch d --json --full) || return 1
  printf '%s' "$out" | jq -e --arg a "$2" '.ok == true and .result.worker.state == "ready" and .result.projection.liveness.verdict == "live" and .result.projection.stage.activity == $a' >/dev/null
}
ok "live-working fixture emits valid JSON for a recognized live working worker" "live_fixture_ok live-working working"
ok "live-idle fixture emits valid JSON for a recognized live idle worker" "live_fixture_ok live-idle done"
export WORKER_SHOW_MODE=settled-reclaimable
CC claim ENG-31 || exit 1
CC set-field ENG-31 dispatchId disp-31
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
CC release ENG-31 released
ok "release releases the recorded settled worker terminal" "grep -q '^orca orchestration worker-release --dispatch disp-31 ' '$STUB_LOG' && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG'"
ok "release records stoppedDispatchId on the released claim" "jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-31\"' '$(state ENG-31)' >/dev/null"
ok "release logs one stopped worker line" "grep -q 'stopped worker disp-31 (claim released (released))' '$SFT/logs/factory.jsonl'"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
CC release ENG-31 released
ok "a second release makes no further worker call" "! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"
ok "a second release keeps stoppedDispatchId" "jq -e '.stoppedDispatchId==\"disp-31\"' '$(state ENG-31)' >/dev/null"
ok "a second release logs nothing more" "[ ! -s '$SFT/logs/factory.jsonl' ]"

# 13b. A released terminal is already closed: release records it without calling Orca.
export WORKER_SHOW_MODE=settled-released
CC claim ENG-41 || exit 1
CC set-field ENG-41 dispatchId disp-41
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
CC release ENG-41 released
ok "release records an already-released settled worker without a worker call" "! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.stage==\"released\" and .stoppedDispatchId==\"disp-41\"' '$(state ENG-41)' >/dev/null"

# 13c. An unreported live worker stays alone on release and keeps its dispatch reference.
export WORKER_SHOW_MODE=live-working
CC claim ENG-42 || exit 1
CC set-field ENG-42 dispatchId disp-42
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
CC release ENG-42 released
ok "release leaves an unreported live worker alone" "! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.stage==\"released\" and .dispatchId==\"disp-42\" and (has(\"stoppedDispatchId\")|not)' '$(state ENG-42)' >/dev/null"
ok "leaving an unreported worker alone logs no warning" "! grep -q 'WARNING' '$SFT/logs/factory.jsonl'"

# 14. DEV-571: set-stage releases the previous settled dispatch when it changes.
export WORKER_SHOW_MODE=settled-reclaimable
CC claim ENG-32 || exit 1
CC set-field ENG-32 dispatchId disp-1
: > "$STUB_LOG"
CC set-stage ENG-32 dev disp-2
ok "set-stage with a new dispatch releases the previous settled worker" "grep -q '^orca orchestration worker-release --dispatch disp-1 ' '$STUB_LOG' && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG'"
ok "set-stage records the new dispatch and its stage and clears the stopped fields" "jq -e '.stage==\"dev\" and .dispatchId==\"disp-2\" and .dispatchStage==\"dev\" and (has(\"stoppedDispatchId\")|not) and (has(\"workerStoppedAt\")|not)' '$(state ENG-32)' >/dev/null"
: > "$STUB_LOG"
CC set-stage ENG-32 qa disp-2
ok "set-stage with the same dispatch makes no worker call" "! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"
ok "set-stage with the same dispatch keeps the dispatch and the stage it was started for" "jq -e '.stage==\"qa\" and .dispatchId==\"disp-2\" and .dispatchStage==\"dev\"' '$(state ENG-32)' >/dev/null"
CC claim ENG-33 || exit 1
CC set-stage ENG-33 dev
: > "$STUB_LOG"
CC set-stage ENG-33 qa
ok "set-stage on a claim with no dispatch makes no worker call" "! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"

# 14b. A live unreported worker moved past its stage stays alone and is kept for the idle sweep.
export WORKER_SHOW_MODE=live-working
CC claim ENG-43 || exit 1
CC set-field ENG-43 dispatchId disp-43
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
CC set-stage ENG-43 dev disp-44
ok "set-stage leaves an unreported live worker alone" "! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"
ok "set-stage keeps the unreported old dispatch in staleDispatchIds for the idle sweep" "jq -e '.stage==\"dev\" and .dispatchId==\"disp-44\" and .dispatchStage==\"dev\" and .staleDispatchIds==[\"disp-43\"] and (has(\"stoppedDispatchId\")|not)' '$(state ENG-43)' >/dev/null"
ok "leaving an unreported worker alone logs no warning" "! grep -q 'WARNING' '$SFT/logs/factory.jsonl'"

# 15. DEV-571: set-stage with no new dispatch keeps the old dispatchId, its stop record and old stage.
export WORKER_SHOW_MODE=settled-reclaimable
CC claim ENG-34 || exit 1
CC set-field ENG-34 dispatchId disp-4
: > "$STUB_LOG"
CC set-stage ENG-34 dev
ok "set-stage with no new dispatch releases the recorded settled worker" "grep -q '^orca orchestration worker-release --dispatch disp-4 ' '$STUB_LOG'"
ok "set-stage with no new dispatch keeps dispatchId, its stage and records the stop" "jq -e '.stage==\"dev\" and .dispatchStage==\"claimed\" and .dispatchId==\"disp-4\" and .stoppedDispatchId==\"disp-4\"' '$(state ENG-34)' >/dev/null"
: > "$STUB_LOG"
CC set-stage ENG-34 qa
ok "set-stage with no new dispatch and an already-stopped worker makes no call again" "! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG'"

# 15b. set-stage with no new dispatch leaves an unreported worker alone and records the old stage.
export WORKER_SHOW_MODE=live-working
CC claim ENG-49 || exit 1
CC set-field ENG-49 dispatchId disp-49
: > "$STUB_LOG"
CC set-stage ENG-49 dev
ok "set-stage with no new dispatch leaves an unreported live worker alone" "! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.stage==\"dev\" and .dispatchStage==\"claimed\" and .dispatchId==\"disp-49\" and (has(\"stoppedDispatchId\")|not)' '$(state ENG-49)' >/dev/null"

# 16. DEV-571: a failed release of a settled worker during a stage change is kept for retry.
export WORKER_SHOW_MODE=settled-reclaimable
CC claim ENG-35 || exit 1
CC set-field ENG-35 dispatchId disp-5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
export WORKER_RELEASE_FAIL=disp-5
CC set-stage ENG-35 dev disp-6
unset WORKER_RELEASE_FAIL
ok "a failed release during a stage change still advances the stage and the new dispatch" "jq -e '.stage==\"dev\" and .dispatchId==\"disp-6\" and .dispatchStage==\"dev\"' '$(state ENG-35)' >/dev/null"
ok "a failed release during a stage change keeps the old dispatch in staleDispatchIds for retry" "jq -e '.staleDispatchIds==[\"disp-5\"] and (has(\"stoppedDispatchId\")|not)' '$(state ENG-35)' >/dev/null"
ok "a failed release logs a warning" "grep -q 'WARNING: worker stop failed for disp-5' '$SFT/logs/factory.jsonl'"

# 17. DEV-571: two consecutive failed releases (A -> B -> C) keep every stranded dispatch.
CC claim ENG-36 || exit 1
CC set-field ENG-36 dispatchId disp-A
: > "$STUB_LOG"
export WORKER_RELEASE_FAIL=disp-A
CC set-stage ENG-36 dev disp-B
unset WORKER_RELEASE_FAIL
export WORKER_RELEASE_FAIL=disp-B
CC set-stage ENG-36 qa disp-C
unset WORKER_RELEASE_FAIL
ok "two consecutive failed releases still advance the claim through B to C" "jq -e '.stage==\"qa\" and .dispatchId==\"disp-C\"' '$(state ENG-36)' >/dev/null"
ok "two consecutive failed releases keep both stranded dispatches, not only the latest" "jq -e '(.staleDispatchIds|sort)==[\"disp-A\",\"disp-B\"]' '$(state ENG-36)' >/dev/null"

# 18. DEV-571: a legacy single-value staleDispatchId on disk is migrated into the array, not dropped.
CC claim ENG-38 || exit 1
CC set-field ENG-38 dispatchId disp-X
jq '.staleDispatchId="disp-legacy"' "$(state ENG-38)" > "$T/eng38.tmp" && mv "$T/eng38.tmp" "$(state ENG-38)"
: > "$STUB_LOG"
export WORKER_RELEASE_FAIL=disp-X
CC set-stage ENG-38 dev disp-Y
unset WORKER_RELEASE_FAIL
ok "a legacy staleDispatchId field is migrated into staleDispatchIds alongside a new stranded dispatch" "jq -e '(.staleDispatchIds|sort)==[\"disp-X\",\"disp-legacy\"] and (has(\"staleDispatchId\")|not)' '$(state ENG-38)' >/dev/null"

# 19. DEV-571: reclaiming a released claim whose worker never confirmed closed keeps it for retry.
CC claim ENG-37 || exit 1
CC set-field ENG-37 dispatchId disp-37
: > "$STUB_LOG"
export WORKER_RELEASE_FAIL=disp-37
CC release ENG-37 released
unset WORKER_RELEASE_FAIL
CC claim ENG-37 || exit 1
ok "reclaiming a released claim with an unclosed worker moves it into staleDispatchIds instead of dropping it" "jq -e '.staleDispatchIds==[\"disp-37\"] and (has(\"dispatchId\")|not) and (has(\"dispatchStage\")|not)' '$(state ENG-37)' >/dev/null"

# 20. DEV-571: reclaiming a claim that only carries a legacy staleDispatchId scalar migrates it too.
export WORKER_SHOW_MODE=live-working
CC claim ENG-39 || exit 1
jq '.staleDispatchId="disp-legacy2"' "$(state ENG-39)" > "$T/eng39.tmp" && mv "$T/eng39.tmp" "$(state ENG-39)"
CC release ENG-39 released
CC claim ENG-39 || exit 1
ok "reclaim migrates a legacy staleDispatchId scalar into staleDispatchIds" "jq -e '.staleDispatchIds==[\"disp-legacy2\"] and (has(\"staleDispatchId\")|not)' '$(state ENG-39)' >/dev/null"

# 21. DEV-571: a failed release while the settled worker still holds a reclaimable terminal is not success.
export WORKER_SHOW_MODE=settled-reclaimable
CC claim ENG-40 || exit 1
CC set-field ENG-40 dispatchId disp-40
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
export WORKER_RELEASE_FAIL=disp-40
CC set-stage ENG-40 dev disp-41
unset WORKER_RELEASE_FAIL
ok "a failed release for a still-settled reclaimable worker records no stop and stashes it for retry" "jq -e '.stage==\"dev\" and .dispatchId==\"disp-41\" and (has(\"stoppedDispatchId\")|not) and .staleDispatchIds==[\"disp-40\"]' '$(state ENG-40)' >/dev/null && grep -q 'WARNING: worker stop failed for disp-40' '$SFT/logs/factory.jsonl'"

# 21b. A settled worker whose terminal is already released needs no Orca call and stashes nothing.
export WORKER_SHOW_MODE=settled-released
CC claim ENG-45 || exit 1
CC set-field ENG-45 dispatchId disp-45
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
CC set-stage ENG-45 dev disp-46
ok "an already-released settled worker is recorded stopped without an Orca worker call" "! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.stage==\"dev\" and .dispatchId==\"disp-46\" and (has(\"staleDispatchIds\")|not) and (has(\"staleDispatchId\")|not)' '$(state ENG-45)' >/dev/null && grep -q 'stopped worker disp-45 ' '$SFT/logs/factory.jsonl'"

# 21c. A failed release on release keeps the released claim's dispatch reference for the idle sweep.
export WORKER_SHOW_MODE=settled-reclaimable
CC claim ENG-47 || exit 1
CC set-field ENG-47 dispatchId disp-47
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
export WORKER_RELEASE_FAIL=disp-47
CC release ENG-47 released
unset WORKER_RELEASE_FAIL
ok "a failed release records no stop and keeps dispatchId on the released claim" "jq -e '.stage==\"released\" and .dispatchId==\"disp-47\" and (has(\"stoppedDispatchId\")|not)' '$(state ENG-47)' >/dev/null && grep -q 'WARNING: worker stop failed for disp-47' '$SFT/logs/factory.jsonl'"

# 21d. Plain release (no ALLOW_LIVE) keeps its fail-closed behavior when a refreshed status is unreadable.
export WORKER_SHOW_MODE=settled-reclaimable
CC claim ENG-48 || exit 1
CC set-field ENG-48 dispatchId disp-48
rm -f "$STUB_LOG.ws-count"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
export WORKER_SHOW_FAIL_AFTER=1
CC release ENG-48 released
unset WORKER_SHOW_FAIL_AFTER
ok "plain release with an unreadable refreshed status makes no worker call and records no stop" "! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && jq -e '.stage==\"released\" and .dispatchId==\"disp-48\" and (has(\"stoppedDispatchId\")|not)' '$(state ENG-48)' >/dev/null && grep -q 'WARNING: worker stop failed for disp-48' '$SFT/logs/factory.jsonl'"
unset WORKER_SHOW_MODE
# 13. The factory release reason marker survives release only until a re-claim, set-stage or plain release.
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" claim ENG-30 || exit 1
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" release ENG-30 released "stage dev made no progress"
ok "release with a factory reason records the factoryReleaseReason marker" "jq -e '.factoryReleaseReason==\"stage dev made no progress\"' '$(state ENG-30)' >/dev/null"
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" claim ENG-30 || exit 1
ok "re-claim clears the factoryReleaseReason marker" "jq -e '(.factoryReleaseReason // \"\") == \"\"' '$(state ENG-30)' >/dev/null"
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" release ENG-30 released "stage review stalled"
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" set-stage ENG-30 review
ok "set-stage clears the factoryReleaseReason marker" "jq -e '(.factoryReleaseReason // \"\") == \"\"' '$(state ENG-30)' >/dev/null"
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" release ENG-30 released "stage review stalled"
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" release ENG-30 released
ok "a plain release clears the factoryReleaseReason marker" "jq -e '(.factoryReleaseReason // \"\") == \"\"' '$(state ENG-30)' >/dev/null"

echo "--- DEV-588: claim obeys the intake pause"
fresh_claims
rc=0; "$SFT/bin/intake-pause.sh" set suite-owner "maintenance window" 60 >/dev/null 2>&1 || rc=$?
ok "intake-pause set exits 0" "[ $rc = 0 ]"
rc=0; CC claim ENG-51 > "$T/log/claim-paused" 2>&1 || rc=$?
ok "claim is refused while a pause is live" "[ $rc = 1 ] && grep -q 'claim ENG-51 refused: intake is paused by suite-owner until' '$T/log/claim-paused' && grep -q '(maintenance window)' '$T/log/claim-paused'"
ok "the refused claim creates no claim directory" "[ ! -d '$SFT/state/claims/test-app/ENG-51' ]"
"$SFT/bin/intake-pause.sh" clear suite-owner
rc=0; CC claim ENG-51 > "$T/log/claim-after-clear" 2>&1 || rc=$?
ok "claim succeeds after the pause is cleared" "[ $rc = 0 ] && jq -e '.stage==\"claimed\"' '$(state ENG-51)' >/dev/null"
fresh_claims
past=$(utc_ago 5 M)
printf '{"owner":"suite-owner","reason":"expired","setAt":"%s","expiresAt":"%s"}\n' "$past" "$past" > "$SFT/state/intake-pause.json"
rc=0; CC claim ENG-52 > "$T/log/claim-expired" 2>&1 || rc=$?
ok "claim succeeds once a pause has expired and clears it" "[ $rc = 0 ] && [ ! -e '$SFT/state/intake-pause.json' ] && jq -e '.stage==\"claimed\"' '$(state ENG-52)' >/dev/null"
fresh_claims
rm -f "$SFT/state/intake-pause.json"; mkdir "$SFT/state/intake-pause.json"
rc=0; CC claim ENG-54 > "$T/log/claim-pause-unreadable" 2>&1 || rc=$?
ok "claim is refused when the pause state cannot be read" "[ $rc = 1 ] && grep -q 'claim ENG-54 refused: cannot read intake pause state' '$T/log/claim-pause-unreadable'"
ok "the unreadable pause refusal creates no claim directory" "[ ! -d '$SFT/state/claims/test-app/ENG-54' ]"
rmdir "$SFT/state/intake-pause.json"
fresh_claims
future=$(epoch_to_iso $(( $(date -u +%s) + 3600 )))
rc=0; env FACTORY_PROJECT="Test App" STUB_PAUSE_FILE="$SFT/state/intake-pause.json" STUB_PAUSE_JSON="{\"owner\":\"racer\",\"reason\":\"late pause\",\"setAt\":\"$future\",\"expiresAt\":\"$future\"}" "$SFT/bin/claimctl.sh" claim ENG-53 > "$T/log/claim-race" 2>&1 || rc=$?
ok "claim refuses when a pause appears during the blocker read" "[ $rc = 1 ] && grep -q 'claim ENG-53 refused: intake is paused by racer' '$T/log/claim-race'"
ok "the late pause claim creates no claim directory" "[ ! -d '$SFT/state/claims/test-app/ENG-53' ]"
rm -f "$SFT/state/intake-pause.json"
fresh_claims
echo "--- 14: a re-claim resets attempts and clears the owner ask fields when the claim had been left with the owner"
export FACTORY_PROJECT="Test App"
for sig in ownerAskedAt ownerAskLabelPending factoryReleaseReason; do
  case "$sig" in
    ownerAskedAt) K=ENG-50;;
    ownerAskLabelPending) K=ENG-51;;
    factoryReleaseReason) K=ENG-52;;
  esac
  "$SFT/bin/claimctl.sh" claim "$K" || exit 1
  "$SFT/bin/claimctl.sh" set-field "$K" attempts 3
  "$SFT/bin/claimctl.sh" set-field "$K" clashRounds 2
  "$SFT/bin/claimctl.sh" set-field "$K" clashCountedHead "oldhead"
  "$SFT/bin/claimctl.sh" set-field "$K" lastFixRoundKind clash
  "$SFT/bin/claimctl.sh" set-field "$K" lastFixRoundDispatch old-dispatch
  "$SFT/bin/claimctl.sh" set-field "$K" ownerAskedAt "2026-01-02T03:04:05Z"
  "$SFT/bin/claimctl.sh" set-field "$K" ownerAskBlocker "1 unresolved review thread(s)"
  "$SFT/bin/claimctl.sh" set-field "$K" ownerAskLabelPending true
  "$SFT/bin/claimctl.sh" set-field "$K" ownerAskCommentPending true
  case "$sig" in
    ownerAskedAt) ;;
    ownerAskLabelPending) "$SFT/bin/claimctl.sh" set-field "$K" ownerAskedAt null; "$SFT/bin/claimctl.sh" set-field "$K" ownerAskLabelPending false;;
    factoryReleaseReason) "$SFT/bin/claimctl.sh" set-field "$K" ownerAskedAt null;;
  esac
  "$SFT/bin/claimctl.sh" release "$K" released
  if [ "$sig" = factoryReleaseReason ]; then "$SFT/bin/claimctl.sh" set-field "$K" factoryReleaseReason "stage review made no progress"; fi
  rc=0; "$SFT/bin/claimctl.sh" claim "$K" > "$T/log/claim-$K" 2>&1 || rc=$?
  ok "re-claim with $sig exits 0 and resets attempts, clashRounds and clashCountedHead to 0" "[ $rc = 0 ] && jq -e '.stage==\"claimed\" and .attempts==0 and .clashRounds==0 and (has(\"clashCountedHead\")|not)' '$(state "$K")' >/dev/null"
  ok "re-claim with $sig clears the last fix round record" "jq -e '(has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$(state "$K")' >/dev/null"
  ok "re-claim with $sig clears the four ownerAsk fields" "jq -e '(has(\"ownerAskedAt\")|not) and (has(\"ownerAskBlocker\")|not) and (has(\"ownerAskLabelPending\")|not) and (has(\"ownerAskCommentPending\")|not)' '$(state "$K")' >/dev/null"
done

"$SFT/bin/claimctl.sh" claim ENG-53 || exit 1
"$SFT/bin/claimctl.sh" set-field ENG-53 attempts 3
"$SFT/bin/claimctl.sh" set-field ENG-53 clashRounds 4
"$SFT/bin/claimctl.sh" set-field ENG-53 ownerAskedAt "2026-01-02T03:04:05Z"
mkdir -p "$SFT/state/claims/test-app/ENG-53/pending-updates"
printf '{"attemptsDelta":1,"set":{"staleReviewPending":true,"pendingChangesRequested":"tok-old"}}\n' > "$SFT/state/claims/test-app/ENG-53/pending-updates/update-old.json"
"$SFT/bin/claimctl.sh" release ENG-53 released
rc=0; "$SFT/bin/claimctl.sh" claim ENG-53 > "$T/log/claim-ENG-53" 2>&1 || rc=$?
ok "a resetting re-claim folds the pending-updates journal before resetting attempts" "[ $rc = 0 ] && jq -e '.attempts==0 and .clashRounds==0 and .staleReviewPending==true and .pendingChangesRequested==\"tok-old\"' '$(state ENG-53)' >/dev/null"
ok "a resetting re-claim removes the folded pending-updates journal" "[ ! -d '$SFT/state/claims/test-app/ENG-53/pending-updates' ]"

"$SFT/bin/claimctl.sh" claim ENG-54 || exit 1
"$SFT/bin/claimctl.sh" set-field ENG-54 attempts 2
"$SFT/bin/claimctl.sh" release ENG-54 released
rc=0; "$SFT/bin/claimctl.sh" claim ENG-54 > "$T/log/claim-ENG-54" 2>&1 || rc=$?
ok "a re-claim with none of the owner signals keeps attempts" "[ $rc = 0 ] && jq -e '.attempts==2' '$(state ENG-54)' >/dev/null"
ok "a re-claim with none of the owner signals still clears the ownerAsk fields" "jq -e '(has(\"ownerAskedAt\")|not) and (has(\"ownerAskBlocker\")|not) and (has(\"ownerAskLabelPending\")|not) and (has(\"ownerAskCommentPending\")|not)' '$(state ENG-54)' >/dev/null"

# 15. DEV-600: Re-claim clears the pending ticket factory label removal record and keeps the pull request one;
# set-stage and release keep both so a failed pull request label removal is not lost when the same PR is reused.
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" claim ENG-31 || exit 1
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" set-field ENG-31 factoryLabelRemovalTicketPending true
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" set-field ENG-31 factoryLabelRemovalPrPending true
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" set-field ENG-31 factoryLabelRemovalPr 5
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" set-stage ENG-31 review
ok "set-stage keeps the pending factory label removal records" "jq -e '.factoryLabelRemovalTicketPending==true and .factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==5' '$(state ENG-31)' >/dev/null"
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" release ENG-31 released "stage review stalled"
ok "release keeps the pending factory label removal records" "jq -e '.factoryLabelRemovalTicketPending==true and .factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==5' '$(state ENG-31)' >/dev/null"
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" claim ENG-31 || exit 1
ok "re-claim clears the pending ticket factory label removal record" "jq -e '(has(\"factoryLabelRemovalTicketPending\")|not)' '$(state ENG-31)' >/dev/null"
ok "re-claim keeps the pending pull request factory label removal record for the reused PR" "jq -e '.factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==5' '$(state ENG-31)' >/dev/null"

# 16. DEV-600: Re-claim drops a journaled ticket label removal while keeping journaled pull request removal updates.
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" claim ENG-55 || exit 1
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" set-field ENG-55 factoryLabelRemovalTicketPending true
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" set-field ENG-55 factoryLabelRemovalPrPending true
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" set-field ENG-55 factoryLabelRemovalPr 5
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" release ENG-55 released
PD="$SFT/state/claims/test-app/ENG-55/pending-updates"
mkdir -p "$PD"
printf '%s\n' '{"set":{"factoryLabelRemovalTicketPending":true}}' > "$PD/label-only.json"
printf '%s\n' '{"attemptsDelta":1,"set":{"factoryLabelRemovalPrPending":true,"factoryLabelRemovalPr":5}}' > "$PD/mixed.json"
printf '%s\n' '{"set":{"factoryLabelRemovalTicketPending":false,"keepMe":"yes"}}' > "$PD/other.json"
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" claim ENG-55 || exit 1
ok "re-claim removes a journal that only held a ticket label removal" "[ ! -e '$PD/label-only.json' ]"
ok "re-claim keeps a journaled pull request label removal and its attempt delta" "jq -e '.attemptsDelta==1 and .set.factoryLabelRemovalPrPending==true and .set.factoryLabelRemovalPr==5' '$PD/mixed.json' >/dev/null"
ok "re-claim drops the ticket label removal but keeps unrelated journaled updates" "jq -e '.set.keepMe==\"yes\" and ((.set|has(\"factoryLabelRemovalTicketPending\"))|not)' '$PD/other.json' >/dev/null"
ok "no journaled ticket label removal field survives the re-claim" "! grep -rq 'factoryLabelRemovalTicketPending' '$PD'"

# 17. DEV-600: A failed claim must not leave a claimed claim behind or lose an earlier released claim's journal data.
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" claim ENG-56 || exit 1
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" set-field ENG-56 attempts 2
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" release ENG-56 released
PD="$SFT/state/claims/test-app/ENG-56/pending-updates"
mkdir -p "$PD"
printf '%s\n' '{"set":{"factoryLabelRemovalTicketPending":true,"keepMe":"yes"}}' > "$PD/a-valid.json"
printf '%s\n' '{not valid json' > "$PD/z-corrupt.json"
cp "$(state ENG-56)" "$T/eng56.before"
rc=0; FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" claim ENG-56 > "$T/log/claim-corrupt" 2>&1 || rc=$?
ok "claim with a corrupt journal exits 1" "[ $rc = 1 ] && grep -q 'failed to clear journaled factory ticket label removal' '$T/log/claim-corrupt'"
ok "a failed claim leaves the released stage and state unchanged" "cmp -s '$(state ENG-56)' '$T/eng56.before' && jq -e '.stage==\"released\" and .attempts==2' '$(state ENG-56)' >/dev/null"
ok "a failed claim keeps the earlier valid journal data untouched" "grep -q 'keepMe' '$PD/a-valid.json' && grep -q 'factoryLabelRemovalTicketPending' '$PD/a-valid.json'"
ok "a failed claim releases its claim lock" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-56' ]"

echo "--- DEV-658: set-stage and release drop startInProgress"
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" claim ENG-58 || exit 1
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" set-json ENG-58 startInProgress '{"stage":"dev","worktree":"/tmp/wt","at":"2026-12-25T17:00:00Z","by":"run-ENG-58-1"}'
ok "set-json records startInProgress on the claim" "jq -e '.startInProgress.worktree==\"/tmp/wt\" and .startInProgress.stage==\"dev\"' '$(state ENG-58)' >/dev/null"
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" set-stage ENG-58 dev
ok "set-stage drops startInProgress" "jq -e 'has(\"startInProgress\") | not' '$(state ENG-58)' >/dev/null"
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" set-json ENG-58 startInProgress '{"stage":"fix","worktree":"/tmp/wt","at":"2026-12-25T17:00:00Z","by":"run-ENG-58-2"}'
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" release ENG-58 released
ok "release drops startInProgress" "jq -e 'has(\"startInProgress\") | not' '$(state ENG-58)' >/dev/null"
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" claim ENG-58 || exit 1
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" set-json ENG-58 startInProgress '{"stage":"dev","worktree":"/tmp/wt","at":"2026-12-25T17:00:00Z","by":"run-ENG-58-3"}'
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" set-field ENG-58 startInProgress null
ok "set-field startInProgress null clears and removes startInProgress" "jq -e 'has(\"startInProgress\") | not' '$(state ENG-58)' >/dev/null"

# 18. DEV-617: A failed claim must keep an update journaled by another process while the claim was running.
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" claim ENG-57 || exit 1
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" set-field ENG-57 attempts 2
FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" release ENG-57 released
PD="$SFT/state/claims/test-app/ENG-57/pending-updates"
mkdir -p "$PD"
printf '%s\n' '{"set":{"factoryLabelRemovalTicketPending":true,"keepMe":"yes"}}' > "$PD/a-valid.json"
printf '%s\n' '{not valid json' > "$PD/z-corrupt.json"
cp "$PD/a-valid.json" "$T/eng57-valid.before"
cp "$(state ENG-57)" "$T/eng57.before"
cat > "$T/stub/cp" <<'EOF'
#!/bin/bash
/bin/cp "$@" || exit $?
if [ -n "${STUB_CONCURRENT_JOURNAL:-}" ]; then
  for a in "$@"; do dest=$a; done
  parent=$(dirname "$dest")
  printf '%s\n' '{"attemptsDelta":1,"set":{"keepMeConcurrent":"yes"}}' > "$parent/pending-updates/update-concurrent.json"
fi
exit 0
EOF
chmod +x "$T/stub/cp"
rc=0; env FACTORY_PROJECT="Test App" STUB_CONCURRENT_JOURNAL=1 "$SFT/bin/claimctl.sh" claim ENG-57 > "$T/log/claim-concurrent" 2>&1 || rc=$?
ok "claim with a corrupt journal and a concurrent journal write exits 1" "[ $rc = 1 ] && grep -q 'failed to clear journaled factory ticket label removal' '$T/log/claim-concurrent'"
ok "a failed claim keeps the concurrently journaled update file and its content" "[ -f '$PD/update-concurrent.json' ] && jq -e '.attemptsDelta==1 and .set.keepMeConcurrent==\"yes\"' '$PD/update-concurrent.json' >/dev/null"
ok "a failed claim restores the earlier valid journal file to its pre-clear content" "cmp -s '$PD/a-valid.json' '$T/eng57-valid.before'"
ok "a failed claim leaves the released stage and state unchanged" "cmp -s '$(state ENG-57)' '$T/eng57.before' && jq -e '.stage==\"released\" and .attempts==2' '$(state ENG-57)' >/dev/null"
ok "a failed claim releases its claim lock" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-57' ]"

# DEV-816: a script-started stage records leadPending, and a session start, a release or a re-claim clears it.
export WORKER_SHOW_MODE=settled-reclaimable
CC claim ENG-81 || exit 1
FACTORY_SCRIPT_START=1 CC set-stage ENG-81 triage disp-81
ok "set-stage with a new dispatch and FACTORY_SCRIPT_START=1 writes leadPending in the same write" "jq -e '.stage==\"triage\" and .dispatchId==\"disp-81\" and .leadPending==\"disp-81\" and (has(\"leadReadyAt\")|not) and (has(\"leadTakenAt\")|not)' '$(state ENG-81)' >/dev/null"
CC set-field ENG-81 leadReadyAt 2026-12-29T10:00:00Z
CC set-field ENG-81 leadTakenAt 2026-12-29T10:05:00Z
CC set-field ENG-81 leadTakenFor settled
FACTORY_SCRIPT_START=1 CC set-stage ENG-81 spec disp-81
ok "set-stage with the same dispatch keeps leadPending and its timestamps" "jq -e '.stage==\"spec\" and .leadPending==\"disp-81\" and .leadReadyAt==\"2026-12-29T10:00:00Z\" and .leadTakenAt==\"2026-12-29T10:05:00Z\" and .leadTakenFor==\"settled\"' '$(state ENG-81)' >/dev/null"
FACTORY_SCRIPT_START=1 CC set-stage ENG-81 dev disp-82
ok "a later script start moves leadPending to the new dispatch and resets the handoff timestamps" "jq -e '.leadPending==\"disp-82\" and .dispatchId==\"disp-82\" and (has(\"leadReadyAt\")|not) and (has(\"leadTakenAt\")|not) and (has(\"leadTakenFor\")|not)' '$(state ENG-81)' >/dev/null"
CC set-field ENG-81 leadReadyAt 2026-12-29T10:00:00Z
CC set-field ENG-81 leadTakenAt 2026-12-29T10:05:00Z
CC set-field ENG-81 leadTakenFor settled
env -u FACTORY_SCRIPT_START FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" set-stage ENG-81 qa disp-83
ok "a new dispatch started by a session deletes leadPending, leadReadyAt and leadTakenAt" "jq -e '.dispatchId==\"disp-83\" and (has(\"leadPending\")|not) and (has(\"leadReadyAt\")|not) and (has(\"leadTakenAt\")|not) and (has(\"leadTakenFor\")|not)' '$(state ENG-81)' >/dev/null"
FACTORY_SCRIPT_START=0 CC set-stage ENG-81 qa disp-84
ok "FACTORY_SCRIPT_START with any value other than 1 records no leadPending" "jq -e '.dispatchId==\"disp-84\" and (has(\"leadPending\")|not)' '$(state ENG-81)' >/dev/null"
CC claim ENG-83 || exit 1
FACTORY_SCRIPT_START=1 CC set-stage ENG-83 triage disp-86
CC set-field ENG-83 leadReadyAt 2026-12-29T10:00:00Z
CC set-field ENG-83 leadTakenAt 2026-12-29T10:05:00Z
CC set-field ENG-83 leadTakenFor settled
env -u FACTORY_SCRIPT_START FACTORY_PROJECT="Test App" "$SFT/bin/claimctl.sh" set-stage ENG-83 spec
ok "a move without a new dispatch deletes leadPending, leadReadyAt and leadTakenAt" "jq -e '.stage==\"spec\" and .dispatchId==\"disp-86\" and (has(\"leadPending\")|not) and (has(\"leadReadyAt\")|not) and (has(\"leadTakenAt\")|not) and (has(\"leadTakenFor\")|not)' '$(state ENG-83)' >/dev/null"
CC claim ENG-82 || exit 1
FACTORY_SCRIPT_START=1 CC set-stage ENG-82 triage disp-85
CC set-field ENG-82 leadReadyAt 2026-12-29T10:00:00Z
CC set-field ENG-82 leadTakenAt 2026-12-29T10:05:00Z
CC set-field ENG-82 leadTakenFor settled
CC release ENG-82 released
ok "release deletes leadPending, leadReadyAt and leadTakenAt" "jq -e '.stage==\"released\" and (has(\"leadPending\")|not) and (has(\"leadReadyAt\")|not) and (has(\"leadTakenAt\")|not) and (has(\"leadTakenFor\")|not)' '$(state ENG-82)' >/dev/null"
jq '.leadPending="disp-85" | .leadReadyAt="2026-12-29T10:00:00Z" | .leadTakenAt="2026-12-29T10:05:00Z"' "$(state ENG-82)" > "$T/eng82.tmp" && mv "$T/eng82.tmp" "$(state ENG-82)"
CC claim ENG-82 || exit 1
ok "a re-claim deletes leadPending, leadReadyAt and leadTakenAt" "jq -e '.stage==\"claimed\" and (has(\"leadPending\")|not) and (has(\"leadReadyAt\")|not) and (has(\"leadTakenAt\")|not)' '$(state ENG-82)' >/dev/null"
unset WORKER_SHOW_MODE
echo "--- DEV-818: root-cause stage mapping and re-claim reset"
"$SFT/bin/claimctl.sh" claim ENG-60 >/dev/null 2>&1 || exit 1
"$SFT/bin/claimctl.sh" set-stage ENG-60 root-cause disp-rc-1
ok "set-stage root-cause writes stage fix and dispatchStage root-cause" "jq -e '.stage==\"fix\" and .dispatchStage==\"root-cause\" and .dispatchId==\"disp-rc-1\"' '$(state ENG-60)' >/dev/null"
ok "set-stage root-cause clears the startInProgress mark" "jq -e 'has(\"startInProgress\")|not' '$(state ENG-60)' >/dev/null"
"$SFT/bin/claimctl.sh" set-json ENG-60 fixRounds '[{"pr":5,"cause":"failed_check","head":"h1","dispatch":"d1","at":"2026-01-01T00:00:00Z"}]'
"$SFT/bin/claimctl.sh" set-json ENG-60 rootCause '{"pr":5,"tries":1,"dispatch":"disp-rc-1","startedAt":"2026-01-01T00:00:00Z"}'
printf '## Root cause\n\nStale.\n\n## Changed approach\n\nStale.\n' > "$SFT/state/claims/test-app/ENG-60/root-cause.md"
"$SFT/bin/claimctl.sh" release ENG-60 released "factory release for test"
export WORKER_SHOW_MODE=settled-reclaimable
rc=0; "$SFT/bin/claimctl.sh" claim ENG-60 > "$T/log/reclaim-60" 2>&1 || rc=$?
ok "re-claim after an owner ask exits 0" "[ $rc = 0 ]"
ok "the re-claim reset deletes fixRounds, rootCause and the accepted note" "jq -e '.stage==\"claimed\" and (has(\"fixRounds\")|not) and (has(\"rootCause\")|not) and (has(\"factoryReleaseReason\")|not)' '$(state ENG-60)' >/dev/null && [ ! -e '$SFT/state/claims/test-app/ENG-60/root-cause.md' ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
