#!/bin/bash
# Usage: shellcheck-changed.sh --base REF [--severity LEVEL] [--want-version VERSION]
# Runs shellcheck only on the shell files changed against REF in the current
# directory's git repository. Exits 0 when clean or when no changed shell file
# is found, 1 on findings, and 2 on a usage error or an unreadable input.
set -eo pipefail
export LC_ALL=C

BASE=""
SEVERITY="warning"
WANT_VERSION=""
HAVE_WANT=0

usage() {
  cat <<'EOF'
Usage: shellcheck-changed.sh --base REF [--severity LEVEL] [--want-version VERSION]

Checks only the shell files changed against REF (the merge base with HEAD plus
staged, unstaged and untracked files) in the current directory's git
repository. Defaults: --severity warning. Prints SKIPPED and exits 0 when no
changed shell file is found. With --want-version, prints DIFFERENCE when the
local shellcheck version differs from the wanted one.
EOF
}

die() {
  echo "shellcheck-changed: $*" >&2
  exit 2
}

while [ $# -gt 0 ]; do
  case "$1" in
    --base)
      [ $# -ge 2 ] || die "--base needs a value"
      BASE="$2"; shift 2;;
    --base=*)
      BASE="${1#*=}"; shift;;
    --severity)
      [ $# -ge 2 ] || die "--severity needs a value"
      SEVERITY="$2"; shift 2;;
    --severity=*)
      SEVERITY="${1#*=}"; shift;;
    --want-version)
      [ $# -ge 2 ] || die "--want-version needs a value"
      WANT_VERSION="$2"; HAVE_WANT=1; shift 2;;
    --want-version=*)
      WANT_VERSION="${1#*=}"; HAVE_WANT=1; shift;;
    -h|--help)
      usage; exit 0;;
    --)
      shift; break;;
    -*)
      die "unknown option: $1";;
    *)
      die "unexpected argument: $1";;
  esac
done
[ $# -eq 0 ] || die "unexpected argument: $1"
[ -n "$BASE" ] || die "--base is required"
[ -n "$SEVERITY" ] || die "--severity needs a value"
if [ "$HAVE_WANT" = 1 ] && [ -z "$WANT_VERSION" ]; then
  die "--want-version needs a value"
fi

TMP=$(mktemp -d "${TMPDIR:-/tmp}/ofs-shellcheck-changed.XXXXXX") || die "cannot create a temporary directory"
trap 'rm -rf "$TMP"' EXIT
ERR_FILE="$TMP/err"

ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || die "not a git repository"
[ -n "$ROOT" ] || die "not a git repository"
cd "$ROOT" || die "cannot enter repository root: $ROOT"

if ! MB=$(git merge-base "$BASE" HEAD 2>"$ERR_FILE"); then
  MSG=$(head -n 1 "$ERR_FILE" 2>/dev/null || true)
  die "cannot read base $BASE${MSG:+: $MSG}"
fi
[ -n "$MB" ] || die "cannot read base $BASE: no merge base"

if ! git diff --name-only -z --diff-filter=d -M "$MB" > "$TMP/diff.z" 2>"$ERR_FILE"; then
  MSG=$(head -n 1 "$ERR_FILE" 2>/dev/null || true)
  die "cannot read changed files${MSG:+: $MSG}"
fi
if ! git ls-files --others --exclude-standard -z > "$TMP/untracked.z" 2>"$ERR_FILE"; then
  MSG=$(head -n 1 "$ERR_FILE" 2>/dev/null || true)
  die "cannot list untracked files${MSG:+: $MSG}"
fi
if ! { tr '\0' '\n' < "$TMP/diff.z"; tr '\0' '\n' < "$TMP/untracked.z"; } | LC_ALL=C sort -u > "$TMP/changed"; then
  die "cannot read changed files"
fi

SHEBANG_RE='^#![[:space:]]*(/usr/bin/env[[:space:]]+)?([^[:space:]]*/)?(sh|bash|dash|ksh)([[:space:]]|$)'
SHELL_FILES=()
while IFS= read -r f; do
  [ -n "$f" ] || continue
  [ -f "$f" ] || continue
  case "$f" in
    *.sh|*.bash|*.ksh) SHELL_FILES+=("$f"); continue;;
  esac
  if ! first=$(head -n 1 -- "$f" 2>"$ERR_FILE" | tr -d '\000'); then
    MSG=$(head -n 1 "$ERR_FILE" 2>/dev/null || true)
    die "cannot read $f${MSG:+: $MSG}"
  fi
  case "$first" in
    '#!'*)
      if printf '%s' "$first" | grep -Eq "$SHEBANG_RE"; then
        SHELL_FILES+=("$f")
      fi;;
  esac
done < "$TMP/changed"

if [ "${#SHELL_FILES[@]}" -eq 0 ]; then
  echo "SKIPPED: no changed shell files against $BASE"
  exit 0
fi

command -v shellcheck >/dev/null 2>&1 || die "shellcheck not found on PATH"
if ! ver_out=$(shellcheck --version 2>"$ERR_FILE"); then
  MSG=$(head -n 1 "$ERR_FILE" 2>/dev/null || true)
  die "could not read shellcheck version${MSG:+: $MSG}"
fi
local_version=$(printf '%s\n' "$ver_out" | awk '/^version:/ {print $2; exit}')
[ -n "$local_version" ] || die "could not read shellcheck version"

for f in "${SHELL_FILES[@]}"; do
  printf '%s\n' "$f"
done
echo "shellcheck $local_version, severity $SEVERITY"
norm_local=${local_version#v}
if [ "$HAVE_WANT" = 1 ]; then
  norm_want=${WANT_VERSION#v}
  if [ "$norm_local" != "$norm_want" ]; then
    echo "DIFFERENCE: local shellcheck $norm_local, lint uses $norm_want"
  fi
fi

rc=0
shellcheck -S "$SEVERITY" -- "${SHELL_FILES[@]}" || rc=$?
if [ "$rc" -eq 0 ]; then
  exit 0
fi
if [ "$rc" -eq 1 ]; then
  exit 1
fi
die "shellcheck failed with exit code $rc"
