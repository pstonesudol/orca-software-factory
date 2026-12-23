#!/bin/bash
# release-check.sh: gate a version tag before a release and print that version's changelog notes.
# Usage:
#   scripts/release-check.sh check --tag vX.Y.Z [--commit SHA] [--main-ref REF] [--root DIR]
#   scripts/release-check.sh notes --version X.Y.Z [--root DIR]
# check prints one line per gate and exits 1 when any gate fails, 2 for bad usage or unreadable inputs.
# notes prints the body of that version's CHANGELOG.md section and exits 1 when it is missing or empty.
# This script creates no tag, pushes nothing, and contacts no network.
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
MODE=""
ROOT="$HERE"
TAG=""
COMMIT=""
MAIN_REF="origin/main"
VERSION=""

usage() {
  sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'
}
bad_usage() { echo "release-check: $*" >&2; usage >&2; exit 2; }
fail_input() { echo "release-check: error: $*" >&2; exit 2; }

[ $# -ge 1 ] || bad_usage "missing command"
case "$1" in
  -h|--help) usage; exit 0;;
  check|notes) MODE="$1"; shift;;
  *) bad_usage "unknown command: $1";;
esac
while [ $# -gt 0 ]; do
  case "$1" in
    --tag)
      [ "$MODE" = check ] || bad_usage "--tag is only valid with check"
      [ $# -ge 2 ] || bad_usage "--tag needs vX.Y.Z"
      TAG="$2"; shift 2;;
    --commit)
      [ "$MODE" = check ] || bad_usage "--commit is only valid with check"
      [ $# -ge 2 ] || bad_usage "--commit needs a commit SHA"
      COMMIT="$2"; shift 2;;
    --main-ref)
      [ "$MODE" = check ] || bad_usage "--main-ref is only valid with check"
      [ $# -ge 2 ] || bad_usage "--main-ref needs a ref"
      MAIN_REF="$2"; shift 2;;
    --version)
      [ "$MODE" = notes ] || bad_usage "--version is only valid with notes"
      [ $# -ge 2 ] || bad_usage "--version needs X.Y.Z"
      VERSION="$2"; shift 2;;
    --root)
      [ $# -ge 2 ] || bad_usage "--root needs a directory"
      ROOT="$2"; shift 2;;
    -h|--help) usage; exit 0;;
    *) bad_usage "unknown argument: $1";;
  esac
done
[ -d "$ROOT" ] || fail_input "root directory not found: $ROOT"

section_body() { # VERSION FILE: print the body of ## [VERSION] - <date>; exit 0 ok, 2 unreadable, 3 missing, 4 empty
  local v="$1" f="$2"
  [ -r "$f" ] || return 2
  awk -v ver="$v" '
    function isBlank(s) { return s ~ /^[[:space:]]*$/ }
    {
      line=$0
      sub(/\r$/, "", line)
      if (!insec) {
        prefix = "## [" ver "] - "
        if (substr(line, 1, length(prefix)) == prefix) {
          rest = substr(line, length(prefix) + 1)
          if (!isBlank(rest)) { insec=1; found=1 }
        }
        next
      }
      if (done) next
      if (line ~ /^## / || line ~ /^\[[^]]+\]:/) { done=1; next }
      if (isBlank(line)) {
        if (started) buf[++n]=line
        next
      }
      started=1
      buf[++n]=line
    }
    END {
      if (!found) exit 3
      while (n > 0 && isBlank(buf[n])) n--
      if (n == 0) exit 4
      for (i = 1; i <= n; i++) print buf[i]
      exit 0
    }
  ' "$f"
}

read_version() { # FILE: print the single trimmed X.Y.Z version, or return 1 when missing or malformed
  local f="$1" line n=0 val=""
  [ -r "$f" ] || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    line=${line#"${line%%[![:space:]]*}"}
    line=${line%"${line##*[![:space:]]}"}
    [ -n "$line" ] || continue
    n=$((n + 1))
    val="$line"
  done < "$f"
  [ "$n" -eq 1 ] || return 1
  [[ "$val" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || return 1
  printf '%s\n' "$val"
}

if [ "$MODE" = notes ]; then
  [[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || bad_usage "--version must be X.Y.Z"
  section_body "$VERSION" "$ROOT/CHANGELOG.md"
  rc=$?
  case "$rc" in
    0) exit 0;;
    2) fail_input "cannot read $ROOT/CHANGELOG.md";;
    3) echo "release-check: no changelog section for version $VERSION" >&2; exit 1;;
    *) echo "release-check: changelog section $VERSION is empty" >&2; exit 1;;
  esac
fi

[ -n "$TAG" ] || bad_usage "check needs --tag vX.Y.Z"
if [ -z "$COMMIT" ]; then
  COMMIT=$(git -C "$ROOT" rev-parse HEAD 2>/dev/null) || fail_input "cannot read HEAD in $ROOT"
  [ -n "$COMMIT" ] || fail_input "cannot read HEAD in $ROOT"
fi
[[ "$COMMIT" =~ ^[0-9a-f]{40}$ ]] || bad_usage "--commit must be 40 lowercase hex characters"

bad=0
TAG_VER=""
if [[ "$TAG" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  TAG_VER="${TAG#v}"
  echo "PASS  tag $TAG has the form vX.Y.Z"
else
  echo "FAIL  tag $TAG must have the form vX.Y.Z (digits separated by dots, no suffix)"
  bad=1
fi

if [ -z "$TAG_VER" ]; then
  echo "FAIL  VERSION cannot be compared: tag is malformed"
  bad=1
else
  actual=$(read_version "$ROOT/VERSION")
  vrc=$?
  if [ "$vrc" -ne 0 ]; then
    echo "FAIL  VERSION is missing or malformed (tag $TAG expects $TAG_VER)"
    bad=1
  elif [ "$actual" != "$TAG_VER" ]; then
    echo "FAIL  VERSION is $actual but tag $TAG says $TAG_VER (mismatch)"
    bad=1
  else
    echo "PASS  VERSION matches $TAG_VER"
  fi
fi

if [ -z "$TAG_VER" ]; then
  echo "FAIL  CHANGELOG.md cannot be checked: tag is malformed"
  bad=1
else
  section_body "$TAG_VER" "$ROOT/CHANGELOG.md" >/dev/null
  crc=$?
  case "$crc" in
    0) echo "PASS  CHANGELOG.md has a non-empty section for $TAG_VER";;
    3) echo "FAIL  CHANGELOG.md has no section for $TAG_VER (expected ## [$TAG_VER] - <date>)"; bad=1;;
    4) echo "FAIL  CHANGELOG.md section $TAG_VER is empty"; bad=1;;
    *) echo "FAIL  CHANGELOG.md is missing or unreadable"; bad=1;;
  esac
fi

if ! git -C "$ROOT" rev-parse --verify --quiet "$MAIN_REF^{commit}" >/dev/null 2>&1; then
  echo "FAIL  main ref $MAIN_REF is not readable (fail closed)"
  bad=1
elif ! git -C "$ROOT" cat-file -e "$COMMIT^{commit}" 2>/dev/null; then
  echo "FAIL  commit $COMMIT is not readable in $ROOT"
  bad=1
elif git -C "$ROOT" merge-base --is-ancestor "$COMMIT" "$MAIN_REF" 2>/dev/null; then
  echo "PASS  commit $COMMIT is an ancestor of $MAIN_REF"
else
  echo "FAIL  commit $COMMIT is not an ancestor of $MAIN_REF (not on main)"
  bad=1
fi

exit "$bad"
