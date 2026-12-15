#!/bin/bash
# tests/doctor-suite.sh [REPO_DIR]
# Tests for setup/validate-policy.sh and setup/doctor.sh. Fake HOME and stub gh and orca in a temp folder that is deleted at the end.
# Every gh and orca call is recorded; the suite asserts that doctor made no write call. Never touches your real ~/.orca, gh, orca or network.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-doctor-suite.XXXX") || exit 2
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co" "$T/log"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SFT="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
git init -q -b main "$T/co" && git -C "$T/co" remote add origin https://github.com/acme/test-app.git
LABELS='agent-ready needs-human plan-approval-required aspirational security idea spec-ready approve-split approve-project merge-approval-required auto-merge-ok'
cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$1 $2" in
  "auth status") [ "$STUB_NOAUTH" = 1 ] && exit 1; echo "Logged in"; exit 0;;
  "repo view") echo '{"defaultBranch":"main","permission":"'"$(printf '%s' "${STUB_PERM:-WRITE}" | tr 'A-Z' 'a-z')"'"}'; exit 0;;
  "pr list") echo '[{"number":7}]'; exit 0;;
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
  "bot list "*|"bot list") for b in "Factory Lead" Architect "Spec Validator" Developer "QA Validator" "PR Maintenance" "Code Reviewer" "Lightweight Triage" "Complex Escalation"; do [ "$STUB_BOTS_MISSING" = 1 ] && [ "$b" = Developer ] && continue; case "$b" in *" "*) echo "\"bot:$b\" (opencode)  id address: bot:0000";; *) echo "bot:$b (opencode)  id address: bot:0000";; esac; echo "  For: x"; echo; done; exit 0;;
  "automations list "*|"automations list") echo "id  Factory intake sweep"; echo "id  Factory health sweep"; echo "id  Factory idea sweep"; exit 0;;
esac
echo "UNEXPECTED orca $*" >> "$STUB_LOG.bad"; exit 99
EOF
chmod +x "$T/stub/gh" "$T/stub/orca"; export STUB_LOG="$T/log/calls" STUB_LABELS="$LABELS" STUB_CO="$T/co"
snap() { (cd "$HOME" 2>/dev/null && find . -print0 | sort -z | xargs -0 stat -f '%N %z %m' 2>/dev/null | shasum | cut -c1-16); }
doc() { : > "$STUB_LOG"; rm -f "$STUB_LOG.bad"; "$D/setup/doctor.sh" "$@" > "$T/log/doc.out" 2>&1; echo $?; }

echo "--- validate-policy.sh"
V="$D/setup/validate-policy.sh"
"$V" "$D/policy/intake-policy.example.json" >"$T/log/v1" 2>&1; rc=$?
ok "the unfilled example fails (team, project and repo placeholders)" "[ $rc = 1 ] && grep -q 'FAIL  linear.teams' '$T/log/v1'"
echo '{ not json' > "$T/bad.json"; "$V" "$T/bad.json" >"$T/log/v2" 2>&1; rc=$?
ok "invalid JSON: exit 2" "[ $rc = 2 ]"
"$V" "$T/missing.json" >"$T/log/v3" 2>&1; rc=$?
ok "unreadable file: exit 2" "[ $rc = 2 ]"

echo "--- install, then fill the policy the documented way"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null >/dev/null 2>&1
jq '.approvedByUser="2026-01-01" | .merge.approvedByUser="2026-01-01" | .linear.excludedProjects=[] | .linear.excludedTitlePrefixes=["[TEST]"] | .forbiddenProviders=["none"] | .models |= with_entries(.value=["stub/a","stub/b"]) | .ideas.models |= with_entries(.value=["stub/a","stub/b"]) | .limits.maxConcurrentImplementations=1 | .merge.requiredCheckCount=2' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
"$V" "$SFT/intake-policy.json" >"$T/log/v4" 2>&1; rc=$?
ok "a filled policy passes validate-policy.sh (exit 0)" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/v4'"
ok "scoring placeholders alone do not cause a failure or a placeholder warning" "! grep -q '^WARN  unfilled' '$T/log/v4' && grep -q '^PASS  no unfilled' '$T/log/v4'"
for pc in 'linear.onlyIssues="ENG-1"|onlyIssues as a string' '.linear.projects=["No Such"]|a project without a repository entry' '.merge.mode="maybe"|an invalid merge.mode' '.merge.requiredCheckCount=0|requiredCheckCount 0' '.repositories["Test App"].github="notarepo"|a bad owner/repo' '.limits.stageTimeoutMinutes="45"|a string limit'; do
  expr="${pc%%|*}"; label="${pc#*|}"; case "$expr" in .*) ;; *) expr=".$expr";; esac
  jq "$expr" "$SFT/intake-policy.json" > "$T/p2.json"; "$V" "$T/p2.json" >"$T/log/v5" 2>&1; rc=$?
  ok "validate-policy fails on $label" "[ $rc = 1 ] && grep -q '^FAIL' '$T/log/v5'"
done
jq '.merge.allowBotMerge=true | .merge.approvedByUser="<yyyy-mm-dd>"' "$SFT/intake-policy.json" > "$T/p3.json"; "$V" "$T/p3.json" >"$T/log/v6" 2>&1
ok "bot merge on with a placeholder approval date: a WARN, not a FAIL" "grep -q '^WARN  if bots may merge' '$T/log/v6'"
jq '.enabled=true | .models.developer=["<provider>/<model-id>"]' "$SFT/intake-policy.json" > "$T/p4.json"; "$V" "$T/p4.json" >"$T/log/v7" 2>&1; rc=$?
ok "enabled with a placeholder model id: FAIL" "[ $rc = 1 ] && grep -q 'FAIL  models.developer' '$T/log/v7'"

echo "--- doctor.sh"
S0=$(snap); rc=$(doc)
ok "healthy install: exit 0" "[ $rc = 0 ] && grep -q 'RESULT: .* 0 failed' '$T/log/doc.out'"
ok "it checked GitHub, Linear and Orca (read calls were made)" "grep -q '^gh auth status' '$STUB_LOG' && grep -q '^orca linear team labels' '$STUB_LOG' && grep -q '^orca bot list' '$STUB_LOG'"
ok "READ ONLY: no write-looking gh or orca call was made" "! grep -qE ' (create|add|set|remove|rm|comment|edit|merge|delete|post|connect|send)( |\$)' '$STUB_LOG' && [ ! -e '$STUB_LOG.bad' ]"
ok "READ ONLY: not a single file changed under the fake home" "[ \"\$(snap)\" = \"$S0\" ]"
rc=$(doc --offline)
ok "--offline: exit 0 and no gh or orca call at all" "[ $rc = 0 ] && [ ! -s '$STUB_LOG' ]"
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
env PROJECT_NAME="Second App" GITHUB_REPO=acme/second TEAM=OPS LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^optional' "$D/setup/init.sh" add-repo >/dev/null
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
env PROJECT_NAME="GL App" GITHUB_REPO=acme/gl-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^build$' "$D/setup/init.sh" add-repo >/dev/null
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

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
