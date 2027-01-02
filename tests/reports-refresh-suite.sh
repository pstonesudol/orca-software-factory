#!/bin/bash
# tests/reports-refresh-suite.sh [REPO_DIR]
# Tests bin/reports.sh refresh and bin/reports-refresh.sh with a fake HOME, a copied bin folder
# and stub report scripts that log each call. Never touches the real factory, a forge or the network.
set -uo pipefail
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/portable.sh" || exit 2
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-reports-refresh-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/fakebin" "$T/bin"
cp -R "$D/bin/." "$T/bin/" || exit 2
chmod +x "$T/bin/"*.sh 2>/dev/null || true
export HOME="$T/home" PATH="$T/fakebin:$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
export FACTORY_REPORTS_SWEEP=0
export STUB_LOG="$T/calls"
SF="$HOME/.orca/software-factory"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

for stub in orca git curl; do
  cat > "$T/stub/$stub" <<STUB
#!/bin/bash
echo "UNEXPECTED $stub \$*" >> "\$STUB_LOG"
exit 99
STUB
  chmod +x "$T/stub/$stub"
done
cat > "$T/stub/gh" <<'STUB'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
if [ "$1 $2" = "api rate_limit" ]; then
  mode=$(cat "$T/rate_mode" 2>/dev/null)
  if [ "$mode" = fail ]; then echo "gh: simulated rate read failure" >&2; exit 1; fi
  if [ "$mode" = low ]; then echo '{"resources":{"core":{"remaining":100}}}'; exit 0; fi
  if [ "$mode" = hang ]; then sleep 30; echo '{"resources":{"core":{"remaining":5000}}}'; exit 0; fi
  case "$mode" in
    ''|high|*[!0-9]*) echo '{"resources":{"core":{"remaining":5000}}}'; exit 0;;
    *) printf '{"resources":{"core":{"remaining":%s}}}\n' "$mode"; exit 0;;
  esac
fi
echo "UNEXPECTED gh $*" >> "$STUB_LOG"
exit 99
STUB
cat > "$T/stub/glab" <<'STUB'
#!/bin/bash
echo "UNEXPECTED glab $*" >> "$STUB_LOG"
exit 99
STUB
cat > "$T/fakebin/date" <<'STUB'
#!/bin/bash
if [ -n "${FAKE_CLOCK_FILE:-}" ] && [ -f "$FAKE_CLOCK_FILE" ]; then
  n=$(cat "$FAKE_CLOCK_FILE" 2>/dev/null)
  case "$n" in
    ''|*[!0-9]*) ;;
    *)
      case "$*" in
        "-u +%s") printf '%s\n' "$n"; exit 0;;
        "-u +%FT%TZ") command -p date -u -r "$n" +%FT%TZ 2>/dev/null || command -p date -u -d "@$n" +%FT%TZ; exit 0;;
        "-u +%Y-%m-%d") command -p date -u -r "$n" +%Y-%m-%d 2>/dev/null || command -p date -u -d "@$n" +%Y-%m-%d; exit 0;;
      esac;;
  esac
fi
command -p date "$@"
STUB
chmod +x "$T/stub/gh" "$T/stub/glab" "$T/fakebin/date"
export T

write_stubs() {
  cat > "$T/bin/usage.sh" <<'STUB'
#!/bin/bash
echo "usage $*" >> "$STUB_LOG"
if [ -n "${NICE_FILE:-}" ]; then ps -o nice= -p $$ 2>/dev/null | tr -d ' ' > "$NICE_FILE"; fi
if [ -n "${USAGE_BEFORE:-}" ]; then bash "$USAGE_BEFORE"; fi
if [ -n "${USAGE_OUT_FILE:-}" ] && [ -f "$USAGE_OUT_FILE" ]; then cat "$USAGE_OUT_FILE"; exit "${USAGE_RC:-0}"; fi
printf '%s' '{"days":7,"cutoff":"2026-12-24T00:00:00Z","merged_prs":2,"sources":[],"complete":true,"totals":{"fresh_input":10,"cache_write":20,"cache_read":30,"output":40,"total":100},"per_merged_pr":{"all":{"fresh_input":5,"cache_write":10,"cache_read":15,"output":20,"total":50},"merged":{"fresh_input":5,"cache_write":10,"cache_read":15,"output":20,"total":50},"not_merged":{"fresh_input":0,"cache_write":0,"cache_read":0,"output":0,"total":0},"coordination":{"fresh_input":0,"cache_write":0,"cache_read":0,"output":0,"total":0},"unmatched":{"fresh_input":0,"cache_write":0,"cache_read":0,"output":0,"total":0}},"rows":[{"group":"merged","stage":"dev","model":"acme/dev-a","fresh_input":10,"cache_write":20,"cache_read":30,"output":40,"total":100}],"unmatched":[],"cost":{"estimate":true,"prices":{"checked":"2026-12-29"},"totals":{"all":{"usd":1.25,"unpriced_tokens":5}},"per_merged_pr":{"all":{"usd":0.625}}}}'
STUB
  cat > "$T/bin/context-size.sh" <<'STUB'
#!/bin/bash
echo "context $*" >> "$STUB_LOG"
if [ -n "${CONTEXT_BEFORE:-}" ]; then bash "$CONTEXT_BEFORE"; fi
if [ -n "${CONTEXT_OUT_FILE:-}" ] && [ -f "$CONTEXT_OUT_FILE" ]; then cat "$CONTEXT_OUT_FILE"; exit "${CONTEXT_RC:-0}"; fi
printf '%s' '{"limit":200000,"limitSource":"default","days":1,"complete":true,"sources":[{"name":"opencode","status":"ok","message":null},{"name":"claude","status":"ok","message":null}],"workers":[{"dispatch":"d1","issue":"ENG-1","stage":"dev","model":"m","source":"opencode","tokens":150000,"peak":150000,"at":"2026-12-31T00:00:00Z","over":false,"reason":null},{"dispatch":"d2","issue":"ENG-2","stage":"dev","model":"m","source":"opencode","tokens":null,"peak":null,"at":null,"over":null,"reason":"no-session"}],"leads":[{"bot":"Factory Lead","session":"s1","model":"m","source":"opencode","tokens":200000,"peak":200000,"at":"2026-12-31T00:00:00Z","over":true,"reason":null}]}'
STUB
  cat > "$T/bin/merge-metrics.sh" <<'STUB'
#!/bin/bash
echo "merge $*" >> "$STUB_LOG"
if [ -n "${MERGE_BEFORE:-}" ]; then bash "$MERGE_BEFORE"; fi
if [ -n "${MERGE_OUT_FILE:-}" ] && [ -f "$MERGE_OUT_FILE" ]; then cat "$MERGE_OUT_FILE"; exit "${MERGE_RC:-0}"; fi
printf '%s' '{"project":"x","repo":"acme/storefront","forge":"github","days":7,"limit":20,"cutoff":"2026-12-24T00:00:00Z","merged":3,"truncated":false,"updates_from_main":{"value":1.5,"max":2},"ci_runs":{"value":2},"runner_queue_wait_seconds":{"mean":10,"median":9,"p90":20},"approvals":{"kept":1,"cancelled":0},"open_to_merge_seconds":{"median":3600,"p90":7200},"approval_to_merge_seconds":{"median":600,"p90":1200}}'
STUB
  chmod +x "$T/bin/usage.sh" "$T/bin/context-size.sh" "$T/bin/merge-metrics.sh"
}

reset_env() {
  rm -rf "$SF"
  mkdir -p "$SF/state" "$SF/logs"
  jq -n '{enabled:true,repositories:{"Acme Storefront":{github:"acme/storefront",slug:"storefront"}}}' > "$SF/intake-policy.json"
  : > "$STUB_LOG"
  echo high > "$T/rate_mode"
  unset NICE_FILE USAGE_BEFORE USAGE_OUT_FILE USAGE_RC CONTEXT_BEFORE CONTEXT_OUT_FILE CONTEXT_RC MERGE_BEFORE MERGE_OUT_FILE MERGE_RC FAKE_CLOCK_FILE
  write_stubs
}

