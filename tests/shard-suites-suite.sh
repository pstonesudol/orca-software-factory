#!/bin/bash
# shellcheck disable=SC2034
# tests/shard-suites-suite.sh [REPO_DIR]
# Tests scripts/shard-suites.sh (deterministic balance, default weights, coverage verification)
# and the static CI workflow shape for the parallel suite jobs.
set -eo pipefail
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-shard-suites.XXXXXX")
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
PLANNER="$D/scripts/shard-suites.sh"

fixture="$T/fixture/tests"
mkdir -p "$fixture"
for n in alpha beta gamma delta epsilon; do
  : > "$fixture/$n-suite.sh"
done
cat > "$fixture/suite-weights.tsv" <<'EOF'
# fixture weights
alpha-suite	100
beta-suite	80
gamma-suite	70
delta-suite	50
epsilon-suite	30
EOF

echo "--- real repository coverage"
real_expected="$(cd "$D" && for f in tests/*-suite.sh; do grep -q '^# suite-parts:' "$f" || printf '%s\n' "$f"; done | sort)"
real_union="$(for i in 1 2 3 4 5 6 7 8; do bash "$PLANNER" --shards 8 "$i"; done | sort)"
ok "union of shards 1 to 8 equals tests/*-suite.sh without wrappers exactly" '[ "$real_union" = "$real_expected" ]'
ok "no duplicate suite path across the eight shards" '[ "$(printf "%s\n" "$real_union" | wc -l | tr -d " ")" = "$(printf "%s\n" "$real_union" | sort -u | wc -l | tr -d " ")" ]'
real_wrappers="$(cd "$D" && grep -l '^# suite-parts:' tests/*-suite.sh 2>/dev/null | sort || true)"
if [ -n "$real_wrappers" ]; then
  wrapper_planned=0
  for w in $real_wrappers; do
    if printf '%s\n' "$real_union" | grep -Fxq "$w"; then wrapper_planned=1; fi
  done
  ok "no real wrapper suite is planned by the shards" '[ "$wrapper_planned" = 0 ]'
fi

echo "--- default planner group count"
default_lines="$(bash "$PLANNER" --plan | grep -c "^shard ")"
ok "planner default --plan prints exactly eight shard lines" '[ "$default_lines" = 8 ]'
ok "planner --help says --shards 8" 'bash "$PLANNER" --help | grep -Fq -- "--shards 8"'

echo "--- wrappers are excluded and their parts shard at 8 and 5 shards"
wrap="$T/wrap/tests"
mkdir -p "$wrap"
for n in part-a part-b part-c; do
  : > "$wrap/$n-suite.sh"
done
: > "$wrap/other-suite.sh"
printf '#!/bin/bash\n# suite-parts: part-a-suite.sh part-b-suite.sh\nexec bash "$(dirname "$0")/run-parts.sh" "$0" "$@"\n' > "$wrap/wrapped-suite.sh"
wrap_expected="$(printf '%s\n' "$wrap"/part-*-suite.sh "$wrap"/other-suite.sh | sort)"
for shards in 8 5; do
  if bash "$PLANNER" --shards "$shards" --dir "$wrap" --verify > "$T/verify-wrap-$shards.out" 2>&1; then wrap_v=0; else wrap_v=$?; fi
  ok "wrapper fixture verifies at $shards shards" '[ "$wrap_v" = 0 ]'
  wrap_union="$(for i in $(seq 1 "$shards"); do bash "$PLANNER" --shards "$shards" --dir "$wrap" "$i"; done | sort)"
  ok "wrapper fixture parts and other suites are covered exactly once at $shards shards" '[ "$wrap_union" = "$wrap_expected" ]'
  ok "wrapper fixture never plans the wrapper at $shards shards" '! printf "%s\n" "$wrap_union" | grep -q "wrapped-suite.sh"'
done
mkdir -p "$T/bad-wrap/tests"
: > "$T/bad-wrap/tests/alpha-suite.sh"
printf '#!/bin/bash\n# suite-parts: alpha-suite.sh gone-suite.sh\n' > "$T/bad-wrap/tests/missing-suite.sh"
if bash "$PLANNER" --shards 2 --dir "$T/bad-wrap/tests" --plan > "$T/bad-wrap.out" 2>&1; then bw=0; else bw=$?; fi
ok "a wrapper naming a missing part is an error" '[ "$bw" != 0 ] && grep -q "missing part: gone-suite.sh" "$T/bad-wrap.out"'
mkdir -p "$T/empty-wrap/tests"
: > "$T/empty-wrap/tests/alpha-suite.sh"
printf '#!/bin/bash\n# suite-parts:\n' > "$T/empty-wrap/tests/empty-suite.sh"
if bash "$PLANNER" --shards 2 --dir "$T/empty-wrap/tests" --plan > "$T/empty-wrap.out" 2>&1; then ew=0; else ew=$?; fi
ok "a wrapper naming no parts is an error" '[ "$ew" != 0 ] && grep -q "empty suite-parts line" "$T/empty-wrap.out"'

