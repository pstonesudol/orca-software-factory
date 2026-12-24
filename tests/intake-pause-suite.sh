#!/bin/bash
# tests/intake-pause-suite.sh [REPO_DIR]
# Stub test suite for bin/intake-pause.sh. Uses a fake HOME, a temporary template copy and
# stub gh and orca. It never touches your real ~/.orca, your real gh or orca, or the network.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-intake-pause-suite.XXXXXX") || exit 2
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
PAUSE="$T/template/bin/intake-pause.sh"
PFILE="$SFT/state/intake-pause.json"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
pause() { FACTORY_SF="$SFT" "$PAUSE" "$@"; }
val() { jq -r ".$1 // empty" "$PFILE"; }
expired_json() { # OWNER
  local past future
  past=$(utc_ago 5 M)
  future=$(utc_ago 10 M)
  jq -nc --arg o "$1" --arg s "$past" --arg e "$past" '{owner:$o,reason:"old pause",setAt:$s,expiresAt:$e}'
}
cp "$SFT/intake-policy.json" "$T/policy.before"

echo "--- set, show, active and clear"
rc=0; pause set owner-one "maintenance window" 60 >/dev/null 2>&1 || rc=$?
ok "set exits 0" "[ $rc = 0 ]"
ok "pause file is valid JSON with owner, reason, setAt and expiresAt" "jq -e 'type==\"object\" and .owner==\"owner-one\" and .reason==\"maintenance window\" and (.setAt|type)==\"string\" and (.expiresAt|type)==\"string\"' '$PFILE' >/dev/null"
ok "setAt and expiresAt are ISO UTC timestamps" "[[ \"\$(val setAt)\" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] && [[ \"\$(val expiresAt)\" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]"
ok "expiresAt is about 60 minutes after setAt" "[ \$(( \$(iso_epoch \"\$(val expiresAt)\") - \$(iso_epoch \"\$(val setAt)\") )) -ge 3590 ] && [ \$(( \$(iso_epoch \"\$(val expiresAt)\") - \$(iso_epoch \"\$(val setAt)\") )) -le 3610 ]"
rc=0; out=$(pause show 2>/dev/null) || rc=$?
: "$out"
ok "show exits 0 and prints owner reason expiresAt" "[ $rc = 0 ] && [ \"\$out\" = \"owner-one maintenance window \$(val expiresAt)\" ]"
rc=0; pause active || rc=$?
ok "active exits 0 while the pause is live" "[ $rc = 0 ]"

rc=0; pause set owner-two "second" 60 >"$T/set2.out" 2>&1 || rc=$?
ok "set by another owner refuses with exit 1" "[ $rc = 1 ] && grep -q 'owner-one' '$T/set2.out'"
ok "the refused set leaves the file alone" "jq -e '.owner==\"owner-one\" and .reason==\"maintenance window\"' '$PFILE' >/dev/null"
cp "$PFILE" "$T/before-bad"
rc=0; pause set owner-one "bad" abc >"$T/bad.out" 2>&1 || rc=$?
ok "set refuses non numeric minutes with exit 1" "[ $rc = 1 ]"
ok "bad minutes leaves the file alone" "cmp -s '$PFILE' '$T/before-bad'"
rc=0; pause set "" "no owner" 10 >"$T/bad2.out" 2>&1 || rc=$?
ok "set refuses an empty owner with exit 1" "[ $rc = 1 ] && cmp -s '$PFILE' '$T/before-bad'"
rc=0; pause set owner-one "longer window" 120 || rc=$?
ok "set by the same owner rewrites its own pause with a longer expiry" "[ $rc = 0 ] && jq -e '.owner==\"owner-one\" and .reason==\"longer window\"' '$PFILE' >/dev/null"

rc=0; pause clear other-owner || rc=$?
ok "clear with another owner exits 1 and leaves the file" "[ $rc = 1 ] && jq -e '.owner==\"owner-one\"' '$PFILE' >/dev/null"
rc=0; pause clear owner-one || rc=$?
ok "clear with the matching owner removes the file" "[ $rc = 0 ] && [ ! -e '$PFILE' ]"
rc=0; pause active || rc=$?
ok "active exits 1 when there is no pause" "[ $rc = 1 ]"
rc=0; pause show || rc=$?
ok "show exits 1 when there is no pause" "[ $rc = 1 ]"
pause set somebody "owner escape hatch" 40 >/dev/null 2>&1
rc=0; pause clear || rc=$?
ok "clear without an owner removes any pause" "[ $rc = 0 ] && [ ! -e '$PFILE' ]"

