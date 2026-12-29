#!/bin/bash
# tests/settings-suite.sh [REPO_DIR]
# Stub test suite for bin/settings.sh and the policy check changes. Uses a fake HOME, a temporary
# template copy and stub gh and orca. It never touches your real ~/.orca, your real gh or orca, or the network.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-settings-suite.XXXXXX") || exit 2
. "$(dirname "$0")/portable.sh" || exit 2
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/checkout" "$T/template/docs" "$T/template/policy" "$T/template/ofs"
printf '#!/bin/bash\n[ "$1 $2" = "auth status" ] && exit 0\necho stub\n' > "$T/stub/gh"
printf '#!/bin/bash\necho stub\n' > "$T/stub/orca"; chmod +x "$T/stub/gh" "$T/stub/orca"
export PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
for p in setup bin shim prechecks automations bots; do cp -R "$D/$p" "$T/template/$p" || exit 2; done
cp -R "$D/ofs/scorers" "$T/template/ofs/scorers" || exit 2
cp "$D/docs/PLAYBOOK.md" "$T/template/docs/PLAYBOOK.md" || exit 2
cp -R "$D/docs/playbook" "$T/template/docs/playbook" || exit 2
cp -R "$D/policy/." "$T/template/policy/" || exit 2
cp "$D/VERSION" "$T/template/VERSION" || exit 2
git -C "$T/template" init -q -b main || exit 2
git -C "$T/template" add -A || exit 2
git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qm initial || exit 2
export HOME="$T/home"
SFT="$HOME/.orca/software-factory"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/checkout" CHECKS_RE='^(build|test)' "$T/template/setup/init.sh" </dev/null >"$T/install.log" 2>&1 || { cat "$T/install.log" >&2; exit 2; }
SET="$SFT/bin/settings.sh"
POLF="$SFT/intake-policy.json"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

jq '
  .approvedByUser="2026-01-01" | .merge.approvedByUser="2026-01-01"
  | .linear.excludedProjects=[] | .linear.excludedTitlePrefixes=["[TEST]"]
  | .forbiddenProviders=["none"]
  | .models |= with_entries(.value=["stub/a","stub/b"])
  | .ideas.models |= with_entries(.value=["stub/a","stub/b"])
  | .limits.maxConcurrentImplementations=3 | .limits.maxRemediationAttempts=3 | .limits.maxHeldClaims=10
  | .merge.requiredCheckCount=2
  | .repositories["Test App"].path="'"$T/checkout"'" | .repositories["Test App"].slug="test-app"
  | .repositories["Test App"].team="ENG" | .repositories["Test App"].checksRe="^test"
  | .repositories["Test App"].requiredCheckCount=1 | .repositories["Test App"].allowBotMerge=false
' "$POLF" > "$T/fill.json" && cat "$T/fill.json" > "$POLF" || exit 2
cp -p "$POLF" "$T/base-policy.json"

use_base() { cp -p "$T/base-policy.json" "$POLF"; }
edit_policy() { jq "$1" "$POLF" > "$T/pol.edit" && cat "$T/pol.edit" > "$POLF"; }
run_cmd() {
  out=$(PATH="${RUN_PATH:+$RUN_PATH:}$PATH" FACTORY_SF="$SFT" "$SET" "$@" 2>"$T/err"); rc=$?
  # shellcheck disable=SC2034 # used inside the eval'd ok() assertions
  err=$(cat "$T/err")
}
one_json() { printf '%s' "$1" | jq -e -s 'length == 1 and (.[0] | type) == "object"' >/dev/null; }
row() { printf '%s' "$out" | jq -c --arg k "$1" --arg s "${2:-}" '.settings[] | select(.key == $k and (if $s == "" then true else .repository.slug == $s end))'; }
file_mode() { ls -l "$1" | cut -c1-10; }
file_mtime() { "${STAT_SNAP[@]}" "$1" | awk '{print $NF}'; }
backups_list() { find "$SFT/backups" -maxdepth 1 -mindepth 1 -name 'settings-*' 2>/dev/null | LC_ALL=C sort; }
backup_count() { backups_list | wc -l | tr -d ' '; }
log_count() { [ -f "$SFT/logs/factory.jsonl" ] && wc -l < "$SFT/logs/factory.jsonl" | tr -d ' ' || echo 0; }
same_except() { # BEFORE_JSON DEL_EXPR
  [ "$(jq -S "$2" "$1")" = "$(jq -S "$2" "$POLF")" ]
}
set_base_switch_on() { use_base; edit_policy '.dashboard.actions.settings=true'; }

"$D/bin/validate-policy.sh" "$T/base-policy.json" >"$T/base-val" 2>&1; rc=$?
ok "the test base policy passes validate-policy.sh with no FAIL" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/base-val'"

echo "--- show --json"
use_base
run_cmd show --json
ok "show exits 0 and prints one JSON object" "[ $rc = 0 ] && one_json \"\$out\""
ok "show reports schemaVersion 1, ok true and four rows" "printf '%s' \"\$out\" | jq -e '.schemaVersion==1 and .ok==true and (.settings|length)==4' >/dev/null"
ok "show lists both global limits then allowBotMerge and prScreenshots" "printf '%s' \"\$out\" | jq -e '[.settings[].key]==[\"limits.maxConcurrentImplementations\",\"limits.maxRemediationAttempts\",\"allowBotMerge\",\"prScreenshots\"]' >/dev/null"
ok "switch off: actionsEnabled is false, exit 0 and every row is not editable" "printf '%s' \"\$out\" | jq -e '.actionsEnabled==false and all(.settings[]; .editable==false and .notEditableReason==\"switch-off\")' >/dev/null"
ok "moreFreedomWhen is increase, true and null per row" "printf '%s' \"\$out\" | jq -e '(.settings[]|select(.key==\"limits.maxConcurrentImplementations\").moreFreedomWhen==\"increase\") and (.settings[]|select(.key==\"limits.maxRemediationAttempts\").moreFreedomWhen==\"increase\") and (.settings[]|select(.key==\"allowBotMerge\").moreFreedomWhen==true) and (.settings[]|select(.key==\"prScreenshots\").moreFreedomWhen==null)' >/dev/null"
ok "locked appears only on allowBotMerge rows" "printf '%s' \"\$out\" | jq -e '([.settings[]|select(.key==\"allowBotMerge\")]|all(has(\"locked\"))) and ([.settings[]|select(.key!=\"allowBotMerge\")]|all(has(\"locked\")|not))' >/dev/null"
ok "allowBotMerge row has repository slug and display name" "printf '%s' \"\$out\" | jq -e '.settings[]|select(.key==\"allowBotMerge\")|.repository=={slug:\"test-app\",name:\"Test App\"}' >/dev/null"
ok "allowBotMerge options omit true while global merging is off" "[ \"\$(row allowBotMerge | jq -c '.options')\" = '[false]' ]"