echo "--- verify"
if bash "$PLANNER" --shards 8 --verify > "$T/verify-real.out" 2>&1; then verify_real=0; else verify_real=$?; fi
ok "--verify exits 0 on the real repository" '[ "$verify_real" = 0 ]'
if bash "$PLANNER" --shards 4 --verify > "$T/verify-real-4.out" 2>&1; then verify_real4=0; else verify_real4=$?; fi
ok "--shards 4 --verify still exits 0 on the real repository" '[ "$verify_real4" = 0 ]'
plan_real_4="$(for i in 1 2 3 4; do bash "$PLANNER" --shards 4 "$i"; done | sort)"
ok "--shards 4 still plans every real suite exactly once" '[ "$plan_real_4" = "$real_expected" ]'

mkdir -p "$T/drop/tests" "$T/drop-sort"
: > "$T/drop/tests/alpha-suite.sh"
: > "$T/drop/tests/dropped-suite.sh"
real_sort="$(command -v sort)"
cat > "$T/drop-sort/sort" <<EOF
#!/bin/bash
"$real_sort" "\$@" | awk 'index(\$0, "\tdropped-suite.sh\t") == 0'
EOF
chmod +x "$T/drop-sort/sort"
if PATH="$T/drop-sort:$PATH" bash "$PLANNER" --shards 2 --dir "$T/drop/tests" --verify > "$T/verify-drop.out" 2>&1; then verify_drop=0; else verify_drop=$?; fi
ok "--verify exits non-zero when a suite is missing from the union" '[ "$verify_drop" != 0 ]'
ok "--verify prints the missing suite in its diff" 'grep -q "dropped-suite.sh" "$T/verify-drop.out"'

echo "--- determinism and plan output"
plan_one="$(bash "$PLANNER" --shards 3 --dir "$fixture" --plan)"
plan_two="$(bash "$PLANNER" --shards 3 --dir "$fixture" --plan)"
ok "two --plan runs on the same fixture are byte identical" '[ "$plan_one" = "$plan_two" ]'
ok "--plan prints every shard with its total weight" 'printf "%s\n" "$plan_one" | grep -q "^shard 3: total " && printf "%s\n" "$plan_one" | grep -q "^shard 1: total "'

echo "--- default weight"
mkdir -p "$T/default/tests"
: > "$T/default/tests/heavy-suite.sh"
: > "$T/default/tests/new-suite.sh"
: > "$T/default/tests/small-suite.sh"
printf 'heavy-suite\t100\nsmall-suite\t10\n' > "$T/default/tests/suite-weights.tsv"
default_plan="$(bash "$PLANNER" --shards 2 --dir "$T/default/tests" --plan)"
ok "a suite missing from weights gets the default weight 60" 'printf "%s\n" "$default_plan" | grep -q "^shard 2: total 70s$"'
default_union="$(for i in 1 2; do bash "$PLANNER" --shards 2 --dir "$T/default/tests" "$i"; done)"
ok "a suite missing from weights is assigned to exactly one shard" '[ "$(printf "%s\n" "$default_union" | grep -c "new-suite\.sh")" = 1 ]'

echo "--- weights parsing"
mkdir -p "$T/parse/tests"
for n in alpha beta gamma; do
  : > "$T/parse/tests/$n-suite.sh"
done
cat > "$T/parse/tests/suite-weights.tsv" <<'EOF'
# comment line

alpha-suite	100   
beta-suite	50	
unknown-suite	999
EOF
if bash "$PLANNER" --shards 2 --dir "$T/parse/tests" --verify > "$T/parse.out" 2>&1; then parse_rc=0; else parse_rc=$?; fi
ok "comments, blank lines, trailing whitespace and unknown suites are ignored" '[ "$parse_rc" = 0 ]'
parse_plan="$(bash "$PLANNER" --shards 2 --dir "$T/parse/tests" --plan)"
ok "unknown weight rows are not added as suites" '! printf "%s\n" "$parse_plan" | grep -q "unknown-suite"'
ok "all fixture suites are still planned" '[ "$(printf "%s\n" "$parse_plan" | grep -c -- "-suite\.sh")" = 3 ]'

echo "--- balance on the real weights"
real_plan="$(bash "$PLANNER" --plan)"
max_shard="$(printf '%s\n' "$real_plan" | sed -n 's/^shard [0-9][0-9]*: total \([0-9][0-9]*\)s$/\1/p' | sort -nr | head -n 1)"
total_weight="$(printf '%s\n' "$real_plan" | sed -n 's/^shard [0-9][0-9]*: total \([0-9][0-9]*\)s$/\1/p' | awk '{ s += $1 } END { print s + 0 }')"
max_suite="$(awk -F '\t' '!/^[[:space:]]*#/ && NF >= 2 { v = $2; gsub(/[[:space:]]/, "", v); if (v ~ /^[0-9]+$/ && v > m) m = v } END { print m + 0 }' "$D/tests/suite-weights.tsv")"
balanced=0
if awk -v m="$max_shard" -v s="$max_suite" -v t="$total_weight" 'BEGIN { limit = 1.35 * t / 8; if (s > limit) limit = s; exit !(m > 0 && m <= limit) }'; then
  balanced=1
fi
ok "heaviest shard is no more than max(heaviest suite, 1.35 * total / 8)" '[ "$balanced" = 1 ]'

