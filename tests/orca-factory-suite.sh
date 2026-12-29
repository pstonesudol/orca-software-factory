#!/bin/bash
# tests/orca-factory-suite.sh [REPO_DIR]
# Stub test suite for setup/orca-factory.sh. Uses a fake HOME, stub gh, orca and docker, and a temporary
# copy of the template. It never touches your real ~/.orca, your real gh or orca, or the network.
# Exit 0 only if every test passes.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
T="$(cd "$(mktemp -d "${TMPDIR:-/tmp}/ofs-orca-factory-suite.XXXXXX")" && pwd -P)" || exit 2
cleanup() { chmod -R u+w "$T" 2>/dev/null || true; rm -rf "$T"; }
trap cleanup EXIT
. "$(dirname "$0")/portable.sh" || exit 2
mkdir -p "$T/home" "$T/stub" "$T/checkout" "$T/scratch"
printf '#!/bin/bash\n[ "$1 $2" = "auth status" ] && exit 0\necho stub\n' > "$T/stub/gh"
printf '#!/bin/bash\necho stub\n' > "$T/stub/orca"
printf '#!/bin/bash\necho "Server Version: stub"\nexit 0\n' > "$T/stub/docker"
chmod +x "$T/stub/gh" "$T/stub/orca" "$T/stub/docker"
export PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin:/usr/sbin:/sbin"
export HOME="$T/home"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
make_template() { # DIR - copy the template without any git metadata
  local d="$1"
  mkdir -p "$d/docs" "$d/policy" "$d/ofs" || exit 2
  for p in setup bin shim prechecks automations bots; do copy_tree "$D/$p" "$d/$p" || exit 2; done
  copy_tree "$D/ofs/scorers" "$d/ofs/scorers" || exit 2
  cp "$D/docs/PLAYBOOK.md" "$d/docs/PLAYBOOK.md" || exit 2
  copy_tree "$D/docs/playbook" "$d/docs/playbook" || exit 2
  copy_tree "$D/policy/." "$d/policy/" || exit 2
  cp "$D/VERSION" "$d/VERSION" || exit 2
}
run_as() { # HOME KIND CMD...
  local home="$1" kind="$2"; shift 2
  case "$kind" in
    other) env HOME="$home" PROJECT_NAME="Other App" GITHUB_REPO=acme/other-app TEAM=ENG LINEAR_WORKSPACE=acme-ws \
      CHECKOUT_PATH="$T/checkout" CHECKS_RE='^(build|test)' "$@" ;;
    *) env HOME="$home" PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws \
      CHECKOUT_PATH="$T/checkout" CHECKS_RE='^(build|test)' "$@" ;;
  esac
}
install_from() { # TEMPLATE HOME_DIR
  env HOME="$2" PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws \
    CHECKOUT_PATH="$T/checkout" CHECKS_RE='^(build|test)' "$1/setup/init.sh" </dev/null > "$2.install.log" 2>&1
}
copy_home() { # SRC DST
  mkdir -p "$2" || exit 2
  copy_tree "$1/.orca" "$2/.orca" || exit 2
}
run_at() { # DIR OUT HOME KIND CMD...
  local dir="$1" out="$2" home="$3" kind="$4"; shift 4
  if [ "$kind" = other ]; then
    ( cd "$dir" && env HOME="$home" PROJECT_NAME="Other App" GITHUB_REPO=acme/other-app TEAM=ENG LINEAR_WORKSPACE=acme-ws \
      CHECKOUT_PATH="$T/checkout" CHECKS_RE='^(build|test)' "$WRAP" "$@" </dev/null > "$out" 2>&1 )
  else
    ( cd "$dir" && env HOME="$home" PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws \
      CHECKOUT_PATH="$T/checkout" CHECKS_RE='^(build|test)' "$WRAP" "$@" </dev/null > "$out" 2>&1 )
  fi
  echo $?
}
check_folders() { # LABEL HOME KIND CMD...
  local label="$1" home="$2" kind="$3"; shift 3
  local base_rc base_out="$T/cwd-base" i=0 bad=0 dir rc outarg="" prev="" a
  for a in "$@"; do [ "$prev" = "--out" ] && outarg="$a"; prev="$a"; done
  [ -z "$outarg" ] || rm -f "$outarg"
  base_rc=$(run_at "$T" "$base_out" "$home" "$kind" "$@")
  for dir in / "$T/scratch" "$T/tpl"; do
    i=$((i+1))
    [ -z "$outarg" ] || rm -f "$outarg"
    rc=$(run_at "$dir" "$T/cwd-$i" "$home" "$kind" "$@")
    if [ "$rc" != "$base_rc" ] || ! cmp -s "$base_out" "$T/cwd-$i"; then bad=1; fi
  done
  ok "$label works from /, a scratch folder and the template folder with the same result" "[ $bad = 0 ]"
}

