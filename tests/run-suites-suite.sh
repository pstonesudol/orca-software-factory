#!/bin/bash
# shellcheck disable=SC2034
# tests/run-suites-suite.sh [REPO_DIR]
# Fixture tests for scripts/run-suites.sh: failing and hanging suites are named while another suite
# passes, SIGINT stays trappable in a started suite, each suite gets its own TMPDIR and runs once,
# concurrency honours --jobs, the heaviest suite starts first, and bad plans or inputs fail.
# Writes only inside its temp directory.
set -eo pipefail
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-run-suites-suite.XXXXXX")
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
RUNNER="$D/scripts/run-suites.sh"
RC=0

run_suites() { # OUT ARGS...
  local out="$1"; shift
  if bash "$RUNNER" "$@" > "$out" 2> "$out.err"; then RC=0; else RC=$?; fi
}

echo "--- one suite fails while another passes"
fx="$T/case-fail/tests"
mkdir -p "$fx"
cat > "$fx/afail-suite.sh" <<EOF
#!/bin/bash
echo "fail output"
sleep 0.3
exit 7
EOF
cat > "$fx/zpass-suite.sh" <<EOF
#!/bin/bash
echo "pass output"
sleep 0.5
EOF
printf 'afail-suite\t100\nzpass-suite\t90\n' > "$T/case-fail/weights.tsv"
run_suites "$T/fail.out" --shards 1 --jobs 2 --dir "$fx" --weights "$T/case-fail/weights.tsv" --timeout 5 1
ok "a failing suite makes the runner exit 1" '[ "$RC" = 1 ]'
ok "the failing suite is named in FAILED output" 'grep -Fq "FAILED: tests/afail-suite.sh (exit 7)" "$T/fail.out"'
ok "both the failing and passing suite logs are printed" 'grep -Fq "fail output" "$T/fail.out" && grep -Fq "pass output" "$T/fail.out"'
ok "the passing and failing trailers carry exit=0 and exit=7" 'grep -Fq "<== tests/zpass-suite.sh exit=0 seconds=" "$T/fail.out" && grep -Fq "<== tests/afail-suite.sh exit=7 seconds=" "$T/fail.out"'
ok "each suite in the failing run started exactly once" '[ "$(grep -c "^started tests/afail-suite.sh$" "$T/fail.out")" = 1 ] && [ "$(grep -c "^started tests/zpass-suite.sh$" "$T/fail.out")" = 1 ]'
ok "the runner never prints the old ==> marker" '! grep -Eq "^==> tests/" "$T/fail.out"'

echo "--- one suite hangs while another passes"
fx="$T/case-hang/tests"
mkdir -p "$fx"
cat > "$fx/ahang-suite.sh" <<EOF
#!/bin/bash
sleep 300 &
echo \$! > "$T/hang-child.pid"
echo "hang started"
wait
EOF
cat > "$fx/zpass-suite.sh" <<EOF
#!/bin/bash
echo "hang pair pass"
sleep 0.3
EOF
printf 'ahang-suite\t100\nzpass-suite\t90\n' > "$T/case-hang/weights.tsv"
run_suites "$T/hang.out" --shards 1 --jobs 2 --dir "$fx" --weights "$T/case-hang/weights.tsv" --timeout 2 1
ok "a hanging suite makes the runner exit 1" '[ "$RC" = 1 ]'
ok "the hung suite is named with its timeout" 'grep -Fq "FAILED: tests/ahang-suite.sh (timed out after 2s)" "$T/hang.out"'
ok "the passing suite still reports while another hangs" 'grep -Fq "hang pair pass" "$T/hang.out" && grep -Fq "<== tests/zpass-suite.sh exit=0 seconds=" "$T/hang.out"'
if [ -f "$T/hang-child.pid" ]; then
  cpid="$(cat "$T/hang-child.pid")"
  n=0
  while [ "$n" -lt 50 ] && kill -0 "$cpid" 2>/dev/null; do
    sleep 0.1
    n=$((n + 1))
  done
  if kill -0 "$cpid" 2>/dev/null; then
    hang_child_alive=1
    kill -KILL "$cpid" 2>/dev/null || true
  else
    hang_child_alive=0
  fi
