#!/bin/bash
# tests/handoffs-suite.sh [REPO_DIR]
# Stub suite for bin/handoffs.sh and the sweep caller terminal: settled, live, unreadable and question cases,
# one winning take, retake after 30 minutes, terminal reuse, recreation, failure and the fixed tail command.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-handoffs.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" STUB_LOG="$T/calls"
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
  "terminal create")
    if [ "${STUB_TERM_FAIL:-0}" = 1 ]; then echo "no terminal" >&2; exit 1; fi
    echo '{"ok":true,"result":{"terminal":{"handle":"term_new"}}}'; exit 0;;
  "terminal show")
    if [ "${STUB_TERM_LIVE:-1}" = 1 ]; then echo '{"ok":true,"result":{"terminal":{"handle":"term_new","connected":true,"writable":true}}}'; exit 0
    else echo '{"ok":true,"result":{"terminal":{"handle":"term_new","connected":false,"writable":false}}}'; exit 0; fi;;
  "orchestration worker-show")
    wd=""; wprev=""
    for a in "$@"; do [ "$wprev" = --dispatch ] && wd="$a"; wprev="$a"; done
    if [ -n "${STUB_HANDED_FROM:-}" ] && [ "$wd" = "$STUB_HANDED_FROM" ]; then
      echo '{"ok":true,"result":{"handedOnTo":"'"$STUB_HANDED_TO"'","worker":{"state":"succeeded","stage":"settled"},"projection":{"stage":{"detail":"settled"}}}}'; exit 0
    fi
    case "${STUB_WSTATE:-settled}" in
      missing) echo '{"ok":false,"error":{"code":"dispatch_not_found"}}'; exit 1;;
      settled) echo '{"ok":true,"result":{"worker":{"state":"succeeded","stage":"settled"},"projection":{"stage":{"detail":"settled"}}}}'; exit 0;;
      live) echo '{"ok":true,"result":{"worker":{"state":"ready","stage":"running"},"projection":{"stage":{"detail":"running"}}}}'; exit 0;;
      gone) echo '{"ok":true,"result":{"worker":{"state":"stopped","stage":"process_stopped"},"projection":{"stage":{"detail":"process_stopped"}}}}'; exit 0;;
      *) echo 'not json'; exit 0;;
    esac;;
  "orchestration inbox")
    if [ "${STUB_QUESTION_FAIL:-0}" = 1 ]; then echo "inbox failed" >&2; exit 1; fi
    if [ "${STUB_QUESTION:-0}" = 1 ]; then echo '{"ok":true,"result":{"messages":[{"id":"'"${STUB_QUESTION_ID:-q1}"'","from":"disp-1","questionStatus":"pending"}]}}'; else echo '{"ok":true,"result":{"messages":[]}}'; fi; exit 0;;
  "orchestration worker-list") echo '{"ok":true,"result":{"workers":[],"scope":{"source":"all"},"nextCursor":null}}'; exit 0;;