make_template "$T/tpl"
WRAP="$T/tpl/setup/orca-factory.sh"
H1="$T/h1"; mkdir -p "$H1"; SFT1="$H1/.orca/software-factory"
install_from "$T/tpl" "$H1"; rc=$?
if [ $rc != 0 ] || [ ! -f "$SFT1/snapshot/manifest.json" ]; then
  echo "baseline install from the template copy failed:" >&2
  cat "$H1.install.log" >&2
  exit 2
fi

echo "--- delegation to setup/init.sh and setup/doctor.sh"
H_DRY="$T/h-dry"; mkdir -p "$H_DRY"
run_as "$H_DRY" app "$WRAP" install --dry-run </dev/null > "$T/d-install-wrap.out" 2>&1; wrc=$?
run_as "$H_DRY" app "$T/tpl/setup/init.sh" --dry-run </dev/null > "$T/d-install-direct.out" 2>&1; drc=$?
ok "install --dry-run prints the install plan and exits 0" "[ $wrc = 0 ] && grep -q 'dry run: would install' '$T/d-install-wrap.out'"
ok "install --dry-run matches setup/init.sh output and exit code" "[ $wrc = $drc ] && cmp -s '$T/d-install-wrap.out' '$T/d-install-direct.out'"
run_as "$H1" other "$WRAP" add-repo --dry-run </dev/null > "$T/d-add-wrap.out" 2>&1; wrc=$?
run_as "$H1" other "$T/tpl/setup/init.sh" add-repo --dry-run </dev/null > "$T/d-add-direct.out" 2>&1; drc=$?
ok "add-repo --dry-run on an existing install prints the add plan and exits 0" "[ $wrc = 0 ] && grep -q 'dry run: would append' '$T/d-add-wrap.out'"
ok "add-repo --dry-run matches setup/init.sh output and exit code" "[ $wrc = $drc ] && cmp -s '$T/d-add-wrap.out' '$T/d-add-direct.out'"
run_as "$H1" app "$WRAP" upgrade --dry-run </dev/null > "$T/d-upgrade-wrap.out" 2>&1; wrc=$?
run_as "$H1" app "$T/tpl/setup/init.sh" upgrade --dry-run </dev/null > "$T/d-upgrade-direct.out" 2>&1; drc=$?
ok "upgrade --dry-run exits 0 and reports" "[ $wrc = 0 ] && grep -q 'dry run: ' '$T/d-upgrade-wrap.out'"
ok "upgrade --dry-run matches setup/init.sh output and exit code" "[ $wrc = $drc ] && cmp -s '$T/d-upgrade-wrap.out' '$T/d-upgrade-direct.out'"
run_as "$H1" app "$WRAP" update --dry-run </dev/null > "$T/d-update-wrap.out" 2>&1; wrc=$?
run_as "$H1" app "$T/tpl/setup/update.sh" --dry-run </dev/null > "$T/d-update-direct.out" 2>&1; drc=$?
ok "update --dry-run exits 0 and reports" "[ $wrc = 0 ] && grep -q 'update dry run: target' '$T/d-update-wrap.out' && grep -q 'nothing written' '$T/d-update-wrap.out'"
ok "update --dry-run matches setup/update.sh output and exit code" "[ $wrc = $drc ] && cmp -s '$T/d-update-wrap.out' '$T/d-update-direct.out'"
run_as "$H1" app "$WRAP" doctor --offline --sf "$SFT1" </dev/null > "$T/d-doctor-wrap.out" 2>&1; wrc=$?
run_as "$H1" app "$T/tpl/setup/doctor.sh" --offline --sf "$SFT1" </dev/null > "$T/d-doctor-direct.out" 2>&1; drc=$?
ok "doctor --offline --sf DIR exits with doctor's own code and prints RESULT" "[ $wrc = $drc ] && grep -q '^RESULT: ' '$T/d-doctor-wrap.out'"
ok "doctor matches setup/doctor.sh output and exit code" "[ $wrc = $drc ] && cmp -s '$T/d-doctor-wrap.out' '$T/d-doctor-direct.out'"
run_as "$H1" app "$WRAP" setup --dry-run --sf "$SFT1" </dev/null > "$T/d-setup-wrap.out" 2>&1; wrc=$?
run_as "$H1" app "$T/tpl/setup/setup.sh" --dry-run --sf "$SFT1" </dev/null > "$T/d-setup-direct.out" 2>&1; drc=$?
ok "setup --dry-run exits 1 while steps remain and prints the step list" "[ $wrc = 1 ] && grep -q '^1\\. Labels:' '$T/d-setup-wrap.out'"
ok "setup --dry-run matches setup/setup.sh output and exit code" "[ $wrc = $drc ] && cmp -s '$T/d-setup-wrap.out' '$T/d-setup-direct.out'"
rm -f "$T/d-report.md"
run_as "$H1" app "$WRAP" report --sf "$SFT1" --out "$T/d-report.md" </dev/null > "$T/d-report-wrap.out" 2>&1; wrc=$?
cp "$T/d-report.md" "$T/d-report-wrap.md" 2>/dev/null || true
rm -f "$T/d-report.md"
run_as "$H1" app "$T/tpl/setup/report.sh" --sf "$SFT1" --out "$T/d-report.md" </dev/null > "$T/d-report-direct.out" 2>&1; drc=$?
ok "report --sf DIR --out FILE exits with report's own code and prints a path" "[ $wrc = 0 ] && [ $wrc = $drc ] && grep -q '^$T/d-report.md\$' '$T/d-report-wrap.out'"
ok "report matches setup/report.sh output, exit code and file" "[ $wrc = $drc ] && cmp -s '$T/d-report-wrap.out' '$T/d-report-direct.out' && cmp -s '$T/d-report-wrap.md' '$T/d-report.md'"

