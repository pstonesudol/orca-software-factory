#!/bin/bash
# tests/prompt-cache-suite.sh
# Stub suite for the promptCache policy value: bin/validate-policy.sh promptCache rules,
# bin/lib.sh prompt_cache_ttl ROLE, and the guard that no launch passes the setting yet.
set -uo pipefail
D="$(cd "$(dirname "$0")/.." && pwd)"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-prompt-cache-suite.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
pass_line() { echo "PASS  $1"; pass=$((pass + 1)); }
fail_line() { echo "FAIL  $1${2:+ ($2)}"; fail=$((fail + 1)); }
assert_eq() { # DESC ACTUAL EXPECT
  if [ "$2" = "$3" ]; then pass_line "$1"; else fail_line "$1" "got '$2', want '$3'"; fi
}
F="$T/fixtures"
SF="$F/sf"
mkdir -p "$SF" || exit 2
BASE_POLICY='{"version":1,"enabled":false,"linear":{"teams":["ENG"],"projects":["P"],"eligibleStates":["Todo"],"claimState":"In Progress","onlyIssues":[]},"repositories":{"P":{"path":"/tmp/repo","github":"o/r","baseBranch":"main","checksRe":"^ci$","requiredCheckCount":1}},"merge":{"allowBotMerge":false,"method":"squash","mode":"onApproval","requiredCheckCount":1,"requires":["ci-passing"]},"limits":{"maxConcurrentImplementations":1,"maxRemediationAttempts":3,"stageTimeoutMinutes":45}}'
POLICY="$SF/intake-policy.json"
printf '%s\n' "$BASE_POLICY" > "$POLICY"

V="$T/validator"
mkdir -p "$V"
val_rc=0
val_out=""
validate() { # POLICY
  val_rc=0
  val_out=$(bash "$D/bin/validate-policy.sh" "$1" --offline 2>&1) || val_rc=$?
}
assert_val_rc() { assert_eq "$1" "$val_rc" "$2"; }
has_line() { # DESC EXACT_LINE
  if printf '%s\n' "$val_out" | grep -Fqx -- "$2"; then pass_line "$1"; else fail_line "$1" "missing line: $2"; fi
}
lacks_line() { # DESC EXACT_LINE
  if printf '%s\n' "$val_out" | grep -Fqx -- "$2"; then fail_line "$1" "unexpected line: $2"; else pass_line "$1"; fi
}
assert_pc_fail_count() { # DESC COUNT
  local n
  n=$(printf '%s\n' "$val_out" | grep -c '^FAIL  .*promptCache' || true)
  assert_eq "$1" "$n" "$2"
}

PC_OBJECT='promptCache, when present, is an object'
PC_TTL_OBJECT='promptCache.ttl, when present, is an object'
PC_KEYS='promptCache.ttl names only architect, idea-design, spec-validator, idea-criteria, scoring-judge, code-reviewer-bot and architect-bot'
PC_VALUES='every promptCache.ttl value is 5m or 1h'
PC_GLOBAL='promptCache is global only; a per-repository promptCache is not read'
PC_NONE='no promptCache.ttl value is 5m yet, because nothing passes the setting to a worker; every worker stays on 1h'

# 1. Example policy has the seven roles, all 1h, and passes the six new validator checks.
expected_keys='architect
architect-bot
code-reviewer-bot
idea-criteria
idea-design
scoring-judge
spec-validator'
assert_eq "the example promptCache.ttl has exactly the seven keys" \
  "$(jq -r '.promptCache.ttl | keys | join("\n")' "$D/policy/intake-policy.example.json")" "$expected_keys"
assert_eq "the example promptCache.ttl has seven values, all 1h" \
  "$(jq -r '.promptCache.ttl | length as $n | if ($n == 7 and all(.[]; . == "1h")) then "yes" else "no" end' "$D/policy/intake-policy.example.json")" yes
assert_eq "the example promptCache.note is a non-placeholder string" \
  "$(jq -r '.promptCache.note | type == "string" and length > 0 and (startswith("<")|not)' "$D/policy/intake-policy.example.json")" true