use_base
edit_policy 'del(.limits.maxRemediationAttempts) | del(.repositories["Test App"].allowBotMerge) | del(.repositories["Test App"].prScreenshots) | .merge.allowBotMerge=true | .prScreenshots="ui-only"'
run_cmd show --json
ok "missing limit reports value null with default effective 3 and source default" "printf '%s' \"\$out\" | jq -e '.settings[]|select(.key==\"limits.maxRemediationAttempts\")|.value==null and .effective==3 and .source==\"default\" and .editable==false and .notEditableReason==\"missing\"' >/dev/null"
ok "missing allowBotMerge reports value null, inherited effective true and source policy" "printf '%s' \"\$out\" | jq -e '.settings[]|select(.key==\"allowBotMerge\")|.value==null and .effective==true and .source==\"policy\" and .options==[true,false]' >/dev/null"
ok "missing prScreenshots reports value null, inherited ui-only and source policy" "printf '%s' \"\$out\" | jq -e '.settings[]|select(.key==\"prScreenshots\")|.value==null and .effective==\"ui-only\" and .source==\"policy\"' >/dev/null"

use_base
edit_policy 'del(.limits.maxRemediationAttempts) | .dashboard.actions.settings=true'
run_cmd show --json
ok "missing limit stays not editable with reason missing while the switch is on" "printf '%s' \"\$out\" | jq -e '.actionsEnabled==true and (.settings[]|select(.key==\"limits.maxRemediationAttempts\")|.editable==false and .notEditableReason==\"missing\") and (.settings[]|select(.key==\"limits.maxConcurrentImplementations\")|.editable==true and .notEditableReason==null)' >/dev/null"
cp -p "$POLF" "$T/before.pol"
rm -rf "$SFT"/backups/settings-*
run_cmd set --json --key limits.maxRemediationAttempts --old 3 --new 4
ok "setting a missing limit refuses with value-changed current null and effective 3" "[ $rc = 1 ] && printf '%s' \"\$out\" | jq -e '.code==\"value-changed\" and .current==null and .effective==3' >/dev/null"
ok "a refused missing limit leaves the policy unchanged and writes no backup" "cmp -s '$T/before.pol' '$POLF' && [ \"\$(backup_count)\" = 0 ]"

use_base
edit_policy 'del(.prScreenshots) | del(.repositories["Test App"].prScreenshots)'
run_cmd show --json
ok "prScreenshots falls back to off with source default when both keys are missing" "printf '%s' \"\$out\" | jq -e '.settings[]|select(.key==\"prScreenshots\")|.value==null and .effective==\"off\" and .source==\"default\"' >/dev/null"

use_base
edit_policy '.merge.allowBotMerge=true'
run_cmd show --json
ok "global merging on with repository false reports effective false from repository" "printf '%s' \"\$out\" | jq -e '.settings[]|select(.key==\"allowBotMerge\")|.effective==false and .source==\"repository\" and .options==[true,false]' >/dev/null"
edit_policy '.repositories["Test App"].allowBotMerge=true'
run_cmd show --json
ok "global and repository merging on reports effective true from repository" "printf '%s' \"\$out\" | jq -e '.settings[]|select(.key==\"allowBotMerge\")|.effective==true and .source==\"repository\"' >/dev/null"
edit_policy '.merge.mode="auto"'
run_cmd show --json
ok "options leave out true while the applicable merge mode is auto" "[ \"\$(row allowBotMerge | jq -c '.options')\" = '[false]' ]"
edit_policy '.merge.mode="onApproval" | .repositories["Test App"].mergeMode="auto"'
run_cmd show --json
ok "options leave out true when the repository mergeMode overrides to auto" "[ \"\$(row allowBotMerge | jq -c '.options')\" = '[false]' ]"
use_base
edit_policy '.merge.allowBotMerge=true | .merge.mode="auto" | .repositories["Test App"].mergeMode="onApproval"'
run_cmd show --json
ok "options include true when repository mergeMode overrides to onApproval" "[ \"\$(row allowBotMerge | jq -c '.options')\" = '[true,false]' ]"

use_base
edit_policy '.repositories["Test App"].allowBotMergeLocked=true'
run_cmd show --json
ok "locked wins over switch-off in notEditableReason" "printf '%s' \"\$out\" | jq -e '.settings[]|select(.key==\"allowBotMerge\")|.locked==true and .editable==false and .notEditableReason==\"locked\"' >/dev/null"
ok "other rows of a locked repository still report switch-off while the switch is off" "printf '%s' \"\$out\" | jq -e '.settings[]|select(.key==\"prScreenshots\")|.editable==false and .notEditableReason==\"switch-off\"' >/dev/null"
edit_policy '.dashboard.actions.settings=true'
run_cmd show --json
ok "with the switch on, locked allowBotMerge stays not editable and other settings stay editable" "printf '%s' \"\$out\" | jq -e '(.settings[]|select(.key==\"allowBotMerge\")|.editable==false and .notEditableReason==\"locked\") and (.settings[]|select(.key==\"prScreenshots\")|.editable==true and .notEditableReason==null) and (.settings[]|select(.key==\"limits.maxConcurrentImplementations\")|.editable==true and .notEditableReason==null)' >/dev/null"
edit_policy '.repositories["Test App"].allowBotMergeLocked="yes"'
run_cmd show --json
ok "any value other than false marks a repository as locked" "printf '%s' \"\$out\" | jq -e '.settings[]|select(.key==\"allowBotMerge\")|.locked==true and .notEditableReason==\"locked\"' >/dev/null"

