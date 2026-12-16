#!/bin/bash
# tests/pr-checks-suite.sh   exercise scripts/pr-title.sh and scripts/pr-body.sh with event fixtures.
set -eo pipefail
D="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-pr-checks.XXXXXX")
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
: > "$T/empty"

event() { # TITLE BODY_FILE LOGIN
  jq -n --arg title "$1" --rawfile body "$2" --arg login "${3:-pstonesudol}" \
    '{pull_request:{title:$title, body:$body, user:{login:$login, type:(if $login == "dependabot[bot]" then "Bot" else "User" end)}}}' > "$T/event.json"
}

run_title() { # EXPECTED TITLE
  local expected="$1" rc=0
  event "$2" "$T/empty" pstonesudol
  "$D/scripts/pr-title.sh" "$T/event.json" > "$T/out" 2>&1 || rc=$?
  [ "$rc" = "$expected" ]
}

run_title_env() { # EXPECTED TITLE
  local expected="$1" rc=0
  event "$2" "$T/empty" pstonesudol
  GITHUB_EVENT_PATH="$T/event.json" "$D/scripts/pr-title.sh" > "$T/out" 2>&1 || rc=$?
  [ "$rc" = "$expected" ]
}

run_title_login() { # EXPECTED TITLE LOGIN
  local expected="$1" rc=0
  event "$2" "$T/empty" "$3"
  "$D/scripts/pr-title.sh" "$T/event.json" > "$T/out" 2>&1 || rc=$?
  [ "$rc" = "$expected" ]
}

run_body() { # EXPECTED LOGIN
  local expected="$1" rc=0
  event "" "$T/body.md" "${2:-pstonesudol}"
  "$D/scripts/pr-body.sh" "$T/event.json" > "$T/out" 2>&1 || rc=$?
  [ "$rc" = "$expected" ]
}

run_body_env() { # EXPECTED LOGIN
  local expected="$1" rc=0
  event "" "$T/body.md" "${2:-pstonesudol}"
  GITHUB_EVENT_PATH="$T/event.json" "$D/scripts/pr-body.sh" > "$T/out" 2>&1 || rc=$?
  [ "$rc" = "$expected" ]
}

valid_body() {
  cat > "$T/body.md" <<'EOF'
## Summary
Add deterministic pull request checks for titles and descriptions.

## Related issues
DEV-233

## Verification
Ran bash tests/pr-checks-suite.sh locally.

## Risks / rollout
Low risk: CI only. Revert the workflow to disable the checks.
EOF
}

echo "--- titles"
ok "good title: feat" "run_title 0 'feat: add pull request checks'"
ok "good title: fix with scope" "run_title 0 'fix(api): reject expired staging tokens'"
ok "good title: chore with scope and breaking mark" "run_title 0 'chore(deps)!: bump actions/checkout to v4'"
ok "good title: single character description" "run_title 0 'docs: x'"
ok "good title via GITHUB_EVENT_PATH" "run_title_env 0 'ci: run script syntax checks'"
ok "bad title: unknown type" "run_title 1 'feature: add pull request checks'"
ok "bad title: missing colon and space" "run_title 1 'feat add pull request checks'"
ok "bad title: missing space after colon" "run_title 1 'feat:add pull request checks'"
ok "bad title: leading whitespace" "run_title 1 ' feat: add pull request checks'"
ok "bad title: trailing whitespace" "run_title 1 'feat: add pull request checks '"
ok "bad title: uppercase type" "run_title 1 'Feat: add pull request checks'"
ok "bad title: empty title" "run_title 1 ''"
ok "bad title: scope with whitespace" "run_title 1 'feat(api ui): add pull request checks'"
event $'feat: add pull request checks\nsecond line' "$T/empty" pstonesudol
rc=0; "$D/scripts/pr-title.sh" "$T/event.json" > "$T/out" 2>&1 || rc=$?
ok "bad title: multiline rejected" "[ $rc != 0 ]"
ok "Dependabot title check is skipped" "run_title_login 0 'Bump actions/checkout from 4 to 5' 'dependabot[bot]'"
ok "Dependabot title skip is reported" "grep -q 'Dependabot' '$T/out'"
ok "dependency bump title from a human is still rejected" "run_title_login 1 'Bump actions/checkout from 4 to 5' 'pstonesudol'"
ok "non-Dependabot bot title is still validated" "run_title_login 1 'Bump actions/checkout from 4 to 5' 'renovate[bot]'"

