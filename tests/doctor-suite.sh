#!/bin/bash
# tests/doctor-suite.sh [REPO_DIR]
# Tests for setup/validate-policy.sh and setup/doctor.sh. Fake HOME and stub gh and orca in a temp folder that is deleted at the end.
# Every gh and orca call is recorded; the suite asserts that doctor made no write call. Never touches your real ~/.orca, gh, orca or network.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-doctor-suite.XXXX") || exit 2
. "$(dirname "$0")/portable.sh" || exit 2
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co" "$T/log"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SFT="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
git init -q -b main "$T/co" && git -C "$T/co" remote add origin https://github.com/acme/test-app.git
LABELS='agent-ready needs-human plan-approval-required aspirational security idea spec-ready needs-revision approve-split approve-project merge-approval-required auto-merge-ok install-approved install-approval-required'
cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$1 $2" in
  "auth status") [ "$STUB_NOAUTH" = 1 ] && exit 1; echo "Logged in"; exit 0;;
  "repo view") echo '{"defaultBranch":"main","permission":"'"$(printf '%s' "${STUB_PERM:-WRITE}" | tr 'A-Z' 'a-z')"'"}'; exit 0;;
  "pr list") echo '[{"number":7}]'; exit 0;;
  "api "*) case "$2" in
      repos/*/rules/branches/*) if [ -n "${STUB_RULES_JSON:-}" ]; then printf '%s\n' "$STUB_RULES_JSON"; else echo '[]'; fi; exit 0;;
      repos/*/branches/*/protection) if [ "${STUB_PROTECTION_FAIL:-0}" = 1 ]; then echo 'gh: HTTP 500' >&2; exit 1; fi; if [ -n "${STUB_PROTECTION_JSON:-}" ]; then printf '%s\n' "$STUB_PROTECTION_JSON"; else echo '{"required_status_checks":{"strict":false}}'; fi; exit 0;;
      *) echo "UNEXPECTED gh $*" >> "$STUB_LOG.bad"; exit 99;;
    esac;;
  "pr view") first=1; printf '['; for c in ${STUB_CHECKS:-build test optional-lint}; do [ $first = 1 ] || printf ','; first=0; printf '{"name":"%s","state":"pass"}' "$c"; done; printf ']\n'; exit 0;;
esac
echo "UNEXPECTED gh $*" >> "$STUB_LOG.bad"; exit 99
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2 $3" in
  "linear list-issues "*) echo '{"result":{"issues":[]}}'; exit 0;;
  "linear team labels") printf '{"result":{"labels":['; first=1; for l in $STUB_LABELS; do [ $first = 1 ] || printf ,; first=0; printf '{"name":"%s"}' "$l"; done; echo ']}}'; exit 0;;
  "linear team states") echo '{"result":{"states":[{"name":"Todo"},{"name":"In Progress"},{"name":"Done"}]}}'; exit 0;;
  "repo list "*) echo "id1  test-app  $STUB_CO"; exit 0;;
  "bot list "*|"bot list") for b in "Factory Lead" Architect "Spec Validator" Developer "QA Validator" "PR Maintenance" "Code Reviewer" "Lightweight Triage" "Complex Escalation" Installer; do [ "$STUB_BOTS_MISSING" = 1 ] && [ "$b" = Developer ] && continue; case "$b" in *" "*) echo "\"bot:$b\" (opencode)  id address: bot:0000";; *) echo "bot:$b (opencode)  id address: bot:0000";; esac; echo "  For: x"; echo; done; exit 0;;
  "automations list --json") if [ -n "${STUB_AUTOS_JSON:-}" ]; then printf '%s\n' "$STUB_AUTOS_JSON"; exit 0; fi; echo "id  Factory intake sweep"; echo "id  Factory health sweep"; echo "id  Factory idea sweep"; exit 0;;
  "automations list "*|"automations list") echo "id  Factory intake sweep"; echo "id  Factory health sweep"; echo "id  Factory idea sweep"; exit 0;;
esac
echo "UNEXPECTED orca $*" >> "$STUB_LOG.bad"; exit 99
EOF
# Hermetic docker stub: doctor probes docker even in --offline mode, so keep it off any real daemon.
# It does not write to STUB_LOG, because existing assertions expect that log to hold only gh and orca calls.
cat > "$T/stub/docker" <<'EOF'
#!/bin/bash
echo "Server Version: stub"
exit 0
EOF
chmod +x "$T/stub/gh" "$T/stub/orca" "$T/stub/docker"; export STUB_LOG="$T/log/calls" STUB_LABELS="$LABELS" STUB_CO="$T/co"
snap() { tree_stat "$HOME" | shasum | cut -c1-16; }
doc() { : > "$STUB_LOG"; rm -f "$STUB_LOG.bad"; "$D/setup/doctor.sh" "$@" > "$T/log/doc.out" 2>&1; echo $?; }

echo "--- validate-policy.sh"
V="$D/bin/validate-policy.sh"
"$V" "$D/policy/intake-policy.example.json" >"$T/log/v1" 2>&1; rc=$?
ok "the unfilled example fails (team, project and repo placeholders)" "[ $rc = 1 ] && grep -q 'FAIL  linear.teams' '$T/log/v1'"
ok "the example policy ships empty stages.skip lists" "jq -e '.stages.skip==[] and .repositories[\"<Project Name>\"].stages.skip==[]' '$D/policy/intake-policy.example.json'"
ok "the example policy ships scoring off with combineSessions off and an empty repository list" "jq -e '.scoring.enabled==false and .scoring.combineSessions==false and .scoring.repositories==[]' '$D/policy/intake-policy.example.json'"
ok "the example policy ships watching off with the default label and state directory" "jq -e '.watch.enabled==false and .watch.label==\"factory-watch\" and .watch.stateDir==\"state/watch\"' '$D/policy/intake-policy.example.json'"
echo '{ not json' > "$T/bad.json"; "$V" "$T/bad.json" >"$T/log/v2" 2>&1; rc=$?
ok "invalid JSON: exit 2" "[ $rc = 2 ]"
"$V" "$T/missing.json" >"$T/log/v3" 2>&1; rc=$?
ok "unreadable file: exit 2" "[ $rc = 2 ]"
"$V" "$D/policy/intake-policy.example.json" >"$T/log/vw1" 2>&1; r1=$?
"$D/setup/validate-policy.sh" "$D/policy/intake-policy.example.json" >"$T/log/vw2" 2>&1; r2=$?
ok "the setup wrapper runs bin/validate-policy.sh with the same exit code and summary" "[ $r1 = $r2 ] && [ \"\$(tail -n 1 '$T/log/vw1')\" = \"\$(tail -n 1 '$T/log/vw2')\" ]"

echo "--- install, then fill the policy the documented way"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null >/dev/null 2>&1
jq '.approvedByUser="2026-01-01" | .merge.approvedByUser="2026-01-01" | .linear.excludedProjects=[] | .linear.excludedTitlePrefixes=["[TEST]"] | .forbiddenProviders=["none"] | .models |= with_entries(.value=["stub/a","stub/b"]) | .ideas.models |= with_entries(.value=["stub/a","stub/b"]) | .limits.maxConcurrentImplementations=1 | .limits.maxHeldClaims=10 | .merge.requiredCheckCount=2' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
"$V" "$SFT/intake-policy.json" >"$T/log/v4" 2>&1; rc=$?
ok "a filled policy passes validate-policy.sh (exit 0)" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/v4'"
ok "scoring placeholders alone do not cause a failure or a placeholder warning" "! grep -q '^WARN  unfilled' '$T/log/v4' && grep -q '^PASS  no unfilled' '$T/log/v4'"
jq '.scoring.enabled=true | .scoring.repositories=["Test App"]' "$SFT/intake-policy.json" > "$T/sc.json"; "$V" "$T/sc.json" >"$T/log/v8" 2>&1; rc=$?
ok "scoring with a known repository name validates (exit 0)" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/v8'"
jq '.scoring.combineSessions=true' "$SFT/intake-policy.json" > "$T/sc-combine.json"; "$V" "$T/sc-combine.json" >"$T/log/sc-combine" 2>&1; rc=$?
ok "scoring.combineSessions true validates (exit 0)" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/sc-combine' && grep -q '^PASS  scoring.combineSessions, when present, is true or false' '$T/log/sc-combine'"
jq '.scoring.judgeModels=["vendor/beta-2"]' "$SFT/intake-policy.json" > "$T/sc-jm.json"; "$V" "$T/sc-jm.json" >"$T/log/jm-ok" 2>&1; rc=$?
ok "scoring.judgeModels with a valid list validates (exit 0)" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/jm-ok'"
jq '.scoring.judgeFor={alpha:"vendor/beta-2"} | .scoring.judgeModels=["vendor/beta-2"]' "$SFT/intake-policy.json" > "$T/sc-jm-match.json"; "$V" "$T/sc-jm-match.json" >"$T/log/jm-match" 2>&1; rc=$?
ok "every scoring.judgeFor value in scoring.judgeModels passes without that warning" "[ $rc = 0 ] && ! grep -q '^WARN  every scoring.judgeFor' '$T/log/jm-match'"
jq '.scoring.judgeFor={alpha:"vendor/beta-2"} | .scoring.judgeModels=["vendor/gamma-1"]' "$SFT/intake-policy.json" > "$T/sc-jm-miss.json"; "$V" "$T/sc-jm-miss.json" >"$T/log/jm-miss" 2>&1; rc=$?
ok "a scoring.judgeFor value missing from scoring.judgeModels is a WARN, not a FAIL" "[ $rc = 0 ] && grep -q '^WARN  every scoring.judgeFor' '$T/log/jm-miss' && ! grep -q '^FAIL' '$T/log/jm-miss'"
jq 'del(.stages.skip, .repositories["Test App"].stages.skip)' "$SFT/intake-policy.json" > "$T/noskip.json"; "$V" "$T/noskip.json" >"$T/log/noskip" 2>&1; rc=$?
ok "no stages.skip key validates and leaves both stages on (exit 0)" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/noskip'"
jq 'del(.stages, .repositories[].stages)' "$SFT/intake-policy.json" > "$T/nostages.json"; "$V" "$T/nostages.json" >"$T/log/nostages" 2>&1; rc=$?
ok "no stages object at all validates and leaves both stages on (exit 0)" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/nostages'"
jq 'del(.watch)' "$SFT/intake-policy.json" > "$T/nowatch.json"; "$V" "$T/nowatch.json" >"$T/log/nowatch" 2>&1; rc=$?
ok "a policy with no watch block at all validates (exit 0)" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/nowatch'"
jq 'del(.limits.workerSilenceMinutes, .limits.workerHardCapMinutes)' "$SFT/intake-policy.json" > "$T/nolimits584.json"; "$V" "$T/nolimits584.json" >"$T/log/nolimits584" 2>&1; rc=$?
ok "a policy with neither worker limit validates (exit 0)" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/nolimits584'"
jq '.limits.workerHardCapMinutes=30' "$SFT/intake-policy.json" > "$T/capwarn.json"; "$V" "$T/capwarn.json" >"$T/log/capwarn" 2>&1; rc=$?
ok "workerHardCapMinutes at or below stageTimeoutMinutes is a WARN, not a FAIL" "[ $rc = 0 ] && grep -q '^WARN  limits.workerHardCapMinutes should be greater' '$T/log/capwarn' && ! grep -q '^FAIL' '$T/log/capwarn'"
echo "--- DEV-819: limits.maxConcurrentChecks validation"
for good in 1 4 8; do
  jq ".limits.maxConcurrentChecks=$good" "$SFT/intake-policy.json" > "$T/mcc-good.json"; "$V" "$T/mcc-good.json" >"$T/log/mcc-good" 2>&1; rc=$?
  ok "limits.maxConcurrentChecks=$good validates" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/mcc-good' && grep -q '^PASS  limits.maxConcurrentChecks' '$T/log/mcc-good'"
done
for bad in '0' '1.5' '"4"' 'true' 'null'; do
  jq ".limits.maxConcurrentChecks=$bad" "$SFT/intake-policy.json" > "$T/mcc-bad.json"; "$V" "$T/mcc-bad.json" >"$T/log/mcc-bad" 2>&1; rc=$?
  ok "limits.maxConcurrentChecks=$bad FAILs validation" "[ $rc = 1 ] && grep -q '^FAIL  limits.maxConcurrentChecks' '$T/log/mcc-bad'"
done
jq 'del(.limits.maxConcurrentChecks)' "$SFT/intake-policy.json" > "$T/mcc-missing.json"; "$V" "$T/mcc-missing.json" >"$T/log/mcc-missing" 2>&1; rc=$?
ok "a policy with no limits.maxConcurrentChecks validates" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/mcc-missing'"
echo "--- DEV-911: limits.planSplitLines validation"
for good in 1 800 1500; do
  jq ".limits.planSplitLines=$good" "$SFT/intake-policy.json" > "$T/psl-good.json"; "$V" "$T/psl-good.json" >"$T/log/psl-good" 2>&1; rc=$?
  ok "limits.planSplitLines=$good validates" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/psl-good' && grep -q '^PASS  limits.planSplitLines' '$T/log/psl-good'"
done
for bad in '0' '1.5' '"800"' 'true' 'null' '-5'; do
  jq ".limits.planSplitLines=$bad" "$SFT/intake-policy.json" > "$T/psl-bad.json"; "$V" "$T/psl-bad.json" >"$T/log/psl-bad" 2>&1; rc=$?
  ok "limits.planSplitLines=$bad FAILs validation" "[ $rc = 1 ] && grep -q '^FAIL  limits.planSplitLines' '$T/log/psl-bad'"
done
jq 'del(.limits.planSplitLines)' "$SFT/intake-policy.json" > "$T/psl-missing.json"; "$V" "$T/psl-missing.json" >"$T/log/psl-missing" 2>&1; rc=$?
ok "a policy with no limits.planSplitLines validates" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/psl-missing'"
echo "--- DEV-606: validate-policy.sh checks merge.ciTotalWaitMaxMinutes"
jq '.merge.ciTotalWaitMaxMinutes=45' "$SFT/intake-policy.json" > "$T/ctw-ok.json"; "$V" "$T/ctw-ok.json" >"$T/log/ctw-ok" 2>&1; rc=$?
ok "a valid merge.ciTotalWaitMaxMinutes validates" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/ctw-ok' && grep -q '^PASS  merge.ciTotalWaitMaxMinutes' '$T/log/ctw-ok'"
for bad in 0 '"soon"'; do
  jq ".merge.ciTotalWaitMaxMinutes=$bad" "$SFT/intake-policy.json" > "$T/ctw-bad.json"; "$V" "$T/ctw-bad.json" >"$T/log/ctw-bad" 2>&1; rc=$?
  ok "merge.ciTotalWaitMaxMinutes=$bad FAILs validation" "[ $rc = 1 ] && grep -q '^FAIL  merge.ciTotalWaitMaxMinutes' '$T/log/ctw-bad'"
done
jq '.merge.ciTotalWaitMaxMinutes=90 | .limits.ciWaitMaxMinutes=30' "$SFT/intake-policy.json" > "$T/ctw-warn.json"; "$V" "$T/ctw-warn.json" >"$T/log/ctw-warn" 2>&1; rc=$?
ok "merge.ciTotalWaitMaxMinutes above limits.ciWaitMaxMinutes is a WARN, not a FAIL" "[ $rc = 0 ] && grep -q '^WARN  merge.ciTotalWaitMaxMinutes should not exceed limits.ciWaitMaxMinutes' '$T/log/ctw-warn' && ! grep -q '^FAIL' '$T/log/ctw-warn'"
for sk in '.stages.skip=["triage"]' '.stages.skip=["spec"]' '.stages.skip=["triage","spec"]' '.repositories["Test App"].stages.skip=["spec"]' '.repositories["Test App"].stages.skip=[]'; do
  jq "$sk" "$SFT/intake-policy.json" > "$T/sk.json"; "$V" "$T/sk.json" >"$T/log/sk" 2>&1; rc=$?
  ok "skip setting validates: $sk" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/sk'"
done
echo "--- DEV-868: validate-policy.sh checks the short-plan and normal-plan labels"
for good in '.stages.shortPlanLabel="short-plan"' '.stages.normalPlanLabel="normal-plan"' '.stages.shortPlanLabel=""' '.stages.normalPlanLabel=""' 'del(.stages.shortPlanLabel,.stages.normalPlanLabel)'; do
  jq "$good" "$SFT/intake-policy.json" > "$T/planlbl-ok.json"; "$V" "$T/planlbl-ok.json" >"$T/log/planlbl-ok" 2>&1; rc=$?
  ok "short-plan label setting validates: $good" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/planlbl-ok'"
done
for bad in '.stages.shortPlanLabel=5|shortPlanLabel as a non-string' '.stages.shortPlanLabel=[]|shortPlanLabel as a list' '.stages.shortPlanLabel=true|shortPlanLabel as a boolean' '.stages.normalPlanLabel=5|normalPlanLabel as a non-string' '.stages.normalPlanLabel={}|normalPlanLabel as an object' '.stages.normalPlanLabel=null|normalPlanLabel as null' '.stages.shortPlanLabel="   "|a whitespace-only shortPlanLabel' '.stages.normalPlanLabel="normal,plan"|a normalPlanLabel with a comma' '.stages.shortPlanLabel="short\u0007plan"|a shortPlanLabel with a control character'; do
  expr="${bad%%|*}"; label="${bad#*|}"; key="shortPlanLabel"; case "$expr" in *normalPlanLabel*) key="normalPlanLabel";; esac
  jq "$expr" "$SFT/intake-policy.json" > "$T/planlbl-bad.json"; "$V" "$T/planlbl-bad.json" >"$T/log/planlbl-bad" 2>&1; rc=$?
  ok "validate-policy fails on $label" "[ $rc = 1 ] && grep -q '^FAIL  stages.$key' '$T/log/planlbl-bad'"
done
for pc in 'linear.onlyIssues="ENG-1"|onlyIssues as a string' '.linear.projects=["No Such"]|a project without a repository entry' '.merge.mode="maybe"|an invalid merge.mode' '.merge.requiredCheckCount=0|requiredCheckCount 0' '.repositories["Test App"].github="notarepo"|a bad owner/repo' '.limits.stageTimeoutMinutes="45"|a string limit' '.limits.ciWaitMaxMinutes="60"|a string ciWaitMaxMinutes' '.limits.ciWaitMaxMinutes=0|ciWaitMaxMinutes 0' '.limits.maxHeldClaims="10"|a string maxHeldClaims' '.limits.maxHeldClaims=0|maxHeldClaims 0' '.limits.workerSilenceMinutes="30"|a string workerSilenceMinutes' '.limits.workerSilenceMinutes=0|workerSilenceMinutes 0' '.limits.workerHardCapMinutes="180"|a string workerHardCapMinutes' '.limits.workerHardCapMinutes=0|workerHardCapMinutes 0' '.stages.skip="triage"|stages.skip as a non-list' '.stages.skip=false|stages.skip false is a non-list' '.stages.skip=null|stages.skip null is a non-list' '.stages.skip=["architect"]|a protected stage name' '.stages.skip=["dev"]|another protected stage name' '.stages.skip=["qa"]|another protected stage name' '.stages.skip=["review"]|another protected stage name' '.stages.skip=["typo"]|a wrong stage name' '.repositories["Test App"].stages.skip=["review"]|a protected stage in a project list' '.repositories["Test App"].stages.skip=["nope"]|a wrong stage in a project list' '.scoring.enabled="yes"|scoring.enabled as a non-boolean' '.scoring.combineSessions="yes"|scoring.combineSessions as a non-boolean' '.scoring.repositories=["No Such"]|a scoring repository that is not a known name' '.scoring.repositories="Test App"|scoring.repositories as a non-list' '.scoring.repositories=[123]|a non-string scoring repository name' '.scoring.judgeModels="x"|scoring.judgeModels as a string' '.scoring.judgeModels=[]|an empty scoring.judgeModels list' '.scoring.judgeModels=["<provider>/<judge-model>"]|a placeholder scoring.judgeModels id' '.watch.enabled="yes"|watch.enabled as a non-boolean' '.watch.label="factory,watch"|a watch.label with a comma' '.watch.label="factory\u0007watch"|a watch.label with a control character' '.watch.stateDir="/tmp/watch"|an absolute watch.stateDir' '.watch.stateDir="../watch"|a watch.stateDir containing ..'; do
  expr="${pc%%|*}"; label="${pc#*|}"; case "$expr" in .*) ;; *) expr=".$expr";; esac
  jq "$expr" "$SFT/intake-policy.json" > "$T/p2.json"; "$V" "$T/p2.json" >"$T/log/v5" 2>&1; rc=$?
  ok "validate-policy fails on $label" "[ $rc = 1 ] && grep -q '^FAIL' '$T/log/v5'"
done
jq '.stages.skip=["architect"]' "$SFT/intake-policy.json" > "$T/sk2.json"; "$V" "$T/sk2.json" >"$T/log/sk2" 2>&1
ok "a protected stage name names the protected stages" "grep -q 'protected stage' '$T/log/sk2'"
jq '.stages.skip=["bogus"]' "$SFT/intake-policy.json" > "$T/sk3.json"; "$V" "$T/sk3.json" >"$T/log/sk3" 2>&1
ok "a wrong stage name names the allowed values" "grep -q 'triage and spec' '$T/log/sk3'"
jq '.merge.allowBotMerge=true | .merge.approvedByUser="<yyyy-mm-dd>"' "$SFT/intake-policy.json" > "$T/p3.json"; "$V" "$T/p3.json" >"$T/log/v6" 2>&1
ok "bot merge on with a placeholder approval date: a WARN, not a FAIL" "grep -q '^WARN  if bots may merge' '$T/log/v6'"
jq '.enabled=true | .models.developer=["<provider>/<model-id>"]' "$SFT/intake-policy.json" > "$T/p4.json"; "$V" "$T/p4.json" >"$T/log/v7" 2>&1; rc=$?
ok "enabled with a placeholder model id: FAIL" "[ $rc = 1 ] && grep -q 'FAIL  models.developer' '$T/log/v7'"
for ab in 'del(.repositories["Test App"].allowBotMerge)|missing' '.repositories["Test App"].allowBotMerge=true|true' '.repositories["Test App"].allowBotMerge=false|false'; do
  expr="${ab%%|*}"; label="${ab#*|}"
  jq "$expr" "$SFT/intake-policy.json" > "$T/ab.json"; "$V" "$T/ab.json" >"$T/log/ab" 2>&1; rc=$?
  ok "per-repository allowBotMerge $label validates" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/ab'"
done
for badab in '"true"' 1; do
  jq ".repositories[\"Test App\"].allowBotMerge=$badab" "$SFT/intake-policy.json" > "$T/ab-bad.json"; "$V" "$T/ab-bad.json" >"$T/log/ab-bad" 2>&1; rc=$?
  ok "per-repository allowBotMerge $badab FAILs validation" "[ $rc = 1 ] && grep -q '^FAIL  \"Test App\": optional allowBotMerge' '$T/log/ab-bad'"
done

echo "--- doctor.sh"
S0=$(snap); rc=$(doc)
ok "healthy install: exit 0" "[ $rc = 0 ] && grep -q 'RESULT: .* 0 failed' '$T/log/doc.out'"
ok "healthy install brings docs/playbook topic files into the install" "[ -d '$SFT/playbook' ] && [ -f '$SFT/playbook/merge.md' ] && [ -f '$SFT/snapshot/playbook/merge.md' ]"
ok "doctor reports playbook/ holds topic files" "grep -q '^PASS  playbook/ holds topic files\$' '$T/log/doc.out'"
ok "it checked GitHub, Linear and Orca (read calls were made)" "grep -q '^gh auth status' '$STUB_LOG' && grep -q '^orca linear team labels' '$STUB_LOG' && grep -q '^orca bot list' '$STUB_LOG'"
ok "READ ONLY: no write-looking gh or orca call was made" "! grep -qE ' (create|add|set|remove|rm|comment|edit|merge|delete|post|connect|send)( |\$)' '$STUB_LOG' && [ ! -e '$STUB_LOG.bad' ]"
ok "READ ONLY: not a single file changed under the fake home" "[ \"\$(snap)\" = \"$S0\" ]"
rc=$(doc --offline)
ok "--offline: exit 0 and no gh or orca call at all" "[ $rc = 0 ] && [ ! -s '$STUB_LOG' ]"
ok "healthy install: snapshot matches clone HEAD and no stale-install warnings" "grep -q 'PASS  install snapshot matches this clone' '$T/log/doc.out' && ! grep -q 'install snapshot.s template commit differs' '$T/log/doc.out' && ! grep -q 'install snapshot has no recorded template commit' '$T/log/doc.out' && ! grep -q 'install snapshot (snapshot/manifest.json missing' '$T/log/doc.out' && ! grep -q 'installed instruction files still name a single repository' '$T/log/doc.out'"
VER=$(sed -n '1p' "$D/VERSION")
ok "healthy install prints the installed and clone factory version and passes the version check" "grep -q '^      factory version: installed $VER, this clone $VER\$' '$T/log/doc.out' && grep -q '^PASS  installed factory version matches this clone ($VER)\$' '$T/log/doc.out'"

echo "--- DEV-588: doctor reports the intake pause"
PAUSE_FILE="$SFT/state/intake-pause.json"
rc=$(doc --offline)
ok "not paused: doctor prints PASS intake is not paused" "[ $rc = 0 ] && grep -q '^PASS  intake is not paused\$' '$T/log/doc.out'"
future=$(epoch_to_iso $(( $(date -u +%s) + 600 )))
printf '{"owner":"doc-owner","reason":"checking","setAt":"%s","expiresAt":"%s"}\n' "$future" "$future" > "$PAUSE_FILE"
SP=$(snap); rc=$(doc --offline)
ok "paused: doctor WARNs with owner, expiry and reason" "[ $rc = 0 ] && grep -qF \"WARN  intake is paused by doc-owner until $future (checking)\" '$T/log/doc.out'"
ok "paused: doctor is read only and never clears the pause file" "[ \"\$(snap)\" = '$SP' ] && [ -f '$PAUSE_FILE' ]"
past=$(utc_ago 5 M)
printf '{"owner":"doc-owner","reason":"old","setAt":"%s","expiresAt":"%s"}\n' "$past" "$past" > "$PAUSE_FILE"
SP=$(snap); rc=$(doc --offline)
ok "expired: doctor WARNs naming the expiry and does not clear the file" "[ $rc = 0 ] && grep -q \"WARN  intake pause expired at $past\" '$T/log/doc.out' && [ -f '$PAUSE_FILE' ] && [ \"\$(snap)\" = '$SP' ]"
rm -f "$PAUSE_FILE"
rc=$(doc --offline)
ok "after clearing the pause doctor prints PASS intake is not paused again" "[ $rc = 0 ] && grep -q '^PASS  intake is not paused\$' '$T/log/doc.out'"

echo "--- stale install warnings"
SNAP_FILE="$SFT/snapshot/manifest.json"; cp "$SNAP_FILE" "$T/manifest.keep"
jq '.templateCommit="0000000000000000000000000000000000000000"' "$SNAP_FILE" > "$T/snap.tmp" && mv "$T/snap.tmp" "$SNAP_FILE"
S1=$(snap); rc=$(doc --offline)
ok "stale snapshot: WARN and exit 0" "[ $rc = 0 ] && grep -q 'WARN  install snapshot.s template commit differs from this clone' '$T/log/doc.out'"
ok "stale snapshot hint recommends the upgrade path" "grep -q 'setup/init.sh upgrade' '$T/log/doc.out'"
ok "stale snapshot warning is read only: no gh/orca call, no file changed" "[ ! -e '$STUB_LOG.bad' ] && [ ! -s '$STUB_LOG' ] && [ \"\$(snap)\" = \"$S1\" ]"
jq '.templateCommit=""' "$T/manifest.keep" > "$T/snap.tmp" && mv "$T/snap.tmp" "$SNAP_FILE"
S1=$(snap); rc=$(doc --offline)
ok "snapshot with no recorded template commit: WARN and exit 0" "[ $rc = 0 ] && grep -q 'WARN  install snapshot has no recorded template commit' '$T/log/doc.out'"
ok "no-template-commit warning is read only: no gh/orca call, no file changed" "[ ! -e '$STUB_LOG.bad' ] && [ ! -s '$STUB_LOG' ] && [ \"\$(snap)\" = \"$S1\" ]"
jq 'del(.version)' "$T/manifest.keep" > "$T/snap.tmp" && mv "$T/snap.tmp" "$SNAP_FILE"
S1=$(snap); rc=$(doc --offline)
ok "manifest with no recorded version: shows unknown, WARN and exit 0" "[ $rc = 0 ] && grep -q '^      factory version: installed unknown, this clone $VER\$' '$T/log/doc.out' && grep -q '^WARN  install does not record a factory version (unknown)\$' '$T/log/doc.out' && grep -q 'setup/init.sh upgrade' '$T/log/doc.out'"
ok "no-version warning is read only: no gh/orca call, no file changed" "[ ! -e '$STUB_LOG.bad' ] && [ ! -s '$STUB_LOG' ] && [ \"\$(snap)\" = '$S1' ]"
jq '.version="9.9.9" | del(.incompleteVersion)' "$T/manifest.keep" > "$T/snap.tmp" && mv "$T/snap.tmp" "$SNAP_FILE"
S1=$(snap); rc=$(doc --offline)
ok "installed version differs from this clone: shows both, WARN and exit 0" "[ $rc = 0 ] && grep -q '^      factory version: installed 9.9.9, this clone $VER\$' '$T/log/doc.out' && grep -q '^WARN  installed factory version 9.9.9 differs from this clone' '$T/log/doc.out'"
ok "version-differs hint says to resolve conflicts and record the new version" "grep -q 'resolve any conflicts' '$T/log/doc.out' && grep -q 'record the new version' '$T/log/doc.out' && ! grep -q 'to record one' '$T/log/doc.out'"
ok "version-differs warning is read only: no gh/orca call, no file changed" "[ ! -e '$STUB_LOG.bad' ] && [ ! -s '$STUB_LOG' ] && [ \"\$(snap)\" = '$S1' ]"
jq --arg v "$VER" '.version=$v | .incompleteVersion="0.9.0"' "$T/manifest.keep" > "$T/snap.tmp" && mv "$T/snap.tmp" "$SNAP_FILE"
S1=$(snap); rc=$(doc --offline)
ok "unfinished upgrade shows installed version and unfinished target, WARN and exit 0" "[ $rc = 0 ] && grep -q '^      factory version: installed $VER, upgrade to 0.9.0 not finished, this clone $VER\$' '$T/log/doc.out' && grep -q '^WARN  factory upgrade to 0.9.0 was not finished (installed $VER)\$' '$T/log/doc.out'"
ok "unfinished-upgrade warning is read only: no gh/orca call, no file changed" "[ ! -e '$STUB_LOG.bad' ] && [ ! -s '$STUB_LOG' ] && [ \"\$(snap)\" = '$S1' ]"
jq 'del(.version) | .incompleteVersion="0.9.0"' "$T/manifest.keep" > "$T/snap.tmp" && mv "$T/snap.tmp" "$SNAP_FILE"
S1=$(snap); rc=$(doc --offline)
ok "unfinished upgrade with no previous version shows unknown and the unfinished target, WARN and exit 0" "[ $rc = 0 ] && grep -q '^      factory version: installed unknown, upgrade to 0.9.0 not finished, this clone $VER\$' '$T/log/doc.out' && grep -q '^WARN  factory upgrade to 0.9.0 was not finished (installed unknown)\$' '$T/log/doc.out'"
ok "unfinished-upgrade no-version warning is read only: no gh/orca call, no file changed" "[ ! -e '$STUB_LOG.bad' ] && [ ! -s '$STUB_LOG' ] && [ \"\$(snap)\" = '$S1' ]"
cp "$T/manifest.keep" "$SNAP_FILE"
mv "$SNAP_FILE" "$T/manifest.moved"
S1=$(snap); rc=$(doc --offline)
ok "missing snapshot: WARN naming missing snapshot and exit 0" "[ $rc = 0 ] && grep -q 'WARN  no install snapshot (snapshot/manifest.json missing or unreadable)' '$T/log/doc.out'"
ok "missing snapshot warning is read only: no gh/orca call, no file changed" "[ ! -e '$STUB_LOG.bad' ] && [ ! -s '$STUB_LOG' ] && [ \"\$(snap)\" = \"$S1\" ]"
mv "$T/manifest.moved" "$SNAP_FILE"
echo '{ not json' > "$SNAP_FILE"
S1=$(snap); rc=$(doc --offline)
ok "unreadable snapshot: WARN and exit 0" "[ $rc = 0 ] && grep -q 'WARN  no install snapshot (snapshot/manifest.json missing or unreadable)' '$T/log/doc.out'"
ok "unreadable snapshot warning is read only: no gh/orca call, no file changed" "[ ! -e '$STUB_LOG.bad' ] && [ ! -s '$STUB_LOG' ] && [ \"\$(snap)\" = \"$S1\" ]"
cp "$T/manifest.keep" "$SNAP_FILE"
cp "$SFT/intake-policy.json" "$T/policy.before-widgets"
env PROJECT_NAME="Widgets App" GITHUB_REPO=acme/widgets TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^build' "$D/setup/init.sh" add-repo </dev/null >/dev/null
S1=$(snap); rc=$(doc --offline)
ok "single-repo instruction files with several configured repos: WARN naming the missing repository" "[ $rc = 0 ] && grep -q 'WARN  installed instruction files still name a single repository while 2 are configured' '$T/log/doc.out' && grep -q 'widgets' '$T/log/doc.out'"
ok "single-repo instruction files warning is read only: no gh/orca call, no file changed" "[ ! -e '$STUB_LOG.bad' ] && [ ! -s '$STUB_LOG' ] && [ \"\$(snap)\" = \"$S1\" ]"
cp "$T/policy.before-widgets" "$SFT/intake-policy.json"
rc=$(doc --offline)
ok "restored single-repo policy: no single-repository warning" "! grep -q 'installed instruction files still name a single repository' '$T/log/doc.out'"
env PROJECT_NAME="Api App" GITHUB_REPO=acme/api TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^build' "$D/setup/init.sh" add-repo </dev/null >/dev/null
rc=$(doc --offline)
ok "a repo name that is also a common word in bin/*.sh (api) still WARNs: the warning is not hidden by matching executable code" "[ $rc = 0 ] && grep -q 'WARN  installed instruction files still name a single repository while 2 are configured' '$T/log/doc.out' && grep -q ' api' '$T/log/doc.out'"
cp "$T/policy.before-widgets" "$SFT/intake-policy.json"
rc=$(STUB_NOAUTH=1 doc)
ok "gh not signed in: FAIL, exit 1, with the hint to run gh auth login yourself" "[ $rc = 1 ] && grep -q 'FAIL  gh is not signed in' '$T/log/doc.out' && grep -q 'gh auth login' '$T/log/doc.out'"
rc=$(STUB_LABELS="agent-ready needs-human" doc)
ok "missing Linear labels: FAIL naming them" "[ $rc = 1 ] && grep -q 'FAIL  missing Linear labels: .*idea' '$T/log/doc.out'"
rc=$(STUB_CHECKS="lint" doc)
ok "CHECKS_RE matches too few real checks: FAIL" "[ $rc = 1 ] && grep -q 'FAIL  only 0 checks match' '$T/log/doc.out'"
rc=$(STUB_PERM=READ doc)
ok "read-only GitHub permission: FAIL" "[ $rc = 1 ] && grep -q 'FAIL  your gh account has only READ' '$T/log/doc.out'"
rc=$(STUB_BOTS_MISSING=1 doc)
ok "a missing bot is reported as a WARN naming it" "[ $rc = 0 ] && grep -q 'WARN  bots not found: .*Developer' '$T/log/doc.out'"
chmod -x "$SFT/bin/merge.sh"; rc=$(doc --offline)
ok "a script that is not executable: FAIL with the chmod hint" "[ $rc = 1 ] && grep -q 'FAIL  not executable: bin/merge.sh' '$T/log/doc.out' && grep -q 'chmod +x' '$T/log/doc.out'"
chmod +x "$SFT/bin/merge.sh"
cp "$SFT/bin/lib.sh" "$T/lib.keep"; echo '# <Project Name> left over' >> "$SFT/bin/lib.sh"; rc=$(doc --offline)
ok "an installer placeholder left in an installed file: FAIL" "[ $rc = 1 ] && grep -q 'FAIL  installer placeholders left' '$T/log/doc.out'"
cp "$T/lib.keep" "$SFT/bin/lib.sh"
mv "$SFT" "$T/sf.moved"; rc=$(doc --offline)
ok "no install at all: FAIL with the init.sh hint, exit 1" "[ $rc = 1 ] && grep -q 'run setup/init.sh first' '$T/log/doc.out'"
mv "$T/sf.moved" "$SFT"
mkdir -p "$HOME/.orca/bots/architect"; echo 'hand off to bot:<factory-lead-bot-id>' > "$HOME/.orca/bots/architect/SOUL.md"; rc=$(doc --offline)
ok "an unfilled <factory-lead-bot-id> in a bot folder: WARN naming the file" "[ $rc = 0 ] && grep -q 'WARN  an installed SOUL.md still holds' '$T/log/doc.out'"
P="$SFT/intake-policy.json"
env PROJECT_NAME="Second App" GITHUB_REPO=acme/second TEAM=OPS LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^optional' "$D/setup/init.sh" add-repo </dev/null >/dev/null
rc=$(doc)
ok "second repo checked with its own regex and team" "[ $rc = 1 ] && grep -q 'only 1 checks match' '$T/log/doc.out' && grep -q 'repo view acme/second' '$STUB_LOG' && grep -q 'team OPS --project Second App' '$STUB_LOG'"
jq '.repositories["Second App"] += {requiredCheckCount:1,mergeMode:"onApproval",testCommands:["make test"],prTitleRule:"Conventional"}' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc)
ok "doctor respects second repo count" "[ $rc = 0 ] && [ ! -e '$STUB_LOG.bad' ]"
for expr in 'checksRe="["' 'requiredCheckCount=0' 'mergeMode="bad"' 'testCommands="bad"' 'prTitleRule=2' 'slug="test-app"'; do
  jq ".repositories[\"Second App\"].$expr" "$P" > "$T/invalid"
  "$V" "$T/invalid" >"$T/log/validation"; rc=$?
  ok "rejects invalid second repo ${expr%%=*}" "[ $rc = 1 ] && grep -q '^FAIL' '$T/log/validation'"
done

echo "--- item 4 (round 8): a GitLab repository's CI switched off, and a pipeline failed for being not verified, are doctor.sh warnings"
cat > "$T/stub/glab" <<'EOF'
#!/bin/bash
echo "glab $*" >> "$STUB_LOG"
case "$*" in
  "auth status --hostname gitlab.example.com") exit 0;;
  "api projects/acme%2Fgl-app --hostname gitlab.example.com")
    echo '{"default_branch":"main","permissions":{"project_access":{"access_level":40},"group_access":null},"builds_access_level":"'"${STUB_GL_BUILDS:-disabled}"'"}'; exit 0;;
  "api projects/acme%2Fgl-app/pipelines?per_page=1&order_by=id&sort=desc --hostname gitlab.example.com")
    [ "$STUB_GL_PIPELINES_403" = 1 ] && { echo '{"message":"403 Forbidden"}'; echo "glab: 403 Forbidden (HTTP 403)" >&2; exit 1; }
    echo "${STUB_GL_PIPELINE_JSON:-[]}"; exit 0;;
esac
case "$*" in *merge_requests*) exit 0;; esac
METHOD=""; INPUTFILE=""; prevarg=""
for a in "$@"; do
  case "$prevarg" in -X) METHOD="$a";; --input) INPUTFILE="$a";; esac
  prevarg="$a"
done
if [ "$1" = api ] && [ "$2" = graphql ] && [ "$METHOD" = POST ]; then
  REASON="$STUB_GL_FAILURE_REASON"
  echo '{"data":{"project":{"pipeline":{"failureReason":'"$([ -n "$REASON" ] && echo "\"$REASON\"" || echo null)"'}}}}'; exit 0
fi
echo "UNEXPECTED glab $*" >> "$STUB_LOG.bad"; exit 99
EOF
chmod +x "$T/stub/glab"
env PROJECT_NAME="GL App" GITHUB_REPO=acme/gl-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^build$' "$D/setup/init.sh" add-repo </dev/null >/dev/null
jq '.repositories["GL App"] |= (del(.github) + {forge:"gitlab",host:"gitlab.example.com",project:"acme/gl-app"})' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=$(STUB_GL_BUILDS=disabled doc)
ok "CI switched off (builds_access_level disabled) is a WARN naming it" "grep -q 'WARN  CI is switched off in this project' '$T/log/doc.out'"
rc=$(STUB_GL_BUILDS=enabled doc)
ok "CI enabled: no such warning" "! grep -q 'WARN  CI is switched off' '$T/log/doc.out'"
rc=$(STUB_GL_BUILDS=enabled STUB_GL_PIPELINE_JSON='[{"iid":1,"status":"failed"}]' STUB_GL_FAILURE_REASON="The pipeline failed due to the user not being verified." doc)
ok "the newest pipeline failed because the account is not verified: a FAIL, exit 1, with the owner-verification hint" "[ $rc = 1 ] && grep -q 'FAIL  the newest pipeline failed because the GitLab account is not verified' '$T/log/doc.out' && grep -q 'verify the account' '$T/log/doc.out'"
rc=$(STUB_GL_BUILDS=enabled STUB_GL_PIPELINE_JSON='[{"iid":1,"status":"success"}]' doc)
ok "a healthy newest pipeline: no not-verified warning or failure" "! grep -q 'not verified' '$T/log/doc.out'"

echo "--- item 3 (round 9): cr_repo_info never fails a whole doctor run when the pipelines read itself 403s (CI on, but the token cannot see pipelines)"
rc=$(STUB_GL_BUILDS=enabled STUB_GL_PIPELINES_403=1 doc)
ok "a 403 on /pipelines (CI on) does not fail doctor.sh outright: defaultBranch and permission still come back" "grep -q 'PASS  glab can see' '$T/log/doc.out' && grep -q 'PASS  your glab account can push' '$T/log/doc.out'"
ok "neither the CI-off warning nor the not-verified failure appears when the pipelines read itself failed (no data to warn from, never guessed)" "! grep -q 'CI is switched off' '$T/log/doc.out' && ! grep -q 'not verified' '$T/log/doc.out'"
jq 'del(.repositories["GL App"])' "$P" > "$T/pol" && mv "$T/pol" "$P"

echo "--- doctor stages line"
stage_line() { awk -v p="== Project: $1" '$0==p{f=1;next} f&&/^      stages: /{print;exit}' "$T/log/doc.out"; }
rc=$(doc)
ok "doctor prints the stages line for every project" "[ \$(grep -c '^      stages: triage \\(on\\|off\\), spec \\(on\\|off\\)\$' '$T/log/doc.out') = 2 ]"
ok "doctor shows both stages on when nothing is skipped" "[ \"\$(stage_line 'Test App')\" = '      stages: triage on, spec on' ] && [ \"\$(stage_line 'Second App')\" = '      stages: triage on, spec on' ]"
env PROJECT_NAME="Third App" GITHUB_REPO=acme/third TEAM=OPS LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^build' PROJECT_SLUG=third-app "$D/setup/init.sh" add-repo </dev/null >/dev/null
cp "$P" "$T/policy.before-stages"
jq '.stages.skip=["triage"] | .repositories["Test App"].stages.skip=["spec"] | .repositories["Third App"].stages={"skip":[]}' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc --offline)
ok "doctor shows the project override for Test App (triage on, spec off)" "[ \"\$(stage_line 'Test App')\" = '      stages: triage on, spec off' ]"
ok "doctor shows the global fallback for Second App (triage off, spec on)" "[ \"\$(stage_line 'Second App')\" = '      stages: triage off, spec on' ]"
ok "doctor shows an empty project override for Third App (both on)" "[ \"\$(stage_line 'Third App')\" = '      stages: triage on, spec on' ]"
for p in 'Test App' 'Second App' 'Third App'; do
  line=$(stage_line "$p")
  # shellcheck disable=SC2034 # used inside the eval'd ok() assertion
  tri=$(printf '%s\n' "$line" | sed -nE 's/^ *stages: triage (on|off), spec (on|off)$/\1/p')
  # shellcheck disable=SC2034 # used inside the eval'd ok() assertion
  spc=$(printf '%s\n' "$line" | sed -nE 's/^ *stages: triage (on|off), spec (on|off)$/\2/p')
  fl=$(SFT="$SFT" FACTORY_PROJECT="$p" bash -c '. "$SFT/bin/lib.sh"; skip_list')
  exp_tri=on; printf '%s\n' "$fl" | grep -qx triage && exp_tri=off
  exp_spc=on; printf '%s\n' "$fl" | grep -qx spec && exp_spc=off
  ok "doctor and the factory agree for $p (triage $exp_tri, spec $exp_spc)" "[ \"\$tri\" = '$exp_tri' ] && [ \"\$spc\" = '$exp_spc' ]"
done
cp "$T/policy.before-stages" "$P"

echo "--- README label glossary"
POL_LABELS=$(jq -r '[
  ((.linear.requiredLabels // [])[]),
  ((.linear.excludedLabels // [])[]),
  .merge.approval.awaitingLabel,
  .merge.approval.approvedLabel,
  .merge.approval.ticketLabels.forceApproval,
  .merge.approval.ticketLabels.forceAuto,
  .ideas.labels.idea,
  .ideas.labels.specReady,
  .ideas.labels.approveSplit,
  .ideas.labels.approveProject,
  .ideas.labels.childPlanLabel,
  .ideas.labels.needsRevision,
  .watch.label
] | map(select(type == "string" and length > 0)) | unique[]' "$D/policy/intake-policy.example.json")
README_LABELS=$(awk '/^## Labels$/{f=1;next} f&&/^## /{exit} f' "$D/README.md" | sed -nE 's/^\| `([^`]+)` \|.*/\1/p')
MISSING=""
for l in $POL_LABELS; do
  printf '%s\n' "$README_LABELS" | grep -Fxq -- "$l" || MISSING="$MISSING $l"