set_base_switch_on
edit_policy '.repositories["Test App"].allowBotMerge="yes"'
run_cmd show --json
ok "an invalid stored allowBotMerge reports not editable with reason missing" "printf '%s' \"\$out\" | jq -e '.settings[]|select(.key==\"allowBotMerge\")|.value==\"yes\" and .editable==false and .notEditableReason==\"missing\"' >/dev/null"
edit_policy '.repositories["Test App"].allowBotMergeLocked=true'
run_cmd show --json
ok "locked still wins on allowBotMerge when the stored value is invalid" "printf '%s' \"\$out\" | jq -e '.settings[]|select(.key==\"allowBotMerge\")|.editable==false and .notEditableReason==\"locked\"' >/dev/null"

set_base_switch_on
edit_policy '.repositories["Test App"].prScreenshots="on"'
run_cmd show --json
ok "an invalid stored prScreenshots reports not editable with reason missing" "printf '%s' \"\$out\" | jq -e '.settings[]|select(.key==\"prScreenshots\")|.value==\"on\" and .editable==false and .notEditableReason==\"missing\"' >/dev/null"

use_base
edit_policy '.repositories["Test App"].allowBotMerge="yes" | .repositories["Test App"].prScreenshots="on"'
run_cmd show --json
ok "an invalid stored repository value wins over switch-off in notEditableReason" "printf '%s' \"\$out\" | jq -e '.actionsEnabled==false and (.settings[]|select(.key==\"allowBotMerge\")|.editable==false and .notEditableReason==\"missing\") and (.settings[]|select(.key==\"prScreenshots\")|.editable==false and .notEditableReason==\"missing\")' >/dev/null"

set_base_switch_on
edit_policy 'del(.repositories["Test App"].allowBotMerge) | del(.repositories["Test App"].prScreenshots)'
run_cmd show --json
ok "missing repository keys stay editable with the switch on because --old unset can match them" "printf '%s' \"\$out\" | jq -e '(.settings[]|select(.key==\"allowBotMerge\")|.value==null and .editable==true and .notEditableReason==null) and (.settings[]|select(.key==\"prScreenshots\")|.value==null and .editable==true and .notEditableReason==null)' >/dev/null"

echo "--- set happy paths"
set_base_switch_on
cp -p "$POLF" "$T/before.pol"
mode_before=$(file_mode "$POLF")
# shellcheck disable=SC2034 # used inside the eval'd ok() assertion
logs_before=$(log_count)
rm -rf "$SFT"/backups/settings-*
run_cmd set --json --key limits.maxConcurrentImplementations --old 3 --new 5
ok "raising a limit exits 0 with one JSON success object" "[ $rc = 0 ] && one_json \"\$out\""
ok "raising a limit reports old, new, effective and moreFreedom true" "printf '%s' \"\$out\" | jq -e '.ok==true and .changed==true and .key==\"limits.maxConcurrentImplementations\" and .repository==null and .old==3 and .new==5 and .effective==5 and .moreFreedom==true and .notes==[]' >/dev/null"
ok "the limit value is written in the policy" "jq -e '.limits.maxConcurrentImplementations==5' '$POLF' >/dev/null"
ok "every other key keeps its value" "same_except '$T/before.pol' 'del(.limits.maxConcurrentImplementations)'"
ok "the policy file permissions are unchanged" "[ \"\$(file_mode '$POLF')\" = '$mode_before' ]"
ok "a backup copy of the old policy exists under backups/settings-*" "[ \"\$(backup_count)\" = 1 ] && cmp -s '$T/before.pol' \"\$(backups_list | head -n 1)/intake-policy.json\""
ok "one settings log line was appended with the key, repository, old, new and moreFreedom and no path" "[ \"\$(log_count)\" = \$((logs_before + 1)) ] && tail -n 1 '$SFT/logs/factory.jsonl' | jq -e '.stage==\"settings\" and .result==\"key=limits.maxConcurrentImplementations repository=global old=3 new=5 moreFreedom=true\" and .key==\"limits.maxConcurrentImplementations\" and .old==3 and .new==5 and .moreFreedom==true' >/dev/null && ! tail -n 1 '$SFT/logs/factory.jsonl' | grep -q '/'"