echo "--- options and exit codes pass through"
run_as "$H1" app "$WRAP" install </dev/null > "$T/e-exists.out" 2>&1; rc=$?
ok "install over an existing policy without --force exits 1 with the refusal" "[ $rc = 1 ] && grep -q 'refusing:' '$T/e-exists.out' && grep -qF -- '--force' '$T/e-exists.out'"
run_as "$H_DRY" app "$WRAP" install --bogus </dev/null > "$T/e-bogus.out" 2>&1; rc=$?
ok "install --bogus exits 2 with setup/init.sh's unknown option message" "[ $rc = 2 ] && grep -q 'unknown option: --bogus' '$T/e-bogus.out'"
run_as "$H1" app "$WRAP" upgrade --force </dev/null > "$T/e-uf.out" 2>&1; rc=$?
ok "upgrade --force exits 2" "[ $rc = 2 ] && grep -q 'upgrade does not accept --force' '$T/e-uf.out'"
run_as "$H1" other "$WRAP" add-repo --force </dev/null > "$T/e-af.out" 2>&1; rc=$?
ok "add-repo --force exits 2" "[ $rc = 2 ] && grep -q 'add-repo does not accept --force' '$T/e-af.out'"
run_as "$H1" app "$WRAP" doctor --bogus </dev/null > "$T/e-db.out" 2>&1; rc=$?
ok "doctor --bogus exits 2" "[ $rc = 2 ] && grep -q 'unknown option: --bogus' '$T/e-db.out'"
run_as "$H1" app "$WRAP" setup --bogus --sf "$SFT1" </dev/null > "$T/e-sb.out" 2>&1; rc=$?
ok "setup --bogus exits 2 with setup.sh's unknown option message" "[ $rc = 2 ] && grep -q 'unknown option: --bogus' '$T/e-sb.out'"
run_as "$H1" app "$WRAP" setup upgrade --sf "$SFT1" </dev/null > "$T/e-su.out" 2>&1; rc=$?
ok "setup followed by a bare upgrade word is refused with exit 2" "[ $rc = 2 ] && grep -qF \"unexpected subcommand 'upgrade'\" '$T/e-su.out'"
run_as "$H1" app "$WRAP" install upgrade </dev/null > "$T/e-mix.out" 2>&1; rc=$?
ok "install followed by a bare upgrade word is refused with exit 2" "[ $rc = 2 ] && grep -qF \"unexpected subcommand 'upgrade'\" '$T/e-mix.out'"
run_as "$H1" app "$WRAP" upgrade add-repo </dev/null > "$T/e-mix2.out" 2>&1; rc=$?
ok "upgrade followed by a bare add-repo word is refused with exit 2" "[ $rc = 2 ] && grep -qF \"unexpected subcommand 'add-repo'\" '$T/e-mix2.out'"
run_as "$H1" app "$WRAP" upgrade update </dev/null > "$T/e-mix3.out" 2>&1; rc=$?
ok "upgrade followed by a bare update word is refused with exit 2" "[ $rc = 2 ] && grep -qF \"unexpected subcommand 'update'\" '$T/e-mix3.out'"
run_as "$H1" app "$WRAP" install update </dev/null > "$T/e-mix4.out" 2>&1; rc=$?
ok "install followed by a bare update word is refused with exit 2" "[ $rc = 2 ] && grep -qF \"unexpected subcommand 'update'\" '$T/e-mix4.out'"

