#!/bin/bash
# shellcheck disable=SC2034
# tests/run-parts-suite.sh [REPO_DIR]
# Tests tests/run-parts.sh and the wrapper layout: every part of the remediate, merge and
# cleanup wrappers exists, no part is listed in two wrappers, and every suite that sources
# one of the three libraries is listed in the matching wrapper.
set -eo pipefail
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-run-parts-suite.XXXXXX")
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
RUNNER="$D/tests/run-parts.sh"

FIX="$T/fixture"
mkdir -p "$FIX"
cat > "$FIX/pass1-suite.sh" <<'EOF'
#!/bin/bash
echo "part pass1 $*"
echo "RESULT: 2 passed, 0 failed"
exit 0
EOF
cat > "$FIX/pass2-suite.sh" <<'EOF'
#!/bin/bash
echo "part pass2 $*"
echo "RESULT: 3 passed, 0 failed"
exit 0
EOF
cat > "$FIX/failing-suite.sh" <<'EOF'
#!/bin/bash
echo "part failing $*"
echo "RESULT: 1 passed, 2 failed"
exit 1
EOF
cat > "$FIX/last-suite.sh" <<'EOF'
#!/bin/bash
echo "part last ran $*"
echo "RESULT: 1 passed, 0 failed"
exit 0
EOF
cat > "$FIX/args-suite.sh" <<'EOF'
#!/bin/bash
printf 'argc=%s arg1=%s\n' "$#" "${1:-}" > "$RUN_PARTS_ARGS"
echo "RESULT: 1 passed, 0 failed"
exit 0
EOF

write_wrapper() { # FILE PARTS...
  local file=$1
  shift
  {
    printf '#!/bin/bash\n'
    printf '# %s\n' "$(basename "$file")"
    printf '# suite-parts: %s\n' "$*"
    printf 'exec bash "%s" "$0" "$@"\n' "$RUNNER"
  } > "$file"
}
write_wrapper "$FIX/all-suite.sh" pass1-suite.sh pass2-suite.sh
write_wrapper "$FIX/mixed-suite.sh" pass1-suite.sh failing-suite.sh last-suite.sh
write_wrapper "$FIX/missing-suite.sh" pass1-suite.sh nope-suite.sh
write_wrapper "$FIX/empty-suite.sh"
cat > "$FIX/nomarker-suite.sh" <<'EOF'
#!/bin/bash
echo "RESULT: 1 passed, 0 failed"
EOF
write_wrapper "$FIX/outer-suite.sh" pass1-suite.sh all-suite.sh
write_wrapper "$FIX/args-wrapper-suite.sh" args-suite.sh

echo "--- runner: all parts pass"
if out=$(bash "$FIX/all-suite.sh" 2>&1); then rc=0; else rc=$?; fi
ok "all pass: exit 0" '[ "$rc" = 0 ]'
ok "all pass: each part output is printed" 'printf "%s\n" "$out" | grep -q "part pass1" && printf "%s\n" "$out" | grep -q "part pass2"'
ok "all pass: counted result is summed" 'printf "%s\n" "$out" | grep -qx "RESULT: 5 passed, 0 failed"'

echo "--- runner: one fails but the rest still run"
if out=$(bash "$FIX/mixed-suite.sh" 2>&1); then rc=0; else rc=$?; fi
ok "one failure: exit 1" '[ "$rc" = 1 ]'
ok "one failure: the part after the failure still ran" 'printf "%s\n" "$out" | grep -q "part last ran"'
ok "one failure: failed part name is printed" 'printf "%s\n" "$out" | grep -q "run-parts: failed part: failing-suite.sh"'
ok "one failure: counted results are summed" 'printf "%s\n" "$out" | grep -qx "RESULT: 4 passed, 2 failed"'