validate "$D/policy/intake-policy.example.json"
for line in "$PC_OBJECT" "$PC_TTL_OBJECT" "$PC_KEYS" "$PC_VALUES" "$PC_GLOBAL" "$PC_NONE"; do
  has_line "the example policy prints PASS for: $line" "PASS  $line"
done

# 2. Validator passes with promptCache missing, ttl missing and empty ttl.
validate "$POLICY"
assert_val_rc "validator exits 0 with promptCache missing" 0
has_line "missing promptCache passes the object check" "PASS  $PC_OBJECT"
has_line "missing promptCache passes the ttl object check" "PASS  $PC_TTL_OBJECT"
has_line "missing promptCache passes the key check" "PASS  $PC_KEYS"
has_line "missing promptCache passes the value check" "PASS  $PC_VALUES"
has_line "missing promptCache passes the global-only check" "PASS  $PC_GLOBAL"
has_line "missing promptCache passes the no 5m check" "PASS  $PC_NONE"

jq '.promptCache = {}' "$POLICY" > "$V/ttl-missing.json"
validate "$V/ttl-missing.json"
assert_val_rc "validator exits 0 with ttl missing" 0
has_line "missing ttl passes the ttl object check" "PASS  $PC_TTL_OBJECT"
has_line "missing ttl passes the key check" "PASS  $PC_KEYS"
has_line "missing ttl passes the value check" "PASS  $PC_VALUES"

jq '.promptCache = {ttl: {}}' "$POLICY" > "$V/ttl-empty.json"
validate "$V/ttl-empty.json"
assert_val_rc "validator exits 0 with empty ttl" 0
has_line "empty ttl passes the key check" "PASS  $PC_KEYS"
has_line "empty ttl passes the value check" "PASS  $PC_VALUES"

# 3. Validator accepts one role at 5m with a WARN, and switching back to 1h removes the WARN.
jq '.promptCache = {ttl: {architect: "5m"}}' "$POLICY" > "$V/five-m.json"
validate "$V/five-m.json"
assert_val_rc "validator exits 0 with one role at 5m" 0
assert_pc_fail_count "validator prints no promptCache FAIL with one role at 5m" 0
has_line "a 5m value prints the nothing-passes-the-setting WARN" "WARN  $PC_NONE"
jq '.promptCache.ttl.architect = "1h"' "$V/five-m.json" > "$V/back-to-1h.json"
validate "$V/back-to-1h.json"
assert_val_rc "validator exits 0 after switching back to 1h" 0
lacks_line "switching back to 1h removes the nothing-passes-the-setting WARN" "WARN  $PC_NONE"
has_line "switching back to 1h prints the no 5m PASS" "PASS  $PC_NONE"

# 4. Validator fails with matching FAIL for invalid values.
for bad in '"10m"' '"5M"' '""' '5' 'true' 'null'; do
  jq --argjson v "$bad" '.promptCache = {ttl: {architect: $v}}' "$POLICY" > "$V/bad-value.json"
  validate "$V/bad-value.json"
  assert_val_rc "validator exits 1 for promptCache.ttl value $bad" 1
  has_line "bad value $bad prints the value FAIL" "FAIL  $PC_VALUES"
  assert_pc_fail_count "bad value $bad gives one promptCache FAIL" 1
done

# 5. Validator fails with matching FAIL for keys outside the seven.
for key in qa-validator factory-lead code-reviewer; do
  jq --arg k "$key" '.promptCache = {ttl: {($k): "1h"}}' "$POLICY" > "$V/bad-key.json"
  validate "$V/bad-key.json"
  assert_val_rc "validator exits 1 for key $key" 1
  has_line "bad key $key prints the key FAIL" "FAIL  $PC_KEYS"
  assert_pc_fail_count "bad key $key gives one promptCache FAIL" 1
done

