#!/bin/bash
# scripts/affected-suites.sh: print the tests/*-suite.sh suites affected by this change.
# Usage: affected-suites.sh [--base REF]
# Changed files are those that differ from the merge base with REF (default origin/main)
# plus uncommitted and untracked files. Prints one repo-relative suite path per line on
# stdout and a summary on stderr. Selects only; runs no suite. When more than 12 suites
# are selected it prints only the changed or new suites and the ones matched by name.
# Bash 3.2 safe (macOS /bin/bash).
set -eo pipefail
export LC_ALL=C

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BASE="origin/main"
LIMIT=12

usage() {
  cat <<'EOF'
Usage: affected-suites.sh [--base REF]

Prints one repo-relative test suite path per line for the suites affected by the
change from the merge base with REF (default origin/main) plus uncommitted and
untracked files. Prints a summary on stderr. Runs no suite.
EOF
}

die() {
  echo "affected-suites: $*" >&2
  exit 1
}

while [ $# -gt 0 ]; do
  case "$1" in
    --base)
      [ $# -ge 2 ] || die "--base needs a value"
      BASE="$2"
      shift 2
      ;;
    --base=*)
      BASE="${1#*=}"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      break
      ;;
    -*)
      die "unknown option: $1"
      ;;
    *)
      die "unexpected argument: $1"
      ;;
  esac
done
[ $# -eq 0 ] || die "unexpected argument: $1"

TMP="$(mktemp -d "${TMPDIR:-/tmp}/ofs-affected-suites.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

if ! MB="$(git -C "$ROOT" merge-base "$BASE" HEAD 2>"$TMP/merge-base.err")"; then
  MSG="$(head -n 1 "$TMP/merge-base.err" 2>/dev/null || true)"
  if [ -n "$MSG" ]; then
    die "cannot compare with $BASE: $MSG"
  fi
  die "cannot compare with $BASE"
fi
[ -n "$MB" ] || die "cannot compare with $BASE: no merge base"

# Changed files: committed changes since the merge base plus tracked uncommitted
# changes (staged or not), with both names of a rename. Then add untracked files.
git -C "$ROOT" -c core.quotePath=false diff --name-status -M "$MB" > "$TMP/name-status" 2>"$TMP/diff.err" || {
  MSG="$(head -n 1 "$TMP/diff.err" 2>/dev/null || true)"
  die "cannot read changed files${MSG:+: $MSG}"
}
: > "$TMP/changed.raw"
awk -F '\t' '
  $1 ~ /^R/ {
    if ($2 != "") print $2
    if ($3 != "") print $3
    next
  }
  NF >= 2 && $2 != "" { print $2 }
' "$TMP/name-status" >> "$TMP/changed.raw"
git -C "$ROOT" -c core.quotePath=false ls-files --others --exclude-standard >> "$TMP/changed.raw" 2>"$TMP/ls.err" || {
  MSG="$(head -n 1 "$TMP/ls.err" 2>/dev/null || true)"
  die "cannot list untracked files${MSG:+: $MSG}"
}
# The factory writes an uncommitted FACTORY_PLAN.md in every worktree root (never
# committed, not ignored), so the root file is not part of the change. A file of
# the same name in a subfolder still counts.
grep -v -x 'FACTORY_PLAN.md' "$TMP/changed.raw" > "$TMP/changed.keep" || true
sort -u "$TMP/changed.keep" > "$TMP/changed"

shopt -s nullglob
suites=("$ROOT"/tests/*-suite.sh)
shopt -u nullglob
: > "$TMP/suites"
for s in "${suites[@]}"; do
  printf '%s\n' "${s#"$ROOT"/}" >> "$TMP/suites"
done
sort -o "$TMP/suites" "$TMP/suites"

# Rule 1: changed or new suites that still exist on disk.
comm -12 "$TMP/changed" "$TMP/suites" > "$TMP/rule1"

# Rule 2: tests/<name>-suite.sh for a changed <name>.sh (any directory).
awk -F/ '
  {
    n = $NF
    if (n ~ /\.sh$/) {
      sub(/\.sh$/, "", n)
      print "tests/" n "-suite.sh"
    }
  }
' "$TMP/changed" | sort -u > "$TMP/rule2.cand"
comm -12 "$TMP/rule2.cand" "$TMP/suites" > "$TMP/rule2"
sort -u "$TMP/rule1" "$TMP/rule2" > "$TMP/rule12"

# Rule 3: suites whose text contains the basename of a changed file.
: > "$TMP/rule3.abs"
: > "$TMP/unmatched"
if [ "${#suites[@]}" -gt 0 ]; then
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    base="${f##*/}"
    matches="$(grep -F -l -e "$base" "${suites[@]}" 2>/dev/null || true)"
    if [ -n "$matches" ]; then
      printf '%s\n' "$matches" >> "$TMP/rule3.abs"
    else
      printf '%s\n' "$f" >> "$TMP/unmatched"
    fi
  done < "$TMP/changed"
else
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    printf '%s\n' "$f" >> "$TMP/unmatched"
  done < "$TMP/changed"
fi
: > "$TMP/rule3.raw"
while IFS= read -r m; do
  [ -n "$m" ] || continue
  printf '%s\n' "${m#"$ROOT"/}" >> "$TMP/rule3.raw"
done < "$TMP/rule3.abs"
sort -u "$TMP/rule3.raw" > "$TMP/rule3"
sort -u "$TMP/rule1" "$TMP/rule2" "$TMP/rule3" > "$TMP/all"

selected_count="$(wc -l < "$TMP/all" | tr -d ' ')"
limit_note="limit not used"
if [ "$selected_count" -gt "$LIMIT" ]; then
  cp "$TMP/rule12" "$TMP/selected"
  comm -23 "$TMP/rule3" "$TMP/rule12" > "$TMP/dropped"
  dropped_count="$(wc -l < "$TMP/dropped" | tr -d ' ')"
  limit_note="limit used, $dropped_count suites naming a changed file dropped"
else
  cp "$TMP/all" "$TMP/selected"
fi

final_count="$(wc -l < "$TMP/selected" | tr -d ' ')"
total="${#suites[@]}"
left=$((total - final_count))
echo "affected-suites: selected $final_count of $total suites, $left left to the pull request checks, $limit_note" >&2
while IFS= read -r f; do
  [ -n "$f" ] || continue
  echo "affected-suites: no suite names $f" >&2
done < "$TMP/unmatched"

while IFS= read -r s; do
  [ -n "$s" ] || continue
  printf '%s\n' "$s"
done < "$TMP/selected"
