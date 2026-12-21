#!/bin/bash
# tests/changelog-suite.sh [REPO_DIR]
# Tests scripts/changelog.sh: validation, no entries, several entries, stable ordering,
# malformed entries, --dry-run, check, --version, an unreadable target, and a git merge proof
# that per-ticket entry files avoid the conflicts of editing CHANGELOG.md directly.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-changelog-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
SCRIPT="$D/scripts/changelog.sh"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

base_changelog() {
  cat <<'EOF'
# Changelog

All notable changes to this project are documented in this file.

## [Unreleased]

### Added

- existing bullet one.
- existing bullet two.

[Unreleased]: https://github.com/example/project/commits/main
EOF
}

echo "--- no entries"
R="$T/no-entries"; mkdir -p "$R/changelog.d"
base_changelog > "$R/CHANGELOG.md"; cp "$R/CHANGELOG.md" "$R/before"
printf '%s\n' '# entry readme' > "$R/changelog.d/README.md"
printf '%s\n' 'ignored notes' > "$R/changelog.d/notes.txt"
"$SCRIPT" build --root "$R" > "$R/out" 2> "$R/err"; rc=$?
ok "no entries: build exits 0" "[ $rc = 0 ]"
ok "no entries: prints no changelog entries" "grep -q 'no changelog entries' '$R/out'"
ok "no entries: CHANGELOG.md is byte identical" "cmp -s '$R/CHANGELOG.md' '$R/before'"
ok "no entries: README.md is kept" "[ -f '$R/changelog.d/README.md' ]"

echo "--- several entries across sections"
R="$T/several"; mkdir -p "$R/changelog.d"
base_changelog > "$R/CHANGELOG.md"
printf '%s\n' '# entry readme' > "$R/changelog.d/README.md"
printf '%s\n' '### Added' '' '- new added bullet.' '  continuation line.' > "$R/changelog.d/DEV-12.md"
printf '%s\n' '### Fixed' '' '- new fixed bullet.' '' '### Added' '' '- extra added bullet.' > "$R/changelog.d/DEV-13.md"
printf '%s\n' '### Security' '' '- new security bullet.' > "$R/changelog.d/DEV-14.md"
"$SCRIPT" build --root "$R" > "$R/out" 2> "$R/err"; rc=$?
ok "several entries: build exits 0" "[ $rc = 0 ]"
ok "several entries: existing Added bullets are kept" "grep -qx -- '- existing bullet one.' '$R/CHANGELOG.md' && grep -qx -- '- existing bullet two.' '$R/CHANGELOG.md'"
ok "several entries: existing bullets stay above new Added bullets" "[ \$(grep -n -- '^- existing bullet two.\$' '$R/CHANGELOG.md' | cut -d: -f1) -lt \$(grep -n -- '^- new added bullet.\$' '$R/CHANGELOG.md' | cut -d: -f1) ]"
ok "several entries: Added entries keep ticket order" "[ \$(grep -n -- '^- new added bullet.\$' '$R/CHANGELOG.md' | cut -d: -f1) -lt \$(grep -n -- '^- extra added bullet.\$' '$R/CHANGELOG.md' | cut -d: -f1) ]"
ok "several entries: continuation line is kept" "grep -qx -- '  continuation line.' '$R/CHANGELOG.md'"
ok "several entries: sections are in canonical order Added, Fixed, Security" "[ \$(grep -n '^### Added\$' '$R/CHANGELOG.md' | head -1 | cut -d: -f1) -lt \$(grep -n '^### Fixed\$' '$R/CHANGELOG.md' | cut -d: -f1) ] && [ \$(grep -n '^### Fixed\$' '$R/CHANGELOG.md' | cut -d: -f1) -lt \$(grep -n '^### Security\$' '$R/CHANGELOG.md' | cut -d: -f1) ]"
ok "several entries: Fixed and Security bullets are present" "grep -qx -- '- new fixed bullet.' '$R/CHANGELOG.md' && grep -qx -- '- new security bullet.' '$R/CHANGELOG.md'"
ok "several entries: file header and trailing link line survive" "grep -qx '# Changelog' '$R/CHANGELOG.md' && grep -qx 'All notable changes to this project are documented in this file.' '$R/CHANGELOG.md' && [ \"\$(tail -n 1 '$R/CHANGELOG.md')\" = '[Unreleased]: https://github.com/example/project/commits/main' ]"
ok "several entries: used entry files are removed" "[ ! -e '$R/changelog.d/DEV-12.md' ] && [ ! -e '$R/changelog.d/DEV-13.md' ] && [ ! -e '$R/changelog.d/DEV-14.md' ]"
ok "several entries: README.md is kept" "[ -f '$R/changelog.d/README.md' ]"

