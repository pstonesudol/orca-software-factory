#!/bin/bash
# tests/upgrade-suite.sh [REPO_DIR]
# Stub test suite for setup/init.sh upgrade. Uses a fake HOME, a temporary copy of the
# template as a git repo, and stub gh and orca in a temp folder that is deleted at the end.
# It never touches your real ~/.orca, your real gh or orca, or the network. Exit 0 only if every test passes.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-upgrade-suite.XXXXXX") || exit 2
. "$(dirname "$0")/portable.sh" || exit 2
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/checkout" "$T/template/docs" "$T/template/policy" "$T/template/ofs"
printf '#!/bin/bash\n[ "$1 $2" = "auth status" ] && exit 0\necho stub\n' > "$T/stub/gh"
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
if [ "$1 $2" = "orchestration worker-show" ]; then
  shift 2; d=""
  while [ $# -gt 0 ]; do case "$1" in --dispatch) d=${2:-}; shift;; esac; shift; done
  if [ -n "${STUB_SCAN_MARKER:-}" ]; then
    if [ -n "${STUB_SCAN_LOCK:-}" ] && [ -x "${STUB_SCAN_LOCK}" ]; then
      "${STUB_SCAN_LOCK}" show install > "$STUB_SCAN_MARKER" 2>/dev/null || echo none > "$STUB_SCAN_MARKER"
    else
      echo no-lock > "$STUB_SCAN_MARKER"
    fi
  fi
  if [ -n "${STUB_WORKER_SLEEP:-}" ] && [ "$d" = "${STUB_WORKER_SLEEP_DISPATCH:-}" ]; then
    : > "${STUB_WORKER_SLEEP_MARKER:-/dev/null}"
    sleep "$STUB_WORKER_SLEEP"
  fi
  case "$d" in
    *settled*)
      printf '{"ok":true,"result":{"worker":{"dispatchId":"%s","state":"succeeded","stage":"settled"},"projection":{"stage":{"detail":"settled"}}}}' "$d"; exit 0;;
    *live*)
      printf '{"ok":true,"result":{"worker":{"dispatchId":"%s","state":"ready","stage":"running"},"projection":{"stage":{"detail":"running"}}}}' "$d"; exit 0;;
    *unknown*)
      printf '{"ok":true,"result":{}}'; exit 0;;
  esac
  echo "stub orca unexpected: $*" >&2; exit 1
fi
[ "$1 $2" = "auth status" ] && exit 0
echo stub
EOF
chmod +x "$T/stub/gh" "$T/stub/orca"
export PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
if command -v shasum >/dev/null 2>&1; then SHA="shasum -a 256"
elif command -v sha256sum >/dev/null 2>&1; then SHA="sha256sum"
else echo "missing required command: shasum or sha256sum" >&2; exit 2
fi
for p in setup bin shim prechecks automations bots; do copy_tree "$D/$p" "$T/template/$p" || exit 2; done
copy_tree "$D/ofs/scorers" "$T/template/ofs/scorers" || exit 2
cp "$D/docs/PLAYBOOK.md" "$T/template/docs/PLAYBOOK.md" || exit 2
copy_tree "$D/docs/playbook" "$T/template/docs/playbook" || exit 2
copy_tree "$D/policy/." "$T/template/policy/" || exit 2
cp "$D/VERSION" "$T/template/VERSION" || exit 2
git_init_fast "$T/template" || exit 2
git -C "$T/template" add -A || exit 2
git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qm initial || exit 2
BASE_SHA=$(git -C "$T/template" rev-parse HEAD)

pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
fresh() {
  export HOME="$T/$1"; rm -rf "$HOME"; mkdir -p "$HOME"; SFT="$HOME/.orca/software-factory"
  git -C "$T/template" reset -q --hard "$BASE_SHA" && git -C "$T/template" clean -fdq || exit 2
}
base() { env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/checkout" CHECKS_RE='^(build|test)' "$@"; }
BASEHOME="$T/base-home"
install() {
  if [ ! -d "$BASEHOME" ]; then
    base "$T/template/setup/init.sh" </dev/null >"$T/install.log" 2>&1 || { cat "$T/install.log" >&2; return 1; }
    copy_tree "$HOME" "$BASEHOME" || return 1
  else
    rm -rf "$HOME"
    copy_tree "$BASEHOME" "$HOME" || return 1
  fi
}
upgrade() { "$T/template/setup/init.sh" upgrade "$@" </dev/null; }
strict_scan_names() { bash -c '. "$1/setup/lib-running.sh"; scan_running_work "$2"; printf "%s\n" "$RUNNING_NAMES"' _ "$T/template" "$SFT"; }
snap() { tree_stat "$HOME" | awk '$1 != "./.orca/software-factory/state/locks"' | $SHA | cut -c1-16; }
commit() { git -C "$T/template" add -A && git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qm "$1"; }
append_line() { printf '%s\n' "$2" >> "$T/template/$1"; commit "$3"; }
insert_line2() { awk -v line="$2" 'NR==2{print line}1' "$T/template/$1" > "$T/edit.tmp" && mv "$T/edit.tmp" "$T/template/$1"; commit "$3"; }
replace_line() { awk -v n="$2" -v line="$3" 'NR==n{print line; next}1' "$T/template/$1" > "$T/edit.tmp" && mv "$T/edit.tmp" "$T/template/$1"; commit "$4"; }
swap_line() { awk -v old="$2" -v line="$3" '$0==old{print line; next}1' "$T/template/$1" > "$T/edit.tmp" && mv "$T/edit.tmp" "$T/template/$1"; commit "$4"; }

echo "--- clean upgrade"
fresh h1
install
cp "$SFT/intake-policy.json" "$T/pol1.before"
old_commit=$(jq -r .templateCommit "$SFT/snapshot/manifest.json")
printf '0.2.0\n' > "$T/template/VERSION"
append_line bin/merge.sh '# TEMPLATE CLEAN UPGRADE' "template clean change"
new_commit=$(git -C "$T/template" rev-parse HEAD)
upgrade >"$T/u1" 2>&1; rc=$?
ok "clean upgrade exits 0" "[ $rc = 0 ]"
ok "clean upgrade updates installed file and snapshot copy" "grep -q 'TEMPLATE CLEAN UPGRADE' '$SFT/bin/merge.sh' && grep -q 'TEMPLATE CLEAN UPGRADE' '$SFT/snapshot/bin/merge.sh'"
ok "clean upgrade backs up the previous file first" "ls '$SFT'/backups/upgrade-*/bin/merge.sh >/dev/null 2>&1 && ! grep -q 'TEMPLATE CLEAN UPGRADE' '$SFT'/backups/upgrade-*/bin/merge.sh"
ok "manifest has the new templateCommit and the new checksum" "[ \"\$(jq -r .templateCommit '$SFT/snapshot/manifest.json')\" = '$new_commit' ] && [ \"\$(jq -r .templateCommit '$SFT/snapshot/manifest.json')\" != '$old_commit' ] && [ \"\$(jq -r '.files[\"bin/merge.sh\"]' '$SFT/snapshot/manifest.json')\" = \"\$($SHA '$SFT/bin/merge.sh' | cut -d' ' -f1)\" ]"
ok "clean upgrade records the new template version" "[ \"\$(jq -r .version '$SFT/snapshot/manifest.json')\" = 0.2.0 ]"
ok "clean upgrade preserves the executable bit" "[ -x '$SFT/bin/merge.sh' ] && [ -x '$SFT/snapshot/bin/merge.sh' ]"
ok "clean upgrade leaves policy bytes unchanged" "cmp '$T/pol1.before' '$SFT/intake-policy.json'"

echo "--- playbook topic file edit carries over and refreshes the snapshot"
fresh h20
install
cp "$SFT/playbook/merge.md" "$T/playbook-merge.before"
append_line docs/playbook/merge.md '# TEMPLATE PLAYBOOK TOPIC CHANGE' "template playbook topic change"
upgrade >"$T/u20" 2>&1; rc=$?
ok "topic file upgrade exits 0" "[ $rc = 0 ]"
ok "the changed playbook topic file is installed and refreshed in the snapshot" "grep -q 'TEMPLATE PLAYBOOK TOPIC CHANGE' '$SFT/playbook/merge.md' && grep -q 'TEMPLATE PLAYBOOK TOPIC CHANGE' '$SFT/snapshot/playbook/merge.md'"
ok "the prior playbook topic file is backed up before the upgrade" "ls '$SFT'/backups/upgrade-*/playbook/merge.md >/dev/null 2>&1 && cmp '$T/playbook-merge.before' '$SFT'/backups/upgrade-*/playbook/merge.md"
ok "the manifest records the refreshed playbook topic checksum" "[ \"\$(jq -r '.files[\"playbook/merge.md\"]' '$SFT/snapshot/manifest.json')\" = \"\$($SHA '$SFT/snapshot/playbook/merge.md' | cut -d' ' -f1)\" ]"

echo "--- kept local edit"
fresh h2
install
cp "$SFT/intake-policy.json" "$T/pol2.before"
printf '%s\n' '# LOCAL EDIT KEPT' >> "$SFT/bin/merge.sh"
insert_line2 bin/merge.sh '# TEMPLATE EDIT NEAR TOP' "template nearby change"
upgrade >"$T/u2" 2>&1; rc=$?
ok "clean three-way merge exits 0" "[ $rc = 0 ]"
ok "local edit survived the three-way merge" "grep -q 'LOCAL EDIT KEPT' '$SFT/bin/merge.sh'"
ok "template change was also applied" "grep -q 'TEMPLATE EDIT NEAR TOP' '$SFT/bin/merge.sh'"
ok "backup holds the pre-upgrade file with the local edit" "ls '$SFT'/backups/upgrade-*/bin/merge.sh >/dev/null 2>&1 && grep -q 'LOCAL EDIT KEPT' '$SFT'/backups/upgrade-*/bin/merge.sh && ! grep -q 'TEMPLATE EDIT NEAR TOP' '$SFT'/backups/upgrade-*/bin/merge.sh"
ok "snapshot copy is the rendered template, not the local merge" "grep -q 'TEMPLATE EDIT NEAR TOP' '$SFT/snapshot/bin/merge.sh' && ! grep -q 'LOCAL EDIT KEPT' '$SFT/snapshot/bin/merge.sh'"
ok "kept local edit policy untouched" "cmp '$T/pol2.before' '$SFT/intake-policy.json'"
insert_line2 bin/merge.sh '# TEMPLATE SECOND UPGRADE' "template second upgrade"
upgrade >"$T/u2b" 2>&1; rc=$?
ok "second upgrade exits 0" "[ $rc = 0 ]"
ok "local edit survives the next upgrade against the template base" "grep -q 'LOCAL EDIT KEPT' '$SFT/bin/merge.sh'"
ok "both template changes are applied after the second upgrade" "grep -q 'TEMPLATE EDIT NEAR TOP' '$SFT/bin/merge.sh' && grep -q 'TEMPLATE SECOND UPGRADE' '$SFT/bin/merge.sh'"
ok "snapshot stays the rendered template after the second upgrade" "grep -q 'TEMPLATE SECOND UPGRADE' '$SFT/snapshot/bin/merge.sh' && ! grep -q 'LOCAL EDIT KEPT' '$SFT/snapshot/bin/merge.sh'"

echo "--- upstream adopts local edit"
fresh h10
install
cp "$SFT/intake-policy.json" "$T/pol10.before"
printf '%s\n' '# ADOPTED LOCAL LINE' >> "$SFT/bin/merge.sh"
cp "$SFT/bin/merge.sh" "$T/merge10.before"
cp "$SFT/snapshot/bin/merge.sh" "$T/snapmerge10.before"
old_commit=$(jq -r .templateCommit "$SFT/snapshot/manifest.json")
append_line bin/merge.sh '# ADOPTED LOCAL LINE' "template adopts local line"
adopt_commit=$(git -C "$T/template" rev-parse HEAD)
S0=$(snap)
upgrade --dry-run >"$T/u10dry" 2>&1; rc=$?
ok "dry run reports the snapshot-only refresh" "[ $rc = 0 ] && grep -q 'WOULD REFRESH SNAPSHOT bin/merge.sh' '$T/u10dry'"
ok "dry run snapshot refresh changes nothing and makes no backup" "[ \"\$(snap)\" = '$S0' ] && cmp '$T/merge10.before' '$SFT/bin/merge.sh' && cmp '$T/snapmerge10.before' '$SFT/snapshot/bin/merge.sh' && [ \"\$(jq -r .templateCommit '$SFT/snapshot/manifest.json')\" = '$old_commit' ]"
upgrade >"$T/u10" 2>&1; rc=$?
ok "upstream-adopted upgrade exits 0" "[ $rc = 0 ]"
ok "upstream-adopted installed file stays unchanged" "cmp '$T/merge10.before' '$SFT/bin/merge.sh'"
ok "upstream-adopted upgrade makes no backup" "[ -z \"\$(ls '$SFT/backups' 2>/dev/null)\" ]"
ok "upstream-adopted snapshot advances to the new template" "grep -q 'ADOPTED LOCAL LINE' '$SFT/snapshot/bin/merge.sh' && [ \"\$(jq -r .templateCommit '$SFT/snapshot/manifest.json')\" = '$adopt_commit' ] && [ \"\$(jq -r .templateCommit '$SFT/snapshot/manifest.json')\" != '$old_commit' ] && [ \"\$(jq -r '.files[\"bin/merge.sh\"]' '$SFT/snapshot/manifest.json')\" = \"\$($SHA '$SFT/snapshot/bin/merge.sh' | cut -d' ' -f1)\" ]"
swap_line bin/merge.sh '# ADOPTED LOCAL LINE' '# ADOPTED AND REVISED LINE' "template revises adopted line"
upgrade >"$T/u10b" 2>&1; rc=$?
ok "next upgrade after snapshot refresh exits 0" "[ $rc = 0 ]"
ok "template revision applies cleanly to the adopted line" "grep -q 'ADOPTED AND REVISED LINE' '$SFT/bin/merge.sh' && ! grep -q 'ADOPTED LOCAL LINE' '$SFT/bin/merge.sh'"
ok "snapshot advances again with the revised template" "grep -q 'ADOPTED AND REVISED LINE' '$SFT/snapshot/bin/merge.sh'"
ok "upstream-adopted policy untouched" "cmp '$T/pol10.before' '$SFT/intake-policy.json'"

echo "--- conflict"
fresh h3
install
cp "$SFT/intake-policy.json" "$T/pol3.before"
cp "$SFT/snapshot/bin/merge.sh" "$T/snapmerge3.before"
installed_version=$(jq -r .version "$SFT/snapshot/manifest.json")
awk 'NR==2{print "# LOCAL CONFLICT LINE"; next}1' "$SFT/bin/merge.sh" > "$T/merge3.local" && cp "$T/merge3.local" "$SFT/bin/merge.sh"
printf '0.2.1\n' > "$T/template/VERSION"
replace_line bin/merge.sh 2 '# TEMPLATE CONFLICT LINE' "template conflict change"
append_line prechecks/precheck-health.sh '# TEMPLATE OTHER CHANGE' "template other change"
upgrade >"$T/u3" 2>&1; rc=$?
ok "conflict upgrade reports nonzero" "[ $rc = 1 ]"
ok "conflict file is left unchanged" "cmp '$T/merge3.local' '$SFT/bin/merge.sh'"
ok "conflict is reported with path and marker" "grep -q 'CONFLICT bin/merge.sh' '$T/u3'"
ok "conflict file was not backed up as replaced" "! ls '$SFT'/backups/upgrade-*/bin/merge.sh >/dev/null 2>&1"
ok "conflict snapshot base stays old" "cmp '$T/snapmerge3.before' '$SFT/snapshot/bin/merge.sh'"
ok "other clean file still upgrades and is backed up" "grep -q 'TEMPLATE OTHER CHANGE' '$SFT/precheck-health.sh' && ls '$SFT'/backups/upgrade-*/precheck-health.sh >/dev/null 2>&1"
ok "manifest updates only the upgraded snapshot file" "grep -q 'TEMPLATE OTHER CHANGE' '$SFT/snapshot/precheck-health.sh' && [ \"\$(jq -r '.files[\"precheck-health.sh\"]' '$SFT/snapshot/manifest.json')\" = \"\$($SHA '$SFT/snapshot/precheck-health.sh' | cut -d' ' -f1)\" ] && [ \"\$(jq -r '.files[\"bin/merge.sh\"]' '$SFT/snapshot/manifest.json')\" = \"\$($SHA '$T/snapmerge3.before' | cut -d' ' -f1)\" ]"
ok "conflict policy untouched" "cmp '$T/pol3.before' '$SFT/intake-policy.json'"
ok "conflict upgrade keeps the previously recorded version" "[ -n '$installed_version' ] && [ \"\$(jq -r .version '$SFT/snapshot/manifest.json')\" = '$installed_version' ] && [ '$installed_version' != 0.2.1 ]"
ok "conflict upgrade records the incoming version as incomplete" "[ \"\$(jq -r .incompleteVersion '$SFT/snapshot/manifest.json')\" = 0.2.1 ]"
ok "conflict upgrade reports that the version was not advanced" "grep -q 'Version not advanced: 1 conflict(s) left; the install still records $installed_version' '$T/u3'"
cp "$SFT/snapshot/bin/merge.sh" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
upgrade >"$T/u3b" 2>&1; rc=$?
ok "later clean upgrade after conflicts exits 0" "[ $rc = 0 ]"
ok "later clean upgrade records the new version and clears the incomplete entry" "[ \"\$(jq -r .version '$SFT/snapshot/manifest.json')\" = 0.2.1 ] && [ \"\$(jq -r .incompleteVersion '$SFT/snapshot/manifest.json')\" = '' ]"

echo "--- missing snapshot"
fresh h4
install
cp "$SFT/intake-policy.json" "$T/pol4.before"
cp "$SFT/bin/merge.sh" "$T/merge4.before"
append_line bin/merge.sh '# TEMPLATE MISSING SNAP CHANGE' "template missing snapshot change"
rm -rf "$SFT/snapshot"
S0=$(snap)
upgrade >"$T/u4" 2>&1; rc=$?
ok "missing snapshot exits nonzero" "[ $rc = 1 ]"
ok "missing snapshot reports the differing file" "grep -q 'DIFF    bin/merge.sh' '$T/u4'"
ok "missing snapshot tells the user to run --force" "grep -q 'setup/init.sh --force' '$T/u4'"
ok "missing snapshot overwrote nothing" "cmp '$T/merge4.before' '$SFT/bin/merge.sh' && [ ! -e '$SFT/snapshot' ]"
ok "missing snapshot wrote no file in home" "[ \"\$(snap)\" = '$S0' ]"
ok "missing snapshot policy untouched" "cmp '$T/pol4.before' '$SFT/intake-policy.json'"

echo "--- active claim with a live worker does not block"
fresh h5
install
cp "$SFT/intake-policy.json" "$T/pol5.before"
mkdir -p "$SFT/state/claims/test-app/ENG-1"
printf '%s\n' '{"issue":"ENG-1","repo":"acme/test-app","owner":"factory-lead","startedAt":"2026-01-01T00:00:00Z","attempts":0,"stage":"dev","stageStartedAt":"2026-01-01T00:00:00Z","dispatchId":"disp-live-1"}' > "$SFT/state/claims/test-app/ENG-1/state.json"
cp "$SFT/state/claims/test-app/ENG-1/state.json" "$T/claim5.before"
append_line bin/merge.sh '# TEMPLATE CLAIM CHANGE' "template claim change"
upgrade >"$T/u5" 2>&1; rc=$?
if [ "$rc" != 0 ]; then cat "$T/u5" >&2; fi
ok "a claim with a live worker and no running script lets upgrade through" "[ $rc = 0 ] && grep -q 'TEMPLATE CLAIM CHANGE' '$SFT/bin/merge.sh'"
ok "the upgrade reports scripts mode and does not wait for the claim" "grep -q 'running work scan mode: scripts' '$T/u5' && grep -q 'active claim(s) not waited for: ENG-1' '$T/u5'"
ok "the claim state.json is byte identical after upgrade" "cmp '$T/claim5.before' '$SFT/state/claims/test-app/ENG-1/state.json'"
ok "the upgrade leaves no replacement marker" "[ ! -e '$SFT/state/replacing.json' ]"
ok "active claim upgrade policy untouched" "cmp '$T/pol5.before' '$SFT/intake-policy.json'"

echo "--- active claim in another repository"
fresh h9
install
base env PROJECT_NAME="Other App" GITHUB_REPO=acme/other-app "$T/template/setup/init.sh" add-repo </dev/null >"$T/add9" 2>&1 || { cat "$T/add9" >&2; exit 2; }
cp "$SFT/intake-policy.json" "$T/pol9.before"
mkdir -p "$SFT/state/claims/other-app/ENG-2"
printf '%s\n' '{"issue":"ENG-2","repo":"acme/other-app","owner":"factory-lead","startedAt":"2026-01-01T00:00:00Z","attempts":0,"stage":"dev","stageStartedAt":"2026-01-01T00:00:00Z","dispatchId":"disp-live-2"}' > "$SFT/state/claims/other-app/ENG-2/state.json"
cp "$SFT/state/claims/other-app/ENG-2/state.json" "$T/claim9.before"
append_line bin/merge.sh '# TEMPLATE OTHER REPO CLAIM CHANGE' "template other repo claim change"
mkdir -p "$SFT/state/claims/test-app"
FACTORY_PROJECT="Test App" upgrade >"$T/u9" 2>&1; rc=$?
if [ "$rc" != 0 ]; then cat "$T/u9" >&2; fi
ok "other repo active claim does not block upgrade even when FACTORY_PROJECT selects this repo" "[ $rc = 0 ] && grep -q 'TEMPLATE OTHER REPO CLAIM CHANGE' '$SFT/bin/merge.sh' && grep -q 'active claim(s) not waited for: ENG-2' '$T/u9'"
ok "the other repo claim state.json is byte identical" "cmp '$T/claim9.before' '$SFT/state/claims/other-app/ENG-2/state.json'"
ok "other repo claim policy untouched" "cmp '$T/pol9.before' '$SFT/intake-policy.json'"

echo "--- active claim in an excluded repository"
fresh h11
install
base env PROJECT_NAME="Other App" GITHUB_REPO=acme/other-app "$T/template/setup/init.sh" add-repo </dev/null >"$T/add11" 2>&1 || { cat "$T/add11" >&2; exit 2; }
jq '.linear.excludedProjects = ["Other App"]' "$SFT/intake-policy.json" > "$T/pol11.tmp" && mv "$T/pol11.tmp" "$SFT/intake-policy.json"
cp "$SFT/intake-policy.json" "$T/pol11.before"
mkdir -p "$SFT/state/claims/other-app/ENG-3"
printf '%s\n' '{"issue":"ENG-3","repo":"acme/other-app","owner":"factory-lead","startedAt":"2026-01-01T00:00:00Z","attempts":0,"stage":"dev","stageStartedAt":"2026-01-01T00:00:00Z","dispatchId":"disp-live-3"}' > "$SFT/state/claims/other-app/ENG-3/state.json"
cp "$SFT/state/claims/other-app/ENG-3/state.json" "$T/claim11.before"
append_line bin/merge.sh '# TEMPLATE EXCLUDED CLAIM CHANGE' "template excluded repo claim change"
upgrade >"$T/u11" 2>&1; rc=$?
if [ "$rc" != 0 ]; then cat "$T/u11" >&2; fi
ok "active claim in an excluded repository does not block upgrade" "[ $rc = 0 ] && grep -q 'TEMPLATE EXCLUDED CLAIM CHANGE' '$SFT/bin/merge.sh' && grep -q 'active claim(s) not waited for: ENG-3' '$T/u11'"
ok "excluded repo claim state.json is byte identical" "cmp '$T/claim11.before' '$SFT/state/claims/other-app/ENG-3/state.json'"
ok "excluded repo claim policy untouched" "cmp '$T/pol11.before' '$SFT/intake-policy.json'"

echo "--- parked and awaiting-approval claims do not block"
fresh h15
install
cp "$SFT/intake-policy.json" "$T/pol15.before"
mkdir -p "$SFT/state/claims/test-app/ENG-15"
printf '%s\n' '{"issue":"ENG-15","repo":"acme/test-app","stage":"spec","onHold":true}' > "$SFT/state/claims/test-app/ENG-15/state.json"
append_line bin/merge.sh '# TEMPLATE PARKED CHANGE' "template parked change"
upgrade >"$T/u15" 2>&1; rc=$?
ok "parked claim with no live worker does not block upgrade" "[ $rc = 0 ] && grep -q 'TEMPLATE PARKED CHANGE' '$SFT/bin/merge.sh'"
ok "parked claim that did not block is named in an informational line" "grep -q 'parked claim(s) skipped' '$T/u15' && grep -q 'ENG-15' '$T/u15'"
ok "parked claim upgrade leaves policy bytes unchanged" "cmp '$T/pol15.before' '$SFT/intake-policy.json'"

echo "--- awaiting-approval claim with no live worker does not block"
fresh h16
install
mkdir -p "$SFT/state/claims/test-app/ENG-16"
printf '%s\n' '{"issue":"ENG-16","repo":"acme/test-app","stage":"awaiting-approval","prNumber":12}' > "$SFT/state/claims/test-app/ENG-16/state.json"
append_line bin/merge.sh '# TEMPLATE AWAITING CHANGE' "template awaiting change"
upgrade >"$T/u16" 2>&1; rc=$?
ok "awaiting-approval claim with no live worker does not block upgrade" "[ $rc = 0 ] && grep -q 'TEMPLATE AWAITING CHANGE' '$SFT/bin/merge.sh'"
ok "awaiting-approval claim that did not block is named in an informational line" "grep -q 'parked claim(s) skipped' '$T/u16' && grep -q 'ENG-16' '$T/u16'"

echo "--- parked claim with a live worker does not block"
fresh h17
install
mkdir -p "$SFT/state/claims/test-app/ENG-17"
printf '%s\n' '{"issue":"ENG-17","repo":"acme/test-app","stage":"spec","onHold":true,"dispatchId":"disp-17"}' > "$SFT/state/claims/test-app/ENG-17/state.json"
cp "$SFT/state/claims/test-app/ENG-17/state.json" "$T/claim17.before"
append_line bin/merge.sh '# TEMPLATE PARKED LIVE CHANGE' "template parked live change"
upgrade >"$T/u17" 2>&1; rc=$?
if [ "$rc" != 0 ]; then cat "$T/u17" >&2; fi
ok "parked claim with a live dispatchId does not block upgrade" "[ $rc = 0 ] && grep -q 'TEMPLATE PARKED LIVE CHANGE' '$SFT/bin/merge.sh'"
ok "the parked live claim state.json is byte identical" "cmp '$T/claim17.before' '$SFT/state/claims/test-app/ENG-17/state.json'"

echo "--- a stopped dispatch on a parked claim does not block"
fresh h17b
install
mkdir -p "$SFT/state/claims/test-app/ENG-17B"
printf '%s\n' '{"issue":"ENG-17B","repo":"acme/test-app","stage":"spec","onHold":true,"dispatchId":"disp-17b","stoppedDispatchId":"disp-17b"}' > "$SFT/state/claims/test-app/ENG-17B/state.json"
append_line bin/merge.sh '# TEMPLATE PARKED STOPPED CHANGE' "template parked stopped change"
upgrade >"$T/u17b" 2>&1; rc=$?
ok "parked claim whose worker is recorded stopped does not block upgrade" "[ $rc = 0 ] && grep -q 'TEMPLATE PARKED STOPPED CHANGE' '$SFT/bin/merge.sh'"

echo "--- a pending stale dispatch on a parked claim does not block"
fresh h17c
install
mkdir -p "$SFT/state/claims/test-app/ENG-17C"
printf '%s\n' '{"issue":"ENG-17C","repo":"acme/test-app","stage":"spec","onHold":true,"dispatchId":"disp-new","stoppedDispatchId":"disp-new","staleDispatchIds":["disp-old"]}' > "$SFT/state/claims/test-app/ENG-17C/state.json"
strict_stale=$(strict_scan_names)
ok "strict mode still names a parked claim with a live staleDispatchIds worker" "printf '%s\n' '$strict_stale' | tr ' ' '\n' | grep -qx 'ENG-17C'"
append_line bin/merge.sh '# TEMPLATE STALE DISPATCH CHANGE' "template stale dispatch change"
upgrade >"$T/u17c" 2>&1; rc=$?
if [ "$rc" != 0 ]; then cat "$T/u17c" >&2; fi
ok "parked claim with a pending staleDispatchIds worker does not block upgrade" "[ $rc = 0 ] && grep -q 'TEMPLATE STALE DISPATCH CHANGE' '$SFT/bin/merge.sh'"
printf '%s\n' '{"issue":"ENG-17C","repo":"acme/test-app","stage":"spec","onHold":true,"staleDispatchId":"disp-ancient"}' > "$SFT/state/claims/test-app/ENG-17C/state.json"
strict_singular=$(strict_scan_names)
ok "strict mode still names a parked claim with a live singular staleDispatchId worker" "printf '%s\n' '$strict_singular' | tr ' ' '\n' | grep -qx 'ENG-17C'"
upgrade >"$T/u17d" 2>&1; rc=$?
ok "parked claim with a pending singular staleDispatchId worker does not block upgrade" "[ $rc = 0 ]"
rm -rf "$SFT/state/claims/test-app/ENG-17C"
upgrade >"$T/u17e" 2>&1; rc=$?
ok "after the stale dispatch is cleared the parked claim upgrade succeeds" "[ $rc = 0 ] && grep -q 'TEMPLATE STALE DISPATCH CHANGE' '$SFT/bin/merge.sh'"

echo "--- parked claim with a finished worker does not block"
fresh h19
install
mkdir -p "$SFT/state/claims/test-app/ENG-19"
printf '%s\n' '{"issue":"ENG-19","repo":"acme/test-app","stage":"spec","onHold":true,"dispatchId":"disp-settled-19"}' > "$SFT/state/claims/test-app/ENG-19/state.json"
append_line bin/merge.sh '# TEMPLATE PARKED FINISHED CHANGE' "template parked finished change"
upgrade >"$T/u19" 2>&1; rc=$?
ok "parked claim with a finished unrecorded worker does not block upgrade" "[ $rc = 0 ] && grep -q 'TEMPLATE PARKED FINISHED CHANGE' '$SFT/bin/merge.sh'"
ok "parked finished-worker claim is named in the informational line" "grep -q 'parked claim(s) skipped' '$T/u19' && grep -q 'ENG-19' '$T/u19'"
strict_settled=$(strict_scan_names)
ok "strict mode still skips a parked claim with a settled worker" "! printf '%s\n' '$strict_settled' | tr ' ' '\n' | grep -qx 'ENG-19'"

echo "--- parked claim with unreadable, unknown or live worker does not block in scripts mode"
fresh h20
install
append_line bin/merge.sh '# TEMPLATE WORKER UNKNOWN CHANGE' "template worker unknown change"
mkdir -p "$SFT/state/claims/test-app/ENG-20"
printf '%s\n' '{"issue":"ENG-20","repo":"acme/test-app","stage":"spec","onHold":true,"dispatchId":"disp-unreadable-20"}' > "$SFT/state/claims/test-app/ENG-20/state.json"
strict_unreadable=$(strict_scan_names)
ok "strict mode still names a parked claim with an unreadable worker state" "printf '%s\n' '$strict_unreadable' | tr ' ' '\n' | grep -qx 'ENG-20'"
upgrade >"$T/u20a" 2>&1; rc=$?
if [ "$rc" != 0 ]; then cat "$T/u20a" >&2; fi
ok "parked claim with an unreadable worker state does not block in scripts mode" "[ $rc = 0 ] && grep -q 'TEMPLATE WORKER UNKNOWN CHANGE' '$SFT/bin/merge.sh'"
printf '%s\n' '{"issue":"ENG-20","repo":"acme/test-app","stage":"spec","onHold":true,"dispatchId":"disp-unknown-20"}' > "$SFT/state/claims/test-app/ENG-20/state.json"
strict_unknown=$(strict_scan_names)
ok "strict mode still names a parked claim with an unknown worker state" "printf '%s\n' '$strict_unknown' | tr ' ' '\n' | grep -qx 'ENG-20'"
upgrade >"$T/u20b" 2>&1; rc=$?
ok "parked claim with an unknown worker state does not block in scripts mode" "[ $rc = 0 ]"
printf '%s\n' '{"issue":"ENG-20","repo":"acme/test-app","stage":"spec","onHold":true,"dispatchId":"disp-live-20"}' > "$SFT/state/claims/test-app/ENG-20/state.json"
strict_live=$(strict_scan_names)
ok "strict mode still names a parked claim with a live worker" "printf '%s\n' '$strict_live' | tr ' ' '\n' | grep -qx 'ENG-20'"
upgrade >"$T/u20c" 2>&1; rc=$?
ok "parked claim with a live worker does not block in scripts mode" "[ $rc = 0 ]"

echo "--- a live recorded script refuses upgrade and is named"
fresh h23
install
append_line bin/merge.sh '# TEMPLATE LIVE SCRIPT CHANGE' "template live script change"
cp "$SFT/bin/merge.sh" "$T/merge23.before"
sleep 30 & rpid=$!
rstart=$(LC_ALL=C TZ=UTC0 ps -o lstart= -p "$rpid" 2>/dev/null | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
jq -nc --argjson pid "$rpid" --arg startedAt "$rstart" --arg script "merge.sh" --arg at "$(date -u +%FT%TZ)" \
  '{pid:$pid,startedAt:$startedAt,script:$script,at:$at}' > "$SFT/state/running/$rpid.json"
S0=$(snap)
upgrade >"$T/u23" 2>&1; rc=$?
kill "$rpid" 2>/dev/null; wait "$rpid" 2>/dev/null || true
ok "a live recorded script refuses upgrade and is named" "[ $rc = 3 ] && grep -q 'refusing: running work found' '$T/u23' && grep -q 'merge.sh' '$T/u23'"
ok "the recorded script refusal changes no file in home" "[ \"\$(snap)\" = '$S0' ] && cmp '$T/merge23.before' '$SFT/bin/merge.sh'"
ok "the recorded script refusal leaves no replacement marker" "[ ! -e '$SFT/state/replacing.json' ]"

echo "--- an install without running record compat uses the strict wait and says why"
fresh h24
install
grep -v '^FACTORY_COMPAT_CHAT=' "$SFT/bin/lib.sh" > "$T/lib24.tmp" && cp "$T/lib24.tmp" "$SFT/bin/lib.sh"
mkdir -p "$SFT/state/claims/test-app/ENG-24"
printf '%s\n' '{"issue":"ENG-24","repo":"acme/test-app","stage":"dev","dispatchId":"disp-live-24"}' > "$SFT/state/claims/test-app/ENG-24/state.json"
append_line bin/merge.sh '# TEMPLATE STRICT FALLBACK CHANGE' "template strict fallback change"
cp "$SFT/bin/merge.sh" "$T/merge24.before"
S0=$(snap)
upgrade >"$T/u24" 2>&1; rc=$?
ok "a missing installed compat number uses the strict wait, names the claim and says why" "[ $rc = 3 ] && grep -q 'running work scan mode: strict' '$T/u24' && grep -q 'fallback reason: FACTORY_COMPAT_CHAT is missing in installed' '$T/u24' && grep -q 'refusing: running work found' '$T/u24' && grep -q 'ENG-24' '$T/u24'"
ok "the strict fallback refusal changes no file in home" "[ \"\$(snap)\" = '$S0' ] && cmp '$T/merge24.before' '$SFT/bin/merge.sh'"
cp "$T/template/bin/lib.sh" "$SFT/bin/lib.sh"
sed 's/^FACTORY_COMPAT_RECORDS=.*/FACTORY_COMPAT_RECORDS=2/' "$SFT/bin/lib.sh" > "$T/lib24b.tmp" && cp "$T/lib24b.tmp" "$SFT/bin/lib.sh"
upgrade >"$T/u24b" 2>&1; rc=$?
ok "a different installed records number uses the strict wait and says why" "[ $rc = 3 ] && grep -q 'running work scan mode: strict' '$T/u24b' && grep -q 'fallback reason: FACTORY_COMPAT_RECORDS differs' '$T/u24b' && grep -q 'refusing: running work found' '$T/u24b' && grep -q 'ENG-24' '$T/u24b'"

echo "--- held merge-queue, e2e and pr locks block"
fresh h18
install
append_line bin/merge.sh '# TEMPLATE LOCK CHANGE' "template lock change"
cp "$SFT/bin/merge.sh" "$T/merge18.before"
FACTORY_PROJECT="Test App" "$SFT/bin/lock.sh" acquire merge-queue blocker 90 || exit 2
upgrade >"$T/u18a" 2>&1; rc=$?
ok "a held merge-queue lock blocks upgrade and is named" "[ $rc = 3 ] && grep -q 'refusing: running work found' '$T/u18a' && grep -q 'merge-queue-test-app' '$T/u18a'"
FACTORY_PROJECT="Test App" "$SFT/bin/lock.sh" release merge-queue blocker
mkdir -p "$SFT/state/locks/merge-queue"
printf '{"owner":"blocker","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SFT/state/locks/merge-queue/owner.json"
upgrade >"$T/u18legacy" 2>&1; rc=$?
ok "a held bare legacy merge-queue lock directory blocks upgrade and is named" "[ $rc = 3 ] && grep -q 'refusing: running work found' '$T/u18legacy' && grep -q 'merge-queue' '$T/u18legacy'"
rm -rf "$SFT/state/locks/merge-queue"
"$SFT/bin/lock.sh" acquire e2e blocker 90 || exit 2
upgrade >"$T/u18b" 2>&1; rc=$?
ok "a held e2e lock blocks upgrade and is named" "[ $rc = 3 ] && grep -q 'refusing: running work found' '$T/u18b' && grep -q 'e2e' '$T/u18b'"
"$SFT/bin/lock.sh" release e2e blocker
"$SFT/bin/lock.sh" acquire settings blocker 90 || exit 2
upgrade >"$T/u18g" 2>&1; rc=$?
ok "a held settings lock blocks upgrade and is named" "[ $rc = 3 ] && grep -q 'refusing: running work found' '$T/u18g' && grep -q 'settings' '$T/u18g'"
"$SFT/bin/lock.sh" release settings blocker
"$SFT/bin/lock.sh" acquire pr-12 blocker 90 || exit 2
upgrade >"$T/u18c" 2>&1; rc=$?
ok "a held per-PR lock blocks upgrade and is named" "[ $rc = 3 ] && grep -q 'refusing: running work found' '$T/u18c' && grep -q 'pr-test-app-12' '$T/u18c'"
"$SFT/bin/lock.sh" release pr-12 blocker
mkdir -p "$SFT/state/locks/pr-12"
printf '{"owner":"blocker","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SFT/state/locks/pr-12/owner.json"
upgrade >"$T/u18d" 2>&1; rc=$?
ok "a held literal pr-12 lock directory blocks upgrade and is named" "[ $rc = 3 ] && grep -q 'refusing: running work found' '$T/u18d' && grep -q 'pr-12' '$T/u18d'"
rm -rf "$SFT/state/locks/pr-12"
"$SFT/bin/lock.sh" acquire claim-test-app-ENG-LOCK holder 90 || exit 2
upgrade >"$T/u18f" 2>&1; rc=$?
"$SFT/bin/lock.sh" release claim-test-app-ENG-LOCK holder
ok "a held per-ticket claim lock blocks upgrade and is named" "[ $rc = 3 ] && grep -q 'refusing: running work found' '$T/u18f' && grep -q 'claim-test-app-ENG-LOCK' '$T/u18f'"
"$SFT/bin/lock.sh" acquire pr-13 stale-owner 90 || exit 2
printf '{"owner":"stale-owner","since":"2000-01-01T00:00:00Z"}\n' > "$SFT/state/locks/pr-test-app-13/owner.json"
mkdir -p "$SFT/state/locks/pr-12"
printf '{"owner":"stale-owner","since":"2000-01-01T00:00:00Z"}\n' > "$SFT/state/locks/pr-12/owner.json"
ok "lock refusals changed no installed file" "cmp '$T/merge18.before' '$SFT/bin/merge.sh'"
upgrade >"$T/u18e" 2>&1; rc=$?
ok "upgrade succeeds after the locks are released and stale per-PR locks are ignored" "[ $rc = 0 ] && grep -q 'TEMPLATE LOCK CHANGE' '$SFT/bin/merge.sh'"
mkdir -p "$SFT/state/locks/settings"
printf '{"owner":"stale-owner","since":"2000-01-01T00:00:00Z"}\n' > "$SFT/state/locks/settings/owner.json"
upgrade >"$T/u18h" 2>&1; rc=$?
ok "a stale settings lock does not block upgrade" "[ $rc = 0 ] && grep -q 'TEMPLATE LOCK CHANGE' '$SFT/bin/merge.sh'"
printf '{"owner":"old-owner","since":"%s"}\n' "$(utc_ago 10 M)" > "$SFT/state/locks/settings/owner.json"
upgrade >"$T/u18i" 2>&1; rc=$?
ok "a settings lock older than 5 minutes is stale and does not block upgrade" "[ $rc = 0 ] && grep -q 'TEMPLATE LOCK CHANGE' '$SFT/bin/merge.sh'"
printf '{"owner":"young-owner","since":"%s"}\n' "$(utc_ago 4 M)" > "$SFT/state/locks/settings/owner.json"
upgrade >"$T/u18j" 2>&1; rc=$?
ok "a settings lock younger than 5 minutes blocks upgrade and is named" "[ $rc = 3 ] && grep -q 'refusing: running work found' '$T/u18j' && grep -q 'settings' '$T/u18j'"
rm -rf "$SFT/state/locks/pr-12" "$SFT/state/locks/pr-test-app-13" "$SFT/state/locks/settings"

echo "--- legacy and per-repository merge locks block with no project selected"
fresh h21
install
base env PROJECT_NAME="Other App" GITHUB_REPO=acme/other-app "$T/template/setup/init.sh" add-repo </dev/null >"$T/add21" 2>&1 || { cat "$T/add21" >&2; exit 2; }
unset FACTORY_PROJECT
append_line bin/merge.sh '# TEMPLATE NO PROJECT LOCK CHANGE' "template no project lock change"
cp "$SFT/bin/merge.sh" "$T/merge21.before"
scan_running_names() { bash -c '. "$1/setup/lib-running.sh"; scan_running_work "$2"; printf "%s\n" "$RUNNING_NAMES"' _ "$T/template" "$SFT"; }
mkdir -p "$SFT/state/locks/merge-queue"
printf '{"owner":"legacy-holder","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SFT/state/locks/merge-queue/owner.json"
legacy_names=$(scan_running_names)
ok "a held legacy merge-queue directory blocks the running work scan with no project selected" "[ '$legacy_names' = merge-queue ]"
upgrade >"$T/u21legacy" 2>&1; rc=$?
ok "a held legacy merge-queue directory blocks upgrade with no project selected and is named" "[ $rc = 3 ] && grep -q 'refusing: running work found' '$T/u21legacy' && grep -q 'merge-queue' '$T/u21legacy'"
ok "legacy merge-queue refusal changes no file" "cmp '$T/merge21.before' '$SFT/bin/merge.sh'"
mkdir -p "$SFT/state/locks/merge-queue-test-app"
printf '{"owner":"repo-holder","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SFT/state/locks/merge-queue-test-app/owner.json"
both_names=$(scan_running_names)
ok "the legacy merge-queue directory and a held merge-queue-<slug> are both blocked and named with no project selected" "printf '%s\n' '$both_names' | tr ' ' '\n' | grep -qx merge-queue && printf '%s\n' '$both_names' | tr ' ' '\n' | grep -qx merge-queue-test-app"
rm -rf "$SFT/state/locks/merge-queue"
slug_names=$(scan_running_names)
ok "a held merge-queue-<slug> directory blocks the running work scan with no project selected" "[ '$slug_names' = merge-queue-test-app ]"
upgrade >"$T/u21slug" 2>&1; rc=$?
ok "a held merge-queue-<slug> directory blocks upgrade with no project selected and is named" "[ $rc = 3 ] && grep -q 'refusing: running work found' '$T/u21slug' && grep -q 'merge-queue-test-app' '$T/u21slug'"
rm -rf "$SFT/state/locks/merge-queue-test-app"
mkdir -p "$SFT/state/locks/merge-queue"
printf '{"owner":"stale-holder","since":"2000-01-01T00:00:00Z"}\n' > "$SFT/state/locks/merge-queue/owner.json"
stale_names=$(scan_running_names)
ok "a legacy merge-queue directory older than 90 minutes does not block the running work scan with no project selected" "[ -z '$stale_names' ]"
upgrade >"$T/u21stale" 2>&1; rc=$?
ok "a legacy merge-queue directory older than 90 minutes does not block upgrade with no project selected" "[ $rc = 0 ] && grep -q 'TEMPLATE NO PROJECT LOCK CHANGE' '$SFT/bin/merge.sh'"
rm -rf "$SFT/state/locks/merge-queue"

echo "--- failed replace leaves installed file intact"
fresh h8
install
cp "$SFT/bin/merge.sh" "$T/merge8.before"
append_line bin/merge.sh '# TEMPLATE ATOMIC FAIL CHANGE' "template atomic fail change"
mkdir -p "$T/failcp"
cat > "$T/failcp/cp" <<'EOF'
#!/bin/bash
case "$*" in *sf-upgrade.*merged*) echo "simulated cp failure" >&2; exit 1;; esac
exec /bin/cp "$@"
EOF
chmod +x "$T/failcp/cp"
PATH="$T/failcp:$PATH" "$T/template/setup/init.sh" upgrade </dev/null >"$T/u8" 2>&1; rc=$?
ok "failed replace exits nonzero" "[ $rc != 0 ]"
ok "failed replace leaves installed file intact" "cmp '$T/merge8.before' '$SFT/bin/merge.sh'"
ok "failed replace leaves no temp file behind" "[ -z \"\$(find '$SFT/bin' -name '.merge.sh.tmp.*' -print)\" ]"

echo "--- factory lead bot id preserved"
fresh h7
install
cp "$SFT/intake-policy.json" "$T/pol7.before"
sed 's/<factory-lead-bot-id>/bot-manual-123/' "$SFT/bots-rendered/architect/SOUL.md" > "$T/soul7.edit" && cp "$T/soul7.edit" "$SFT/bots-rendered/architect/SOUL.md"
insert_line2 bots/architect/SOUL.md '<!-- TEMPLATE BOT CHANGE -->' "template bot change"
upgrade >"$T/u7" 2>&1; rc=$?
ok "bot id upgrade exits 0" "[ $rc = 0 ]"
ok "manual bot id survives the upgrade" "grep -q 'bot:bot-manual-123' '$SFT/bots-rendered/architect/SOUL.md' && ! grep -q '<factory-lead-bot-id>' '$SFT/bots-rendered/architect/SOUL.md'"
ok "template bot change also applied" "grep -q 'TEMPLATE BOT CHANGE' '$SFT/bots-rendered/architect/SOUL.md'"
ok "bot id policy untouched" "cmp '$T/pol7.before' '$SFT/intake-policy.json'"

echo "--- dry-run"
fresh h6
install
cp "$SFT/intake-policy.json" "$T/pol6.before"
cp "$SFT/bin/merge.sh" "$T/merge6.before"
cp "$SFT/snapshot/manifest.json" "$T/manifest6.before"
installed_version6=$(jq -r .version "$SFT/snapshot/manifest.json")
printf '0.3.0\n' > "$T/template/VERSION"
append_line bin/merge.sh '# TEMPLATE DRY RUN CHANGE' "template dry run change"
printf '%s\n' '{"pid":999998,"startedAt":"Thu Jan  1 00:00:00 1970","script":"dead-upgrade-dry.sh","at":"x"}' > "$SFT/state/running/999998.json"
S0=$(snap)
upgrade --dry-run >"$T/u6" 2>&1; rc=$?
ok "dry run exits 0 and lists the changed file" "[ $rc = 0 ] && grep -q 'WOULD UPGRADE bin/merge.sh' '$T/u6' && grep -q 'nothing written' '$T/u6'"
ok "dry run changes no file in home" "[ \"\$(snap)\" = '$S0' ] && cmp '$T/merge6.before' '$SFT/bin/merge.sh' && cmp '$T/manifest6.before' '$SFT/snapshot/manifest.json'"
ok "dry run deletes no dead running record" "[ -f '$SFT/state/running/999998.json' ] && ! grep -q 'dead-upgrade-dry.sh' '$T/u6'"
rm -f "$SFT/state/running/999998.json"
ok "dry run leaves the recorded version unchanged" "[ -n '$installed_version6' ] && [ \"\$(jq -r .version '$SFT/snapshot/manifest.json')\" = '$installed_version6' ] && [ '$installed_version6' != 0.3.0 ]"
ok "dry run makes no backup" "[ -z \"\$(ls '$SFT/backups' 2>/dev/null)\" ]"
ok "dry run policy untouched" "cmp '$T/pol6.before' '$SFT/intake-policy.json'"

echo "--- conflict with no other changed file records the incomplete version"
fresh h12
install
installed12=$(jq -r .version "$SFT/snapshot/manifest.json")
awk 'NR==2{print "# LOCAL CONFLICT ONLY"; next}1' "$SFT/bin/merge.sh" > "$T/merge12.local" && cp "$T/merge12.local" "$SFT/bin/merge.sh"
printf '0.4.0\n' > "$T/template/VERSION"
replace_line bin/merge.sh 2 '# TEMPLATE CONFLICT ONLY' "template conflict only change"
upgrade >"$T/u12" 2>&1; rc=$?
ok "conflict-only upgrade exits nonzero" "[ $rc = 1 ]"
ok "conflict-only upgrade keeps the installed version and records the incoming version incomplete" "[ \"\$(jq -r .version '$SFT/snapshot/manifest.json')\" = '$installed12' ] && [ \"\$(jq -r .incompleteVersion '$SFT/snapshot/manifest.json')\" = 0.4.0 ]"
ok "conflict-only upgrade reports the version was not advanced and marks the incoming version incomplete" "grep -q 'Version not advanced: 1 conflict(s) left; the install still records $installed12 and marks 0.4.0 incomplete' '$T/u12'"
cp "$SFT/snapshot/bin/merge.sh" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
upgrade >"$T/u12b" 2>&1; rc=$?
ok "clean finish after a conflict-only upgrade exits 0" "[ $rc = 0 ]"
ok "clean finish records the new version and clears the incomplete entry" "[ \"\$(jq -r .version '$SFT/snapshot/manifest.json')\" = 0.4.0 ] && [ \"\$(jq -r .incompleteVersion '$SFT/snapshot/manifest.json')\" = '' ]"

echo "--- conflict from a manifest with no recorded version"
fresh h13
install
jq 'del(.version, .incompleteVersion)' "$SFT/snapshot/manifest.json" > "$T/man13.tmp" && mv "$T/man13.tmp" "$SFT/snapshot/manifest.json"
awk 'NR==2{print "# LOCAL CONFLICT NO VERSION"; next}1' "$SFT/bin/merge.sh" > "$T/merge13.local" && cp "$T/merge13.local" "$SFT/bin/merge.sh"
printf '0.5.0\n' > "$T/template/VERSION"
replace_line bin/merge.sh 2 '# TEMPLATE CONFLICT NO VERSION' "template conflict no version change"
upgrade >"$T/u13" 2>&1; rc=$?
ok "conflict upgrade from a manifest with no version exits nonzero" "[ $rc = 1 ]"
ok "conflict upgrade from a manifest with no version keeps version empty and records the incoming version incomplete" "[ \"\$(jq -r '.version // \"\"' '$SFT/snapshot/manifest.json')\" = '' ] && [ \"\$(jq -r .incompleteVersion '$SFT/snapshot/manifest.json')\" = 0.5.0 ]"
ok "conflict upgrade with no previous version reports unknown" "grep -q 'Version not advanced: 1 conflict(s) left; the install still records unknown and marks 0.5.0 incomplete' '$T/u13'"
cp "$SFT/snapshot/bin/merge.sh" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
upgrade >"$T/u13b" 2>&1; rc=$?
ok "clean upgrade from a manifest with no version records the new version and clears the incomplete entry" "[ $rc = 0 ] && [ \"\$(jq -r .version '$SFT/snapshot/manifest.json')\" = 0.5.0 ] && [ \"\$(jq -r .incompleteVersion '$SFT/snapshot/manifest.json')\" = '' ]"

echo "--- failed check after merge does not advance the version"
fresh h14
install
installed14=$(jq -r .version "$SFT/snapshot/manifest.json")
printf '0.6.0\n' > "$T/template/VERSION"
append_line bin/merge.sh 'if then' "template syntax error change"
upgrade >"$T/u14" 2>&1; rc=$?
ok "upgrade with a syntax error after merge exits nonzero" "[ $rc = 1 ] && grep -q 'syntax error:' '$T/u14'"
ok "upgrade with a syntax error after merge keeps the old version and marks the incoming version incomplete" "[ \"\$(jq -r .version '$SFT/snapshot/manifest.json')\" = '$installed14' ] && [ \"\$(jq -r .incompleteVersion '$SFT/snapshot/manifest.json')\" = 0.6.0 ]"
ok "upgrade with a syntax error after merge prints Version not advanced" "grep -q 'Version not advanced: the upgrade finished with problems; the install still records $installed14 and marks 0.6.0 incomplete' '$T/u14'"

# The earlier syntax-error test leaves a broken template bin/merge.sh; restore a valid template for these cases.
cp "$D/bin/merge.sh" "$T/template/bin/merge.sh"
git -C "$T/template" add -A && git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qm "reset merge after syntax error case"

echo "--- TERM during standalone replacement restores the files already replaced and removes the marker"
fresh htermreplace
install
append_line bin/approvals.sh '# TEMPLATE TERM REPLACE APPROVALS' "template term replace approvals"
append_line bin/merge.sh '# TEMPLATE TERM REPLACE MERGE' "template term replace merge"
cp "$SFT/bin/approvals.sh" "$T/approvals.term.before"
cp "$SFT/bin/merge.sh" "$T/merge.term.before"
cp "$SFT/snapshot/bin/approvals.sh" "$T/snapapprovals.term.before"
cp "$SFT/snapshot/bin/merge.sh" "$T/snapmerge.term.before"
cp "$SFT/snapshot/manifest.json" "$T/manifest.term.before"
mkdir -p "$T/slowmergecp"
cat > "$T/slowmergecp/cp" <<'EOF'
#!/bin/bash
case "$*" in *"/.merge.sh.tmp."*) : > "$TERM_REPLACE_STARTED"; sleep 0.5;; esac
exec /bin/cp "$@"
EOF
chmod +x "$T/slowmergecp/cp"
TERM_REPLACE_STARTED="$T/termreplace.started" PATH="$T/slowmergecp:$PATH" "$T/template/setup/init.sh" upgrade </dev/null >"$T/utermrep" 2>&1 &
pid=$!
i=0; while [ ! -f "$T/termreplace.started" ] && [ "$i" -lt 100 ]; do sleep 0.05; i=$((i+1)); done
if [ -f "$T/termreplace.started" ]; then
  kill -TERM "$pid" 2>/dev/null || true
  wait "$pid"; r=$?
  ok "TERM during replacement exits nonzero and restores already replaced live and snapshot files" "[ $r != 0 ] && cmp -s '$T/approvals.term.before' '$SFT/bin/approvals.sh' && cmp -s '$T/merge.term.before' '$SFT/bin/merge.sh' && cmp -s '$T/snapapprovals.term.before' '$SFT/snapshot/bin/approvals.sh' && cmp -s '$T/snapmerge.term.before' '$SFT/snapshot/bin/merge.sh' && ! grep -q 'TEMPLATE TERM REPLACE' '$SFT/bin/approvals.sh'"
  ok "TERM during replacement removes the marker and releases the install lock" "[ ! -e '$SFT/state/replacing.json' ] && [ ! -d '$SFT/state/locks/install' ]"