refresh_req() {
  "$T/bin/reports.sh" refresh "$@" > "$T/ref.out" 2> "$T/ref.err"
  RC=$?
}
show_req() {
  "$T/bin/reports.sh" show --json --days 7 > "$T/show.out" 2> "$T/show.err"
  SHOW_RC=$?
}
calls() { grep -c "$1" "$STUB_LOG" 2>/dev/null || true; }
is_done() {
  jq -e '.refresh.outcome != null' "$SF/state/reports/state.json" >/dev/null 2>&1 || return 1
  "$T/bin/reports.sh" show --json --days 7 2>/dev/null | jq -e '.refresh.running == false' >/dev/null 2>&1
}
wait_done() { wait_for 20 is_done; }
backdate_reports() { # MINUTES
  local ts
  ts=$(utc_ago "$1" M)
  jq --arg ts "$ts" '
    .reports.tokens.good.calculatedAt = $ts
    | .reports.tokens.attemptAt = $ts
    | .reports.conversationSize.good.calculatedAt = $ts
    | .reports.conversationSize.attemptAt = $ts
    | .reports.mergeTimes.repositories |= map(.good.calculatedAt = $ts | .attemptAt = $ts)
  ' "$SF/state/reports/state.json" > "$SF/state/reports/state.json.tmp" && mv "$SF/state/reports/state.json.tmp" "$SF/state/reports/state.json"
}
backdate_local() { # MINUTES
  local ts
  ts=$(utc_ago "$1" M)
  jq --arg ts "$ts" '
    .reports.tokens.good.calculatedAt = $ts
    | .reports.tokens.attemptAt = $ts
    | .reports.conversationSize.good.calculatedAt = $ts
    | .reports.conversationSize.attemptAt = $ts
  ' "$SF/state/reports/state.json" > "$SF/state/reports/state.json.tmp" && mv "$SF/state/reports/state.json.tmp" "$SF/state/reports/state.json"
}
backdate_repo() { # MINUTES
  local ts
  ts=$(utc_ago "$1" M)
  jq --arg ts "$ts" '.reports.mergeTimes.repositories |= map(.attemptAt = $ts | .good.calculatedAt = $ts)' "$SF/state/reports/state.json" > "$SF/state/reports/state.json.tmp" && mv "$SF/state/reports/state.json.tmp" "$SF/state/reports/state.json"
}

echo "--- 1. two refreshes at once"
reset_env
cat > "$T/slow-before.sh" <<'S'
sleep 5
S
export USAGE_BEFORE="$T/slow-before.sh"
refresh_req --json
ok "first refresh returns started with one JSON object" "[ $RC = 0 ] && jq -e '.schemaVersion == 1 and .result == \"started\" and (.message | length) > 0' '$T/ref.out' >/dev/null 2>&1"
refresh_req --json
ok "second refresh while running returns running and starts nothing" "[ $RC = 0 ] && jq -e '.result == \"running\"' '$T/ref.out' >/dev/null 2>&1 && [ \"$(calls merge)\" = 0 ]"
wait_done
ok "first background refresh finished with each stub called once" "[ \"$(calls usage)\" = 1 ] && [ \"$(calls context)\" = 1 ] && [ \"$(calls merge)\" = 1 ] && jq -e '.refresh.outcome == \"ok\"' '$SF/state/reports/state.json' >/dev/null"
unset USAGE_BEFORE

reset_env
for i in 1 2 3 4 5; do
  ( "$T/bin/reports.sh" refresh --json > "$T/par-$i.out" 2>/dev/null ) &
done
wait
ok "parallel requests give one started and the rest running" "[ \$(cat '$T'/par-*.out | jq -r '.result' | grep -c '^started$') = 1 ] && [ \$(cat '$T'/par-*.out | jq -r '.result' | grep -c '^running$') = 4 ]"
wait_done
ok "parallel requests call each stub once" "[ \"$(calls usage)\" = 1 ] && [ \"$(calls context)\" = 1 ] && [ \"$(calls merge)\" = 1 ]"

echo "--- 2. detached request and survival"
reset_env
export USAGE_BEFORE="$T/slow-before.sh"
start_ms=$(_now_ms)
( "$T/bin/reports.sh" refresh --json > "$T/detached.out" 2>/dev/null )
elapsed_ms=$(( $(_now_ms) - start_ms ))
ok "refresh returns while the slow stub is still running" "[ $elapsed_ms -le 900 ] && jq -e '.result == \"started\"' '$T/detached.out' >/dev/null 2>&1"
survived=0
# shellcheck disable=SC2034 # survived is read inside eval
if wait_done && [ "$(calls usage)" = 1 ] && [ "$(calls merge)" = 1 ]; then survived=1; fi
ok "the detached run survives the end of its caller and finishes" "[ \$survived = 1 ]"
unset USAGE_BEFORE

echo "--- 3. fresh results and backdated results"
reset_env
refresh_req --json; wait_done
: > "$STUB_LOG"
refresh_req --json
ok "fresh results under 10 minutes give fresh and no stub call" "[ $RC = 0 ] && jq -e '.result == \"fresh\"' '$T/ref.out' >/dev/null 2>&1 && [ ! -s '$STUB_LOG' ]"
backdate_reports 90
refresh_req --json; wait_done
ok "backdated results are calculated again" "jq -e '.result == \"started\"' '$T/ref.out' >/dev/null 2>&1 && [ \"$(calls usage)\" = 1 ] && [ \"$(calls context)\" = 1 ] && [ \"$(calls merge)\" = 1 ]"
ok "first refresh wrote the result instead of returning fresh" "jq -e '.result == \"started\"' '$T/ref.out' >/dev/null 2>&1"

echo "--- 4. repository read limit, failures and shared slugs"
reset_env
refresh_req --json; wait_done
: > "$STUB_LOG"
backdate_local 15
refresh_req --json; wait_done
ok "a repository read within the hour is not read again while other reports refresh" "jq -e '.result == \"started\"' '$T/ref.out' >/dev/null 2>&1 && [ \"$(calls usage)\" = 1 ] && [ \"$(calls context)\" = 1 ] && [ \"$(calls merge)\" = 0 ]"
# A failed repository read still counts for the hour.
jq '.reports.mergeTimes.repositories |= map(.attemptAt = "'"$(utc_ago 5 M)"'" | .outcome = "failed" | .problem = "report failed")' "$SF/state/reports/state.json" > "$SF/state/reports/state.json.tmp" && mv "$SF/state/reports/state.json.tmp" "$SF/state/reports/state.json"
: > "$STUB_LOG"
refresh_req --json
ok "a failed repository read within the hour is not retried" "[ $RC = 0 ] && jq -e '.result == \"fresh\"' '$T/ref.out' >/dev/null 2>&1 && [ ! -s '$STUB_LOG' ]"
backdate_repo 90
refresh_req --json; wait_done
ok "an old failed repository read is retried" "[ \"$(calls merge)\" = 1 ]"

reset_env
jq -n '{enabled:true,repositories:{"Acme One":{github:"acme/shared",slug:"shared"},"Acme Two":{github:"acme/shared",slug:"shared"}}}' > "$SF/intake-policy.json"
refresh_req --json; wait_done
ok "two projects with one slug are read once under the first project" "[ \"$(calls merge)\" = 1 ] && grep -q 'merge --project Acme One ' '$STUB_LOG' && ! grep -q 'Acme Two' '$STUB_LOG'"
show_req
ok "the shared slug appears once in the slow merge rows" "jq -e '.slowReports.mergeTimes.repositories | length == 1 and .[0].project == \"Acme One\" and .[0].repository == \"shared\"' '$T/show.out' >/dev/null 2>&1"

reset_env
refresh_req --json; wait_done
jq -n '{enabled:true,repositories:{"Zeta One":{github:"acme/storefront",slug:"storefront"}}}' > "$SF/intake-policy.json"
backdate_repo 90
refresh_req --json; wait_done
show_req
ok "a renamed project updates the stored merge row project name" "jq -e '.slowReports.mergeTimes.repositories | length == 1 and .[0].project == \"Zeta One\" and .[0].repository == \"storefront\"' '$T/show.out' >/dev/null 2>&1 && jq -e '.reports.mergeTimes.repositories[0].project == \"Zeta One\"' '$SF/state/reports/state.json' >/dev/null 2>&1"
ok "a renamed project writes the new name to the history entry" "jq -e '([.repositories[] | select(.repository == \"storefront\")] | sort_by(.day) | last | .project) == \"Zeta One\"' '$SF/state/reports/history.json' >/dev/null 2>&1"