echo "--- macOS weights coverage and balance"
if [ -f "$D/tests/suite-weights-macos.tsv" ]; then
  if bash "$PLANNER" --shards 5 --weights "$D/tests/suite-weights-macos.tsv" --verify > "$T/verify-macos.out" 2>&1; then verify_macos=0; else verify_macos=$?; fi
  ok "shard-suites.sh --shards 5 --verify passes with the macOS weights" '[ "$verify_macos" = 0 ]'
  mac_union="$(for i in 1 2 3 4 5; do bash "$PLANNER" --shards 5 --weights "$D/tests/suite-weights-macos.tsv" "$i"; done | sort)"
  mac_union_count="$(printf '%s\n' "$mac_union" | wc -l | tr -d ' ')"
  mac_union_unique="$(printf '%s\n' "$mac_union" | sort -u | wc -l | tr -d ' ')"
  ok "the five macOS groups cover every tests/*-suite.sh exactly once" '[ "$mac_union" = "$real_expected" ] && [ "$mac_union_count" = "$mac_union_unique" ]'
  mac_plan="$(bash "$PLANNER" --shards 5 --weights "$D/tests/suite-weights-macos.tsv" --plan)"
  mac_max_shard="$(printf '%s\n' "$mac_plan" | sed -n "s/^shard [0-9][0-9]*: total \\([0-9][0-9]*\\)s\$/\\1/p" | sort -nr | head -n 1)"
  mac_total="$(printf '%s\n' "$mac_plan" | sed -n "s/^shard [0-9][0-9]*: total \\([0-9][0-9]*\\)s\$/\\1/p" | awk "{ s += \$1 } END { print s + 0 }")"
  mac_max_suite="$(awk -F '\t' '!/^[[:space:]]*#/ && NF >= 2 { v = $2; gsub(/[[:space:]]/, "", v); if (v ~ /^[0-9]+$/ && v > m) m = v } END { print m + 0 }' "$D/tests/suite-weights-macos.tsv")"
  mac_balanced=0
  if awk -v m="$mac_max_shard" -v s="$mac_max_suite" -v t="$mac_total" 'BEGIN { limit = 1.35 * t / 5; if (s > limit) limit = s; exit !(m > 0 && m <= limit) }'; then
    mac_balanced=1
  fi
  ok "heaviest macOS group is no more than max(heaviest suite, 1.35 * total / 5)" '[ "$mac_balanced" = 1 ]'
else
  fail=$((fail + 1))
  echo "FAIL  tests/suite-weights-macos.tsv is missing"
fi

echo "--- edge cases"
fixture_expected="$(printf '%s\n' "$fixture"/*-suite.sh | sort)"
fixture_union="$(bash "$PLANNER" --shards 1 --dir "$fixture" 1 | sort)"
ok "--shards 1 returns every fixture suite" '[ "$fixture_union" = "$fixture_expected" ]'
if bash "$PLANNER" --shards 5 --dir "$fixture" 0 >/dev/null 2>&1; then idx_zero=0; else idx_zero=$?; fi
ok "index 0 exits non-zero" '[ "$idx_zero" != 0 ]'
if bash "$PLANNER" --shards 5 --dir "$fixture" 6 >/dev/null 2>&1; then idx_six=0; else idx_six=$?; fi
ok "index 6 exits non-zero with five shards" '[ "$idx_six" != 0 ]'
if bash "$PLANNER" --shards 5 --dir "$fixture" abc >/dev/null 2>&1; then idx_alpha=0; else idx_alpha=$?; fi
ok "non-numeric index exits non-zero" '[ "$idx_alpha" != 0 ]'
if bash "$PLANNER" --shards 4 --dir "$fixture" 5 >/dev/null 2>&1; then idx_five=0; else idx_five=$?; fi
ok "index 5 exits non-zero with four shards" '[ "$idx_five" != 0 ]'
mkdir -p "$T/empty/tests"
if bash "$PLANNER" --dir "$T/empty/tests" 1 >/dev/null 2>&1; then empty_rc=0; else empty_rc=$?; fi
ok "empty suite directory exits non-zero" '[ "$empty_rc" != 0 ]'

