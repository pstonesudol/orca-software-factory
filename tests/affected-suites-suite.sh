#!/bin/bash
# shellcheck disable=SC2034
# tests/affected-suites-suite.sh [REPO_DIR]
# Tests scripts/affected-suites.sh in temporary git repositories: changed scripts,
# new and deleted suites, renamed scripts, uncommitted and untracked files, docs-only
# changes, merge-base selection across commits, the 12 suite limit with wrapper and
# shared-lib grouping, unreadable bases, the stderr summary and unmatched files, and that
# no suite is ever executed.
set -eo pipefail
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-affected-suites.XXXXXX")
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
PLANNER="$D/scripts/affected-suites.sh"
SELF="$D/tests/affected-suites-suite.sh"
OUT="$T/out"
ERR="$T/err"
RC=0

new_repo() { # NAME
  R="$T/$1"
  mkdir -p "$R/scripts" "$R/bin" "$R/tests" "$R/docs" "$R/setup"
  cp "$PLANNER" "$R/scripts/affected-suites.sh"
  git -C "$R" init -q -b main
  git -C "$R" config user.email test@example.invalid
  git -C "$R" config user.name test
}

commit_all() { # REPO MSG
  local r="$1" msg="$2"
  git -C "$r" add -A
  git -C "$r" commit -q -m "$msg"
}

run_affected() { # REPO [BASE]
  local r="$1"
  if [ -n "${2-}" ]; then
    if bash "$r/scripts/affected-suites.sh" --base "$2" > "$OUT" 2> "$ERR"; then
      RC=0
    else
      RC=$?
    fi
  else
    if bash "$r/scripts/affected-suites.sh" > "$OUT" 2> "$ERR"; then
      RC=0
    else
      RC=$?
    fi
  fi
}

echo "--- a changed script selects its matching suite and the suites that name it"
new_repo changed-script
printf '#!/bin/bash\necho one\n' > "$R/bin/foo.sh"
printf '#!/bin/bash\n# plain suite\n' > "$R/tests/foo-suite.sh"
printf '#!/bin/bash\n# covers bin/foo.sh\n' > "$R/tests/text-suite.sh"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '#!/bin/bash\necho two\n' > "$R/bin/foo.sh"
commit_all "$R" touch-foo
run_affected "$R" main
printf '%s\n' tests/foo-suite.sh tests/text-suite.sh > "$T/expected"
ok "changed script: exit 0" '[ "$RC" = 0 ]'
ok "changed script: selects tests/<name>-suite.sh and the suite naming the file" 'diff -u "$T/expected" "$OUT" >/dev/null'

echo "--- the default base is origin/main"
new_repo default-base
printf '#!/bin/bash\necho one\n' > "$R/bin/foo.sh"
printf '#!/bin/bash\n# plain suite\n' > "$R/tests/foo-suite.sh"
commit_all "$R" base
git -C "$R" update-ref refs/remotes/origin/main refs/heads/main
git -C "$R" checkout -q -b feature
printf '#!/bin/bash\necho two\n' > "$R/bin/foo.sh"
commit_all "$R" touch-foo
run_affected "$R"
printf '%s\n' tests/foo-suite.sh > "$T/expected"
ok "default base: exit 0" '[ "$RC" = 0 ]'
ok "default base: compares with origin/main" 'diff -u "$T/expected" "$OUT" >/dev/null'

echo "--- a new suite file is selected"
new_repo new-suite
printf '# base\n' > "$R/README.md"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '#!/bin/bash\n# new suite\n' > "$R/tests/new-suite.sh"
commit_all "$R" add-suite
run_affected "$R" main
printf '%s\n' tests/new-suite.sh > "$T/expected"
ok "new suite: exit 0" '[ "$RC" = 0 ]'
ok "new suite: prints the new suite path" 'diff -u "$T/expected" "$OUT" >/dev/null'

echo "--- a deleted suite is not printed"
new_repo deleted-suite
printf '#!/bin/bash\n# plain\n' > "$R/tests/gone-suite.sh"
printf '#!/bin/bash\n# other\n' > "$R/tests/other-suite.sh"
commit_all "$R" base
git -C "$R" checkout -q -b feature
git -C "$R" rm -q tests/gone-suite.sh
commit_all "$R" drop-suite
run_affected "$R" main
: > "$T/expected"
ok "deleted suite: exit 0" '[ "$RC" = 0 ]'
ok "deleted suite: prints nothing on stdout" 'diff -u "$T/expected" "$OUT" >/dev/null'
ok "deleted suite: path is not printed" '! grep -q "gone-suite.sh" "$OUT"'