done
[ -z "$MISSING" ] || echo "  missing from the README Labels tables:$MISSING"
ok "every label in the example policy is a row in the README Labels tables" "[ -z '$MISSING' ]"

echo "--- DEV-255: validate-policy.sh and doctor.sh show merge.reviewWait"
# Earlier GitLab tests removed the GitLab repository block; drop its project name too so the base policy validates cleanly.
jq 'del(.repositories["GL App"]) | .linear.projects |= map(select(. != "GL App"))' "$P" > "$T/pol" && mv "$T/pol" "$P"
jq '.merge.reviewWait={checks:["Claude review"],bots:["chatgpt-codex-connector[bot]"],maxMinutes:20}' "$P" > "$T/rw.json"
"$V" "$T/rw.json" >"$T/log/rwv" 2>&1; rc=$?
ok "a valid global reviewWait validates" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/rwv'"
jq '.repositories["Second App"].reviewWait={checks:["Claude review"],bots:["chatgpt-codex-connector[bot]"],maxMinutes:5}' "$T/rw.json" > "$T/rw-repo.json"
"$V" "$T/rw-repo.json" >"$T/log/rwv2" 2>&1; rc=$?
ok "a valid per-repository reviewWait validates" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/rwv2'"
for bad in '.merge.reviewWait={checks:[],bots:["chatgpt-codex-connector[bot]"],maxMinutes:20}' '.merge.reviewWait={checks:["Claude review"],bots:["chatgpt-codex-connector[bot]"],maxMinutes:1.5}' '.merge.reviewWait={checks:["Claude review"],bots:["chatgpt-codex-connector[bot]"],maxMinutes:0}' '.merge.reviewWait={checks:["Claude review"],bots:[],maxMinutes:20}' '.repositories["Second App"].reviewWait={checks:[],bots:["chatgpt-codex-connector[bot]"],maxMinutes:20}'; do
  jq "$bad" "$P" > "$T/rw-bad.json"
  "$V" "$T/rw-bad.json" >"$T/log/rwbad" 2>&1; rc=$?
  ok "malformed reviewWait FAILs: $bad" "[ $rc = 1 ] && grep -q '^FAIL  .*reviewWait' '$T/log/rwbad'"