echo "--- workflow statics"
ci="$D/.github/workflows/ci.yml"
job_block() { # JOB_ID
  awk -v id="$1" '$0 == "  " id ":" { inside = 1; next } inside && /^  [A-Za-z0-9_-]+:/ { exit } inside { print }' "$ci"
}
job_block suites > "$T/job-suites.yml"
job_block formula > "$T/job-formula.yml"
job_block tests > "$T/job-tests.yml"
matrix_shards_of() { # WORKFLOW_FILE
  local wf="$1" line inner
  line="$(grep -E '^[[:space:]]*shard: \[.*\]$' "$wf" | head -n 1)"
  [ -n "$line" ] || return 1
  inner="${line#*[}"
  inner="${inner%]*}"
  printf '%s\n' "$inner" | tr ',' ' '
}
check_matrix() { # WORKFLOW_FILE [VERIFY_COUNT]
  local wf="$1" verify="${2:-}" entries item count=0 default_shards
  [ -f "$wf" ] || return 1
  entries="$(matrix_shards_of "$wf")" || return 1
  default_shards="$(bash "$PLANNER" --plan | grep -c '^shard ')"
  [ -n "$default_shards" ] || return 1
  for item in $entries; do
    case "$item" in
      ''|*[!0-9]*) return 1;;
    esac
    count=$((count + 1))
    [ "$item" -eq "$count" ] || return 1
  done
  [ "$count" -eq "$default_shards" ] || return 1
  if [ -n "$verify" ]; then
    [ "$count" -eq "$verify" ] || return 1
  fi
  return 0
}
ok "suites job declares shard matrix [1, 2, 3, 4, 5, 6, 7, 8]" 'grep -Fq "shard: [1, 2, 3, 4, 5, 6, 7, 8]" "$T/job-suites.yml"'
verify_count="$(sed -n 's/.*shard-suites\.sh --shards \([0-9][0-9]*\) --verify.*/\1/p' "$T/job-tests.yml" | head -n 1)"
ok "ci.yml matrix is 1..N with matching planner default and tests verify count" 'check_matrix "$ci" "$verify_count"'
ok "release.yml matrix is 1..N with matching planner default" 'check_matrix "$D/.github/workflows/release.yml"'
sed 's/shard: \[1, 2, 3, 4, 5, 6, 7, 8\]/shard: [1, 2, 3, 4, 5, 6, 7]/' "$ci" > "$T/ci-missing.yml"
sed 's/shard: \[1, 2, 3, 4, 5, 6, 7, 8\]/shard: [1, 2, 3, 4, 5, 6, 7, 7]/' "$ci" > "$T/ci-duplicate.yml"
ok "matrix helper rejects a workflow with a missing last group" '! check_matrix "$T/ci-missing.yml"'
ok "matrix helper rejects a workflow with a duplicated group" '! check_matrix "$T/ci-duplicate.yml"'
ok "ci.yml uses macOS only for the formula job" '[ "$(grep -v "^#" "$ci" | grep -i macos)" = "    runs-on: macos-latest" ]'
ok "suites job runs on plain ubuntu-latest" '[ "$(grep -E "^    runs-on:" "$T/job-suites.yml")" = "    runs-on: ubuntu-latest" ]'
ok "suites job keeps the 30 minute job limit" '[ "$(grep -c -E "^    timeout-minutes:" "$T/job-suites.yml")" = 1 ] && grep -Fxq "    timeout-minutes: 30" "$T/job-suites.yml"'
ok "formula job runs on plain macos-latest" '[ "$(grep -E "^    runs-on:" "$T/job-formula.yml")" = "    runs-on: macos-latest" ]'
ok "tests job runs on plain ubuntu-latest" '[ "$(grep -E "^    runs-on:" "$T/job-tests.yml")" = "    runs-on: ubuntu-latest" ]'
ok "CI runs on pull requests and on push to main and factory/batch/** only" 'grep -Eq "^  pull_request:$" "$ci" && [ "$(grep -A1 -E "^  push:$" "$ci" | tail -n 1)" = "    branches: [main, '"'"'factory/batch/**'"'"']" ]'
ok "job names stay suites N" 'grep -Fxq "    name: suites \${{ matrix.shard }}" "$T/job-suites.yml"'
ok "suites job keeps fail-fast false" 'grep -Fxq "      fail-fast: false" "$T/job-suites.yml"'
ok "tests gate runs with if: always()" 'grep -Eq "^    if: always\(\)$" "$T/job-tests.yml"'
ok "tests gate needs suites and formula" 'grep -Eq "^    needs: \[suites, formula\]$" "$T/job-tests.yml"'
ok "tests gate no longer names syntax" '! grep -Eq "syntax" "$T/job-tests.yml"'
ok "tests gate verifies the suite coverage" 'grep -Fq "shard-suites.sh --shards 8 --verify" "$T/job-tests.yml"'
ok "ci.yml declares no syntax job" '! grep -Eq "^  syntax:" "$ci"'
ok "ci.yml has no job named scripts syntax" '! grep -Eq "^    name: scripts syntax[[:space:]]*$" "$ci"'
macos_jobs="$(grep -E "^    runs-on:" "$ci" | grep -c macos || true)"
ok "ci.yml declares exactly one job that can use macOS: formula" '[ "$macos_jobs" = 1 ] && grep -Fxq "    runs-on: macos-latest" "$T/job-formula.yml" && grep -Fxq "    runs-on: ubuntu-latest" "$T/job-suites.yml"'
step_syntax="$(awk '/^      - name: Syntax check every script$/ { inside = 1; next } inside && /^      - / { exit } inside { print }' "$T/job-suites.yml")"
syntax_step_ok=0
if [ -n "$step_syntax" ] && printf '%s\n' "$step_syntax" | grep -Fq 'bash -n "$f"'; then
  syntax_step_ok=1
  for g in 'setup/*.sh' 'tests/*.sh' 'prechecks/*.sh' 'bin/*.sh' 'shim/*' 'scripts/*.sh' 'automations/*.sh' 'docs/assets/*.sh'; do
    printf '%s\n' "$step_syntax" | grep -Fq "$g" || syntax_step_ok=0
  done