set_base_switch_on
edit_policy '.limits.maxRemediationAttempts=4'
run_cmd set --json --key limits.maxRemediationAttempts --old 4 --new 2
ok "lowering a limit reports moreFreedom false and running-work-continues" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.ok==true and .changed==true and .old==4 and .new==2 and .effective==2 and .moreFreedom==false and .notes==[\"running-work-continues\"]' >/dev/null"

set_base_switch_on
run_cmd set --json --key limits.maxRemediationAttempts --old 3 --new 4
ok "raising maxRemediationAttempts reports moreFreedom true" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.moreFreedom==true and .notes==[]' >/dev/null"

set_base_switch_on
edit_policy 'del(.repositories["Test App"].prScreenshots)'
cp -p "$POLF" "$T/before.pol"
run_cmd set --json --key prScreenshots --repo test-app --old unset --new ui-only
ok "setting a missing repository prScreenshots exits 0 with old null" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.ok==true and .changed==true and .key==\"prScreenshots\" and .repository=={slug:\"test-app\",name:\"Test App\"} and .old==null and .new==\"ui-only\" and .effective==\"ui-only\" and .moreFreedom==false and .notes==[]' >/dev/null"
ok "the explicit repository prScreenshots key is written" "jq -e '.repositories[\"Test App\"].prScreenshots==\"ui-only\"' '$POLF' >/dev/null"
ok "the global prScreenshots key is untouched" "same_except '$T/before.pol' 'del(.repositories[\"Test App\"].prScreenshots)'"

set_base_switch_on
edit_policy '.repositories["Test App"].prScreenshots="always"'
run_cmd set --json --key prScreenshots --repo test-app --old always --new off
ok "changing an existing prScreenshots exits 0 and never reports moreFreedom" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.old==\"always\" and .new==\"off\" and .effective==\"off\" and .moreFreedom==false and .notes==[]' >/dev/null"

set_base_switch_on
edit_policy '.merge.allowBotMerge=true | del(.repositories["Test App"].allowBotMerge)'
cp -p "$POLF" "$T/before.pol"
run_cmd set --json --key allowBotMerge --repo test-app --old unset --new true
ok "setting a missing allowBotMerge from unset to true exits 0 and is not moreFreedom" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.old==null and .new==true and .effective==true and .moreFreedom==false and .notes==[]' >/dev/null"
ok "allowBotMerge writes the repository key and leaves global merging untouched" "same_except '$T/before.pol' 'del(.repositories[\"Test App\"].allowBotMerge)' && jq -e '.repositories[\"Test App\"].allowBotMerge==true and .merge.allowBotMerge==true' '$POLF' >/dev/null"

set_base_switch_on
edit_policy '.merge.allowBotMerge=true'
run_cmd set --json --key allowBotMerge --repo test-app --old false --new true
ok "allowBotMerge false to true reports moreFreedom true" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.old==false and .new==true and .effective==true and .moreFreedom==true' >/dev/null"

set_base_switch_on
edit_policy '.merge.allowBotMerge=true | .repositories["Test App"].allowBotMerge=true'
run_cmd set --json --key allowBotMerge --repo test-app --old true --new false
ok "switching allowBotMerge off stays allowed with global merging on" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.old==true and .new==false and .effective==false and .moreFreedom==false' >/dev/null"

set_base_switch_on
edit_policy '.merge.allowBotMerge=false | .merge.mode="auto" | .repositories["Test App"].allowBotMerge=true'
run_cmd set --json --key allowBotMerge --repo test-app --old true --new false
ok "switching allowBotMerge off stays allowed while global merging is off and mode is auto" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.new==false and .effective==false' >/dev/null"

set_base_switch_on
edit_policy '.repositories["Test App"].prScreenshots="off"'
run_cmd set --json --key prScreenshots --repo test-app --old off --new off
ok "a no-op setting exits 0 with changed false" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.ok==true and .changed==false and .old==\"off\" and .new==\"off\" and .effective==\"off\" and .moreFreedom==false and .notes==[]' >/dev/null"

set_base_switch_on
# shellcheck disable=SC2034 # used inside the eval'd ok() assertion
before_backups=$(backups_list)
before_mtime=$(file_mtime "$POLF")
run_cmd set --json --key limits.maxConcurrentImplementations --old 3 --new 3
ok "a no-op limit set exits 0 with changed false, moreFreedom false and no notes" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.changed==false and .old==3 and .new==3 and .effective==3 and .moreFreedom==false and .notes==[]' >/dev/null"
ok "a no-op writes no backup and leaves the policy mtime unchanged" "[ \"\$(backups_list)\" = \"\$before_backups\" ] && [ \"\$(file_mtime '$POLF')\" = '$before_mtime' ]"

echo "--- set refusals"
use_base
cp -p "$POLF" "$T/before.pol"
rm -rf "$SFT"/backups/settings-*
run_cmd set --json --key limits.maxConcurrentImplementations --old 3 --new 4
ok "set refuses with exit 1 switch-off while the switch is off" "[ $rc = 1 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.ok==false and .changed==false and .code==\"switch-off\" and .key==\"limits.maxConcurrentImplementations\" and .repository==null' >/dev/null"
ok "switch-off leaves the policy byte for byte unchanged and writes no backup" "cmp -s '$T/before.pol' '$POLF' && [ \"\$(backup_count)\" = 0 ]"

use_base
edit_policy '.dashboard.actions.settings="true"'
run_cmd set --json --key limits.maxConcurrentImplementations --old 3 --new 4
ok "the switch is on only for the JSON value true" "[ $rc = 1 ] && printf '%s' \"\$out\" | jq -e '.code==\"switch-off\"' >/dev/null"

use_base
edit_policy '.dashboard.actions.settings=true | .repositories["Test App"].allowBotMergeLocked=true'
cp -p "$POLF" "$T/before.pol"
run_cmd set --json --key allowBotMerge --repo test-app --old false --new true
ok "a locked repository refuses allowBotMerge with exit 1 locked" "[ $rc = 1 ] && printf '%s' \"\$out\" | jq -e '.ok==false and .changed==false and .code==\"locked\" and .key==\"allowBotMerge\" and .repository.slug==\"test-app\"' >/dev/null"
ok "a locked refusal leaves the policy unchanged" "cmp -s '$T/before.pol' '$POLF'"
run_cmd set --json --key allowBotMerge --repo test-app --old false --new false
ok "a locked repository also refuses switching merging off or a no-op" "[ $rc = 1 ] && printf '%s' \"\$out\" | jq -e '.code==\"locked\"' >/dev/null"
run_cmd set --json --key prScreenshots --repo test-app --old unset --new always
ok "other settings of a locked repository stay editable" "[ $rc = 0 ] && printf '%s' \"\$out\" | jq -e '.changed==true and .new==\"always\"' >/dev/null"

use_base
edit_policy '.dashboard.actions.settings=true | .repositories["Test App"].allowBotMergeLocked=null'
run_cmd set --json --key allowBotMerge --repo test-app --old false --new false
ok "an allowBotMergeLocked value other than false locks the merge change" "[ $rc = 1 ] && printf '%s' \"\$out\" | jq -e '.code==\"locked\"' >/dev/null"

use_base
edit_policy '.dashboard.actions.settings=true'
cp -p "$POLF" "$T/before.pol"
run_cmd set --json --key limits.maxConcurrentImplementations --old 4 --new 5
ok "a mismatched old value refuses with exit 1 value-changed and reports current and effective" "[ $rc = 1 ] && printf '%s' \"\$out\" | jq -e '.ok==false and .changed==false and .code==\"value-changed\" and .message==\"The setting has changed since it was read.\" and .key==\"limits.maxConcurrentImplementations\" and .repository==null and .current==3 and .effective==3' >/dev/null"
ok "value-changed leaves the old policy untouched" "cmp -s '$T/before.pol' '$POLF'"

use_base
edit_policy '.dashboard.actions.settings=true | .merge.allowBotMerge=true | del(.repositories["Test App"].allowBotMerge)'
run_cmd set --json --key allowBotMerge --repo test-app --old false --new true
ok "a missing key reported as old false refuses with current null and inherited effective true" "[ $rc = 1 ] && printf '%s' \"\$out\" | jq -e '.code==\"value-changed\" and .current==null and .effective==true' >/dev/null"

use_base
edit_policy '.dashboard.actions.settings=true'
cp -p "$POLF" "$T/before.pol"
run_cmd set --json --key allowBotMerge --repo test-app --old false --new true
ok "allowBotMerge true is refused while global merging is off" "[ $rc = 1 ] && printf '%s' \"\$out\" | jq -e '.code==\"approval-not-required\" and .key==\"allowBotMerge\" and .repository.slug==\"test-app\"' >/dev/null"
ok "approval-not-required leaves the policy unchanged" "cmp -s '$T/before.pol' '$POLF'"

use_base
edit_policy '.dashboard.actions.settings=true | .merge.allowBotMerge=true | .merge.mode="auto"'
run_cmd set --json --key allowBotMerge --repo test-app --old false --new true
ok "allowBotMerge true is refused while the applicable mode is auto" "[ $rc = 1 ] && printf '%s' \"\$out\" | jq -e '.code==\"approval-not-required\"' >/dev/null"

use_base
edit_policy '.dashboard.actions.settings=true | .merge.allowBotMerge=true | .repositories["Test App"].mergeMode="auto"'
run_cmd set --json --key allowBotMerge --repo test-app --old false --new true
ok "allowBotMerge true is refused when the repository mergeMode is auto" "[ $rc = 1 ] && printf '%s' \"\$out\" | jq -e '.code==\"approval-not-required\"' >/dev/null"

use_base
edit_policy '.dashboard.actions.settings=true | .merge.allowBotMerge=true | del(.merge.mode)'
run_cmd set --json --key allowBotMerge --repo test-app --old false --new true
ok "allowBotMerge true is refused when the merge mode is missing" "[ $rc = 1 ] && printf '%s' \"\$out\" | jq -e '.code==\"approval-not-required\"' >/dev/null"

use_base
edit_policy '.dashboard.actions.settings=true | .merge.allowBotMerge=true | .merge.mode="sometimes"'
run_cmd set --json --key allowBotMerge --repo test-app --old false --new true
ok "allowBotMerge true is refused when the merge mode is unreadable" "[ $rc = 1 ] && printf '%s' \"\$out\" | jq -e '.code==\"approval-not-required\"' >/dev/null"

echo "--- set input errors"
use_base
edit_policy '.dashboard.actions.settings=true'
cp -p "$POLF" "$T/before.pol"
run_cmd set --json --key not.a.key --old 1 --new 2
ok "unknown key exits 2 with code unknown-key" "[ $rc = 2 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.ok==false and .changed==false and .code==\"unknown-key\"' >/dev/null"
run_cmd set --json --key prScreenshots --repo no-such-repo --old unset --new off
ok "unknown repository exits 2 with code unknown-repository" "[ $rc = 2 ] && printf '%s' \"\$out\" | jq -e '.code==\"unknown-repository\"' >/dev/null"
run_cmd set --json --key limits.maxConcurrentImplementations --repo test-app --old 3 --new 4
ok "--repo given for a limit exits 2 with code bad-arguments" "[ $rc = 2 ] && printf '%s' \"\$out\" | jq -e '.code==\"bad-arguments\"' >/dev/null"
run_cmd set --json --key prScreenshots --old off --new always
ok "--repo missing for a repository setting exits 2 with code bad-arguments" "[ $rc = 2 ] && printf '%s' \"\$out\" | jq -e '.code==\"bad-arguments\"' >/dev/null"
for bad in 0 21; do
  run_cmd set --json --key limits.maxConcurrentImplementations --old 3 --new "$bad"
  ok "maxConcurrentImplementations new value $bad exits 2 with code bad-value" "[ $rc = 2 ] && printf '%s' \"\$out\" | jq -e '.code==\"bad-value\"' >/dev/null"
done
for bad in 0 6; do
  run_cmd set --json --key limits.maxRemediationAttempts --old 3 --new "$bad"
  ok "maxRemediationAttempts new value $bad exits 2 with code bad-value" "[ $rc = 2 ] && printf '%s' \"\$out\" | jq -e '.code==\"bad-value\"' >/dev/null"
done
run_cmd set --json --key limits.maxConcurrentImplementations --old 3 --new 4.5
ok "a non-integer limit exits 2 with code bad-value" "[ $rc = 2 ] && printf '%s' \"\$out\" | jq -e '.code==\"bad-value\"' >/dev/null"
run_cmd set --json --key limits.maxConcurrentImplementations --old unset --new 4
ok "--old unset for a limit exits 2 with code bad-value" "[ $rc = 2 ] && printf '%s' \"\$out\" | jq -e '.code==\"bad-value\"' >/dev/null"
run_cmd set --json --key allowBotMerge --repo test-app --old false --new yes
ok "a non-boolean allowBotMerge exits 2 with code bad-value" "[ $rc = 2 ] && printf '%s' \"\$out\" | jq -e '.code==\"bad-value\"' >/dev/null"
run_cmd set --json --key allowBotMerge --repo test-app --old maybe --new true
ok "a non-boolean old allowBotMerge exits 2 with code bad-value" "[ $rc = 2 ] && printf '%s' \"\$out\" | jq -e '.code==\"bad-value\"' >/dev/null"
run_cmd set --json --key prScreenshots --repo test-app --old off --new sometimes
ok "an unknown prScreenshots value exits 2 with code bad-value" "[ $rc = 2 ] && printf '%s' \"\$out\" | jq -e '.code==\"bad-value\"' >/dev/null"
run_cmd set --json --key allowBotMerge --repo test-app --old unset --new unset
ok "--new unset exits 2 with code bad-value" "[ $rc = 2 ] && printf '%s' \"\$out\" | jq -e '.code==\"bad-value\"' >/dev/null"
rc=0; out=$(FACTORY_SF="$SFT" "$SET" set --key limits.maxConcurrentImplementations --old 3 --new 4 2>"$T/err") || rc=$?
ok "set without --json prints usage to stderr, no stdout and exits 2" "[ $rc = 2 ] && [ -z \"\$out\" ] && grep -q 'Usage:' '$T/err'"
rc=0; out=$(FACTORY_SF="$SFT" "$SET" show 2>"$T/err") || rc=$?
ok "show without --json prints usage to stderr, no stdout and exits 2" "[ $rc = 2 ] && [ -z \"\$out\" ] && grep -q 'Usage:' '$T/err'"
run_cmd show --json --extra
ok "show with an extra argument exits 2 with one bad-arguments JSON object" "[ $rc = 2 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"bad-arguments\"' >/dev/null"
run_cmd set --json --bogus
ok "set with an unknown argument exits 2 with one bad-arguments JSON object" "[ $rc = 2 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"bad-arguments\"' >/dev/null"
ok "input errors leave the policy unchanged" "cmp -s '$T/before.pol' '$POLF'"

echo "--- order and safety"
set_base_switch_on
cp -p "$POLF" "$T/before.pol"
rm -rf "$SFT"/backups/settings-*
mv "$SFT/bin/validate-policy.sh" "$T/val.real"
cat > "$SFT/bin/validate-policy.sh" <<'EOF'
#!/bin/bash
echo "FAIL  fake policy check failed"
exit 1
EOF
chmod +x "$SFT/bin/validate-policy.sh"
run_cmd set --json --key limits.maxConcurrentImplementations --old 3 --new 4
ok "a failing policy check exits 3 with code policy-check-failed" "[ $rc = 3 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.ok==false and .changed==false and .code==\"policy-check-failed\"' >/dev/null"
ok "a failing policy check leaves the old file byte for byte unchanged" "cmp -s '$T/before.pol' '$POLF'"
ok "a failing policy check leaves no temporary file behind" "! find '$SFT' -maxdepth 1 -name '.intake-policy.json.tmp.*' | grep -q ."
ok "validator output goes to stderr and not stdout" "printf '%s' \"\$err\" | grep -q 'FAIL  fake policy check failed' && ! printf '%s' \"\$out\" | grep -q 'FAIL'"
mv "$T/val.real" "$SFT/bin/validate-policy.sh"
chmod +x "$SFT/bin/validate-policy.sh"

set_base_switch_on
cp -p "$POLF" "$T/before.pol"
chmod -x "$SFT/bin/validate-policy.sh"
run_cmd set --json --key limits.maxConcurrentImplementations --old 3 --new 4
chmod +x "$SFT/bin/validate-policy.sh"
ok "a non-executable policy check refuses with exit 3 policy-check-failed" "[ $rc = 3 ] && printf '%s' \"\$out\" | jq -e '.code==\"policy-check-failed\"' >/dev/null && cmp -s '$T/before.pol' '$POLF'"

echo "--- write failures keep full paths out of output"
real_mkdir=$(command -v mkdir); real_cp=$(command -v cp); real_mv=$(command -v mv)
mkdir -p "$T/fail-mkdir" "$T/fail-cp-backup" "$T/fail-cp-tmp" "$T/fail-mv"
cat > "$T/fail-mkdir/mkdir" <<EOF
#!/bin/bash
case "\$*" in
  *backups/settings-*) echo "mkdir: /secret/full/backup/path: Permission denied" >&2; exit 1;;