done
cp "$P" "$T/policy.before-reviewwait"
jq '.merge.reviewWait={checks:["Claude review"],bots:["chatgpt-codex-connector[bot]"],maxMinutes:20}' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc --offline)
ok "doctor shows the effective global reviewWait for every project" "[ $rc = 0 ] && [ \$(grep -c '^      reviewWait: checks \\[Claude review\\], bots \\[chatgpt-codex-connector\\[bot\\]\\], maxMinutes 20\$' '$T/log/doc.out') -ge 1 ]"
jq '.repositories["Second App"].reviewWait={checks:["Claude review"],bots:["other[bot]"],maxMinutes:5}' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc --offline)
ok "doctor shows a per-repository reviewWait override" "[ $rc = 0 ] && grep -q '^      reviewWait: checks \\[Claude review\\], bots \\[other\\[bot\\]\\], maxMinutes 5\$' '$T/log/doc.out'"
jq 'del(.merge.reviewWait, .repositories[].reviewWait)' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc --offline)
ok "doctor shows reviewWait as not set when none is configured" "[ $rc = 0 ] && grep -q '^      reviewWait: not set\$' '$T/log/doc.out'"
cp "$T/policy.before-reviewwait" "$P"

echo "--- DEV-202: doctor shows the effective per-project allowBotMerge"
P="$SFT/intake-policy.json"
cp "$P" "$T/policy.before-allowbotmerge"
allow_line() { awk -v p="== Project: $1" '$0==p{f=1;next} f&&/^      allowBotMerge: /{print;exit}' "$T/log/doc.out"; }
jq '.merge.allowBotMerge=false | del(.repositories[].allowBotMerge)' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc --offline)
ok "repository allowBotMerge missing with global false: doctor shows off (global) for every project" "[ $rc = 0 ] && [ \"\$(allow_line 'Test App')\" = '      allowBotMerge: off (global)' ] && [ \"\$(allow_line 'Second App')\" = '      allowBotMerge: off (global)' ] && [ \"\$(allow_line 'Third App')\" = '      allowBotMerge: off (global)' ]"
jq '.merge.allowBotMerge=false | .repositories["Second App"].allowBotMerge=true' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc --offline)
ok "repository allowBotMerge true with global false: doctor shows off (global)" "[ $rc = 0 ] && [ \"\$(allow_line 'Second App')\" = '      allowBotMerge: off (global)' ]"
jq '.merge.allowBotMerge=true | del(.repositories[].allowBotMerge) | .repositories["Second App"].allowBotMerge=false | .repositories["Third App"].allowBotMerge=true' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc --offline)
ok "doctor shows on for missing/true and off (repository) for false with global true" "[ $rc = 0 ] && [ \"\$(allow_line 'Test App')\" = '      allowBotMerge: on' ] && [ \"\$(allow_line 'Second App')\" = '      allowBotMerge: off (repository)' ] && [ \"\$(allow_line 'Third App')\" = '      allowBotMerge: on' ]"
jq '.merge.allowBotMerge=true | .repositories["Second App"].allowBotMerge="true"' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc --offline)
ok "doctor shows off (invalid value) for a non-boolean repository allowBotMerge" "[ $rc = 1 ] && [ \"\$(allow_line 'Second App')\" = '      allowBotMerge: off (invalid value)' ] && grep -q 'FAIL  \"Second App\": optional allowBotMerge' '$T/log/doc.out'"
cp "$T/policy.before-allowbotmerge" "$P"