fi
ok "suites job has a syntax-check step with the full glob list and bash -n loop" '[ "$syntax_step_ok" = 1 ]'
syntax_line="$(grep -n -E "^      - name: Syntax check every script$" "$T/job-suites.yml" | head -n 1 | cut -d: -f1)"
shard_line="$(grep -n -E "^      - name: Test suites shard$" "$T/job-suites.yml" | head -n 1 | cut -d: -f1)"
ok "syntax-check step comes before the Test suites shard step in suites job" '[ -n "$syntax_line" ] && [ -n "$shard_line" ] && [ "$syntax_line" -lt "$shard_line" ]'
globs="$(awk '/for f in .*; do bash -n/ { sub(/^.*for f in /, ""); sub(/; do bash -n.*$/, ""); print; exit }' "$T/job-suites.yml")"
glob_count=0
all_globs_real=1
syntax_files=()
orig_dir=$PWD
cd "$D"
set -f
for g in $globs; do
  glob_count=$((glob_count + 1))
  matched=0
  set +f
  # shellcheck disable=SC2086
  for path in $g; do
    if [ -e "$path" ]; then
      matched=1
      syntax_files+=("$path")
    fi
  done
  set -f
  [ "$matched" = 1 ] || all_globs_real=0
done
set +f
syntax_rc=0
for path in "${syntax_files[@]}"; do
  bash -n "$path" || syntax_rc=$?
done
cd "$orig_dir"
ok "the workflow syntax loop glob list has all eight globs" '[ "$glob_count" = 8 ]'
ok "every glob in the workflow syntax loop matches at least one file" '[ "$all_globs_real" = 1 ] && [ "${#syntax_files[@]}" -gt 0 ]'
ok "bash -n passes over the whole workflow syntax loop expansion" '[ "$all_globs_real" = 1 ] && [ "$syntax_rc" = 0 ]'
shard_env=0
if grep -Fq 'SHARD: ${{ matrix.shard }}' "$T/job-suites.yml"; then shard_env=1; fi
run_interp=0
if grep -Eq '^ *(run:|- run:).*matrix\.shard' "$T/job-suites.yml"; then run_interp=1; fi
ok "suites job passes the shard through env SHARD, not run interpolation" '[ "$shard_env" = 1 ] && [ "$run_interp" = 0 ]'
ok "suites job takes SHARD_TOTAL from strategy.job-total" 'grep -Fq "SHARD_TOTAL: \${{ strategy.job-total }}" "$T/job-suites.yml"'
run_suites_line="$(grep -E '^[[:space:]]*bash scripts/run-suites\.sh ' "$T/job-suites.yml" | sed 's/^[[:space:]]*//')"
run_suites_lines="$(printf '%s\n' "$run_suites_line" | grep -c '^bash scripts/run-suites\.sh ' || true)"
ok "suites job calls scripts/run-suites.sh exactly once" '[ "$run_suites_lines" = 1 ]'
ok "suites job runs run-suites.sh with the matrix length as shards and SHARD as the group" '[ "$run_suites_lines" = 1 ] && printf "%s\n" "$run_suites_line" | grep -Fq -- "--shards \"\$SHARD_TOTAL\"" && printf "%s\n" "$run_suites_line" | grep -Fq -- " \"\$SHARD\""'
ok "suites job runs two suites at a time with --jobs 2" '[ "$run_suites_lines" = 1 ] && printf "%s\n" "$run_suites_line" | grep -Fq -- "--jobs 2"'
ok "suites job passes the 1020 second per-suite timeout" '[ "$run_suites_lines" = 1 ] && printf "%s\n" "$run_suites_line" | grep -Fq -- "--timeout 1020"'
ok "suites job uses the Linux timing file by default with no --weights or macOS weights" '[ "$run_suites_lines" = 1 ] && ! printf "%s\n" "$run_suites_line" | grep -Fq -- "--weights" && ! grep -Fq "suite-weights-macos.tsv" "$T/job-suites.yml"'
ok "suites job no longer calls scripts/shard-suites.sh directly" '! grep -Fq "scripts/shard-suites.sh" "$T/job-suites.yml"'
matched_names="$(sed -n 's/^    name:[[:space:]]*//p' "$ci" | sed 's/[[:space:]]*$//' | grep -E '^(tests|lint|PR title|PR description)$' | sort | tr '\n' ' ')"
ok "only tests and lint job names match the factory checksRe" '[ "$matched_names" = "lint tests " ]'
concurrency_block="$(awk '/^jobs:$/ { exit } { print }' "$ci")"
ok "ci.yml keeps one concurrency group per pull request ref and a separate group per main push commit" 'grep -Fxq "  group: ci-\${{ github.event_name == '"'"'pull_request'"'"' && github.ref || github.sha }}" "$ci"'
ok "ci.yml declares a cancel-in-progress expression instead of a fixed boolean" 'printf "%s\n" "$concurrency_block" | grep -Eq "^  cancel-in-progress: [$][{][{] .* [}][}]$" && ! printf "%s\n" "$concurrency_block" | grep -Eq "^  cancel-in-progress: (true|false)[[:space:]]*$"'
cancel_expr="$(printf '%s\n' "$concurrency_block" | sed -n 's/^  cancel-in-progress: \${{ \(.*\) }}$/\1/p')"
cancel_cases="$(printf '%s\n' "$cancel_expr" | grep -c . || true)"
# Evaluate a "field == 'literal'" rule for a given event name. Only the supported shape is accepted.
cancel_rule_result() { # EVENT; prints true, false or malformed
  local event="$1" left right lval rval
  left="${cancel_expr%% == *}"
  right="${cancel_expr#* == }"
  if [ "$cancel_cases" != 1 ] || [ "$cancel_expr" != "$left == $right" ]; then
    printf 'malformed'
    return 0
  fi
  case "$left" in
    github.event_name) lval="$event" ;;
    *) printf 'malformed'; return 0 ;;
  esac
  case "$right" in
    \'*\') rval="${right#\'}"; rval="${rval%\'}" ;;
    *) printf 'malformed'; return 0 ;;
  esac
  if [ "$lval" = "$rval" ]; then printf 'true'; else printf 'false'; fi
}
ok "the ci.yml cancel rule evaluates true for pull_request and false for push" '[ "$(cancel_rule_result pull_request)" = true ] && [ "$(cancel_rule_result push)" = false ]'