esac
exec "$real_mkdir" "\$@"
EOF
cat > "$T/fail-cp-backup/cp" <<EOF
#!/bin/bash
case "\$*" in
  *backups/settings-*) echo "cp: /secret/full/backup/path: Permission denied" >&2; exit 1;;
esac
exec "$real_cp" "\$@"
EOF
cat > "$T/fail-cp-tmp/cp" <<EOF
#!/bin/bash
case "\$*" in
  *intake-policy.json.tmp*) echo "cp: /secret/full/temp/path: Permission denied" >&2; exit 1;;
esac
exec "$real_cp" "\$@"
EOF
cat > "$T/fail-mv/mv" <<EOF
#!/bin/bash
case "\$*" in
  *intake-policy.json) echo "mv: /secret/full/policy/path: Permission denied" >&2; exit 1;;
esac
exec "$real_mv" "\$@"
EOF
chmod +x "$T/fail-mkdir/mkdir" "$T/fail-cp-backup/cp" "$T/fail-cp-tmp/cp" "$T/fail-mv/mv"
for fail_case in fail-mkdir fail-cp-backup fail-cp-tmp fail-mv; do
  set_base_switch_on
  cp -p "$POLF" "$T/before.pol"
  rm -rf "$SFT"/backups/settings-*
  RUN_PATH="$T/$fail_case"
  run_cmd set --json --key limits.maxConcurrentImplementations --old 3 --new 4
  RUN_PATH=""
  ok "a failed $fail_case exits 3 write-failed with one JSON object and a short plain message" "[ $rc = 3 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"write-failed\" and (.message|length)>0' >/dev/null && printf '%s' \"\$err\" | grep -q '^settings: could not '"
  ok "a failed $fail_case keeps full paths out of stdout and stderr" "! printf '%s%s' \"\$out\" \"\$err\" | grep -Eq '/secret/full/|$T/|$SFT/' && ! printf '%s' \"\$err\" | grep -q '/'"
  ok "a failed $fail_case leaves the policy unchanged" "cmp -s '$T/before.pol' '$POLF'"