else
  echo "FAIL  TERM during replacement reached the merge replace"
  fail=$((fail+1)); kill -KILL "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
fi

echo "--- a failed replace partway through restores the files already replaced"
fresh hfailpart
install
append_line bin/approvals.sh '# TEMPLATE FAIL PART APPROVALS' "template fail part approvals"
append_line bin/merge.sh '# TEMPLATE FAIL PART MERGE' "template fail part merge"
cp "$SFT/bin/approvals.sh" "$T/approvals.part.before"
cp "$SFT/bin/merge.sh" "$T/merge.part.before"
cp "$SFT/snapshot/bin/approvals.sh" "$T/snapapprovals.part.before"
mkdir -p "$T/failpartcp"
cat > "$T/failpartcp/cp" <<'EOF'
#!/bin/bash
case "$*" in *"/.merge.sh.tmp."*) echo "simulated merge replace failure" >&2; exit 1;; esac
exec /bin/cp "$@"
EOF
chmod +x "$T/failpartcp/cp"
PATH="$T/failpartcp:$PATH" "$T/template/setup/init.sh" upgrade </dev/null >"$T/ufailpart" 2>&1; r=$?
ok "a failed replace partway through exits nonzero and restores the earlier file" "[ $r != 0 ] && cmp -s '$T/approvals.part.before' '$SFT/bin/approvals.sh' && cmp -s '$T/merge.part.before' '$SFT/bin/merge.sh' && cmp -s '$T/snapapprovals.part.before' '$SFT/snapshot/bin/approvals.sh' && ! grep -q 'TEMPLATE FAIL PART' '$SFT/bin/approvals.sh'"
ok "a failed replace partway through removes the marker and releases the install lock" "[ ! -e '$SFT/state/replacing.json' ] && [ ! -d '$SFT/state/locks/install' ]"