echo "--- ci-macos.yml workflow statics"
mac="$D/.github/workflows/ci-macos.yml"
ok "ci-macos.yml exists" '[ -f "$mac" ]'
ok "ci-macos is triggered by pull_request labeled and push to factory/batch/** only" 'grep -Eq "^  pull_request:$" "$mac" && grep -A1 -E "^  pull_request:$" "$mac" | grep -Fq "    types: [labeled]" && [ "$(grep -A1 -E "^  push:$" "$mac" | tail -n 1)" = "    branches: ['"'"'factory/batch/**'"'"']" ] && ! grep -Eq "^  (workflow_run|workflow_dispatch|schedule):" "$mac"'
ok "ci-macos never uses pull_request_target" '! grep -q "pull_request_target" "$mac"'
mac_job_block() { # JOB_ID
  awk -v id="$1" '$0 == "  " id ":" { inside = 1; next } inside && /^  [A-Za-z0-9_-]+:/ { exit } inside { print }' "$mac"
}
mac_jobs="$(awk '/^jobs:$/ { in_jobs=1; next } in_jobs && /^[^ ]/ { exit } in_jobs && /^  [A-Za-z0-9_-]+:$/ { gsub(/[: ]/, "", $0); print }' "$mac" | tr '\n' ' ')"
ok "ci-macos has pending, suites and report jobs" '[ "$mac_jobs" = "pending suites report " ]'
all_guarded=1
for j in $mac_jobs; do
  mac_job_block "$j" > "$T/mac-$j.yml"
  grep -Eq "^    if: .*github\.event\.label\.name == 'ci: macos'" "$T/mac-$j.yml" || all_guarded=0