echo "--- descriptions"
valid_body
ok "valid body passes" "run_body 0"
valid_body
ok "valid body passes via GITHUB_EVENT_PATH" "run_body_env 0"

cat > "$T/body.md" <<'EOF'
## Summary
Add deterministic pull request checks.

## Related issues
DEV-233

## Verification
Ran the suite locally.
EOF
ok "missing section rejected" "run_body 1"
ok "missing section is named" "grep -q 'Missing section: Risks / rollout' '$T/out'"

cat > "$T/body.md" <<'EOF'
## Summary

## Related issues
DEV-233

## Verification
Ran the suite locally.

## Risks / rollout
Low risk: CI only.
EOF
ok "empty section rejected" "run_body 1"
ok "empty section is named" "grep -q 'Empty or placeholder-only section: Summary' '$T/out'"

for placeholder in 'TODO: write this later' 'TBD' 'PLACEHOLDER' '<insert summary here>'; do
  {
    printf '## Summary\n%s\n\n' "$placeholder"
    printf '## Related issues\nDEV-233\n\n## Verification\nRan the suite locally.\n\n'
    printf '## Risks / rollout\nLow risk: CI only.\n'
  } > "$T/body.md"
  ok "placeholder-only section rejected: $placeholder" "run_body 1"
done

for placeholder in '**TODO**' '*TODO*' '__TODO__' '_TODO_' '**TODO: write this later**' '**TBD**' '__PLACEHOLDER__' '**<insert summary here>**' '**N/A**' '*Not run*' '**None**' '_not applicable_'; do
  {
    printf '## Summary\n%s\n\n' "$placeholder"
    printf '## Related issues\nDEV-233\n\n## Verification\nRan the suite locally.\n\n'
    printf '## Risks / rollout\nLow risk: CI only.\n'
  } > "$T/body.md"
  ok "emphasized placeholder-only section rejected: $placeholder" "run_body 1"
done

cat > "$T/body.md" <<'EOF'
## Summary
**TODO**

## Related issues
*N/A*

## Verification
__TODO__

## Risks / rollout
_None_
EOF
ok "all-emphasized placeholder body rejected" "run_body 1"
ok "all four emphasized placeholder sections are named" "grep -q 'Empty or placeholder-only section: Summary' '$T/out' && grep -q 'Empty or placeholder-only section: Related issues' '$T/out' && grep -q 'Empty or placeholder-only section: Verification' '$T/out' && grep -q 'Empty or placeholder-only section: Risks / rollout' '$T/out'"

cat > "$T/body.md" <<'EOF'
## Summary
**Added** deterministic pull request checks and _documented_ the behavior.

## Related issues
DEV-233

## Verification
Ran the *full* suite locally.

## Risks / rollout
Low risk: **CI only**.
EOF
ok "emphasized substantive content accepted" "run_body 0"

for phrase in 'None' 'None.' 'N/A' 'not applicable' 'Not run'; do
  {
    printf '## Summary\nAdd deterministic pull request checks.\n\n'
    printf '## Related issues\nDEV-233\n\n## Verification\nRan the suite locally.\n\n'
    printf '## Risks / rollout\n%s\n' "$phrase"
  } > "$T/body.md"
  ok "bare non-applicability rejected: $phrase" "run_body 1"
done

cat > "$T/body.md" <<'EOF'
## Summary
Add deterministic pull request checks.

## Related issues
DEV-233

## Verification
Ran the suite locally.

## Risks / rollout
None; the change only adds read-only CI checks.
EOF
ok "None with a reason accepted" "run_body 0"

cat > "$T/body.md" <<'EOF'
## Summary
Add deterministic pull request checks.

## Related issues
DEV-233

## Verification
Not run locally; CI runs the suite on every pull request.

## Risks / rollout
N/A because this change only touches CI configuration.
EOF
ok "N/A and not run with reasons accepted" "run_body 0"

cat > "$T/body.md" <<'EOF'
## summary
Add deterministic pull request checks.

## related ISSUES
DEV-233

## Verification
Ran the suite locally.

## Risks/rollout
Low risk: CI only.
EOF
ok "section names are case insensitive and slash spacing is normalized" "run_body 0"

cat > "$T/body.md" <<'EOF'
## Summary
Add deterministic pull request checks.