echo "--- any current folder"
check_folders "help" "$H1" app help
check_folders "version" "$H1" app version
check_folders "install --dry-run" "$H1" app install --dry-run
check_folders "add-repo --dry-run" "$H1" other add-repo --dry-run
check_folders "upgrade --dry-run" "$H1" app upgrade --dry-run
check_folders "update --dry-run" "$H1" app update --dry-run
check_folders "doctor --offline" "$H1" app doctor --offline --sf "$SFT1"
check_folders "setup --dry-run" "$H1" app setup --dry-run --sf "$SFT1"
check_folders "report" "$H1" app report --sf "$SFT1" --out "$T/cwd-report.md"

echo "--- symbolic links and PATH"
mkdir -p "$T/links" "$T/h-sym1"
ln -s "../tpl/setup/orca-factory.sh" "$T/links/orca-factory"
run_as "$H1" app "$T/links/orca-factory" version </dev/null > "$T/s1-ver.out" 2>&1; rc=$?
ok "one-hop relative symlink: version names the real script path" "[ $rc = 0 ] && grep -qF 'orca-factory 0.1.0 ($T/tpl/setup/orca-factory.sh)' '$T/s1-ver.out'"
run_as "$T/h-sym1" app "$T/links/orca-factory" install --dry-run </dev/null > "$T/s1-inst.out" 2>&1; rc=$?
ok "one-hop relative symlink: install --dry-run names the right target" "[ $rc = 0 ] && grep -qF 'Target:           $T/h-sym1/.orca/software-factory' '$T/s1-inst.out'"
mkdir -p "$T/hop/bin" "$T/hop/Cellar/bin" "$T/h-sym2"
ln -s "$T/tpl/setup/orca-factory.sh" "$T/hop/Cellar/bin/orca-factory"
ln -s "../Cellar/bin/orca-factory" "$T/hop/bin/orca-factory"
run_as "$H1" app "$T/hop/bin/orca-factory" version </dev/null > "$T/s2-ver.out" 2>&1; rc=$?
ok "two-hop symlink: version names the real script path" "[ $rc = 0 ] && grep -qF 'orca-factory 0.1.0 ($T/tpl/setup/orca-factory.sh)' '$T/s2-ver.out'"
run_as "$T/h-sym2" app "$T/hop/bin/orca-factory" install --dry-run </dev/null > "$T/s2-inst.out" 2>&1; rc=$?
run_as "$T/h-sym2" app "$T/tpl/setup/init.sh" --dry-run </dev/null > "$T/s2-inst-direct.out" 2>&1
ok "two-hop symlink: install --dry-run names the right target and matches the template" "[ $rc = 0 ] && grep -qF 'Target:           $T/h-sym2/.orca/software-factory' '$T/s2-inst.out' && cmp -s '$T/s2-inst.out' '$T/s2-inst-direct.out'"
mkdir -p "$T/pathbin" "$T/othercwd" "$T/h-sym3"
ln -s "$T/tpl/setup/orca-factory.sh" "$T/pathbin/orca-factory"
( cd "$T/othercwd" && PATH="$T/pathbin:$PATH" run_as "$H1" app orca-factory version ) </dev/null > "$T/s3-ver.out" 2>&1; rc=$?
ok "bare name from PATH: version names the real script path" "[ $rc = 0 ] && grep -qF 'orca-factory 0.1.0 ($T/tpl/setup/orca-factory.sh)' '$T/s3-ver.out'"
( cd "$T/othercwd" && PATH="$T/pathbin:$PATH" run_as "$T/h-sym3" app orca-factory install --dry-run ) </dev/null > "$T/s3-inst.out" 2>&1; rc=$?
ok "bare name from PATH: install --dry-run names the right target" "[ $rc = 0 ] && grep -qF 'Target:           $T/h-sym3/.orca/software-factory' '$T/s3-inst.out'"

