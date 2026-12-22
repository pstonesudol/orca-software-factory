#!/bin/bash
# tests/held-answer-suite.sh [REPO_DIR]
# Stub test for bin/held-answer.sh, bin/claimctl.sh set-json and the heldAnswers policy key:
# first hold asks the Architect, second hold and owner-only topics escalate, questions file
# override, error paths, read-only proof, and policy validation.
# Uses a fake HOME, stubbed gh and orca in a temp folder. Real tools and network untouched.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-held-answer-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co" "$T/log"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SFT="$HOME/.orca/software-factory"; B="$SFT/bin"; P="$SFT/intake-policy.json"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$*" in "auth status") echo "Logged in"; exit 0;; esac
exit 0
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$*" in
  "linear issue "*"--relations --json")
    echo '{"result":{"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}';;
  "linear issue "*)
    echo '{"result":{"issue":{"identifier":"DEV-1","title":"Held answer","description":"Test held answer.","state":{"name":"Todo"}},"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}';;
esac
exit 0
EOF
chmod +x "$T/stub/"*
export STUB_LOG="$T/log/calls"

git init -q -b main "$T/co"
git -C "$T/co" -c user.email=factory@example.com -c user.name="Software Factory" commit -q --allow-empty -m init

PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/log/init" 2>&1 || { echo "init failed"; cat "$T/log/init"; exit 1; }
cp "$P" "$T/pol.init"
jq '.enabled=true | .models |= with_entries(.value=["stub/a","stub/b"]) | .ideas.models |= with_entries(.value=["stub/a","stub/b"]) | .approvedByUser="2026-01-01" | .merge.approvedByUser="2026-01-01" | .linear.excludedProjects=[] | .linear.excludedTitlePrefixes=["[TEST]"] | .forbiddenProviders=["none"] | .limits.maxConcurrentImplementations=1 | .merge.requiredCheckCount=2' "$P" > "$T/pol" && mv "$T/pol" "$P"

claim() { "$B/claimctl.sh" claim "$1" >/dev/null 2>&1 || exit 1; }
st() { printf '%s\n' "$SFT/state/claims/test-app/$1/state.json"; }
setq() { "$B/claimctl.sh" set-json "$1" heldQuestions "$2" || exit 1; }
run_ha() { rc=0; "$B/held-answer.sh" "$@" > "$T/out" 2> "$T/err" || rc=$?; }

echo "--- 1. first hold with a design question asks the Architect"
claim DEV-1
setq DEV-1 '["which claim field records a hold?"]'
run_ha DEV-1
ok "first hold exits 0" "[ $rc = 0 ]"
ok "first hold nextStep is ask-architect" "jq -e '.nextStep==\"ask-architect\"' '$T/out' >/dev/null"
ok "first hold reports round 1 and the issue key" "jq -e '.round==1 and .issue==\"DEV-1\"' '$T/out' >/dev/null"
ok "first hold question matches no owner-only topic" "jq -e '(.questions|length)==1 and (.questions[0].ownerOnly|length)==0 and .questions[0].ownerMarked==false' '$T/out' >/dev/null"
ok "first hold reports the effective policy topic list" "jq -e '.ownerOnlyTopics|index(\"merge\")!=null and index(\"production\")!=null' '$T/out' >/dev/null"
ok "first hold has no previous answer" "jq -e '.previousAnswer==null and .previousAnsweredBy==null' '$T/out' >/dev/null"

echo "--- 2. owner-only word escalates on round 1"
claim DEV-2
setq DEV-2 '["can we raise the spend limit for this?"]'
run_ha DEV-2
ok "owner-only word exits 3" "[ $rc = 3 ]"
ok "owner-only word nextStep is escalate" "jq -e '.nextStep==\"escalate\"' '$T/out' >/dev/null"
ok "owner-only word is matched and listed" "jq -e '.questions[0].ownerOnly==[\"limit\"] and .round==1' '$T/out' >/dev/null"