echo "--- a failed safety copy partway through never puts a partial copy over a live file"
fresh hsafetycopy
install
append_line bin/approvals.sh '# TEMPLATE SAFETY COPY APPROVALS' "template safety copy approvals"
append_line bin/merge.sh '# TEMPLATE SAFETY COPY MERGE' "template safety copy merge"
rm -rf "$T/live.before"; mkdir -p "$T/live.before"
( cd "$SFT" && cp -R bin shim snapshot playbook prompts scorers bots-rendered "$T/live.before/" && cp PLAYBOOK.md intake-policy.json precheck-*.sh "$T/live.before/" ) || exit 2
mkdir -p "$T/safetycopycp"
cat > "$T/safetycopycp/cp" <<'EOF'
#!/bin/bash
dest=""
for a in "$@"; do dest=$a; done
case "$dest" in
  *"/.restore-files.merge.sh."*)
    : > "$SAFETY_COPY_TRIGGERED"
    dd if="$2" of="$dest" bs=100 count=1 2>/dev/null
    echo "simulated safety copy failure after 100 bytes" >&2
    exit 1;;
esac
exec /bin/cp "$@"
EOF
chmod +x "$T/safetycopycp/cp"
PATH="$T/safetycopycp:$PATH" SAFETY_COPY_TRIGGERED="$T/safetycopy.triggered" "$T/template/setup/init.sh" upgrade </dev/null >"$T/usafetycopy" 2>&1; r=$?
ok "a failed safety copy partway through exits nonzero and was simulated" "[ $r != 0 ] && [ -f '$T/safetycopy.triggered' ]"
ok "a failed safety copy restores the earlier replaced file and leaves the untouched merge.sh intact" "cmp -s '$T/live.before/bin/approvals.sh' '$SFT/bin/approvals.sh' && cmp -s '$T/live.before/bin/merge.sh' '$SFT/bin/merge.sh' && ! grep -q 'TEMPLATE SAFETY COPY' '$SFT/bin/approvals.sh' && ! grep -q 'TEMPLATE SAFETY COPY' '$SFT/bin/merge.sh'"
ok "a failed safety copy leaves every live directory byte for byte unchanged" "diff -r '$T/live.before/bin' '$SFT/bin' >/dev/null && diff -r '$T/live.before/snapshot' '$SFT/snapshot' >/dev/null && diff -r '$T/live.before/shim' '$SFT/shim' >/dev/null && diff -r '$T/live.before/playbook' '$SFT/playbook' >/dev/null && diff -r '$T/live.before/prompts' '$SFT/prompts' >/dev/null && diff -r '$T/live.before/scorers' '$SFT/scorers' >/dev/null && diff -r '$T/live.before/bots-rendered' '$SFT/bots-rendered' >/dev/null && cmp -s '$T/live.before/PLAYBOOK.md' '$SFT/PLAYBOOK.md' && cmp -s '$T/live.before/intake-policy.json' '$SFT/intake-policy.json'"
ok "a failed safety copy leaves every installed precheck byte for byte unchanged" "for f in '$T/live.before'/precheck-*.sh; do cmp -s \"\$f\" '$SFT/'\"\$(basename \"\$f\")\" || exit 1; done"
ok "a failed safety copy removes the marker and releases the install lock" "[ ! -e '$SFT/state/replacing.json' ] && [ ! -d '$SFT/state/locks/install' ]"