reset_env
jq -n '{enabled:true,repositories:{"Acme Storefront":{github:"acme/storefront",slug:"storefront"},"Acme Billing":{github:"acme/billing",slug:"billing"}}}' > "$SF/intake-policy.json"
refresh_req --json; wait_done
jq --arg old "$(utc_ago 90 M)" --arg recent "$(utc_ago 10 M)" '
  .reports.mergeTimes.repositories |= map(
    if .repository == "storefront" then .attemptAt = $old | .good.calculatedAt = $old
    elif .repository == "billing" then .attemptAt = $recent | .good.calculatedAt = $recent
    else . end)
' "$SF/state/reports/state.json" > "$SF/state/reports/state.json.tmp" && mv "$SF/state/reports/state.json.tmp" "$SF/state/reports/state.json"
: > "$STUB_LOG"
refresh_req --json
ok "one due repository with fresh local reports returns started" "[ $RC = 0 ] && jq -e '.result == \"started\"' '$T/ref.out' >/dev/null 2>&1"
wait_done
ok "a due repository is read while another recent repository is not" "[ \"$(calls merge)\" = 1 ] && grep -q 'merge --project Acme Storefront ' '$STUB_LOG' && ! grep -q 'Acme Billing' '$STUB_LOG' && [ \"$(calls usage)\" = 0 ] && [ \"$(calls context)\" = 0 ]"
reset_env
jq -n '{enabled:true,linear:{excludedProjects:["Acme Storefront"]},repositories:{"Acme Storefront":{github:"acme/storefront",slug:"storefront"}}}' > "$SF/intake-policy.json"
refresh_req --json; wait_done
: > "$STUB_LOG"
refresh_req --json
ok "no eligible repository with fresh local reports returns fresh" "[ $RC = 0 ] && jq -e '.result == \"fresh\"' '$T/ref.out' >/dev/null 2>&1 && [ ! -s '$STUB_LOG' ]"

reset_env
jq -n '{enabled:true,repositories:{"Acme Storefront":{github:"acme/storefront",slug:"storefront"},"Acme Billing":{github:"acme/billing",slug:"billing"}}}' > "$SF/intake-policy.json"
refresh_req --json; wait_done
jq -n '{enabled:true,repositories:{"Acme Storefront":{github:"acme/storefront",slug:"storefront"}}}' > "$SF/intake-policy.json"
show_req
ok "show hides merge rows for repositories no longer in the policy" "jq -e '.slowReports.mergeTimes.repositories | length == 1 and .[0].repository == \"storefront\"' '$T/show.out' >/dev/null 2>&1"
STATE_SHA=$(shasum "$SF/state/reports/state.json" | cut -d' ' -f1)
refresh_req --json
STATE_SHA_AFTER=$(shasum "$SF/state/reports/state.json" | cut -d' ' -f1)
ok "a fresh refresh request leaves state.json byte-identical" "jq -e '.result == \"fresh\"' '$T/ref.out' >/dev/null 2>&1 && [ \"$STATE_SHA\" = \"$STATE_SHA_AFTER\" ] && jq -e '.reports.mergeTimes.repositories | length == 2' '$SF/state/reports/state.json' >/dev/null 2>&1"
jq -n '{enabled:true,linear:{excludedProjects:["Acme Storefront"]},repositories:{"Acme Storefront":{github:"acme/storefront",slug:"storefront"}}}' > "$SF/intake-policy.json"
show_req
ok "show hides merge rows for projects added to excludedProjects" "jq -e '.slowReports.mergeTimes.repositories | length == 0' '$T/show.out' >/dev/null 2>&1"
STATE_SHA=$(shasum "$SF/state/reports/state.json" | cut -d' ' -f1)
refresh_req --json
STATE_SHA_AFTER=$(shasum "$SF/state/reports/state.json" | cut -d' ' -f1)
ok "a fresh refresh request leaves excluded project rows in state.json" "jq -e '.result == \"fresh\"' '$T/ref.out' >/dev/null 2>&1 && [ \"$STATE_SHA\" = \"$STATE_SHA_AFTER\" ] && jq -e '.reports.mergeTimes.repositories | length == 2' '$SF/state/reports/state.json' >/dev/null 2>&1"

echo "--- 5. failures keep the last good result"
reset_env
refresh_req --json; wait_done
# Use a distinct old time that is still old enough to be due.
OLD_T=$(utc_ago 30 M)
jq --arg ts "$OLD_T" '.reports.tokens.good.calculatedAt = $ts | .reports.tokens.attemptAt = $ts' "$SF/state/reports/state.json" > "$SF/state/reports/state.json.tmp" && mv "$SF/state/reports/state.json.tmp" "$SF/state/reports/state.json"
printf 'not json\n' > "$T/usage-bad.json"
printf '{"unexpected":true}\n' > "$T/usage-wrong.json"
for mode in nonzero invalid wrong; do
  case "$mode" in
    nonzero) printf '#!/bin/bash\necho "usage $*" >> "$STUB_LOG"\nexit 3\n' > "$T/bin/usage.sh";;
    invalid) cat > "$T/bin/usage.sh" <<'S'
#!/bin/bash
echo "usage $*" >> "$STUB_LOG"
cat "$T/usage-bad.json"
S
;;
    wrong) cat > "$T/bin/usage.sh" <<'S'
#!/bin/bash
echo "usage $*" >> "$STUB_LOG"
cat "$T/usage-wrong.json"
S
;;
  esac
  chmod +x "$T/bin/usage.sh"
  jq --arg ts "$(utc_ago 30 M)" '.reports.tokens.attemptAt = $ts | .reports.conversationSize.attemptAt = $ts' "$SF/state/reports/state.json" > "$SF/state/reports/state.json.tmp" && mv "$SF/state/reports/state.json.tmp" "$SF/state/reports/state.json"
  refresh_req --json; wait_done
  show_req
  ok "tokens $mode failure keeps old data, real age and problem" "jq -e --arg old '$OLD_T' '.slowReports.tokens.state == \"ok\" and .slowReports.tokens.calculatedAt == \$old and .slowReports.tokens.ageSeconds >= 1700 and .slowReports.tokens.problem == \"report failed\" and .slowReports.tokens.data.totals.total == 100' '$T/show.out' >/dev/null 2>&1"
done
# An empty usage answer with no readable source is a failed report, not a good result with null totals.
jq --arg ts "$(utc_ago 30 M)" '.reports.tokens.attemptAt = $ts | .reports.conversationSize.attemptAt = $ts' "$SF/state/reports/state.json" > "$SF/state/reports/state.json.tmp" && mv "$SF/state/reports/state.json.tmp" "$SF/state/reports/state.json"
cat > "$T/bin/usage.sh" <<'S'
#!/bin/bash
echo "usage $*" >> "$STUB_LOG"
printf '%s' '{"days":7,"cutoff":"2026-12-24T00:00:00Z","merged_prs":0,"complete":false,"totals":null,"per_merged_pr":null,"rows":[],"unmatched":[],"cost":{"estimate":true,"prices":{"checked":"2026-12-29"},"totals":null}}'
S
chmod +x "$T/bin/usage.sh"
refresh_req --json; wait_done
show_req
TODAY_NOW=$(date -u +%Y-%m-%d)
ok "an empty usage answer with null totals is a failed report and keeps the last good totals" "jq -e --arg old '$OLD_T' '.slowReports.tokens.state == \"ok\" and .slowReports.tokens.calculatedAt == \$old and .slowReports.tokens.problem == \"report failed\" and .slowReports.tokens.data.totals.total == 100' '$T/show.out' >/dev/null 2>&1 && jq -e --arg d '$TODAY_NOW' '([.factory[] | select(.day == \$d)][0].tokens.total) == 100' '$SF/state/reports/history.json' >/dev/null 2>&1"
# One failed repository does not affect another.
write_stubs
jq -n '{enabled:true,repositories:{"Acme Storefront":{github:"acme/storefront",slug:"storefront"},"Acme Billing":{github:"acme/billing",slug:"billing"}}}' > "$SF/intake-policy.json"
reset_env
jq -n '{enabled:true,repositories:{"Acme Storefront":{github:"acme/storefront",slug:"storefront"},"Acme Billing":{github:"acme/billing",slug:"billing"}}}' > "$SF/intake-policy.json"
refresh_req --json; wait_done
backdate_reports 90
cat > "$T/bin/merge-metrics.sh" <<'S'
#!/bin/bash
echo "merge $*" >> "$STUB_LOG"
case "$*" in
  *"--project Acme Storefront"*) printf '%s' '{"project":"x","repo":"acme/storefront","merged":3,"truncated":false,"updates_from_main":{"value":1},"ci_runs":{"value":2},"runner_queue_wait_seconds":{"mean":1,"median":1,"p90":2},"approvals":{"kept":0,"cancelled":0},"open_to_merge_seconds":{"median":1,"p90":2},"approval_to_merge_seconds":{"median":1,"p90":2}}';;
  *) echo "simulated merge failure" >&2; exit 1;;