echo "--- 3. whole-word and case-insensitive matching"
claim DEV-3
setq DEV-3 '["the limitation is unclear"]'
run_ha DEV-3
ok "a word containing a topic is not a whole-word match" "[ $rc = 0 ] && jq -e '.nextStep==\"ask-architect\" and (.questions[0].ownerOnly|length)==0' '$T/out' >/dev/null"
setq DEV-3 '["will this run on Production next week?"]'
run_ha DEV-3
ok "a capitalized topic matches case-insensitively" "[ $rc = 3 ] && jq -e '.nextStep==\"escalate\" and (.questions[0].ownerOnly==[\"production\"])' '$T/out' >/dev/null"

echo "--- 4. (owner) marker escalates without a topic word"
claim DEV-4
setq DEV-4 '["should we change the default? (owner)"]'
run_ha DEV-4
ok "(owner) marker exits 3 with ownerMarked true" "[ $rc = 3 ] && jq -e '.nextStep==\"escalate\" and .questions[0].ownerMarked==true and (.questions[0].ownerOnly|length)==0' '$T/out' >/dev/null"

echo "--- 4b. priorities and choices between alternatives route to the owner by default"
claim DEV-13
setq DEV-13 '["Which feature should take priority, billing or onboarding?"]'
run_ha DEV-13
ok "a priority question with no (owner) marker exits 3" "[ $rc = 3 ]"
ok "a priority question escalates with priority matched" "jq -e '.nextStep==\"escalate\" and .round==1 and .questions[0].ownerOnly==[\"priority\"] and .questions[0].ownerMarked==false' '$T/out' >/dev/null"
claim DEV-14
setq DEV-14 '["Which choice between billing and onboarding is right?"]'
run_ha DEV-14
ok "a choice question with no (owner) marker escalates with choice matched" "[ $rc = 3 ] && jq -e '.nextStep==\"escalate\" and .questions[0].ownerOnly==[\"choice\"] and .questions[0].ownerMarked==false' '$T/out' >/dev/null"

echo "--- 5. second hold escalates with the earlier answer"
claim DEV-5
setq DEV-5 '["which claim field records a hold now?"]'
"$B/claimctl.sh" set-field DEV-5 heldRound 1
"$B/claimctl.sh" set-field DEV-5 heldAnswer "The stage field records the hold."
"$B/claimctl.sh" set-field DEV-5 heldAnsweredBy architect
run_ha DEV-5
ok "second hold exits 3" "[ $rc = 3 ]"
ok "second hold reports round 2 and escalate" "jq -e '.round==2 and .nextStep==\"escalate\"' '$T/out' >/dev/null"
ok "second hold reason names the second hold" "jq -r '.reason' '$T/out' | grep -q 'second hold'"
ok "second hold carries the earlier answer and answerer" "jq -e '.previousAnswer==\"The stage field records the hold.\" and .previousAnsweredBy==\"architect\"' '$T/out' >/dev/null"

echo "--- 5b. documented sequence: first hold asks the Architect, second escalates with the answer"
claim DEV-15
setq DEV-15 '["which claim field records a hold?"]'
run_ha DEV-15
ok "documented first hold asks the Architect on round 1" "[ $rc = 0 ] && jq -e '.round==1 and .nextStep==\"ask-architect\"' '$T/out' >/dev/null"
"$B/claimctl.sh" set-field DEV-15 heldRound 1
"$B/claimctl.sh" set-field DEV-15 heldAnswer "The stage field records the hold."
"$B/claimctl.sh" set-field DEV-15 heldAnsweredBy architect
"$B/claimctl.sh" set-field DEV-15 heldOutcome released
setq DEV-15 '["where does the sweep run now?"]'
run_ha DEV-15
ok "documented second hold escalates with the earlier answer attached" "[ $rc = 3 ] && jq -e '.round==2 and .nextStep==\"escalate\" and .previousAnswer==\"The stage field records the hold.\" and .previousAnsweredBy==\"architect\"' '$T/out' >/dev/null"

