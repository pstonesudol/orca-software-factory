#!/bin/bash
# tests/memory-size-suite.sh [REPO_DIR]
# Stub suite for bin/memory-size.sh and the memory rule in every sweep and event prompt.
# Uses temp folders only; no network, forge or real HOME.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-memory-size.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
. "$(dirname "$0")/portable.sh" || exit 2
MEM="$D/bin/memory-size.sh"; BOTS="$T/bots"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
reset() { rm -rf "$BOTS"; mkdir -p "$BOTS"; }
bot() { mkdir -p "$BOTS/$1"; printf '{"name":"%s"}\n' "$2" > "$BOTS/$1/bot.json"; }
mkfile() { dd if=/dev/zero of="$1" bs="$2" count=1 2>/dev/null; }
run() { FACTORY_BOTS_DIR="$BOTS" "$MEM" "$@" > "$T/out" 2> "$T/err"; }
RULE='Run results go to the factory log (~/.orca/software-factory/logs/factory.jsonl), never to memory: do not write sweep results, run history, or ticket or pull request status to MEMORY.md or to files under memory/. The factory scripts already write that log, so a quiet run needs no extra line. Write to memory only a lasting fact or an owner decision.'

echo "--- the 20 KB limit is inclusive"
reset; bot factory-lead-2 "Factory Lead"; mkfile "$BOTS/factory-lead-2/MEMORY.md" 20480
run; rc=$?
ok "exactly 20480 bytes exits 0 and prints the within line" "[ $rc = 0 ] && grep -qxF 'Factory Lead memory is 20480 bytes, within the 20 KB limit: $BOTS/factory-lead-2/MEMORY.md' '$T/out'"
reset; bot factory-lead-2 "Factory Lead"; mkfile "$BOTS/factory-lead-2/MEMORY.md" 20481
run; rc=$?
ok "20481 bytes exits 1 and prints the size and path" "[ $rc = 1 ] && grep -qxF 'Factory Lead memory is over the 20 KB limit: 20481 bytes in $BOTS/factory-lead-2/MEMORY.md; move existing history to files under memory/ and remove lines with orca bot memory forget' '$T/out'"

echo "--- bot lookup by bot.json name"
reset; bot factory-lead-2 "Factory Lead"; mkfile "$BOTS/factory-lead-2/MEMORY.md" 100
bot architect "Architect"; mkfile "$BOTS/architect/MEMORY.md" 40960
bot factory-lead "Architect"; mkfile "$BOTS/factory-lead/MEMORY.md" 40960
run; rc=$?
ok "finds Factory Lead in factory-lead-2 and ignores other bots' large memory files" "[ $rc = 0 ] && grep -qF '$BOTS/factory-lead-2/MEMORY.md' '$T/out' && ! grep -qF '$BOTS/architect/MEMORY.md' '$T/out' && ! grep -qF '$BOTS/factory-lead/MEMORY.md' '$T/out'"
reset; bot factory-lead-1 "Factory Lead"; mkfile "$BOTS/factory-lead-1/MEMORY.md" 100
bot factory-lead-2 "Factory Lead"; mkfile "$BOTS/factory-lead-2/MEMORY.md" 20481
run; rc=$?
ok "two Factory Lead folders with one over exits 1 and names the right path" "[ $rc = 1 ] && grep -qF 'within the 20 KB limit: $BOTS/factory-lead-1/MEMORY.md' '$T/out' && grep -qF 'is over the 20 KB limit: 20481 bytes in $BOTS/factory-lead-2/MEMORY.md' '$T/out' && ! grep -qF 'is over the 20 KB limit: 100 bytes in $BOTS/factory-lead-1/MEMORY.md' '$T/out'"

echo "--- nothing to check"
rm -rf "$BOTS"
run; rc=$?
ok "no bots folder exits 0 with the no file line" "[ $rc = 0 ] && grep -qx 'no Factory Lead memory file to check' '$T/out'"
reset; bot architect "Architect"; mkfile "$BOTS/architect/MEMORY.md" 20481
run; rc=$?
ok "no Factory Lead bot exits 0 with the no file line" "[ $rc = 0 ] && grep -qx 'no Factory Lead memory file to check' '$T/out'"
reset; bot factory-lead-2 "Factory Lead"
run; rc=$?
ok "Factory Lead with no MEMORY.md exits 0 with the no file line" "[ $rc = 0 ] && grep -qx 'no Factory Lead memory file to check' '$T/out'"