echo "--- a renamed script selects the suites matching both names"
new_repo renamed-script
printf '#!/bin/bash\necho old\n' > "$R/bin/old.sh"
printf '#!/bin/bash\n# plain old\n' > "$R/tests/old-suite.sh"
printf '#!/bin/bash\n# plain new\n' > "$R/tests/new-suite.sh"
commit_all "$R" base
git -C "$R" checkout -q -b feature
git -C "$R" mv bin/old.sh bin/new.sh
commit_all "$R" rename
run_affected "$R" main
printf '%s\n' tests/new-suite.sh tests/old-suite.sh > "$T/expected"
ok "renamed script: exit 0" '[ "$RC" = 0 ]'
ok "renamed script: both old and new name suites are printed" 'diff -u "$T/expected" "$OUT" >/dev/null'

echo "--- uncommitted and untracked files are selected"
new_repo uncommitted
printf '#!/bin/bash\necho one\n' > "$R/bin/tracked.sh"
printf '#!/bin/bash\n# plain tracked\n' > "$R/tests/tracked-suite.sh"
printf '#!/bin/bash\n# plain untracked\n' > "$R/tests/untracked-suite.sh"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '#!/bin/bash\necho two\n' > "$R/bin/tracked.sh"
printf '#!/bin/bash\necho new\n' > "$R/bin/untracked.sh"
run_affected "$R" main
printf '%s\n' tests/tracked-suite.sh tests/untracked-suite.sh > "$T/expected"
ok "uncommitted and untracked: exit 0" '[ "$RC" = 0 ]'
ok "uncommitted and untracked: both suites are selected" 'diff -u "$T/expected" "$OUT" >/dev/null'

echo "--- the root FACTORY_PLAN.md is not a changed file but other untracked files count"
new_repo factory-plan-root
printf '#!/bin/bash\n# plain foo\n' > "$R/tests/foo-suite.sh"
printf '#!/bin/bash\n# names FACTORY_PLAN.md\n' > "$R/tests/plan-suite.sh"
printf '# readme\n' > "$R/README.md"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '# plan\n' > "$R/FACTORY_PLAN.md"
printf '#!/bin/bash\necho new\n' > "$R/bin/foo.sh"
run_affected "$R" main
printf '%s\n' tests/foo-suite.sh > "$T/expected"
ok "root FACTORY_PLAN.md: exit 0" '[ "$RC" = 0 ]'
ok "root FACTORY_PLAN.md: not selected while another untracked file still is" 'diff -u "$T/expected" "$OUT" >/dev/null'
ok "root FACTORY_PLAN.md: suite naming it is not selected" '! grep -q "plan-suite.sh" "$OUT"'
ok "root FACTORY_PLAN.md: not listed on stderr" '! grep -q "FACTORY_PLAN.md" "$ERR"'

echo "--- a subfolder FACTORY_PLAN.md still counts as a changed file"
new_repo factory-plan-subfolder
printf '#!/bin/bash\n# names FACTORY_PLAN.md\n' > "$R/tests/plan-suite.sh"
printf '# readme\n' > "$R/README.md"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '# sub plan\n' > "$R/docs/FACTORY_PLAN.md"
run_affected "$R" main
printf '%s\n' tests/plan-suite.sh > "$T/expected"
ok "subfolder FACTORY_PLAN.md: exit 0" '[ "$RC" = 0 ]'
ok "subfolder FACTORY_PLAN.md: suite naming it is selected" 'diff -u "$T/expected" "$OUT" >/dev/null'
ok "subfolder FACTORY_PLAN.md: not listed as unmatched" '! grep -q "no suite names docs/FACTORY_PLAN.md" "$ERR"'