echo "--- script path forms"
( cd "$T/tpl/setup" && env HOME="$H1" bash orca-factory.sh help ) </dev/null > "$T/p-inside.out" 2>&1; rc=$?
ok "bash orca-factory.sh from inside setup/ prints help" "[ $rc = 0 ] && grep -q 'Usage: orca-factory' '$T/p-inside.out'"
( cd "$T/tpl" && CDPATH="$T/tpl" env HOME="$H1" setup/orca-factory.sh version ) </dev/null > "$T/p-cdpath.out" 2>&1; rc=$?
ok "setup/orca-factory.sh with CDPATH set prints both versions" "[ $rc = 0 ] && grep -qF 'orca-factory 0.1.0 ($T/tpl/setup/orca-factory.sh)' '$T/p-cdpath.out' && grep -qF 'installed factory 0.1.0 ($SFT1)' '$T/p-cdpath.out'"

echo "--- read-only own files"
make_template "$T/rotpl"
RO_WRAP="$T/rotpl/setup/orca-factory.sh"
find "$T/rotpl" | sort > "$T/ro.before"
chmod -R a-w "$T/rotpl"
run_as "$H1" app "$RO_WRAP" help </dev/null > "$T/ro-help.out" 2>&1; rc=$?
ok "read-only own files: help still works" "[ $rc = 0 ] && grep -q 'Usage: orca-factory' '$T/ro-help.out'"
run_as "$H1" app "$RO_WRAP" version </dev/null > "$T/ro-ver.out" 2>&1; rc=$?
ok "read-only own files: version still works and names the real path" "[ $rc = 0 ] && grep -qF 'orca-factory 0.1.0 ($RO_WRAP)' '$T/ro-ver.out'"
run_as "$H1" app "$RO_WRAP" doctor --offline --sf "$SFT1" </dev/null > "$T/ro-doc.out" 2>&1; rc=$?
run_as "$H1" app "$T/rotpl/setup/doctor.sh" --offline --sf "$SFT1" </dev/null > "$T/ro-doc-direct.out" 2>&1; drc=$?
ok "read-only own files: doctor --offline still works" "[ $rc = $drc ] && grep -q '^RESULT: ' '$T/ro-doc.out'"
H_RO="$T/h-ro"; mkdir -p "$H_RO"
run_as "$H_RO" app "$RO_WRAP" install --dry-run </dev/null > "$T/ro-inst.out" 2>&1; rc=$?
ok "read-only own files: install --dry-run still works" "[ $rc = 0 ] && grep -q 'dry run: would install' '$T/ro-inst.out'"
H_ROI="$T/h-ro-install"; mkdir -p "$H_ROI"; SFT_ROI="$H_ROI/.orca/software-factory"
run_as "$H_ROI" app "$RO_WRAP" install </dev/null > "$T/ro-install.out" 2>&1; rc=$?
ok "read-only own files: a real install succeeds" "[ $rc = 0 ] && [ -f '$SFT_ROI/snapshot/manifest.json' ]"
ok "read-only own files: installed scripts are writable and executable" "[ -w '$SFT_ROI/bin/merge.sh' ] && [ -x '$SFT_ROI/bin/merge.sh' ]"
find "$T/rotpl" | sort > "$T/ro.after"
ok "read-only own files: the command created no file in its own folder" "cmp -s '$T/ro.before' '$T/ro.after'"
chmod -R u+w "$T/rotpl"

