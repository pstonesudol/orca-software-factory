#!/bin/bash
# tests/suite-weights-suite.sh [REPO_DIR]
# Stub test for scripts/refresh-suite-weights.sh (DEV-597): the script rebuilds the suite timing
# file from one named finished CI run, refuses incomplete or unusable data without changing the
# target, omits suites that have no timing in the run, and the docs say not to edit the file in a
# pull request. Writes only inside its temp directory and never touches the real weights file.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-suite-weights-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/out" "$T/tests" "$T/fixture/logs"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
pass=0; fail=0; skips=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
skip() { echo "SKIP  $1"; skips=$((skips+1)); }
row_val() { awk -F '\t' -v k="$1" '$1 == k { print $2 }' "$2"; }

cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$*" in
  "repo view --json nameWithOwner -q .nameWithOwner")
    echo "${STUB_REPO:-acme/test-app}"; exit 0;;
  *"/actions/runs/"*"/jobs")
    [ -n "${STUB_JOBS_FAIL:-}" ] && exit 1
    exec cat "$STUB_JOBS_JSON";;
  *"/actions/runs/"*"/logs")
    [ -n "${STUB_LOGS_FAIL:-}" ] && exit 1
    exec cat "$STUB_LOGS_ZIP";;
  *"/actions/runs/"*)
    [ -n "${STUB_RUN_FAIL:-}" ] && exit 1
    exec cat "$STUB_RUN_JSON";;
esac
exit 0
EOF
chmod +x "$T/stub/gh"
export STUB_LOG="$T/stub.log"

REAL="$D/tests/suite-weights.tsv"
REAL_BEFORE=$(cksum "$REAL")
REAL_MAC="$D/tests/suite-weights-macos.tsv"
REAL_MAC_BEFORE=$(cksum "$REAL_MAC" 2>/dev/null || true)

# Fixture suite directory and five shard logs. Expected seconds: alpha 5 (4.6 rounded),
# beta 1 (sub-second), delta 1 (sub-second), epsilon 30, eta 2, gamma 13 (12.5 rounded),
# iota 7, theta 5 (5.4 rounded), zeta 1.
for s in alpha beta delta epsilon eta gamma iota theta zeta; do
  : > "$T/tests/$s-suite.sh"
done
cat > "$T/fixture/logs/1_suites 1.txt" <<'EOF'
2025-12-21T10:00:00.0000000Z ==> tests/alpha-suite.sh
2025-12-21T10:00:02.0000000Z PASS alpha
2025-12-21T10:00:04.6000000Z ==> tests/beta-suite.sh
2025-12-21T10:00:04.9000000Z PASS beta
EOF
cat > "$T/fixture/logs/2_suites 2.txt" <<'EOF'
2025-12-21T10:00:00.0000000Z ==> tests/gamma-suite.sh
2025-12-21T10:00:12.5000000Z ==> tests/delta-suite.sh
2025-12-21T10:00:12.7000000Z PASS delta
EOF
cat > "$T/fixture/logs/3_suites 3.txt" <<'EOF'
2025-12-21T10:00:00.0000000Z ==> tests/epsilon-suite.sh
2025-12-21T10:00:30.0000000Z ==> tests/zeta-suite.sh
2025-12-21T10:00:31.0000000Z PASS zeta
EOF
cat > "$T/fixture/logs/4_suites 4.txt" <<'EOF'
2025-12-21T10:00:00.0000000Z ==> tests/eta-suite.sh
2025-12-21T10:00:02.0000000Z ==> tests/theta-suite.sh
2025-12-21T10:00:07.4000000Z PASS theta
EOF
cat > "$T/fixture/logs/5_suites 5.txt" <<'EOF'
2025-12-21T10:00:00.0000000Z ==> tests/iota-suite.sh
2025-12-21T10:00:07.0000000Z PASS iota
EOF

printf '%s\t%s\n' \
  alpha-suite 5 \
  beta-suite 1 \
  delta-suite 1 \
  epsilon-suite 30 \
  eta-suite 2 \
  gamma-suite 13 \
  iota-suite 7 \
  theta-suite 5 \
  zeta-suite 1 > "$T/expected-rows.tsv"

mkdir -p "$T/tests-macos" "$T/fixture-macos/logs"
for s in alpha beta gamma delta epsilon zeta; do
  : > "$T/tests-macos/$s-suite.sh"