echo "--- a docs-only change prints nothing and exits 0"
new_repo docs-only
printf '# notes\n' > "$R/docs/readme.md"
printf '#!/bin/bash\n# plain\n' > "$R/tests/plain-suite.sh"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '# guide\n' > "$R/docs/guide.md"
commit_all "$R" docs
run_affected "$R" main
: > "$T/expected"
ok "docs only: exit 0" '[ "$RC" = 0 ]'
ok "docs only: prints nothing on stdout" 'diff -u "$T/expected" "$OUT" >/dev/null'
ok "docs only: summary says none selected" 'grep -q "^affected-suites: selected 0 of 1 suites, 1 left to the pull request checks, limit not used$" "$ERR"'
ok "docs only: unmatched docs file is listed" 'grep -q "^affected-suites: no suite names docs/guide.md$" "$ERR"'

echo "--- two commits where only the first touches a script use the merge base"
new_repo two-commits
printf '#!/bin/bash\necho one\n' > "$R/bin/foo.sh"
printf '#!/bin/bash\n# plain\n' > "$R/tests/foo-suite.sh"
printf '# readme\n' > "$R/docs/readme.md"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '#!/bin/bash\necho two\n' > "$R/bin/foo.sh"
commit_all "$R" first-touches-script
printf '# changed\n' > "$R/docs/readme.md"
commit_all "$R" second-touches-docs
run_affected "$R" main
printf '%s\n' tests/foo-suite.sh > "$T/expected"
ok "two commits: exit 0" '[ "$RC" = 0 ]'
ok "two commits: suite from the first commit is still selected" 'diff -u "$T/expected" "$OUT" >/dev/null'

echo "--- more than 12 selected suites uses the limit"
new_repo over-limit
printf '# shared\n' > "$R/setup/shared.sh"
for n in 01 02 03 04 05 06 07 08 09 10 11 12 13; do
  printf '#!/bin/bash\n# covers setup/shared.sh\n' > "$R/tests/shared-$n-suite.sh"
done
printf '#!/bin/bash\n# plain changed\n' > "$R/tests/changed-suite.sh"
printf '#!/bin/bash\necho one\n' > "$R/bin/match.sh"
printf '#!/bin/bash\n# plain match\n' > "$R/tests/match-suite.sh"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '# shared changed\n' > "$R/setup/shared.sh"
printf '#!/bin/bash\n# changed suite\n' > "$R/tests/changed-suite.sh"
printf '#!/bin/bash\necho two\n' > "$R/bin/match.sh"
commit_all "$R" over-limit
run_affected "$R" main
printf '%s\n' tests/changed-suite.sh tests/match-suite.sh > "$T/expected"
ok "over limit: exit 0" '[ "$RC" = 0 ]'
ok "over limit: only changed or new and name matched suites are printed" 'diff -u "$T/expected" "$OUT" >/dev/null'
ok "over limit: rule 3 matches are dropped" '! grep -q "shared-" "$OUT"'
ok "over limit: summary counts, says the limit was used and reports dropped suites" 'grep -q "^affected-suites: selected 2 of 15 suites, 13 left to the pull request checks, limit used, 13 suites naming a changed file dropped$" "$ERR"'

echo "--- more than 12 text matches with no changed suite prints nothing and reports the dropped count"
new_repo over-limit-text-only
printf '# shared\n' > "$R/setup/shared-only.sh"
for n in 01 02 03 04 05 06 07 08 09 10 11 12 13; do
  printf '#!/bin/bash\n# covers setup/shared-only.sh\n' > "$R/tests/shared-only-$n-suite.sh"
done
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '# shared changed\n' > "$R/setup/shared-only.sh"
commit_all "$R" over-limit-text-only
run_affected "$R" main
: > "$T/expected"
ok "over limit text only: exit 0" '[ "$RC" = 0 ]'
ok "over limit text only: prints no suite" 'diff -u "$T/expected" "$OUT" >/dev/null'
ok "over limit text only: summary carries the dropped count" 'grep -q "^affected-suites: selected 0 of 13 suites, 13 left to the pull request checks, limit used, 13 suites naming a changed file dropped$" "$ERR"'

echo "--- a base that cannot be read fails with no stdout"
new_repo bad-base
printf '# readme\n' > "$R/README.md"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '# changed\n' > "$R/README.md"
commit_all "$R" change
run_affected "$R" no-such-ref
ok "bad base: exit 1" '[ "$RC" = 1 ]'
ok "bad base: stdout is empty" '[ ! -s "$OUT" ]'
ok "bad base: message on stderr names the ref" 'grep -q "^affected-suites: cannot compare with no-such-ref" "$ERR"'