echo "--- read-only template upgrade"
make_template "$T/ro2"
printf '0.2.0\n' > "$T/ro2/VERSION"
RO2_WRAP="$T/ro2/setup/orca-factory.sh"
find "$T/ro2" | sort > "$T/ro2.before"
chmod -R a-w "$T/ro2"
H_ROU="$T/h-ro-upgrade"; copy_home "$H1" "$H_ROU"; SFT_ROU="$H_ROU/.orca/software-factory"
cp "$SFT_ROU/intake-policy.json" "$T/ro-policy.before"
run_as "$H_ROU" app "$RO2_WRAP" upgrade --dry-run </dev/null > "$T/ro-up-dry.out" 2>&1; rc=$?
ok "read-only template: upgrade --dry-run exits 0 and reports" "[ $rc = 0 ] && grep -q 'dry run: ' '$T/ro-up-dry.out'"
ok "read-only template: upgrade --dry-run leaves the recorded version at 0.1.0" "[ \"\$(jq -r .version '$SFT_ROU/snapshot/manifest.json')\" = 0.1.0 ]"
run_as "$H_ROU" app "$RO2_WRAP" upgrade </dev/null > "$T/ro-up.out" 2>&1; rc=$?
ok "read-only template: upgrade exits 0" "[ $rc = 0 ] && grep -q 'Upgrade summary:' '$T/ro-up.out'"
ok "read-only template: upgrade advances the recorded version to 0.2.0" "[ \"\$(jq -r .version '$SFT_ROU/snapshot/manifest.json')\" = 0.2.0 ]"
ok "read-only template: upgraded scripts are writable and executable" "[ -w '$SFT_ROU/bin/merge.sh' ] && [ -x '$SFT_ROU/bin/merge.sh' ]"
ok "read-only template: upgrade keeps intake-policy.json byte-identical and leaves the template untouched" "cmp -s '$T/ro-policy.before' '$SFT_ROU/intake-policy.json' && find '$T/ro2' | sort | cmp -s - '$T/ro2.before'"
chmod -R u+w "$T/ro2"