esac
S
chmod +x "$T/bin/merge-metrics.sh"
refresh_req --json; wait_done
show_req
ok "one failed repository leaves the other repository ok while keeping its last good data" "jq -e '([.slowReports.mergeTimes.repositories[] | select(.repository == \"storefront\")][0].state == \"ok\") and ([.slowReports.mergeTimes.repositories[] | select(.repository == \"billing\")][0].state == \"ok\") and ([.slowReports.mergeTimes.repositories[] | select(.repository == \"billing\")][0].problem == \"report failed\") and ([.slowReports.mergeTimes.repositories[] | select(.repository == \"billing\")][0].data.sampled == 3)' '$T/show.out' >/dev/null 2>&1"
write_stubs

echo "--- 6. step and total time limits"
reset_env
rm -f "$T/step-child.pid"
cat > "$T/bin/usage.sh" <<'S'
#!/bin/bash
echo "usage $*" >> "$STUB_LOG"
sleep 30 &
echo $! > "$T/step-child.pid"
sleep 30
S
chmod +x "$T/bin/usage.sh"
start_ms=$(_now_ms)
export FACTORY_REPORTS_STEP_TIMEOUT=1
refresh_req --json; wait_done
elapsed_ms=$(( $(_now_ms) - start_ms ))
sleep 0.2
# shellcheck disable=SC2034 # step_dead is read inside eval
if [ -f "$T/step-child.pid" ] && ! kill -0 "$(cat "$T/step-child.pid")" 2>/dev/null; then step_dead=1; else step_dead=0; fi
show_req
ok "a step over its limit is killed with its child processes" "[ $elapsed_ms -ge 900 ] && [ $elapsed_ms -le 20000 ] && [ \$step_dead = 1 ]"
ok "a timed out step keeps the old state and sets the timeout reason" "jq -e '.slowReports.tokens.state == \"unavailable\" and .slowReports.tokens.problem == \"report took too long\"' '$T/show.out' >/dev/null 2>&1"
unset FACTORY_REPORTS_STEP_TIMEOUT

reset_env
rm -f "$T/trap-child.pid"
cat > "$T/bin/usage.sh" <<'S'
#!/bin/bash
echo "usage $*" >> "$STUB_LOG"
( trap '' TERM; sleep 30 ) &
echo $! > "$T/trap-child.pid"
sleep 30
S
chmod +x "$T/bin/usage.sh"
export FACTORY_REPORTS_STEP_TIMEOUT=1
refresh_req --json; wait_done
sleep 0.2
# shellcheck disable=SC2034 # trap_dead is read inside eval
if [ -f "$T/trap-child.pid" ] && ! kill -0 "$(cat "$T/trap-child.pid")" 2>/dev/null; then trap_dead=1; else trap_dead=0; fi
ok "a timed out step kills descendants that ignore TERM" "[ \$trap_dead = 1 ]"
unset FACTORY_REPORTS_STEP_TIMEOUT

reset_env
: > "$STUB_LOG"
cat > "$T/bin/usage.sh" <<'S'
#!/bin/bash
echo "usage $*" >> "$STUB_LOG"
sleep 30
S
chmod +x "$T/bin/usage.sh"
export FACTORY_REPORTS_TOTAL_TIMEOUT=1
refresh_req --json; wait_done
show_req
ok "the total limit stops the remaining steps" "jq -e '.refresh.outcome == \"timeout\"' '$SF/state/reports/state.json' >/dev/null 2>&1 && [ \"$(calls context)\" = 0 ] && [ \"$(calls merge)\" = 0 ] && jq -e '.slowReports.tokens.problem == \"report took too long\" and .slowReports.conversationSize.problem == \"report took too long\"' '$T/show.out' >/dev/null 2>&1"
unset FACTORY_REPORTS_TOTAL_TIMEOUT
write_stubs

echo "--- 7. stopped refresh"
for sig in TERM KILL; do
  reset_env
  refresh_req --json; wait_done
  OLD_STOP=$(utc_ago 30 M)
  jq --arg ts "$OLD_STOP" '.reports.tokens.good.calculatedAt = $ts | .reports.tokens.attemptAt = $ts | .reports.conversationSize.good.calculatedAt = $ts | .reports.conversationSize.attemptAt = $ts' "$SF/state/reports/state.json" > "$SF/state/reports/state.json.tmp" && mv "$SF/state/reports/state.json.tmp" "$SF/state/reports/state.json"
  rm -f "$T/stop-child.pid" "$T/runner.pid"
  cat > "$T/bin/usage.sh" <<'S'
#!/bin/bash
echo "usage $*" >> "$STUB_LOG"
ps -o ppid= -p $$ 2>/dev/null | tr -d ' ' > "$T/limiter.pid"
sleep 30 &
echo $! > "$T/stop-child.pid"
while :; do sleep 1; done
S
  chmod +x "$T/bin/usage.sh"
  refresh_req --json
  wait_for 5 test -f "$T/stop-child.pid"
  # The runner is the parent of the step limiter, which is the parent of the stub.
  LIMIT_PID=$(cat "$T/limiter.pid" 2>/dev/null)
  RUNNER_PID=$(ps -o ppid= -p "$LIMIT_PID" 2>/dev/null | tr -d ' ')
  if [ -n "$RUNNER_PID" ]; then kill -"$sig" "$RUNNER_PID" 2>/dev/null || true; fi
  STOP_CHILD_PID=$(cat "$T/stop-child.pid" 2>/dev/null)
  wait_for 5 bash -c "! kill -0 '$STOP_CHILD_PID' 2>/dev/null" || true
  wait_for 5 bash -c "if [ -f '$SF/state/reports/refresh.lock' ]; then ! '$T/bin/reports.sh' show --json --days 7 2>/dev/null | jq -e '.refresh.running == true' >/dev/null 2>&1; else true; fi" || true
  sleep 0.3
  show_req
  # shellcheck disable=SC2034 # stop_dead is read inside eval
  if [ -f "$T/stop-child.pid" ] && ! kill -0 "$(cat "$T/stop-child.pid")" 2>/dev/null; then stop_dead=1; else stop_dead=0; fi
  ok "$sig on the runner leaves no child process and releases the lock" "[ \$stop_dead = 1 ] && jq -e '.refresh.running == false' '$T/show.out' >/dev/null 2>&1"
  ok "$sig shows stopped and keeps the last good result with its real age" "jq -e --arg old '$OLD_STOP' '.refresh.outcome == \"stopped\" and .slowReports.tokens.state == \"ok\" and .slowReports.tokens.calculatedAt == \$old and .slowReports.tokens.ageSeconds >= 1700 and .slowReports.tokens.problem == \"refresh stopped before it finished\"' '$T/show.out' >/dev/null 2>&1"
  # Make the local reports fresh again so the merge repository read limit is what decides.
  NOW_FRESH=$(date -u +%FT%TZ)
  jq --arg ts "$NOW_FRESH" '.reports.tokens.attemptAt = $ts | .reports.tokens.good.calculatedAt = $ts | .reports.conversationSize.attemptAt = $ts | .reports.conversationSize.good.calculatedAt = $ts' "$SF/state/reports/state.json" > "$SF/state/reports/state.json.tmp" && mv "$SF/state/reports/state.json.tmp" "$SF/state/reports/state.json"
  : > "$STUB_LOG"
  refresh_req --json
  ok "$sig with fresh local reports does not read the repository again" "jq -e '.result == \"fresh\"' '$T/ref.out' >/dev/null 2>&1 && [ \"$(calls usage)\" = 0 ] && [ \"$(calls merge)\" = 0 ]"
done
write_stubs

echo "--- 8. old result keeps its real age"
reset_env
refresh_req --json; wait_done
OLD3=$(utc_ago 3 d)
jq --arg ts "$OLD3" '
  .reports.tokens.good.calculatedAt = $ts | .reports.tokens.attemptAt = $ts
  | .reports.conversationSize.good.calculatedAt = $ts | .reports.conversationSize.attemptAt = $ts
  | .reports.mergeTimes.repositories |= map(.good.calculatedAt = $ts | .attemptAt = $ts)