done
cat > "$T/fixture-macos/logs/0_macOS report.txt" <<'EOF'
2026-12-28T10:00:00.0000000Z macOS report noise
EOF
cat > "$T/fixture-macos/logs/1_macOS suites 1.txt" <<'EOF'
2026-12-28T10:00:00.0000000Z ==> tests/alpha-suite.sh
2026-12-28T10:00:10.0000000Z PASS alpha
2026-12-28T10:00:10.0000000Z <== tests/alpha-suite.sh exit=0 seconds=17
2026-12-28T10:00:11.0000000Z ==> tests/beta-suite.sh
2026-12-28T10:00:20.0000000Z PASS beta
2026-12-28T10:00:20.0000000Z <== tests/beta-suite.sh exit=0 seconds=3
EOF
cat > "$T/fixture-macos/logs/2_macOS suites 2.txt" <<'EOF'
2026-12-28T10:00:00.0000000Z ==> tests/gamma-suite.sh
2026-12-28T10:00:02.0000000Z PASS gamma
2026-12-28T10:00:02.0000000Z <== tests/gamma-suite.sh exit=0 seconds=13
EOF
cat > "$T/fixture-macos/logs/3_macOS suites 3.txt" <<'EOF'
2026-12-28T10:00:00.0000000Z ==> tests/delta-suite.sh
2026-12-28T10:00:30.0000000Z PASS delta
EOF
cat > "$T/fixture-macos/logs/4_macOS suites 4.txt" <<'EOF'
2026-12-28T10:00:00.0000000Z ==> tests/epsilon-suite.sh
2026-12-28T10:00:07.0000000Z PASS epsilon
EOF
cat > "$T/fixture-macos/logs/5_macOS suites 5.txt" <<'EOF'
2026-12-28T10:00:00.0000000Z ==> tests/zeta-suite.sh
2026-12-28T10:00:20.0000000Z PASS zeta
EOF
printf '%s\t%s\n' \
  alpha-suite 17 \
  beta-suite 3 \
  delta-suite 30 \
  epsilon-suite 7 \
  gamma-suite 13 \
  zeta-suite 20 > "$T/expected-macos-rows.tsv"
grep -v '^zeta-suite' "$T/expected-macos-rows.tsv" > "$T/expected-macos-rows-four.tsv"
mkdir -p "$T/fixture-macos/logs-four"
cp "$T/fixture-macos/logs/0_macOS report.txt" "$T/fixture-macos/logs/1_macOS suites 1.txt" "$T/fixture-macos/logs/2_macOS suites 2.txt" "$T/fixture-macos/logs/3_macOS suites 3.txt" "$T/fixture-macos/logs/4_macOS suites 4.txt" "$T/fixture-macos/logs-four/"

cat > "$T/run-ok.json" <<'EOF'
{
  "id": 12345,
  "status": "completed",
  "conclusion": "success",
  "head_branch": "main",
  "event": "push",
  "head_repository": {"full_name": "acme/test-app"},
  "path": ".github/workflows/ci.yml",
  "html_url": "https://github.com/acme/test-app/actions/runs/12345",
  "created_at": "2025-12-21T09:55:00Z",
  "updated_at": "2025-12-21T10:05:00Z"
}
EOF
cat > "$T/jobs-ok.json" <<'EOF'
{"jobs": [
  {"name": "scripts syntax", "conclusion": "success"},
  {"name": "suites 1", "conclusion": "success"},
  {"name": "suites 2", "conclusion": "success"},
  {"name": "suites 3", "conclusion": "success"},
  {"name": "suites 4", "conclusion": "success"},
  {"name": "suites 5", "conclusion": "success"},
  {"name": "tests", "conclusion": "success"},
  {"name": "lint", "conclusion": "success"}
]}
EOF
jq '.status = "in_progress"' "$T/run-ok.json" > "$T/run-progress.json"
jq '.conclusion = "failure"' "$T/run-ok.json" > "$T/run-failure.json"
jq '.head_branch = "feature/other"' "$T/run-ok.json" > "$T/run-other-branch.json"
jq '.event = "pull_request"' "$T/run-ok.json" > "$T/run-pull-request.json"
jq '.head_repository.full_name = "fork/app"' "$T/run-ok.json" > "$T/run-fork.json"
jq '.jobs |= map(select(.name != "suites 4"))' "$T/jobs-ok.json" > "$T/jobs-missing.json"
jq '.jobs |= map(select(.name != "suites 5"))' "$T/jobs-ok.json" > "$T/jobs-four.json"
jq '(.jobs[] | select(.name == "suites 2")) .conclusion = "failure"' "$T/jobs-ok.json" > "$T/jobs-failure.json"
jq '(.jobs[] | select(.name == "suites 3")) .conclusion = "skipped"' "$T/jobs-ok.json" > "$T/jobs-skipped.json"
cat > "$T/run-macos.json" <<'EOF'
{
  "id": 12345,
  "status": "completed",
  "conclusion": "success",
  "head_branch": "factory/DEV-770",
  "event": "pull_request",
  "head_repository": {"full_name": "acme/test-app"},
  "path": ".github/workflows/ci-macos.yml",
  "html_url": "https://github.com/acme/test-app/actions/runs/12345",
  "created_at": "2026-12-28T09:55:00Z",
  "updated_at": "2026-12-28T10:05:00Z"
}
EOF
jq '.event = "push"' "$T/run-macos.json" > "$T/run-macos-push.json"
jq '.event = "workflow_dispatch"' "$T/run-macos.json" > "$T/run-macos-dispatch.json"
cat > "$T/jobs-macos.json" <<'EOF'
{"jobs": [
  {"name": "macOS pending", "conclusion": "success"},
  {"name": "macOS suites 1", "conclusion": "success"},
  {"name": "macOS suites 2", "conclusion": "success"},
  {"name": "macOS suites 3", "conclusion": "success"},
  {"name": "macOS suites 4", "conclusion": "success"},
  {"name": "macOS suites 5", "conclusion": "success"},
  {"name": "macOS report", "conclusion": "success"}
]}
EOF
jq '.jobs |= map(select(.name != "macOS suites 5"))' "$T/jobs-macos.json" > "$T/jobs-macos-four.json"
printf 'previous contents\n' > "$T/sentinel.tsv"