esac
exit 0
EOS
chmod +x "$T/stub/"*
git init -q -b main "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/init.log" 2>&1 || { cat "$T/init.log"; exit 1; }
SF="$HOME/.orca/software-factory"
jq '.enabled=true | .scoring.enabled=false' "$SF/intake-policy.json" > "$SF/p" && mv "$SF/p" "$SF/intake-policy.json"
CF="$SF/state/claims/test-app/ENG-1/state.json"
write_claim() {
  mkdir -p "$(dirname "$CF")"
  jq -n --arg dp "${1:-disp-1}" --arg pending "${2:-disp-1}" --arg taken "${3:-}" \
    '{issue:"ENG-1",repo:"acme/test-app",stage:"dev",dispatchId:$dp,attempts:0,stageStartedAt:"2026-01-01T00:00:00Z",updatedAt:"2026-01-01T00:00:00Z"}
     + (if $pending != "" then {leadPending:$pending} else {} end)
     + (if $taken != "" then {leadTakenAt:$taken} else {} end)' > "$CF"
}
run_list() { rc=0; env "$@" "$SF/bin/handoffs.sh" list > "$T/out" 2> "$T/err" || rc=$?; }
write_claim disp-1 disp-1 ""
run_list STUB_WSTATE=settled
ok "a settled script-started worker is a decision and stamps leadReadyAt once" "[ $rc = 0 ] && grep -qx 'handoff ENG-1 disp-1 settled' '$T/out' && jq -e '(.leadReadyAt // \"\") != \"\"' '$CF' >/dev/null"
READY1=$(jq -r .leadReadyAt "$CF"); sleep 1; run_list STUB_WSTATE=settled
ok "leadReadyAt is not overwritten on a later list" "[ $rc = 0 ] && [ \"\$(jq -r .leadReadyAt '$CF')\" = '$READY1' ]"
write_claim disp-1 disp-1 ""
run_list STUB_WSTATE=live STUB_QUESTION=0
ok "a live worker with no question is quiet" "[ $rc = 0 ] && [ ! -s '$T/out' ]"
run_list STUB_WSTATE=live STUB_QUESTION=1
ok "a live worker with a pending question is a decision" "[ $rc = 0 ] && grep -qx 'handoff ENG-1 disp-1 question' '$T/out'"
write_claim disp-1 disp-1 ""
run_list STUB_WSTATE=live STUB_QUESTION_FAIL=1
ok "a failed pending question read is a kept line, never quiet" "[ $rc = 0 ] && grep -q '^kept ENG-1 disp-1' '$T/out' && ! grep -q '^handoff ' '$T/out'"
write_claim disp-1 disp-1 ""
STUB_WSTATE=live STUB_QUESTION=1 "$SF/bin/handoffs.sh" take ENG-1 disp-1 >/dev/null 2>&1; qt1=$?
STUB_WSTATE=live STUB_QUESTION=1 "$SF/bin/handoffs.sh" take ENG-1 disp-1 >/dev/null 2>&1; qt2=$?
ok "a question handoff can be taken once" "[ $qt1 = 0 ] && [ $qt2 = 1 ] && jq -e '.leadTakenFor==\"question:1:q1\"' '$CF' >/dev/null"
run_list STUB_WSTATE=live STUB_QUESTION=1 STUB_QUESTION_ID=q1
ok "the same pending question is skipped while its take is recent" "[ $rc = 0 ] && [ ! -s '$T/out' ]"
run_list STUB_WSTATE=settled
ok "a taken question handoff does not hide the worker's later result" "[ $rc = 0 ] && grep -qx 'handoff ENG-1 disp-1 settled' '$T/out'"
write_claim disp-1 disp-1 ""
STUB_WSTATE=live STUB_QUESTION=1 STUB_QUESTION_ID=q1 "$SF/bin/handoffs.sh" take ENG-1 disp-1 >/dev/null 2>&1; qt3=$?
run_list STUB_WSTATE=live STUB_QUESTION=1 STUB_QUESTION_ID=q2
ok "a second pending question after a take is reported within 30 minutes" "[ $qt3 = 0 ] && [ $rc = 0 ] && grep -qx 'handoff ENG-1 disp-1 question' '$T/out'"
write_claim disp-1 disp-1 ""
run_list STUB_WSTATE=unreadable
ok "an unreadable worker is kept, never reported as settled" "[ $rc = 0 ] && grep -q '^kept ENG-1 disp-1' '$T/out' && ! grep -q 'settled' '$T/out'"
write_claim disp-1 disp-1 ""
"$SF/bin/handoffs.sh" take ENG-1 disp-1 > "$T/take1" 2>&1; r1=$?
"$SF/bin/handoffs.sh" take ENG-1 disp-1 > "$T/take2" 2>&1; r2=$?
ok "only one take wins" "[ $r1 = 0 ] && [ $r2 = 1 ] && jq -e '(.leadTakenAt // \"\") != \"\"' '$CF' >/dev/null"
run_list STUB_WSTATE=settled
ok "a channel taken less than 30 minutes ago is skipped" "[ $rc = 0 ] && [ ! -s '$T/out' ]"
OLD=$(date -u -j -v-40M +%FT%TZ 2>/dev/null || date -u -d '40 minutes ago' +%FT%TZ)
write_claim disp-1 disp-1 "$OLD"
"$SF/bin/handoffs.sh" take ENG-1 disp-1 >/dev/null 2>&1; r3=$?
ok "retake after 30 minutes succeeds" "[ $r3 = 0 ]"
write_claim disp-2 disp-2 ""
"$SF/bin/handoffs.sh" take ENG-1 disp-1 >/dev/null 2>&1; r4=$?
ok "take fails when the claim moved on" "[ $r4 = 1 ]"
write_claim disp-1 disp-1 ""
run_list STUB_WSTATE=live STUB_HANDED_FROM=disp-1 STUB_HANDED_TO=disp-2
ok "a worker that handed on to a live worker is quiet and the claim and leadPending follow the handover" "[ $rc = 0 ] && ! grep -q '^handoff ' '$T/out' && jq -e '.dispatchId==\"disp-2\" and .leadPending==\"disp-2\" and (has(\"leadReadyAt\")|not)' '$CF' >/dev/null"
write_claim disp-1 disp-1 ""
run_list STUB_WSTATE=settled STUB_HANDED_FROM=disp-1 STUB_HANDED_TO=disp-2
ok "a handover whose latest worker settled is reported under the latest dispatch" "[ $rc = 0 ] && grep -qx 'handoff ENG-1 disp-2 settled' '$T/out' && ! grep -q 'disp-1' '$T/out'"
"$SF/bin/handoffs.sh" take ENG-1 disp-2 >/dev/null 2>&1; r5=$?
ok "the followed handoff is taken under the latest dispatch" "[ $r5 = 0 ]"
write_claim disp-1 disp-1 ""
run_list STUB_WSTATE=missing
ok "a worker Orca no longer knows is a decision, never a silent wait" "[ $rc = 0 ] && grep -qx 'handoff ENG-1 disp-1 gone' '$T/out' && jq -e '(.leadReadyAt // \"\") != \"\"' '$CF' >/dev/null"
write_claim disp-1 disp-1 ""
jq 'del(.leadPending)' "$CF" > "$CF.t" && mv "$CF.t" "$CF"
run_list STUB_WSTATE=settled
ok "a claim whose stage was started by a session is never listed" "[ $rc = 0 ] && [ ! -s '$T/out' ]"
write_claim disp-2 disp-1 ""
run_list STUB_WSTATE=settled
ok "a claim that moved on from the script-started dispatch is never listed" "[ $rc = 0 ] && [ ! -s '$T/out' ]"
write_claim disp-1 disp-1 ""
FACTORY_PROJECT="Test App" "$SF/bin/claimctl.sh" set-stage ENG-1 qa >/dev/null 2>&1
run_list STUB_WSTATE=settled
ok "a claim moved on without a new dispatch clears the handoff and is not listed again" "[ $rc = 0 ] && [ ! -s '$T/out' ] && jq -e '.stage==\"qa\" and (has(\"leadPending\")|not) and (has(\"leadTakenAt\")|not)' '$CF' >/dev/null"
# DEV-816 F15: holding a claim retires its handoff, even after the take window has passed.
write_claim disp-1 disp-1 ""
STUB_WSTATE=settled "$SF/bin/handoffs.sh" take ENG-1 disp-1 >/dev/null 2>&1
FACTORY_PROJECT="Test App" "$SF/bin/claimctl.sh" set-field ENG-1 onHold true >/dev/null 2>&1
ok "holding a claim clears its pending handoff and take fields" "jq -e '.onHold==true and (has(\"leadPending\")|not) and (has(\"leadTakenAt\")|not)' '$CF' >/dev/null"
jq --arg t "$OLD" '.leadTakenAt=$t | .leadPending=.dispatchId' "$CF" > "$CF.t" && mv "$CF.t" "$CF"
run_list STUB_WSTATE=settled
ok "a held claim after a taken handoff is not listed even when the take is old" "[ $rc = 0 ] && [ ! -s '$T/out' ]"
write_claim disp-1 disp-1 "$OLD"
jq '.onHold=true' "$CF" > "$CF.t" && mv "$CF.t" "$CF"
run_list STUB_WSTATE=settled
ok "a held claim is skipped even when it still carries handoff fields" "[ $rc = 0 ] && [ ! -s '$T/out' ]"
# A claim whose project was added to linear.excludedProjects is skipped by list and take.
cp "$SF/intake-policy.json" "$T/policy.keep"
jq '.linear.excludedProjects=["Test App"]' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
write_claim disp-1 disp-1 ""
run_list STUB_WSTATE=settled
ok "a claim in an excluded project is never listed as a handoff" "[ $rc = 0 ] && [ ! -s '$T/out' ]"
"$SF/bin/handoffs.sh" take ENG-1 disp-1 >/dev/null 2>&1; et=$?
ok "a claim in an excluded project cannot be taken" "[ $et = 1 ]"
cp "$T/policy.keep" "$SF/intake-policy.json"
# terminal behavior through score-summary quiet sweep
rm -rf "$SF/state/sweeps"
: > "$STUB_LOG"
"$SF/bin/sweep.sh" score-summary > "$T/s1" 2>&1; s1=$?
ok "quiet sweep creates the runner terminal with the fixed tail command and no shell" "[ $s1 = 1 ] && grep -q '^orca terminal create --worktree path:$T/co --title Factory script runner --command exec tail -f /dev/null --json' '$STUB_LOG' && [ -f '$SF/state/sweeps/caller.json' ]"
: > "$STUB_LOG"
"$SF/bin/sweep.sh" score-summary > "$T/s2" 2>&1; s2=$?
ok "a live caller terminal is reused without a second create" "[ $s2 = 1 ] && ! grep -q '^orca terminal create ' '$STUB_LOG' && grep -q '^orca terminal show --terminal term_new --json' '$STUB_LOG'"
: > "$STUB_LOG"
STUB_TERM_LIVE=0 "$SF/bin/sweep.sh" score-summary > "$T/s3" 2>&1; s3=$?
ok "an exited caller terminal is recreated" "[ $s3 = 1 ] && grep -q '^orca terminal create ' '$STUB_LOG'"
rm -rf "$SF/state/sweeps"
: > "$STUB_LOG"
STUB_TERM_FAIL=1 "$SF/bin/sweep.sh" score-summary > "$T/s4" 2>&1; s4=$?
ok "a terminal that cannot be created records a failure report and wakes a session" "[ $s4 = 0 ] && jq -e '.outcome==\"failure\" and (.failures[0].script==\"caller\")' '$SF/state/sweeps/score-summary/report.json' >/dev/null && grep -q 'Outcome: failure' '$T/s4'"
echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
