#!/bin/bash
# scripts/affected-suites.sh: print the tests/*-suite.sh suites affected by this change.
# Usage: affected-suites.sh [--base REF]
# Changed files are those that differ from the merge base with REF (default origin/main)
# plus uncommitted and untracked files. Prints one repo-relative suite path per line on
# stdout and a summary on stderr. Selects only; runs no suite. A wrapper suite (one with
# a "# suite-parts:" line) is never printed; a changed or name-matched wrapper expands to
# its parts. A changed tests/*-lib.sh selects every suite that sources it. When more than
# 12 entries are selected, counting all selected parts of one wrapper as one entry and all
# suites pulled in through one shared lib as one entry, it prints only the changed, new,
# wrapper-expanded, lib-sourced or name-matched suites.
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
all_suite_files=("$ROOT"/tests/*-suite.sh)
lib_files=("$ROOT"/tests/*-lib.sh)
shopt -u nullglob

# Split suites into wrappers (with a # suite-parts: line) and shardable suites.
: > "$TMP/wrappers"
: > "$TMP/suites"
for s in "${all_suite_files[@]}"; do
  rel="${s#"$ROOT"/}"
  marker=""
  while IFS= read -r line; do
    case "$line" in
      '# suite-parts:'*) marker="$line"; break;;
    esac
  done < "$s"
  if [ -n "$marker" ]; then
    list="${marker#*suite-parts:}"
    set -f
    parts_line=""
        # shellcheck disable=SC2086
for p in $list; do
      if [ -z "$parts_line" ]; then
        parts_line="tests/$p"
      else
        parts_line="$parts_line tests/$p"
      fi
    done
    set +f
    printf '%s\t%s\n' "$rel" "$parts_line" >> "$TMP/wrappers"
  else
    printf '%s\n' "$rel" >> "$TMP/suites"
  fi
done
sort -o "$TMP/wrappers" "$TMP/wrappers"
sort -o "$TMP/suites" "$TMP/suites"
: > "$TMP/libs"
for l in "${lib_files[@]}"; do
  printf '%s\n' "${l#"$ROOT"/}" >> "$TMP/libs"
done
sort -o "$TMP/libs" "$TMP/libs"

wrapper_parts() { # WRAPPER_REL -> prints one part path per line
  awk -F '\t' -v w="$1" '$1 == w { n = split($2, a, " "); for (i = 1; i <= n; i++) print a[i] }' "$TMP/wrappers"
}
is_wrapper() { # PATH_REL
  awk -F '\t' -v w="$1" '$1 == w { found = 1 } END { exit !found }' "$TMP/wrappers"
}
suite_exists() { # PATH_REL
  grep -Fxq -- "$1" "$TMP/suites"
}
lib_sources() { # LIB_BASENAME -> prints every non-wrapper suite that sources the lib
  local libbase="$1" s esc
  esc="$(printf '%s' "$libbase" | sed 's/[][\\.^$*+?(){}|]/\\&/g')"
  while IFS= read -r s; do
    [ -n "$s" ] || continue
    if grep -Eq "^[[:space:]]*(\\.|source)[[:space:]].*${esc}" "$ROOT/$s"; then
      printf '%s\n' "$s"
    fi
  done < "$TMP/suites"
}
append_parts() { # WRAPPER_REL OUTFILE
  local w="$1" out="$2" p
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    if suite_exists "$p"; then
      printf '%s\n' "$p" >> "$out"
    fi
  done < <(wrapper_parts "$w")
}

# Rule 12 (not subject to the 12 suite limit):
#  - changed or new non-wrapper suites that exist on disk,
#  - all parts of a changed wrapper or wrapper matched by name,
#  - all suites that source a changed tests/*-lib.sh.
: > "$TMP/rule12.raw"
: > "$TMP/libgroup.raw"
while IFS= read -r f; do
  [ -n "$f" ] || continue
  case "$f" in
    tests/*-suite.sh)
      if is_wrapper "$f"; then
        append_parts "$f" "$TMP/rule12.raw"
      elif suite_exists "$f"; then
        printf '%s\n' "$f" >> "$TMP/rule12.raw"
      fi
      ;;
  esac
  # Rule 2: tests/<name>-suite.sh for a changed <name>.sh (any directory).
  base="${f##*/}"
  case "$base" in
    *.sh)
      stem="${base%.sh}"
      cand="tests/$stem-suite.sh"
      if is_wrapper "$cand"; then
        append_parts "$cand" "$TMP/rule12.raw"
      elif suite_exists "$cand"; then
        printf '%s\n' "$cand" >> "$TMP/rule12.raw"
      fi
      ;;
  esac