export STUB_RUN_JSON="$T/run-ok.json" STUB_JOBS_JSON="$T/jobs-ok.json"
unset STUB_LOGS_ZIP STUB_REPO STUB_JOBS_FAIL STUB_LOGS_FAIL STUB_RUN_FAIL

refresh() {
  : > "$STUB_LOG"
  "$D/scripts/refresh-suite-weights.sh" "$@" > "$T/out.txt" 2> "$T/err.txt"
  RC=$?
}
copy_sentinel() { cp "$T/sentinel.tsv" "$T/out/target.tsv"; }
unchanged() { cmp -s "$T/sentinel.tsv" "$T/out/target.tsv"; }
same_output() { cmp -s "$1" "$2"; }

echo "--- happy path through --logs"
OUT1="$T/out/ok.tsv"
refresh --run 12345 --repo acme/test-app --dir "$T/tests" --logs "$T/fixture/logs" --shards 5 --out "$OUT1"
ok "refresh via --logs exits 0" "[ $RC = 0 ]"
ok "rows are rounded to whole seconds and sorted by name" "grep -v '^#' '$OUT1' > '$T/actual1.tsv' && cmp -s '$T/actual1.tsv' '$T/expected-rows.tsv'"
ok "header names the run id, URL, UTC completion date, default weight and regeneration command" "grep -q '12345' '$OUT1' && grep -q 'https://github.com/acme/test-app/actions/runs/12345' '$OUT1' && grep -q '2025-12-21' '$OUT1' && grep -q 'default weight of 60' '$OUT1' && grep -q 'refresh-suite-weights.sh --run 12345 --shards 5' '$OUT1'"
ok "sub-second deltas are recorded as 1" "[ \"\$(row_val beta-suite '$OUT1')\" = 1 ] && [ \"\$(row_val delta-suite '$OUT1')\" = 1 ]"
ok "--logs makes no logs download call" "! grep -q 'actions/runs/12345/logs' '$STUB_LOG'"
ok "stderr is quiet when every suite in --dir has timing" "[ ! -s '$T/err.txt' ]"
ok "no staging file is left beside the output" "[ -z \"\$(find '$T/out' -maxdepth 1 -name '.suite-weights.*')\" ]"

echo "--- four-group compatibility for an older run"
cp -R "$T/fixture/logs" "$T/logs-four"
rm -f "$T/logs-four/5_suites 5.txt"
OUT4="$T/out/four.tsv"
STUB_JOBS_JSON="$T/jobs-four.json" refresh --run 12345 --repo acme/test-app --dir "$T/tests" --logs "$T/logs-four" --shards 4 --out "$OUT4"
ok "--shards 4 over four shard logs exits 0" "[ $RC = 0 ]"
ok "--shards 4 writes the expected rows minus iota-suite" "grep -v '^#' '$OUT4' > '$T/actual4.tsv' && grep -v '^iota-suite' '$T/expected-rows.tsv' > '$T/expected-four.tsv' && cmp -s '$T/actual4.tsv' '$T/expected-four.tsv'"
ok "--shards 4 names its own shard count in the regenerate line" "grep -q 'refresh-suite-weights.sh --run 12345 --shards 4' '$OUT4'"
ok "--shards 4 reports iota-suite as keeping the default weight" "grep -q 'iota-suite' '$T/err.txt' && grep -q 'no timing in run 12345, keeping the default weight' '$T/err.txt'"

echo "--- a five-group run with --shards 4 fails closed"
copy_sentinel
refresh --run 12345 --repo acme/test-app --dir "$T/tests" --logs "$T/fixture/logs" --shards 4 --out "$T/out/target.tsv"
ok "a five-group run with --shards 4 exits 3, names suites 5 and --shards 5, and leaves the target byte identical" "[ $RC = 3 ] && unchanged && grep -q 'suites 5' '$T/err.txt' && grep -q -- '--shards 5' '$T/err.txt'"

