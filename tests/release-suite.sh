#!/bin/bash
# tests/release-suite.sh [REPO_DIR]
# Tests scripts/release-check.sh and scripts/release-archive.sh against throwaway git repositories,
# the tag-creation guard, the release workflow shape, and the SOURCE_COMMIT lookup in setup/doctor.sh.
# It uses fake HOME folders, stub gh/orca/docker, and temporary directories only; no network and no pushed tag.
set -u
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-release-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
CHECK="$D/scripts/release-check.sh"
ARCHIVE="$D/scripts/release-archive.sh"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

mkdir -p "$T/stub" "$T/checkout"
cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
[ "$1 $2" = "auth status" ] && exit 0
echo stub
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo stub
EOF
cat > "$T/stub/docker" <<'EOF'
#!/bin/bash
echo "Server Version: stub"
exit 0
EOF
chmod +x "$T/stub/gh" "$T/stub/orca" "$T/stub/docker"
export PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"

new_repo() { # DIR
  mkdir -p "$1" || exit 2
  git -C "$1" init -q -b main || exit 2
  git -C "$1" config user.email test@example.com || exit 2
  git -C "$1" config user.name Test || exit 2
}
commit_all() { # DIR MESSAGE
  git -C "$1" add -A && git -C "$1" commit -q -m "$2"
}
make_good_repo() { # DIR VERSION
  local d="$1" v="$2"
  new_repo "$d"
  printf '%s\n' "$v" > "$d/VERSION"
  cat > "$d/CHANGELOG.md" <<EOF
# Changelog

## [Unreleased]

### Added

- Unreleased note.

## [$v] - 2026-12-22

### Added

- Released $v item.

### Fixed

- A release fix.

[Unreleased]: https://github.com/example/project/commits/main
EOF
  commit_all "$d" "init" || exit 2
  git -C "$d" update-ref refs/remotes/origin/main HEAD || exit 2
}

echo "--- release-check.sh gates"
GOOD="$T/good"; make_good_repo "$GOOD" 0.1.0
"$CHECK" check --tag v0.1.0 --root "$GOOD" > "$T/good.out" 2>&1; rc=$?
ok "a good tag on a commit on main passes" "[ $rc = 0 ] && grep -q '^PASS  tag v0.1.0' '$T/good.out' && grep -q '^PASS  VERSION matches 0.1.0' '$T/good.out' && grep -q '^PASS  CHANGELOG.md has a non-empty section for 0.1.0' '$T/good.out' && grep -q '^PASS  commit ' '$T/good.out'"
ok "check prints one PASS line per gate" "[ \$(grep -c '^PASS  ' '$T/good.out') = 4 ] && ! grep -q '^FAIL' '$T/good.out'"

"$CHECK" check --tag v0.2.0 --root "$GOOD" > "$T/mismatch.out" 2>&1; rc=$?
ok "a tag version that differs from VERSION fails and names the mismatch" "[ $rc = 1 ] && grep -q '^FAIL  VERSION is 0.1.0 but tag v0.2.0 says 0.2.0 (mismatch)' '$T/mismatch.out'"

for badtag in 0.1.0 v1.2 v1.2.3-rc1; do
  "$CHECK" check --tag "$badtag" --root "$GOOD" > "$T/badtag.out" 2>&1; rc=$?
  ok "malformed tag $badtag fails" "[ $rc = 1 ] && grep -q '^FAIL  tag' '$T/badtag.out'"
done

BV="$T/bad-version"; make_good_repo "$BV" 0.1.0
rm -f "$BV/VERSION"
"$CHECK" check --tag v0.1.0 --root "$BV" > "$T/nover.out" 2>&1; rc=$?
ok "missing VERSION fails" "[ $rc = 1 ] && grep -q '^FAIL  VERSION is missing or malformed' '$T/nover.out'"
printf '1.2\n' > "$BV/VERSION"
"$CHECK" check --tag v0.1.0 --root "$BV" > "$T/badver.out" 2>&1; rc=$?
ok "malformed VERSION fails" "[ $rc = 1 ] && grep -q '^FAIL  VERSION is missing or malformed' '$T/badver.out'"

