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
printf '#!/bin/bash\necho stub\n' > "$T/stub/orca"; chmod +x "$T/stub/gh" "$T/stub/orca"
export PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
if command -v shasum >/dev/null 2>&1; then SHA="shasum -a 256"
elif command -v sha256sum >/dev/null 2>&1; then SHA="sha256sum"
else echo "missing required command: shasum or sha256sum" >&2; exit 2
fi
for p in setup bin shim prechecks automations bots; do cp -R "$D/$p" "$T/template/$p" || exit 2; done
cp -R "$D/ofs/scorers" "$T/template/ofs/scorers" || exit 2
cp "$D/docs/PLAYBOOK.md" "$T/template/docs/PLAYBOOK.md" || exit 2
cp -R "$D/policy/." "$T/template/policy/" || exit 2
cp "$D/VERSION" "$T/template/VERSION" || exit 2
git -C "$T/template" init -q -b main || exit 2
git -C "$T/template" add -A || exit 2
git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qm initial || exit 2

pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
fresh() { export HOME="$T/$1"; rm -rf "$HOME"; mkdir -p "$HOME"; SFT="$HOME/.orca/software-factory"; }
base() { env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/checkout" CHECKS_RE='^(build|test)' "$@"; }
install() { base "$T/template/setup/init.sh" </dev/null >"$T/install.log" 2>&1 || { cat "$T/install.log" >&2; return 1; }; }
upgrade() { "$T/template/setup/init.sh" upgrade "$@" </dev/null; }
snap() { tree_stat "$HOME" | $SHA | cut -c1-16; }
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

echo "--- active claim"
fresh h5
install
cp "$SFT/intake-policy.json" "$T/pol5.before"
mkdir -p "$SFT/state/claims/test-app/ENG-1"
printf '%s\n' '{"issue":"ENG-1","repo":"acme/test-app","owner":"factory-lead","startedAt":"2026-01-01T00:00:00Z","attempts":0,"stage":"claimed","stageStartedAt":"2026-01-01T00:00:00Z"}' > "$SFT/state/claims/test-app/ENG-1/state.json"
append_line bin/merge.sh '# TEMPLATE CLAIM CHANGE' "template claim change"
S0=$(snap)
upgrade >"$T/u5" 2>&1; rc=$?
ok "active claim refuses upgrade" "[ $rc = 1 ] && grep -q 'refusing: running work found' '$T/u5' && grep -q 'ENG-1' '$T/u5'"
ok "active claim changed no file or snapshot" "[ \"\$(snap)\" = '$S0' ]"
ok "active claim policy untouched" "cmp '$T/pol5.before' '$SFT/intake-policy.json'"

echo "--- active claim in another repository"
fresh h9
install
base env PROJECT_NAME="Other App" GITHUB_REPO=acme/other-app "$T/template/setup/init.sh" add-repo </dev/null >"$T/add9" 2>&1 || { cat "$T/add9" >&2; exit 2; }
cp "$SFT/intake-policy.json" "$T/pol9.before"
mkdir -p "$SFT/state/claims/other-app/ENG-2"
printf '%s\n' '{"issue":"ENG-2","repo":"acme/other-app","owner":"factory-lead","startedAt":"2026-01-01T00:00:00Z","attempts":0,"stage":"claimed","stageStartedAt":"2026-01-01T00:00:00Z"}' > "$SFT/state/claims/other-app/ENG-2/state.json"
append_line bin/merge.sh '# TEMPLATE OTHER REPO CLAIM CHANGE' "template other repo claim change"
cp "$SFT/bin/merge.sh" "$T/merge9.before"
cp "$SFT/snapshot/manifest.json" "$T/manifest9.before"
mkdir -p "$SFT/state/claims/test-app"
S0=$(snap)
FACTORY_PROJECT="Test App" upgrade >"$T/u9" 2>&1; rc=$?
ok "other repo active claim refuses upgrade even when FACTORY_PROJECT selects this repo" "[ $rc = 1 ] && grep -q 'refusing: running work found' '$T/u9' && grep -q 'ENG-2' '$T/u9'"
ok "other repo claim refusal changes no file in home" "[ \"\$(snap)\" = '$S0' ] && cmp '$T/merge9.before' '$SFT/bin/merge.sh' && cmp '$T/manifest9.before' '$SFT/snapshot/manifest.json'"
ok "other repo claim policy untouched" "cmp '$T/pol9.before' '$SFT/intake-policy.json'"

echo "--- active claim in an excluded repository"
fresh h11
install
base env PROJECT_NAME="Other App" GITHUB_REPO=acme/other-app "$T/template/setup/init.sh" add-repo </dev/null >"$T/add11" 2>&1 || { cat "$T/add11" >&2; exit 2; }
jq '.linear.excludedProjects = ["Other App"]' "$SFT/intake-policy.json" > "$T/pol11.tmp" && mv "$T/pol11.tmp" "$SFT/intake-policy.json"
cp "$SFT/intake-policy.json" "$T/pol11.before"
mkdir -p "$SFT/state/claims/other-app/ENG-3"
printf '%s\n' '{"issue":"ENG-3","repo":"acme/other-app","owner":"factory-lead","startedAt":"2026-01-01T00:00:00Z","attempts":0,"stage":"claimed","stageStartedAt":"2026-01-01T00:00:00Z"}' > "$SFT/state/claims/other-app/ENG-3/state.json"
append_line bin/merge.sh '# TEMPLATE EXCLUDED CLAIM CHANGE' "template excluded repo claim change"
cp "$SFT/bin/merge.sh" "$T/merge11.before"
cp "$SFT/snapshot/manifest.json" "$T/manifest11.before"
S0=$(snap)
upgrade >"$T/u11" 2>&1; rc=$?
ok "active claim in an excluded repository refuses upgrade" "[ $rc = 1 ] && grep -q 'refusing: running work found' '$T/u11' && grep -q 'ENG-3' '$T/u11'"
ok "excluded repo claim refusal changes no file in home" "[ \"\$(snap)\" = '$S0' ] && cmp '$T/merge11.before' '$SFT/bin/merge.sh' && cmp '$T/manifest11.before' '$SFT/snapshot/manifest.json'"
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

echo "--- parked claim with a live worker blocks"
fresh h17
install
mkdir -p "$SFT/state/claims/test-app/ENG-17"
printf '%s\n' '{"issue":"ENG-17","repo":"acme/test-app","stage":"spec","onHold":true,"dispatchId":"disp-17"}' > "$SFT/state/claims/test-app/ENG-17/state.json"
append_line bin/merge.sh '# TEMPLATE PARKED LIVE CHANGE' "template parked live change"
cp "$SFT/bin/merge.sh" "$T/merge17.before"
S0=$(snap)
upgrade >"$T/u17" 2>&1; rc=$?
ok "parked claim with a live dispatchId refuses upgrade and names it" "[ $rc = 1 ] && grep -q 'refusing: running work found' '$T/u17' && grep -q 'ENG-17' '$T/u17'"
ok "parked live worker refusal changes no file" "cmp '$T/merge17.before' '$SFT/bin/merge.sh' && [ \"\$(snap)\" = '$S0' ]"

echo "--- a stopped dispatch on a parked claim does not block"
fresh h17b
install
mkdir -p "$SFT/state/claims/test-app/ENG-17B"
printf '%s\n' '{"issue":"ENG-17B","repo":"acme/test-app","stage":"spec","onHold":true,"dispatchId":"disp-17b","stoppedDispatchId":"disp-17b"}' > "$SFT/state/claims/test-app/ENG-17B/state.json"
append_line bin/merge.sh '# TEMPLATE PARKED STOPPED CHANGE' "template parked stopped change"
upgrade >"$T/u17b" 2>&1; rc=$?
ok "parked claim whose worker is recorded stopped does not block upgrade" "[ $rc = 0 ] && grep -q 'TEMPLATE PARKED STOPPED CHANGE' '$SFT/bin/merge.sh'"

echo "--- a pending stale dispatch on a parked claim blocks"
fresh h17c
install
mkdir -p "$SFT/state/claims/test-app/ENG-17C"
printf '%s\n' '{"issue":"ENG-17C","repo":"acme/test-app","stage":"spec","onHold":true,"dispatchId":"disp-new","stoppedDispatchId":"disp-new","staleDispatchIds":["disp-old"]}' > "$SFT/state/claims/test-app/ENG-17C/state.json"
append_line bin/merge.sh '# TEMPLATE STALE DISPATCH CHANGE' "template stale dispatch change"
upgrade >"$T/u17c" 2>&1; rc=$?
ok "parked claim with a pending staleDispatchIds worker refuses upgrade and names it" "[ $rc = 1 ] && grep -q 'refusing: running work found' '$T/u17c' && grep -q 'ENG-17C' '$T/u17c'"
printf '%s\n' '{"issue":"ENG-17C","repo":"acme/test-app","stage":"spec","onHold":true,"staleDispatchId":"disp-ancient"}' > "$SFT/state/claims/test-app/ENG-17C/state.json"
upgrade >"$T/u17d" 2>&1; rc=$?
ok "parked claim with a pending singular staleDispatchId worker refuses upgrade" "[ $rc = 1 ] && grep -q 'refusing: running work found' '$T/u17d' && grep -q 'ENG-17C' '$T/u17d'"
rm -rf "$SFT/state/claims/test-app/ENG-17C"
upgrade >"$T/u17e" 2>&1; rc=$?
ok "after the stale dispatch is cleared the parked claim upgrade succeeds" "[ $rc = 0 ] && grep -q 'TEMPLATE STALE DISPATCH CHANGE' '$SFT/bin/merge.sh'"

echo "--- held merge-queue, e2e and pr locks block"
fresh h18
install
append_line bin/merge.sh '# TEMPLATE LOCK CHANGE' "template lock change"
cp "$SFT/bin/merge.sh" "$T/merge18.before"
"$SFT/bin/lock.sh" acquire merge-queue blocker 90 || exit 2
upgrade >"$T/u18a" 2>&1; rc=$?
ok "a held merge-queue lock blocks upgrade and is named" "[ $rc = 1 ] && grep -q 'refusing: running work found' '$T/u18a' && grep -q 'merge-queue' '$T/u18a'"
"$SFT/bin/lock.sh" release merge-queue blocker
"$SFT/bin/lock.sh" acquire e2e blocker 90 || exit 2
upgrade >"$T/u18b" 2>&1; rc=$?
ok "a held e2e lock blocks upgrade and is named" "[ $rc = 1 ] && grep -q 'refusing: running work found' '$T/u18b' && grep -q 'e2e' '$T/u18b'"
"$SFT/bin/lock.sh" release e2e blocker
"$SFT/bin/lock.sh" acquire pr-12 blocker 90 || exit 2
upgrade >"$T/u18c" 2>&1; rc=$?
ok "a held per-PR lock blocks upgrade and is named" "[ $rc = 1 ] && grep -q 'refusing: running work found' '$T/u18c' && grep -q 'pr-test-app-12' '$T/u18c'"
"$SFT/bin/lock.sh" release pr-12 blocker
mkdir -p "$SFT/state/locks/pr-12"
printf '{"owner":"blocker","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SFT/state/locks/pr-12/owner.json"
upgrade >"$T/u18d" 2>&1; rc=$?
ok "a held literal pr-12 lock directory blocks upgrade and is named" "[ $rc = 1 ] && grep -q 'refusing: running work found' '$T/u18d' && grep -q 'pr-12' '$T/u18d'"
rm -rf "$SFT/state/locks/pr-12"
"$SFT/bin/lock.sh" acquire claim-test-app-ENG-LOCK holder 90 || exit 2
upgrade >"$T/u18f" 2>&1; rc=$?
"$SFT/bin/lock.sh" release claim-test-app-ENG-LOCK holder
ok "a held per-ticket claim lock blocks upgrade and is named" "[ $rc = 1 ] && grep -q 'refusing: running work found' '$T/u18f' && grep -q 'claim-test-app-ENG-LOCK' '$T/u18f'"
"$SFT/bin/lock.sh" acquire pr-13 stale-owner 90 || exit 2
printf '{"owner":"stale-owner","since":"2000-01-01T00:00:00Z"}\n' > "$SFT/state/locks/pr-test-app-13/owner.json"
mkdir -p "$SFT/state/locks/pr-12"
printf '{"owner":"stale-owner","since":"2000-01-01T00:00:00Z"}\n' > "$SFT/state/locks/pr-12/owner.json"
ok "lock refusals changed no installed file" "cmp '$T/merge18.before' '$SFT/bin/merge.sh'"
upgrade >"$T/u18e" 2>&1; rc=$?
ok "upgrade succeeds after the locks are released and stale per-PR locks are ignored" "[ $rc = 0 ] && grep -q 'TEMPLATE LOCK CHANGE' '$SFT/bin/merge.sh'"
rm -rf "$SFT/state/locks/pr-12" "$SFT/state/locks/pr-test-app-13"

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
PATH="$T/failcp:$PATH" "$T/template/setup/init.sh" upgrade >"$T/u8" 2>&1; rc=$?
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
S0=$(snap)
upgrade --dry-run >"$T/u6" 2>&1; rc=$?
ok "dry run exits 0 and lists the changed file" "[ $rc = 0 ] && grep -q 'WOULD UPGRADE bin/merge.sh' '$T/u6' && grep -q 'nothing written' '$T/u6'"
ok "dry run changes no file in home" "[ \"\$(snap)\" = '$S0' ] && cmp '$T/merge6.before' '$SFT/bin/merge.sh' && cmp '$T/manifest6.before' '$SFT/snapshot/manifest.json'"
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

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