done
ok "a failed mv leaves no temporary policy file behind" "! find '$SFT' -maxdepth 1 -name '.intake-policy.json.tmp.*' | grep -q ."

set_base_switch_on
cp -p "$POLF" "$T/before.pol"
FACTORY_SF="$SFT" FACTORY_DEFER_PROJECT=1 "$SFT/bin/lock.sh" acquire settings other-owner 5
run_cmd set --json --key limits.maxConcurrentImplementations --old 3 --new 4
ok "a held settings lock gives exit 3 busy and leaves the policy unchanged" "[ $rc = 3 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"busy\"' >/dev/null && cmp -s '$T/before.pol' '$POLF'"
FACTORY_SF="$SFT" FACTORY_DEFER_PROJECT=1 "$SFT/bin/lock.sh" release settings other-owner
FACTORY_SF="$SFT" FACTORY_DEFER_PROJECT=1 "$SFT/bin/lock.sh" acquire install other-owner 5
run_cmd set --json --key limits.maxConcurrentImplementations --old 3 --new 4
ok "a held install lock gives exit 3 busy and leaves the policy unchanged" "[ $rc = 3 ] && printf '%s' \"\$out\" | jq -e '.code==\"busy\"' >/dev/null && cmp -s '$T/before.pol' '$POLF'"
FACTORY_SF="$SFT" FACTORY_DEFER_PROJECT=1 "$SFT/bin/lock.sh" release install other-owner
run_cmd set --json --key limits.maxConcurrentImplementations --old 3 --new 4
ok "after the locks are free, set succeeds and releases the settings lock" "[ $rc = 0 ] && [ ! -d '$SFT/state/locks/settings' ]"