else
  hang_child_alive=2
fi
ok "the hung suite's recorded child process is gone afterwards" '[ "$hang_child_alive" = 0 ]'

echo "--- a child that ignores TERM is killed with its process group on timeout"
fx="$T/case-ignterm/tests"
mkdir -p "$fx"
cat > "$fx/aignterm-suite.sh" <<EOF
#!/bin/bash
( trap "" TERM; exec sleep 300 ) &
echo \$! > "$T/ignterm-child.pid"
echo "ignterm started"
wait
EOF
cat > "$fx/zpass-suite.sh" <<EOF
#!/bin/bash
echo "ignterm pair pass"
sleep 0.3
EOF
printf 'aignterm-suite\t100\nzpass-suite\t90\n' > "$T/case-ignterm/weights.tsv"
run_suites "$T/ignterm.out" --shards 1 --jobs 2 --dir "$fx" --weights "$T/case-ignterm/weights.tsv" --timeout 2 1
ok "a suite whose child ignores TERM still times out with exit 1" '[ "$RC" = 1 ] && grep -Fq "FAILED: tests/aignterm-suite.sh (timed out after 2s)" "$T/ignterm.out"'
ok "the passing suite still reports beside the TERM-ignoring suite" 'grep -Fq "ignterm pair pass" "$T/ignterm.out" && grep -Fq "<== tests/zpass-suite.sh exit=0 seconds=" "$T/ignterm.out"'
if [ -f "$T/ignterm-child.pid" ]; then
  cpid="$(cat "$T/ignterm-child.pid")"
  n=0
  while [ "$n" -lt 50 ] && kill -0 "$cpid" 2>/dev/null; do
    sleep 0.1
    n=$((n + 1))
  done
  if kill -0 "$cpid" 2>/dev/null; then
    ignterm_child_alive=1
    kill -KILL "$cpid" 2>/dev/null || true
  else
    ignterm_child_alive=0
  fi
else
  ignterm_child_alive=2
fi
ok "the TERM-ignoring child is gone after the timeout KILL" '[ "$ignterm_child_alive" = 0 ]'

echo "--- the signal handler kills a TERM-ignoring child group after the grace period"
fx="$T/case-sigterm/tests"
mkdir -p "$fx"
cat > "$fx/asigkill-suite.sh" <<EOF
#!/bin/bash
( trap "" TERM; exec sleep 300 ) &
echo \$! > "$T/sigterm-child.pid"
echo "sigkill started"
wait
EOF
printf 'asigkill-suite\t100\n' > "$T/case-sigterm/weights.tsv"
bash "$RUNNER" --shards 1 --jobs 1 --dir "$fx" --weights "$T/case-sigterm/weights.tsv" --timeout 60 1 > "$T/sigterm.out" 2> "$T/sigterm.out.err" &
rpid=$!
n=0
while [ "$n" -lt 100 ] && [ ! -s "$T/sigterm-child.pid" ]; do
  sleep 0.1
  n=$((n + 1))
done
kill -TERM "$rpid" 2>/dev/null || true
rc=0
wait "$rpid" || rc=$?
if [ -f "$T/sigterm-child.pid" ]; then
  cpid="$(cat "$T/sigterm-child.pid")"
  n=0
  while [ "$n" -lt 50 ] && kill -0 "$cpid" 2>/dev/null; do
    sleep 0.1
    n=$((n + 1))
  done
  if kill -0 "$cpid" 2>/dev/null; then
    sigterm_child_alive=1
    kill -KILL "$cpid" 2>/dev/null || true
  else
    sigterm_child_alive=0
  fi
else
  sigterm_child_alive=2
fi
ok "the runner exits 143 after TERM while the suite child ignores TERM" '[ "$rc" = 143 ]'
ok "the signal handler kills the TERM-ignoring child group" '[ "$sigterm_child_alive" = 0 ]'