' "$SF/state/reports/state.json" > "$SF/state/reports/state.json.tmp" && mv "$SF/state/reports/state.json.tmp" "$SF/state/reports/state.json"
show_req
ok "a 3 day old result is shown with its real age" "jq -e '.slowReports.tokens.state == \"ok\" and .slowReports.tokens.ageSeconds >= 259000 and .slowReports.tokens.calculatedAt == \"$OLD3\"' '$T/show.out' >/dev/null 2>&1"

echo "--- 9. no half-written read"
reset_env
NOW_QUICK=$(utc_ago 5 M)
printf '{"time":"%s","project":"Acme Storefront","issue":"ENG-1","stage":"dev","event":"worker_start","model":"acme/dev-a","dispatch":"d1"}\n{"time":"%s","project":"Acme Storefront","issue":"ENG-1","stage":"merge","event":"merged","pr":1}\n' "$NOW_QUICK" "$NOW_QUICK" > "$SF/logs/factory.jsonl"
printf '{"ts":"%s","repo":"acme/storefront","pr":1,"scorer":"scope-adherence","judge_model":"acme/judge-a","builder_model":"acme/dev-a","label":"good","score":4,"evidence":""}\n' "$NOW_QUICK" > "$SF/logs/scores.jsonl"
export USAGE_BEFORE="$T/slow-before.sh"
refresh_req --json
: > "$T/badread"
for i in $(seq 1 40); do
  "$T/bin/reports.sh" show --json --days 7 > "$T/loop.out" 2>/dev/null || { printf x >> "$T/badread"; break; }
  jq -e 'type == "object" and (.reports.workers.state | type) == "string"' "$T/loop.out" >/dev/null 2>&1 || printf x >> "$T/badread"
  sleep 0.03
done
wait_done
ok "show in a loop during a refresh always gives valid JSON" "[ ! -s '$T/badread' ]"
printf 'leftover\n' > "$SF/state/reports/state.json.tmp.99999"
show_req
ok "a leftover temporary file is ignored" "[ $SHOW_RC = 0 ] && jq -e '.slowReports.tokens.state == \"ok\"' '$T/show.out' >/dev/null 2>&1"
cp "$SF/state/reports/state.json" "$T/state-before-broken.json"
printf '{"broken":' > "$SF/state/reports/state.json"
show_req
ok "a broken state file gives slowReports unavailable and leaves the other reports ok" "jq -e '.slowReports == \"unavailable\" and .reports.workers.state == \"ok\" and .reports.mergedPullRequests.state == \"ok\" and .reports.scores.state == \"ok\"' '$T/show.out' >/dev/null 2>&1"
rm -f "$T/state-before-broken.json"
unset USAGE_BEFORE
refresh_req --json; wait_done
ok "a broken state file is renamed to state.json.bad and a new state is started" "[ $RC = 0 ] && [ -f '$SF/state/reports/state.json.bad' ] && jq -e 'type == \"object\" and (.reports | type) == \"object\"' '$SF/state/reports/state.json' >/dev/null 2>&1"
printf '{"not":"history"}\n' > "$SF/state/reports/history.json"
refresh_req --json --daily; wait_done
ok "a broken history file is renamed to history.json.bad and a new history is started" "[ $RC = 0 ] && [ -f '$SF/state/reports/history.json.bad' ] && jq -e '(.factory | type) == \"array\" and (.repositories | type) == \"array\"' '$SF/state/reports/history.json' >/dev/null 2>&1"

echo "--- 10. history"
reset_env
refresh_req --json; wait_done
jq '.lastDailyDay = null' "$SF/state/reports/state.json" > "$SF/state/reports/state.json.tmp" && mv "$SF/state/reports/state.json.tmp" "$SF/state/reports/state.json"
backdate_reports 15
refresh_req --json; wait_done
H_TODAY=$(date -u +%Y-%m-%d)
ok "two refreshes on one day keep one factory entry and one entry per repository" "jq -e --arg d '$H_TODAY' '([.factory[] | select(.day == \$d)] | length) == 1 and ([.repositories[] | select(.day == \$d and .repository == \"storefront\")] | length) == 1' '$SF/state/reports/history.json' >/dev/null 2>&1"
show_req
ok "history has 7 factory days oldest first with missing days marked" "jq -e '(.history.factory) as \$f | (\$f | length) == 7 and \$f[0].day < \$f[6].day and ([\$f[] | select(.missing == true)] | length) >= 1 and ([\$f[] | select(.day == \"$H_TODAY\")][0].missing == false)' '$T/show.out' >/dev/null 2>&1"
ok "history repository rows cover each requested day and mark missing days" "jq -e '(.history.repositories) as \$r | (\$r | length) == 7 and ([\$r[] | select(.missing == true)] | length) >= 1 and ([\$r[] | select(.day == \"$H_TODAY\")][0].missing == false)' '$T/show.out' >/dev/null 2>&1"
# Today's entry is filled from a stored result that is still fresh after midnight.
jq --arg d "$H_TODAY" '.factory = [.factory[] | select(.day != $d)] | .repositories = [.repositories[] | select(.day != $d)]' "$SF/state/reports/history.json" > "$SF/state/reports/history.json.tmp" && mv "$SF/state/reports/history.json.tmp" "$SF/state/reports/history.json"
: > "$STUB_LOG"
refresh_req --json --daily; wait_done
ok "a daily refresh just after midnight fills today from a fresh stored result" "jq -e --arg d '$H_TODAY' '([.factory[] | select(.day == \$d)] | length) == 1 and ([.repositories[] | select(.day == \$d)] | length) == 1' '$SF/state/reports/history.json' >/dev/null 2>&1 && [ \"$(calls usage)\" = 0 ] && [ \"$(calls merge)\" = 0 ]"
# A recent failed attempt does not make a stale good result fresh for today's history.
reset_env
refresh_req --json; wait_done
OLD3=$(utc_ago 3 d)
FAIL_LOCAL=$(utc_ago 5 M)
FAIL_REPO=$(utc_ago 20 M)
jq --arg old "$OLD3" --arg fail_local "$FAIL_LOCAL" --arg fail_repo "$FAIL_REPO" '
  .reports.tokens.good.calculatedAt = $old | .reports.tokens.attemptAt = $fail_local
  | .reports.tokens.outcome = "failed" | .reports.tokens.problem = "report failed"
  | .reports.conversationSize.good.calculatedAt = $old | .reports.conversationSize.attemptAt = $fail_local
  | .reports.conversationSize.outcome = "failed" | .reports.conversationSize.problem = "report failed"
  | .reports.mergeTimes.repositories |= map(
      .good.calculatedAt = $old | .attemptAt = $fail_repo
      | .outcome = "failed" | .problem = "report failed")
' "$SF/state/reports/state.json" > "$SF/state/reports/state.json.tmp" && mv "$SF/state/reports/state.json.tmp" "$SF/state/reports/state.json"
jq --arg d "$H_TODAY" '.factory = [.factory[] | select(.day != $d)] | .repositories = [.repositories[] | select(.day != $d)]' "$SF/state/reports/history.json" > "$SF/state/reports/history.json.tmp" && mv "$SF/state/reports/history.json.tmp" "$SF/state/reports/history.json"
: > "$STUB_LOG"
refresh_req --json --daily; wait_done
ok "a failed attempt with a stale good result does not fill today's history" "jq -e --arg d '$H_TODAY' '([.factory[] | select(.day == \$d)] | length) == 0 and ([.repositories[] | select(.day == \$d)] | length) == 0' '$SF/state/reports/history.json' >/dev/null 2>&1 && [ \"$(calls usage)\" = 0 ] && [ \"$(calls merge)\" = 0 ]"
show_req
ok "days without data after a failed attempt are marked missing" "jq -e --arg d '$H_TODAY' '([.history.factory[] | select(.day == \$d)][0] | .missing == true and .tokens == null and .conversationSize == null) and ([.history.repositories[] | select(.day == \$d)][0] | .missing == true and .mergeTimes == null)' '$T/show.out' >/dev/null 2>&1"
# 401 days are cut to 400.
reset_env
mkdir -p "$SF/state/reports"
jq -n --arg today "$(date -u +%Y-%m-%d)" '
  (($today + "T00:00:00Z") | fromdateiso8601) as $e
  | {schemaVersion:1, note:"x", factory:[range(0;401) as $i | {day:(($e - (400 - $i) * 86400) | strftime("%Y-%m-%d")), tokens:null, cost:null, conversationSize:null}], repositories:[]}