echo "--- DEV-551: doctor shows overlap.enabled per project and the global overlap.ignore"
P="$SFT/intake-policy.json"
cp "$P" "$T/policy.before-overlap"
overlap_line() { awk -v p="== Project: $1" '$0==p{f=1;next} f&&/^      overlap: /{print;exit}' "$T/log/doc.out"; }
jq '.overlap={enabled:true,ignore:[]} | del(.repositories[].overlap)' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc --offline)
ok "doctor shows overlap: on when the policy allows it" "[ $rc = 0 ] && [ \"\$(overlap_line 'Test App')\" = '      overlap: on' ] && grep -q '^      overlap.ignore: none\$' '$T/log/doc.out'"
jq '.overlap={enabled:false,ignore:[]}' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc --offline)
ok "doctor shows off (global) when the global overlap.enabled is false" "[ $rc = 0 ] && [ \"\$(overlap_line 'Test App')\" = '      overlap: off (global)' ] && [ \"\$(overlap_line 'Second App')\" = '      overlap: off (global)' ]"
jq '.overlap={enabled:true,ignore:["docs/PLAYBOOK.md","docs/GUIDE.md"]} | .repositories["Test App"].overlap={enabled:false}' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc --offline)
ok "doctor shows off (repository) for a repository override and lists the global ignore globs" "[ $rc = 0 ] && [ \"\$(overlap_line 'Test App')\" = '      overlap: off (repository)' ] && [ \"\$(overlap_line 'Second App')\" = '      overlap: on' ] && grep -q '^      overlap.ignore: docs/PLAYBOOK.md, docs/GUIDE.md\$' '$T/log/doc.out'"
jq '.overlap={enabled:"false",ignore:[]} | del(.repositories[].overlap)' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc --offline)
ok "doctor shows on (invalid value) for a non-boolean global overlap.enabled" "[ $rc = 1 ] && [ \"\$(overlap_line 'Test App')\" = '      overlap: on (invalid value)' ] && grep -q 'FAIL  optional overlap.enabled' '$T/log/doc.out'"
cp "$T/policy.before-overlap" "$P"

