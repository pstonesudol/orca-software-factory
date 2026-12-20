#!/bin/bash
# tests/pr-labels-suite.sh   static and unit checks for the pull request labelling workflows.
set -eo pipefail
D="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-pr-labels.XXXXXX")
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

labeler_config="$D/.github/labeler.yml"
labeler_workflow="$D/.github/workflows/labeler.yml"
checks_workflow="$D/.github/workflows/pr-checks-label.yml"
complexity_workflow="$D/.github/workflows/pr-complexity.yml"
ci_workflow="$D/.github/workflows/ci.yml"

config_labels() {
  sed -n 's/^\([A-Za-z0-9_-]*\):.*/\1/p' "$labeler_config" | sort
}

created_labels() {
  grep -o 'gh label create "[^"]*"' "$labeler_workflow" \
    | sed 's/.*"\([^"]*\)"/\1/' | sort
}

label_globs() { # LABEL
  awk -v label="$1" '
    $0 ~ "^" label ":[[:space:]]*$" { inside = 1; next }
    inside && /^[^[:space:]#]/ { inside = 0 }
    inside { print }
  ' "$labeler_config" | grep -o '"[^"]*"' | tr -d '"' | sort
}

check_grep() { # LABEL PATTERN FILE
  if grep -Fq "$2" "$3"; then
    echo "PASS  $1"
    pass=$((pass+1))
  else
    echo "FAIL  $1"
    fail=$((fail+1))
  fi
}

check_globs() { # LABEL GLOB...
  local label="$1"
  shift
  printf '%s\n' "$@" | sort > "$T/expected-globs"
  label_globs "$label" > "$T/actual-globs"
  if diff -u "$T/expected-globs" "$T/actual-globs" > "$T/glob-diff"; then
    echo "PASS  $label maps to: $*"
    pass=$((pass+1))
  else
    echo "FAIL  $label maps to: $*"
    cat "$T/glob-diff"
    fail=$((fail+1))
  fi
  return 0
}

echo "--- label definitions"
config_labels > "$T/config-labels"
created_labels > "$T/created-labels"
printf '%s\n' bots ci docs policy scripts setup tests | sort > "$T/expected-labels"
ok "labeler config declares exactly the seven factory labels" \
  'diff -u "$T/expected-labels" "$T/config-labels"'
ok "labeler config has no dependencies entry" \
  '! grep -q "^dependencies:" "$labeler_config"'
ok "workflow does not create the dependencies label" \
  '! grep -Fq "gh label create \"dependencies\"" "$labeler_workflow"'
ok "every labeler config label is created by the workflow" \
  '! comm -23 "$T/config-labels" "$T/created-labels" | grep -q .'
ok "every label created by the workflow appears in the labeler config" \
  '! comm -13 "$T/config-labels" "$T/created-labels" | grep -q .'

echo "--- path globs"
check_globs scripts 'bin/**' 'shim/**' 'prechecks/**'
check_globs setup 'setup/**'
check_globs policy 'policy/**' 'ofs/**'
check_globs bots 'bots/**' 'automations/**'
check_globs tests 'tests/**'
check_globs ci '.github/**' 'scripts/**'
check_globs docs '**/*.md' 'docs/**'

echo "--- labeler security invariants"
ok "labeler triggers on pull_request_target" \
  'grep -q "^  pull_request_target:" "$labeler_workflow"'
ok "labeler declares top-level permissions: {}" \
  'grep -q "^permissions: {}" "$labeler_workflow"'
ok "labeler never checks out pull request code" \
  '! grep -q "actions/checkout" "$labeler_workflow"'
ok "labeler never references the pull request head SHA" \
  '! grep -q "head.sha" "$labeler_workflow"'
ok "labeler removes stale labels with sync-labels: true" \
  'grep -q "sync-labels: true" "$labeler_workflow"'

echo "--- checks label workflow"
ci_name="$(sed -n 's/^name:[[:space:]]*//p' "$ci_workflow" | head -n 1)"
ci_name="$(printf '%s' "$ci_name" | sed -e 's/[[:space:]]*$//')"
checks_workflows="$(sed -n 's/^[[:space:]]*workflows:[[:space:]]*\[\(.*\)\][[:space:]]*$/\1/p' "$checks_workflow" | head -n 1)"
checks_names="$(printf '%s' "$checks_workflows" | tr ',' '\n' \
  | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e 's/^"//' -e 's/"$//' | sort)"
if [ -n "$ci_name" ] && [ "$checks_names" = "$ci_name" ]; then
  echo "PASS  pr-checks-label workflows list matches the ci.yml name"
  pass=$((pass+1))
else
  echo "FAIL  pr-checks-label workflows list matches the ci.yml name"
  fail=$((fail+1))
fi

echo "--- complexity guards"
fork_guard="github.event.pull_request.head.repo.full_name == github.repository"
dependabot_guard="github.event.pull_request.user.login != 'dependabot[bot]'"
check_grep "complexity skips fork pull requests" "$fork_guard" "$complexity_workflow"
check_grep "complexity skips Dependabot pull requests" "$dependabot_guard" "$complexity_workflow"

echo "--- complexity scoring"
if command -v node >/dev/null 2>&1; then
  cat > "$T/complexity-check.mjs" <<'EOF'
import assert from "node:assert/strict";
import { pathToFileURL } from "node:url";

const lib = await import(pathToFileURL(process.env.PR_COMPLEXITY_LIB).href);
const { labelForScore, isTestFile, scorePullRequest } = lib;

const labelName = (score) => labelForScore(score).name;
assert.equal(labelName(19), "complexity: low");
assert.equal(labelName(20), "complexity: medium");
assert.equal(labelName(44), "complexity: medium");
assert.equal(labelName(45), "complexity: high");
assert.equal(labelName(74), "complexity: high");
assert.equal(labelName(75), "complexity: critical");

const manyFiles = Array.from({ length: 60 }, (_, i) => ({
  filename: `src/file-${i}.js`,
  changes: 0,
}));
let result = scorePullRequest({ files: manyFiles });
assert.equal(result.fileScore, 80);
assert.equal(result.lineScore, 0);

result = scorePullRequest({ files: [{ filename: "src/large.js", changes: 40000 }] });
assert.equal(result.fileScore, 2);
assert.equal(result.lineScore, 50);

result = scorePullRequest({
  files: [{ filename: "src/a.js", changes: 0 }],
  mergedPullRequestCount: 500,
});
assert.equal(result.experienceDiscount, 20);

result = scorePullRequest({
  files: [
    { filename: "src/a.js", changes: 0 },
    { filename: "tests/example.sh", changes: 0 },
  ],
});
assert.equal(result.testBonus, 10);

assert.equal(isTestFile("tests/pr-labels-suite.sh"), true);
EOF
  if PR_COMPLEXITY_LIB="$D/scripts/pr-complexity-lib.mjs" \
    node "$T/complexity-check.mjs" > "$T/node-out" 2>&1; then
    echo "PASS  complexity scoring labels, caps, discounts and test detection"
    pass=$((pass+1))
  else
    echo "FAIL  complexity scoring labels, caps, discounts and test detection"
    cat "$T/node-out"
    fail=$((fail+1))
  fi
else
  echo "SKIP  complexity scoring checks (node is not installed)"
fi

echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