echo "--- a failed standalone restore keeps the marker and prints the rollback command"
fresh hrestorefailstand
install
append_line bin/approvals.sh '# TEMPLATE STAND RESTORE APPROVALS' "template stand restore approvals"
append_line bin/merge.sh '# TEMPLATE STAND RESTORE MERGE' "template stand restore merge"
cp "$SFT/bin/approvals.sh" "$T/approvals.stand.before"
mkdir -p "$T/standrestorecp"
cat > "$T/standrestorecp/cp" <<'EOF'
#!/bin/bash
case "$*" in
  *"/.merge.sh.tmp."*) echo "simulated merge replace failure" >&2; exit 1;;
  *".approvals.sh.restore."*) echo "simulated restore failure" >&2; exit 1;;
esac
exec /bin/cp "$@"
EOF
chmod +x "$T/standrestorecp/cp"
PATH="$T/standrestorecp:$PATH" "$T/template/setup/init.sh" upgrade </dev/null >"$T/ustandrestore" 2>&1; r=$?
ok "a failed standalone restore reports the failure, backup path and rollback command" "[ $r != 0 ] && grep -q 'automatic restore failed' '$T/ustandrestore' && grep -q '^Backup: ' '$T/ustandrestore' && [ \$(grep -c '^Rollback: ' '$T/ustandrestore') = 1 ]"
ok "a failed standalone restore says the marker is ignored after 10 minutes" "grep -q 'scripts ignore it after 10 minutes' '$T/ustandrestore'"
ok "a failed standalone restore keeps the marker and releases the install lock" "[ -f '$SFT/state/replacing.json' ] && jq -e '.owner|startswith(\"orca-factory-upgrade:\")' '$SFT/state/replacing.json' >/dev/null 2>&1 && [ ! -d '$SFT/state/locks/install' ]"
STAND_RB=$(sed -n 's/^Rollback: //p' "$T/ustandrestore" | tail -n 1)
eval "$STAND_RB"; rb_rc=$?
ok "the standalone rollback command restores the file and removes the marker as its last step" "[ $rb_rc = 0 ] && cmp -s '$T/approvals.stand.before' '$SFT/bin/approvals.sh' && [ ! -e '$SFT/state/replacing.json' ]"