echo "--- eight-group default for the current workflow"
mkdir -p "$T/fixture-eight/logs"
cat > "$T/fixture-eight/logs/1_suites 1.txt" <<'EOF'
2025-12-21T10:00:00.0000000Z ==> tests/alpha-suite.sh
2025-12-21T10:00:02.0000000Z PASS alpha
2025-12-21T10:00:04.6000000Z ==> tests/beta-suite.sh
2025-12-21T10:00:04.9000000Z PASS beta
EOF
cat > "$T/fixture-eight/logs/2_suites 2.txt" <<'EOF'
2025-12-21T10:00:00.0000000Z ==> tests/gamma-suite.sh
2025-12-21T10:00:13.0000000Z PASS gamma
EOF
cat > "$T/fixture-eight/logs/3_suites 3.txt" <<'EOF'
2025-12-21T10:00:00.0000000Z ==> tests/delta-suite.sh
2025-12-21T10:00:01.0000000Z PASS delta
EOF
cat > "$T/fixture-eight/logs/4_suites 4.txt" <<'EOF'
2025-12-21T10:00:00.0000000Z ==> tests/epsilon-suite.sh
2025-12-21T10:00:30.0000000Z PASS epsilon
EOF
cat > "$T/fixture-eight/logs/5_suites 5.txt" <<'EOF'
2025-12-21T10:00:00.0000000Z ==> tests/eta-suite.sh
2025-12-21T10:00:02.0000000Z PASS eta
EOF
cat > "$T/fixture-eight/logs/6_suites 6.txt" <<'EOF'
2025-12-21T10:00:00.0000000Z ==> tests/iota-suite.sh
2025-12-21T10:00:07.0000000Z PASS iota
EOF
cat > "$T/fixture-eight/logs/7_suites 7.txt" <<'EOF'
2025-12-21T10:00:00.0000000Z ==> tests/theta-suite.sh
2025-12-21T10:00:05.0000000Z PASS theta
EOF
cat > "$T/fixture-eight/logs/8_suites 8.txt" <<'EOF'
2025-12-21T10:00:00.0000000Z ==> tests/zeta-suite.sh
2025-12-21T10:00:01.0000000Z PASS zeta
EOF
cat > "$T/jobs-eight.json" <<'EOF'
{"jobs": [
  {"name": "scripts syntax", "conclusion": "success"},
  {"name": "suites 1", "conclusion": "success"},
  {"name": "suites 2", "conclusion": "success"},
  {"name": "suites 3", "conclusion": "success"},
  {"name": "suites 4", "conclusion": "success"},
  {"name": "suites 5", "conclusion": "success"},
  {"name": "suites 6", "conclusion": "success"},
  {"name": "suites 7", "conclusion": "success"},
  {"name": "suites 8", "conclusion": "success"},
  {"name": "tests", "conclusion": "success"},
  {"name": "lint", "conclusion": "success"}
]}
EOF
OUT8="$T/out/eight.tsv"
STUB_JOBS_JSON="$T/jobs-eight.json" refresh --run 12345 --repo acme/test-app --dir "$T/tests" --logs "$T/fixture-eight/logs" --out "$OUT8"
ok "an eight-group fixture refreshed without --shards exits 0" "[ $RC = 0 ]"
ok "the eight-group fixture writes every expected row" "grep -v '^#' '$OUT8' > '$T/actual8.tsv' && cmp -s '$T/actual8.tsv' '$T/expected-rows.tsv'"
ok "the eight-group fixture regenerate line says --shards 8" "grep -q 'refresh-suite-weights.sh --run 12345 --shards 8' '$OUT8'"

echo "--- a five-group run without --shards fails closed"
copy_sentinel
STUB_JOBS_JSON="$T/jobs-ok.json" refresh --run 12345 --repo acme/test-app --dir "$T/tests" --logs "$T/fixture/logs" --out "$T/out/target.tsv"
ok "a five-group run without --shards exits 3, names suites 6 and leaves the target byte identical" "[ $RC = 3 ] && unchanged && grep -q 'suites 6' '$T/err.txt'"

echo "--- idempotence"
OUT2="$T/out/ok2.tsv"
refresh --run 12345 --repo acme/test-app --dir "$T/tests" --logs "$T/fixture/logs" --shards 5 --out "$OUT2"
ok "running twice over the same fixture produces byte identical output" "[ $RC = 0 ] && same_output '$OUT1' '$OUT2'"

echo "--- download through stubbed gh"
if command -v zip >/dev/null 2>&1 && command -v unzip >/dev/null 2>&1; then
  ( cd "$T/fixture/logs" && zip -q -r "$T/run.zip" . )
  export STUB_LOGS_ZIP="$T/run.zip"
  OUT3="$T/out/download.tsv"
  refresh --run 12345 --repo acme/test-app --dir "$T/tests" --shards 5 --out "$OUT3"
  ok "download path via stub gh exits 0" "[ $RC = 0 ]"
  ok "download path produces byte identical output" "same_output '$OUT1' '$OUT3'"
  ok "download path calls the run logs endpoint" "grep -q 'actions/runs/12345/logs' '$STUB_LOG'"
  unset STUB_LOGS_ZIP
else
  skip "download path via stub gh (zip is not available)"
fi

