#!/bin/bash
# tests/watch-suite.sh [REPO_DIR]
# Stub test for the watch settings (DEV-512): the policy keys, the lib.sh helpers and
# their fallbacks, the label creation and the approvals.sh sweep hook.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-watch-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co" "$T/log"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SFT="$HOME/.orca/software-factory"; B="$SFT/bin"; P="$SFT/intake-policy.json"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$*" in "auth status") echo "Logged in"; exit 0;; esac
if [ "$1" = label ] && [ "$2" = list ]; then
  [ "${STUB_HAS_LABEL:-0}" = 1 ] && echo "factory-watch"
  exit 0
fi
if [ "$1" = label ] && [ "$2" = create ]; then exit 0; fi
exit 0
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$*" in
  "linear issue "*"--relations --json") echo '{"result":{"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}';;
  "linear list-issues "*) echo '{"result":{"issues":[]}}';;
esac
exit 0
EOF
chmod +x "$T/stub/"*
export STUB_LOG="$T/log/calls"

git init -q -b main "$T/co"
git -C "$T/co" -c user.email=factory@example.com -c user.name="Software Factory" commit -q --allow-empty -m init

PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/log/init" 2>&1
jq '.enabled=true | .models |= with_entries(.value=["stub/a","stub/b"])' "$P" > "$T/pol" && mv "$T/pol" "$P"
update() { jq "$2" "$1" > "$T/edit" && mv "$T/edit" "$1"; }
run() { ( . "$B/lib.sh"; "$@"; ) }

ok "a fresh install ships watching off with the default label and state directory" "jq -e '.watch.enabled==false and .watch.label==\"factory-watch\" and .watch.stateDir==\"state/watch\"' '$P' >/dev/null"

ok "watch_enabled is false by default" "! run watch_enabled"
update "$P" '.watch.enabled=true'
ok "watch_enabled is true when the policy sets it" "run watch_enabled"
update "$P" '.watch.enabled=false'

update "$P" '.watch.label="custom-watch"'
: > "$SFT/logs/factory.jsonl"
ok "watch_label returns the policy value" "[ \"\$(run watch_label)\" = custom-watch ] && [ ! -s '$SFT/logs/factory.jsonl' ]"
update "$P" '.watch.label=""'
: > "$SFT/logs/factory.jsonl"
ok "an empty watch.label falls back to factory-watch and is logged" "[ \"\$(run watch_label)\" = factory-watch ] && [ \$(grep -c '\"stage\":\"watch\"' '$SFT/logs/factory.jsonl') = 1 ] && grep -q 'ignored watch.label' '$SFT/logs/factory.jsonl'"
update "$P" '.watch.label="   "'
: > "$SFT/logs/factory.jsonl"
ok "a whitespace-only watch.label falls back and is logged" "[ \"\$(run watch_label)\" = factory-watch ] && [ \$(grep -c '\"stage\":\"watch\"' '$SFT/logs/factory.jsonl') = 1 ]"
update "$P" '.watch.label="factory,watch"'
: > "$SFT/logs/factory.jsonl"
ok "a comma-bearing watch.label falls back and is logged" "[ \"\$(run watch_label)\" = factory-watch ] && [ \$(grep -c '\"stage\":\"watch\"' '$SFT/logs/factory.jsonl') = 1 ]"
update "$P" '.watch.label="factory\u0007watch"'
: > "$SFT/logs/factory.jsonl"
ok "a control-character watch.label falls back and is logged" "[ \"\$(run watch_label)\" = factory-watch ] && [ \$(grep -c '\"stage\":\"watch\"' '$SFT/logs/factory.jsonl') = 1 ]"
update "$P" '.watch.label="factory-watch"'