echo "--- TERM or INT during the process group lookup stops the suite and its child"
wait_pid_gone() { # PIDFILE
  local pidfile="$1" pid n
  [ -f "$pidfile" ] || return 1
  pid="$(cat "$pidfile")"
  n=0
  while [ "$n" -lt 50 ] && kill -0 "$pid" 2>/dev/null; do
    sleep 0.1
    n=$((n + 1))
  done
  if kill -0 "$pid" 2>/dev/null; then
    kill -KILL "$pid" 2>/dev/null || true
    return 1
  fi
  return 0
}
# startwindow_case holds the ps stub until this case releases it, so a loaded
# machine still gives the started suite time to write its pid files.
startwindow_case() { # NAME SIGNAL EXPECTED_RC [SUITE_DELAY_SECONDS]
  local name="$1" sig="$2" expected_rc="$3" delay="${4:-0}" dir="$T/case-$1" rc n gone ready in_window
  mkdir -p "$dir/tests" "$dir/bin"
  cat > "$dir/bin/ps" <<EOF
#!/bin/bash
touch "$dir/ps.called"
n=0
while [ "\$n" -lt 600 ] && [ ! -f "$dir/ps.release" ]; do
  sleep 0.1
  n=\$((n + 1))
done
touch "$dir/ps.done"
exec /bin/ps "\$@"
EOF
  chmod +x "$dir/bin/ps"
  cat > "$dir/tests/astartwin-suite.sh" <<EOF
#!/bin/bash
sleep $delay
echo \$\$ > "$dir/suite.pid"
sleep 300 &
echo \$! > "$dir/child.pid"
wait
EOF
  printf 'astartwin-suite\t100\n' > "$dir/weights.tsv"
  set -m
  PATH="$dir/bin:$PATH" bash "$RUNNER" --shards 1 --jobs 1 --dir "$dir/tests" --weights "$dir/weights.tsv" --timeout 60 1 > "$dir/out" 2> "$dir/out.err" &
  rpid=$!
  set +m
  n=0
  ready=0
  while [ "$n" -lt 300 ]; do
    if [ -f "$dir/ps.called" ] && [ -s "$dir/suite.pid" ] && [ -s "$dir/child.pid" ]; then
      ready=1
      break
    fi
    sleep 0.1
    n=$((n + 1))
  done
  kill -"$sig" "$rpid" 2>/dev/null || true
  in_window=0
  if [ "$ready" = 1 ] && [ ! -f "$dir/ps.done" ]; then in_window=1; fi
  touch "$dir/ps.release"
  rc=0
  wait "$rpid" || rc=$?
  ok "$name: $sig was sent after both pid files existed and while the ps stub still ran" '[ "$in_window" = 1 ]'
  ok "$name: the runner exits $expected_rc after $sig during the process group lookup" '[ "$rc" = "$expected_rc" ]'
  gone=0
  wait_pid_gone "$dir/suite.pid" && gone=1
  ok "$name: the just-started suite process is gone after $sig during the lookup" '[ "$gone" = 1 ]'
  gone=0
  wait_pid_gone "$dir/child.pid" && gone=1
  ok "$name: the just-started suite child process is gone after $sig during the lookup" '[ "$gone" = 1 ]'
}
startwindow_case term TERM 143
startwindow_case int INT 130
startwindow_case slowstart TERM 143 2

echo "--- SIGINT is not ignored in a started suite"
fx="$T/case-sig/tests"
mkdir -p "$fx"
cat > "$fx/sig-suite.sh" <<EOF
#!/bin/bash
trap ':' INT
trap -p INT > "$T/sigint.txt"
echo "sig suite done"
EOF
run_suites "$T/sig.out" --shards 1 --jobs 1 --dir "$fx" --timeout 5 1
ok "the SIGINT fixture suite exits 0" '[ "$RC" = 0 ] && [ -f "$T/sigint.txt" ]'
sig_ok=0
if grep -Fq "trap -- ':' SIGINT" "$T/sigint.txt" 2>/dev/null; then
  sig_ok=1