echo "--- internal blank lines are preserved"
R="$T/blank-lines"; mkdir -p "$R/changelog.d"
base_changelog > "$R/CHANGELOG.md"
printf '%s\n' \
  '### Added' \
  '' \
  '- formatted bullet.' \
  '' \
  '  continuation paragraph.' \
  '' \
  '      indented code line.' \
  '' > "$R/changelog.d/DEV-30.md"
"$SCRIPT" build --root "$R" > "$R/out" 2> "$R/err"; rc=$?
ok "blank lines: build exits 0" "[ $rc = 0 ]"
ok "blank lines: internal blank lines stay between bullet, paragraph and code block" "awk '/^- formatted bullet\.\$/{b=NR} /^  continuation paragraph\.\$/{c=NR} /^      indented code line\.\$/{d=NR} END{exit !(b && c==b+2 && d==c+2)}' '$R/CHANGELOG.md'"
ok "blank lines: used entry file is removed" "[ ! -e '$R/changelog.d/DEV-30.md' ]"

echo "--- stable order across entries and repeated builds"
R="$T/order1"; R2="$T/order2"; mkdir -p "$R/changelog.d" "$R2/changelog.d"
base_changelog > "$R/CHANGELOG.md"; base_changelog > "$R2/CHANGELOG.md"
for dir in "$R" "$R2"; do
  printf '%s\n' '### Added' '' '- ticket 7' > "$dir/changelog.d/DEV-7.md"
  printf '%s\n' '### Added' '' '- ticket 99' > "$dir/changelog.d/DEV-99.md"
  printf '%s\n' '### Added' '' '- ticket 100' > "$dir/changelog.d/DEV-100.md"
done
"$SCRIPT" build --root "$R" > "$R/out" 2>&1; rc1=$?
"$SCRIPT" build --root "$R2" > "$R2/out" 2>&1; rc2=$?
ok "stable order: both builds exit 0" "[ $rc1 = 0 ] && [ $rc2 = 0 ]"
ok "stable order: DEV-7 then DEV-99 then DEV-100" "[ \$(grep -n -- '^- ticket 7\$' '$R/CHANGELOG.md' | cut -d: -f1) -lt \$(grep -n -- '^- ticket 99\$' '$R/CHANGELOG.md' | cut -d: -f1) ] && [ \$(grep -n -- '^- ticket 99\$' '$R/CHANGELOG.md' | cut -d: -f1) -lt \$(grep -n -- '^- ticket 100\$' '$R/CHANGELOG.md' | cut -d: -f1) ]"
ok "stable order: two fresh runs produce an identical CHANGELOG.md" "cmp -s '$R/CHANGELOG.md' '$R2/CHANGELOG.md'"
cp "$R/CHANGELOG.md" "$R/after-first"
"$SCRIPT" build --root "$R" > "$R/out2" 2>&1; rc3=$?
ok "stable order: a second run over the same fixture exits 0 and changes nothing" "[ $rc3 = 0 ] && cmp -s '$R/CHANGELOG.md' '$R/after-first'"

echo "--- malformed entries"
malformed_case() {
  local name="$1" file="$2" body="$3" R="$T/malformed-$1" rc=0
  mkdir -p "$R/changelog.d"
  base_changelog > "$R/CHANGELOG.md"; cp "$R/CHANGELOG.md" "$R/before"
  printf '%s' "$body" > "$R/changelog.d/$file"
  "$SCRIPT" build --root "$R" > "$R/out" 2> "$R/err" || rc=$?
  ok "$name: exits 1" "[ $rc = 1 ]"
  ok "$name: error message names $file" "grep -q '$file' '$R/err'"
  ok "$name: CHANGELOG.md is unchanged" "cmp -s '$R/CHANGELOG.md' '$R/before'"
  ok "$name: entry file is kept" "[ -f '$R/changelog.d/$file' ]"
}
malformed_case "unknown section" "DEV-20.md" $'### Unknown\n\n- bullet\n'
malformed_case "no heading" "DEV-21.md" $'- bullet without heading\n'
malformed_case "heading with no bullet" "DEV-22.md" $'### Added\n\n- bullet\n\n### Fixed\n\n'
malformed_case "empty file" "DEV-23.md" ''
malformed_case "badly named file" "notaticket.md" $'### Added\n\n- bullet\n'