# 6. Validator fails for non-object promptCache and ttl, and later checks stay quiet.
for shape in '"5m"' 'null'; do
  jq --argjson v "$shape" '.promptCache = $v' "$POLICY" > "$V/bad-promptcache.json"
  validate "$V/bad-promptcache.json"
  assert_val_rc "validator exits 1 for promptCache $shape" 1
  has_line "promptCache $shape prints the object FAIL" "FAIL  $PC_OBJECT"
  assert_pc_fail_count "promptCache $shape gives one promptCache FAIL" 1
done
for shape in '[]' 'null'; do
  jq --argjson v "$shape" '.promptCache = {ttl: $v}' "$POLICY" > "$V/bad-ttl.json"
  validate "$V/bad-ttl.json"
  assert_val_rc "validator exits 1 for ttl $shape" 1
  has_line "ttl $shape prints the ttl object FAIL" "FAIL  $PC_TTL_OBJECT"
  assert_pc_fail_count "ttl $shape gives one promptCache FAIL" 1
done

# 7. Validator warns without failing on a per-repository promptCache.
jq '.repositories.P.promptCache = {ttl: {architect: "5m"}}' "$POLICY" > "$V/per-repo.json"
validate "$V/per-repo.json"
assert_val_rc "validator exits 0 on a per-repository promptCache" 0
assert_pc_fail_count "a per-repository promptCache prints no promptCache FAIL" 0
has_line "a per-repository promptCache prints the global-only WARN" "WARN  $PC_GLOBAL"

# Resolver helpers: source bin/lib.sh with a good policy, then point POL at the case under test.
ttl() { # LOAD_POLICY CURRENT_POLICY ROLE
  (
    FACTORY_READONLY=1 FACTORY_PROJECT=P FACTORY_SF="$SF" FACTORY_POLICY="$1"
    export FACTORY_READONLY FACTORY_PROJECT FACTORY_SF FACTORY_POLICY
    . "$D/bin/lib.sh" >/dev/null 2>&1 || exit 2
    # shellcheck disable=SC2034 # POL is read by prompt_cache_ttl from bin/lib.sh
    POL="$2"
    prompt_cache_ttl "$3"
  ) 2>/dev/null
}
ttl_noarg() { # LOAD_POLICY CURRENT_POLICY
  (
    FACTORY_READONLY=1 FACTORY_PROJECT=P FACTORY_SF="$SF" FACTORY_POLICY="$1"
    export FACTORY_READONLY FACTORY_PROJECT FACTORY_SF FACTORY_POLICY
    . "$D/bin/lib.sh" >/dev/null 2>&1 || exit 2
    # shellcheck disable=SC2034 # POL is read by prompt_cache_ttl from bin/lib.sh
    POL="$2"
    prompt_cache_ttl
  ) 2>/dev/null
}
resolve_check() { # DESC LOAD_POLICY CURRENT_POLICY ROLE EXPECT
  local out rc=0
  out=$(ttl "$2" "$3" "$4") || rc=$?
  if [ "$rc" = 0 ] && [ "$out" = "$5" ]; then pass_line "$1"
  else fail_line "$1" "rc=$rc out='$out' want '$5'"; fi
}
assert_rc0() { # DESC ACTUAL_RC
  assert_eq "$1" "$2" 0
}

# 8. Resolver for each of the seven roles: missing 1h, 5m 5m, switched back 1h,
#    and the validator accepts the same seven keys.
example_keys=$(jq -r '.promptCache.ttl | keys[]' "$D/policy/intake-policy.example.json")
for role in $example_keys; do
  resolve_check "resolver gives 1h for missing role $role" "$POLICY" "$POLICY" "$role" 1h
  jq --arg r "$role" '.promptCache = {ttl: {($r): "5m"}}' "$POLICY" > "$V/pc-$role-5m.json"
  resolve_check "resolver gives 5m for role $role set to 5m" "$POLICY" "$V/pc-$role-5m.json" "$role" 5m
  jq --arg r "$role" '.promptCache = {ttl: {($r): "1h"}}' "$POLICY" > "$V/pc-$role-1h.json"
  resolve_check "resolver gives 1h for role $role switched back to 1h" "$POLICY" "$V/pc-$role-1h.json" "$role" 1h
  validate "$V/pc-$role-5m.json"
  assert_val_rc "validator accepts role $role set to 5m" 0
  assert_pc_fail_count "validator prints no promptCache FAIL for role $role at 5m" 0