echo "--- a live replacement marker answers busy JSON without changing anything"
set_base_switch_on
cp -p "$POLF" "$T/before.pol"
jq -nc --arg owner "orca-factory-update:999" --arg setAt "$(date -u +%FT%TZ)" --arg target "$SFT" \
  '{owner:$owner,setAt:$setAt,target:$target}' > "$SFT/state/replacing.json"
cp -p "$SFT/state/replacing.json" "$T/marker-before.pol"
run_cmd show --json
ok "show during replacement exits 3 busy with one JSON object" "[ $rc = 3 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.ok==false and .changed==false and .code==\"busy\" and (.message|test(\"install\";\"i\"))' >/dev/null"
run_cmd set --json --key limits.maxConcurrentImplementations --old 3 --new 4
ok "set during replacement exits 3 busy with one JSON object naming the key" "[ $rc = 3 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.ok==false and .changed==false and .code==\"busy\" and .key==\"limits.maxConcurrentImplementations\"' >/dev/null"
ok "replacement refusal keeps the marker and policy unchanged and leaves no running record" "cmp -s '$T/marker-before.pol' '$SFT/state/replacing.json' && cmp -s '$T/before.pol' '$POLF' && [ -z \"\$(find '$SFT/state/running' -maxdepth 1 -type f -name '*.json' -print 2>/dev/null)\" ]"
rm -f "$SFT/state/replacing.json"
run_cmd show --json
ok "show succeeds again after the replacement marker is removed" "[ $rc = 0 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.ok==true' >/dev/null"
ok "a successful show leaves no running record" "[ -z \"\$(find '$SFT/state/running' -maxdepth 1 -type f -name '*.json' -print 2>/dev/null)\" ]"
rm -f "$SFT/state/replacing-generation"

use_base
edit_policy '.dashboard.actions.settings=true'
cp -p "$POLF" "$T/before.pol"
chmod 640 "$POLF"
run_cmd set --json --key limits.maxConcurrentImplementations --old 3 --new 4
ok "a successful set preserves non-default file permissions" "[ $rc = 0 ] && [ \"\$(file_mode '$POLF')\" = '-rw-r-----' ]"
rm -f "$POLF"
run_cmd set --json --key limits.maxConcurrentImplementations --old 3 --new 4
ok "an unreadable or missing policy gives exit 3 policy-unreadable" "[ $rc = 3 ] && printf '%s' \"\$out\" | jq -e '.code==\"policy-unreadable\"' >/dev/null"
run_cmd show --json
ok "show on an unreadable policy gives exit 3 policy-unreadable with one JSON object" "[ $rc = 3 ] && one_json \"\$out\" && printf '%s' \"\$out\" | jq -e '.code==\"policy-unreadable\"' >/dev/null"
printf '{ not json\n' > "$POLF"
run_cmd show --json
ok "show on invalid JSON gives exit 3 policy-unreadable" "[ $rc = 3 ] && printf '%s' \"\$out\" | jq -e '.code==\"policy-unreadable\"' >/dev/null"
cp -p "$T/before.pol" "$POLF"

echo "--- a replacement completion during startup answers busy JSON too"
set_base_switch_on
cp -p "$POLF" "$T/before.pol"
rm -f "$SFT/state/replacing-generation"
i=0
while [ "$i" -lt 205 ]; do
  i=$((i+1))
  printf '{"pid":%d,"startedAt":"Thu Jan  1 00:00:00 1970","script":"old-dead.sh","at":"x"}\n' $((5040000+i)) > "$SFT/state/running/race-$i.json"