echo "--- DEV-544: doctor --sf reads implementation slots from the chosen install"
ALT="$T/alt-sf"
cp -R "$SFT" "$ALT"
jq '.limits.maxConcurrentImplementations=5 | .limits.maxHeldClaims=2' "$ALT/intake-policy.json" > "$T/alt-pol" && mv "$T/alt-pol" "$ALT/intake-policy.json"
alt_claim() { # KEY STAGE [HELD]
  mkdir -p "$ALT/state/claims/test-app/$1"
  if [ "${3:-}" = held ]; then
    printf '{"issue":"%s","repo":"acme/test-app","stage":"%s","onHold":true}\n' "$1" "$2" > "$ALT/state/claims/test-app/$1/state.json"
  else
    printf '{"issue":"%s","repo":"acme/test-app","stage":"%s"}\n' "$1" "$2" > "$ALT/state/claims/test-app/$1/state.json"
  fi
}
alt_claim ENG-1 spec held
alt_claim ENG-2 dev held
alt_claim ENG-3 claimed
mkdir -p "$SFT/state/claims/test-app/ENG-90" "$SFT/state/claims/test-app/ENG-91"
printf '{"issue":"ENG-90","repo":"acme/test-app","stage":"claimed"}\n' > "$SFT/state/claims/test-app/ENG-90/state.json"
printf '{"issue":"ENG-91","repo":"acme/test-app","stage":"claimed"}\n' > "$SFT/state/claims/test-app/ENG-91/state.json"
rc=$(doc --offline --sf "$ALT")
ok "doctor --sf shows the implementation slots of the chosen install, not HOME" "[ $rc = 0 ] && grep -q '^      implementation slots: 1 active, 2 held (limit 5, held cap 2)\$' '$T/log/doc.out'"
ok "doctor --sf warns when the chosen install reached its held cap" "grep -q '^WARN  held claims reached limits.maxHeldClaims: 2 held (cap 2)\$' '$T/log/doc.out'"
ok "doctor --sf is read only on the chosen install" "[ ! -e '$STUB_LOG.bad' ] && [ ! -s '$STUB_LOG' ]"

