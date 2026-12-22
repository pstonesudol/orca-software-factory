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

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