echo "--- run not usable exits 2 and leaves the target alone"
copy_sentinel
STUB_RUN_JSON="$T/run-progress.json" refresh --run 12345 --repo acme/test-app --dir "$T/tests" --logs "$T/fixture/logs" --shards 5 --out "$T/out/target.tsv"
ok "a run still in progress exits 2" "[ $RC = 2 ]"
ok "a run still in progress leaves the target byte identical" "unchanged"
ok "a run still in progress says what was wrong" "grep -q 'completed' '$T/err.txt'"
copy_sentinel
STUB_RUN_JSON="$T/run-failure.json" refresh --run 12345 --repo acme/test-app --dir "$T/tests" --logs "$T/fixture/logs" --shards 5 --out "$T/out/target.tsv"
ok "an unsuccessful run exits 2" "[ $RC = 2 ] && unchanged && grep -q 'success' '$T/err.txt'"
copy_sentinel
STUB_RUN_JSON="$T/run-other-branch.json" refresh --run 12345 --repo acme/test-app --dir "$T/tests" --logs "$T/fixture/logs" --shards 5 --out "$T/out/target.tsv"
ok "a run on another branch exits 2 and leaves the target byte identical" "[ $RC = 2 ] && unchanged && grep -q 'feature/other' '$T/err.txt'"
copy_sentinel
STUB_RUN_JSON="$T/run-pull-request.json" refresh --run 12345 --repo acme/test-app --dir "$T/tests" --logs "$T/fixture/logs" --shards 5 --out "$T/out/target.tsv"
ok "a pull_request run exits 2 and leaves the target byte identical" "[ $RC = 2 ] && unchanged && grep -q 'pull_request' '$T/err.txt'"
copy_sentinel
STUB_RUN_JSON="$T/run-fork.json" refresh --run 12345 --repo acme/test-app --dir "$T/tests" --logs "$T/fixture/logs" --shards 5 --out "$T/out/target.tsv"
ok "a run from another head repository exits 2 and leaves the target byte identical" "[ $RC = 2 ] && unchanged && grep -q 'fork/app' '$T/err.txt'"

echo "--- incomplete shard jobs exit 3 and leave the target alone"
copy_sentinel
STUB_JOBS_JSON="$T/jobs-missing.json" refresh --run 12345 --repo acme/test-app --dir "$T/tests" --logs "$T/fixture/logs" --shards 5 --out "$T/out/target.tsv"
ok "a missing suites job exits 3, names the shard and leaves the target byte identical" "[ $RC = 3 ] && unchanged && grep -q 'suites 4' '$T/err.txt'"
copy_sentinel
STUB_JOBS_JSON="$T/jobs-failure.json" refresh --run 12345 --repo acme/test-app --dir "$T/tests" --logs "$T/fixture/logs" --shards 5 --out "$T/out/target.tsv"
ok "a failed suites job exits 3, names the shard and leaves the target byte identical" "[ $RC = 3 ] && unchanged && grep -q 'suites 2' '$T/err.txt'"
copy_sentinel
STUB_JOBS_JSON="$T/jobs-skipped.json" refresh --run 12345 --repo acme/test-app --dir "$T/tests" --logs "$T/fixture/logs" --shards 5 --out "$T/out/target.tsv"
ok "a skipped suites job exits 3, names the shard and leaves the target byte identical" "[ $RC = 3 ] && unchanged && grep -q 'suites 3' '$T/err.txt'"

echo "--- incomplete extracted logs exit 3 and leave the target alone"
cp -R "$T/fixture/logs" "$T/logs-missing"
rm -f "$T/logs-missing/4_suites 4.txt"
copy_sentinel
refresh --run 12345 --repo acme/test-app --dir "$T/tests" --logs "$T/logs-missing" --shards 5 --out "$T/out/target.tsv"
ok "a missing shard log exits 3 and leaves the target byte identical" "[ $RC = 3 ] && unchanged"
ok "a missing shard log names the missing shard" "grep -q 'suites 4' '$T/err.txt'"

mkdir -p "$T/logs-empty"
copy_sentinel
refresh --run 12345 --repo acme/test-app --dir "$T/tests" --logs "$T/logs-empty" --shards 5 --out "$T/out/target.tsv"
ok "logs with no suite markers exit 3 and leave the target byte identical" "[ $RC = 3 ] && unchanged"

cp -R "$T/fixture/logs" "$T/logs-badts"
sed 's/^.*Z ==> tests\/alpha-suite.sh$/==> tests\/alpha-suite.sh/' "$T/logs-badts/1_suites 1.txt" > "$T/logs-badts/edit" && mv "$T/logs-badts/edit" "$T/logs-badts/1_suites 1.txt"
copy_sentinel
refresh --run 12345 --repo acme/test-app --dir "$T/tests" --logs "$T/logs-badts" --shards 5 --out "$T/out/target.tsv"
ok "a marker line with no parseable timestamp exits 3 and leaves the target byte identical" "[ $RC = 3 ] && unchanged && grep -q 'marker' '$T/err.txt'"