echo "--- DEV-538: the role to model map"
EX="$D/policy/intake-policy.example.json"
PB="$D/docs/playbook/models.md"
ok "every model list in the example policy has a primary and a fallback" "jq -e '[.models[], .ideas.models[]] | all(type == \"array\" and length >= 2)' '$EX' >/dev/null"
EXPECTED_ROLES="architect code-reviewer developer escalation factory-lead pr-maintenance qa-validator spec-validator triage"
# shellcheck disable=SC2034 # used inside the eval'd ok() assertion
GOT_ROLES=$(jq -r '.models | keys | sort | join(" ")' "$EX")
ok "the example policy covers exactly the nine documented roles" "[ \"\$GOT_ROLES\" = '$EXPECTED_ROLES' ]"
# shellcheck disable=SC2034 # used inside the eval'd ok() assertion
VAL_ROLES=$(sed -n 's/^ *for role in \(.*\); do$/\1/p' "$D/bin/validate-policy.sh" | tr ' ' '\n' | sort | tr '\n' ' ' | sed 's/ $//')
ok "validate-policy.sh checks the same roles the example policy documents" "[ \"\$VAL_ROLES\" = '$EXPECTED_ROLES' ]"
MAP_KEYS=$(jq -r '(.models | keys) + ["ideas.models.design", "ideas.models.criteria"] | .[]' "$EX")
MAP_ROWS=$(awk '/^## Model IDs/{f=1;next} f' "$PB" | sed -nE 's/^\| `([^`]+)` \|.*/\1/p')
MISSING_MAP=""
for k in $MAP_KEYS; do
  printf '%s\n' "$MAP_ROWS" | grep -Fxq -- "$k" || MISSING_MAP="$MISSING_MAP $k"
done
[ -z "$MISSING_MAP" ] || echo "  missing from the PLAYBOOK role to model map:$MISSING_MAP"
ok "every policy model key is a row in the PLAYBOOK role to model map" "[ -z '$MISSING_MAP' ]"
# shellcheck disable=SC2034 # used inside the eval'd ok() assertion
ESC_LINE=$(grep -A1 'Escalate to the escalation model once if a stage fails twice' "$D/docs/playbook/pipeline.md" | tr '\n' ' ')
ok "the playbook states a stage that fails twice escalates to the escalation model" "[ -n \"\$ESC_LINE\" ]"
ok "the playbook escalation rule labels the ticket needs-human after the second failure" "printf '%s\n' \"\$ESC_LINE\" | grep -q 'needs-human'"
ok "the playbook model map names models.escalation as the escalation target" "awk '/^## Model IDs/{f=1} f' '$PB' | grep -Fq 'models.escalation'"
ok "the example policy gives models.escalation a primary and a fallback" "jq -e '.models.escalation | (type == \"array\" and length >= 2)' '$EX' >/dev/null"