fi
ok "the started suite does not inherit SIGINT ignored" '[ "$sig_ok" = 1 ]'

echo "--- separate TMPDIRs exist while each suite runs and differ"
fx="$T/case-tmp/tests"
mkdir -p "$fx"
for name in atmp ztmp; do
  cat > "$fx/$name-suite.sh" <<EOF
#!/bin/bash
printf '%s\n' "\$TMPDIR" > "$T/$name.tmpdir"
if [ -d "\$TMPDIR" ] && [ -w "\$TMPDIR" ]; then
  echo yes > "$T/$name.tmpdir-ok"
else
  echo no > "$T/$name.tmpdir-ok"
fi
sleep 0.4
EOF
done
run_suites "$T/tmp.out" --shards 1 --jobs 2 --dir "$fx" --timeout 5 1
a_tmp="$(cat "$T/atmp.tmpdir" 2>/dev/null || true)"
b_tmp="$(cat "$T/ztmp.tmpdir" 2>/dev/null || true)"
a_dir="$(dirname "$a_tmp")"
same_parent=0
case "$a_dir" in
  */ofs-run-suites.*/tmp) same_parent=1 ;;
esac
ok "the TMPDIR run exits 0" '[ "$RC" = 0 ]'
ok "the two suites get different TMPDIR values" '[ -n "$a_tmp" ] && [ -n "$b_tmp" ] && [ "$a_tmp" != "$b_tmp" ]'
ok "each TMPDIR exists and is writable while its suite runs" '[ "$(cat "$T/atmp.tmpdir-ok")" = yes ] && [ "$(cat "$T/ztmp.tmpdir-ok")" = yes ]'
ok "both TMPDIRs sit under the runner work directory" '[ "$same_parent" = 1 ] && [ "$a_dir" = "$(dirname "$b_tmp")" ]'
ok "the runner removes the work directory afterwards" '[ ! -e "$a_tmp" ] && [ ! -e "$b_tmp" ]'

echo "--- each planned suite runs exactly once"
fx="$T/case-once/tests"
mkdir -p "$fx"
for name in once-a once-b once-c; do
  cat > "$fx/$name-suite.sh" <<EOF
#!/bin/bash
basename "\$0" >> "$T/once-counter"
sleep 0.1
EOF
done
run_suites "$T/once.out" --shards 1 --jobs 2 --dir "$fx" --timeout 5 1
ok "the once run exits 0" '[ "$RC" = 0 ]'
printf '%s\n' once-a-suite.sh once-b-suite.sh once-c-suite.sh | sort > "$T/once-expected"
sort "$T/once-counter" > "$T/once-actual"
ok "the counter has one line for each planned suite" 'cmp -s "$T/once-expected" "$T/once-actual"'

echo "--- concurrency honours --jobs"
fx="$T/case-conc/tests"
mkdir -p "$fx" "$T/markers"
for name in c1 c2 c3; do
  cat > "$fx/$name-suite.sh" <<EOF
#!/bin/bash
mkdir "$T/markers/\$\$"
ls "$T/markers" | wc -l | tr -d ' ' >> "$T/overlap"
sleep 0.6
rmdir "$T/markers/\$\$"
EOF
done
: > "$T/overlap"
run_suites "$T/conc2.out" --shards 1 --jobs 2 --dir "$fx" --timeout 10 1
max_two="$(sort -nr "$T/overlap" | head -n 1)"
ok "the two-job concurrency run exits 0" '[ "$RC" = 0 ]'
ok "with --jobs 2 the observed maximum overlap is exactly 2" '[ "$max_two" = 2 ]'
: > "$T/overlap"
run_suites "$T/conc1.out" --shards 1 --jobs 1 --dir "$fx" --timeout 10 1
max_one="$(sort -nr "$T/overlap" | head -n 1)"
ok "the one-job concurrency run exits 0" '[ "$RC" = 0 ]'
ok "with --jobs 1 the observed maximum overlap is 1" '[ "$max_one" = 1 ]'