echo "--- 6. policy list replaces the default and falls back when absent"
claim DEV-6
setq DEV-6 '["can we raise the budget this quarter?"]'
jq '.heldAnswers.ownerOnlyTopics=["budget"]' "$P" > "$T/pol" && mv "$T/pol" "$P"
run_ha DEV-6
ok "policy budget escalates with budget matched" "[ $rc = 3 ] && jq -e '.nextStep==\"escalate\" and .questions[0].ownerOnly==[\"budget\"]' '$T/out' >/dev/null"
setq DEV-6 '["should we merge this now?"]'
run_ha DEV-6
ok "replaced policy no longer matches merge" "[ $rc = 0 ] && jq -e '.nextStep==\"ask-architect\"' '$T/out' >/dev/null"
jq 'del(.heldAnswers)' "$P" > "$T/pol" && mv "$T/pol" "$P"
run_ha DEV-6
ok "missing heldAnswers key falls back to the built-in default list" "[ $rc = 3 ] && jq -e '.nextStep==\"escalate\" and .questions[0].ownerOnly==[\"merge\"]' '$T/out' >/dev/null"
setq DEV-6 '["Which feature should take priority, billing or onboarding?"]'
run_ha DEV-6
ok "built-in fallback default routes priority questions to the owner" "[ $rc = 3 ] && jq -e '.nextStep==\"escalate\" and .questions[0].ownerOnly==[\"priority\"] and .questions[0].ownerMarked==false' '$T/out' >/dev/null"
cp "$T/pol.init" "$P"
jq '.enabled=true | .models |= with_entries(.value=["stub/a","stub/b"]) | .ideas.models |= with_entries(.value=["stub/a","stub/b"]) | .approvedByUser="2026-01-01" | .merge.approvedByUser="2026-01-01" | .linear.excludedProjects=[] | .linear.excludedTitlePrefixes=["[TEST]"] | .forbiddenProviders=["none"] | .limits.maxConcurrentImplementations=1 | .merge.requiredCheckCount=2' "$P" > "$T/pol" && mv "$T/pol" "$P"

echo "--- 7. questions file overrides the claim's heldQuestions"
claim DEV-7
setq DEV-7 '["which file runs the sweep?"]'
printf '\nwhich file runs the sweep?\n\ncan we raise the limit?\n' > "$T/questions.txt"
run_ha DEV-7 "$T/questions.txt"
ok "questions file overrides the claim list and drops blank lines" "[ $rc = 3 ] && jq -e '.questions|length==2' '$T/out' >/dev/null"
ok "questions file content drives the owner-only match" "jq -e '.questions[1].ownerOnly==[\"limit\"] and .nextStep==\"escalate\"' '$T/out' >/dev/null"

echo "--- 8. no open questions"
claim DEV-8
run_ha DEV-8
ok "no questions exits 1 with nextStep none" "[ $rc = 1 ] && jq -e '.nextStep==\"none\" and .questions==[]' '$T/out' >/dev/null"

echo "--- 9. error paths exit 2 with nothing on stdout"
run_ha
ok "missing key argument exits 2 silently" "[ $rc = 2 ] && [ ! -s '$T/out' ]"
run_ha "DEV-abc"
ok "malformed issue key exits 2 silently" "[ $rc = 2 ] && [ ! -s '$T/out' ]"
run_ha DEV-999
ok "no claim directory exits 2 silently" "[ $rc = 2 ] && [ ! -s '$T/out' ]"
mkdir -p "$SFT/state/claims/test-app/DEV-10"
printf '{ not json\n' > "$SFT/state/claims/test-app/DEV-10/state.json"
run_ha DEV-10
ok "invalid claim JSON exits 2 silently" "[ $rc = 2 ] && [ ! -s '$T/out' ]"
rc=0; FACTORY_POLICY="$T/missing-policy.json" "$B/held-answer.sh" DEV-1 > "$T/out" 2> "$T/err" || rc=$?
ok "unreadable policy exits 2 silently" "[ $rc = 2 ] && [ ! -s '$T/out' ]"