echo "--- unknown options are rejected"
if bash "$PLANNER" --bogus > "$OUT" 2> "$ERR"; then
  RC=0
else
  RC=$?
fi
ok "unknown option: exit 1" '[ "$RC" = 1 ]'
ok "unknown option: stdout is empty" '[ ! -s "$OUT" ]'
ok "unknown option: message on stderr" 'grep -q "^affected-suites: unknown option: --bogus$" "$ERR"'

echo "--- stderr summary shape and the no suite names line"
new_repo summary
printf '#!/bin/bash\necho one\n' > "$R/bin/foo.sh"
printf '#!/bin/bash\n# covers bin/foo.sh\n' > "$R/tests/foo-suite.sh"
printf '# notes\n' > "$R/docs/notes.md"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '#!/bin/bash\necho two\n' > "$R/bin/foo.sh"
printf '# changed notes\n' > "$R/docs/notes.md"
commit_all "$R" change
run_affected "$R" main
printf '%s\n' tests/foo-suite.sh > "$T/expected"
ok "summary: exit 0" '[ "$RC" = 0 ]'
ok "summary: selected suite is printed" 'diff -u "$T/expected" "$OUT" >/dev/null'
ok "summary: exactly one summary line with the expected shape" '[ "$(grep -c "^affected-suites: selected " "$ERR")" = 1 ] && grep -q "^affected-suites: selected 1 of 1 suites, 0 left to the pull request checks, limit not used$" "$ERR"'
ok "summary: lists the changed file that no suite names" 'grep -q "^affected-suites: no suite names docs/notes.md$" "$ERR"'
ok "summary: does not list a named changed file as unnamed" '! grep -q "no suite names bin/foo.sh" "$ERR"'

echo "--- non-ASCII file names are read unquoted and match suites"
new_repo non-ascii
cafe="$(printf 'caf\303\251')"
printf '#!/bin/bash\n# covers docs/%s.md\n' "$cafe" > "$R/tests/cafe-doc-suite.sh"
printf '#!/bin/bash\n# covers bin/%s.sh\n' "$cafe" > "$R/tests/$cafe-suite.sh"
printf '# base\n' > "$R/docs/readme.md"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '# changed\n' > "$R/docs/$cafe.md"
commit_all "$R" change-doc
printf '#!/bin/bash\necho new\n' > "$R/bin/$cafe.sh"
run_affected "$R" main
printf 'tests/cafe-doc-suite.sh\ntests/%s-suite.sh\n' "$cafe" > "$T/expected"
ok "non-ASCII: exit 0" '[ "$RC" = 0 ]'
ok "non-ASCII: committed and untracked names match their suites" 'diff -u "$T/expected" "$OUT" >/dev/null'
ok "non-ASCII: summary selects both suites and lists no unmatched file" 'grep -q "^affected-suites: selected 2 of 2 suites, 0 left to the pull request checks, limit not used$" "$ERR" && ! grep -q "^affected-suites: no suite names" "$ERR"'