echo "--- version"
run_as "$H1" app "$WRAP" version </dev/null > "$T/v-equal.out" 2>&1; rc=$?
ok "version exits 0 for equal versions" "[ $rc = 0 ]"
ok "version prints this command's version and path" "grep -qF 'orca-factory 0.1.0 ($WRAP)' '$T/v-equal.out'"
ok "version prints the installed factory version and folder" "grep -qF 'installed factory 0.1.0 ($SFT1)' '$T/v-equal.out'"
ok "version says both are the same version" "grep -qF 'This command and the installed factory are both 0.1.0.' '$T/v-equal.out'"
make_template "$T/tpl2"; printf '0.2.0\n' > "$T/tpl2/VERSION"
run_as "$H1" app "$T/tpl2/setup/orca-factory.sh" version </dev/null > "$T/v-diff.out" 2>&1; rc=$?
ok "version exits 0 when versions differ" "[ $rc = 0 ]"
ok "version prints both the installed 0.1.0 and the command 0.2.0" "grep -qF 'orca-factory 0.2.0 ($T/tpl2/setup/orca-factory.sh)' '$T/v-diff.out' && grep -qF 'installed factory 0.1.0 ($SFT1)' '$T/v-diff.out'"
ok "version reports the difference and names orca-factory upgrade" "grep -qF 'The installed factory is 0.1.0 and this command is 0.2.0. Next step: orca-factory upgrade' '$T/v-diff.out'"
H_NV="$T/h-nv"; copy_home "$H1" "$H_NV"; SFT_NV="$H_NV/.orca/software-factory"
jq 'del(.version)' "$SFT_NV/snapshot/manifest.json" > "$T/m-nv.json" && mv "$T/m-nv.json" "$SFT_NV/snapshot/manifest.json"
run_as "$H_NV" app "$WRAP" version </dev/null > "$T/v-nv.out" 2>&1; rc=$?
ok "version exits 0 for a manifest with no version" "[ $rc = 0 ]"
ok "version reports an unknown installed version and suggests upgrade" "grep -qF 'installed factory: unknown' '$T/v-nv.out' && grep -qF 'Next step: orca-factory upgrade' '$T/v-nv.out'"
H_INC="$T/h-inc"; copy_home "$H1" "$H_INC"; SFT_INC="$H_INC/.orca/software-factory"
jq '.version="0.1.0" | .incompleteVersion="0.2.0"' "$SFT_INC/snapshot/manifest.json" > "$T/m-inc.json" && mv "$T/m-inc.json" "$SFT_INC/snapshot/manifest.json"
run_as "$H_INC" app "$WRAP" version </dev/null > "$T/v-inc.out" 2>&1; rc=$?
ok "version exits 0 for an unfinished upgrade" "[ $rc = 0 ]"
ok "version reports the unfinished upgrade and tells the user to resolve conflicts and run it again" "grep -qF 'installed factory 0.1.0, upgrade to 0.2.0 not finished' '$T/v-inc.out' && grep -qF 'resolve the conflicts' '$T/v-inc.out' && grep -qF 'orca-factory upgrade again' '$T/v-inc.out'"
H_NONE="$T/h-none"; mkdir -p "$H_NONE"
run_as "$H_NONE" app "$WRAP" version </dev/null > "$T/v-none.out" 2>&1; rc=$?
ok "version exits 0 when no factory is installed" "[ $rc = 0 ]"
ok "version reports no install and suggests orca-factory install" "grep -qF 'installed factory: not installed ($H_NONE/.orca/software-factory)' '$T/v-none.out' && grep -qF 'Next step: orca-factory install' '$T/v-none.out'"
H_NOSNAP="$T/h-nosnap"; copy_home "$H1" "$H_NOSNAP"; SFT_NOSNAP="$H_NOSNAP/.orca/software-factory"
rm -rf "$SFT_NOSNAP/snapshot"
run_as "$H_NOSNAP" app "$WRAP" version </dev/null > "$T/v-nosnap.out" 2>&1; rc=$?
ok "version exits 0 for an existing factory without a snapshot" "[ $rc = 0 ]"
ok "version reports an unknown installed version for an existing factory without a snapshot" "grep -qF 'installed factory: unknown ($SFT_NOSNAP, older install with no snapshot/manifest.json)' '$T/v-nosnap.out'"
ok "version does not treat an existing factory without a snapshot as not installed" "! grep -qF 'not installed' '$T/v-nosnap.out' && ! grep -qF 'Next step: orca-factory install' '$T/v-nosnap.out'"
ok "version explains saving the policy and using install --force to recover a snapshot" "grep -qF 'save $SFT_NOSNAP/intake-policy.json' '$T/v-nosnap.out' && grep -qF 'orca-factory install --force' '$T/v-nosnap.out' && grep -qF 'backups/init-<timestamp>/' '$T/v-nosnap.out'"
run_as "$H_NOSNAP" app "$WRAP" upgrade </dev/null > "$T/v-nosnap-up.out" 2>&1; urc=$?
ok "an existing factory without a snapshot still refuses upgrade and suggests --force in the documented path" "[ $urc != 0 ] && grep -qF 'No install snapshot' '$T/v-nosnap-up.out' && grep -qF -- '--force' '$T/v-nosnap-up.out'"
make_template "$T/tpl-miss"; rm -f "$T/tpl-miss/VERSION"
run_as "$H1" app "$T/tpl-miss/setup/orca-factory.sh" version </dev/null > "$T/v-miss.out" 2>&1; rc=$?
ok "version exits 0 when VERSION is missing" "[ $rc = 0 ]"
ok "version reports a missing VERSION as unknown with no upgrade advice" "grep -qF 'orca-factory unknown ($T/tpl-miss/VERSION)' '$T/v-miss.out' && grep -qF 'installed factory 0.1.0 ($SFT1)' '$T/v-miss.out' && ! grep -q 'Next step' '$T/v-miss.out'"
make_template "$T/tpl-bad"; printf '1.2\n' > "$T/tpl-bad/VERSION"
run_as "$H1" app "$T/tpl-bad/setup/orca-factory.sh" version </dev/null > "$T/v-bad.out" 2>&1; rc=$?
ok "version exits 0 when VERSION is malformed" "[ $rc = 0 ]"
ok "version reports a malformed VERSION as unknown with no upgrade advice" "grep -qF 'orca-factory unknown ($T/tpl-bad/VERSION)' '$T/v-bad.out' && ! grep -q 'Next step' '$T/v-bad.out'"
mkdir -p "$T/minbin"
for c in bash sed dirname basename readlink; do p=$(command -v "$c"); ln -s "$p" "$T/minbin/$c"; done
( PATH="$T/minbin" HOME="$H1" "$WRAP" version ) </dev/null > "$T/v-nojq.out" 2>&1; rc=$?
ok "version exits 0 when jq is missing" "[ $rc = 0 ]"
ok "version still prints its own version and reports jq missing for the install" "grep -qF 'orca-factory 0.1.0 ($WRAP)' '$T/v-nojq.out' && grep -qF 'installed factory: unknown (jq is not installed)' '$T/v-nojq.out'"

echo "--- help"
run_as "$H1" app "$WRAP" help </dev/null > "$T/help.out" 2>&1; rc=$?
ok "help exits 0" "[ $rc = 0 ]"
for c in install add-repo upgrade update doctor setup report version help; do
  ok "help lists $c" "grep -qE '(^| )$c( |$)' '$T/help.out'"
done
run_as "$H1" app "$WRAP" </dev/null > "$T/help-none.out" 2>&1; rc=$?
ok "no arguments prints the same help and exits 0" "[ $rc = 0 ] && cmp -s '$T/help.out' '$T/help-none.out'"
run_as "$H1" app "$WRAP" --help </dev/null > "$T/help-dash.out" 2>&1; rc=$?
ok "--help prints the same help and exits 0" "[ $rc = 0 ] && cmp -s '$T/help.out' '$T/help-dash.out'"