cp -R "$T/fixture/logs" "$T/logs-trunc"
grep -v 'PASS beta' "$T/logs-trunc/1_suites 1.txt" > "$T/logs-trunc/edit" && mv "$T/logs-trunc/edit" "$T/logs-trunc/1_suites 1.txt"
copy_sentinel
refresh --run 12345 --repo acme/test-app --dir "$T/tests" --logs "$T/logs-trunc" --shards 5 --out "$T/out/target.tsv"
ok "a log truncated after the last marker exits 3 and leaves the target byte identical" "[ $RC = 3 ] && unchanged && grep -q 'end timestamp' '$T/err.txt'"

cp -R "$T/fixture/logs" "$T/logs-dup"
sed 's/tests\/epsilon-suite.sh/tests\/alpha-suite.sh/' "$T/logs-dup/3_suites 3.txt" > "$T/logs-dup/edit" && mv "$T/logs-dup/edit" "$T/logs-dup/3_suites 3.txt"
copy_sentinel
refresh --run 12345 --repo acme/test-app --dir "$T/tests" --logs "$T/logs-dup" --shards 5 --out "$T/out/target.tsv"
ok "the same suite timed in two shard logs exits 3 and leaves the target byte identical" "[ $RC = 3 ] && unchanged && grep -q 'alpha-suite' '$T/err.txt'"

cp -R "$T/fixture/logs" "$T/logs-partial"
cp -R "$T/tests" "$T/tests-omega"
: > "$T/tests-omega/omega-suite.sh"
sed '$ s/^.*Z PASS theta$/2026-01-01T00:00:06.0Z ==> tests\/omega-su/' "$T/logs-partial/4_suites 4.txt" > "$T/logs-partial/edit" && mv "$T/logs-partial/edit" "$T/logs-partial/4_suites 4.txt"
copy_sentinel
refresh --run 12345 --repo acme/test-app --dir "$T/tests-omega" --logs "$T/logs-partial" --shards 5 --out "$T/out/target.tsv"
ok "a truncated suite marker exits 3 and leaves the target byte identical" "[ $RC = 3 ] && unchanged && grep -q 'marker' '$T/err.txt'"

echo "--- a suite with no timing in the run keeps the default weight"
cp -R "$T/tests" "$T/tests-extra"
: > "$T/tests-extra/omega-suite.sh"
OUT5="$T/out/extra.tsv"
refresh --run 12345 --repo acme/test-app --dir "$T/tests-extra" --logs "$T/fixture/logs" --shards 5 --out "$OUT5"
ok "a suite absent from the run still exits 0" "[ $RC = 0 ]"
ok "a suite absent from the run is omitted from the output" "grep -v '^#' '$OUT5' > '$T/actual5.tsv' && cmp -s '$T/actual5.tsv' '$T/expected-rows.tsv' && ! grep -q '^omega-suite' '$OUT5'"
ok "stderr says the absent suite keeps the default weight" "grep -q 'omega-suite' '$T/err.txt' && grep -q 'no timing in run 12345, keeping the default weight' '$T/err.txt'"

echo "--- a wrapper suite gets no no-timing notice and is not written"
cp -R "$T/tests" "$T/tests-macos-wrapper"
printf '#!/bin/bash\n# suite-parts: alpha-suite.sh beta-suite.sh\nexec bash "$(dirname "$0")/run-parts.sh" "$0" "$@"\n' > "$T/tests-macos-wrapper/wrapped-suite.sh"
OUT_WRAP="$T/out/wrapper.tsv"
refresh --run 12345 --repo acme/test-app --dir "$T/tests-macos-wrapper" --logs "$T/fixture/logs" --shards 5 --out "$OUT_WRAP"
ok "a wrapper suite beside timed suites exits 0 and is left out of the rows" "[ $RC = 0 ] && grep -v '^#' '$OUT_WRAP' > '$T/actual-wrap.tsv' && cmp -s '$T/actual-wrap.tsv' '$T/expected-rows.tsv'"
ok "a wrapper suite gets no no-timing notice" "! grep -q 'wrapped-suite' '$T/err.txt'"

echo "--- only the top-level suites job logs are parsed"
cp -R "$T/fixture/logs" "$T/logs-steps"
mkdir -p "$T/logs-steps/1_suites 1"
cat > "$T/logs-steps/1_suites 1/2_alpha.txt" <<'EOF'
2025-12-21T10:00:00.0000000Z ==> tests/alpha-suite.sh
2025-12-21T10:00:02.0000000Z PASS alpha
EOF
cat > "$T/logs-steps/9_other job.txt" <<'EOF'
2025-12-21T10:00:00.0000000Z ==> tests/stray-suite.sh
2025-12-21T10:00:02.0000000Z PASS stray
EOF
OUT6="$T/out/steps.tsv"
refresh --run 12345 --repo acme/test-app --dir "$T/tests" --logs "$T/logs-steps" --shards 5 --out "$OUT6"
ok "per-step logs and unrelated job logs are ignored" "[ $RC = 0 ] && same_output '$OUT1' '$OUT6'"

