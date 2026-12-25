#!/bin/bash
# tests/owner-pause-suite.sh [REPO_DIR]
# Stub test suite for bin/owner-pause.sh. Uses a fake HOME, a temporary template copy and
# stub gh and orca. It never touches your real ~/.orca, your real gh or orca, or the network.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-owner-pause-suite.XXXXXX") || exit 2
. "$(dirname "$0")/portable.sh" || exit 2
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/checkout" "$T/template/docs" "$T/template/policy" "$T/template/ofs"
printf '#!/bin/bash\n[ "$1 $2" = "auth status" ] && exit 0\necho stub\n' > "$T/stub/gh"
printf '#!/bin/bash\necho stub\n' > "$T/stub/orca"; chmod +x "$T/stub/gh" "$T/stub/orca"
export PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
for p in setup bin shim prechecks automations bots; do cp -R "$D/$p" "$T/template/$p" || exit 2; done
cp -R "$D/ofs/scorers" "$T/template/ofs/scorers" || exit 2
cp "$D/docs/PLAYBOOK.md" "$T/template/docs/PLAYBOOK.md" || exit 2
cp -R "$D/docs/playbook" "$T/template/docs/playbook" || exit 2
cp -R "$D/policy/." "$T/template/policy/" || exit 2
cp "$D/VERSION" "$T/template/VERSION" || exit 2
git -C "$T/template" init -q -b main || exit 2
git -C "$T/template" add -A || exit 2
git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qm initial || exit 2
export HOME="$T/home"
SFT="$HOME/.orca/software-factory"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/checkout" CHECKS_RE='^(build|test)' "$T/template/setup/init.sh" </dev/null >"$T/install.log" 2>&1 || { cat "$T/install.log" >&2; exit 2; }
OWNER_PAUSE="$T/template/bin/owner-pause.sh"
PFILE="$SFT/state/intake-pause.json"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
pause() { FACTORY_SF="$SFT" "$OWNER_PAUSE" "$@"; }
val() { jq -r ".$1 // empty" "$PFILE"; }
expired_json() { # OWNER
  local past
  past=$(utc_ago 5 M)
  jq -nc --arg o "$1" --arg s "$past" --arg e "$past" '{owner:$o,reason:"old pause",setAt:$s,expiresAt:$e}'
}
mkdir -p "$SFT/state/claims/test-app/ENG-1" "$SFT/logs"
jq -nc '{issue:"ENG-1",repo:"acme/test-app",stage:"dev"}' > "$SFT/state/claims/test-app/ENG-1/state.json"
cp "$SFT/intake-policy.json" "$T/policy.before"
cp "$SFT/state/claims/test-app/ENG-1/state.json" "$T/claim.before"

echo "--- start 1, 4 and 12 hours"
for spec in "1 60" "4 240" "12 720"; do
  set -- $spec
  hours=$1; want=$2
  rm -f "$PFILE"
  rc=0; pause start "$hours" >"$T/start-$hours.out" 2>"$T/start-$hours.err" || rc=$?
  ok "start $hours exits 0 with empty stderr" "[ $rc = 0 ] && [ ! -s '$T/start-$hours.err' ]"
  ok "start $hours writes a live pause owned by owner" "jq -e 'type==\"object\" and .owner==\"owner\" and .reason==\"owner paused new work\" and (.setAt|type)==\"string\" and (.expiresAt|type)==\"string\"' '$PFILE' >/dev/null"
  ok "start $hours expiry is about $want minutes after setAt" "[ \$(( \$(iso_epoch \"\$(val expiresAt)\") - \$(iso_epoch \"\$(val setAt)\") )) -ge $((want * 60 - 10)) ] && [ \$(( \$(iso_epoch \"\$(val expiresAt)\") - \$(iso_epoch \"\$(val setAt)\") )) -le $((want * 60 + 10)) ]"
  ok "start $hours prints the expiry" "[ \"\$(cat '$T/start-$hours.out')\" = \"new work is paused until \$(val expiresAt)\" ]"
done

echo "--- bad start arguments exit 2 and change nothing"
rm -f "$PFILE"
for bad in "start 2" "start 0" "start 24" "start abc"; do
  rc=0; pause $bad >/dev/null 2>&1 || rc=$?
  ok "$bad exits 2 and writes no pause file" "[ $rc = 2 ] && [ ! -e '$PFILE' ]"