NS="$T/no-section"; make_good_repo "$NS" 0.1.0
printf '0.2.0\n' > "$NS/VERSION"
"$CHECK" check --tag v0.2.0 --root "$NS" > "$T/nosec.out" 2>&1; rc=$?
ok "a missing changelog section for the version fails" "[ $rc = 1 ] && grep -q '^FAIL  CHANGELOG.md has no section for 0.2.0' '$T/nosec.out'"

ES="$T/empty-section"; new_repo "$ES"
printf '0.2.0\n' > "$ES/VERSION"
cat > "$ES/CHANGELOG.md" <<'EOF'
# Changelog

## [0.2.0] - 2026-12-22

## [0.1.0] - 2026-12-22

### Added

- old item.

[Unreleased]: https://github.com/example/project/commits/main
EOF
commit_all "$ES" "init" || exit 2
git -C "$ES" update-ref refs/remotes/origin/main HEAD || exit 2
"$CHECK" check --tag v0.2.0 --root "$ES" > "$T/emptysec.out" 2>&1; rc=$?
ok "a changelog section with an empty body fails" "[ $rc = 1 ] && grep -q '^FAIL  CHANGELOG.md section 0.2.0 is empty' '$T/emptysec.out'"

NA="$T/not-ancestor"; make_good_repo "$NA" 0.1.0
GOOD_HEAD_A=$(git -C "$NA" rev-parse HEAD)
printf 'next\n' > "$NA/NEXT.md"
commit_all "$NA" "next" || exit 2
GOOD_HEAD_B=$(git -C "$NA" rev-parse HEAD)
"$CHECK" check --tag v0.1.0 --commit "$GOOD_HEAD_B" --root "$NA" > "$T/notanc.out" 2>&1; rc=$?
ok "a commit that is not an ancestor of the main ref fails" "[ $rc = 1 ] && [ '$GOOD_HEAD_B' != '$GOOD_HEAD_A' ] && grep -q 'not an ancestor of origin/main' '$T/notanc.out'"
"$CHECK" check --tag v0.1.0 --main-ref refs/remotes/origin/missing --root "$GOOD" > "$T/badref.out" 2>&1; rc=$?
ok "an unreadable main ref fails closed" "[ $rc = 1 ] && grep -q '^FAIL  main ref refs/remotes/origin/missing is not readable' '$T/badref.out'"

echo "--- release-check.sh notes"
NR="$T/notes-repo"; new_repo "$NR"
printf '0.2.0\n' > "$NR/VERSION"
cat > "$NR/CHANGELOG.md" <<'EOF'
# Changelog

## [0.2.0] - 2026-12-22

### Added

- newer line.

## [0.1.0] - 2026-12-22

### Added

- older line.

[Unreleased]: https://github.com/example/project/commits/main
EOF
commit_all "$NR" "init" || exit 2
cat > "$T/notes-newer.expected" <<'EOF'
### Added

- newer line.
EOF
cat > "$T/notes-older.expected" <<'EOF'
### Added

- older line.
EOF
"$CHECK" notes --version 0.2.0 --root "$NR" > "$T/notes-newer.out" 2> "$T/notes-newer.err"; rc=$?
ok "notes prints the newest section body and stops before the next heading" "[ $rc = 0 ] && cmp -s '$T/notes-newer.out' '$T/notes-newer.expected'"
"$CHECK" notes --version 0.1.0 --root "$NR" > "$T/notes-older.out" 2> "$T/notes-older.err"; rc=$?
ok "notes prints the older section body and stops before link references" "[ $rc = 0 ] && cmp -s '$T/notes-older.out' '$T/notes-older.expected'"
"$CHECK" notes --version 9.9.9 --root "$NR" > "$T/notes-missing.out" 2> "$T/notes-missing.err"; rc=$?
ok "notes exits 1 for a missing section" "[ $rc = 1 ] && grep -q 'no changelog section' '$T/notes-missing.err'"