echo "--- heaviest suite starts first"
fx="$T/case-order/tests"
mkdir -p "$fx"
cat > "$fx/heavy-suite.sh" <<EOF
#!/bin/bash
echo heavy
sleep 0.3
EOF
cat > "$fx/light-suite.sh" <<EOF
#!/bin/bash
echo light
EOF
printf 'heavy-suite\t300\nlight-suite\t10\n' > "$T/case-order/weights.tsv"
run_suites "$T/order.out" --shards 1 --jobs 2 --dir "$fx" --weights "$T/case-order/weights.tsv" --timeout 5 1
first_started="$(grep '^started ' "$T/order.out" | head -n 1 || true)"
ok "the first started line names the heaviest fixture suite" '[ "$first_started" = "started tests/heavy-suite.sh" ]'

echo "--- a planned path that is not a readable file fails before running"
fx="$T/case-bad/tests"
mkdir -p "$fx" "$fx/bad-suite.sh"
cat > "$fx/good-suite.sh" <<EOF
#!/bin/bash
echo ran > "$T/bad-ran"
EOF
run_suites "$T/bad.out" --shards 1 --jobs 1 --dir "$fx" --timeout 5 1
ok "an unreadable planned path exits 1 and names it" '[ "$RC" = 1 ] && grep -Fq "bad-suite.sh" "$T/bad.out.err"'
ok "no suite starts when a planned path is not readable" '[ ! -e "$T/bad-ran" ]'

echo "--- out of range shard index and empty suite directory"
run_suites "$T/range.out" --shards 4 --jobs 1 --dir "$T/case-order/tests" --weights "$T/case-order/weights.tsv" --timeout 5 5
ok "an out of range shard index exits non-zero with a message" '[ "$RC" != 0 ] && grep -Eq "shard index|outside" "$T/range.out.err"'
mkdir -p "$T/case-empty/tests"
run_suites "$T/empty.out" --shards 1 --jobs 1 --dir "$T/case-empty/tests" --timeout 5 1
ok "an empty suite directory exits non-zero with a message" '[ "$RC" != 0 ] && grep -Eq "no \*-suite|no test suites|shard plan" "$T/empty.out.err"'

echo "--- works from any working directory"
repo="$T/runner-repo"
mkdir -p "$repo/scripts" "$repo/tests" "$T/decoy/tests"
cp "$D/scripts/run-suites.sh" "$D/scripts/shard-suites.sh" "$repo/scripts/"
cat > "$repo/tests/fromrepo-suite.sh" <<EOF
#!/bin/bash
echo "ran from the runner repo"
EOF
cat > "$T/decoy/tests/fromrepo-suite.sh" <<EOF
#!/bin/bash
echo "ran from the decoy checkout"
EOF
RC=0
(cd "$T/decoy" && bash "$repo/scripts/run-suites.sh" --shards 1 --jobs 1 --timeout 5 1) > "$T/cwd.out" 2> "$T/cwd.out.err" || RC=$?
ok "the runner works from another working directory and exits 0" '[ "$RC" = 0 ]'
ok "it runs the suite from its own repository, not the caller's checkout" 'grep -Fq "ran from the runner repo" "$T/cwd.out" && ! grep -Fq "ran from the decoy checkout" "$T/cwd.out"'

echo "--- no em dash or en dash in the new script and suite"
EM=$(printf '\342\200\224'); EN=$(printf '\342\200\223')
HAS_DASH=0
LC_ALL=C grep -q "$EM" "$D/scripts/run-suites.sh" && HAS_DASH=1
LC_ALL=C grep -q "$EN" "$D/scripts/run-suites.sh" && HAS_DASH=1
LC_ALL=C grep -q "$EM" "$D/tests/run-suites-suite.sh" && HAS_DASH=1
LC_ALL=C grep -q "$EN" "$D/tests/run-suites-suite.sh" && HAS_DASH=1
ok "the new runner and its suite contain no em or en dash" '[ "$HAS_DASH" = 0 ]'

echo
echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