done
rc=0; pause start "" >/dev/null 2>&1 || rc=$?
ok "start with an empty value exits 2 and writes no pause file" "[ $rc = 2 ] && [ ! -e '$PFILE' ]"
rc=0; pause start 1 4 >/dev/null 2>&1 || rc=$?
ok "start with two values exits 2 and writes no pause file" "[ $rc = 2 ] && [ ! -e '$PFILE' ]"
rc=0; pause start >/dev/null 2>&1 || rc=$?
ok "start with no value exits 2 and writes no pause file" "[ $rc = 2 ] && [ ! -e '$PFILE' ]"

echo "--- another owner's pause is refused"
rm -f "$PFILE"
FACTORY_SF="$SFT" "$T/template/bin/intake-pause.sh" set orca-factory-update:123 "factory update" 60 >/dev/null 2>&1
cp "$PFILE" "$T/update.before"
rc=0; pause start 1 >"$T/start-refuse.out" 2>"$T/start-refuse.err" || rc=$?
ok "start exits 1 while an update pause is live" "[ $rc = 1 ]"
ok "start refusal names the update owner and expiry" "grep -q 'orca-factory-update:123' '$T/start-refuse.err' && grep -q \"\$(val expiresAt)\" '$T/start-refuse.err'"
ok "a refused start leaves the pause file byte-identical" "cmp -s '$T/update.before' '$PFILE'"

echo "--- a failed pause write exits 2, not 1"
FACTORY_SF="$SFT" "$T/template/bin/intake-pause.sh" clear >/dev/null 2>&1
rm -f "$PFILE"
chmod 555 "$SFT/state"
rc=0; pause start 1 >"$T/start-nowrite.out" 2>"$T/start-nowrite.err" || rc=$?
chmod 755 "$SFT/state"
ok "a failed pause write exits 2, not the owner-refusal 1" "[ $rc = 2 ]"
ok "a failed pause write prints a message and writes no pause file" "[ -s '$T/start-nowrite.err' ] && [ ! -e '$PFILE' ]"

echo "--- starting again while the owner's own pause is live re-arms it"
FACTORY_SF="$SFT" "$T/template/bin/intake-pause.sh" clear >/dev/null 2>&1
rm -f "$PFILE"
rc=0; pause start 1 >/dev/null 2>&1 || rc=$?
exp1=$(val expiresAt)
rc=0; pause start 4 >"$T/start-rearm.out" 2>"$T/start-rearm.err" || rc=$?
exp2=$(val expiresAt)
ok "start while the owner's own pause is live exits 0" "[ $rc = 0 ] && [ ! -s '$T/start-rearm.err' ]"
ok "start while the owner's own pause is live extends the expiry" "[ \$(iso_epoch '$exp2') -gt \$(iso_epoch '$exp1') ] && [ \"\$(val owner)\" = owner ]"
ok "re-armed start prints the new expiry" "[ \"\$(cat '$T/start-rearm.out')\" = \"new work is paused until $exp2\" ]"

echo "--- stop"
rc=0; pause stop >/dev/null 2>&1 || rc=$?
ok "stop after start exits 0 and removes the file" "[ $rc = 0 ] && [ ! -e '$PFILE' ]"
rc=0; pause stop >"$T/stop-none.out" 2>/dev/null || rc=$?
ok "stop with no pause exits 0 and says no pause is active" "[ $rc = 0 ] && [ \"\$(cat '$T/stop-none.out')\" = \"no pause is active\" ]"
FACTORY_SF="$SFT" "$T/template/bin/intake-pause.sh" set orca-factory-update:123 "factory update" 60 >/dev/null 2>&1
cp "$PFILE" "$T/update-stop.before"
rc=0; pause stop >"$T/stop-refuse.out" 2>"$T/stop-refuse.err" || rc=$?
ok "stop refuses an update pause with exit 1" "[ $rc = 1 ]"
ok "stop refusal names the update owner, expiry and reason" "grep -q 'orca-factory-update:123' '$T/stop-refuse.err' && grep -q \"\$(val expiresAt)\" '$T/stop-refuse.err' && grep -q 'refusing to stop a pause you did not set' '$T/stop-refuse.err'"
ok "a refused stop leaves the pause file in place" "cmp -s '$T/update-stop.before' '$PFILE'"
FACTORY_SF="$SFT" "$T/template/bin/intake-pause.sh" clear >/dev/null 2>&1
FACTORY_SF="$SFT" "$T/template/bin/intake-pause.sh" set "owner two" "factory update" 60 >/dev/null 2>&1
cp "$PFILE" "$T/owner-two.before"
rc=0; pause stop >"$T/stop-owner-two.out" 2>"$T/stop-owner-two.err" || rc=$?
ok "stop refuses a pause owned by 'owner two' with exit 1" "[ $rc = 1 ] && [ ! -s '$T/stop-owner-two.out' ]"
ok "stop refusal names the full owner 'owner two', not just 'owner'" "grep -q 'owner two' '$T/stop-owner-two.err'"
ok "a refused stop for 'owner two' leaves the pause file byte-identical" "cmp -s '$T/owner-two.before' '$PFILE'"
FACTORY_SF="$SFT" "$T/template/bin/intake-pause.sh" clear >/dev/null 2>&1
expired_json owner > "$PFILE"
rc=0; pause stop >"$T/stop-expired.out" 2>/dev/null || rc=$?
ok "an expired owner pause makes stop exit 0 and report no pause" "[ $rc = 0 ] && [ \"\$(cat '$T/stop-expired.out')\" = \"no pause is active\" ]"
ok "an expired owner pause leaves no file behind" "[ ! -e '$PFILE' ]"

