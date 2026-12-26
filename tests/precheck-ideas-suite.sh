#!/bin/bash
# tests/precheck-ideas-suite.sh [REPO_DIR]
# Stub suite for prechecks/precheck-ideas.sh: only IDEA, SPLIT, PROJECT and REVISE work lines wake the idea sweep,
# the install lock pauses it, and a broken idea list or unreachable Linear exits 2, never 1.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-precheck-ideas.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
. "$(dirname "$0")/portable.sh" || exit 2
mkdir -p "$T/home" "$T/stub" "$T/co"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" STUB_LOG="$T/calls"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
[ "$1 $2" = "auth status" ] && exit 0
exit 99
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear team")
    if [ "${STUB_TEAM_FAIL:-0}" = 1 ]; then echo "orca: simulated unreachable Linear" >&2; exit 1; fi
    echo '{"ok":true}'; exit 0;;
esac
exit 99
EOS
chmod +x "$T/stub/"*
git init -q -b main "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/init.log" 2>&1 || { cat "$T/init.log"; exit 1; }
SF="$HOME/.orca/software-factory"; P="$SF/intake-policy.json"
jq '.enabled=true | .ideas.enabled=true' "$P" > "$T/policy.base" && cp "$T/policy.base" "$P"
cp "$SF/bin/idea-list.sh" "$T/idea-list.real"
cat > "$SF/bin/idea-list.sh" <<'EOS'
#!/bin/bash
if [ "${STUB_IDEA_LIST_FAIL:-0}" = 1 ]; then echo "simulated idea list failure" >&2; exit 1; fi
printf '%s\n' "${STUB_IDEA_OUT:-}"
exit 0
EOS
chmod +x "$SF/bin/idea-list.sh"
defaults() {
  cp "$T/policy.base" "$P"
  unset STUB_IDEA_OUT STUB_IDEA_LIST_FAIL STUB_TEAM_FAIL
  export STUB_IDEA_OUT=''
}
run() { rc=0; : > "$STUB_LOG"; env "$@" "$SF/precheck-ideas.sh" > "$T/out" 2> "$T/err" || rc=$?; }

defaults; jq '.ideas.enabled=false' "$P" > "$T/p" && mv "$T/p" "$P"; export STUB_IDEA_OUT='IDEA ENG-1'
run
ok "ideas.enabled false exits 1 without calling Linear" "[ $rc = 1 ] && ! grep -q 'orca ' '$STUB_LOG'"

defaults
"$SF/bin/lock.sh" acquire install suite-owner 90 || exit 2
run STUB_IDEA_OUT='IDEA ENG-1'
rc_lock=$rc
"$SF/bin/lock.sh" release install suite-owner
ok "install lock held exits 1 with a note" "[ $rc_lock = 1 ] && grep -q 'install-fix is running' '$T/err'"

defaults
run
ok "no output exits 1 silently" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults
run STUB_IDEA_OUT='not a work line'
ok "a stray non-matching line exits 1" "[ $rc = 1 ] && [ ! -s '$T/err' ]"

defaults
run STUB_IDEA_OUT='IDEA ENG-1'
ok "IDEA KEY exits 0" "[ $rc = 0 ]"

defaults
run STUB_IDEA_OUT='SPLIT ENG-2'
ok "SPLIT KEY exits 0" "[ $rc = 0 ]"

defaults
run STUB_IDEA_OUT='PROJECT ENG-3'
ok "PROJECT KEY exits 0" "[ $rc = 0 ]"

defaults
run STUB_IDEA_OUT='REVISE ENG-4'
ok "REVISE KEY exits 0" "[ $rc = 0 ]"

defaults
run STUB_IDEA_LIST_FAIL=1
ok "idea-list.sh failing exits 2" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-ideas.sh)' '$T/err' && grep -q 'simulated idea list failure' '$T/err'"

defaults
run STUB_TEAM_FAIL=1 STUB_IDEA_OUT='IDEA ENG-1'
ok "unreachable Linear preflight exits 2, never 1" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-ideas.sh)' '$T/err' && grep -q 'simulated unreachable Linear' '$T/err'"

echo "--- DEV-588: the idea precheck obeys the intake pause"
defaults
"$SF/bin/intake-pause.sh" set suite-owner "pausing ideas" 60 >/dev/null 2>&1
run STUB_IDEA_OUT='IDEA ENG-1'
ok "paused idea intake exits 1 with the pause note on stderr" "[ $rc = 1 ] && grep -q 'intake is paused by suite-owner until' '$T/err' && grep -q '(pausing ideas)' '$T/err'"
ok "paused idea intake makes no orca call" "! grep -q '^orca ' '$STUB_LOG'"
past=$(utc_ago 5 M)
printf '{"owner":"suite-owner","reason":"expired","setAt":"%s","expiresAt":"%s"}\n' "$past" "$past" > "$SF/state/intake-pause.json"
run STUB_IDEA_OUT='IDEA ENG-1'
ok "once the pause expires the idea precheck clears it and returns its normal result" "[ $rc = 0 ] && [ ! -e '$SF/state/intake-pause.json' ] && [ ! -s '$T/err' ]"
rm -f "$SF/state/intake-pause.json"; mkdir "$SF/state/intake-pause.json"
run STUB_IDEA_OUT='IDEA ENG-1'
ok "unreadable pause state exits 2 and makes no orca call" "[ $rc = 2 ] && grep -q 'cannot read intake pause state' '$T/err' && ! grep -q '^orca ' '$STUB_LOG'"
rmdir "$SF/state/intake-pause.json"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