echo "--- --dry-run prints a diff and writes nothing"
copy_sentinel
refresh --run 12345 --repo acme/test-app --dir "$T/tests" --logs "$T/fixture/logs" --shards 5 --dry-run --out "$T/out/target.tsv"
ok "--dry-run exits 0" "[ $RC = 0 ]"
ok "--dry-run prints a unified diff of the new file" "grep -q '^---' '$T/out.txt' && grep -q '^+++' '$T/out.txt' && grep -q '^+alpha-suite' '$T/out.txt'"
ok "--dry-run leaves the target byte identical" "unchanged"

echo "--- acceptance: a suite with no row in the weights file still runs on a shard"
mkdir -p "$T/no-row"
: > "$T/no-row/new-suite.sh"
: > "$T/no-row/old-suite.sh"
printf '# Fixture weights with no row for new-suite.\nold-suite\t5\n' > "$T/no-row/suite-weights.tsv"
: > "$T/no-row-list.txt"
NO_ROW_OK=1
for n in 1 2 3 4 5 6 7 8; do
  bash "$D/scripts/shard-suites.sh" --shards 8 --dir "$T/no-row" "$n" >> "$T/no-row-list.txt" || NO_ROW_OK=0
done
ok "every shard listing works for an untimed suite" "[ $NO_ROW_OK = 1 ]"
ok "the eight shard listings include the untimed suite exactly once" "[ \"\$(grep -c 'new-suite.sh$' '$T/no-row-list.txt')\" = 1 ]"
bash "$D/scripts/shard-suites.sh" --shards 8 --dir "$T/no-row" --verify >/dev/null 2>&1
ok "shard coverage verifies with the untimed suite included" "[ $? = 0 ]"
: > "$T/shard-list.txt"
SHARD_OK=1
for n in 1 2 3 4 5 6 7 8; do
  bash "$D/scripts/shard-suites.sh" --shards 8 "$n" >> "$T/shard-list.txt" || SHARD_OK=0
done
ok "every shard listing works" "[ $SHARD_OK = 1 ]"
ok "the eight shard listings include tests/suite-weights-suite.sh exactly once" "[ \"\$(grep -c 'tests/suite-weights-suite.sh$' '$T/shard-list.txt')\" = 1 ]"
bash "$D/scripts/shard-suites.sh" --shards 8 --verify >/dev/null 2>&1
ok "shard coverage verifies with the new suite included" "[ $? = 0 ]"

echo "--- macOS workflow weights"
MAC_TESTS="$T/tests-macos"
MAC_LOGS="$T/fixture-macos/logs"
MAC_DEFAULT="$MAC_TESTS/suite-weights-macos.tsv"
rm -f "$MAC_DEFAULT"
STUB_RUN_JSON="$T/run-macos.json" STUB_JOBS_JSON="$T/jobs-macos.json" refresh --workflow macos --run 12345 --repo acme/test-app --dir "$MAC_TESTS" --logs "$MAC_LOGS" --branch factory/DEV-770
ok "macOS pull_request run with explicit --branch exits 0" "[ $RC = 0 ]"
ok "macOS mode writes suite-weights-macos.tsv in --dir by default" "[ -f '$MAC_DEFAULT' ]"
ok "completion line seconds win over marker gaps and both kinds count each suite once" "grep -v '^#' '$MAC_DEFAULT' > '$T/actual-macos.tsv' && cmp -s '$T/actual-macos.tsv' '$T/expected-macos-rows.tsv'"
ok "macOS markers-only logs still produce weights" "[ \"\$(row_val delta-suite '$MAC_DEFAULT')\" = 30 ] && [ \"\$(row_val epsilon-suite '$MAC_DEFAULT')\" = 7 ]"
ok "macOS header names the workflow and branch and the regenerate line includes --workflow macos --branch" "grep -q 'macOS' '$MAC_DEFAULT' && grep -q 'factory/DEV-770' '$MAC_DEFAULT' && grep -q -- '--workflow macos --run 12345 --branch factory/DEV-770 --shards 5' '$MAC_DEFAULT'"
ok "macOS mode defaults to five shards" "grep -q -- '--shards 5' '$MAC_DEFAULT'"