echo "--- expiry, corrupt files and missing fields self clear on read"
: > "$SFT/logs/factory.jsonl"
expired_json expired-owner > "$PFILE"
rc=0; pause active || rc=$?
ok "an expired pause makes active exit 1" "[ $rc = 1 ]"
ok "an expired pause removes the file" "[ ! -e '$PFILE' ]"
ok "an expired pause logs intake pause expired and cleared" "grep -q 'intake pause expired and cleared' '$SFT/logs/factory.jsonl'"
expired_json expired-owner > "$PFILE"
: > "$SFT/logs/factory.jsonl"
rc=0; pause show || rc=$?
ok "an expired pause makes show exit 1 and clears it" "[ $rc = 1 ] && [ ! -e '$PFILE' ] && grep -q 'intake pause expired and cleared' '$SFT/logs/factory.jsonl'"
printf '{ not json\n' > "$PFILE"
: > "$SFT/logs/factory.jsonl"
rc=0; pause active || rc=$?
ok "a corrupt pause file is cleared and reported" "[ $rc = 1 ] && [ ! -e '$PFILE' ] && grep -q 'intake pause expired and cleared' '$SFT/logs/factory.jsonl'"
printf '%s\n' '{"reason":"no owner","expiresAt":"2099-01-01T00:00:00Z"}' > "$PFILE"
: > "$SFT/logs/factory.jsonl"
rc=0; pause active || rc=$?
ok "a pause missing owner is cleared and reported" "[ $rc = 1 ] && [ ! -e '$PFILE' ] && grep -q 'intake pause expired and cleared' '$SFT/logs/factory.jsonl'"
printf '%s\n' '{"owner":"no-expiry","reason":"x"}' > "$PFILE"
: > "$SFT/logs/factory.jsonl"
rc=0; pause active || rc=$?
ok "a pause missing expiresAt is cleared and reported" "[ $rc = 1 ] && [ ! -e '$PFILE' ] && grep -q 'intake pause expired and cleared' '$SFT/logs/factory.jsonl'"
printf '%s\n' '{"owner":"bad-expiry","reason":"x","expiresAt":"not a date"}' > "$PFILE"
: > "$SFT/logs/factory.jsonl"
rc=0; pause active || rc=$?
ok "a pause with an unreadable expiry is cleared and reported" "[ $rc = 1 ] && [ ! -e '$PFILE' ] && grep -q 'intake pause expired and cleared' '$SFT/logs/factory.jsonl'"
future=$(epoch_to_iso $(( $(date -u +%s) + 600 )))
printf '%s\n' "{\"owner\":\"live\",\"reason\":\"still on\",\"setAt\":\"$future\",\"expiresAt\":\"$future\"}" > "$PFILE"
rc=0; pause active || rc=$?
ok "a live pause is not cleared" "[ $rc = 0 ] && jq -e '.owner==\"live\"' '$PFILE' >/dev/null"
pause clear >/dev/null 2>&1

echo "--- concurrent set calls are serialized"
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
  ( rc=0; pause set "race-$i" "race for ownership" 60 > "$T/race-$i.out" 2>&1 || rc=$?; printf '%s\n' "$rc" > "$T/race-$i.rc" ) &
done
wait
wins=0; losers=0
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
  if [ "$(cat "$T/race-$i.rc")" = 0 ]; then wins=$((wins+1)); else losers=$((losers+1)); fi
done
ok "concurrent pause set calls have exactly one winner and the rest refuse" "[ $wins = 1 ] && [ $losers = 11 ]"
ok "the surviving pause is valid JSON owned by one caller" "jq -e 'type==\"object\" and (.owner|startswith(\"race-\")) and .reason==\"race for ownership\"' '$PFILE' >/dev/null"
ok "the pause lock is released after concurrent calls" "[ ! -d '$SFT/state/locks/intake-pause' ]"
pause clear >/dev/null 2>&1

echo "--- lock and read failures return a distinct status"
pause set suite-owner "live pause" 60 >/dev/null 2>&1
cp "$SFT/bin/lock.sh" "$T/lock.real"
printf '#!/bin/bash\nexit 1\n' > "$SFT/bin/lock.sh"; chmod +x "$SFT/bin/lock.sh"
rc=0; pause show >"$T/showfail.out" 2>&1 || rc=$?
ok "show returns 2 when the pause lock cannot be taken" "[ $rc = 2 ] && [ -f '$PFILE' ]"
rc=0; pause active >"$T/activefail.out" 2>&1 || rc=$?
ok "active returns 2 when the pause lock cannot be taken" "[ $rc = 2 ] && [ -f '$PFILE' ]"
mv "$T/lock.real" "$SFT/bin/lock.sh"
pause clear >/dev/null 2>&1
rm -f "$PFILE"; mkdir "$PFILE"
rc=0; pause show >/dev/null 2>&1 || rc=$?
ok "show returns 2 when the pause state cannot be read" "[ $rc = 2 ]"
rc=0; pause active >/dev/null 2>&1 || rc=$?
ok "active returns 2 when the pause state cannot be read" "[ $rc = 2 ]"
rmdir "$PFILE"
pause set owner-one "original pause" 60 >/dev/null 2>&1
cp "$PFILE" "$T/unreadable.before"
chmod 000 "$PFILE"
rc=0; pause set owner-two "replace" 60 >"$T/set-unreadable.out" 2>&1 || rc=$?
chmod 644 "$PFILE"
ok "set exits 2 when the existing pause state cannot be read" "[ $rc = 2 ]"
ok "set leaves an unreadable pause file unchanged" "cmp -s '$T/unreadable.before' '$PFILE' && jq -e '.owner==\"owner-one\"' '$PFILE' >/dev/null"
pause clear >/dev/null 2>&1

echo "--- policy is never changed"
ok "intake-policy.json bytes are unchanged by every subcommand" "cmp -s '$T/policy.before' '$SFT/intake-policy.json'"
ok "the pause state lives in state/intake-pause.json" "pause set briefly 'test pause' 5 >/dev/null 2>&1 && [ -f '$SFT/state/intake-pause.json' ] && pause clear && [ ! -e '$PFILE' ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
