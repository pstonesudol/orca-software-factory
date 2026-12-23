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
real_expected="$(cd "$D" && printf '%s\n' tests/*-suite.sh | sort)"
real_union="$(for i in 1 2 3 4; do bash "$PLANNER" --shards 4 "$i"; done | sort)"
ok "union of shards 1 to 4 equals tests/*-suite.sh exactly" '[ "$real_union" = "$real_expected" ]'
ok "no duplicate suite path across the four shards" '[ "$(printf "%s\n" "$real_union" | wc -l | tr -d " ")" = "$(printf "%s\n" "$real_union" | sort -u | wc -l | tr -d " ")" ]'

echo "--- verify"
if bash "$PLANNER" --shards 4 --verify > "$T/verify-real.out" 2>&1; then verify_real=0; else verify_real=$?; fi
ok "--verify exits 0 on the real repository" '[ "$verify_real" = 0 ]'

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
if awk -v m="$max_shard" -v s="$max_suite" -v t="$total_weight" 'BEGIN { limit = 1.35 * t / 4; if (s > limit) limit = s; exit !(m > 0 && m <= limit) }'; then
  balanced=1
fi
ok "heaviest shard is no more than max(heaviest suite, 1.35 * total / 4)" '[ "$balanced" = 1 ]'

echo "--- edge cases"
fixture_expected="$(printf '%s\n' "$fixture"/*-suite.sh | sort)"
fixture_union="$(bash "$PLANNER" --shards 1 --dir "$fixture" 1 | sort)"
ok "--shards 1 returns every fixture suite" '[ "$fixture_union" = "$fixture_expected" ]'
if bash "$PLANNER" --shards 4 --dir "$fixture" 0 >/dev/null 2>&1; then idx_zero=0; else idx_zero=$?; fi
ok "index 0 exits non-zero" '[ "$idx_zero" != 0 ]'
if bash "$PLANNER" --shards 4 --dir "$fixture" 5 >/dev/null 2>&1; then idx_five=0; else idx_five=$?; fi
ok "index 5 exits non-zero" '[ "$idx_five" != 0 ]'
if bash "$PLANNER" --shards 4 --dir "$fixture" abc >/dev/null 2>&1; then idx_alpha=0; else idx_alpha=$?; fi
ok "non-numeric index exits non-zero" '[ "$idx_alpha" != 0 ]'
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
ok "suites job declares shard matrix [1, 2, 3, 4] matching the planner default" 'grep -Fq "shard: [1, 2, 3, 4]" "$T/job-suites.yml"'
runner_for() { # JOB_FILE EVENT -> the runner label the job gets for that event; fails on any other runs-on form
  local re="^    runs-on: \\$\\{\\{ github\\.event_name == '([a-z_]+)' && '([a-z0-9.-]+)' \\|\\| '([a-z0-9.-]+)' \\}\\}\$" line
  line="$(grep -E '^    runs-on:' "$1")" || return 1
  [[ "$line" =~ $re ]] || return 1
  if [ "$2" = "${BASH_REMATCH[1]}" ]; then echo "${BASH_REMATCH[2]}"; else echo "${BASH_REMATCH[3]}"; fi
}
ok "suites job runs on ubuntu-latest for a pull request" '[ "$(runner_for "$T/job-suites.yml" pull_request)" = ubuntu-latest ]'
ok "suites job runs on macos-latest for a push to main" '[ "$(runner_for "$T/job-suites.yml" push)" = macos-latest ]'
ok "only the suites and formula jobs can use a macOS machine" '[ "$(grep -v "^#" "$ci" | grep -c macos)" = 2 ] && [ "$(grep -v "^#" "$T/job-suites.yml" | grep -c macos)" = 1 ] && [ "$(grep -v "^#" "$T/job-formula.yml" | grep -c macos)" = 1 ]'
ok "CI runs on pull requests and on push to main only" 'grep -Eq "^  pull_request:$" "$ci" && [ "$(grep -A1 -E "^  push:$" "$ci" | tail -n 1)" = "    branches: [main]" ]'
ok "job names stay suites N" 'grep -Fxq "    name: suites \${{ matrix.shard }}" "$T/job-suites.yml"'
ok "suites job keeps fail-fast false" 'grep -Fxq "      fail-fast: false" "$T/job-suites.yml"'
ok "tests gate runs with if: always()" 'grep -Eq "^    if: always\(\)$" "$T/job-tests.yml"'
ok "tests gate needs suites and formula" 'grep -Eq "^    needs: \[suites, formula\]$" "$T/job-tests.yml"'
ok "tests gate no longer names syntax" '! grep -Eq "syntax" "$T/job-tests.yml"'
ok "tests gate verifies the suite coverage" 'grep -Fq "shard-suites.sh --shards 4 --verify" "$T/job-tests.yml"'
ok "ci.yml declares no syntax job" '! grep -Eq "^  syntax:" "$ci"'
ok "ci.yml has no job named scripts syntax" '! grep -Eq "^    name: scripts syntax[[:space:]]*$" "$ci"'
macos_jobs="$(grep -E "^    runs-on:" "$ci" | grep -c macos || true)"
ok "ci.yml declares exactly two jobs that can use macOS: suites and formula" '[ "$macos_jobs" = 2 ] && [ "$(runner_for "$T/job-suites.yml" push)" = macos-latest ] && [ "$(runner_for "$T/job-suites.yml" pull_request)" = ubuntu-latest ] && grep -Fxq "    runs-on: macos-latest" "$T/job-formula.yml"'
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
matched_names="$(sed -n 's/^    name:[[:space:]]*//p' "$ci" | sed 's/[[:space:]]*$//' | grep -E '^(tests|lint|PR title|PR description)$' | sort | tr '\n' ' ')"
ok "only tests and lint job names match the factory checksRe" '[ "$matched_names" = "lint tests " ]'

echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