echo "--- unknown command"
run_as "$H1" app "$WRAP" frobnicate </dev/null > "$T/unk.out" 2> "$T/unk.err"; rc=$?
ok "unknown command exits 2" "[ $rc = 2 ]"
ok "unknown command names the argument on stderr" "grep -qx 'unknown command: frobnicate' '$T/unk.err'"
ok "unknown command prints the help text on stderr" "grep -q '^Usage: orca-factory' '$T/unk.err' && grep -qE '(^| )version( |$)' '$T/unk.err'"
ok "unknown command prints nothing on stdout" "[ ! -s '$T/unk.out' ]"

echo "--- safety rules through the wrapper"
H_CLAIM="$T/h-claim"; copy_home "$H1" "$H_CLAIM"; SFT_CLAIM="$H_CLAIM/.orca/software-factory"
mkdir -p "$SFT_CLAIM/state/claims/DEV-1" "$SFT_CLAIM/state/running"
printf '%s\n' '{"issue":"DEV-1","repo":"acme/test-app","owner":"factory-lead","startedAt":"2026-01-01T00:00:00Z","attempts":0,"stage":"dev","stageStartedAt":"2026-01-01T00:00:00Z"}' > "$SFT_CLAIM/state/claims/DEV-1/state.json"
sleep 60 & claim_rp=$!
claim_st=$(LC_ALL=C TZ=UTC0 ps -o lstart= -p "$claim_rp" 2>/dev/null | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
jq -nc --argjson pid "$claim_rp" --arg startedAt "$claim_st" --arg script "active.sh" --arg at "$(date -u +%FT%TZ)" \
  '{pid:$pid,startedAt:$startedAt,script:$script,at:$at}' > "$SFT_CLAIM/state/running/$claim_rp.json"
run_as "$H_CLAIM" app "$WRAP" upgrade </dev/null > "$T/claim.out" 2>&1; rc=$?
kill "$claim_rp" 2>/dev/null; wait "$claim_rp" 2>/dev/null || true
rm -f "$SFT_CLAIM/state/running/$claim_rp.json"
ok "upgrade refuses with exit 3 while a factory script is running" "[ $rc = 3 ] && grep -q 'refusing: running work found' '$T/claim.out' && grep -q 'active.sh' '$T/claim.out'"
H_UP="$T/h-up"; copy_home "$H1" "$H_UP"; SFT_UP="$H_UP/.orca/software-factory"
cp "$SFT_UP/intake-policy.json" "$T/policy.before"
run_as "$H_UP" app "$T/tpl2/setup/orca-factory.sh" upgrade </dev/null > "$T/up.out" 2>&1; rc=$?
ok "upgrade through the wrapper exits 0" "[ $rc = 0 ] && grep -q 'Upgrade summary:' '$T/up.out'"
ok "upgrade advances the recorded version" "[ \"\$(jq -r .version '$SFT_UP/snapshot/manifest.json')\" = 0.2.0 ]"
ok "upgrade leaves intake-policy.json byte-identical" "cmp -s '$T/policy.before' '$SFT_UP/intake-policy.json' && grep -q 'The policy was not changed.' '$T/up.out'"

echo "--- repository shape"
ok "setup/orca-factory.sh exists and is executable" "[ -x '$D/setup/orca-factory.sh' ]"
ok "setup/lib-version.sh exists" "[ -f '$D/setup/lib-version.sh' ]"
make_template "$T/tpl-broken"; rm -f "$T/tpl-broken/setup/init.sh"
run_as "$H1" app "$T/tpl-broken/setup/orca-factory.sh" help </dev/null > "$T/broken.out" 2>&1; rc=$?
ok "a broken install exits 1 with a readable message naming the root" "[ $rc = 1 ] && grep -qF 'broken install at $T/tpl-broken' '$T/broken.out'"
make_template "$T/tpl-broken-setup"; rm -f "$T/tpl-broken-setup/setup/setup.sh"
run_as "$H1" app "$T/tpl-broken-setup/setup/orca-factory.sh" help </dev/null > "$T/broken-setup.out" 2>&1; rc=$?
ok "a broken install missing setup/setup.sh exits 1 with a readable message naming the root" "[ $rc = 1 ] && grep -qF 'broken install at $T/tpl-broken-setup' '$T/broken-setup.out'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