echo "--- dry run"
R="$T/dry-run"; mkdir -p "$R/changelog.d"
base_changelog > "$R/CHANGELOG.md"; cp "$R/CHANGELOG.md" "$R/before"
printf '%s\n' '### Added' '' '- dry run added bullet.' > "$R/changelog.d/DEV-50.md"
printf '%s\n' '### Fixed' '' '- dry run fixed bullet.' > "$R/changelog.d/DEV-51.md"
"$SCRIPT" build --dry-run --root "$R" > "$R/out" 2> "$R/err"; rc=$?
ok "dry run: exits 0" "[ $rc = 0 ]"
ok "dry run: prints a unified diff on stdout" "grep -q '^--- ' '$R/out' && grep -q '^+++ ' '$R/out' && grep -q '^+- dry run added bullet.\$' '$R/out' && grep -q '^+### Fixed\$' '$R/out'"
ok "dry run: lists the files it would remove" "grep -q 'would remove: changelog.d/DEV-50.md' '$R/out' && grep -q 'would remove: changelog.d/DEV-51.md' '$R/out'"
ok "dry run: CHANGELOG.md is byte identical" "cmp -s '$R/CHANGELOG.md' '$R/before'"
ok "dry run: entry files are still present" "[ -f '$R/changelog.d/DEV-50.md' ] && [ -f '$R/changelog.d/DEV-51.md' ]"
ok "dry run: no temporary files remain in the repository" "[ -z \"\$(find '$R' -maxdepth 1 -name '.CHANGELOG.md.*')\" ]"

echo "--- check"
R="$T/check-ok"; mkdir -p "$R/changelog.d"
base_changelog > "$R/CHANGELOG.md"; cp "$R/CHANGELOG.md" "$R/before"
printf '%s\n' '### Added' '' '- checked bullet.' > "$R/changelog.d/DEV-60.md"
"$SCRIPT" check --root "$R" > "$R/out" 2> "$R/err"; rc=$?
ok "check: valid tree exits 0" "[ $rc = 0 ]"
ok "check: writes nothing" "cmp -s '$R/CHANGELOG.md' '$R/before' && [ -f '$R/changelog.d/DEV-60.md' ]"
R="$T/check-bad"; mkdir -p "$R/changelog.d"
base_changelog > "$R/CHANGELOG.md"; cp "$R/CHANGELOG.md" "$R/before"
printf '%s\n' '### Bogus' '' '- bullet.' > "$R/changelog.d/DEV-61.md"
"$SCRIPT" check --root "$R" > "$R/out" 2> "$R/err"; rc=$?
ok "check: malformed tree exits 1 and names the file" "[ $rc = 1 ] && grep -q 'DEV-61.md' '$R/err'"
ok "check: malformed tree writes nothing" "cmp -s '$R/CHANGELOG.md' '$R/before' && [ -f '$R/changelog.d/DEV-61.md' ]"

echo "--- release version"
R="$T/version"; mkdir -p "$R/changelog.d"
cat > "$R/CHANGELOG.md" <<'EOF'
# Changelog

All notable changes to this project are documented in this file.

## [Unreleased]

## [1.1.0] - 2026-01-01

### Added

- old release bullet.

[Unreleased]: https://github.com/example/project/compare/v1.1.0...HEAD
[1.1.0]: https://github.com/example/project/releases/tag/v1.1.0
EOF
printf '%s\n' '### Added' '' '- version added bullet.' > "$R/changelog.d/DEV-70.md"
printf '%s\n' '### Fixed' '' '- version fixed bullet.' > "$R/changelog.d/DEV-71.md"
today=$(date -u +%Y-%m-%d)
"$SCRIPT" build --version 1.2.0 --root "$R" > "$R/out" 2> "$R/err"; rc=$?
ok "version: build exits 0" "[ $rc = 0 ]"
ok "version: creates the dated 1.2.0 heading below Unreleased" "grep -qx \"## \[1.2.0\] - $today\" '$R/CHANGELOG.md' && [ \$(grep -n '^## \[Unreleased\]\$' '$R/CHANGELOG.md' | cut -d: -f1) -lt \$(grep -n '^## \[1.2.0\]' '$R/CHANGELOG.md' | cut -d: -f1) ] && [ \$(grep -n '^## \[1.2.0\]' '$R/CHANGELOG.md' | cut -d: -f1) -lt \$(grep -n '^## \[1.1.0\]' '$R/CHANGELOG.md' | cut -d: -f1) ]"
ok "version: the new section holds the combined entries" "awk '/^## \[1.2.0\]/{f=1} /^## \[1.1.0\]/{f=0} f && /^- version added bullet\.\$/{a=1} f && /^- version fixed bullet\.\$/{b=1} END{exit !(a && b)}' '$R/CHANGELOG.md'"
ok "version: Unreleased is left with no bullets or headings" "awk '/^## \[Unreleased\]/{f=1} /^## \[1.2.0\]/{f=0} f && (/^- / || /^### /){bad=1} END{exit bad}' '$R/CHANGELOG.md'"
ok "version: earlier release content and header are unchanged" "grep -qx '# Changelog' '$R/CHANGELOG.md' && grep -qx '## \[1.1.0\] - 2026-01-01' '$R/CHANGELOG.md' && grep -qx -- '- old release bullet.' '$R/CHANGELOG.md' && grep -qx '\[1.1.0\]: https://github.com/example/project/releases/tag/v1.1.0' '$R/CHANGELOG.md'"
ok "version: link reference lines are left in place" "grep -qx '\[Unreleased\]: https://github.com/example/project/compare/v1.1.0...HEAD' '$R/CHANGELOG.md' && grep -qx '\[1.1.0\]: https://github.com/example/project/releases/tag/v1.1.0' '$R/CHANGELOG.md'"
ok "version: used entry files are removed" "[ ! -e '$R/changelog.d/DEV-70.md' ] && [ ! -e '$R/changelog.d/DEV-71.md' ]"