' > "$SF/state/reports/history.json"
refresh_req --json; wait_done
ok "history 401 days is cut to the newest 400 days" "jq -e '.factory | length == 400' '$SF/state/reports/history.json' >/dev/null 2>&1"
# A refresh that crosses UTC midnight records each result under its calculation day.
reset_env
mkdir -p "$SF/state/reports"
PREV_DAY="2026-12-31"
NEW_DAY="2027-01-01"
START_EPOCH=$(iso_epoch "2026-12-31T23:59:50Z")
ADVANCE_EPOCH=$(iso_epoch "2027-01-01T00:00:01Z")
printf '%s\n' "$START_EPOCH" > "$T/fake-clock"
export FAKE_CLOCK_FILE="$T/fake-clock"
cat > "$T/advance-clock.sh" <<EOS
#!/bin/bash
printf '%s\n' "$ADVANCE_EPOCH" > "\$FAKE_CLOCK_FILE"
EOS
chmod +x "$T/advance-clock.sh"
export USAGE_BEFORE="$T/advance-clock.sh"
jq -n --arg day "$PREV_DAY" '
  {schemaVersion:1, note:"x",
   factory:[{day:$day, tokens:{total:999}, cost:{totalUsd:9.99, perMergedPullRequestUsd:4.99, unpricedTokens:7}, conversationSize:{complete:true, limit:200000, workers:{measured:9}, leads:{measured:9}}}],
   repositories:[{day:$day, project:"Acme Storefront", repository:"storefront", mergeTimes:{sampled:7, truncated:false}}]}
' > "$SF/state/reports/history.json"
refresh_req --json
wait_done
ok "a refresh that crosses UTC midnight keeps the previous day's factory and repository history" "jq -e --arg d '$PREV_DAY' '([.factory[] | select(.day == \$d)][0].tokens.total) == 999 and ([.factory[] | select(.day == \$d)][0].conversationSize.workers.measured) == 9 and ([.repositories[] | select(.day == \$d and .repository == \"storefront\")][0].mergeTimes.sampled) == 7' '$SF/state/reports/history.json' >/dev/null 2>&1"
ok "a refresh that crosses UTC midnight records each result under its calculation day" "jq -e --arg d '$NEW_DAY' '([.factory[] | select(.day == \$d)][0].tokens.total) == 100 and ([.factory[] | select(.day == \$d)][0].conversationSize.workers.measured) == 1 and ([.repositories[] | select(.day == \$d and .repository == \"storefront\")][0].mergeTimes.sampled) == 3' '$SF/state/reports/history.json' >/dev/null 2>&1"
# A daily refresh after midnight fills the new day from a still fresh result calculated the previous day.
unset USAGE_BEFORE
reset_env
mkdir -p "$SF/state/reports"
FILL_PREV_DAY="2027-01-01"
FILL_NEW_DAY="2027-01-02"
BEFORE_MIDNIGHT=$(iso_epoch "2027-01-01T23:55:00Z")
AFTER_MIDNIGHT=$(iso_epoch "2027-01-02T00:02:00Z")
printf '%s\n' "$BEFORE_MIDNIGHT" > "$T/fake-clock"
export FAKE_CLOCK_FILE="$T/fake-clock"
refresh_req --json; wait_done
ok "a refresh before UTC midnight writes its results under that day" "jq -e --arg d '$FILL_PREV_DAY' '([.factory[] | select(.day == \$d)] | length) == 1 and ([.repositories[] | select(.day == \$d and .repository == \"storefront\")] | length) == 1' '$SF/state/reports/history.json' >/dev/null 2>&1"
jq --arg d "$FILL_PREV_DAY" '(.factory |= map(if .day == $d then .tokens.total = 999 else . end)) | (.repositories |= map(if .day == $d then .mergeTimes.sampled = 7 else . end))' "$SF/state/reports/history.json" > "$SF/state/reports/history.json.tmp" && mv "$SF/state/reports/history.json.tmp" "$SF/state/reports/history.json"
printf '%s\n' "$AFTER_MIDNIGHT" > "$T/fake-clock"
: > "$STUB_LOG"
refresh_req --json --daily; wait_done
ok "a daily refresh after midnight fills today from a still fresh result calculated the previous day" "jq -e --arg p '$FILL_PREV_DAY' --arg d '$FILL_NEW_DAY' '([.factory[] | select(.day == \$p)][0].tokens.total) == 999 and ([.repositories[] | select(.day == \$p and .repository == \"storefront\")][0].mergeTimes.sampled) == 7 and ([.factory[] | select(.day == \$d)] | length) == 1 and ([.factory[] | select(.day == \$d)][0].tokens.total) == 100 and ([.factory[] | select(.day == \$d)][0].conversationSize.workers.measured) == 1 and ([.repositories[] | select(.day == \$d and .repository == \"storefront\")][0].mergeTimes.sampled) == 3' '$SF/state/reports/history.json' >/dev/null 2>&1 && [ \"\$(calls usage)\" = 0 ] && [ \"\$(calls context)\" = 0 ] && [ \"\$(calls merge)\" = 0 ]"
# A long merge read after the due check does not age out the fill for the new day.
reset_env
mkdir -p "$SF/state/reports"
jq -n '{enabled:true,repositories:{"Acme Storefront":{github:"acme/storefront",slug:"storefront"},"Acme Billing":{github:"acme/billing",slug:"billing"}}}' > "$SF/intake-policy.json"
STALE_PREV_DAY="2027-01-01"
STALE_NEW_DAY="2027-01-02"
STALE_START=$(iso_epoch "2027-01-01T23:55:00Z")
STALE_DUE=$(iso_epoch "2027-01-02T00:02:00Z")
STALE_LATE=$(iso_epoch "2027-01-02T00:05:00Z")
printf '%s\n' "$STALE_START" > "$T/fake-clock"
export FAKE_CLOCK_FILE="$T/fake-clock"
refresh_req --json; wait_done
jq --arg d "$STALE_PREV_DAY" '(.factory |= map(if .day == $d then .tokens.total = 777 else . end)) | (.repositories |= map(if .day == $d and .repository == "storefront" then .mergeTimes.sampled = 8 else . end))' "$SF/state/reports/history.json" > "$SF/state/reports/history.json.tmp" && mv "$SF/state/reports/history.json.tmp" "$SF/state/reports/history.json"
jq '
  .reports.mergeTimes.repositories |= map(
    if .repository == "storefront" then .attemptAt = "2027-01-01T23:05:00Z" | .good.calculatedAt = "2027-01-01T23:05:00Z"
    else .attemptAt = "2027-01-01T22:00:00Z" | .good.calculatedAt = "2027-01-01T22:00:00Z" end)
' "$SF/state/reports/state.json" > "$SF/state/reports/state.json.tmp" && mv "$SF/state/reports/state.json.tmp" "$SF/state/reports/state.json"
cat > "$T/late-clock.sh" <<EOS
#!/bin/bash
printf '%s\n' "$STALE_LATE" > "\$FAKE_CLOCK_FILE"
EOS
chmod +x "$T/late-clock.sh"
export MERGE_BEFORE="$T/late-clock.sh"
printf '%s\n' "$STALE_DUE" > "$T/fake-clock"
: > "$STUB_LOG"
refresh_req --json --daily; wait_done
ok "a long merge read after the due check still fills the new day from a result that was fresh at the due check" "jq -e --arg p '$STALE_PREV_DAY' --arg d '$STALE_NEW_DAY' '([.factory[] | select(.day == \$p)][0].tokens.total) == 777 and ([.repositories[] | select(.day == \$p and .repository == \"storefront\")][0].mergeTimes.sampled) == 8 and ([.factory[] | select(.day == \$d)] | length) == 1 and ([.factory[] | select(.day == \$d)][0].tokens.total) == 100 and ([.factory[] | select(.day == \$d)][0].conversationSize.workers.measured) == 1 and ([.repositories[] | select(.day == \$d and .repository == \"storefront\")][0].mergeTimes.sampled) == 3 and ([.repositories[] | select(.day == \$d and .repository == \"billing\")][0].mergeTimes.sampled) == 3' '$SF/state/reports/history.json' >/dev/null 2>&1 && [ \"\$(calls usage)\" = 0 ] && [ \"\$(calls context)\" = 0 ] && [ \"\$(calls merge)\" = 1 ] && grep -q 'merge --project Acme Billing ' '$STUB_LOG'"
unset MERGE_BEFORE
unset USAGE_BEFORE FAKE_CLOCK_FILE