echo "--- DEV-550: doctor reports docker as usable or hung, never FAIL"
cat > "$T/stub/docker" <<'EOF'
#!/bin/bash
echo "Server Version: stub"
exit 0
EOF
chmod +x "$T/stub/docker"
rc=$(doc --offline)
ok "usable docker: doctor --offline prints PASS docker is usable and exits 0" "[ $rc = 0 ] && grep -q '^PASS  docker is usable\$' '$T/log/doc.out'"
cat > "$T/stub/docker" <<'EOF'
#!/bin/bash
sleep 120
EOF
chmod +x "$T/stub/docker"
S1=$(snap); rc=$(FACTORY_DOCKER_TIMEOUT=1 doc --offline)
ok "hung docker: doctor --offline prints a WARN naming hung and still exits 0" "[ $rc = 0 ] && grep -q '^WARN  .*hung' '$T/log/doc.out' && ! grep -q '^FAIL  .*docker' '$T/log/doc.out'"
ok "hung docker warning is read only: no gh/orca call, no file changed" "[ ! -e '$STUB_LOG.bad' ] && [ ! -s '$STUB_LOG' ] && [ \"\$(snap)\" = \"$S1\" ]"
cat > "$T/stub/docker" <<'EOF'
#!/bin/bash
echo "Server Version: stub"
exit 0
EOF
chmod +x "$T/stub/docker"

echo "--- DEV-585: validate-policy.sh and doctor.sh cover merge.batch"
P="$SFT/intake-policy.json"
cp "$P" "$T/policy.before-batch"
jq '.merge.batch={enabled:false,maxSize:5}' "$P" > "$T/pol" && mv "$T/pol" "$P"
"$V" "$P" >"$T/log/batch-ok" 2>&1; rc=$?
ok "a valid merge.batch validates" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/batch-ok' && grep -q '^PASS  optional merge.batch' '$T/log/batch-ok'"
jq '.merge.batch={enabled:false,maxSize:5,checksRe:"^(tests|PR title)$",requiredCheckCount:1}' "$P" > "$T/pol" && mv "$T/pol" "$P"
"$V" "$P" >"$T/log/batch-ok2" 2>&1; rc=$?
ok "merge.batch accepts optional checksRe and requiredCheckCount" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/batch-ok2'"
for bad in '.merge.batch="on"' '.merge.batch={enabled:"yes",maxSize:5}' '.merge.batch={enabled:true,maxSize:1}' '.merge.batch={enabled:true,maxSize:2.5}' '.merge.batch={enabled:true,maxSize:5,checksRe:""}' '.merge.batch={enabled:true,maxSize:5,checksRe:7}' '.merge.batch={enabled:true,maxSize:5,requiredCheckCount:0}' '.merge.batch={enabled:true,maxSize:5,testWhileWaiting:"yes"}' '.repositories["Second App"].batch={enabled:true,maxSize:1}' '.repositories["Second App"].batch={enabled:true,maxSize:2,testWhileWaiting:1}'; do
  jq "$bad" "$T/policy.before-batch" > "$T/batch-bad" 2>/dev/null || continue
  "$V" "$T/batch-bad" >"$T/log/batch-bad" 2>&1; rc=$?
  ok "validate-policy FAILs on $bad" "[ $rc = 1 ] && grep -q '^FAIL' '$T/log/batch-bad' && grep -qi 'batch' '$T/log/batch-bad'"
done
jq '.merge.batch={enabled:true,maxSize:2} | del(.repositories["Second App"].batch)' "$T/policy.before-batch" > "$T/batch-warn" 2>/dev/null || jq '.merge.batch={enabled:true,maxSize:2}' "$T/policy.before-batch" > "$T/batch-warn"
env STUB_RULES_JSON='[{"type":"required_status_checks","parameters":{"strict_required_status_checks_policy":true}}]' "$V" "$T/batch-warn" >"$T/log/batch-warn" 2>&1; rc=$?
ok "validate-policy WARNs when batching is enabled and the base branch still requires up to date branches" "[ $rc = 0 ] && grep -q '^WARN  .*batching is enabled but base branch main still requires branches to be up to date' '$T/log/batch-warn'"
env STUB_RULES_JSON='[]' STUB_PROTECTION_FAIL=1 "$V" "$T/batch-warn" >"$T/log/batch-nwarn" 2>&1; rc=$?
ok "validate-policy does not warn about the base rule when it is not strict" "[ $rc = 0 ] && ! grep -q 'batching is enabled but base branch' '$T/log/batch-nwarn'"
: > "$STUB_LOG"
"$V" "$T/batch-warn" --offline >"$T/log/batch-offline" 2>&1; rc=$?
ok "validate-policy --offline skips the base rule probe, records no gh call and says the rule was not checked because of offline mode" "[ $rc = 0 ] && [ ! -s '$STUB_LOG' ] && ! grep -q 'batching is enabled but base branch' '$T/log/batch-offline' && grep -q 'base branch main rule was not checked because of offline mode' '$T/log/batch-offline'"
jq '.merge.batch={enabled:true,maxSize:2} | del(.repositories["Second App"].batch)' "$T/policy.before-batch" > "$T/batch-offline-pol"
cp "$T/batch-offline-pol" "$P"
rc=$(doc --offline)
ok "doctor --offline with batching enabled records no gh call and says the rule was not checked because of offline mode" "[ $rc = 0 ] && [ ! -s '$STUB_LOG' ] && grep -q 'base branch main rule was not checked because of offline mode' '$T/log/doc.out'"
cp "$T/policy.before-batch" "$P"
batch_line() { awk -v p="== Project: $1" '$0==p{f=1;next} f&&/^      batch: /{print;exit}' "$T/log/doc.out"; }
strict_line() { awk -v p="== Project: $1" '$0==p{f=1;next} f&&/^      base branch /{print;exit}' "$T/log/doc.out"; }
jq '.merge.batch={enabled:false,maxSize:5}' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc --offline)
ok "doctor shows batch off (global) and an offline unknown base rule" "[ $rc = 0 ] && [ \"\$(batch_line 'Test App')\" = '      batch: off (global)' ] && [ \"\$(strict_line 'Test App')\" = '      base branch main: up to date rule unknown (offline)' ]"
jq '.merge.batch={enabled:false,maxSize:5} | .repositories["Second App"].batch={enabled:true,maxSize:3}' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc --offline)
ok "doctor shows a per-repository batch on with maxSize" "[ $rc = 0 ] && [ \"\$(batch_line 'Test App')\" = '      batch: off (global)' ] && [ \"\$(batch_line 'Second App')\" = '      batch: on (maxSize 3)' ]"
jq '.repositories["Second App"].batch={enabled:false,maxSize:3}' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc --offline)
ok "doctor shows a per-repository batch off (repository)" "[ $rc = 0 ] && [ \"\$(batch_line 'Second App')\" = '      batch: off (repository)' ]"
jq '.merge.batch={enabled:"yes",maxSize:5} | del(.repositories["Second App"].batch)' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc --offline)
ok "doctor shows off (invalid value) for a non-boolean batch.enabled" "[ $rc = 1 ] && [ \"\$(batch_line 'Test App')\" = '      batch: off (invalid value)' ]"
jq '.merge.batch="on" | del(.repositories["Second App"].batch)' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc --offline)
ok "doctor shows off (invalid value) for a non-object batch setting" "[ $rc = 1 ] && [ \"\$(batch_line 'Test App')\" = '      batch: off (invalid value)' ]"
jq '.merge.batch={enabled:true} | del(.repositories["Second App"].batch)' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc --offline)
ok "doctor shows batch on with the fallback maxSize 5 and says it is the fallback when maxSize is missing" "[ \"\$(batch_line 'Test App')\" = '      batch: on (maxSize 5, fallback)' ] && [ \"\$(batch_line 'Second App')\" = '      batch: on (maxSize 5, fallback)' ]"
for bad_max in 1 2.5 '"5"'; do
  jq ".merge.batch={enabled:true,maxSize:$bad_max} | del(.repositories[\"Second App\"].batch)" "$P" > "$T/pol" && mv "$T/pol" "$P"
  rc=$(doc --offline)
  ok "doctor shows enabled batch with invalid maxSize $bad_max as on with the fallback 5 and says the policy maxSize is invalid and ignored" "[ $rc = 1 ] && [ \"\$(batch_line 'Test App')\" = '      batch: on (maxSize 5, fallback; policy maxSize invalid and ignored)' ] && [ \"\$(batch_line 'Second App')\" = '      batch: on (maxSize 5, fallback; policy maxSize invalid and ignored)' ]"