echo "--- runner: wrapper errors exit 2"
if out=$(bash "$FIX/missing-suite.sh" 2>&1); then rc=0; else rc=$?; fi
ok "missing part: exit 2 and names the part" '[ "$rc" = 2 ] && printf "%s\n" "$out" | grep -q "missing part: nope-suite.sh"'
if out=$(bash "$FIX/empty-suite.sh" 2>&1); then rc=0; else rc=$?; fi
ok "empty part list: exit 2 and says the suite-parts line is empty" '[ "$rc" = 2 ] && printf "%s\n" "$out" | grep -q "empty suite-parts line"'
if out=$(bash "$RUNNER" "$FIX/nomarker-suite.sh" 2>&1); then rc=0; else rc=$?; fi
ok "no marker line: exit 2" '[ "$rc" = 2 ] && printf "%s\n" "$out" | grep -q "no suite-parts line"'
if out=$(bash "$FIX/outer-suite.sh" 2>&1); then rc=0; else rc=$?; fi
ok "nested wrapper: exit 2 and names the wrapper part" '[ "$rc" = 2 ] && printf "%s\n" "$out" | grep -q "part is itself a wrapper: all-suite.sh"'

echo "--- runner: repo argument passed on"
receipt="$T/args.out"
RUN_PARTS_ARGS="$receipt" bash "$FIX/args-wrapper-suite.sh" /tmp/some/repo >/dev/null 2>&1
ok "repo argument is passed to the part" 'grep -qx "argc=1 arg1=/tmp/some/repo" "$receipt"'
rm -f "$receipt"
RUN_PARTS_ARGS="$receipt" bash "$FIX/args-wrapper-suite.sh" >/dev/null 2>&1
ok "no repo argument leaves the part with no arguments" 'grep -qx "argc=0 arg1=" "$receipt"'

echo "--- real repo wrappers"
check_wrapper() { # WRAPPER [LIB]
  local wrapper="$D/tests/$1" lib="${2:-}" base marker parts part
  base="$(basename "$wrapper")"
  marker="$(sed -n 's/^# suite-parts:[[:space:]]*//p' "$wrapper" | head -n 1)"
  ok "$base has a suite-parts line that starts with exec of run-parts.sh" 'grep -Fq "exec bash \"\$(dirname \"\$0\")/run-parts.sh\" \"\$0\" \"\$@\"" "$wrapper"'
  ok "$base names at least one part" '[ -n "'"$marker"'" ]'
  local all_ok=1
    # shellcheck disable=SC2086
for part in $marker; do
    [ -f "$D/tests/$part" ] || all_ok=0
    if grep -q '^# suite-parts:' "$D/tests/$part"; then all_ok=0; fi
  done
  ok "$base names only existing non-wrapper parts" '[ "$all_ok" = 1 ]'
  if [ -n "$lib" ]; then
    local missing="" s
    for s in "$D"/tests/*-suite.sh; do
      s="${s##*/}"
      grep -q '^# suite-parts:' "$D/tests/$s" && continue
      [ "$s" = "run-parts-suite.sh" ] && continue
      if grep -Eq "^[[:space:]]*(\\.|source)[[:space:]].*$lib" "$D/tests/$s"; then
        case " $marker " in
          *" $s "*) ;;
          *) missing="$missing $s";;
        esac
      fi
    done
    ok "$base lists every suite that sources $lib" '[ -z "'"$missing"'" ]'
  fi
}
check_wrapper remediate-suite.sh remediate-lib.sh
check_wrapper merge-suite.sh merge-lib.sh
check_wrapper cleanup-suite.sh cleanup-lib.sh

echo "--- no part is listed in two wrappers"
dup=""
for w in "$D/tests/remediate-suite.sh" "$D/tests/merge-suite.sh" "$D/tests/cleanup-suite.sh"; do
  marker="$(sed -n 's/^# suite-parts:[[:space:]]*//p' "$w" | head -n 1)"
  for part in $marker; do
    n="$(grep -l -E "^# suite-parts:.*(^| )$part( |$)" "$D/tests/remediate-suite.sh" "$D/tests/merge-suite.sh" "$D/tests/cleanup-suite.sh" 2>/dev/null | wc -l | tr -d ' ')"
    [ "$n" -le 1 ] || dup="$dup $part"
  done
done
ok "no wrapper part appears in two wrappers" '[ -z "$dup" ]'

echo
echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