echo "--- release version after an unversioned build"
R="$T/version-existing"; mkdir -p "$R/changelog.d"
cat > "$R/CHANGELOG.md" <<'EOF'
# Changelog

All notable changes to this project are documented in this file.

## [Unreleased]

## [1.1.0] - 2026-01-01

### Added

- old release bullet.

[Unreleased]: https://github.com/example/project/compare/v1.1.0...HEAD
[1.1.0]: https://github.com/example/project/releases/tag/v1.1.0
EOF
printf '%s\n' '### Added' '' '- collected bullet.' > "$R/changelog.d/DEV-72.md"
"$SCRIPT" build --root "$R" > "$R/out-unversioned" 2> "$R/err-unversioned"; rc_u=$?
ok "version existing: unversioned build collects the entry" "[ $rc_u = 0 ] && grep -qx -- '- collected bullet.' '$R/CHANGELOG.md' && [ ! -e '$R/changelog.d/DEV-72.md' ]"
today=$(date -u +%Y-%m-%d)
"$SCRIPT" build --version 1.2.0 --root "$R" > "$R/out" 2> "$R/err"; rc=$?
ok "version existing: build --version exits 0 with no entry files left" "[ $rc = 0 ]"
ok "version existing: creates the dated 1.2.0 heading below Unreleased" "grep -qx \"## \[1.2.0\] - $today\" '$R/CHANGELOG.md' && [ \$(grep -n '^## \[Unreleased\]\$' '$R/CHANGELOG.md' | cut -d: -f1) -lt \$(grep -n '^## \[1.2.0\]' '$R/CHANGELOG.md' | cut -d: -f1) ] && [ \$(grep -n '^## \[1.2.0\]' '$R/CHANGELOG.md' | cut -d: -f1) -lt \$(grep -n '^## \[1.1.0\]' '$R/CHANGELOG.md' | cut -d: -f1) ]"
ok "version existing: collected bullet moves under 1.2.0" "awk '/^## \[1.2.0\]/{f=1} /^## \[1.1.0\]/{f=0} f && /^- collected bullet\.\$/{a=1} END{exit !a}' '$R/CHANGELOG.md'"
ok "version existing: Unreleased is left with no bullets or headings" "awk '/^## \[Unreleased\]/{f=1} /^## \[1.2.0\]/{f=0} f && (/^- / || /^### /){bad=1} END{exit bad}' '$R/CHANGELOG.md'"
ok "version existing: earlier release content is unchanged" "grep -qx '## \[1.1.0\] - 2026-01-01' '$R/CHANGELOG.md' && grep -qx -- '- old release bullet.' '$R/CHANGELOG.md'"

echo "--- version with no entries and empty Unreleased is a no-op"
R="$T/version-empty"; mkdir -p "$R/changelog.d"
cat > "$R/CHANGELOG.md" <<'EOF'
# Changelog

All notable changes to this project are documented in this file.

## [Unreleased]

## [1.1.0] - 2026-01-01

### Added

- old release bullet.