ok "watch_state_dir ends in state/watch/test-app" "run watch_state_dir | grep -q 'state/watch/test-app\$'"
update "$P" '.watch.stateDir="custom/watch"'
ok "watch_state_dir honours a custom relative stateDir" "[ \"\$(run watch_state_dir)\" = '$SFT/custom/watch/test-app' ]"
update "$P" '.watch.stateDir="/tmp/watch"'
: > "$SFT/logs/factory.jsonl"
ok "an absolute watch.stateDir falls back and is logged" "[ \"\$(run watch_state_dir)\" = '$SFT/state/watch/test-app' ] && [ \$(grep -c '\"stage\":\"watch\"' '$SFT/logs/factory.jsonl') = 1 ]"
update "$P" '.watch.stateDir="../watch"'
: > "$SFT/logs/factory.jsonl"
ok "a watch.stateDir containing .. falls back and is logged" "[ \"\$(run watch_state_dir)\" = '$SFT/state/watch/test-app' ] && [ \$(grep -c '\"stage\":\"watch\"' '$SFT/logs/factory.jsonl') = 1 ]"
update "$P" '.watch.stateDir="state/watch"'
ok "nothing is created by watch_state_dir" "[ ! -e '$SFT/state/watch' ] && [ ! -e '$SFT/custom/watch' ]"
ok "watch_state_file 12 ends in pr-12.json" "run watch_state_file 12 | grep -q 'pr-12.json\$'"

update "$P" 'del(.watch)'
: > "$SFT/logs/factory.jsonl"
ok "with no watch block, watch_enabled is false" "! run watch_enabled"
ok "with no watch block, watch_label returns factory-watch" "[ \"\$(run watch_label)\" = factory-watch ]"
ok "with no watch block, watch_state_dir returns the default path" "[ \"\$(run watch_state_dir)\" = '$SFT/state/watch/test-app' ]"
ok "with no watch block, watch_state_file returns the default file" "[ \"\$(run watch_state_file 12)\" = '$SFT/state/watch/test-app/pr-12.json' ]"
ok "with no watch block, no ignored-value line is logged and no directory is created" "[ ! -s '$SFT/logs/factory.jsonl' ] && [ ! -e '$SFT/state/watch' ]"

update "$P" '.watch={enabled:false,label:"factory-watch",stateDir:"state/watch"}'
export STUB_HAS_LABEL=0
: > "$STUB_LOG"
run ensure_watch_label
ok "ensure_watch_label creates the label once when missing" "[ \$(grep -c '^gh label create factory-watch' '$STUB_LOG') = 1 ] && grep -q '^gh label create factory-watch -R acme/test-app --color 1D76DB --description Software Factory: keep this pull request up to date with the base branch\$' '$STUB_LOG'"
ok "ensure_watch_label lists the labels first" "grep -q '^gh label list -R acme/test-app' '$STUB_LOG'"
export STUB_HAS_LABEL=1
: > "$STUB_LOG"
run ensure_watch_label
ok "ensure_watch_label creates nothing when the label is already listed" "[ \$(grep -c '^gh label create' '$STUB_LOG') = 0 ] && grep -q '^gh label list' '$STUB_LOG'"
unset STUB_HAS_LABEL

update "$P" '.watch.enabled=false'
: > "$STUB_LOG"
"$B/approvals.sh" > "$T/log/ap-off" 2>&1; rc=$?
ok "approvals.sh with watching off makes no label call" "[ $rc = 0 ] && ! grep -q '^gh label' '$STUB_LOG'"

update "$P" '.watch.enabled=true'
export STUB_HAS_LABEL=0
: > "$STUB_LOG"
"$B/approvals.sh" > "$T/log/ap-on" 2>&1; rc=$?
ok "approvals.sh with watching on creates the missing label once" "[ $rc = 0 ] && [ \$(grep -c '^gh label create factory-watch' '$STUB_LOG') = 1 ]"

: > "$STUB_LOG"
"$B/approvals.sh" --dry > "$T/log/ap-dry" 2>&1; rc=$?
ok "approvals.sh --dry with watching on makes no write call" "[ $rc = 0 ] && ! grep -q '^gh label create' '$STUB_LOG' && grep -q 'WOULD ensure the watch label factory-watch on acme/test-app' '$T/log/ap-dry'"
unset STUB_HAS_LABEL

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