if [ "$(id -u)" != 0 ]; then
echo "--- standalone upgrade refuses when state/running cannot take a test record"
fresh hselftest
install
append_line bin/merge.sh '# TEMPLATE SELFTEST CHANGE' "template selftest change"
cp "$SFT/bin/merge.sh" "$T/merge.standselftest.before"
chmod 555 "$SFT/state/running"
upgrade >"$T/uhselftest" 2>&1; r=$?
ok "standalone upgrade refuses and says why when state/running is unwritable" "[ $r != 0 ] && grep -q 'cannot write and remove a test running record' '$T/uhselftest' && grep -q 'state/running' '$T/uhselftest'"
ok "the refused standalone upgrade keeps the file, releases the lock and leaves no marker" "cmp -s '$T/merge.standselftest.before' '$SFT/bin/merge.sh' && [ ! -d '$SFT/state/locks/install' ] && [ ! -e '$SFT/state/replacing.json' ]"
chmod 755 "$SFT/state/running"
upgrade >"$T/uhselftestok" 2>&1; r=$?
ok "a writable state/running lets the standalone upgrade run and leaves no test record" "[ $r = 0 ] && grep -q 'TEMPLATE SELFTEST CHANGE' '$SFT/bin/merge.sh' && [ -z \"\$(find '$SFT/state/running' -maxdepth 1 -name '.write-test*' -print)\" ]"
fi