echo "--- cannot check"
reset; bot factory-lead-2 "Factory Lead"; mkdir -p "$BOTS/factory-lead-2/MEMORY.md"
run; rc=$?
ok "MEMORY.md as a directory exits 2 with a reason on stderr" "[ $rc = 2 ] && [ -s '$T/err' ] && grep -qF '$BOTS/factory-lead-2/MEMORY.md' '$T/err'"
reset; bot factory-lead-2 "Factory Lead"; mkfile "$BOTS/factory-lead-2/MEMORY.md" 20481
mkdir -p "$BOTS/broken"; printf '{ not json\n' > "$BOTS/broken/bot.json"
run; rc=$?
ok "an invalid bot.json of another bot warns, is skipped, and the check still works" "[ $rc = 1 ] && grep -qi 'warning' '$T/err' && grep -qF '$BOTS/broken/bot.json' '$T/err' && grep -qF 'is over the 20 KB limit: 20481 bytes in $BOTS/factory-lead-2/MEMORY.md' '$T/out'"
mkdir -p "$BOTS/unreadable/bot.json"
run; rc=$?
ok "an unreadable bot.json of another bot warns and is skipped" "[ $rc = 1 ] && grep -qi 'warning' '$T/err' && grep -qF '$BOTS/unreadable/bot.json' '$T/err'"
reset; bot factory-lead-2 "Factory Lead"; mkfile "$BOTS/factory-lead-2/MEMORY.md" 20481
mkdir -p "$BOTS/empty"; : > "$BOTS/empty/bot.json"
run; rc=$?
ok "an empty bot.json warns, is skipped, and the check still works" "[ $rc = 1 ] && grep -qi 'warning' '$T/err' && grep -qF '$BOTS/empty/bot.json' '$T/err' && grep -qF 'is over the 20 KB limit: 20481 bytes in $BOTS/factory-lead-2/MEMORY.md' '$T/out'"

echo "--- arguments"
reset
run --bogus; rc=$?
ok "an unknown argument exits 2 with usage on stderr" "[ $rc = 2 ] && grep -q 'unknown argument' '$T/err' && grep -q 'Usage:' '$T/err'"
run --help; rc=$?
ok "--help exits 0 and prints usage" "[ $rc = 0 ] && grep -q 'Usage:' '$T/out'"

echo "--- read only"
reset; bot factory-lead-2 "Factory Lead"; mkfile "$BOTS/factory-lead-2/MEMORY.md" 20481
S0=$(tree_stat "$BOTS" | shasum | cut -c1-16)
run; rc=$?
S1=$(tree_stat "$BOTS" | shasum | cut -c1-16)
ok "the bots folder is unchanged after a run" "[ $rc = 1 ] && [ '$S0' = '$S1' ]"

echo "--- every prompt carries the memory rule once"
for f in "$D"/automations/*.txt "$D"/ofs/automations/*/automation.md; do
  rel=${f#"$D"/}
  # shellcheck disable=SC2034 # used inside the eval'd ok() assertion
  count=$(grep -oF -- "$RULE" "$f" | wc -l | tr -d ' ')
  ok "$rel contains the exact memory rule once" "[ \"\$count\" = 1 ]"
done

echo "--- both health sweep files name bin/memory-size.sh"
for f in "$D/automations/health-sweep.txt" "$D/ofs/automations/health-sweep/automation.md"; do
  rel=${f#"$D"/}
  ok "$rel names bin/memory-size.sh" "grep -qF 'bin/memory-size.sh' '$f'"
done

echo "--- no em dash or en dash"
dash_found=0
for f in "$D/bin/memory-size.sh" "$D"/automations/*.txt "$D"/ofs/automations/*/automation.md "$D/docs/playbook/conventions.md" "$D/docs/guide/cost.md" "$D/automations/README.md" "$D/changelog.d/DEV-814.md" "$D/tests/memory-size-suite.sh"; do
  LC_ALL=C grep -q $'\xe2\x80\x94' "$f" && dash_found=1
  LC_ALL=C grep -q $'\xe2\x80\x93' "$f" && dash_found=1
done
ok "no changed script, prompt or doc contains an em dash or en dash" "[ $dash_found = 0 ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