done
ok "every ci-macos job is guarded on the ci: macos label name in an if" '[ "$all_guarded" = 1 ]'
ok "the label name is never interpolated into a run block or expression except the concurrency guard" '! grep -n "github\.event\.label\.name" "$mac" | grep -Ev "^[0-9]+:    if: .*github\.event\.label\.name == '"'"'ci: macos'"'"'|^[0-9]+:  group: .*github\.event\.label\.name == '"'"'ci: macos'"'"'"'
ok "concurrency group is shared only by ci: macos label events and keyed by run id for other labels" 'grep -Fxq "  group: \"ci-macos-\${{ github.event.label.name == '"'"'ci: macos'"'"' && github.event.pull_request.number || github.run_id }}\"" "$mac"'
ok "macOS suites job runs on macos-latest" '[ "$(grep -E "^    runs-on:" "$T/mac-suites.yml")" = "    runs-on: macos-latest" ]'
ok "macOS suites job declares shard matrix [1, 2, 3, 4, 5]" 'grep -Fq "shard: [1, 2, 3, 4, 5]" "$T/mac-suites.yml"'
ok "macOS suites job keeps fail-fast false" 'grep -Fxq "      fail-fast: false" "$T/mac-suites.yml"'
ok "macOS suites job checks out the pull request head sha or the push sha explicitly" 'grep -Fq "ref: \${{ github.event.pull_request.head.sha || github.sha }}" "$T/mac-suites.yml"'
ok "macOS suites job passes the shard through env SHARD, not run interpolation" 'grep -Fq "SHARD: \${{ matrix.shard }}" "$T/mac-suites.yml" && ! grep -Eq "^ *(run:|- run:).*matrix\.shard" "$T/mac-suites.yml"'
ok "macOS suites job runs run-suites.sh with five shards, two jobs and the macOS weights" 'grep -Fq "scripts/run-suites.sh --shards 5" "$T/mac-suites.yml" && grep -Fq -- "--jobs 2" "$T/mac-suites.yml" && grep -Fq -- "--weights tests/suite-weights-macos.tsv" "$T/mac-suites.yml"'
ok "macOS suites job passes a 2100 second suite timeout to run-suites.sh" 'grep -Eq "^[[:space:]]*bash scripts/run-suites\.sh --shards 5 --jobs 2 --timeout 2100([[:space:]]|$)" "$T/mac-suites.yml"'
ok "ci-macos.yml declares no workflow_dispatch" '! grep -Eq "workflow_dispatch" "$mac"'
mac_syntax_line="$(grep -n -E "^      - name: Syntax check every script$" "$T/mac-suites.yml" | head -n 1 | cut -d: -f1)"
mac_shard_line="$(grep -n -E "^      - name: Test suites shard$" "$T/mac-suites.yml" | head -n 1 | cut -d: -f1)"
ok "macOS suites job runs the syntax check before the shard loop" '[ -n "$mac_syntax_line" ] && [ -n "$mac_shard_line" ] && [ "$mac_syntax_line" -lt "$mac_shard_line" ]'
ok "macOS pending job posts the pending tests macOS status" 'grep -Fq "state=pending" "$T/mac-pending.yml" && grep -Fq "context=\"tests macOS\"" "$T/mac-pending.yml" && grep -Fq "HEAD_SHA: \${{ github.event.pull_request.head.sha || github.sha }}" "$T/mac-pending.yml"'
ok "macOS suites job waits for the pending status to be posted" 'grep -Eq "^    needs:.*pending" "$T/mac-suites.yml"'
ok "macOS report job waits for suites and runs under the label or push guard unless cancelled" 'grep -Eq "^    needs:.*suites" "$T/mac-report.yml" && grep -Fq "if: \"!cancelled() && needs.suites.result != '"'"'cancelled'"'"' && (github.event.label.name == '"'"'ci: macos'"'"' || github.event_name == '"'"'push'"'"')\"" "$T/mac-report.yml"'
ok "macOS pending job skips a cancelled run so a superseded run cannot post over a newer status" 'grep -Fq "if: \"!cancelled() && (github.event.label.name == '"'"'ci: macos'"'"' || github.event_name == '"'"'push'"'"')\"" "$T/mac-pending.yml"'
ok "macOS report job never posts a failure for a cancelled run or cancelled shards" 'grep -Fq "!cancelled()" "$T/mac-report.yml" && grep -Fq "needs.suites.result != '"'"'cancelled'"'"'" "$T/mac-report.yml" && ! grep -q "if: \"always()" "$T/mac-report.yml"'
ok "macOS report job posts success or failure for the tests macOS context on the pull request or push head sha" 'grep -Fq "state=success" "$T/mac-report.yml" && grep -Fq "state=failure" "$T/mac-report.yml" && grep -Fq "context=\"tests macOS\"" "$T/mac-report.yml" && grep -Fq "HEAD_SHA: \${{ github.event.pull_request.head.sha || github.sha }}" "$T/mac-report.yml"'
ok "macOS report job maps every shard result and never treats a skipped run as success" 'grep -Fq "RESULT: \${{ needs.suites.result }}" "$T/mac-report.yml" && grep -Fq "if [ \"\$RESULT\" = \"success\" ]; then" "$T/mac-report.yml"'

echo "--- ci-macos.yml time limits and report rules"
ok "macOS suites job keeps the 55 minute job limit" '[ "$(grep -c -E "^    timeout-minutes:" "$T/mac-suites.yml")" = 1 ] && grep -Fxq "    timeout-minutes: 55" "$T/mac-suites.yml"'
mac_shard_block="$(awk '/^      - name: Test suites shard$/ { inside = 1; next } inside && /^      - / { exit } inside { print }' "$T/mac-suites.yml")"
mac_shard_timeout="$(printf "%s\n" "$mac_shard_block" | sed -n 's/^        timeout-minutes: \([0-9][0-9]*\)$/\1/p')"
ok "the shard step has its own time limit below the job limit and at least 50 minutes" '[ -n "$mac_shard_timeout" ] && [ "$(printf "%s\n" "$mac_shard_block" | grep -c -E "^        timeout-minutes:")" = 1 ] && [ "$mac_shard_timeout" -ge 50 ] && [ "$mac_shard_timeout" -lt 55 ]'
ok "a shard that runs out of time fails the job instead of being cancelled, with no job or step continue-on-error" '! grep -Eq "^[[:space:]]*continue-on-error:" "$T/mac-suites.yml"'