echo "--- 11. cost"
reset_env
refresh_req --json; wait_done
show_req
ok "cost is passed on labelled as an estimate at list price" "jq -e '.slowReports.tokens.data.cost.state == \"ok\" and .slowReports.tokens.data.cost.label == \"estimate at list price\" and .slowReports.tokens.data.cost.totalUsd == 1.25 and .slowReports.tokens.data.cost.perMergedPullRequestUsd == 0.625 and .slowReports.tokens.data.cost.unpricedTokens == 5 and .slowReports.tokens.data.cost.pricesCheckedAt == \"2026-12-29\"' '$T/show.out' >/dev/null 2>&1"
cat > "$T/bin/usage.sh" <<'S'
#!/bin/bash
echo "usage $*" >> "$STUB_LOG"
printf '%s' '{"days":7,"cutoff":"2026-12-24T00:00:00Z","merged_prs":2,"complete":true,"totals":{"fresh_input":10,"cache_write":20,"cache_read":30,"output":40,"total":100},"per_merged_pr":{"all":{"fresh_input":5,"cache_write":10,"cache_read":15,"output":20,"total":50},"merged":{"fresh_input":5,"cache_write":10,"cache_read":15,"output":20,"total":50},"not_merged":{"fresh_input":0,"cache_write":0,"cache_read":0,"output":0,"total":0},"coordination":{"fresh_input":0,"cache_write":0,"cache_read":0,"output":0,"total":0},"unmatched":{"fresh_input":0,"cache_write":0,"cache_read":0,"output":0,"total":0}},"rows":[{"group":"merged","stage":"dev","model":"acme/dev-a","fresh_input":10,"cache_write":20,"cache_read":30,"output":40,"total":100}]}'
S
chmod +x "$T/bin/usage.sh"
backdate_local 15
refresh_req --json; wait_done
show_req
ok "a usage answer with no cost gives not available with null numbers" "jq -e '.slowReports.tokens.data.cost.state == \"unavailable\" and .slowReports.tokens.data.cost.label == \"not available\" and .slowReports.tokens.data.cost.totalUsd == null and .slowReports.tokens.data.cost.perMergedPullRequestUsd == null and .slowReports.tokens.data.cost.unpricedTokens == null and .slowReports.tokens.data.cost.pricesCheckedAt == null' '$T/show.out' >/dev/null 2>&1"
write_stubs

echo "--- 12. GitHub reserve"
reset_env
echo low > "$T/rate_mode"
refresh_req --json; wait_done
show_req
ok "a low GitHub limit skips the repository read with the fixed reason" "[ \"$(calls merge)\" = 0 ] && jq -e '([.slowReports.mergeTimes.repositories[] | select(.repository == \"storefront\")][0] | .state == \"unavailable\" and .problem == \"GitHub limit is low\")' '$T/show.out' >/dev/null 2>&1"
reset_env
echo 2499 > "$T/rate_mode"
refresh_req --json; wait_done
show_req
ok "2499 GitHub calls left skips the repository read" "[ \"$(calls merge)\" = 0 ] && jq -e '([.slowReports.mergeTimes.repositories[] | select(.repository == \"storefront\")][0] | .state == \"unavailable\" and .problem == \"GitHub limit is low\")' '$T/show.out' >/dev/null 2>&1"
reset_env
echo 2500 > "$T/rate_mode"
refresh_req --json; wait_done
ok "2500 GitHub calls left reads the repository" "grep -q 'merge --project Acme Storefront ' '$STUB_LOG' && jq -e '.refresh.outcome == \"ok\"' '$SF/state/reports/state.json' >/dev/null 2>&1"
reset_env
echo fail > "$T/rate_mode"
refresh_req --json; wait_done
show_req
ok "an unreadable GitHub limit skips the repository read with the fixed reason" "[ \"$(calls merge)\" = 0 ] && jq -e '([.slowReports.mergeTimes.repositories[] | select(.repository == \"storefront\")][0] | .problem == \"GitHub limit is low\")' '$T/show.out' >/dev/null 2>&1"
reset_env
echo hang > "$T/rate_mode"
export FACTORY_REPORTS_TOTAL_TIMEOUT=3
export FACTORY_REPORTS_STEP_TIMEOUT=2
start_ms=$(_now_ms)
refresh_req --json
# shellcheck disable=SC2034 # first_result is read inside eval
first_result=$(jq -r '.result // empty' "$T/ref.out" 2>/dev/null)
refresh_req --json
# shellcheck disable=SC2034 # second_result is read inside eval
second_result=$(jq -r '.result // empty' "$T/ref.out" 2>/dev/null)
wait_done
elapsed_ms=$(( $(_now_ms) - start_ms ))
show_req
ok "a hung GitHub rate-limit probe is stopped by the limit and releases the lock" "[ \"\$first_result\" = started ] && [ \"\$second_result\" = running ] && [ \$elapsed_ms -le 15000 ] && jq -e '.refresh.running == false and .refresh.outcome == \"timeout\"' '$T/show.out' >/dev/null 2>&1 && jq -e '([.slowReports.mergeTimes.repositories[] | select(.repository == \"storefront\")][0] | .state == \"unavailable\" and .problem == \"GitHub limit is low\")' '$T/show.out' >/dev/null 2>&1 && [ \"$(calls merge)\" = 0 ]"
unset FACTORY_REPORTS_TOTAL_TIMEOUT FACTORY_REPORTS_STEP_TIMEOUT
reset_env
jq -n '{enabled:true,repositories:{"GitLab App":{forge:"gitlab",host:"gitlab.example.com",project:"acme/app",slug:"app"}}}' > "$SF/intake-policy.json"
refresh_req --json; wait_done
ok "GitLab is still read when cr_rate_left is unsupported" "grep -q 'merge --project GitLab App ' '$STUB_LOG' && jq -e '.refresh.outcome == \"ok\"' '$SF/state/reports/state.json' >/dev/null 2>&1"

echo "--- 13. low priority"
reset_env
export NICE_FILE="$T/nice.txt"
refresh_req --json; wait_done
NICE_VALUE=$(cat "$T/nice.txt" 2>/dev/null)
# macOS has niceness 20, so the runner targets 19 without lowering an already lower-priority parent.
PARENT_NICE=$(ps -o nice= -p $$ 2>/dev/null | tr -d ' ')
case "$PARENT_NICE" in ''|*[!0-9-]*) PARENT_NICE=0;; esac
NICE_EXPECTED=$(( PARENT_NICE > 19 ? PARENT_NICE : 19 ))
ok "the report step runs at nice 19" "[ \"$NICE_VALUE\" = \"$NICE_EXPECTED\" ]"
unset NICE_FILE

echo "--- 14. no side records or Orca call"
reset_env
refresh_req --json; wait_done
ok "no state/running record, factory lock, check ticket or orca call is created" "[ -z \"\$(find '$SF/state/running' -type f 2>/dev/null)\" ] && [ -z \"\$(find '$SF/state/locks' -mindepth 1 2>/dev/null)\" ] && [ -z \"\$(find '$SF/state/checks' -type f 2>/dev/null)\" ] && ! grep -q '^orca ' '$STUB_LOG'"

echo "--- 15. daily refresh"
reset_env
refresh_req --json --daily; wait_done
refresh_req --json --daily
ok "the second daily request that UTC day is not-due" "[ $RC = 0 ] && jq -e '.result == \"not-due\"' '$T/ref.out' >/dev/null 2>&1"
ok "a daily run saved the UTC day when it started" "jq -e --arg d '$(date -u +%Y-%m-%d)' '.lastDailyDay == \$d' '$SF/state/reports/state.json' >/dev/null 2>&1"
reset_env
export USAGE_BEFORE="$T/slow-before.sh"
refresh_req --json
refresh_req --json --daily
ok "a running request does not use up the daily day" "[ $RC = 0 ] && jq -e '.result == \"running\"' '$T/ref.out' >/dev/null 2>&1 && jq -e '.lastDailyDay == null' '$SF/state/reports/state.json' >/dev/null 2>&1"
wait_done
refresh_req --json --daily
ok "after the running request ends a daily request still starts" "jq -e '.result == \"started\"' '$T/ref.out' >/dev/null 2>&1"
unset USAGE_BEFORE