echo "--- usage and unknown commands"
rm -f "$PFILE"
rc=0; pause >"$T/noarg.out" 2>&1 || rc=$?
ok "no argument prints the usage and writes no pause" "[ $rc = 2 ] && grep -q 'owner-pause.sh start 1|4|12' '$T/noarg.out' && [ ! -e '$PFILE' ]"
rc=0; pause -h >"$T/help.out" 2>&1 || rc=$?
ok "-h prints the usage and exits 0" "[ $rc = 0 ] && grep -q 'owner-pause.sh stop' '$T/help.out'"
rc=0; pause --help >"$T/help2.out" 2>&1 || rc=$?
ok "--help prints the usage and exits 0" "[ $rc = 0 ] && grep -q 'owner-pause.sh stop' '$T/help2.out'"
rc=0; pause bogus >"$T/unknown.out" 2>"$T/unknown.err" || rc=$?
ok "an unknown subcommand prints the usage to stderr and exits 2" "[ $rc = 2 ] && [ ! -s '$T/unknown.out' ] && grep -q 'owner-pause.sh start 1|4|12' '$T/unknown.err' && ! grep -q 'owner-pause.sh unknown' '$T/unknown.out'"

echo "--- missing sibling intake-pause.sh"
rm -f "$PFILE"
mkdir -p "$T/lone"
cp "$T/template/bin/owner-pause.sh" "$T/lone/owner-pause.sh"
chmod 755 "$T/lone/owner-pause.sh"
rc=0; FACTORY_SF="$SFT" "$T/lone/owner-pause.sh" start 1 >"$T/missing.out" 2>"$T/missing.err" || rc=$?
ok "a missing sibling intake-pause.sh exits 2 with a clear message" "[ $rc = 2 ] && grep -q 'intake-pause.sh' '$T/missing.err' && [ ! -e '$PFILE' ]"

echo "--- successful start and stop log one line each"
: > "$SFT/logs/factory.jsonl"
rc=0; pause start 1 >/dev/null 2>&1 || rc=$?
lines=$(wc -l < "$SFT/logs/factory.jsonl" | tr -d ' ')
ok "a successful start appends one line to logs/factory.jsonl" "[ $rc = 0 ] && [ '$lines' = 1 ] && jq -e 'select(.stage == \"owner-pause\" and .issue == null)' '$SFT/logs/factory.jsonl' >/dev/null"
: > "$SFT/logs/factory.jsonl"
rc=0; pause stop >/dev/null 2>&1 || rc=$?
lines=$(wc -l < "$SFT/logs/factory.jsonl" | tr -d ' ')
ok "a successful stop appends one line to logs/factory.jsonl" "[ $rc = 0 ] && [ '$lines' = 1 ] && jq -e 'select(.stage == \"owner-pause\" and .issue == null)' '$SFT/logs/factory.jsonl' >/dev/null"

echo "--- running work is untouched"
ok "intake-policy.json bytes are unchanged by every subcommand" "cmp -s '$T/policy.before' '$SFT/intake-policy.json'"
ok "the fixture claim state.json is unchanged by every subcommand" "cmp -s '$T/claim.before' '$SFT/state/claims/test-app/ENG-1/state.json'"
ok "state/locks/intake-pause is not left behind" "[ ! -d '$SFT/state/locks/intake-pause' ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
