#!/bin/bash
# tests/event-guard-suite.sh [REPO_DIR]
# Stub test for bin/event-guard.sh pr (DEV-513): the watch label opens a labelled
# outside pull request only when watching is on, the lock still comes first, and
# the factory branch ticket path is unchanged.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-event-guard-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co" "$T/log"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SFT="$HOME/.orca/software-factory"; B="$SFT/bin"; P="$SFT/intake-policy.json"; pass=0; fail=0
export GH_TRY_FAST=1
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$*" in
  "auth status") echo "Logged in"; exit 0;;
esac
if [ "$1" = pr ] && [ "$2" = view ]; then
  [ "${STUB_VIEW_FAIL:-0}" = 1 ] && exit 1
  printf '{"headBranch":"%s","labels":%s,"title":"%s"}\n' "${STUB_BRANCH:-}" "${STUB_LABELS:-[]}" "${STUB_TITLE:-}"
  exit 0
fi
exit 0
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$*" in
  "linear issue "*" --json")
    printf '{"result":{"issue":{"labels":%s,"title":"%s"}}}\n' "${STUB_TICKET_LABELS:-[]}" "${STUB_TICKET_TITLE:-}"
    exit 0;;
esac
exit 0
EOF
chmod +x "$T/stub/"*
export STUB_LOG="$T/log/calls"

git init -q -b main "$T/co"
git -C "$T/co" -c user.email=factory@example.com -c user.name="Software Factory" commit -q --allow-empty -m init

PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/log/init" 2>&1
update() { jq "$2" "$1" > "$T/edit" && mv "$T/edit" "$1"; }
update "$P" '.linear.excludedTitlePrefixes=["[FACTORY E2E TEST]"] | .watch.enabled=false | .watch.label="factory-watch"'

# guard ARGS... -> sets OUT and RC, logging the forge and ticket calls it makes.
# shellcheck disable=SC2034 # used inside the eval'd ok() assertions below
guard() {
  : > "$STUB_LOG"
  OUT=$("$B/event-guard.sh" "$@" 2>&1); RC=$?
}
set_pr() { export STUB_BRANCH=$1 STUB_LABELS=$2 STUB_TITLE=${3:-"Outside work"}; unset STUB_VIEW_FAIL; }
set_ticket() { export STUB_TICKET_LABELS=${1:-[]} STUB_TICKET_TITLE=${2:-"Plain ticket"}; }

echo "--- watching off"
update "$P" '.watch.enabled=false'
set_pr feature/work '[]'
guard pr 11
ok "watching off, outside PR without the label exits 10" "[ $RC = 10 ] && echo \"\$OUT\" | grep -q 'is not a factory branch'"

set_pr feature/work '["factory-watch"]'
guard pr 12
ok "watching off, outside PR carrying factory-watch still exits 10" "[ $RC = 10 ] && echo \"\$OUT\" | grep -q 'is not a factory branch'"

echo "--- watching on"
update "$P" '.watch.enabled=true'

set_pr feature/work '["factory-watch"]'
guard pr 21
ok "watching on, labelled outside PR is FREE and names the PR and label" "[ $RC = 0 ] && echo \"\$OUT\" | grep -q '^FREE: PR 21 carries the factory-watch label\$'"

set_pr feature/work '["factory-watch"]'
set_ticket
guard pr 21
ok "watching on, labelled PR makes no orca linear issue call" "[ $RC = 0 ] && ! grep -q '^orca linear issue' '$STUB_LOG'"

set_pr feature/work '["other-label"]'
guard pr 22
ok "watching on, PR with only another label exits 10" "[ $RC = 10 ] && echo \"\$OUT\" | grep -q 'is not a factory branch'"

update "$P" '.watch.label="custom-watch"'
set_pr feature/work '["custom-watch"]'
guard pr 23
ok "a custom watch.label opens the guard for a matching label" "[ $RC = 0 ] && echo \"\$OUT\" | grep -q '^FREE: PR 23 carries the custom-watch label\$'"
set_pr feature/work '["factory-watch"]'
guard pr 24
ok "a custom watch.label ignores the default factory-watch label" "[ $RC = 10 ]"
update "$P" '.watch.label="factory-watch"'

set_pr feature/work '["factory-watch-2"]'
guard pr 25
ok "a longer label factory-watch-2 does not open the guard" "[ $RC = 10 ]"
set_pr feature/work '["not-factory-watch"]'
guard pr 26
ok "a label containing factory-watch as a substring does not open the guard" "[ $RC = 10 ]"

echo "--- lock ordering and staleness"
"$B/lock.sh" acquire pr-31 event-holder >/dev/null
set_pr feature/work '["factory-watch"]'
guard pr 31
ok "a live lock on a labelled PR is BUSY and names the holder" "[ $RC = 10 ] && echo \"\$OUT\" | grep -q '^BUSY: PR 31 has an active lock held by event-holder\$'"
jq '.since="2020-01-01T00:00:00Z"' "$SFT/state/locks/pr-test-app-31/owner.json" > "$T/lock" && mv "$T/lock" "$SFT/state/locks/pr-test-app-31/owner.json"
guard pr 31
ok "a stale lock older than 90 minutes does not block a labelled PR" "[ $RC = 0 ] && echo \"\$OUT\" | grep -q '^FREE: PR 31 carries the factory-watch label\$'"
rm -rf "$SFT/state/locks/pr-test-app-31"

echo "--- excluded title prefixes"
set_pr feature/work '["factory-watch"]' '[FACTORY E2E TEST] outside work'
guard pr 41
ok "a labelled PR whose title starts with a multi-word excluded prefix exits 10" "[ $RC = 10 ] && echo \"\$OUT\" | grep -q 'excluded title prefix'"
set_pr feature/work '["factory-watch"]' 'Fix E2E handling in the parser'
guard pr 42
ok "a title that merely contains a middle word of the prefix is not excluded" "[ $RC = 0 ] && echo \"\$OUT\" | grep -q '^FREE: PR 42 carries the factory-watch label\$'"

echo "--- unreadable pull request"
set_pr feature/work '["factory-watch"]'
export STUB_VIEW_FAIL=1
guard pr 51
ok "a failed forge read exits 10 and makes no ticket call" "[ $RC = 10 ] && ! grep -q '^orca ' '$STUB_LOG'"
unset STUB_VIEW_FAIL

echo "--- factory branch ticket path"
for watch in false true; do
  update "$P" ".watch.enabled=$watch"
  set_pr factory/ENG-1 '[]' 'Ticket work'
  set_ticket '[]' 'Plain ticket'
  guard pr 61
  ok "factory branch plain ticket is FREE with watching $watch" "[ $RC = 0 ] && echo \"\$OUT\" | grep -q '^FREE: ENG-1 has no lock, claim or idea label\$'"

  set_ticket '[{"name":"idea"}]' 'Plain ticket'
  guard pr 61
  ok "factory branch idea ticket is BUSY with watching $watch" "[ $RC = 10 ] && echo \"\$OUT\" | grep -q '^BUSY: ENG-1 belongs to the idea lane\$'"

  set_pr factory/ENG-1 '["factory-watch"]' 'Ticket work'
  set_ticket '[]' 'Plain ticket'
  guard pr 62
  ok "a labelled factory branch PR behaves like an unlabelled one with watching $watch" "[ $RC = 0 ] && echo \"\$OUT\" | grep -q '^FREE: ENG-1 has no lock, claim or idea label\$' && grep -q '^orca linear issue ENG-1 --json\$' '$STUB_LOG'"
done

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