done

# 9. Setting one role does not change another role.
jq '.promptCache = {ttl: {architect: "5m"}}' "$POLICY" > "$V/one-role.json"
for role in $example_keys; do
  [ "$role" = architect ] && continue
  resolve_check "role $role stays 1h when only architect is 5m" "$POLICY" "$V/one-role.json" "$role" 1h
done

# 10. Resolver falls back to 1h (exit 0) for invalid values, wrong shapes, bad or missing
#     policy, no argument and one-hour roles wrongly set to 5m.
for bad in '"10m"' '"5M"' '""' '5' 'true' 'null'; do
  jq --argjson v "$bad" '.promptCache = {ttl: {architect: $v}}' "$POLICY" > "$V/r-bad-value.json"
  resolve_check "resolver gives 1h for invalid value $bad" "$POLICY" "$V/r-bad-value.json" architect 1h
done
for shape in '"5m"' 'null' 'false' '[]'; do
  jq --argjson v "$shape" '.promptCache = $v' "$POLICY" > "$V/r-bad-pc.json"
  resolve_check "resolver gives 1h for non-object promptCache $shape" "$POLICY" "$V/r-bad-pc.json" architect 1h
done
for shape in '"5m"' 'null' 'true' '[]'; do
  jq --argjson v "$shape" '.promptCache = {ttl: $v}' "$POLICY" > "$V/r-bad-ttl.json"
  resolve_check "resolver gives 1h for non-object ttl $shape" "$POLICY" "$V/r-bad-ttl.json" architect 1h
done
printf '{not json\n' > "$V/bad-json.json"
resolve_check "resolver gives 1h for invalid JSON" "$POLICY" "$V/bad-json.json" architect 1h
resolve_check "resolver gives 1h for a missing policy file" "$POLICY" "$V/no-such-policy.json" architect 1h
out=""; rc=0
out=$(ttl_noarg "$POLICY" "$POLICY") || rc=$?
assert_rc0 "resolver exits 0 with no argument" "$rc"
assert_eq "resolver gives 1h with no argument" "$out" 1h
resolve_check "resolver gives 1h for an unknown role" "$POLICY" "$POLICY" unknown-role 1h
for role in factory-lead qa-validator triage developer code-reviewer pr-maintenance escalation; do
  jq --arg r "$role" '.promptCache = {ttl: {($r): "5m"}}' "$POLICY" > "$V/r-one-hour.json"
  resolve_check "resolver gives 1h for one-hour role $role even when the policy sets 5m" "$POLICY" "$V/r-one-hour.json" "$role" 1h
done

# 11. Guard: no launch script passes the setting yet, and only bin/lib.sh holds the resolver.
guard_hits=$(grep -rn 'CLAUDE_CODE_PROMPT_CACHE_TTL' \
  "$D/bin" "$D/prechecks" "$D/setup" "$D/automations" "$D/shim" 2>/dev/null || true)
if [ -z "$guard_hits" ]; then pass_line "no script in bin, prechecks, setup, automations or shim assigns or exports CLAUDE_CODE_PROMPT_CACHE_TTL"
else fail_line "no script in bin, prechecks, setup, automations or shim assigns or exports CLAUDE_CODE_PROMPT_CACHE_TTL" "$guard_hits"; fi
resolver_files=$(grep -rl 'prompt_cache_ttl' \
  "$D/bin" "$D/prechecks" "$D/setup" "$D/automations" "$D/shim" 2>/dev/null | grep -v "^$D/bin/lib.sh\$" || true)
if [ -z "$resolver_files" ]; then pass_line "prompt_cache_ttl appears in no script except bin/lib.sh"
else fail_line "prompt_cache_ttl appears in no script except bin/lib.sh" "$resolver_files"; fi

echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