echo "--- standalone upgrade holds the install lock through scan and releases it"
fresh hb1
install
grep -v '^FACTORY_COMPAT_CHAT=' "$SFT/bin/lib.sh" > "$T/libhb1.tmp" && cp "$T/libhb1.tmp" "$SFT/bin/lib.sh"
append_line bin/merge.sh '# TEMPLATE STANDALONE LOCK CHANGE' "template standalone lock change"
mkdir -p "$SFT/state/claims/test-app/ENG-B1"
printf '%s\n' '{"issue":"ENG-B1","repo":"acme/test-app","stage":"spec","onHold":true,"dispatchId":"disp-settled-b1"}' > "$SFT/state/claims/test-app/ENG-B1/state.json"
env STUB_SCAN_MARKER="$T/scan-lock-b1" STUB_SCAN_LOCK="$SFT/bin/lock.sh" "$T/template/setup/init.sh" upgrade </dev/null >"$T/ub1" 2>&1; rc=$?
ok "standalone upgrade holds the install lock during the running work scan" "grep -q '^orca-factory-upgrade:' '$T/scan-lock-b1'"
ok "standalone upgrade applies the change and releases the install lock" "[ $rc = 0 ] && grep -q 'TEMPLATE STANDALONE LOCK CHANGE' '$SFT/bin/merge.sh' && [ ! -d '$SFT/state/locks/install' ]"