OUT_MAC_PUSH="$T/out/mac-push.tsv"
STUB_RUN_JSON="$T/run-macos-push.json" STUB_JOBS_JSON="$T/jobs-macos.json" refresh --workflow macos --run 12345 --repo acme/test-app --dir "$MAC_TESTS" --logs "$MAC_LOGS" --branch factory/DEV-770 --out "$OUT_MAC_PUSH"
ok "macOS mode accepts a push run on the given branch" "[ $RC = 0 ] && cmp -s '$MAC_DEFAULT' '$OUT_MAC_PUSH'"
OUT_MAC_FOUR="$T/out/mac-four.tsv"
STUB_RUN_JSON="$T/run-macos.json" STUB_JOBS_JSON="$T/jobs-macos-four.json" refresh --workflow macos --run 12345 --repo acme/test-app --dir "$MAC_TESTS" --logs "$T/fixture-macos/logs-four" --branch factory/DEV-770 --shards 4 --out "$OUT_MAC_FOUR"
ok "macOS mode with a four-group sample and --shards 4 writes the four-group rows and header" "[ $RC = 0 ] && grep -v '^#' '$OUT_MAC_FOUR' > '$T/actual-macos-four.tsv' && cmp -s '$T/actual-macos-four.tsv' '$T/expected-macos-rows-four.tsv' && grep -q -- '--shards 4' '$OUT_MAC_FOUR'"

echo "--- macOS mode rejects unusable runs and inputs"
copy_sentinel
STUB_RUN_JSON="$T/run-ok.json" STUB_JOBS_JSON="$T/jobs-macos.json" refresh --workflow macos --run 12345 --repo acme/test-app --dir "$MAC_TESTS" --logs "$MAC_LOGS" --branch main --out "$T/out/target.tsv"
ok "macOS mode rejects a ci.yml run and leaves the target alone" "[ $RC = 2 ] && unchanged && grep -q 'ci-macos.yml' '$T/err.txt'"
copy_sentinel
STUB_RUN_JSON="$T/run-macos-dispatch.json" STUB_JOBS_JSON="$T/jobs-macos.json" refresh --workflow macos --run 12345 --repo acme/test-app --dir "$MAC_TESTS" --logs "$MAC_LOGS" --branch factory/DEV-770 --out "$T/out/target.tsv"
ok "macOS mode rejects an unexpected event and leaves the target alone" "[ $RC = 2 ] && unchanged && grep -q 'workflow_dispatch' '$T/err.txt'"
copy_sentinel
STUB_RUN_JSON="$T/run-macos.json" STUB_JOBS_JSON="$T/jobs-macos.json" refresh --workflow macos --run 12345 --repo acme/test-app --dir "$MAC_TESTS" --logs "$MAC_LOGS" --out "$T/out/target.tsv"
ok "macOS mode without --branch is a usage error and leaves the target alone" "[ $RC = 1 ] && unchanged && grep -q -- '--branch' '$T/err.txt'"
copy_sentinel
STUB_RUN_JSON="$T/run-macos.json" STUB_JOBS_JSON="$T/jobs-macos.json" refresh --workflow macos --run 12345 --repo acme/test-app --dir "$MAC_TESTS" --logs "$MAC_LOGS" --branch factory/DEV-770 --shards 4 --out "$T/out/target.tsv"
ok "macOS mode refuses a fifth group when four shards are requested" "[ $RC = 3 ] && unchanged && grep -q 'macOS suites 5' '$T/err.txt' && grep -q -- '--shards 5' '$T/err.txt'"

echo "--- acceptance: docs and stage prompts say not to edit the weights file"
for doc in CONTRIBUTING.md docs/playbook/pipeline.md ofs/stages/develop.md ofs/stages/remediate.md bin/stage.sh; do
  ok "$doc says a pull request must not edit tests/suite-weights.tsv and names the refresh script" "grep -q 'must not edit' '$D/$doc' && grep -q 'tests/suite-weights.tsv' '$D/$doc' && grep -q 'scripts/refresh-suite-weights.sh' '$D/$doc'"
done

echo "--- no em dash or en dash in the new script and suite"
EM=$(printf '\342\200\224'); EN=$(printf '\342\200\223')
HAS_DASH=0
LC_ALL=C grep -q "$EM" "$D/scripts/refresh-suite-weights.sh" && HAS_DASH=1
LC_ALL=C grep -q "$EN" "$D/scripts/refresh-suite-weights.sh" && HAS_DASH=1
LC_ALL=C grep -q "$EM" "$D/tests/suite-weights-suite.sh" && HAS_DASH=1
LC_ALL=C grep -q "$EN" "$D/tests/suite-weights-suite.sh" && HAS_DASH=1
ok "the new script and new suite contain no em or en dash" "[ $HAS_DASH = 0 ]"

ok "CONTRIBUTING.md names tests/suite-weights-macos.tsv in a must-not-edit sentence" "grep 'must not edit' '$D/CONTRIBUTING.md' | grep -q 'tests/suite-weights-macos.tsv'"

REAL_AFTER=$(cksum "$REAL")
ok "the real tests/suite-weights.tsv checksum is unchanged" "[ '$REAL_BEFORE' = '$REAL_AFTER' ]"
REAL_MAC_AFTER=$(cksum "$REAL_MAC")
ok "the real tests/suite-weights-macos.tsv checksum is unchanged" "[ -n '$REAL_MAC_BEFORE' ] && [ '$REAL_MAC_BEFORE' = '$REAL_MAC_AFTER' ]"

echo; echo "RESULT: $pass passed, $fail failed, $skips skipped"; [ $fail = 0 ]