echo "--- stdout holds only paths and no fixture suite runs"
new_repo no-exec
printf '#!/bin/bash\necho one\n' > "$R/bin/marker.sh"
printf '#!/bin/bash\ntouch "%s"\n' "$T/marker-ran" > "$R/tests/marker-suite.sh"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '#!/bin/bash\necho two\n' > "$R/bin/marker.sh"
commit_all "$R" change
run_affected "$R" main
printf '%s\n' tests/marker-suite.sh > "$T/expected"
ok "no exec: exit 0" '[ "$RC" = 0 ]'
ok "no exec: stdout is exactly the selected suite path" 'diff -u "$T/expected" "$OUT" >/dev/null'
ok "no exec: no fixture suite was executed" '[ ! -e "$T/marker-ran" ]'
only_paths=1
while IFS= read -r line; do
  [ -n "$line" ] || continue
  case "$line" in
    tests/*-suite.sh) ;;
    *) only_paths=0 ;;
  esac
  [ -f "$R/$line" ] || only_paths=0
done < "$OUT"
ok "no exec: every stdout line is an existing repo-relative suite path" '[ "$only_paths" = 1 ]'

echo "--- a changed script expands its wrapper to parts and never prints the wrapper"
new_repo wrapper-script
printf '#!/bin/bash\n# suite-parts: merge-a-suite.sh merge-b-suite.sh\n' > "$R/tests/merge-suite.sh"
printf '#!/bin/bash\n# part a\n' > "$R/tests/merge-a-suite.sh"
printf '#!/bin/bash\n# part b\n' > "$R/tests/merge-b-suite.sh"
printf '#!/bin/bash\n# other\n' > "$R/tests/other-suite.sh"
printf '#!/bin/bash\necho one\n' > "$R/bin/merge.sh"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '#!/bin/bash\necho two\n' > "$R/bin/merge.sh"
commit_all "$R" change-merge
run_affected "$R" main
printf '%s\n' tests/merge-a-suite.sh tests/merge-b-suite.sh > "$T/expected"
ok "changed script expands wrapper: exit 0" '[ "$RC" = 0 ]'
ok "changed script expands wrapper: only its parts are printed" 'diff -u "$T/expected" "$OUT" >/dev/null'
ok "changed script expands wrapper: the wrapper is not printed" '! grep -q "^tests/merge-suite.sh$" "$OUT"'
ok "changed script expands wrapper: summary total leaves wrappers out" 'grep -q "^affected-suites: selected 2 of 3 suites, 1 left to the pull request checks, limit not used$" "$ERR"'

echo "--- one changed part selects only that part"
new_repo changed-part
printf '#!/bin/bash\n# suite-parts: merge-a-suite.sh merge-b-suite.sh\n' > "$R/tests/merge-suite.sh"
printf '#!/bin/bash\n# part a\n' > "$R/tests/merge-a-suite.sh"
printf '#!/bin/bash\n# part b\n' > "$R/tests/merge-b-suite.sh"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '#!/bin/bash\n# part a changed\n' > "$R/tests/merge-a-suite.sh"
commit_all "$R" change-part
run_affected "$R" main
printf '%s\n' tests/merge-a-suite.sh > "$T/expected"
ok "changed part: exit 0" '[ "$RC" = 0 ]'
ok "changed part: only that part is selected" 'diff -u "$T/expected" "$OUT" >/dev/null'
ok "changed part: the wrapper naming both parts is never selected" '! grep -q "merge-suite.sh" "$OUT"'

echo "--- a changed wrapper expands to all its parts"
new_repo changed-wrapper
printf '#!/bin/bash\n# tests/remediate-suite.sh [REPO_DIR]\n# suite-parts: rem-a-suite.sh rem-b-suite.sh\nexec bash "$(dirname "$0")/run-parts.sh" "$0" "$@"\n' > "$R/tests/remediate-suite.sh"
printf '#!/bin/bash\n# a\n' > "$R/tests/rem-a-suite.sh"
printf '#!/bin/bash\n# b\n' > "$R/tests/rem-b-suite.sh"
printf '#!/bin/bash\n# c\n' > "$R/tests/rem-c-suite.sh"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '#!/bin/bash\n# tests/remediate-suite.sh [REPO_DIR]\n# suite-parts: rem-a-suite.sh rem-b-suite.sh\nexec bash run-parts.sh\n' > "$R/tests/remediate-suite.sh"
commit_all "$R" change-wrapper
run_affected "$R" main
printf '%s\n' tests/rem-a-suite.sh tests/rem-b-suite.sh > "$T/expected"
ok "changed wrapper: exit 0" '[ "$RC" = 0 ]'
ok "changed wrapper: all its parts are printed and the wrapper is not" 'diff -u "$T/expected" "$OUT" >/dev/null'
ok "changed wrapper: summary total leaves wrappers out" 'grep -q "^affected-suites: selected 2 of 3 suites, 1 left to the pull request checks, limit not used$" "$ERR"'

echo "--- a changed lib selects every suite that sources it, also above the limit"
new_repo changed-lib
: > "$R/tests/merge-lib.sh"
parts=""
for n in 01 02 03 04 05 06 07 08 09 10 11 12 13; do
  printf '#!/bin/bash\n. "$(dirname "$0")/merge-lib.sh"\n' > "$R/tests/merge-lib-$n-suite.sh"
  parts="$parts merge-lib-$n-suite.sh"
done
printf '#!/bin/bash\n# suite-parts:%s\n' "$parts" > "$R/tests/merge-suite.sh"
printf '#!/bin/bash\n# other\n' > "$R/tests/other-suite.sh"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '# changed lib\n' > "$R/tests/merge-lib.sh"
commit_all "$R" change-lib
run_affected "$R" main
( cd "$R" && printf '%s\n' tests/merge-lib-*-suite.sh | sort ) > "$T/expected"
ok "changed lib: exit 0" '[ "$RC" = 0 ]'
ok "changed lib: every suite that sources it is printed, all 13 paths above 12" 'diff -u "$T/expected" "$OUT" >/dev/null'
ok "changed lib: the wrapper is not printed" '! grep -q "^tests/merge-suite.sh$" "$OUT"'
ok "changed lib: parts of one wrapper count as one entry so the limit is not used" 'grep -q "^affected-suites: selected 13 of 14 suites, 1 left to the pull request checks, limit not used$" "$ERR"'

echo "--- a file named only in a lib selects the suites that source the lib"
new_repo lib-text
printf '#!/bin/bash\n# shared lib for bin/helper-tool.sh\n' > "$R/tests/merge-lib.sh"
printf '#!/bin/bash\n. "$(dirname "$0")/merge-lib.sh"\n' > "$R/tests/merge-a-suite.sh"
printf '#!/bin/bash\n. "$(dirname "$0")/merge-lib.sh"\n' > "$R/tests/merge-b-suite.sh"
printf '#!/bin/bash\n# unrelated\n' > "$R/tests/other-suite.sh"
printf '#!/bin/bash\n# suite-parts: merge-a-suite.sh merge-b-suite.sh\n' > "$R/tests/merge-suite.sh"
printf '#!/bin/bash\necho one\n' > "$R/bin/helper-tool.sh"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '#!/bin/bash\necho two\n' > "$R/bin/helper-tool.sh"
commit_all "$R" change-helper
run_affected "$R" main
printf '%s\n' tests/merge-a-suite.sh tests/merge-b-suite.sh > "$T/expected"
ok "file named only in a lib: exit 0" '[ "$RC" = 0 ]'
ok "file named only in a lib: suites sourcing the lib are selected" 'diff -u "$T/expected" "$OUT" >/dev/null'
ok "file named only in a lib: the wrapper is not selected by its part list" '! grep -q "^tests/merge-suite.sh$" "$OUT"'

echo "--- suites pulled in through one shared lib count as one entry toward the 12 suite limit"
new_repo unwrapped-lib-group
printf '#!/bin/bash\n# shared lib for bin/lib-tool.sh\n' > "$R/tests/tool-lib.sh"
for n in 01 02 03 04 05 06 07 08 09 10; do
  printf '#!/bin/bash\n. "$(dirname "$0")/tool-lib.sh"\n' > "$R/tests/tool-$n-suite.sh"
done
for n in 01 02; do
  printf '#!/bin/bash\n# covers bin/lib-tool.sh\n' > "$R/tests/direct-$n-suite.sh"
done
printf '#!/bin/bash\n# plain\n' > "$R/tests/unrelated-suite.sh"
printf '#!/bin/bash\necho one\n' > "$R/bin/lib-tool.sh"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '#!/bin/bash\necho two\n' > "$R/bin/lib-tool.sh"
commit_all "$R" touch-lib-tool
run_affected "$R" main
( cd "$R" && printf '%s\n' tests/tool-*-suite.sh tests/direct-*-suite.sh | sort ) > "$T/expected"
ok "unwrapped lib group: exit 0" '[ "$RC" = 0 ]'
ok "unwrapped lib group: every suite pulled in through the shared lib and every direct match is printed" 'diff -u "$T/expected" "$OUT" >/dev/null'
ok "unwrapped lib group: 12 paths as 3 entries keep every text match" 'grep -q "^affected-suites: selected 12 of 13 suites, 1 left to the pull request checks, limit not used$" "$ERR"'

echo "--- parts of one wrapper count as one entry toward the 12 suite limit"
new_repo wrapper-parts-under-limit
parts=""
for n in 01 02 03 04 05 06 07 08 09 10; do
  printf '#!/bin/bash\n# covers bin/shared-tool.sh\n' > "$R/tests/rem-$n-suite.sh"
  parts="$parts rem-$n-suite.sh"
done
printf '#!/bin/bash\n# suite-parts:%s\n' "$parts" > "$R/tests/remediate-suite.sh"
for n in 01 02 03; do
  printf '#!/bin/bash\n# covers bin/shared-tool.sh\n' > "$R/tests/other-$n-suite.sh"
done
printf '#!/bin/bash\n# plain\n' > "$R/tests/unrelated-suite.sh"
printf '#!/bin/bash\necho one\n' > "$R/bin/shared-tool.sh"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '#!/bin/bash\necho two\n' > "$R/bin/shared-tool.sh"
commit_all "$R" touch-shared
run_affected "$R" main
( cd "$R" && printf '%s\n' tests/rem-*-suite.sh tests/other-*-suite.sh | sort ) > "$T/expected"
ok "wrapper parts under limit: exit 0" '[ "$RC" = 0 ]'
ok "wrapper parts under limit: every matching part and other suite is printed" 'diff -u "$T/expected" "$OUT" >/dev/null'
ok "wrapper parts under limit: the wrapper is not printed" '! grep -q "^tests/remediate-suite.sh$" "$OUT"'
ok "wrapper parts under limit: 13 paths as 4 entries keep every text match" 'grep -q "^affected-suites: selected 13 of 14 suites, 1 left to the pull request checks, limit not used$" "$ERR"'

echo "--- a wrapper's parts still count as one entry when other suites exceed the limit"
new_repo wrapper-parts-over-limit
parts=""
for n in 01 02; do
  printf '#!/bin/bash\n# covers bin/shared-limit.sh\n' > "$R/tests/rem-$n-suite.sh"
  parts="$parts rem-$n-suite.sh"
done
printf '#!/bin/bash\n# suite-parts:%s\n' "$parts" > "$R/tests/remediate-suite.sh"
for n in 01 02 03 04 05 06 07 08 09 10 11 12; do
  printf '#!/bin/bash\n# covers bin/shared-limit.sh\n' > "$R/tests/other-$n-suite.sh"
done
printf '#!/bin/bash\necho one\n' > "$R/bin/shared-limit.sh"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '#!/bin/bash\necho two\n' > "$R/bin/shared-limit.sh"
commit_all "$R" touch-shared-limit
run_affected "$R" main
: > "$T/expected"
ok "wrapper parts over limit: exit 0" '[ "$RC" = 0 ]'
ok "wrapper parts over limit: no text match is printed" 'diff -u "$T/expected" "$OUT" >/dev/null'
ok "wrapper parts over limit: 13 entries from 14 paths use the limit and count dropped paths" 'grep -q "^affected-suites: selected 0 of 14 suites, 14 left to the pull request checks, limit used, 14 suites naming a changed file dropped$" "$ERR"'

echo "--- a wrapper naming more than 12 parts prints every part"
new_repo big-wrapper
parts=""
for n in 01 02 03 04 05 06 07 08 09 10 11 12 13; do
  printf '#!/bin/bash\n# part %s\n' "$n" > "$R/tests/rem-$n-suite.sh"
  parts="$parts rem-$n-suite.sh"
done
printf '#!/bin/bash\n# suite-parts:%s\n' "$parts" > "$R/tests/remediate-suite.sh"
printf '#!/bin/bash\necho one\n' > "$R/bin/remediate.sh"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '#!/bin/bash\necho two\n' > "$R/bin/remediate.sh"
commit_all "$R" change-remediate
run_affected "$R" main
( cd "$R" && printf '%s\n' tests/rem-*-suite.sh | sort ) > "$T/expected"
ok "big wrapper: exit 0" '[ "$RC" = 0 ]'
ok "big wrapper: every part is printed above the 12 suite limit" 'diff -u "$T/expected" "$OUT" >/dev/null'
ok "big wrapper: the wrapper is not printed" '! grep -q "^tests/remediate-suite.sh$" "$OUT"'

echo "--- the new script and suite contain no em dash or en dash"
has_long_dash=0
if LC_ALL=C grep -q $'\342\200\224' "$PLANNER" "$SELF" || LC_ALL=C grep -q $'\342\200\223' "$PLANNER" "$SELF"; then
  has_long_dash=1
fi
ok "no em or en dash in scripts/affected-suites.sh or tests/affected-suites-suite.sh" '[ "$has_long_dash" = 0 ]'

echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