mac_report_if="$(sed -n 's/^    if: "\(.*\)"$/\1/p' "$T/mac-report.yml")"
report_atom_result() { # COND -> true, false or malformed
  local cond="$1" op lval rval val
  case "$cond" in
    '!cancelled()')
      if [ "$RR_CANCELLED" = no ]; then printf 'true'; else printf 'false'; fi
      return 0;;
  esac
  case "$cond" in
    *" != '"*)
      op='!='
      lval="${cond%% != *}"
      rval="${cond#* != }";;
    *" == '"*)
      op='=='
      lval="${cond%% == *}"
      rval="${cond#* == }";;
    *) printf 'malformed'; return 0;;
  esac
  case "$rval" in
    \'*\') rval="${rval#\'}"; rval="${rval%\'}";;
    *) printf 'malformed'; return 0;;
  esac
  case "$lval" in
    needs.suites.result) val="$RR_RESULT";;
    github.event.label.name) val="$RR_LABEL";;
    github.event_name) val="$RR_EVENT";;
    *) printf 'malformed'; return 0;;
  esac
  if [ "$op" = '==' ]; then
    if [ "$val" = "$rval" ]; then printf 'true'; else printf 'false'; fi
  else
    if [ "$val" != "$rval" ]; then printf 'true'; else printf 'false'; fi
  fi
}
report_cond_result() { # COND -> true, false or malformed
  local cond="$1" r1 r2
  case "$cond" in
    '('*')')
      cond="${cond#(}"; cond="${cond%)}"
      case "$cond" in *' || '*) ;; *) printf 'malformed'; return 0;; esac
      r1=$(report_atom_result "${cond%% || *}")
      r2=$(report_atom_result "${cond#* || }")
      case "$r1:$r2" in
        malformed:*|*:malformed) printf 'malformed';;
        true:*|*:true) printf 'true';;
        *) printf 'false';;
      esac;;
    *) report_atom_result "$cond";;
  esac
}
report_rule_result() { # CANCELLED RESULT LABEL [EVENT]; prints true, false or malformed
  local rest="$mac_report_if" ok=1 atom res
  RR_CANCELLED="$1"; RR_RESULT="$2"; RR_LABEL="$3"; RR_EVENT="${4:-pull_request}"
  [ -n "$rest" ] || { printf 'malformed'; return 0; }
  while [ -n "$rest" ]; do
    case "$rest" in
      *' && '*)
        atom="${rest%% && *}"
        rest="${rest#* && }";;
      *)
        atom="$rest"
        rest="";;
    esac
    res=$(report_cond_result "$atom")
    [ "$res" = malformed ] && { printf 'malformed'; return 0; }
    [ "$res" = true ] || ok=0
  done
  if [ "$ok" = 1 ]; then printf 'true'; else printf 'false'; fi
}
ok "report rule posts a failed suites result on the ci: macos label" '[ "$(report_rule_result no failure "ci: macos")" = true ]'
ok "report rule posts nothing for a cancelled run" '[ "$(report_rule_result yes failure "ci: macos")" = false ] && [ "$(report_rule_result no cancelled "ci: macos")" = false ]'
ok "report rule posts a successful suites result" '[ "$(report_rule_result no success "ci: macos")" = true ]'
ok "report rule posts a batch push result without the label" '[ "$(report_rule_result no success "" push)" = true ] && [ "$(report_rule_result yes success "" push)" = false ]'

mac_report_run="$T/mac-report-run.sh"
awk '/^        run: \|$/ { inside = 1; next } inside && /^          / { print }' "$T/mac-report.yml" | sed 's/^          //' > "$mac_report_run"
mkdir -p "$T/report-bin"
cat > "$T/report-bin/gh" <<'STUBEOF'
#!/bin/bash
printf '%s\n' "$@" >> "$STUB_LOG"
STUBEOF
chmod +x "$T/report-bin/gh"
report_desc_ok() { # RESULT EXPECTED_STATE EXPECTED_DESCRIPTION
  local result="$1" state="$2" desc="$3" log="$T/report-$1.log"
  : > "$log"
  PATH="$T/report-bin:$PATH" STUB_LOG="$log" REPO=acme/repo HEAD_SHA=abc123 RUN_URL=https://example.invalid/run RESULT="$result" bash "$mac_report_run" || return 1
  grep -Fxq "state=$state" "$log" && grep -Fxq 'context=tests macOS' "$log" && grep -Fxq "description=$desc" "$log" && grep -Fxq "repos/acme/repo/statuses/abc123" "$log"
}
ok "report description for failure names both a failure and the time limit" 'report_desc_ok failure failure "macOS suites failed or ran out of time"'
ok "report description for success stays macOS suites passed" 'report_desc_ok success success "macOS suites passed"'
ok "report description for an empty result maps to did not run" 'report_desc_ok "" failure "macOS suites did not run"'

ok "merge.sh pre-merge comment names the 55 minute job limit and not the old 40" 'grep -Fq "55 minute job limit" "$D/bin/merge.sh" && ! grep -Fq "40 minute shard timeout" "$D/bin/merge.sh"'

status_jobs=""
for j in $mac_jobs; do
  if grep -q "statuses: write" "$T/mac-$j.yml"; then status_jobs="$status_jobs $j"; fi
done
status_jobs="$(printf '%s\n' $status_jobs | sort | tr '\n' ' ' | sed 's/ $//')"
ok "statuses: write is declared only in the status jobs (pending and report)" '[ "$status_jobs" = "pending report" ]'
mac_matched_names="$(sed -n 's/^    name:[[:space:]]*//p' "$mac" | sed 's/[[:space:]]*$//' | grep -E '^(tests|lint|PR title|PR description)$' | sort | tr '\n' ' ' || true)"
ok "no ci-macos job name matches the factory checksRe" '[ -z "$mac_matched_names" ]'
ok "ci-macos job names are macOS pending, macOS suites N and macOS report" 'grep -Fxq "    name: macOS pending" "$T/mac-pending.yml" && grep -Fq "    name: macOS suites \${{ matrix.shard }}" "$T/mac-suites.yml" && grep -Fxq "    name: macOS report" "$T/mac-report.yml"'
ok "macOS pending and report jobs run on ubuntu-latest" '[ "$(grep -E "^    runs-on:" "$T/mac-pending.yml")" = "    runs-on: ubuntu-latest" ] && [ "$(grep -E "^    runs-on:" "$T/mac-report.yml")" = "    runs-on: ubuntu-latest" ]'

echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
