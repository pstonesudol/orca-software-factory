#!/bin/bash
# tests/version-suite.sh [REPO_DIR]
# Tests for the repository VERSION file and the version recorded by setup/init.sh.
# Uses fake HOME folders, stub gh and orca, and template copies that are not git clones.
# It never touches your real ~/.orca, your real gh or orca, or the network. Exit 0 only if every test passes.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-version-suite.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/checkout"
printf '#!/bin/bash\n[ "$1 $2" = "auth status" ] && exit 0\necho stub\n' > "$T/stub/gh"
printf '#!/bin/bash\necho stub\n' > "$T/stub/orca"; chmod +x "$T/stub/gh" "$T/stub/orca"
export PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
export HOME="$T/home"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
make_template() { # DIR - copy the template without any git metadata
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

echo "--- VERSION file"
ok "VERSION exists at the repository root" "[ -f '$D/VERSION' ]"
ok "VERSION is exactly one line and matches X.Y.Z" "[ -f '$D/VERSION' ] && [ \"\$(awk 'END{print NR}' '$D/VERSION')\" = 1 ] && grep -Eqx '[0-9]+\.[0-9]+\.[0-9]+' '$D/VERSION'"

echo "--- fresh install from a template that is not a git clone"
make_template "$T/tpl-nogit"
ok "the template copy is not a git repository" "! git -C '$T/tpl-nogit' rev-parse --git-dir >/dev/null 2>&1"
H1="$T/home1"; mkdir -p "$H1"
install_from "$T/tpl-nogit" "$H1"; rc=$?
MAN1="$H1/.orca/software-factory/snapshot/manifest.json"
ok "install from a non-git template copy exits 0" "[ $rc = 0 ] && [ -f '$MAN1' ]"
ok "non-git install records the VERSION contents as .version" "[ \"\$(jq -r .version '$MAN1')\" = \"\$(sed -n '1p' '$D/VERSION')\" ]"
ok "non-git install still records .templateCommit as unknown" "[ \"\$(jq -r .templateCommit '$MAN1')\" = unknown ]"

echo "--- malformed or missing VERSION does not break an install"
for kind in malformed missing; do
  TD="$T/tpl-$kind"; HD="$T/home-$kind"; mkdir -p "$HD"
  make_template "$TD"
  if [ "$kind" = malformed ]; then printf '1.2\n' > "$TD/VERSION"; else rm -f "$TD/VERSION"; fi
  install_from "$TD" "$HD"; rc=$?
  MAN="$HD/.orca/software-factory/snapshot/manifest.json"
  ok "$kind VERSION: install still exits 0" "[ $rc = 0 ] && [ -f '$MAN' ]"
  ok "$kind VERSION: install records an empty .version" "[ \"\$(jq -r .version '$MAN')\" = '' ]"
done

echo "--- SOURCE_COMMIT from a release archive"
REL_SRC="$T/rel-src"; make_template "$REL_SRC"
git -C "$REL_SRC" init -q -b main || exit 2
git -C "$REL_SRC" config user.email test@example.com
git -C "$REL_SRC" config user.name Test
git -C "$REL_SRC" add -A
git -C "$REL_SRC" commit -q -m init
REL_SHA=$(git -C "$REL_SRC" rev-parse HEAD)
VER=$(sed -n '1p' "$D/VERSION")
mkdir -p "$T/rel-out"
bash "$D/scripts/release-archive.sh" --version "$VER" --commit "$REL_SHA" --out "$T/rel-out" --root "$REL_SRC" > "$T/rel-build.log" 2>&1
rc=$?
ok "release-archive.sh builds an archive for the fixture" "[ $rc = 0 ] && [ -f '$T/rel-out/orca-factory-$VER.tar.gz' ]"
mkdir -p "$T/rel-extract"
tar -xzf "$T/rel-out/orca-factory-$VER.tar.gz" -C "$T/rel-extract"
ARCHIVE_COPY="$T/rel-extract/orca-factory-$VER"
ok "the extracted archive carries SOURCE_COMMIT with the commit" "[ \"\$(cat '$ARCHIVE_COPY/SOURCE_COMMIT')\" = '$REL_SHA' ]"

H2="$T/home-archive"; mkdir -p "$H2"
install_from "$ARCHIVE_COPY" "$H2"; rc=$?
MAN2="$H2/.orca/software-factory/snapshot/manifest.json"
ok "install from the extracted archive records SOURCE_COMMIT as .templateCommit" "[ $rc = 0 ] && [ \"\$(jq -r .templateCommit '$MAN2')\" = '$REL_SHA' ]"

PARENT="$T/outer-repo"; mkdir -p "$PARENT"
git -C "$PARENT" init -q -b main || exit 2
git -C "$PARENT" config user.email test@example.com
git -C "$PARENT" config user.name Test
printf 'outer\n' > "$PARENT/README.md"
git -C "$PARENT" add README.md
git -C "$PARENT" commit -q -m outer
OUTER_SHA=$(git -C "$PARENT" rev-parse HEAD)
NESTED="$PARENT/nested"; mkdir -p "$NESTED"
tar -xzf "$T/rel-out/orca-factory-$VER.tar.gz" -C "$NESTED"
NESTED_COPY="$NESTED/orca-factory-$VER"
H3="$T/home-nested"; mkdir -p "$H3"
install_from "$NESTED_COPY" "$H3"; rc=$?
MAN3="$H3/.orca/software-factory/snapshot/manifest.json"
ok "install from the archive inside another git repository records SOURCE_COMMIT, not the outer HEAD" "[ $rc = 0 ] && [ \"\$(jq -r .templateCommit '$MAN3')\" = '$REL_SHA' ] && [ '$REL_SHA' != '$OUTER_SHA' ]"

echo "--- real git clone without SOURCE_COMMIT"
CLONE_SRC="$T/clone-src"; make_template "$CLONE_SRC"
rm -f "$CLONE_SRC/SOURCE_COMMIT"
git -C "$CLONE_SRC" init -q -b main || exit 2
git -C "$CLONE_SRC" config user.email test@example.com
git -C "$CLONE_SRC" config user.name Test
git -C "$CLONE_SRC" add -A
git -C "$CLONE_SRC" commit -q -m init
CLONE_SHA=$(git -C "$CLONE_SRC" rev-parse HEAD)
git clone -q "$CLONE_SRC" "$T/clone"
H4="$T/home-clone"; mkdir -p "$H4"
install_from "$T/clone" "$H4"; rc=$?
MAN4="$H4/.orca/software-factory/snapshot/manifest.json"
ok "a clone with no SOURCE_COMMIT records git HEAD as .templateCommit" "[ $rc = 0 ] && [ \"\$(jq -r .templateCommit '$MAN4')\" = '$CLONE_SHA' ]"

echo "--- malformed SOURCE_COMMIT"
MAL="$PARENT/malformed-copy"; mkdir -p "$MAL"
tar -xzf "$T/rel-out/orca-factory-$VER.tar.gz" -C "$MAL"
MAL_COPY="$MAL/orca-factory-$VER"
printf 'not-a-commit\n' > "$MAL_COPY/SOURCE_COMMIT"
H5="$T/home-bad-source"; mkdir -p "$H5"
install_from "$MAL_COPY" "$H5"; rc=$?
MAN5="$H5/.orca/software-factory/snapshot/manifest.json"
ok "malformed SOURCE_COMMIT inside another git repository records unknown, not the git value" "[ $rc = 0 ] && [ \"\$(jq -r .templateCommit '$MAN5')\" = unknown ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
