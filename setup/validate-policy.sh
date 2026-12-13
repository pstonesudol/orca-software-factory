#!/bin/bash
# setup/validate-policy.sh [POLICY_JSON]
# Structural check of intake-policy.json (default: ~/.orca/software-factory/intake-policy.json). Read only: it writes nothing, makes no
# network call and needs only bash and jq. Prints one PASS, WARN or FAIL line per check and a summary.
# Exit 0 = no FAIL (WARN is allowed), 1 = at least one FAIL, 2 = the file cannot be read or is not JSON.
# WARN is used for things that are normal before you have filled the policy in (unfilled <placeholders>), FAIL for settings that would
# make the factory misbehave (wrong types, a project with no repository entry, onlyIssues as a string, and so on).
P="${1:-$HOME/.orca/software-factory/intake-policy.json}"
command -v jq >/dev/null 2>&1 || { echo "validate-policy: jq not found in PATH" >&2; exit 2; }
[ -r "$P" ] || { echo "validate-policy: cannot read $P" >&2; exit 2; }
jq -e . "$P" >/dev/null 2>&1 || { echo "FAIL  not valid JSON: $P"; exit 2; }
pass=0; warn=0; fail=0
# chk LEVEL MESSAGE JQ_EXPRESSION : PASS when the expression is true, otherwise LEVEL (WARN or FAIL)
chk() {
  if jq -e "$3" "$P" >/dev/null 2>&1; then echo "PASS  $2"; pass=$((pass+1))
  else echo "$1  $2"; if [ "$1" = FAIL ]; then fail=$((fail+1)); else warn=$((warn+1)); fi; fi
}
PH='(type=="string" and startswith("<"))'          # a string that is still a template placeholder
STRS='(type=="array" and length>0 and all(.[]; type=="string" and length>0 and ('"$PH"'|not)))'

echo "validate-policy: $P"
chk FAIL "version is 1" '.version==1'
chk FAIL "enabled is true or false" '.enabled|type=="boolean"'
chk FAIL "linear.teams: a non-empty list of real team keys" '.linear.teams|'"$STRS"
chk FAIL "linear.projects: a non-empty list of real project names" '.linear.projects|'"$STRS"
chk FAIL "linear.eligibleStates: a non-empty list" '.linear.eligibleStates|'"$STRS"
chk FAIL "linear.claimState is set" '.linear.claimState|(type=="string" and length>0)'
chk FAIL "linear.onlyIssues is a JSON list (a string such as \"ENG-1\" breaks the intake precheck)" '.linear.onlyIssues|type=="array"'
chk WARN "linear.excludedLabels contains needs-human" '.linear.excludedLabels|(type=="array" and index("needs-human")!=null)'
chk WARN "linear.excludedLabels contains plan-approval-required" '.linear.excludedLabels|(type=="array" and index("plan-approval-required")!=null)'
chk FAIL "every linear project has a repositories entry" '[.linear.projects[] as $p | .repositories[$p]] | (length>0 and all(.[]; .!=null))'
chk FAIL "every repository has github as owner/repo" '.repositories|(type=="object" and length>0 and all(.[]; .github|(type=="string" and test("^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$"))))'
chk WARN "repository github is not a placeholder" '.repositories|all(.[]; .github|('"$PH"'|not))'
chk FAIL "every repository has a path and a baseBranch" '.repositories|all(.[]; (.path|(type=="string" and length>0)) and (.baseBranch|(type=="string" and length>0)))'
chk WARN "repository path is not a placeholder" '.repositories|all(.[]; .path|('"$PH"'|not) and (contains("<")|not))'
chk FAIL "merge.mode is auto or onApproval" '.merge.mode|(.=="auto" or .=="onApproval")'
chk FAIL "merge.allowBotMerge is true or false" '.merge.allowBotMerge|type=="boolean"'
chk FAIL "merge.method is squash (the only supported method)" '.merge.method=="squash"'
chk FAIL "merge.requiredCheckCount is a whole number of at least 1" '.merge.requiredCheckCount|(type=="number" and .>=1 and .==floor)'
chk FAIL "merge.requires is a non-empty list" '.merge.requires|(type=="array" and length>0)'
chk WARN "safe default: bots do not merge (merge.allowBotMerge false)" '.merge.allowBotMerge==false'
chk WARN "safe default: merge.mode is onApproval" '.merge.mode=="onApproval"'
chk WARN "if bots may merge, merge.approvedByUser holds a date, not a placeholder" '(.merge.allowBotMerge|not) or (.merge.approvedByUser|('"$PH"'|not))'
chk FAIL "limits are whole numbers of at least 1" '[.limits.maxConcurrentImplementations,.limits.maxRemediationAttempts,.limits.stageTimeoutMinutes]|all(.[]; type=="number" and .>=1 and .==floor)'
chk WARN "start small: limits.maxConcurrentImplementations is 2 or less while you test" '.limits.maxConcurrentImplementations<=2'
# models: every role needs a list of real model ids once the factory is enabled
for role in factory-lead architect spec-validator developer qa-validator code-reviewer pr-maintenance triage escalation; do
  if [ "$(jq -r '.enabled' "$P")" = "true" ]; then L=FAIL; else L=WARN; fi
  chk $L "models.$role: a non-empty list of real model ids" '.models["'"$role"'"]|'"$STRS"
done
chk WARN "approvedByUser is a date, not a placeholder" '.approvedByUser|('"$PH"'|not)'
chk WARN "forbiddenProviders is filled in" '.forbiddenProviders|(type=="array" and all(.[]; ('"$PH"'|not)))'
chk WARN "linear.excludedProjects has no placeholder" '.linear.excludedProjects|(type=="array" and all(.[]; ('"$PH"'|not)))'
chk WARN "linear.excludedTitlePrefixes has no placeholder" '.linear.excludedTitlePrefixes|(type=="array" and all(.[]; (startswith("[TEST] or")|not)))'
# any placeholder left anywhere except the optional scoring block
LEFT=$(jq -r 'del(.scoring)|[paths(type=="string" and startswith("<") and (startswith("<yyyy")|not)) as $p | ($p|map(tostring)|join("."))]|unique|join(", ")' "$P")
if [ -z "$LEFT" ]; then echo "PASS  no unfilled <placeholder> values (outside the optional scoring block)"; pass=$((pass+1))
else echo "WARN  unfilled <placeholder> values at: $LEFT"; warn=$((warn+1)); fi
echo "validate-policy: $pass passed, $warn warnings, $fail failed"
[ $fail = 0 ]