echo "--- 16. arguments and internal runner"
refuse_count=0
bad_count=0
for bad in "--json --json" "--daily" "--json --daily --daily" "--json extra" "--json --days 7" "--json=1" ""; do
  refuse_count=$((refuse_count+1))
  # shellcheck disable=SC2086 # the test intentionally splits the bad argument list
  out=$("$T/bin/reports.sh" refresh $bad 2> "$T/bad.err")
  rc=$?
  if [ "$rc" = 2 ] && [ -z "$out" ] && [ -s "$T/bad.err" ]; then bad_count=$((bad_count+1)); fi
done
ok "unknown, repeated, missing and extra flags exit 2 with empty stdout" "[ $bad_count = $refuse_count ]"
out=$(env -u FACTORY_REPORTS_RUN -u FACTORY_REPORTS_LOCK_FD "$T/bin/reports-refresh.sh" run 2> "$T/runbad.err")
rc=$?
ok "the internal runner refuses to work without the launcher" "[ $rc = 2 ] && [ -z \"\$out\" ]"

echo "--- 17. unreadable policy is a merge-time problem"
reset_env
refresh_req --json; wait_done
ok "a valid policy starts a clean refresh" "jq -e '.refresh.outcome == \"ok\"' '$SF/state/reports/state.json' >/dev/null 2>&1 && jq -e '.reports.mergeTimes.problem == null' '$SF/state/reports/state.json' >/dev/null 2>&1"
printf '{"broken":' > "$SF/intake-policy.json"
backdate_reports 90
: > "$STUB_LOG"
refresh_req --json; wait_done
show_req
ok "a broken policy refreshes tokens and conversation size but never ends ok" "jq -e '.refresh.outcome == \"partial\"' '$SF/state/reports/state.json' >/dev/null 2>&1 && [ \"$(calls usage)\" = 1 ] && [ \"$(calls context)\" = 1 ] && [ \"$(calls merge)\" = 0 ]"
ok "a broken policy records the merge-time problem and keeps existing rows" "jq -e '.slowReports.mergeTimes.problem == \"policy could not be read\" and (.slowReports.mergeTimes.repositories | length) == 1 and .slowReports.mergeTimes.repositories[0].repository == \"storefront\"' '$T/show.out' >/dev/null 2>&1"
backdate_reports 90
: > "$STUB_LOG"
refresh_req --json; wait_done
show_req
ok "the merge-time problem stays while the policy is broken" "jq -e '.refresh.outcome == \"partial\"' '$SF/state/reports/state.json' >/dev/null 2>&1 && jq -e '.slowReports.mergeTimes.problem == \"policy could not be read\" and (.slowReports.mergeTimes.repositories | length) == 1' '$T/show.out' >/dev/null 2>&1"
jq -n '{enabled:true,repositories:{"Acme Storefront":{github:"acme/storefront",slug:"storefront"}}}' > "$SF/intake-policy.json"
backdate_reports 90
: > "$STUB_LOG"
refresh_req --json; wait_done
ok "a valid policy clears the merge-time problem" "jq -e '.refresh.outcome == \"ok\"' '$SF/state/reports/state.json' >/dev/null 2>&1 && jq -e '.reports.mergeTimes.problem == null' '$SF/state/reports/state.json' >/dev/null 2>&1"

echo "--- 18. total limit does not block repositories that were not read"
reset_env
jq -n '{enabled:true,repositories:{"Acme Storefront":{github:"acme/storefront",slug:"storefront"},"Acme Billing":{github:"acme/billing",slug:"billing"}}}' > "$SF/intake-policy.json"
cat > "$T/bin/merge-metrics.sh" <<'S'
#!/bin/bash
echo "merge $*" >> "$STUB_LOG"
case "$*" in
  *"--project Acme Storefront"*) sleep 30;;
esac
printf '%s' '{"project":"x","repo":"acme/storefront","forge":"github","days":7,"limit":20,"cutoff":"2026-12-24T00:00:00Z","merged":3,"truncated":false,"updates_from_main":{"value":1.5,"max":2},"ci_runs":{"value":2},"runner_queue_wait_seconds":{"mean":10,"median":9,"p90":20},"approvals":{"kept":1,"cancelled":0},"open_to_merge_seconds":{"median":3600,"p90":7200},"approval_to_merge_seconds":{"median":600,"p90":1200}}'
S
chmod +x "$T/bin/merge-metrics.sh"
export FACTORY_REPORTS_TOTAL_TIMEOUT=4
refresh_req --json; wait_done
ok "a repository skipped when total time runs out gets no new attempt time" "jq -e '.refresh.outcome == \"timeout\"' '$SF/state/reports/state.json' >/dev/null 2>&1 && [ \"$(calls merge)\" = 1 ] && jq -e '([.reports.mergeTimes.repositories[] | select(.repository == \"billing\")][0] | .attemptAt == null and .outcome == \"timeout\" and .problem == \"report took too long\")' '$SF/state/reports/state.json' >/dev/null 2>&1"
: > "$STUB_LOG"
refresh_req --json
ok "the skipped repository is due again on the next request" "[ $RC = 0 ] && jq -e '.result == \"started\"' '$T/ref.out' >/dev/null 2>&1"
wait_done
show_req
ok "the next refresh reads the skipped repository and finishes ok" "grep -q 'merge --project Acme Billing ' '$STUB_LOG' && ! grep -q 'merge --project Acme Storefront ' '$STUB_LOG' && jq -e '.refresh.outcome == \"ok\"' '$SF/state/reports/state.json' >/dev/null 2>&1 && jq -e '([.slowReports.mergeTimes.repositories[] | select(.repository == \"billing\")][0] | .state == \"ok\" and .data.sampled == 3)' '$T/show.out' >/dev/null 2>&1"
unset FACTORY_REPORTS_TOTAL_TIMEOUT

echo "--- 19. conversation size source availability"
reset_env
cat > "$T/context-incomplete.json" <<'J'
{"limit":200000,"limitSource":"default","days":1,"complete":false,"sources":[{"name":"opencode","status":"partial","message":"secret /private/path"},{"name":"claude","status":"unreadable","message":"secret details"}],"workers":[],"leads":[]}
J
export CONTEXT_OUT_FILE="$T/context-incomplete.json"
refresh_req --json; wait_done
show_req
ok "an incomplete conversation size keeps complete and source statuses without messages" "jq -e '.slowReports.conversationSize.state == \"ok\" and .slowReports.conversationSize.data.complete == false and .slowReports.conversationSize.data.sources == [{\"name\":\"opencode\",\"status\":\"partial\"},{\"name\":\"claude\",\"status\":\"unreadable\"}]' '$T/show.out' >/dev/null 2>&1 && ! grep -Eq 'secret details|/private/path' '$T/show.out'"
ok "history stores the incomplete conversation size statuses" "jq -e --arg d '$(date -u +%Y-%m-%d)' '([.factory[] | select(.day == \$d)][0].conversationSize.complete == false and ([.factory[] | select(.day == \$d)][0].conversationSize.sources | length) == 2)' '$SF/state/reports/history.json' >/dev/null 2>&1"
unset CONTEXT_OUT_FILE
reset_env
refresh_req --json; wait_done
cat > "$T/context-unreadable.json" <<'J'
{"limit":200000,"limitSource":"default","days":1,"complete":false,"sources":[{"name":"opencode","status":"missing","message":"secret /private/path"},{"name":"claude","status":"unreadable","message":"secret details"}],"workers":[],"leads":[]}
J
export CONTEXT_OUT_FILE="$T/context-unreadable.json"
backdate_local 15
OLD_CONV=$(jq -r '.reports.conversationSize.good.calculatedAt' "$SF/state/reports/state.json")
refresh_req --json; wait_done
show_req
ok "a conversation size with no readable source is a failed report and keeps the last good numbers" "jq -e --arg old '$OLD_CONV' '.slowReports.conversationSize.state == \"ok\" and .slowReports.conversationSize.calculatedAt == \$old and .slowReports.conversationSize.problem == \"report failed\" and .slowReports.conversationSize.data.workers.measured == 1' '$T/show.out' >/dev/null 2>&1 && jq -e '.reports.conversationSize.outcome == \"failed\" and .reports.conversationSize.problem == \"report failed\"' '$SF/state/reports/state.json' >/dev/null 2>&1"
ok "a failed conversation size does not overwrite today's history entry" "jq -e --arg d '$(date -u +%Y-%m-%d)' '([.factory[] | select(.day == \$d)][0].conversationSize.workers.measured) == 1' '$SF/state/reports/history.json' >/dev/null 2>&1"
unset CONTEXT_OUT_FILE

echo
echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