echo "--- 10. read-only proof"
claim DEV-11
setq DEV-11 '["which claim field records a hold?"]'
tree_sum() {
  ( cd "$HOME" && find .orca/software-factory/state .orca/software-factory/tmp -type f -exec shasum {} + 2>/dev/null | sort
    find .orca/software-factory/state .orca/software-factory/tmp -type d 2>/dev/null | sort
    shasum .orca/software-factory/logs/factory.jsonl 2>/dev/null )
}
: > "$STUB_LOG"
# shellcheck disable=SC2034 # read inside the ok eval strings below
BEFORE=$(tree_sum)
run_ha DEV-11
# shellcheck disable=SC2034 # read inside the ok eval strings below
AFTER=$(tree_sum)
ok "held-answer leaves the claim, state tree and factory log unchanged" "[ \"\$BEFORE\" = \"\$AFTER\" ]"
ok "held-answer invokes no orca or gh call" "! grep -qE '^(orca|gh) ' '$STUB_LOG'"

echo "--- 11. claimctl set-json"
claim DEV-12
rc=0; "$B/claimctl.sh" set-json DEV-12 heldQuestions '["a","b"]' > "$T/out" 2> "$T/err" || rc=$?
ok "set-json records a JSON list on the claim" "[ $rc = 0 ] && jq -e '.heldQuestions==[\"a\",\"b\"] and (.heldQuestions|type)==\"array\"' '$(st DEV-12)' >/dev/null"
run_ha DEV-12
ok "held-answer reads the list back" "[ $rc = 0 ] && jq -e '.questions|map(.text)==[\"a\",\"b\"]' '$T/out' >/dev/null"
cp "$(st DEV-12)" "$T/state.before"
rc=0; "$B/claimctl.sh" set-json DEV-12 heldQuestions '[bad' > "$T/out" 2> "$T/err" || rc=$?
ok "set-json refuses invalid JSON with exit 2 and leaves the file unchanged" "[ $rc = 2 ] && cmp -s '$(st DEV-12)' '$T/state.before'"
rc=0; "$B/claimctl.sh" set-json DEV-12 reviewApproved true > "$T/out" 2> "$T/err" || rc=$?
ok "set-json refuses a protected field name with exit 2 and leaves the file unchanged" "[ $rc = 2 ] && cmp -s '$(st DEV-12)' '$T/state.before'"

echo "--- 12. validate-policy accepts heldAnswers and fails malformed lists"
V="$D/setup/validate-policy.sh"
rc=0; "$V" "$D/policy/intake-policy.example.json" > "$T/val" 2>&1 || rc=$?
ok "the shipped example has no heldAnswers FAIL and passes the heldAnswers checks" "! grep -q '^FAIL  heldAnswers' '$T/val' && grep -q '^PASS  heldAnswers.ownerOnlyTopics' '$T/val'"
rc=0; "$V" "$P" > "$T/val" 2>&1 || rc=$?
ok "a filled policy with heldAnswers validates (exit 0)" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/val' && grep -q '^PASS  heldAnswers.ownerOnlyTopics' '$T/val'"
for bad in '.heldAnswers.ownerOnlyTopics=[]' '.heldAnswers.ownerOnlyTopics="merge"' '.heldAnswers.ownerOnlyTopics=["Merge"]' '.heldAnswers.ownerOnlyTopics=[1]' '.heldAnswers="merge"'; do
  jq "$bad" "$P" > "$T/badpol.json"
  rc=0; "$V" "$T/badpol.json" > "$T/val" 2>&1 || rc=$?
  ok "validate-policy fails on $bad" "[ $rc = 1 ] && grep -q '^FAIL  heldAnswers' '$T/val'"
done

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