echo "--- release-archive.sh"
GOOD_SHA=$(git -C "$GOOD" rev-parse HEAD)
BEFORE_STATUS=$(git -C "$GOOD" status --porcelain)
OUT="$T/archive-out"
"$ARCHIVE" --version 0.1.0 --commit "$GOOD_SHA" --out "$OUT" --root "$GOOD" > "$T/archive.out" 2>&1; rc=$?
ok "builds orca-factory-0.1.0.tar.gz and its checksum" "[ $rc = 0 ] && [ -f '$OUT/orca-factory-0.1.0.tar.gz' ] && [ -f '$OUT/orca-factory-0.1.0.tar.gz.sha256' ]"
ok "checksum file has the standard one-line form with the bare file name" "grep -Eq '^[0-9a-f]{64}  orca-factory-0\\.1\\.0\\.tar\\.gz\$' '$OUT/orca-factory-0.1.0.tar.gz.sha256'"
( cd "$OUT" && shasum -a 256 -c orca-factory-0.1.0.tar.gz.sha256 ) > "$T/checksum-verify.out" 2>&1; rc=$?
ok "shasum -a 256 -c verifies the checksum file from the output directory" "[ $rc = 0 ]"
tops=$(tar -tzf "$OUT/orca-factory-0.1.0.tar.gz" | awk -F/ '{ if ($1 != "") print $1 }' | sort -u)
TOPS_OK=0
if [ "$tops" = 'orca-factory-0.1.0' ]; then TOPS_OK=1; fi
ok "the archive has exactly one top-level folder orca-factory-0.1.0/" "[ $TOPS_OK = 1 ]"
mkdir -p "$T/archive-verify"
tar -xzf "$OUT/orca-factory-0.1.0.tar.gz" -C "$T/archive-verify"
AV="$T/archive-verify/orca-factory-0.1.0"
ok "the archive contains VERSION matching the version" "[ -f '$AV/VERSION' ] && [ \"\$(sed -n '1p' '$AV/VERSION')\" = '0.1.0' ]"
ok "the archive contains SOURCE_COMMIT holding the full 40-character commit" "[ -f '$AV/SOURCE_COMMIT' ] && [ \"\$(cat '$AV/SOURCE_COMMIT')\" = '$GOOD_SHA' ] && [ \${#GOOD_SHA} -eq 40 ]"
AFTER_STATUS=$(git -C "$GOOD" status --porcelain)
UNCHANGED=0
if [ "$BEFORE_STATUS" = "$AFTER_STATUS" ] && [ ! -e "$GOOD/SOURCE_COMMIT" ]; then UNCHANGED=1; fi
ok "the source repository is unchanged and has no SOURCE_COMMIT written into it" "[ $UNCHANGED = 1 ]"

is_empty_or_missing() { [ ! -e "$1" ] || { [ -d "$1" ] && [ -z "$(ls -A "$1")" ]; }; }
BAD_OUT="$T/bad-version-out"
"$ARCHIVE" --version 1.2 --commit "$GOOD_SHA" --out "$BAD_OUT" --root "$GOOD" > "$T/bad-ver.log" 2>&1; rc=$?
ok "malformed version is refused with no partial output" "[ $rc -ne 0 ] && is_empty_or_missing '$BAD_OUT'"
BAD_OUT="$T/bad-commit-out"
"$ARCHIVE" --version 0.1.0 --commit not-a-sha --out "$BAD_OUT" --root "$GOOD" > "$T/bad-sha.log" 2>&1; rc=$?
ok "malformed commit is refused with no partial output" "[ $rc -ne 0 ] && is_empty_or_missing '$BAD_OUT'"
BAD_OUT="$T/missing-commit-out"
"$ARCHIVE" --version 0.1.0 --commit 0000000000000000000000000000000000000000 --out "$BAD_OUT" --root "$GOOD" > "$T/missing-sha.log" 2>&1; rc=$?
ok "a commit that does not exist is refused with no partial output" "[ $rc -ne 0 ] && is_empty_or_missing '$BAD_OUT'"
EXIST_OUT="$T/existing-out"
"$ARCHIVE" --version 0.1.0 --commit "$GOOD_SHA" --out "$EXIST_OUT" --root "$GOOD" > /dev/null 2>&1
shasum -a 256 "$EXIST_OUT/orca-factory-0.1.0.tar.gz" "$EXIST_OUT/orca-factory-0.1.0.tar.gz.sha256" > "$T/existing.before"
"$ARCHIVE" --version 0.1.0 --commit "$GOOD_SHA" --out "$EXIST_OUT" --root "$GOOD" > "$T/existing.log" 2>&1; rc=$?
shasum -a 256 "$EXIST_OUT/orca-factory-0.1.0.tar.gz" "$EXIST_OUT/orca-factory-0.1.0.tar.gz.sha256" > "$T/existing.after"
ok "an existing output archive is refused and left unchanged" "[ $rc -ne 0 ] && grep -q 'refusing to overwrite' '$T/existing.log' && cmp -s '$T/existing.before' '$T/existing.after'"

