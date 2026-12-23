#!/bin/bash
# tests/pin-actions-suite.sh   every workflow action must be pinned to a full commit SHA.
set -eo pipefail
D="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-pin-actions.XXXXXX")
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

# scan_workflow FILE   print one line per action not pinned to a full 40-char SHA.
scan_workflow() { # FILE
  local file="$1" line no=0 code value
  while IFS= read -r line || [ -n "$line" ]; do
    no=$((no+1))
    code="${line%%#*}"
    # Match a uses key at the start or after a non-word character so statuses: is not mistaken for uses:,
    # and flow style steps such as - {uses: x@v4} are scanned too.
    [[ "$code" =~ (^|[^[:alnum:]_-])uses: ]] || continue
    value="${code#*uses:}"
    value="$(printf '%s' "$value" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]},].*$//' -e 's/^"//' -e 's/"$//')"
    [ -n "$value" ] || continue
    case "$value" in
      ./*) continue ;;
    esac
    if ! [[ "$value" =~ ^[^@[:space:]]+/[^@[:space:]]+@[0-9a-f]{40}$ ]]; then
      printf '%s:%s: %s\n' "$file" "$no" "$line"
    fi
  done < "$file"
}

# scan_dir DIR   scan every *.yml workflow in DIR.
scan_dir() { # DIR
  local f
  for f in "$1"/*.yml; do
    [ -e "$f" ] || continue
    scan_workflow "$f"
  done
}

fixture() { # NAME CONTENT
  mkdir -p "$T/$1"
  printf '%s\n' "$2" > "$T/$1/workflow.yml"
}

echo "--- synthetic workflows"
fixture floating 'jobs:
  tests:
    steps:
      - uses: actions/checkout@v4'
out="$(scan_dir "$T/floating" || true)"
ok "fails for a floating tag (@v4)" '[ -n "$out" ]'
ok "floating tag failure names file and line" 'printf "%s\n" "$out" | grep -q "workflow.yml:4:"'

fixture pinned 'jobs:
  tests:
    steps:
      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0'
out="$(scan_dir "$T/pinned" || true)"
ok "passes for a full commit SHA with version comment" '[ -z "$out" ]'

fixture local 'jobs:
  tests:
    steps:
      - uses: ./.github/actions/foo'
out="$(scan_dir "$T/local" || true)"
ok "allows a local action (uses: ./...)" '[ -z "$out" ]'

fixture short 'jobs:
  tests:
    steps:
      - uses: actions/checkout@11d5960a'
out="$(scan_dir "$T/short" || true)"
ok "fails for a short SHA" '[ -n "$out" ] && printf "%s\n" "$out" | grep -q "workflow.yml:4:"'

fixture branch 'jobs:
  tests:
    steps:
      - uses: actions/checkout@main'
out="$(scan_dir "$T/branch" || true)"
ok "fails for a branch ref (@main)" '[ -n "$out" ] && printf "%s\n" "$out" | grep -q "workflow.yml:4:"'

fixture tag 'jobs:
  tests:
    steps:
      - uses: actions/checkout@v4.4.0'
out="$(scan_dir "$T/tag" || true)"
ok "fails for a version tag (@v4.4.0)" '[ -n "$out" ]'

fixture statuses 'jobs:
  report:
    permissions:
      statuses: write
    steps:
      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0'
out="$(scan_dir "$T/statuses" || true)"
ok "a permissions statuses: line is not mistaken for a uses key" '[ -z "$out" ]'

fixture flow 'jobs:
  tests:
    steps:
      - {uses: actions/checkout@v4}'
out="$(scan_dir "$T/flow" || true)"
ok "fails for a floating action in a flow style step" '[ -n "$out" ] && printf "%s\n" "$out" | grep -q "workflow.yml:4:"'

fixture flowpinned 'jobs:
  tests:
    steps:
      - {uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262}'
out="$(scan_dir "$T/flowpinned" || true)"
ok "passes for a pinned action in a flow style step" '[ -z "$out" ]'

fixture mixedflow 'jobs:
  tests:
    steps:
      - {name: Checkout, uses: actions/checkout@v4}'
out="$(scan_dir "$T/mixedflow" || true)"
ok "fails for a floating action after another key in a flow style step" '[ -n "$out" ] && printf "%s\n" "$out" | grep -q "workflow.yml:4:"'

fixture mixed 'jobs:
  tests:
    steps:
      - uses: ./.github/actions/foo
      - uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4.4.0
      - uses: actions/setup-node@v4'
out="$(scan_dir "$T/mixed" || true)"
ok "reports only the unpinned action in a mixed file" '[ -n "$out" ] && [ "$(printf "%s\n" "$out" | wc -l | tr -d " ")" = 1 ] && printf "%s\n" "$out" | grep -q "setup-node@v4"'

echo "--- repository workflows"
out="$(scan_dir "$D/.github/workflows" || true)"
ok "all .github/workflows/*.yml actions are pinned to full SHAs" '[ -z "$out" ]'
[ -z "$out" ] || printf "%s\n" "$out"

echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