done < "$TMP/changed"

while IFS= read -r f; do
  [ -n "$f" ] || continue
  case "$f" in
    tests/*-lib.sh)
      while IFS= read -r s; do
        [ -n "$s" ] || continue
        printf '%s\n' "$s" >> "$TMP/rule12.raw"
        printf '%s\tlib:%s\n' "$s" "${f##*/}" >> "$TMP/libgroup.raw"
      done < <(lib_sources "${f##*/}")
      ;;
  esac
done < "$TMP/changed"
sort -u "$TMP/rule12.raw" > "$TMP/rule12"

# Rule 3: non-wrapper suites whose own text names a changed file's basename, or that source
# a lib whose text names that basename. Wrapper files are never text-searched.
: > "$TMP/rule3.raw"
: > "$TMP/unmatched"
while IFS= read -r f; do
  [ -n "$f" ] || continue
  base="${f##*/}"
  found=0
  while IFS= read -r s; do
    [ -n "$s" ] || continue
    if grep -Fq -e "$base" "$ROOT/$s"; then
      printf '%s\n' "$s" >> "$TMP/rule3.raw"
      found=1
    fi
  done < "$TMP/suites"
  while IFS= read -r lib; do
    [ -n "$lib" ] || continue
    if grep -Fq -e "$base" "$ROOT/$lib"; then
      hits="$(lib_sources "${lib##*/}")"
      if [ -n "$hits" ]; then
        while IFS= read -r s; do
          [ -n "$s" ] || continue
          printf '%s\n' "$s" >> "$TMP/rule3.raw"
          printf '%s\tlib:%s\n' "$s" "${lib##*/}" >> "$TMP/libgroup.raw"
        done < <(printf '%s\n' "$hits")
        found=1
      fi
    fi
  done < "$TMP/libs"
  if [ "$found" -eq 0 ]; then
    case "$f" in
      tests/*-suite.sh) ;;
      *) printf '%s\n' "$f" >> "$TMP/unmatched" ;;
    esac
  fi
done < "$TMP/changed"
sort -u "$TMP/rule3.raw" > "$TMP/rule3"
sort -u "$TMP/libgroup.raw" > "$TMP/libgroup"
sort -u "$TMP/rule12" "$TMP/rule3" > "$TMP/all"

count_entries() { # FILE -> number of entries, one wrapper or one shared lib counts as one
  awk -F '\t' '
    FILENAME == ARGV[1] {
      n = split($2, a, " ")
      for (i = 1; i <= n; i++) {
        if (a[i] != "") part_wrapper[a[i]] = $1
      }
      next
    }
    FILENAME == ARGV[2] {
      if ($1 != "" && !($1 in lib_of)) lib_of[$1] = $2
      next
    }
    $0 == "" { next }
    {
      if ($0 in part_wrapper) key = "w:" part_wrapper[$0]
      else if ($0 in lib_of) key = lib_of[$0]
      else key = "s:" $0
      if (!(key in seen)) {
        seen[key] = 1
        count++
      }
    }
    END { print count + 0 }
  ' "$TMP/wrappers" "$TMP/libgroup" "$1"
}

total="$(wc -l < "$TMP/suites" | tr -d ' ')"
selected_count="$(count_entries "$TMP/all")"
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