done
mkdir -p "$T/psholdbin"
REAL_PS=$(command -v ps)
cat > "$T/psholdbin/ps" <<EOF
#!/bin/bash
: > "$T/settings-race.ready"
i=0
while [ ! -f "$T/settings-race.release" ] && [ "\$i" -lt 200 ]; do sleep 0.05; i=\$((i+1)); done
exec "$REAL_PS" "\$@"
EOF
chmod +x "$T/psholdbin/ps"
PATH="$T/psholdbin:$PATH" FACTORY_SF="$SFT" "$SET" show --json > "$T/settings-race.out" 2>"$T/settings-race.err" &
race_pid=$!
i=0
while [ ! -f "$T/settings-race.ready" ] && [ "$i" -lt 100 ]; do sleep 0.05; i=$((i+1)); done
if [ -f "$T/settings-race.ready" ]; then
  printf '%s\n' 1 > "$SFT/state/replacing-generation"
  : > "$T/settings-race.release"
fi
wait "$race_pid"; race_rc=$?
race_out=$(cat "$T/settings-race.out")
if [ "$race_rc" != 3 ] || ! printf '%s' "$race_out" | jq -e -s 'length == 1 and (.[0] | type) == "object"' >/dev/null; then
  echo "diagnostic: race_rc=$race_rc out=$race_out err=$(cat "$T/settings-race.err")"
fi
ok "a generation change during startup gives settings show exit 3 busy with one JSON object" "[ $race_rc = 3 ] && printf '%s' \"\$race_out\" | jq -e -s 'length == 1 and .[0].code==\"busy\" and .[0].changed==false' >/dev/null"
ok "the generation race leaves the policy unchanged and removes its running record" "cmp -s '$T/before.pol' '$POLF' && [ -z \"\$(find '$SFT/state/running' -maxdepth 1 -type f -name '*.json' -print 2>/dev/null)\" ]"
rm -f "$T/settings-race.ready" "$T/settings-race.release" "$SFT/state/running"/*.json "$SFT/state/replacing-generation"

echo "--- wrapper and validator rules"
V="$D/bin/validate-policy.sh"; W="$D/setup/validate-policy.sh"
"$V" "$T/base-policy.json" >"$T/val-bin" 2>&1; r1=$?
"$W" "$T/base-policy.json" >"$T/val-wrap" 2>&1; r2=$?
ok "the setup wrapper and bin validator give the same exit code and summary for a good policy" "[ $r1 = $r2 ] && [ \"\$(tail -n 1 '$T/val-bin')\" = \"\$(tail -n 1 '$T/val-wrap')\" ] && grep -q '^validate-policy:' '$T/val-wrap'"
jq '.enabled="yes"' "$T/base-policy.json" > "$T/broken.json"
"$V" "$T/broken.json" >"$T/val-bin-bad" 2>&1; r1=$?
"$W" "$T/broken.json" >"$T/val-wrap-bad" 2>&1; r2=$?
ok "the setup wrapper and bin validator give the same exit code and summary for a broken policy" "[ $r1 = 1 ] && [ $r1 = $r2 ] && [ \"\$(tail -n 1 '$T/val-bin-bad')\" = \"\$(tail -n 1 '$T/val-wrap-bad')\" ] && grep -q '^FAIL  enabled' '$T/val-wrap-bad'"

val_case() { # FILTER
  jq "$1" "$T/base-policy.json" > "$T/vcase.json"
  "$V" "$T/vcase.json" > "$T/vcase.out" 2>&1
}

val_case '.dashboard.actions.settings=true'
ok "validator accepts boolean dashboard.actions.settings true" "[ $? = 0 ] && ! grep -q '^FAIL' '$T/vcase.out'"
val_case '.repositories["Test App"].allowBotMergeLocked=false | .repositories["Test App"].allowBotMerge=false'
ok "validator accepts boolean allowBotMergeLocked false" "[ $? = 0 ] && ! grep -q '^FAIL' '$T/vcase.out'"
val_case '.repositories["Test App"].allowBotMergeLocked=true | .repositories["Test App"].allowBotMerge=false'
ok "validator accepts allowBotMergeLocked true with an explicit allowBotMerge false" "[ $? = 0 ] && ! grep -q '^FAIL' '$T/vcase.out'"
val_case '.dashboard.actions.approve=true'
ok "validator accepts another key under dashboard.actions" "[ $? = 0 ] && ! grep -q '^FAIL' '$T/vcase.out'"
val_case '.dashboard.actions.settings="yes"'
ok "validator fails a string dashboard.actions.settings" "[ $? = 1 ] && grep -q '^FAIL  dashboard.actions.settings' '$T/vcase.out'"
val_case '.repositories["Test App"].allowBotMergeLocked="yes" | .repositories["Test App"].allowBotMerge=false'
ok "validator fails a string allowBotMergeLocked" "[ $? = 1 ] && grep -q '^FAIL  .*allowBotMergeLocked is true or false' '$T/vcase.out'"
val_case 'del(.repositories["Test App"].allowBotMerge) | .repositories["Test App"].allowBotMergeLocked=true'
ok "validator fails allowBotMergeLocked true with a missing allowBotMerge" "[ $? = 1 ] && grep -q '^FAIL  .*allowBotMergeLocked true needs an explicit allowBotMerge false' '$T/vcase.out'"
val_case '.repositories["Test App"].allowBotMerge=true | .repositories["Test App"].allowBotMergeLocked=true'
ok "validator fails allowBotMergeLocked true with allowBotMerge true" "[ $? = 1 ] && grep -q '^FAIL  .*allowBotMergeLocked true needs an explicit allowBotMerge false' '$T/vcase.out'"
val_case '.dashboard="yes"'
ok "validator fails a non-object dashboard" "[ $? = 1 ] && grep -q '^FAIL  dashboard, when present, is an object' '$T/vcase.out'"
val_case '.dashboard.actions="yes"'
ok "validator fails a non-object dashboard.actions" "[ $? = 1 ] && grep -q '^FAIL  dashboard.actions, when present, is an object' '$T/vcase.out'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