echo "--- standalone upgrade refuses while another owner holds the install lock"
fresh hb2
install
append_line bin/merge.sh '# TEMPLATE LOCK HELD CHANGE' "template lock held change"
cp "$SFT/bin/merge.sh" "$T/merge-b2.before"
mkdir -p "$SFT/state/locks/install"
printf '{"owner":"other-owner","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SFT/state/locks/install/owner.json"
upgrade >"$T/ub2" 2>&1; rc=$?
ok "standalone upgrade refuses while the install lock is held" "[ $rc = 1 ] && grep -q 'lock install is held by other-owner' '$T/ub2'"
ok "a held install lock leaves the lock and installed file alone" "[ -d '$SFT/state/locks/install' ] && [ \"\$(jq -r .owner '$SFT/state/locks/install/owner.json')\" = other-owner ] && cmp -s '$T/merge-b2.before' '$SFT/bin/merge.sh'"
rm -rf "$SFT/state/locks/install"

echo "--- standalone upgrade releases its install lock on failure and interruption"
fresh hb3
install
append_line bin/merge.sh '# TEMPLATE LOCK FAIL CHANGE' "template lock fail change"
append_line bin/merge.sh 'if then' "template lock fail syntax change"
upgrade >"$T/ub3" 2>&1; rc=$?
ok "a failed standalone upgrade releases its install lock" "[ $rc != 0 ] && [ ! -d '$SFT/state/locks/install' ] && grep -q 'syntax error:' '$T/ub3'"
cp "$D/bin/merge.sh" "$T/template/bin/merge.sh"
git -C "$T/template" add -A && git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qm "reset merge after lock failure case"
fresh hb4
install
grep -v '^FACTORY_COMPAT_CHAT=' "$SFT/bin/lib.sh" > "$T/libhb4.tmp" && cp "$T/libhb4.tmp" "$SFT/bin/lib.sh"
append_line bin/merge.sh '# TEMPLATE SIGNAL CHANGE' "template signal change"
mkdir -p "$SFT/state/claims/test-app/ENG-B4"
printf '%s\n' '{"issue":"ENG-B4","repo":"acme/test-app","stage":"spec","onHold":true,"dispatchId":"disp-settled-b4"}' > "$SFT/state/claims/test-app/ENG-B4/state.json"
env STUB_WORKER_SLEEP=1 STUB_WORKER_SLEEP_DISPATCH=disp-settled-b4 STUB_WORKER_SLEEP_MARKER="$T/hb4.started" "$T/template/setup/init.sh" upgrade </dev/null >"$T/ub4" 2>&1 &
pid=$!
i=0; while [ ! -f "$T/hb4.started" ] && [ "$i" -lt 100 ]; do sleep 0.1; i=$((i+1)); done
ok "standalone upgrade holds the install lock before interruption" "[ -d '$SFT/state/locks/install' ] && [ -f '$T/hb4.started' ]"
kill -TERM "$pid" 2>/dev/null || true
wait "$pid"; rc=$?
ok "an interrupted standalone upgrade releases its install lock and changes nothing" "[ $rc != 0 ] && [ ! -d '$SFT/state/locks/install' ] && ! grep -q 'TEMPLATE SIGNAL CHANGE' '$SFT/bin/merge.sh' && [ ! -e '$SFT/state/replacing.json' ]"

echo "--- standalone upgrade accepts a caller that already holds the install lock"
fresh hb5
install
append_line bin/merge.sh '# TEMPLATE CALLER LOCK CHANGE' "template caller lock change"
"$SFT/bin/lock.sh" acquire install caller-owner 90 || exit 2
env SF_UPGRADE_INSTALL_LOCK_OWNER=caller-owner "$T/template/setup/init.sh" upgrade </dev/null >"$T/ub5" 2>&1; rc=$?
ok "standalone upgrade succeeds when the caller already holds the install lock" "[ $rc = 0 ] && grep -q 'TEMPLATE CALLER LOCK CHANGE' '$SFT/bin/merge.sh'"
ok "standalone upgrade leaves the caller's install lock held" "[ -d '$SFT/state/locks/install' ] && [ \"\$(jq -r .owner '$SFT/state/locks/install/owner.json')\" = caller-owner ]"
"$SFT/bin/lock.sh" release install caller-owner

echo "--- standalone upgrade lock operations use the SF_TARGET installation"
fresh hb6
mkdir -p "$T/hb6-alt"
base env SF_TARGET="$T/hb6-alt" "$T/template/setup/init.sh" </dev/null >"$T/hb6-install.log" 2>&1 || { cat "$T/hb6-install.log" >&2; exit 2; }
ALTSFT="$T/hb6-alt"
append_line bin/merge.sh '# TEMPLATE ALT TARGET CHANGE' "template alt target change"
FACTORY_PROJECT="Test App" FACTORY_SF="$ALTSFT" "$ALTSFT/bin/lock.sh" acquire merge-queue blocker 90 || exit 2
env SF_TARGET="$ALTSFT" "$T/template/setup/init.sh" upgrade </dev/null >"$T/ub6" 2>&1; rc=$?
ok "standalone upgrade finds a held lock in the SF_TARGET installation" "[ $rc = 3 ] && grep -q 'refusing: running work found' '$T/ub6' && grep -q 'merge-queue-test-app' '$T/ub6'"
ok "standalone upgrade lock operations do not touch the default HOME factory" "[ ! -d '$HOME/.orca/software-factory' ]"
FACTORY_PROJECT="Test App" FACTORY_SF="$ALTSFT" "$ALTSFT/bin/lock.sh" release merge-queue blocker

echo "--- standalone rollback deletes files added before a later replace failed"
fresh haddfail
install
printf '%s\n' '#!/bin/bash' 'echo brand new' > "$T/template/bin/brand-new.sh"
chmod +x "$T/template/bin/brand-new.sh"
append_line bin/merge.sh '# TEMPLATE ADD THEN FAIL MERGE' "template add then fail merge"
mkdir -p "$T/addfailcp"
cat > "$T/addfailcp/cp" <<'EOF'
#!/bin/bash
case "$*" in *"/.merge.sh.tmp."*) echo "simulated merge replace failure" >&2; exit 1;; esac
exec /bin/cp "$@"
EOF
chmod +x "$T/addfailcp/cp"
PATH="$T/addfailcp:$PATH" "$T/template/setup/init.sh" upgrade </dev/null >"$T/uaddfail" 2>&1; r=$?
ok "a failed replace after an added file deletes the added live and snapshot files" "[ $r != 0 ] && [ ! -e '$SFT/bin/brand-new.sh' ] && [ ! -e '$SFT/snapshot/bin/brand-new.sh' ] && ! grep -q 'TEMPLATE ADD THEN FAIL MERGE' '$SFT/bin/merge.sh'"
ok "the failed replace after an added file removes the marker and releases the lock" "[ ! -e '$SFT/state/replacing.json' ] && [ ! -d '$SFT/state/locks/install' ]"
rm -f "$T/template/bin/brand-new.sh"
git -C "$T/template" add -A && git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qm "remove brand-new after added rollback case"

echo "--- a record that vanishes between listing and reading does not block standalone upgrade"
fresh hvanish800
install
append_line bin/merge.sh '# TEMPLATE VANISH RECORD CHANGE' "template vanish record change"
printf '%s\n' '{"pid":5000091,"startedAt":"Thu Jan  1 00:00:00 1970","script":"vanishing.sh","at":"x"}' > "$SFT/state/running/vanishing.json"
mkdir -p "$T/psvanishbin"
VANISH_REAL_PS=$(command -v ps)
cat > "$T/psvanishbin/ps" <<EOF
#!/bin/bash
rm -f "$SFT/state/running/vanishing.json"
exec "$VANISH_REAL_PS" "\$@"
EOF
chmod +x "$T/psvanishbin/ps"
PATH="$T/psvanishbin:$PATH" "$T/template/setup/init.sh" upgrade </dev/null >"$T/uvanishing" 2>&1; rc=$?
if [ "$rc" != 0 ]; then cat "$T/uvanishing" >&2; fi
ok "a standalone upgrade whose record vanishes between listing and reading exits 0 and applies the change" "[ $rc = 0 ] && grep -q 'TEMPLATE VANISH RECORD CHANGE' '$SFT/bin/merge.sh'"

if [ "$(id -u)" != 0 ]; then
echo "--- standalone upgrade refuses when state/running cannot be listed or searched"
for runmode in 300 600; do
  fresh "hrunmode$runmode"
  install
  append_line bin/merge.sh "# TEMPLATE RUNNING MODE $runmode CHANGE" "template running mode $runmode change"
  cp "$SFT/bin/merge.sh" "$T/merge.runmode$runmode.before"
  chmod "$runmode" "$SFT/state/running"
  upgrade >"$T/urunmode$runmode" 2>&1; rc=$?
  chmod 755 "$SFT/state/running"
  ok "a mode $runmode state/running folder makes standalone upgrade exit 3, name the folder and change no file" "[ $rc = 3 ] && grep -q 'refusing: running work found' '$T/urunmode$runmode' && grep -q '$SFT/state/running' '$T/urunmode$runmode' && cmp -s '$T/merge.runmode$runmode.before' '$SFT/bin/merge.sh' && [ ! -e '$SFT/state/replacing.json' ] && [ ! -d '$SFT/state/locks/install' ]"
done
fi

echo "--- scan restores the nullglob setting"
mkdir -p "$T/empty-target"
rc=0; bash -c '. "$1/setup/lib-running.sh"; shopt -u nullglob; scan_running_work "$2"; shopt -q nullglob && exit 1; exit 0' _ "$T/template" "$T/empty-target" || rc=$?
ok "scan leaves nullglob off when the caller had it off" "[ $rc = 0 ]"
rc=0; bash -c '. "$1/setup/lib-running.sh"; shopt -s nullglob; scan_running_work "$2"; shopt -q nullglob || exit 1; exit 0' _ "$T/template" "$T/empty-target" || rc=$?
ok "scan leaves nullglob on when the caller had it on" "[ $rc = 0 ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
