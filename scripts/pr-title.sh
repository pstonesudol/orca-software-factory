#!/bin/bash
# pr-title.sh [EVENT]   validate the pull request title against Conventional Commits.
# The title is read as data from the GitHub event JSON and is never evaluated.
set -euo pipefail

event="${1:-${GITHUB_EVENT_PATH:-}}"
if [ -z "$event" ] || [ ! -r "$event" ]; then
  echo "Usage: pr-title.sh EVENT.json (or set GITHUB_EVENT_PATH)" >&2
  exit 1
fi

T=$(mktemp -d "${TMPDIR:-/tmp}/pr-title.XXXXXX")
trap 'rm -rf "$T"' EXIT

if ! jq -j '.pull_request.title // empty' "$event" > "$T/title" ||
   ! jq -r '.pull_request.user.login // empty' "$event" > "$T/login"; then
  echo "Could not read the pull request title or author from the event file." >&2
  exit 1
fi

login=
IFS= read -r login < "$T/login" || true
if [ "$login" = "dependabot[bot]" ]; then
  echo "Dependabot-authored PR: title check skipped."
  exit 0
fi

title=
IFS= read -r -d '' title < "$T/title" || true

types="build, chore, ci, docs, feat, fix, perf, refactor, revert, style, test"
fail() {
  printf '%s\n\nPull request titles must use Conventional Commits:\n\n  <type>(<scope>)!: <description>\n\n  <type>     one of: %s\n  <scope>    optional, e.g. feat(api):\n  !          optional, marks a breaking change\n\nExamples:\n  feat: gate backend releases on staging and production approval\n  fix(api): reject expired staging tokens\n  docs: document the production backup runbook\n' "$1" "$types" >&2
  exit 1
}

if [ -z "$title" ]; then
  fail "A pull request title is required."
fi
if [[ "$title" == *$'\n'* || "$title" == *$'\r'* ]]; then
  fail "The title must be a single line without surrounding whitespace."
fi
if [[ "$title" =~ ^[[:space:]] || "$title" =~ [[:space:]]$ ]]; then
  fail "The title must be a single line without surrounding whitespace."
fi

subject='^([a-z]+)(\(([^()[:space:]]+)\))?(!)?: ([^[:space:]](.*[^[:space:]])?)$'
if ! [[ "$title" =~ $subject ]]; then
  fail "\"$title\" is not a valid Conventional Commits title."
fi

type="${BASH_REMATCH[1]}"
case "$type" in
  build|chore|ci|docs|feat|fix|perf|refactor|revert|style|test) ;;
  *) fail "\"$type\" is not an allowed type." ;;
esac

echo "PR title is valid."