[Unreleased]: https://github.com/example/project/compare/v1.1.0...HEAD
[1.1.0]: https://github.com/example/project/releases/tag/v1.1.0
EOF
cp "$R/CHANGELOG.md" "$R/before"
"$SCRIPT" build --version 1.2.0 --root "$R" > "$R/out" 2> "$R/err"; rc=$?
ok "version empty: exits 0" "[ $rc = 0 ]"
ok "version empty: prints no changelog entries" "grep -q 'no changelog entries' '$R/out'"
ok "version empty: CHANGELOG.md is byte identical" "cmp -s '$R/CHANGELOG.md' '$R/before'"

echo "--- unreadable target"
R="$T/no-target"; mkdir -p "$R/changelog.d"
printf '%s\n' '### Added' '' '- kept bullet.' > "$R/changelog.d/DEV-80.md"
"$SCRIPT" build --root "$R" > "$R/out" 2> "$R/err"; rc=$?
ok "unreadable target: exits 2 and reports the target" "[ $rc = 2 ] && grep -q 'CHANGELOG.md' '$R/err'"
ok "unreadable target: no entry file is deleted" "[ -f '$R/changelog.d/DEV-80.md' ]"

echo "--- merge proof: per-ticket files merge cleanly, direct CHANGELOG.md edits conflict"
R="$T/merge"; mkdir -p "$R"
git init -q -b main "$R" || exit 2
mkdir -p "$R/changelog.d"
base_changelog > "$R/CHANGELOG.md"
printf '%s\n' '# entry readme' > "$R/changelog.d/README.md"
git -C "$R" add -A || exit 2
git -C "$R" -c user.email=factory@example.com -c user.name="Software Factory" commit -qm "chore: initial changelog" || exit 2
git -C "$R" checkout -q -b a || exit 2
printf '%s\n' '### Added' '' '- entry from branch a.' > "$R/changelog.d/DEV-901.md"
git -C "$R" add changelog.d/DEV-901.md || exit 2
git -C "$R" -c user.email=factory@example.com -c user.name="Software Factory" commit -qm "feat: add DEV-901 entry" || exit 2
git -C "$R" checkout -q main || exit 2
git -C "$R" checkout -q -b b || exit 2
printf '%s\n' '### Added' '' '- entry from branch b.' > "$R/changelog.d/DEV-902.md"
git -C "$R" add changelog.d/DEV-902.md || exit 2
git -C "$R" -c user.email=factory@example.com -c user.name="Software Factory" commit -qm "feat: add DEV-902 entry" || exit 2
git -C "$R" checkout -q main || exit 2
rc_a=0; git -C "$R" -c user.email=factory@example.com -c user.name="Software Factory" merge -qm "Merge a" a || rc_a=$?
rc_b=0; git -C "$R" -c user.email=factory@example.com -c user.name="Software Factory" merge -qm "Merge b" b || rc_b=$?
ok "merge proof: both entry branches merge into main with exit 0" "[ $rc_a = 0 ] && [ $rc_b = 0 ]"
ok "merge proof: no unmerged paths remain" "[ -z \"\$(git -C '$R' ls-files -u)\" ]"
ok "merge proof: both entry files exist with their content" "grep -qx -- '- entry from branch a.' '$R/changelog.d/DEV-901.md' && grep -qx -- '- entry from branch b.' '$R/changelog.d/DEV-902.md'"
git -C "$R" checkout -q -b c || exit 2
printf '%s\n' '- direct changelog edit c' >> "$R/CHANGELOG.md"
git -C "$R" -c user.email=factory@example.com -c user.name="Software Factory" commit -qam "docs: edit changelog on c" || exit 2
git -C "$R" checkout -q main || exit 2
git -C "$R" checkout -q -b d || exit 2
printf '%s\n' '- direct changelog edit d' >> "$R/CHANGELOG.md"
git -C "$R" -c user.email=factory@example.com -c user.name="Software Factory" commit -qam "docs: edit changelog on d" || exit 2
git -C "$R" checkout -q main || exit 2
rc_c=0; git -C "$R" -c user.email=factory@example.com -c user.name="Software Factory" merge -qm "Merge c" c > "$R/merge-c.log" 2>&1 || rc_c=$?
rc_d=0; git -C "$R" -c user.email=factory@example.com -c user.name="Software Factory" merge -qm "Merge d" d > "$R/merge-d.log" 2>&1 || rc_d=$?
ok "merge control: the first direct CHANGELOG.md edit merges" "[ $rc_c = 0 ]"
ok "merge control: the second direct CHANGELOG.md edit conflicts" "[ $rc_d != 0 ] && [ -n \"\$(git -C '$R' ls-files -u)\" ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