echo "--- tag-creation guard"
tag_rule_hits() { # FILE
  local f="$1" out
  out=$(
    grep -nE '(^|[^[:alnum:]_])git([[:space:]]+[^[:space:]]+)*[[:space:]]+tag([^[:alnum:]_]|$)|git([[:space:]]+[^[:space:]]+)*[[:space:]]+push([^[:alnum:]_]|$).*(--tags|--follow-tags|refs/tags|[^[:alnum:]_]v([0-9*$]|\{)|\$\{?(TAG|RELEASE_TAG|TAG_NAME)([^[:alnum:]_]|$))' "$f"
    awk '
      function is_branch_ref(line,   n, toks, i, tok, p, rest, pre, vcount, val, gstart) {
        vcount = 0; val = ""
        n = split(line, toks, /[ \t]+/)
        for (i = 1; i <= n; i++) {
          tok = toks[i]
          gsub(/["\047]/, "", tok)
          p = 0; rest = tok
          while (match(rest, /ref=/)) {
            pre = (RSTART > 1) ? substr(rest, RSTART - 1, 1) : ""
            if (pre == "" || pre !~ /[A-Za-z0-9_]/) { p = RSTART; break }
            rest = substr(rest, RSTART + 4)
          }
          if (p > 0) { vcount++; val = substr(tok, p + 4); continue }
          if (tok ~ /git\/refs\//) {
            gstart = index(tok, "git/")
            val = substr(tok, gstart + 4)
            sub(/[?#].*$/, "", val)
            vcount++
          }
        }
        return (vcount == 1 && val ~ /^refs\/heads\//)
      }
      /(^|[^A-Za-z0-9_])gh[ \t]+api.*git\/refs/ {
        line = $0
        if (line ~ /refs\/tags/) { print NR ":" line; next }
        tmp = line
        if (gsub(/refs\//, "", tmp) != 1) { print NR ":" line; next }
        if (!is_branch_ref(line)) print NR ":" line
      }
    ' "$f"
    grep -nE '(^|[^[:alnum:]_])gh[[:space:]]+release[[:space:]]+create([^[:alnum:]_]|$)' "$f" | grep -v -- '--verify-tag'
  )
  [ -n "$out" ] || return 1
  printf '%s\n' "$out"
}
printf '%s\n' 'git tag v1.0.0' > "$T/rule-tag.txt"
tag_rule_hits "$T/rule-tag.txt" > "$T/rule-tag.hit" 2>&1; rc=$?
ok "guard detects creating a tag" "[ $rc = 0 ] && [ -s '$T/rule-tag.hit' ]"
printf '%s\n' 'git push --tags' > "$T/rule-tags.txt"
tag_rule_hits "$T/rule-tags.txt" > "$T/rule-tags.hit" 2>&1; rc=$?
ok "guard detects pushing all tags" "[ $rc = 0 ] && [ -s '$T/rule-tags.hit' ]"
printf '%s\n' 'git push origin v1.2.3' > "$T/rule-vref.txt"
tag_rule_hits "$T/rule-vref.txt" > "$T/rule-vref.hit" 2>&1; rc=$?
ok "guard detects pushing a v* ref" "[ $rc = 0 ] && [ -s '$T/rule-vref.hit' ]"
printf '%s\n' "git -C \"\$R\" push --tags" "git -C \"\$R\" push origin v1.2.3" "git -C \"\$R\" push origin refs/tags/v1" > "$T/rule-gitc.txt"
tag_rule_hits "$T/rule-gitc.txt" > "$T/rule-gitc.hit" 2>&1; rc=$?
ok "guard detects tag pushes with git options before push" "[ $rc = 0 ] && [ \$(wc -l < '$T/rule-gitc.hit') -eq 3 ]"
printf '%s\n' "git push origin \"\$TAG\"" > "$T/rule-tagvar.txt"
tag_rule_hits "$T/rule-tagvar.txt" > "$T/rule-tagvar.hit" 2>&1; rc=$?
ok "guard detects pushing a TAG variable" "[ $rc = 0 ] && [ -s '$T/rule-tagvar.hit' ]"
printf '%s\n' 'gh release create v1.2.3' > "$T/rule-ghrel.txt"
tag_rule_hits "$T/rule-ghrel.txt" > "$T/rule-ghrel.hit" 2>&1; rc=$?
ok "guard detects gh release create without --verify-tag" "[ $rc = 0 ] && [ -s '$T/rule-ghrel.hit' ]"
printf '%s\n' 'gh release create v1.2.3 --verify-tag' > "$T/rule-ghrel-ok.txt"
tag_rule_hits "$T/rule-ghrel-ok.txt" > "$T/rule-ghrel-ok.hit" 2>&1; rc=$?
ok "guard allows gh release create with --verify-tag" "[ $rc -ne 0 ] && [ ! -s '$T/rule-ghrel-ok.hit' ]"
printf '%s\n' 'gh api repos/o/r/git/refs -f ref=refs/tags/v1' > "$T/rule-ghapi.txt"
tag_rule_hits "$T/rule-ghapi.txt" > "$T/rule-ghapi.hit" 2>&1; rc=$?
ok "guard detects creating a tag ref through gh api with refs/tags" "[ $rc = 0 ] && [ -s '$T/rule-ghapi.hit' ]"
printf '%s\n' 'gh api -X POST "repos/o/r/git/refs" -f ref="refs/heads/factory/batch/test-app-1" -f sha="abc"' > "$T/rule-ghapi-heads.txt"
tag_rule_hits "$T/rule-ghapi-heads.txt" > "$T/rule-ghapi-heads.hit" 2>&1; rc=$?
ok "guard allows creating a branch ref through gh api with the literal refs/heads/ form" "[ $rc -ne 0 ] && [ ! -s '$T/rule-ghapi-heads.hit' ]"
printf '%s\n' 'gh api -X DELETE "repos/o/r/git/refs/heads/factory/batch/test-app-1"' > "$T/rule-ghapi-delheads.txt"
tag_rule_hits "$T/rule-ghapi-delheads.txt" > "$T/rule-ghapi-delheads.hit" 2>&1; rc=$?
ok "guard allows deleting a branch ref through gh api at the literal refs/heads/ path" "[ $rc -ne 0 ] && [ ! -s '$T/rule-ghapi-delheads.hit' ]"
printf '%s\n' 'gh api repos/o/r/git/refs -f ref="$REF"' > "$T/rule-ghapi-refvar.txt"
tag_rule_hits "$T/rule-ghapi-refvar.txt" > "$T/rule-ghapi-refvar.hit" 2>&1; rc=$?
ok "guard catches a gh api ref that is only a variable" "[ $rc = 0 ] && [ -s '$T/rule-ghapi-refvar.hit' ]"
printf '%s\n' 'gh api repos/o/r/git/refs -f ref=refs/heads/factory/x -f ref=refs/tags/v1' > "$T/rule-ghapi-both.txt"
tag_rule_hits "$T/rule-ghapi-both.txt" > "$T/rule-ghapi-both.hit" 2>&1; rc=$?
ok "guard catches a gh api line with both refs/heads/ and refs/tags" "[ $rc = 0 ] && [ -s '$T/rule-ghapi-both.hit' ]"
printf '%s\n' 'gh api repos/o/r/git/refs -f ref=refs/heads/factory/x -f ref=refs/heads/factory/y' > "$T/rule-ghapi-two.txt"
tag_rule_hits "$T/rule-ghapi-two.txt" > "$T/rule-ghapi-two.hit" 2>&1; rc=$?
ok "guard catches a gh api line with more than one ref value" "[ $rc = 0 ] && [ -s '$T/rule-ghapi-two.hit' ]"
printf '%s\n' 'gh api -X PATCH repos/o/r/git/refs/tags/v1 -f sha=abc123' > "$T/rule-ghapi-patch.txt"
tag_rule_hits "$T/rule-ghapi-patch.txt" > "$T/rule-ghapi-patch.hit" 2>&1; rc=$?
ok "guard catches the update form with a tag path" "[ $rc = 0 ] && [ -s '$T/rule-ghapi-patch.hit' ]"
printf '%s\n' 'git push origin main' > "$T/rule-branch.txt"
tag_rule_hits "$T/rule-branch.txt" > "$T/rule-branch.hit" 2>&1; rc=$?
ok "guard allows pushing a branch" "[ $rc -ne 0 ] && [ ! -s '$T/rule-branch.hit' ]"
: > "$T/rule-scan.out"
while IFS= read -r f; do
  [ -f "$D/$f" ] || continue
  case "$f" in tests/release-suite.sh) continue;; esac
  if tag_rule_hits "$D/$f" > "$T/rule-one.out" 2>/dev/null; then
    while IFS= read -r hit; do printf '%s:%s\n' "$f" "$hit" >> "$T/rule-scan.out"; done < "$T/rule-one.out"
  fi
done < <(git -C "$D" ls-files -- setup bin scripts prechecks automations shim ofs bots .github/workflows)
ok "no tracked factory script or workflow creates or pushes a tag" "[ ! -s '$T/rule-scan.out' ]"

echo "--- SOURCE_COMMIT ignore"
ok "SOURCE_COMMIT is not tracked by git" "! git -C '$D' ls-files --error-unmatch SOURCE_COMMIT >/dev/null 2>&1"
ok ".gitignore lists /SOURCE_COMMIT and git ignores it" "grep -qx '/SOURCE_COMMIT' '$D/.gitignore' && git -C '$D' check-ignore -q --no-index SOURCE_COMMIT"

echo "--- release workflow shape"
WF="$D/.github/workflows/release.yml"
ok "release workflow exists" "[ -f '$WF' ]"
awk '/^on:/{on=1;next} on && /^[^[:space:]]/{exit} on{print}' "$WF" > "$T/on.yml"
ok "release workflow triggers on tag pushes only" "grep -q '^  push:' '$T/on.yml' && grep -Fq \"tags: ['v*']\" '$T/on.yml' && ! grep -Eq 'workflow_dispatch|pull_request|branches:|tags-ignore:' '$T/on.yml'"
awk '/^permissions:/{p=1;next} p && /^[^[:space:]]/{exit} p{print}' "$WF" > "$T/top-permissions.yml"
ok "top-level permissions are contents: read" "[ \"\$(cat '$T/top-permissions.yml')\" = '  contents: read' ]"
job_block() { # JOB
  local start
  start=$(grep -n "^  $1:\$" "$WF" | cut -d: -f1)
  if [ -n "$start" ]; then
    awk -v start="$start" 'NR>=start { if (NR>start && /^  [A-Za-z0-9_-]+:$/) exit; print }' "$WF"
  fi
}
job_block checks > "$T/checks.yml"
job_block suites > "$T/suites.yml"
job_block publish > "$T/publish.yml"
ok "checks job runs release-check.sh check for the pushed tag" "grep -Fq 'bash scripts/release-check.sh check' '$T/checks.yml' && grep -Fq -- '--tag' '$T/checks.yml'"
ok "suites job runs the shard planner and each planned suite" "grep -Fq 'scripts/shard-suites.sh --shards \"\$SHARD_TOTAL\"' '$T/suites.yml' && grep -Fq 'shard: [1, 2, 3, 4, 5, 6, 7, 8]' '$T/suites.yml' && grep -Fq 'SHARD_TOTAL: \${{ strategy.job-total }}' '$T/suites.yml' && grep -Fq 'while IFS= read -r s' '$T/suites.yml' && grep -Fq 'bash \"' '$T/suites.yml' && grep -Fq 'failed=1' '$T/suites.yml'"
ok "contents: write appears once, in the publish job only" "[ \$(grep -c 'contents: write' '$WF') = 1 ] && grep -q 'contents: write' '$T/publish.yml'"
ok "publish job needs the checks, syntax and suites jobs" "grep -Eq '^    needs: \\[checks, syntax, suites\\]\$' '$T/publish.yml'"
ok "publish job passes --verify-tag to gh release create" "grep -q 'gh release create' '$T/publish.yml' && grep -q -- '--verify-tag' '$T/publish.yml'"

echo "--- setup/doctor.sh SOURCE_COMMIT lookup"
make_template() { # DIR
  local d="$1"
  mkdir -p "$d/docs" "$d/policy" "$d/ofs" || exit 2
  for p in setup bin shim prechecks automations bots; do cp -R "$D/$p" "$d/$p" || exit 2; done
  cp -R "$D/ofs/scorers" "$d/ofs/scorers" || exit 2
  cp "$D/docs/PLAYBOOK.md" "$d/docs/PLAYBOOK.md" || exit 2
  cp -R "$D/docs/playbook" "$d/docs/playbook" || exit 2
  cp -R "$D/policy/." "$d/policy/" || exit 2
  cp "$D/VERSION" "$d/VERSION" || exit 2
}
install_from() { # TEMPLATE HOME_DIR
  env HOME="$2" PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws \
    CHECKOUT_PATH="$T/checkout" CHECKS_RE='^(build|test)' "$1/setup/init.sh" </dev/null > "$2.install.log" 2>&1
}
FAKE_SHA="0123456789abcdef0123456789abcdef01234567"
DOK="$T/tpl-doctor-ok"; make_template "$DOK"
printf '%s\n' "$FAKE_SHA" > "$DOK/SOURCE_COMMIT"
HOK="$T/home-doctor-ok"; mkdir -p "$HOK"
install_from "$DOK" "$HOK"; rc=$?
MANOK="$HOK/.orca/software-factory/snapshot/manifest.json"
ok "a no-git template with SOURCE_COMMIT records it in the manifest" "! git -C '$DOK' rev-parse --git-dir >/dev/null 2>&1 && [ $rc = 0 ] && [ \"\$(jq -r .templateCommit '$MANOK')\" = '$FAKE_SHA' ]"
"$DOK/setup/doctor.sh" --offline --sf "$HOK/.orca/software-factory" > "$T/doctor-ok.out" 2>&1
ok "doctor with valid SOURCE_COMMIT reports the snapshot commit matches and no HEAD warning" "grep -q '^PASS  install snapshot matches this clone.s template commit' '$T/doctor-ok.out' && ! grep -q 'cannot read this clone.s HEAD' '$T/doctor-ok.out'"

DBAD="$T/tpl-doctor-bad"; make_template "$DBAD"
new_repo "$DBAD"
commit_all "$DBAD" "template" || exit 2
printf 'not-a-commit\n' > "$DBAD/SOURCE_COMMIT"
HBAD="$T/home-doctor-bad"; mkdir -p "$HBAD"
install_from "$DBAD" "$HBAD"; rc=$?
MANBAD="$HBAD/.orca/software-factory/snapshot/manifest.json"
ok "a malformed SOURCE_COMMIT records unknown even inside a git repository" "[ $rc = 0 ] && [ \"\$(jq -r .templateCommit '$MANBAD')\" = unknown ]"
"$DBAD/setup/doctor.sh" --offline --sf "$HBAD/.orca/software-factory" > "$T/doctor-bad.out" 2>&1
ok "doctor with malformed SOURCE_COMMIT warns that the clone HEAD cannot be read and does not match" "grep -q '^WARN  cannot read this clone.s HEAD to compare against the install snapshot' '$T/doctor-bad.out' && ! grep -q '^PASS  install snapshot matches' '$T/doctor-bad.out'"

echo; echo "RESULT: $pass passed, $fail failed"; [ "$fail" = 0 ]