## Related issues
DEV-233

## Verification
```sh
bash tests/pr-checks-suite.sh
```

## Risks / rollout
Low risk: CI only.
EOF
ok "a fenced code sample counts as section content" "run_body 0"

cat > "$T/body.md" <<'EOF'
## Summary
Add a diagnostic escape marker for the checker.

## Related issues
DEV-233

## Verification
```sh
printf '<!--'
```
Ran the suite locally.

## Risks / rollout
Low risk: CI only.
EOF
ok "literal HTML comment opener inside a fence does not hide later sections" "run_body 0"

cat > "$T/body.md" <<'EOF'
## Summary
Add a diagnostic escape marker for the checker.

## Related issues
DEV-233

## Verification
Pass the marker `<!--` through the printf escape test.

## Risks / rollout
Low risk: CI only.
EOF
ok "literal HTML comment opener inside inline code does not hide later sections" "run_body 0"

echo "--- headings in code blocks and comments"
cat > "$T/body.md" <<'EOF'
## Summary
Add deterministic pull request checks.

## Related issues
DEV-233

## Risks / rollout
Low risk: CI only.

```markdown
## Verification
Ran the suite locally.
```
EOF
ok "heading inside a backtick fence is not a section" "run_body 1"
ok "backtick fence still reports Verification missing" "grep -q 'Missing section: Verification' '$T/out'"

cat > "$T/body.md" <<'EOF'
## Summary
Add deterministic pull request checks.

## Related issues
DEV-233

## Risks / rollout
Low risk: CI only.

~~~
## Verification
Ran the suite locally.
~~~
EOF
ok "heading inside a tilde fence is not a section" "run_body 1"


cat > "$T/body.md" <<'EOF'
## Summary
Add deterministic pull request checks.

## Related issues
DEV-233

## Risks / rollout
Low risk: CI only.

<!--
## Verification
Ran the suite locally.
-->
EOF
ok "heading inside a multiline HTML comment is not a section" "run_body 1"
ok "HTML comment still reports Verification missing" "grep -q 'Missing section: Verification' '$T/out'"

cat > "$T/body.md" <<'EOF'
## Summary
Add deterministic pull request checks.

## Related issues
DEV-233

## Risks / rollout
Low risk: CI only.

<!-- ## Verification -->
Ran extra line that should not count as Verification.
EOF
ok "heading inside an inline HTML comment is not a section" "run_body 1"

echo "--- untrusted text"
cat > "$T/body.md" <<EOF
## Summary
Literal \$(touch "$T/dollar-pwned") and \`touch "$T/backtick-pwned"\` stay text.

## Related issues
DEV-233

## Verification
Ran the suite; \$(touch "$T/dollar-pwned-2") was not executed.

## Risks / rollout
Low risk with \`touch "$T/backtick-pwned-2"\` literal.
EOF
ok "dollar substitution and backticks in body are literal text" "run_body 0"
ok "body text was not executed" "[ ! -e '$T/dollar-pwned' ] && [ ! -e '$T/backtick-pwned' ] && [ ! -e '$T/dollar-pwned-2' ] && [ ! -e '$T/backtick-pwned-2' ]"

: > "$T/body.md"
ok "Dependabot description check is skipped" "run_body 0 'dependabot[bot]'"
ok "Dependabot skip is reported" "grep -q 'Dependabot' '$T/out'"
ok "empty body rejected for human authors" "run_body 1"

echo "--- template and workflow"
ok "pull request template has all four sections" \
  "grep -qx '## Summary' '$D/.github/pull_request_template.md' && grep -qx '## Related issues' '$D/.github/pull_request_template.md' && grep -qx '## Verification' '$D/.github/pull_request_template.md' && grep -qx '## Risks / rollout' '$D/.github/pull_request_template.md'"
ok "workflow uses the pull_request trigger with edited" \
  "grep -q '^  pull_request:$' '$D/.github/workflows/pr-checks.yml' && grep -q 'types: \[opened, edited, reopened, synchronize, ready_for_review\]' '$D/.github/workflows/pr-checks.yml'"
ok "workflow defines the PR title and PR description jobs" \
  "grep -q '^    name: PR title$' '$D/.github/workflows/pr-checks.yml' && grep -q '^    name: PR description$' '$D/.github/workflows/pr-checks.yml'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