done
cp "$SFT/bin/lib.sh" "$T/lib.sh.bak"
printf 'false\n' > "$SFT/bin/lib.sh"
jq '.merge.batch={enabled:true,maxSize:5} | del(.repositories["Second App"].batch)' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc --offline)
ok "doctor says the batch maxSize could not be read when the bin/lib.sh helper cannot be run" "[ \"\$(batch_line 'Test App')\" = '      batch: on (maxSize could not be read)' ] && [ \"\$(batch_line 'Second App')\" = '      batch: on (maxSize could not be read)' ]"
cp "$T/lib.sh.bak" "$SFT/bin/lib.sh"
cp "$T/policy.before-batch" "$P"
jq '.repositories["Test App"].batch={enabled:true,maxSize:2} | del(.merge.batch) | .repositories["Second App"].requiredCheckCount=1 | .repositories["Third App"].requiredCheckCount=1' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=$(STUB_RULES_JSON='[{"type":"required_status_checks","parameters":{"strict_required_status_checks_policy":true}}]' doc)
ok "doctor prints the strict state of the base branch online" "[ $rc = 0 ] && [ \"\$(strict_line 'Test App')\" = '      base branch main: up to date rule strict' ] && [ \"\$(batch_line 'Test App')\" = '      batch: on (maxSize 2)' ]"
cp "$T/policy.before-batch" "$P"
jq '.merge.batch={enabled:true,maxSize:5,testWhileWaiting:true} | del(.repositories["Second App"].batch)' "$T/policy.before-batch" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc --offline)
ok "doctor appends tests while waiting to an enabled batch line only when on" "[ \"\$(batch_line 'Test App')\" = '      batch: on (maxSize 5), tests while waiting' ]"
jq '.merge.batch.testWhileWaiting=false' "$P" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc --offline)
ok "doctor leaves the batch line unchanged when testWhileWaiting is false" "[ \"\$(batch_line 'Test App')\" = '      batch: on (maxSize 5)' ]"
jq '.repositories["Second App"].batch={enabled:true,maxSize:3,testWhileWaiting:true} | del(.merge.batch)' "$T/policy.before-batch" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc --offline)
ok "doctor shows tests while waiting for a per-repository batch object" "[ \"\$(batch_line 'Second App')\" = '      batch: on (maxSize 3), tests while waiting' ] && [ \"\$(batch_line 'Test App')\" = '      batch: off (global)' ]"
cp "$T/policy.before-batch" "$P"

echo "--- DEV-759: limits.autoExtraReviewRounds validation and doctor reporting"
cp "$P" "$T/base759.json"
for good in 6 0; do
  jq ".limits.autoExtraReviewRounds=$good" "$T/base759.json" > "$T/p759.json"
  "$V" "$T/p759.json" > "$T/log/p759-good" 2>&1; rc=$?
  ok "DEV-759: limits.autoExtraReviewRounds=$good validates with no FAIL and no WARN for the key" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/p759-good' && ! grep -q '^WARN  limits.autoExtraReviewRounds' '$T/log/p759-good' && grep -q '^PASS  limits.autoExtraReviewRounds' '$T/log/p759-good'"
done
for bad in '-1' '1.5' '"six"' 'true' 'null'; do
  jq ".limits.autoExtraReviewRounds=$bad" "$T/base759.json" > "$T/p759.json"
  "$V" "$T/p759.json" > "$T/log/p759-bad" 2>&1; rc=$?
  ok "DEV-759: limits.autoExtraReviewRounds=$bad is reported with a WARN, exit 0, and is read as 0" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/p759-bad' && grep -q '^WARN  limits.autoExtraReviewRounds, when present, is a whole number of at least 0; any other value is read as 0\$' '$T/log/p759-bad'"
done
jq '.limits.autoExtraReviewRounds=null' "$T/base759.json" > "$T/pol" && mv "$T/pol" "$P"
rc=$(doc --offline)
ok "DEV-759: setup/doctor.sh reports an invalid limits.autoExtraReviewRounds through the validator WARN and exits 0" "[ $rc = 0 ] && grep -q 'WARN  limits.autoExtraReviewRounds' '$T/log/doc.out'"
cp "$T/base759.json" "$P"

echo "--- DEV-814: doctor reports the Factory Lead memory size"
MEM_BOT="$HOME/.orca/bots/factory-lead-test"
mkdir -p "$MEM_BOT"
printf '{"name":"Factory Lead"}\n' > "$MEM_BOT/bot.json"
dd if=/dev/zero of="$MEM_BOT/MEMORY.md" bs=100 count=1 2>/dev/null
rc=$(doc --offline)
ok "small Factory Lead memory: doctor prints a PASS line and exits 0" "[ $rc = 0 ] && grep -q '^PASS  Factory Lead memory is 100 bytes, within the 20 KB limit: .*factory-lead-test/MEMORY.md\$' '$T/log/doc.out' && [ ! -s '$STUB_LOG' ]"
dd if=/dev/zero of="$MEM_BOT/MEMORY.md" bs=20481 count=1 2>/dev/null
S1=$(snap); rc=$(doc --offline)
ok "20481 byte Factory Lead memory: doctor prints a WARN line, exits 0, makes no gh or orca call and changes nothing under HOME" "[ $rc = 0 ] && grep -q '^WARN  Factory Lead memory is over the 20 KB limit: 20481 bytes in .*factory-lead-test/MEMORY.md' '$T/log/doc.out' && ! grep -q '^FAIL' '$T/log/doc.out' && [ ! -s '$STUB_LOG' ] && [ \"\$(snap)\" = '$S1' ]"
BROKEN_BOT="$HOME/.orca/bots/broken-bot"
mkdir -p "$BROKEN_BOT"; printf '{ not json\n' > "$BROKEN_BOT/bot.json"
rm -rf "$MEM_BOT"
rc=$(doc --offline)
ok "an invalid bot.json makes doctor print a WARN line, not a PASS line, and exit 0" "[ $rc = 0 ] && grep -q '^WARN  memory-size: warning: invalid bot file: .*broken-bot/bot.json' '$T/log/doc.out' && ! grep -q '^PASS  memory-size: warning' '$T/log/doc.out' && ! grep -q '^FAIL' '$T/log/doc.out'"
mkdir -p "$MEM_BOT"; printf '{"name":"Factory Lead"}\n' > "$MEM_BOT/bot.json"
dd if=/dev/zero of="$MEM_BOT/MEMORY.md" bs=20481 count=1 2>/dev/null
S2=$(snap); rc=$(doc --offline)
ok "an invalid bot.json does not hide an over-limit WARN line and doctor still exits 0" "[ $rc = 0 ] && grep -q '^WARN  Factory Lead memory is over the 20 KB limit: 20481 bytes in .*factory-lead-test/MEMORY.md' '$T/log/doc.out' && grep -q '^WARN  memory-size: warning: invalid bot file: .*broken-bot/bot.json' '$T/log/doc.out' && ! grep -q '^FAIL' '$T/log/doc.out' && [ \"\$(snap)\" = '$S2' ]"
rm -rf "$MEM_BOT" "$BROKEN_BOT"

echo "--- DEV-816: doctor requires the script-first sweep scripts and names a sweep still on an old precheck"
autos_json() { # PRECHECK_FOR_INTAKE
  jq -nc --arg sf "$HOME/.orca/software-factory" --arg intake "$1" '{ok:true,result:{automations:[
    {name:"Factory intake sweep",precheck:{command:$intake}},
    {name:"Factory health sweep",precheck:{command:($sf + "/bin/sweep.sh health")}},
    {name:"Factory idea sweep",precheck:{command:($sf + "/bin/sweep.sh ideas")}},
    {name:"Factory approval sweep",precheck:{command:($sf + "/bin/sweep.sh approvals")}},
    {name:"Factory score summary",precheck:{command:($sf + "/bin/sweep.sh score-summary")}}]}}'
}
export STUB_AUTOS_JSON; STUB_AUTOS_JSON=$(autos_json "$HOME/.orca/software-factory/bin/sweep.sh intake")
rc=$(doc)
ok "doctor passes every new sweep script" "for f in sweep eligible intake-start handoffs sweep-report; do grep -q \"PASS  bin/\$f.sh exists\" '$T/log/doc.out' || exit 1; done"
ok "doctor passes when every scheduled sweep uses bin/sweep.sh" "grep -q 'PASS  every scheduled sweep uses bin/sweep.sh' '$T/log/doc.out' && grep -q 'PASS  the three scheduled sweeps exist' '$T/log/doc.out' && ! grep -q 'old precheck' '$T/log/doc.out'"
ok "doctor reads the automations with a read-only call only" "grep -q '^orca automations list --json' '$STUB_LOG' && ! grep -q '^orca automations \(create\|edit\|remove\|delete\)' '$STUB_LOG' && [ ! -e '$STUB_LOG.bad' ]"
STUB_AUTOS_JSON=$(autos_json "$HOME/.orca/software-factory/precheck-intake.sh")
rc=$(doc)
ok "doctor warns, and does not fail, when a scheduled sweep still uses an old precheck and names the fix" "grep -q 'WARN  scheduled sweeps still use an old precheck: \[Factory intake sweep:.*precheck-intake.sh\]' '$T/log/doc.out' && grep -q 'automations/README.md' '$T/log/doc.out' && ! grep -q 'Factory health sweep:' '$T/log/doc.out'"
STUB_AUTOS_JSON=$(jq -nc '{ok:true,result:{automations:[{name:"Factory intake sweep"},{name:"Factory health sweep",precheck:null},{name:"Factory idea sweep",precheck:"x"}]}}')
rc=$(doc)
ok "doctor names a scheduled sweep with no precheck at all" "grep -q 'WARN  scheduled sweeps still use an old precheck: \[Factory intake sweep:none\] \[Factory health sweep:none\] \[Factory idea sweep:x\]' '$T/log/doc.out'"
unset STUB_AUTOS_JSON
rc=$(doc)
ok "doctor with an Orca that prints no JSON list still finds the three sweeps and says the prechecks could not be read" "grep -q 'PASS  the three scheduled sweeps exist' '$T/log/doc.out' && grep -q 'could not read the precheck commands of the scheduled sweeps' '$T/log/doc.out'"
mv "$HOME/.orca/software-factory/bin/sweep.sh" "$T/sweep.sh.keep"
rc=$(doc)
ok "doctor fails when bin/sweep.sh is missing" "[ $rc != 0 ] && grep -q 'FAIL  bin/sweep.sh is missing' '$T/log/doc.out'"
mv "$T/sweep.sh.keep" "$HOME/.orca/software-factory/bin/sweep.sh"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
