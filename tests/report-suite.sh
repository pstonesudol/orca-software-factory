#!/bin/bash
# tests/report-suite.sh [REPO_DIR]
# Stub test suite for setup/report.sh. Uses a fake HOME, stub gh, orca, docker and sw_vers, a temp install,
# seeded private values and no network. Exit 0 only if every test passes.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-report-suite.XXXXXX") || exit 2
. "$(dirname "$0")/portable.sh" || exit 2
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co" "$T/log"
export HOME="$T/home"
REPORT="$D/setup/report.sh"
SF="$HOME/.orca/software-factory"
BASE_PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin:/usr/sbin:/sbin"
export PATH="$BASE_PATH"
export STUB_LOG="$T/log/calls"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$1 $2" in
  "--version "*) printf 'gh version 2.99.0 (2026-01-01)\nhttps://github.com/cli/cli/releases/tag/v2.99.0\n'; exit 0;;
  "auth status") [ "${STUB_NOAUTH:-0}" = 1 ] && exit 1; echo "Logged in"; exit 0;;
esac
echo "UNEXPECTED gh $*" >> "$STUB_LOG.bad"; exit 99
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1" in
  --version) echo "orca version 0.9.1"; exit 0;;
esac
echo "UNEXPECTED orca $*" >> "$STUB_LOG.bad"; exit 99
EOF
cat > "$T/stub/docker" <<'EOF'
#!/bin/bash
echo "Server Version: stub"
exit 0
EOF
cat > "$T/stub/sw_vers" <<'EOF'
#!/bin/bash
if [ "$1" = "-productVersion" ]; then echo "14.5"; exit 0; fi
echo "14.5"
exit 0
EOF
chmod +x "$T/stub/"* || exit 2

# Checkout outside HOME, linked at the private path seeded in the policy.
git_init_fast "$T/co" || exit 2
git -C "$T/co" remote add origin https://github.com/privco/secret-repo-xyz.git || exit 2
mkdir -p "$HOME/Code"
ln -s "$T/co" "$HOME/Code/secret-repo-xyz" || exit 2

env PROJECT_NAME="Secret Project Alpha" GITHUB_REPO=privco/secret-repo-xyz TEAM=ZZQ \
  LINEAR_WORKSPACE=privco-internal-ws CHECKOUT_PATH="$HOME/Code/secret-repo-xyz" \
  CHECKS_RE='^(secret-check-name)' bash "$D/setup/init.sh" </dev/null > "$T/install.log" 2>&1 || { cat "$T/install.log" >&2; exit 2; }
P="$SF/intake-policy.json"
jq '.approvedByUser="2026-01-01"
  | .merge.approvedByUser="2026-01-01"
  | .linear.excludedProjects=[]
  | .linear.excludedTitlePrefixes=["[SECRET-PREFIX]"]
  | .forbiddenProviders=["none"]
  | .models |= with_entries(.value=["stub/model-a","stub/model-b"])
  | .ideas.models |= with_entries(.value=["stub/model-c","stub/model-d"])
  | .limits.maxConcurrentImplementations=1
  | .limits.maxHeldClaims=10
  | .merge.requiredCheckCount=2
  | .enabled=false
  | .mode="hybrid"
  | .prScreenshots="off"
  | .overlap.enabled=true
  | .overlap.ignore=["secret/path/one"]
  | .watch.enabled=false
  | .ideas.enabled=false
  | .scoring.enabled=false
  | .merge.humanApprovalRequired=true
  | .merge.allowBotMerge=false
  | .merge.method="squash"
  | .merge.mode="onApproval"
  | .stageRouting.codeReviewer="worker"
  | .stageRouting.botReplyTimeoutMinutes=10
  | .prComments.noEmDashes=true
  | .stages.skip=["triage"]
  | .repositories["Secret Project Alpha"].allowBotMerge=false
  | .repositories["Secret Project Alpha"].requiredCheckCount=2
  | .repositories["Secret Project Alpha"].preMergeStatus="ci: macos"
  | .repositories["Secret Project Alpha"].stages.skip=["spec"]' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2

mkclaim() { # KEY STAGE KIND EXTRA_JSON
  mkdir -p "$SF/state/claims/secret-repo-xyz/$1" || exit 2
  printf '{"issue":"%s","repo":"privco/secret-repo-xyz","stage":"%s","kind":"%s","title":"Secret ticket title","branch":"factory/%s","worktree":"%s/orca/workspaces/secret-repo-xyz/%s-worktree","dispatchId":"secret-dispatch-%s"%s}\n' \
    "$1" "$2" "$3" "$1" "$HOME" "$1" "$1" "${4:+,$4}" > "$SF/state/claims/secret-repo-xyz/$1/state.json"
}
mkclaim ZZQ-11 develop impl '"prUrl":"https://linear.app/privco-internal-ws/issue/ZZQ-11"'
mkclaim ZZQ-12 qa impl '"onHold":true,"overlapPr":99,"prUrl":"https://linear.app/privco-internal-ws/issue/ZZQ-12"'
mkclaim ZZQ-13 code-review impl '"onHold":true,"blockerIssue":"ZZQ-99","prUrl":"https://linear.app/privco-internal-ws/issue/ZZQ-13"'
mkclaim ZZQ-14 open-pr impl '"onHold":true'
mkclaim ZZQ-15 idea-design idea '"prUrl":"https://linear.app/privco-internal-ws/issue/ZZQ-15"'

T1=$(utc_ago 10 M); T2=$(utc_ago 8 M); T3=$(utc_ago 6 M); T4=$(utc_ago 4 M)
printf '{"time":"%s","project":"Secret Project Alpha","issue":"ZZQ-11","stage":"develop","result":"worker started stub/model-a dispatch secret-dispatch-11"}\n' "$T1" > "$SF/logs/factory.jsonl"
printf '{"time":"%s","project":"Secret Project Alpha","issue":"ZZQ-11","stage":"develop","result":"worker start FAILED: Secret ticket title privco/secret-repo-xyz /Users/alice/Code/secret-repo-xyz jane.doe@example.invalid WORKER OUTPUT SECRET SNIPPET"}\n' "$T1" >> "$SF/logs/factory.jsonl"
printf '{"time":"%s","project":"Secret Project Alpha","issue":"ZZQ-12","stage":"qa","result":"NEEDS HUMAN: merge did not complete for Secret ticket title privco/secret-repo-xyz jane.doe@example.invalid"}\n' "$T2" >> "$SF/logs/factory.jsonl"
printf '{"time":"%s","project":"Secret Project Alpha","issue":"ZZQ-13","stage":"code-review","result":"model stub/model-b failed to start: Secret ticket title branch factory/ZZQ-13"}\n' "$T3" >> "$SF/logs/factory.jsonl"
printf '{"time":"%s","project":"Secret Project Alpha","issue":"ZZQ-14","stage":"cleanup","result":"REMOVAL FAILED: workspace /Users/alice/secret WORKER OUTPUT SECRET SNIPPET"}\n' "$T4" >> "$SF/logs/factory.jsonl"

echo "--- report basics and privacy"
: > "$STUB_LOG"; rm -f "$STUB_LOG.bad"
rc=0; bash "$REPORT" --sf "$SF" --out "$T/base.md" > "$T/base.out" 2> "$T/base.err" || rc=$?
ok "report exits 0" "[ $rc = 0 ]"
ok "report prints the absolute output path" "grep -qxF '$T/base.md' '$T/base.out'"
ok "report tells the user to read the file before sharing it" "grep -qi 'read.*before sharing' '$T/base.out'"
ok "the printed path exists" "[ -f '$T/base.md' ]"
printf '%s\n' "Secret Project Alpha" "privco/secret-repo-xyz" "$HOME/Code/secret-repo-xyz" "ZZQ" "privco-internal-ws" "[SECRET-PREFIX]" "secret/path/one" "^(secret-check-name)" "Secret ticket title" "https://linear.app/privco-internal-ws/issue/ZZQ-11" "jane.doe@example.invalid" "secret-dispatch-" "WORKER OUTPUT SECRET SNIPPET" "/Users/" "$HOME" "$(id -un)" "@example.invalid" "https://" | while IFS= read -r s; do
  [ -n "$s" ] || continue
  grep -Fq -- "$s" "$T/base.md" && printf '%s\n' "$s"
done > "$T/leaks"
ok "none of the seeded private values, HOME, user name, email or link reaches the report" "[ ! -s '$T/leaks' ]"
ok "the report names factory version and template commit" "grep -q '^factory version: 0.1.0\$' '$T/base.md' && grep -qE '^factory template commit: [0-9a-f]{40}\$' '$T/base.md'"
ok "the report names the installed version" "grep -q '^installed version: 0.1.0\$' '$T/base.md'"
ok "the report names macOS, architecture, orca, gh, jq and bash versions" "grep -q '^macOS: 14.5\$' '$T/base.md' && grep -q '^architecture: ' '$T/base.md' && grep -q '^orca: 0.9.1\$' '$T/base.md' && grep -q '^gh: 2.99.0\$' '$T/base.md' && grep -q '^jq: ' '$T/base.md' && grep -q '^bash: ' '$T/base.md'"
JQV=$(jq --version | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)*' | head -1)
ok "the jq version is reduced to its version token" "grep -qxF 'jq: $JQV' '$T/base.md'"
ok "the gh release URL on the second line is not copied" "grep -qxF 'gh: 2.99.0' '$T/base.md' && ! grep -q 'github.com/cli' '$T/base.md'"
ok "the report names the doctor mode, exit code and RESULT counts" "grep -q '^doctor mode: offline\$' '$T/base.md' && grep -q '^doctor exit code: 0\$' '$T/base.md' && grep -qE '^RESULT: [0-9]+ passed, [0-9]+ warnings, 0 failed\$' '$T/base.md'"
ok "the report has per-section doctor counts" "grep -qE '^- 1\\. Tools: [0-9]+ pass, [0-9]+ warn, [0-9]+ fail\$' '$T/base.md' && grep -qE '^- 2\\. Install files: [0-9]+ pass, [0-9]+ warn, [0-9]+ fail\$' '$T/base.md' && grep -qE '^- 3\\. Policy: [0-9]+ pass, [0-9]+ warn, [0-9]+ fail\$' '$T/base.md'"
ok "a non-allowlisted doctor finding is counted, not copied" "grep -qE '^- [0-9]+ other findings? in 8\\. Bot folders\$' '$T/base.md'"
ok "the report names the policy switches and limits" "grep -q '^enabled: false\$' '$T/base.md' && grep -q '^mode: hybrid\$' '$T/base.md' && grep -q '^merge.allowBotMerge: false\$' '$T/base.md' && grep -q '^limits.maxConcurrentImplementations: 1\$' '$T/base.md' && grep -q '^limits.maxHeldClaims: 10\$' '$T/base.md' && grep -q '^limits.stageTimeoutMinutes: ' '$T/base.md' && grep -q '^reconciliation.healthEveryMinutes: 60\$' '$T/base.md'"
ok "the report names limits.maxClashRounds instead of counting it as unknown" "grep -q '^limits.maxClashRounds: 10\$' '$T/base.md' && ! grep -q '^unknown policy settings:' '$T/base.md'"
ok "the report names limits.autoExtraReviewRounds: 0 instead of counting it as unknown" "grep -q '^limits.autoExtraReviewRounds: 0\$' '$T/base.md' && ! grep -q '^unknown policy settings:' '$T/base.md'"
ok "the report names limits.maxConcurrentChecks instead of counting it as unknown" "grep -q '^limits.maxConcurrentChecks: 4\$' '$T/base.md' && ! grep -q '^unknown policy settings:' '$T/base.md'"
ok "the report names limits.maxContextTokens: 200000 instead of counting it as unknown" "grep -q '^limits.maxContextTokens: 200000\$' '$T/base.md' && ! grep -q '^unknown policy settings:' '$T/base.md'"
ok "the report names the repository count and per-repository allowlisted fields only" "grep -q '^repositories: 1\$' '$T/base.md' && grep -q '^repository 1 forge: github\$' '$T/base.md' && grep -q '^repository 1 allowBotMerge: false\$' '$T/base.md' && grep -q '^repository 1 requiredCheckCount: 2\$' '$T/base.md' && grep -q '^repository 1 preMergeStatus: set\$' '$T/base.md' && grep -q '^repository 1 stages.skip: spec\$' '$T/base.md'"
ok "stages.skip is emitted with known names" "grep -q '^stages.skip: triage\$' '$T/base.md' && grep -q '^stages.skip count: 1\$' '$T/base.md'"
ok "models and ideas.models are emitted when safe" "grep -q '^models.developer: stub/model-a, stub/model-b\$' '$T/base.md' && grep -q '^ideas.models.design: stub/model-c, stub/model-d\$' '$T/base.md'"
ok "the claim table has each seeded stage with active and held counts" "grep -q '^| develop | impl | 1 | 0 |\$' '$T/base.md' && grep -q '^| qa | impl | 0 | 1 |\$' '$T/base.md' && grep -q '^| code-review | impl | 0 | 1 |\$' '$T/base.md' && grep -q '^| open-pr | impl | 0 | 1 |\$' '$T/base.md' && grep -q '^| idea-design | idea | 1 | 0 |\$' '$T/base.md'"
ok "hold kinds are counted the same way as bin/lib.sh hold_kind" "grep -q '^hold kind overlap-pr: 1\$' '$T/base.md' && grep -q '^hold kind overlap-issue: 0\$' '$T/base.md' && grep -q '^hold kind blocker: 1\$' '$T/base.md' && grep -q '^hold kind waiting-pr: 0\$' '$T/base.md' && grep -q '^hold kind waiting-issue: 0\$' '$T/base.md' && grep -q '^hold kind owner: 1\$' '$T/base.md'"
ok "recent errors show time, stage and category without raw result text" "grep -q '^log lines: 5\$' '$T/base.md' && grep -q '^error entries in window: 4\$' '$T/base.md' && grep -q '| $T4 | cleanup | removal-failed |' '$T/base.md' && grep -q '| $T1 | develop | worker-start-failed |' '$T/base.md' && grep -q '| $T2 | qa | merge-blocked |' '$T/base.md' && grep -q '| $T3 | code-review | model-failed |' '$T/base.md'"
ok "the output has no em dashes or en dashes" "! grep -q \"\$(printf '\\342\\200\\224')\" '$T/base.md' && ! grep -q \"\$(printf '\\342\\200\\223')\" '$T/base.md'"
ok "error rows are newest first" "awk '/^\\| 20/{print; exit}' '$T/base.md' | grep -qF '$T4'"

echo "--- live claims: N is not printed between the Claims table header and its rows (layout fix, PR review)"
CLAIMS_BLOCK=$(awk '/^## Claims$/{f=1;next} /^## /{f=0} f' "$T/base.md")
CLAIMS_HEADER_LINE=$(printf '%s\n' "$CLAIMS_BLOCK" | grep -n '^| --- | --- | --- | --- |$' | head -n 1 | cut -d: -f1)
CLAIMS_FIRST_ROW_LINE=$(printf '%s\n' "$CLAIMS_BLOCK" | grep -n '^| [a-z][a-z0-9-]* | \(impl\|idea\) |' | head -n 1 | cut -d: -f1)
CLAIMS_LAST_ROW_LINE=$(printf '%s\n' "$CLAIMS_BLOCK" | grep -n '^| [a-z][a-z0-9-]* | \(impl\|idea\) |' | tail -n 1 | cut -d: -f1)
CLAIMS_TOTAL_LINE=$(printf '%s\n' "$CLAIMS_BLOCK" | grep -n '^live claims: ' | head -n 1 | cut -d: -f1)
ok "the first claim row follows the table header line directly" "[ -n '$CLAIMS_HEADER_LINE' ] && [ -n '$CLAIMS_FIRST_ROW_LINE' ] && [ '$CLAIMS_FIRST_ROW_LINE' -eq \$((CLAIMS_HEADER_LINE + 1)) ]"
ok "live claims: N is printed after every claim row, never in the middle of the table" "[ -n '$CLAIMS_TOTAL_LINE' ] && [ -n '$CLAIMS_LAST_ROW_LINE' ] && [ '$CLAIMS_TOTAL_LINE' -gt '$CLAIMS_LAST_ROW_LINE' ]"

echo "--- uploads nothing"
: > "$STUB_LOG"; rm -f "$STUB_LOG.bad"
rc=0; bash "$REPORT" --sf "$SF" --out "$T/upload.md" > "$T/upload.out" 2>&1 || rc=$?
ok "report run for the upload check exits 0" "[ $rc = 0 ]"
BAD_CALLS=$(grep -vE '^(gh --version|gh auth status|orca --version)$' "$STUB_LOG")
ok "the stub log holds only version reads and auth status checks" "[ -z '$BAD_CALLS' ] && grep -q '^gh --version\$' '$STUB_LOG' && grep -q '^gh auth status\$' '$STUB_LOG' && grep -q '^orca --version\$' '$STUB_LOG'"
ok "no gh api, gh issue or orca write call was made and the .bad log is empty" "! grep -qE '^gh (api|issue)|^orca .*(start|send|create|add|set|remove|comment|worktree)' '$STUB_LOG' && [ ! -s '$STUB_LOG.bad' ]"
ok "the report says it was not uploaded" "grep -q 'not uploaded' '$T/upload.md'"

echo "--- secret refusal"
cp "$P" "$T/policy.keep"
jq '.models.developer[0]="sk-NOTAREALKEY0000000000000000"' "$P" > "$T/secret-pol.json" && mv "$T/secret-pol.json" "$P" || exit 2
mkdir -p "$T/rtmp"; : > "$T/rtmp/before"
rc=0; TMPDIR="$T/rtmp" bash "$REPORT" --sf "$SF" --out "$T/refused.md" > "$T/refused.out" 2> "$T/refused.err" || rc=$?
ok "a secret-shaped model id makes report exit 1" "[ $rc = 1 ]"
ok "the refusal names the section, never the matched text" "grep -qi 'refus' '$T/refused.err' && grep -q \"section 'Policy'\" '$T/refused.err' && ! grep -q 'sk-NOTAREALKEY' '$T/refused.err'"
ok "no output file and no draft temp file is left behind" "[ ! -e '$T/refused.md' ] && [ -z \"\$(find '$T/rtmp' -name 'factory-report.*' -print)\" ]"
mv "$T/policy.keep" "$P" || exit 2

echo "--- writes only its own file"
tree_stat "$HOME" | awk '{print $1}' | sort > "$T/home.before"
rc=0; bash "$REPORT" --sf "$SF" > "$T/default.out" 2> "$T/default.err" || rc=$?
DEFAULT_REPORT=$(sed -n '1p' "$T/default.out")
ok "the default run exits 0 and prints an absolute path under reports/" "[ $rc = 0 ] && case '$DEFAULT_REPORT' in '$SF'/reports/factory-report-*.md) true;; *) false;; esac && [ -f '$DEFAULT_REPORT' ]"
tree_stat "$HOME" | awk '{print $1}' | sort > "$T/home.after"
diff -u "$T/home.before" "$T/home.after" | grep '^+' | grep -v '^+++' | sed 's/^+//' | sort > "$T/home.added"
ok "the only new paths under HOME are the report file and the reports folder" "[ \"\$(cat '$T/home.added')\" = \"\$(printf '%s\\n' './.orca/software-factory/reports' './.orca/software-factory/reports/${DEFAULT_REPORT##*/}' | sort)\" ]"

echo "--- --out"
rc=0; bash "$REPORT" --sf "$SF" --out "$T/custom-report.md" > "$T/custom.out" 2>&1 || rc=$?
ok "--out writes to the named path and prints it" "[ $rc = 0 ] && [ -f '$T/custom-report.md' ] && grep -qxF '$T/custom-report.md' '$T/custom.out'"
BEFORE_SUM=$(shasum "$T/custom-report.md" 2>/dev/null | awk '{print $1}' || cksum "$T/custom-report.md")
rc=0; bash "$REPORT" --sf "$SF" --out "$T/custom-report.md" > "$T/custom2.out" 2> "$T/custom2.err" || rc=$?
AFTER_SUM=$(shasum "$T/custom-report.md" 2>/dev/null | awk '{print $1}' || cksum "$T/custom-report.md")
ok "--out refuses to overwrite an existing file" "[ $rc = 1 ] && grep -qi 'refus' '$T/custom2.err' && [ '$BEFORE_SUM' = '$AFTER_SUM' ]"
rc1=0; bash "$REPORT" --sf "$SF" > "$T/two1.out" 2>&1 || rc1=$?
rc2=0; bash "$REPORT" --sf "$SF" > "$T/two2.out" 2>&1 || rc2=$?
P1=$(sed -n '1p' "$T/two1.out"); P2=$(sed -n '1p' "$T/two2.out")
ok "two runs in a row write two different files" "[ $rc1 = 0 ] && [ $rc2 = 0 ] && [ -f '$P1' ] && [ -f '$P2' ] && [ '$P1' != '$P2' ]"

echo "--- degraded modes"
rc=0; bash "$REPORT" --sf "$T/no-such-sf" --out "$T/deg-nosf.md" > "$T/deg-nosf.out" 2>&1 || rc=$?
ok "no install folder: exit 0 and names the missing parts" "[ $rc = 0 ] && grep -q '^snapshot: missing\$' '$T/deg-nosf.md' && grep -q '^policy: missing\$' '$T/deg-nosf.md' && grep -q '^logs: missing\$' '$T/deg-nosf.md' && grep -q '^claims: missing\$' '$T/deg-nosf.md'"
ok "the missing install folder message from doctor is allowlisted and copied verbatim" "grep -qF 'install folder does not exist' '$T/deg-nosf.md'"
ALT="$T/alt-sf"; copy_tree "$SF" "$ALT" || exit 2
rm -rf "$ALT/snapshot"
rc=0; bash "$REPORT" --sf "$ALT" --out "$T/deg-nosnap.md" > "$T/deg-nosnap.out" 2>&1 || rc=$?
ok "install without a snapshot: exit 0 and says snapshot missing" "[ $rc = 0 ] && grep -q '^snapshot: missing\$' '$T/deg-nosnap.md' && grep -q '^installed version: missing\$' '$T/deg-nosnap.md'"
printf '%s\n' '{ not json' > "$ALT/intake-policy.json"
rc=0; bash "$REPORT" --sf "$ALT" --out "$T/deg-badpol.md" > "$T/deg-badpol.out" 2>&1 || rc=$?
ok "policy that is not valid JSON: exit 0 and says policy unreadable" "[ $rc = 0 ] && grep -q '^policy: unreadable\$' '$T/deg-badpol.md'"
rm -f "$ALT/intake-policy.json"
rc=0; bash "$REPORT" --sf "$ALT" --out "$T/deg-misspol.md" > "$T/deg-misspol.out" 2>&1 || rc=$?
ok "missing policy: exit 0 and says policy missing" "[ $rc = 0 ] && grep -q '^policy: missing\$' '$T/deg-misspol.md'"
: > "$ALT/logs/factory.jsonl"
rc=0; bash "$REPORT" --sf "$ALT" --out "$T/deg-emptylog.md" > "$T/deg-emptylog.out" 2>&1 || rc=$?
ok "empty factory log: exit 0 and says logs empty" "[ $rc = 0 ] && grep -q '^logs: empty\$' '$T/deg-emptylog.md'"
rm -f "$ALT/logs/factory.jsonl"
rc=0; bash "$REPORT" --sf "$ALT" --out "$T/deg-nolog.md" > "$T/deg-nolog.out" 2>&1 || rc=$?
ok "missing factory log: exit 0 and says logs missing" "[ $rc = 0 ] && grep -q '^logs: missing\$' '$T/deg-nolog.md'"
rm -rf "$ALT/state/claims"
rc=0; bash "$REPORT" --sf "$ALT" --out "$T/deg-noclaims.md" > "$T/deg-noclaims.out" 2>&1 || rc=$?
ok "no claims folder: exit 0 and says claims missing" "[ $rc = 0 ] && grep -q '^claims: missing\$' '$T/deg-noclaims.md'"
rc=0; STUB_NOAUTH=1 bash "$REPORT" --sf "$SF" --out "$T/deg-noauth.md" > "$T/deg-noauth.out" 2>&1 || rc=$?
ok "gh signed out: exit 0 and says signed out" "[ $rc = 0 ] && grep -q '^gh sign-in: signed out\$' '$T/deg-noauth.md'"
system_tools_without_gh "$T/nogh" || exit 2
[ -x "$T/nogh/jq" ] || ln -s "$(command -v jq)" "$T/nogh/jq"
rc=0; PATH="$T/nogh" bash "$REPORT" --sf "$SF" --out "$T/deg-nogh.md" > "$T/deg-nogh.out" 2>&1 || rc=$?
ok "gh absent from PATH: exit 0 and says gh not installed" "[ $rc = 0 ] && grep -q '^gh: not installed\$' '$T/deg-nogh.md' && grep -q '^gh sign-in: not installed\$' '$T/deg-nogh.md'"
mkdir -p "$T/noorca"
for p in /usr/bin/* /bin/*; do ln -sf "$p" "$T/noorca/" 2>/dev/null || true; done
[ /bin -ef /usr/bin ] || true
rm -f "$T/noorca/orca"
ln -sf "$T/stub/gh" "$T/noorca/gh"; ln -sf "$T/stub/docker" "$T/noorca/docker"; ln -sf "$T/stub/sw_vers" "$T/noorca/sw_vers"
[ -x "$T/noorca/jq" ] || ln -sf "$(command -v jq)" "$T/noorca/jq"
rc=0; PATH="$T/noorca" bash "$REPORT" --sf "$SF" --out "$T/deg-noorca.md" > "$T/deg-noorca.out" 2>&1 || rc=$?
ok "orca absent from PATH: exit 0 and says orca not installed" "[ $rc = 0 ] && grep -q '^orca: not installed\$' '$T/deg-noorca.md'"

echo "--- no jq hard stop"
mkdir -p "$T/nojq"
ln -sf "$(command -v bash)" "$T/nojq/bash"
ln -sf "$(command -v dirname)" "$T/nojq/dirname"
rc=0; PATH="$T/nojq" bash "$REPORT" --sf "$SF" --out "$T/nojq.md" > "$T/nojq.out" 2> "$T/nojq.err" || rc=$?
ok "missing jq: exit 1, clear message and no file" "[ $rc = 1 ] && grep -qi 'jq' '$T/nojq.err' && [ ! -e '$T/nojq.md' ]"

echo "--- placeholders and limits"
cp "$P" "$T/policy.keep"
jq '.mode="bogus" | .merge.method="bogus" | .prScreenshots="bogus" | .models.developer=["bad model!"] | .stages.skip=["triage","not-a-stage"]' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
rc=0; bash "$REPORT" --sf "$SF" --out "$T/placeholders.md" > "$T/placeholders.out" 2>&1 || rc=$?
ok "unknown vocabulary and bad model ids become neutral placeholders" "[ $rc = 0 ] && grep -q '^mode: <unknown>\$' '$T/placeholders.md' && grep -q '^merge.method: <unknown>\$' '$T/placeholders.md' && grep -q '^prScreenshots: <unknown>\$' '$T/placeholders.md' && grep -q '^models.developer: <model>\$' '$T/placeholders.md' && grep -q '^stages.skip: triage, <unknown>\$' '$T/placeholders.md'"
mv "$T/policy.keep" "$P" || exit 2
cp "$SF/logs/factory.jsonl" "$T/log.keep"
T0=$(utc_ago 30 M)
i=1; while [ $i -le 25 ]; do printf '{"time":"%s","stage":"develop","result":"worker start FAILED line %s"}\n' "$T0" "$i" >> "$SF/logs/factory.jsonl"; i=$((i+1)); done
rc=0; bash "$REPORT" --sf "$SF" --out "$T/many-errors.md" > "$T/many-errors.out" 2>&1 || rc=$?
ok "more than 20 errors are capped at 20 with the full count shown" "[ $rc = 0 ] && grep -q '^errors shown: 20\$' '$T/many-errors.md' && grep -q '^error entries in window: 29\$' '$T/many-errors.md'"
mv "$T/log.keep" "$SF/logs/factory.jsonl"

echo "--- limits and reconciliation print only known keys as numbers or booleans (F1)"
cp "$P" "$T/policy.keep-limits"
jq '.limits.note="Jane.Doe" | .limits["Acme-Corp"]=1 | .reconciliation.owner="ZZQ-77" | .limits.workerSilenceMinutes=true' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
rc=0; bash "$REPORT" --sf "$SF" --out "$T/limits.md" > "$T/limits.out" 2> "$T/limits.err" || rc=$?
ok "an unknown limits or reconciliation key is never printed by name" "[ $rc = 0 ] && ! grep -q '^limits.note' '$T/limits.md' && ! grep -q '^limits.Acme-Corp' '$T/limits.md' && ! grep -q '^reconciliation.owner' '$T/limits.md'"
ok "the made-up private values under the unknown keys never reach the report" "! grep -qF 'Jane.Doe' '$T/limits.md' && ! grep -qF 'Acme-Corp' '$T/limits.md' && ! grep -qF 'ZZQ-77' '$T/limits.md'"
ok "the unknown limits and reconciliation keys are only counted, not named" "grep -q '^unknown policy settings: 3\$' '$T/limits.md'"
ok "a known limits key already set to a free-text value prints <set>, never the text" "grep -q '^limits.hours: <set>\$' '$T/limits.md' && ! grep -qF '24/7' '$T/limits.md'"
ok "a known limits key set to a boolean is emitted as the boolean" "grep -q '^limits.workerSilenceMinutes: true\$' '$T/limits.md'"
mv "$T/policy.keep-limits" "$P" || exit 2

echo "--- model roles outside the known vocabulary are not printed by name (F1)"
cp "$P" "$T/policy.keep-role"
jq '.models["Secret-Role"]=["stub/model-x"] | .ideas.models["secret-idea-role"]=["stub/model-y"]' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
rc=0; bash "$REPORT" --sf "$SF" --out "$T/roles.md" > "$T/roles.out" 2> "$T/roles.err" || rc=$?
ok "an unknown model role key is never printed by name" "[ $rc = 0 ] && ! grep -q '^models.Secret-Role' '$T/roles.md' && ! grep -q '^ideas.models.secret-idea-role' '$T/roles.md' && ! grep -qF 'stub/model-x' '$T/roles.md' && ! grep -qF 'stub/model-y' '$T/roles.md'"
ok "known model roles still print normally" "grep -q '^models.developer: stub/model-a, stub/model-b\$' '$T/roles.md'"
ok "the unknown model roles are only counted" "grep -q '^unknown policy settings: 2\$' '$T/roles.md'"
mv "$T/policy.keep-role" "$P" || exit 2

echo "--- a legacy flat claim is ignored once its owning repository has its own scoped claim (PR review)"
git_init_fast "$T/mixed-co" || exit 2
git -C "$T/mixed-co" -c user.email=factory@example.com -c user.name="Software Factory" commit -q --allow-empty -m init
git init -q --bare -b main "$T/mixed-origin.git" || exit 2
git -C "$T/mixed-co" remote add origin "$T/mixed-origin.git" || exit 2
git -C "$T/mixed-co" push -q origin main || exit 2
MIXED_SF="$T/mixed-sf"
rc=0; env SF_TARGET="$MIXED_SF" PROJECT_NAME="Mixed Project A" GITHUB_REPO=acme/mixed-repo-a TEAM=MXA \
  LINEAR_WORKSPACE=mixed-ws CHECKOUT_PATH="$T/mixed-co" CHECKS_RE='^(build|test)' \
  bash "$D/setup/init.sh" </dev/null > "$T/mixed-install.log" 2>&1 || rc=$?
ok "a second, isolated install for the mixed legacy/scoped claim set exits 0" "[ $rc = 0 ]"
jq '.repositories["Mixed Project B"] = {"github":"acme/mixed-repo-b"}' "$MIXED_SF/intake-policy.json" > "$T/mixed-pol.tmp" \
  && mv "$T/mixed-pol.tmp" "$MIXED_SF/intake-policy.json" || exit 2
mk_legacy() { # KEY REPO STAGE KIND [EXTRA_JSON]
  mkdir -p "$MIXED_SF/state/claims/$1" || exit 2
  printf '{"issue":"%s","repo":"%s","stage":"%s","kind":"%s"%s}\n' "$1" "$2" "$3" "$4" "${5:+,$5}" \
    > "$MIXED_SF/state/claims/$1/state.json"
}
mk_scoped() { # SLUG KEY REPO STAGE KIND [EXTRA_JSON]
  mkdir -p "$MIXED_SF/state/claims/$1/$2" || exit 2
  printf '{"issue":"%s","repo":"%s","stage":"%s","kind":"%s"%s}\n' "$2" "$3" "$4" "$5" "${6:+,$6}" \
    > "$MIXED_SF/state/claims/$1/$2/state.json"
}
mk_legacy MIX-1 acme/mixed-repo-a develop impl
mk_legacy MIX-2 acme/mixed-repo-a spec impl '"onHold":true,"blockerIssue":"MIX-98"'
mk_scoped mixed-repo-a MIX-2 acme/mixed-repo-a "done" impl
mk_scoped mixed-repo-a MIX-3 acme/mixed-repo-a qa impl
mk_scoped mixed-repo-b MIX-3 acme/mixed-repo-b qa impl
mk_legacy MIX-4 acme/mixed-repo-b code-review impl '"onHold":true,"blockerIssue":"MIX-99"'
rc=0; bash "$REPORT" --sf "$MIXED_SF" --out "$T/mixed.md" > "$T/mixed.out" 2> "$T/mixed.err" || rc=$?
ok "the mixed legacy/scoped set reports exit 0" "[ $rc = 0 ]"
ok "a legacy claim alone is still counted" "grep -q '^| develop | impl | 1 | 0 |\$' '$T/mixed.md'"
ok "a legacy held claim next to its repository's own scoped done claim gives no live and no held claim" "! grep -q '| spec |' '$T/mixed.md' && ! grep -qF 'MIX-98' '$T/mixed.md'"
ok "the same key scoped under two different repositories counts twice" "grep -q '^| qa | impl | 2 | 0 |\$' '$T/mixed.md'"
ok "a legacy claim owned by the second repository is still counted, held, as blocker" "grep -q '^| code-review | impl | 0 | 1 |\$' '$T/mixed.md' && grep -q '^hold kind blocker: 1\$' '$T/mixed.md'"
ok "the report's claim totals match the counted rows (4 live, 1 held)" "grep -q '^live claims: 4\$' '$T/mixed.md'"
rc=0; CLAIMCTL_SUM=$(FACTORY_SF="$MIXED_SF" "$MIXED_SF/bin/claimctl.sh" active --summary 2> "$T/mixed-claimctl.err") || rc=$?
ok "bin/claimctl.sh active --summary runs across both repositories" "[ $rc = 0 ]"
ok "the report's totals equal bin/claimctl.sh active --summary for the same mixed set" "[ \"$CLAIMCTL_SUM\" = '3 active, 1 held' ]"
unset -f mk_legacy mk_scoped

echo "--- a custom key or role named after a private project name is never printed, even when that name is also in linear.projects (F1)"
cp "$P" "$T/policy.keep-projectword"
jq '.linear.projects=["Made-Up-Secret-Project"]
  | .limits["Made-Up-Secret-Project"]=1
  | .reconciliation["Made-Up-Secret-Project"]=1
  | .models["Made-Up-Secret-Project"]=["stub/model-x"]
  | .ideas.models["Made-Up-Secret-Project"]=["stub/model-y"]' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
rc=0; bash "$REPORT" --sf "$SF" --out "$T/projectword.md" > "$T/projectword.out" 2> "$T/projectword.err" || rc=$?
ok "a custom limits, reconciliation, models or ideas.models key named after a project also in linear.projects does not refuse" "[ $rc = 0 ] && [ -f '$T/projectword.md' ]"
ok "none of those custom keys is printed by name, even though the name is also a private linear.projects value" "! grep -qF 'Made-Up-Secret-Project' '$T/projectword.md'"
ok "the four custom settings are only counted as unknown" "grep -q '^unknown policy settings: 4\$' '$T/projectword.md'"
mv "$T/policy.keep-projectword" "$P" || exit 2

echo "--- an unrecognised log stage is shown as other, never by name (F2)"
cp "$SF/logs/factory.jsonl" "$T/log.keep-stage"
TBAD=$(utc_ago 3 M)
printf '{"time":"%s","stage":"ZZQ-77","result":"worker start FAILED"}\n' "$TBAD" > "$SF/logs/factory.jsonl"
printf '{"time":"%s","stage":"JaneDoe","result":"model stub/model-a failed to start"}\n' "$TBAD" >> "$SF/logs/factory.jsonl"
rc=0; bash "$REPORT" --sf "$SF" --out "$T/badstage.md" > "$T/badstage.out" 2> "$T/badstage.err" || rc=$?
ok "a made-up stage outside the known vocabulary is reported as other, never by its own name" "[ $rc = 0 ] && grep -q '| other | worker-start-failed |' '$T/badstage.md' && grep -q '| other | model-failed |' '$T/badstage.md' && ! grep -q 'ZZQ-77' '$T/badstage.md' && ! grep -q 'JaneDoe' '$T/badstage.md'"
mv "$T/log.keep-stage" "$SF/logs/factory.jsonl" || exit 2

echo "--- only a real UTC timestamp is printed in the error table (F2)"
cp "$SF/logs/factory.jsonl" "$T/log.keep-time"
printf '{"time":"made-up-timestamp","stage":"develop","result":"worker start FAILED"}\n' > "$SF/logs/factory.jsonl"
rc=0; bash "$REPORT" --sf "$SF" --out "$T/badtime.md" > "$T/badtime.out" 2> "$T/badtime.err" || rc=$?
ok "a result with a made-up time value is shown with an unknown time, never the made-up text" "[ $rc = 0 ] && grep -q '^| <unknown> | develop | worker-start-failed |\$' '$T/badtime.md' && ! grep -q 'made-up-timestamp' '$T/badtime.md'"
mv "$T/log.keep-time" "$SF/logs/factory.jsonl" || exit 2

echo "--- model ids are compared to a private value as whole parts, not substrings (F4)"
cp "$P" "$T/policy.keep-modelword"
jq '.linear.projects=["claude"] | .models.developer=["anthropic/claude-sonnet-5","openai/gpt-5"]' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
rc=0; bash "$REPORT" --sf "$SF" --out "$T/modelword.md" > "$T/modelword.out" 2> "$T/modelword.err" || rc=$?
ok "a project named like a known provider or model family does not refuse the report" "[ $rc = 0 ] && [ -f '$T/modelword.md' ] && grep -q '^models.developer: anthropic/claude-sonnet-5, openai/gpt-5\$' '$T/modelword.md'"
mv "$T/policy.keep-modelword" "$P" || exit 2
cp "$P" "$T/policy.keep-modelpart"
jq '.models.developer=["custom/ZZQ-anything"]' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
rc=0; bash "$REPORT" --sf "$SF" --out "$T/modelpart.md" > "$T/modelpart.out" 2> "$T/modelpart.err" || rc=$?
ok "a private team key that is a whole part of an unknown model id is still refused" "[ $rc = 1 ] && grep -qi 'private value' '$T/modelpart.err' && [ ! -e '$T/modelpart.md' ]"
mv "$T/policy.keep-modelpart" "$P" || exit 2

echo "--- a private value that itself contains / - . _ : is matched as a whole run in a model id, literally and case-insensitively, never as a substring or a pattern (F4 continued)"
cp "$P" "$T/policy.keep-modelcompound"

jq '.linear.projects=["acme-store"] | .models.developer=["acme-store/large-1"]' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
rc=0; bash "$REPORT" --sf "$SF" --out "$T/modelcompound-start.md" > "$T/modelcompound-start.out" 2> "$T/modelcompound-start.err" || rc=$?
ok "a compound private value at the start of a model id is refused" "[ $rc = 1 ] && grep -qi 'private value' '$T/modelcompound-start.err' && [ ! -e '$T/modelcompound-start.md' ] && ! grep -qF 'acme-store' '$T/modelcompound-start.err'"

jq '.linear.projects=["team-beta"] | .models.developer=["x/team-beta-v2"]' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
rc=0; bash "$REPORT" --sf "$SF" --out "$T/modelcompound-mid.md" > "$T/modelcompound-mid.out" 2> "$T/modelcompound-mid.err" || rc=$?
ok "a compound private value in the middle of a model id is refused" "[ $rc = 1 ] && grep -qi 'private value' '$T/modelcompound-mid.err' && [ ! -e '$T/modelcompound-mid.md' ] && ! grep -qF 'team-beta' '$T/modelcompound-mid.err'"

jq '.linear.projects=["store-nine"] | .models.developer=["custom/foo-store-nine"]' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
rc=0; bash "$REPORT" --sf "$SF" --out "$T/modelcompound-end.md" > "$T/modelcompound-end.out" 2> "$T/modelcompound-end.err" || rc=$?
ok "a compound private value at the end of a model id is refused" "[ $rc = 1 ] && grep -qi 'private value' '$T/modelcompound-end.err' && [ ! -e '$T/modelcompound-end.md' ] && ! grep -qF 'store-nine' '$T/modelcompound-end.err'"

jq '.linear.projects=["Acme-Store"] | .models.developer=["acme-store/foo"]' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
rc=0; bash "$REPORT" --sf "$SF" --out "$T/modelcompound-case.md" > "$T/modelcompound-case.out" 2> "$T/modelcompound-case.err" || rc=$?
ok "a private value matches a model id run regardless of letter case" "[ $rc = 1 ] && grep -qi 'private value' '$T/modelcompound-case.err' && [ ! -e '$T/modelcompound-case.md' ] && ! grep -qF 'Acme-Store' '$T/modelcompound-case.err'"

jq '.linear.projects=["lab.one"] | .models.developer=["lab.one/alpha"]' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
rc=0; bash "$REPORT" --sf "$SF" --out "$T/modeldot-hit.md" > "$T/modeldot-hit.out" 2> "$T/modeldot-hit.err" || rc=$?
ok "a private value with a literal dot is refused when the model id holds that same literal text" "[ $rc = 1 ] && [ ! -e '$T/modeldot-hit.md' ]"

jq '.linear.projects=["lab.one"] | .models.developer=["labXone/alpha"]' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
rc=0; bash "$REPORT" --sf "$SF" --out "$T/modeldot-miss.md" > "$T/modeldot-miss.out" 2> "$T/modeldot-miss.err" || rc=$?
ok "a literal dot in a private value does not match a different character in a model id" "[ $rc = 0 ] && [ -f '$T/modeldot-miss.md' ]"

jq '.linear.projects=["lab*01"] | .models.developer=["stub/model-a"]' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
rc=0; bash "$REPORT" --sf "$SF" --out "$T/modelstar.md" > "$T/modelstar.out" 2> "$T/modelstar.err" || rc=$?
ok "a private value holding an asterisk is compared literally, never as a pattern, and does not falsely refuse" "[ $rc = 0 ] && [ -f '$T/modelstar.md' ]"

jq '.linear.projects=["lab[1]"] | .models.developer=["stub/model-a"]' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
rc=0; bash "$REPORT" --sf "$SF" --out "$T/modelbracket.md" > "$T/modelbracket.out" 2> "$T/modelbracket.err" || rc=$?
ok "a private value holding a bracket is compared literally, never as a pattern, and does not falsely refuse" "[ $rc = 0 ] && [ -f '$T/modelbracket.md' ]"

jq '.linear.projects=["acme"] | .models.developer=["acmelarge/foo"]' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
rc=0; bash "$REPORT" --sf "$SF" --out "$T/modelpartword.md" > "$T/modelpartword.out" 2> "$T/modelpartword.err" || rc=$?
ok "a private value that is only part of a word in a model id is not refused" "[ $rc = 0 ] && [ -f '$T/modelpartword.md' ]"

jq '.linear.projects=["claude-opus"] | .models.developer=["provider/claude-opus-2"]' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
rc=0; bash "$REPORT" --sf "$SF" --out "$T/modelcompoundknown.md" > "$T/modelcompoundknown.out" 2> "$T/modelcompoundknown.err" || rc=$?
ok "a compound of known model words does not refuse" "[ $rc = 0 ] && [ -f '$T/modelcompoundknown.md' ]"

mv "$T/policy.keep-modelcompound" "$P" || exit 2

echo "--- doctor allowlist stays in step with setup/doctor.sh"
awk '/^DOCTOR_STATIC_MESSAGES=\(/{f=1;next} f&&/^\)/{exit} f' "$REPORT" | sed -nE 's/^  "(.*)"$/\1/p' > "$T/allowlist"
ok "the allowlist is non-empty" "[ -s '$T/allowlist' ]"
MISSING_MSG=""
while IFS= read -r m; do
  [ -n "$m" ] || continue
  grep -Fq -- "$m" "$D/setup/doctor.sh" || MISSING_MSG="$MISSING_MSG [$m]"
done < "$T/allowlist"
ok "every allowlisted doctor message appears literally in setup/doctor.sh" "[ -z '$MISSING_MSG' ]"

echo "--- linear sign-in is reported next to gh sign-in, read only, offline by default (F5)"
cp "$T/stub/orca" "$T/stub/orca.offline-keep"
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1" in
  --version) echo "orca version 0.9.1"; exit 0;;
esac
case "$1 $2" in
  "linear list-issues") [ "${STUB_LINEAR_FAIL:-0}" = 1 ] && exit 1; echo '{"result":{"issues":[]}}'; exit 0;;
esac
echo "UNEXPECTED orca $*" >> "$STUB_LOG.bad"; exit 99
EOF
chmod +x "$T/stub/orca"
rc=0; bash "$REPORT" --sf "$SF" --online --out "$T/online-in.md" > "$T/online-in.out" 2> "$T/online-in.err" || rc=$?
ok "online with Linear reachable: signed in is reported right after gh sign-in" "[ $rc = 0 ] && grep -A1 '^gh sign-in: ' '$T/online-in.md' | grep -qx 'linear sign-in: signed in'"
rc=0; STUB_LINEAR_FAIL=1 bash "$REPORT" --sf "$SF" --online --out "$T/online-out.md" > "$T/online-out.out" 2> "$T/online-out.err" || rc=$?
ok "online with Linear unreachable: signed out is reported" "[ $rc = 0 ] && grep -qx 'linear sign-in: signed out' '$T/online-out.md'"
ok "the online Linear line never names the team, project or workspace" "! grep -qF 'ZZQ' '$T/online-in.md' && ! grep -qF 'Secret Project Alpha' '$T/online-in.md' && ! grep -qF 'privco-internal-ws' '$T/online-in.md'"
rc=0; bash "$REPORT" --sf "$SF" --out "$T/offline-default.md" > "$T/offline-default.out" 2> "$T/offline-default.err" || rc=$?
ok "offline (the default, no --online): linear sign-in is not checked" "[ $rc = 0 ] && grep -qx 'linear sign-in: not checked' '$T/offline-default.md'"
mv "$T/stub/orca.offline-keep" "$T/stub/orca"

echo "--- fixed text in the report does not cause a false refusal"
cp "$P" "$T/policy.keep-fixed"
jq '
  .repositories["Orca Software Factory"] = .repositories["Secret Project Alpha"]
  | del(.repositories["Secret Project Alpha"])
  | .repositories["Policy"] = .repositories["Orca Software Factory"]
  | .linear.projects = ["Orca Software Factory","Policy"]
  | .linear.teams = ["QA"]
' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
mkdir -p "$T/idstub"
printf '#!/bin/bash\necho qa\n' > "$T/idstub/id"
chmod +x "$T/idstub/id"
rc=0; PATH="$T/idstub:$PATH" bash "$REPORT" --sf "$SF" --out "$T/fixedwords.md" > "$T/fixedwords.out" 2> "$T/fixedwords.err" || rc=$?
ok "a project named Orca Software Factory or Policy, a team QA and a user named like a stage do not refuse" "[ $rc = 0 ] && [ -f '$T/fixedwords.md' ] && grep -qx '# Orca Software Factory report' '$T/fixedwords.md' && grep -q '^## Policy\$' '$T/fixedwords.md' && grep -q '^repositories: 2\$' '$T/fixedwords.md' && grep -q '^| qa | impl | 0 | 1 |\$' '$T/fixedwords.md'"
mv "$T/policy.keep-fixed" "$P" || exit 2
cp "$P" "$T/policy.keep-leak"
jq '.models.developer=["privco-internal-ws"]' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
rc=0; bash "$REPORT" --sf "$SF" --out "$T/privrefused.md" > "$T/privrefused.out" 2> "$T/privrefused.err" || rc=$?
ok "a private install value that reaches a variable field is still refused" "[ $rc = 1 ] && grep -qi 'private value' '$T/privrefused.err' && [ ! -e '$T/privrefused.md' ]"
mv "$T/policy.keep-leak" "$P" || exit 2

echo "--- claim stages written by the scripts are known"
ST_LIST=$(
  {
    grep -rhoE 'set-stage "\$[A-Za-z0-9_]+" ("[a-z][a-z0-9-]*"|[a-z][a-z0-9-]*)' "$D/bin" "$D/prechecks" 2>/dev/null | sed -E 's/.* //; s/"//g'
    grep -rhoE '\.stage[[:space:]]*=[[:space:]]*"[a-z][a-z0-9-]*"|stage[[:space:]]*:[[:space:]]*"[a-z][a-z0-9-]*"' "$D/bin" "$D/prechecks" 2>/dev/null | sed -E 's/.*"([^"]+)"$/\1/'
    sed -n 's/^ \([a-z][a-z0-9-]*\)).*/\1/p' "$D/bin/stage.sh" 2>/dev/null
    grep -q 'design|criteria' "$D/bin/idea-run.sh" 2>/dev/null && printf '%s\n' idea-design idea-criteria
  } | grep -vE '^(done|released|end)$' | sort -u
)
ST_SF="$T/stage-sf"; mkdir -p "$ST_SF/logs"
cp "$P" "$ST_SF/intake-policy.json" || exit 2
i=0
while IFS= read -r st; do
  [ -n "$st" ] || continue
  i=$((i+1))
  mkdir -p "$ST_SF/state/claims/stages/ZZQ-$i"
  printf '{"issue":"ZZQ-%s","stage":"%s","kind":"impl"}\n' "$i" "$st" > "$ST_SF/state/claims/stages/ZZQ-$i/state.json"
done <<< "$ST_LIST"
rc=0; bash "$REPORT" --sf "$ST_SF" --out "$T/stages.md" > "$T/stages.out" 2> "$T/stages.err" || rc=$?
MISSING_STAGES=""
while IFS= read -r st; do
  [ -n "$st" ] || continue
  case "$st" in idea-*) kind=idea;; *) kind=impl;; esac
  grep -q "^| $st | $kind | 1 | 0 |\$" "$T/stages.md" || MISSING_STAGES="$MISSING_STAGES $st"
done <<< "$ST_LIST"
ok "every stage the scripts write is counted under its name, not other" "[ $rc = 0 ] && [ -n '$ST_LIST' ] && [ -z '$MISSING_STAGES' ] && ! grep -q '^| other |' '$T/stages.md'"

echo "--- normal successful lines are not error entries"
cp "$SF/logs/factory.jsonl" "$T/log.keep-normal"
T5=$(utc_ago 2 M)
{
  printf '{"time":"%s","stage":"review","result":"bot review requested from Code Reviewer: message msg_x chat unknown head abc1234"}\n' "$T5"
  printf '{"time":"%s","stage":"develop","result":"worker started stub/model-a dispatch abc123"}\n' "$T5"
  printf '{"time":"%s","stage":"open-pr","result":"PR opened https://example.org/pr/1"}\n' "$T5"
  printf '{"time":"%s","stage":"remediate","result":"removed factory-added needs-human label from ZZQ-11 for PR 1"}\n' "$T5"
  printf '{"time":"%s","stage":"merge","result":"PR 1 squash merged abc123 (mode auto)"}\n' "$T5"
  printf '{"time":"%s","stage":"review","result":"worker review verdict APPROVED (model stub/model-a, head abc1234) posted on PR 1"}\n' "$T5"
} > "$SF/logs/factory.jsonl"
printf '{"time":"%s","stage":"recover","result":"stage review worker start result unknown (attempt 1); leaving the claim active for the next sweep"}\n' "$T5" >> "$SF/logs/factory.jsonl"
rc=0; bash "$REPORT" --sf "$SF" --out "$T/normal-lines.md" > "$T/normal-lines.out" 2> "$T/normal-lines.err" || rc=$?
ok "ordinary success results, including chat unknown, are not listed as errors while a real unknown result is" "[ $rc = 0 ] && grep -q '^log lines: 7\$' '$T/normal-lines.md' && grep -q '^error entries in window: 1\$' '$T/normal-lines.md' && grep -q '^errors shown: 1\$' '$T/normal-lines.md' && grep -q '| recover | worker-start-failed |' '$T/normal-lines.md' && ! grep -q '| review |' '$T/normal-lines.md'"
mv "$T/log.keep-normal" "$SF/logs/factory.jsonl" || exit 2

echo "--- ordinary results with error words are not counted while real failures are"
cp "$SF/logs/factory.jsonl" "$T/log.keep-ordinary"
ord_lines=(
  "intake|skip: blocked by ZZQ-1 (Todo)"
  "intake|skip: blocked by ZZQ-2 (In Progress)"
  "intake|Intake sweep: 2 active, 1 held at start; limit 5; all 2 bin/projects.sh names visited. Claimed ZZQ-3; ZZQ-1 blocked by ZZQ-2 (Todo); no failures."
  "health_sweep|Health sweep: 0 active, 1 held (ZZQ-1 parked on owner decision), limit 5; cleanup held 0, failed 0, blocked 0."
  "|owner-only topics matched; claim released needs-human; blocked until the owner replies"
  "cleanup|cleanup: removed 2 workspace(s), 1 scoring folder(s), held 1, failed 0"
  "score|score failure reported for PR 12"
  "idea-post|project plan skipped: missing or invalid"
  "remediate|PR 12 carries an owner needs-human label, leaving the pending factory label removal in place"
  "remediate|removed factory-added needs-human label from ZZQ-11 while restarting PR 12"
  "remediate|cleared pending ticket factory label removal for ZZQ-11; the owner ask keeps the ticket needs-human label"
  "idea-design|claim busy: install is running or another worker start is in progress"
  "develop|claim busy"
  "remediate|skip: capacity lock busy for PR 12"
  "clear-approval|restored merge-approved on PR 12 after an earlier failed add"
  "merge|waiting for reviews: could not read checks for head abcd1234 within 20 minutes"
  "watchdog|review wait window passed, rerunning merge for PR 12 (park on timeout, no release)"
  "watchdog|rechecking automated reviews, rerunning merge for PR 12 (deadline 1700000000 pinned on the claim)"
  "review|late bot reply ignored: invalid reply while fallback worker ctx_1 is still live: no verdict"
  "fix|fix worker started for PR 12 (round 1 of 2): merge.sh exited NEEDS HUMAN, preMergeStatus tests timed out"
  "triage|TRIAGE: PROCEED. Request error handling and timeout behavior are testable with local checks."
  "review|bot review APPROVED for head abcd123 (claude/model posted on PR 12, 1 non-blocking finding; macOS timeout raised)"
  "handback|resumed: handed back by the owner (needs-human removed), attempts reset to 0"
  "fix|fix worker fix-12 finished"
  "fix|fix worker fix-13 finished cleanly"
  "fix|fix worker started for PR 13: blocker 1 unresolved review thread(s), round 2 of 3"
  "fix|fix worker started for PR 14: blocker a conflict with the base branch, round 1 of 10, clash round, limit limits.maxClashRounds"
  "watchdog|rechecking automated reviews, rerunning merge for PR 14 (deadline 1700000000 pinned on the claim)"
)
fail_lines=(
  "merge|merge blocked: changes requested by owner"
  "develop|worker start FAILED"
  "qa|NEEDS HUMAN: merge did not complete: conflicts"
  "code-review|model stub/model-b failed to start: no provider"
  "cleanup|REMOVAL FAILED: workspace still exists after removal"
  "recover|stage review worker start result unknown (attempt 1); leaving the claim active for the next sweep"
  "remediate|could not restore the released stage after a failed fix start: claim lock busy"
  "architect|recorded answers unreadable: heldAnswer is not a string"
  "watchdog|released with needs-human: stage qa made no progress for 50 minutes (limit 45)"
  "review|STOP: ZZQ-11 is at the review round limit, no review requested (question: /tmp/q.md)"
  "review|worker start timed out waiting for model stub/model-a"
  "cleanup|cleanup: removed 2 workspace(s), 1 scoring folder(s), held 0, failed 1"
  "fix|fix worker fix-14 finished FAILED: push rejected"
  "fix|fix worker started for PR 15 failed to push"
  "watchdog|rechecking automated reviews, rerunning merge for PR 15 failed: merge blocked"
  "install|upgrade FAILED"
  "policy|limits invalid"
  "|worker start FAILED"
)
: > "$SF/logs/factory.jsonl"
i=0
while IFS= read -r row; do
  [ -n "$row" ] || continue
  i=$((i+1))
  st="${row%%|*}"; res="${row#*|}"
  ts=$(printf '2026-12-25T00:00:%02dZ' "$i")
  if [ -n "$st" ]; then
    printf '{"time":"%s","stage":"%s","result":"%s"}\n' "$ts" "$st" "$res" >> "$SF/logs/factory.jsonl"
  else
    printf '{"time":"%s","result":"%s"}\n' "$ts" "$res" >> "$SF/logs/factory.jsonl"
  fi
done < <(printf '%s\n' "${ord_lines[@]}")
ORD_COUNT=$i
i=0
while IFS= read -r row; do
  [ -n "$row" ] || continue
  i=$((i+1))
  st="${row%%|*}"; res="${row#*|}"
  ts=$(printf '2026-12-25T00:00:%02dZ' $((30 + i)))
  printf '{"time":"%s","stage":"%s","result":"%s"}\n' "$ts" "$st" "$res" >> "$SF/logs/factory.jsonl"
done < <(printf '%s\n' "${fail_lines[@]}")
FAIL_COUNT=$i
rc=0; bash "$REPORT" --sf "$SF" --out "$T/ordinary.md" > "$T/ordinary.out" 2> "$T/ordinary.err" || rc=$?
ok "ordinary results with error words are not error entries" "[ $rc = 0 ] && grep -q '^log lines: $((ORD_COUNT + FAIL_COUNT))\$' '$T/ordinary.md' && grep -q '^error entries in window: $FAIL_COUNT\$' '$T/ordinary.md' && grep -q '^errors shown: $FAIL_COUNT\$' '$T/ordinary.md'"
ORD_LEAK=""
i=0
while [ $i -lt "$ORD_COUNT" ]; do
  i=$((i+1))
  ts=$(printf '2026-12-25T00:00:%02dZ' "$i")
  grep -q "^| $ts |" "$T/ordinary.md" && ORD_LEAK="$ORD_LEAK $ts"
done
ok "no ordinary result appears in the error table" "[ -z '$ORD_LEAK' ]"
ok "planned skips, both sweep summaries, cleanup summary and score report mention do not count" "! grep -q '^| 2026-12-25T00:00:01Z |' '$T/ordinary.md' && ! grep -q '^| 2026-12-25T00:00:02Z |' '$T/ordinary.md' && ! grep -q '^| 2026-12-25T00:00:03Z |' '$T/ordinary.md' && ! grep -q '^| 2026-12-25T00:00:04Z |' '$T/ordinary.md' && ! grep -q '^| 2026-12-25T00:00:05Z |' '$T/ordinary.md' && ! grep -q '^| 2026-12-25T00:00:06Z |' '$T/ordinary.md' && ! grep -q '^| 2026-12-25T00:00:07Z |' '$T/ordinary.md'"
ok "real failures are still counted with their categories" "grep -q '^| 2026-12-25T00:00:31Z | merge | merge-blocked |\$' '$T/ordinary.md' && grep -q '^| 2026-12-25T00:00:32Z | develop | worker-start-failed |\$' '$T/ordinary.md' && grep -q '^| 2026-12-25T00:00:33Z | qa | merge-blocked |\$' '$T/ordinary.md' && grep -q '^| 2026-12-25T00:00:34Z | code-review | model-failed |\$' '$T/ordinary.md' && grep -q '^| 2026-12-25T00:00:35Z | cleanup | removal-failed |\$' '$T/ordinary.md' && grep -q '^| 2026-12-25T00:00:36Z | recover | worker-start-failed |\$' '$T/ordinary.md' && grep -q '^| 2026-12-25T00:00:37Z | remediate | claim-busy |\$' '$T/ordinary.md' && grep -q '^| 2026-12-25T00:00:38Z | architect | unreadable-state |\$' '$T/ordinary.md' && grep -q '^| 2026-12-25T00:00:39Z | watchdog | needs-human |\$' '$T/ordinary.md' && grep -q '^| 2026-12-25T00:00:40Z | review | stop |\$' '$T/ordinary.md' && grep -q '^| 2026-12-25T00:00:41Z | review | stage-timeout |\$' '$T/ordinary.md'"
ok "real failures are listed newest first" "awk '/^\\| 2026-12-25T00:00:/{print; exit}' '$T/ordinary.md' | grep -qF '2026-12-25T00:00:48Z'"
ok "cleanup summary with failed 0 is ordinary while failed 1 or higher is removal-failed" "! grep -q '^| 2026-12-25T00:00:06Z |' '$T/ordinary.md' && grep -q '^| 2026-12-25T00:00:42Z | cleanup | removal-failed |\$' '$T/ordinary.md'"
ok "a finished fix worker with a failed result, a failed start and a failed recheck are counted" "grep -q '^| 2026-12-25T00:00:43Z | fix | other |\$' '$T/ordinary.md' && grep -q '^| 2026-12-25T00:00:44Z | fix | worker-start-failed |\$' '$T/ordinary.md' && grep -q '^| 2026-12-25T00:00:45Z | watchdog | merge-blocked |\$' '$T/ordinary.md'"
ok "a real failure under stage install, policy or with no stage at all is still listed and counted (F3)" "grep -q '^| 2026-12-25T00:00:46Z | other | other |\$' '$T/ordinary.md' && grep -q '^| 2026-12-25T00:00:47Z | other | unreadable-state |\$' '$T/ordinary.md' && grep -q '^| 2026-12-25T00:00:48Z | other | worker-start-failed |\$' '$T/ordinary.md'"
mv "$T/log.keep-ordinary" "$SF/logs/factory.jsonl" || exit 2

echo "--- unset settings"
cp "$P" "$T/policy.keep-unset"
jq 'del(.mode) | del(.merge.method) | del(.prScreenshots) | del(.merge.allowBotMerge) | .prComments.noEmDashes="bogus"' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
rc=0; bash "$REPORT" --sf "$SF" --out "$T/unset.md" > "$T/unset.out" 2> "$T/unset.err" || rc=$?
ok "an absent policy setting is shown as unset while an unrecognised value stays unknown" "[ $rc = 0 ] && grep -q '^mode: unset\$' '$T/unset.md' && grep -q '^merge.method: unset\$' '$T/unset.md' && grep -q '^prScreenshots: unset\$' '$T/unset.md' && grep -q '^merge.allowBotMerge: unset\$' '$T/unset.md' && grep -q '^prComments.noEmDashes: <unknown>\$' '$T/unset.md'"
mv "$T/policy.keep-unset" "$P" || exit 2

echo "--- the last write step never overwrites a file that exists when it writes (review: TOCTOU on mv)"
cat > "$T/stub/date" <<'EOF'
#!/bin/bash
if [ "$1" = -u ] && [ "$2" = "+%Y%m%d-%H%M%SZ" ]; then echo "20261225-000000Z"; exit 0; fi
command -p date "$@"
EOF
chmod +x "$T/stub/date"
mkdir -p "$SF/reports"
rm -f "$SF/reports/factory-report-20261225-000000Z.md" "$SF/reports/factory-report-20261225-000000Z-2.md"
printf 'SENTINEL-DO-NOT-OVERWRITE\n' > "$SF/reports/factory-report-20261225-000000Z.md"
rc=0; bash "$REPORT" --sf "$SF" > "$T/race-default.out" 2> "$T/race-default.err" || rc=$?
RACE_PATH=$(sed -n '1p' "$T/race-default.out")
ok "default path: a name that already exists when the file is written is not overwritten, and a free name is used instead" \
  "[ $rc = 0 ] && [ -f '$RACE_PATH' ] && [ '$RACE_PATH' != '$SF/reports/factory-report-20261225-000000Z.md' ] && grep -qxF SENTINEL-DO-NOT-OVERWRITE '$SF/reports/factory-report-20261225-000000Z.md'"
ok "no temporary report file is left behind after the collision" "[ -z \"\$(find '$SF/reports' -maxdepth 1 -name '.factory-report.*' -print)\" ]"
rm -f "$SF/reports/factory-report-20261225-000000Z.md" "$RACE_PATH"
printf 'SENTINEL-DO-NOT-OVERWRITE\n' > "$T/race-out.md"
rc=0; bash "$REPORT" --sf "$SF" --out "$T/race-out.md" > "$T/race-out.out" 2> "$T/race-out.err" || rc=$?
ok "--out: refuses to overwrite a file that exists when it writes" "[ $rc = 1 ] && grep -qi 'refus' '$T/race-out.err' && grep -qxF SENTINEL-DO-NOT-OVERWRITE '$T/race-out.md'"
ok "no temporary report file is left behind after --out refuses" "[ -z \"\$(find '$T' -maxdepth 1 -name '.factory-report.*' -print)\" ]"
rm -f "$T/race-out.md" "$T/stub/date"

echo "--- a claim field of the wrong JSON type never aborts the whole claims aggregation (PR review, reproduces on 9a9bba0 with {\"stage\":42})"
WT_SF="$T/wrongtype-sf"; mkdir -p "$WT_SF/logs"
mkclaim_raw() { mkdir -p "$WT_SF/state/claims/wt/$1" || exit 2; printf '%s\n' "$2" > "$WT_SF/state/claims/wt/$1/state.json"; }
mkclaim_raw WT-stage-num          '{"stage":42,"kind":"impl"}'
mkclaim_raw WT-stage-null         '{"stage":null,"kind":"impl"}'
mkclaim_raw WT-stage-list         '{"stage":["develop"],"kind":"impl"}'
mkclaim_raw WT-stage-obj          '{"stage":{"a":1},"kind":"impl"}'
mkclaim_raw WT-stage-bool         '{"stage":true,"kind":"impl"}'
mkclaim_raw WT-kind-num           '{"stage":"develop","kind":42}'
mkclaim_raw WT-kind-null          '{"stage":"develop","kind":null}'
mkclaim_raw WT-onhold-list        '{"stage":"develop","kind":"impl","onHold":["x"]}'
mkclaim_raw WT-onhold-obj         '{"stage":"develop","kind":"impl","onHold":{"a":1}}'
mkclaim_raw WT-overlappr-obj      '{"stage":"develop","kind":"impl","onHold":true,"overlapPr":{"a":1}}'
mkclaim_raw WT-overlapissue-bool  '{"stage":"develop","kind":"impl","onHold":true,"overlapIssue":true}'
mkclaim_raw WT-blocker-num        '{"stage":"develop","kind":"impl","onHold":true,"blockerIssue":42}'
mkclaim_raw WT-repo-list          '{"stage":"develop","kind":"impl","repo":["acme/x"]}'
mkclaim_raw WT-good-held          '{"stage":"qa","kind":"impl","onHold":true,"overlapPr":5}'
mkclaim_raw WT-wait-pr            '{"stage":"develop","kind":"impl","onHold":true,"waitingForPr":144}'
mkclaim_raw WT-wait-issue         '{"stage":"develop","kind":"impl","onHold":true,"waitingForIssue":"ZZQ-271"}'
mkclaim_raw WT-waiting-pr-obj     '{"stage":"develop","kind":"impl","onHold":true,"waitingForPr":{"a":1}}'
mkclaim_raw WT-waiting-issue-bool '{"stage":"develop","kind":"impl","onHold":true,"waitingForIssue":true}'
rc=0; bash "$REPORT" --sf "$WT_SF" --out "$T/wrongtype.md" > "$T/wrongtype.out" 2> "$T/wrongtype.err" || rc=$?
ok "a wrongly typed field anywhere in a claim record never aborts the aggregation" "[ $rc = 0 ]"
ok "claims: ok, not unreadable, when every record is at least valid JSON holding an object" "grep -qx 'claims: ok' '$T/wrongtype.md'"
ok "the one genuinely valid held claim next to all the damaged ones is still counted" "grep -q '^| qa | impl | 0 | 1 |\$' '$T/wrongtype.md'"
ok "a claim whose stage is not a string is still one live claim, shown as <unknown>, never dropped" "grep -q '^| <unknown> | impl | 5 | 0 |\$' '$T/wrongtype.md'"
ok "the other damaged records (kind, onHold, overlap, blocker, repo of the wrong type) are still live and counted" "grep -q '^| develop | impl | 5 | 7 |\$' '$T/wrongtype.md'"
ok "hold kinds still classify correctly from wrongly typed overlap, blocker and recorded wait values" "grep -q '^hold kind overlap-pr: 2\$' '$T/wrongtype.md' && grep -q '^hold kind overlap-issue: 1\$' '$T/wrongtype.md' && grep -q '^hold kind blocker: 1\$' '$T/wrongtype.md' && grep -q '^hold kind waiting-pr: 2\$' '$T/wrongtype.md' && grep -q '^hold kind waiting-issue: 2\$' '$T/wrongtype.md'"
ok "a recorded wait is not counted under hold kind owner" "grep -q '^hold kind owner: 0\$' '$T/wrongtype.md' && ! grep -q '^hold kind owner: [1-9]' '$T/wrongtype.md'"
ok "the total live claim count adds every damaged record plus the valid one" "grep -q '^live claims: 18\$' '$T/wrongtype.md'"
unset -f mkclaim_raw

echo "--- a claim file that is not valid JSON or not an object is counted, never dropped in silence (PR review)"
rm -rf "$WT_SF/state/claims/wt"
mkclaim_raw() { mkdir -p "$WT_SF/state/claims/wt/$1" || exit 2; printf '%s\n' "$2" > "$WT_SF/state/claims/wt/$1/state.json"; }
mkclaim_raw WT-good        '{"stage":"develop","kind":"impl"}'
mkclaim_raw WT-notjson     'this is not { json at all'
mkclaim_raw WT-array       '[1,2,3]'
mkclaim_raw WT-scalar      '"just a string"'
rc=0; bash "$REPORT" --sf "$WT_SF" --out "$T/brokenclaim.md" > "$T/brokenclaim.out" 2> "$T/brokenclaim.err" || rc=$?
ok "a claims folder holding broken claim files still exits 0" "[ $rc = 0 ]"
ok "the valid claim next to three broken files is still counted" "grep -q '^| develop | impl | 1 | 0 |\$' '$T/brokenclaim.md'"
ok "the broken claim files are counted in a fixed unreadable claims line, not silently dropped" "grep -q '^unreadable claims: 3\$' '$T/brokenclaim.md'"
unset -f mkclaim_raw

echo "--- a log line of the wrong JSON type, or not JSON at all, never aborts the recent errors section (PR review)"
WL_SF="$T/wronglog-sf"; mkdir -p "$WL_SF/state/claims" "$WL_SF/logs"
{
  printf '{"time":"2026-01-01T00:00:00Z","stage":"develop","result":"worker start FAILED"}\n'
  printf '{"time":42,"stage":["a"],"result":{"x":1}}\n'
  printf '{"time":null,"stage":true,"result":5}\n'
  printf 'this line is not json\n'
  printf '[1,2,3]\n'
} > "$WL_SF/logs/factory.jsonl"
rc=0; bash "$REPORT" --sf "$WL_SF" --out "$T/wronglog.md" > "$T/wronglog.out" 2> "$T/wronglog.err" || rc=$?
ok "wrongly typed and non-JSON log lines never abort the recent errors section" "[ $rc = 0 ] && grep -qx 'logs: ok' '$T/wronglog.md'"
ok "the one real error line next to the damaged ones is still shown" "grep -q '| develop | worker-start-failed |\$' '$T/wronglog.md'"
ok "lines that are not JSON or not an object are counted in a fixed unreadable log lines line" "grep -q '^unreadable log lines: 2\$' '$T/wronglog.md'"

echo "--- a wrongly typed policy block never empties other report lines or switches off the private value gate (PR review)"
WP_SF="$T/wrongpolicy-sf"; mkdir -p "$WP_SF/logs" "$WP_SF/state/claims/wp/P-1"
printf '{"stage":"develop","kind":"impl"}\n' > "$WP_SF/state/claims/wp/P-1/state.json"
cat > "$WP_SF/intake-policy.json" <<'POLEOF'
{
  "version": 1,
  "enabled": true,
  "repositories": ["a", "b"],
  "limits": "free text, not an object",
  "reconciliation": null,
  "models": ["not", "an", "object"],
  "linear": {"projects": "free text, not an array"},
  "overlap": 7,
  "watch": [1, 2],
  "ideas": 5,
  "merge": "bad",
  "stageRouting": null,
  "stages": "not an object either"
}
POLEOF
rc=0; bash "$REPORT" --sf "$WP_SF" --out "$T/wrongpolicy.md" > "$T/wrongpolicy.out" 2> "$T/wrongpolicy.err" || rc=$?
ok "a wrongly typed policy block of any kind never refuses or crashes the report" "[ $rc = 0 ]"
ok "policy: ok and the scalars that are present still print" "grep -qx 'policy: ok' '$T/wrongpolicy.md' && grep -qx 'version: 1' '$T/wrongpolicy.md' && grep -qx 'enabled: true' '$T/wrongpolicy.md'"
ok "repositories as a list, not an object, counts zero repositories instead of crashing" "grep -qx 'repositories: 0' '$T/wrongpolicy.md'"
ok "limits as free text never empties the rest of the policy section" "grep -qx 'linear.projects: 0' '$T/wrongpolicy.md'"
ok "the other report sections after a wrongly typed policy block still write" "grep -qx '## Claims' '$T/wrongpolicy.md' && grep -q '^| develop | impl | 1 | 0 |\$' '$T/wrongpolicy.md' && grep -qx '## Recent errors' '$T/wrongpolicy.md'"

cp "$WP_SF/intake-policy.json" "$T/wrongpolicy-pol.keep"
jq '.linear.teams=["Made-Up-Secret-Team-Zed"] | .models={developer:["custom/Made-Up-Secret-Team-Zed-model"]}' "$WP_SF/intake-policy.json" > "$T/wp.tmp" && mv "$T/wp.tmp" "$WP_SF/intake-policy.json" || exit 2
rc=0; bash "$REPORT" --sf "$WP_SF" --out "$T/wrongpolicy-leak.md" > "$T/wrongpolicy-leak.out" 2> "$T/wrongpolicy-leak.err" || rc=$?
ok "a made-up private team name is still refused even while repositories, limits, models and overlap are wrongly typed nearby" "[ $rc = 1 ] && grep -qi 'private value' '$T/wrongpolicy-leak.err' && ! grep -qF 'Made-Up-Secret-Team-Zed' '$T/wrongpolicy-leak.err' && [ ! -e '$T/wrongpolicy-leak.md' ]"
mv "$T/wrongpolicy-pol.keep" "$WP_SF/intake-policy.json" || exit 2

echo "--- a private value with a glob character is never matched against files in the current folder (PR review)"
cp "$P" "$T/policy.keep-globstage"
mkdir -p "$T/globcwd"; : > "$T/globcwd/zzq-leftover-one"; : > "$T/globcwd/zzq-leftover-two"
jq '.stages.skip=["*"]' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
rc=0; ( cd "$T/globcwd" && bash "$REPORT" --sf "$SF" --out "$T/globstage.md" > "$T/globstage.out" 2> "$T/globstage.err" ) || rc=$?
ok "a stages.skip entry holding a glob character does not pick up file names from the current folder" "[ $rc = 0 ] && grep -qx 'stages.skip: <unknown>' '$T/globstage.md' && ! grep -qF 'zzq-leftover' '$T/globstage.md'"
mv "$T/policy.keep-globstage" "$P" || exit 2
rm -rf "$T/globcwd"

echo "--- a repository slug, basename and account name are in the private-value set, not only the whole github/gitlab/project value (PR review)"
cp "$P" "$T/policy.keep-slugparts"
jq '.repositories["Zed Project"]={"github":"zdacct/zd-made-up-base","slug":"zd-made-up-slug"}' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
cp "$P" "$T/policy.keep-slugparts-base"

jq '.models.developer=["custom/zd-made-up-slug-v1"]' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
rc=0; bash "$REPORT" --sf "$SF" --out "$T/slughit.md" > "$T/slughit.out" 2> "$T/slughit.err" || rc=$?
ok "a repository slug that differs from its key and project name refuses a model id naming it" "[ $rc = 1 ] && grep -qi 'private value' '$T/slughit.err' && [ ! -e '$T/slughit.md' ] && ! grep -qF 'zd-made-up-slug' '$T/slughit.err'"
cp "$T/policy.keep-slugparts-base" "$P" || exit 2

jq '.models.developer=["custom/zd-made-up-base-v1"]' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
rc=0; bash "$REPORT" --sf "$SF" --out "$T/basehit.md" > "$T/basehit.out" 2> "$T/basehit.err" || rc=$?
ok "a repository basename, the last part of github, refuses a model id naming it even though the whole github value does not match" "[ $rc = 1 ] && grep -qi 'private value' '$T/basehit.err' && [ ! -e '$T/basehit.md' ]"
cp "$T/policy.keep-slugparts-base" "$P" || exit 2

jq '.models.developer=["custom/zdacct-v1"]' "$P" > "$T/pol.tmp" && mv "$T/pol.tmp" "$P" || exit 2
rc=0; bash "$REPORT" --sf "$SF" --out "$T/accthit.md" > "$T/accthit.out" 2> "$T/accthit.err" || rc=$?
ok "the account name before the basename in github refuses a model id naming it" "[ $rc = 1 ] && grep -qi 'private value' '$T/accthit.err' && [ ! -e '$T/accthit.md' ]"

mv "$T/policy.keep-slugparts" "$P" || exit 2

echo "--- a STOPPED scoring result and the structured score_failed event are listed as errors, with no reason text copied (PRRT_kwDOWSLb787I5ADq)"
cp "$SF/logs/factory.jsonl" "$T/log.keep-scorefailed"
TS1=$(utc_ago 5 M); TS2=$(utc_ago 4 M); TS3=$(utc_ago 3 M)
{
  printf '{"time":"%s","stage":"score","result":"STOPPED: scorer killed by SIGTERM for PR 12","event":"score_failed","pr":12,"scorer":null,"reason":"scorer killed by SIGTERM for PR 12"}\n' "$TS1"
  printf '{"time":"%s","stage":"score","result":"FAILED: no review comment found","event":"score_failed","pr":12,"scorer":"review-quality","reason":"no review comment found"}\n' "$TS2"
  printf '{"time":"%s","stage":"score","result":"score failure reported for PR 12","event":"score_failure_reported","pr":12}\n' "$TS3"
} > "$SF/logs/factory.jsonl"
rc=0; bash "$REPORT" --sf "$SF" --out "$T/scorefailed.md" > "$T/scorefailed.out" 2> "$T/scorefailed.err" || rc=$?
ok "a STOPPED scoring result is listed as an error under category stop, never the reason text" "[ $rc = 0 ] && grep -q '^| $TS1 | score | stop |\$' '$T/scorefailed.md' && ! grep -qF 'SIGTERM' '$T/scorefailed.md'"
ok "a structured score_failed FAILED result is listed as an error under a fixed category, never the reason text" "grep -q '^| $TS2 | score | other |\$' '$T/scorefailed.md' && ! grep -qF 'no review comment found' '$T/scorefailed.md'"
ok "the unrelated score_failure_reported sweep summary still does not count as an error" "! grep -q \"| $TS3 |\" '$T/scorefailed.md'"
ok "error entries in window counts exactly the two score_failed lines" "grep -q '^error entries in window: 2\$' '$T/scorefailed.md'"
mv "$T/log.keep-scorefailed" "$SF/logs/factory.jsonl" || exit 2

echo "--- a PR-opened success line is never an error, even when the repository name holds an error word, while a real failure for it still is (PRRT_kwDOWSLb787I5YZr)"
cp "$SF/logs/factory.jsonl" "$T/log.keep-propened"
printf '{"time":"%s","stage":"open-pr","result":"PR opened https://github.com/acme/error-tracker/pull/7"}\n' "$(utc_ago 5 M)" > "$SF/logs/factory.jsonl"
rc=0; bash "$REPORT" --sf "$SF" --out "$T/propenedonly.md" > "$T/propenedonly.out" 2> "$T/propenedonly.err" || rc=$?
ok "a log with only a PR-opened success line naming a repository with an error word reports 0 errors and lists none" "[ $rc = 0 ] && grep -q '^error entries in window: 0\$' '$T/propenedonly.md' && grep -q '^errors shown: 0\$' '$T/propenedonly.md' && ! grep -q '^| 20' '$T/propenedonly.md'"
TS4=$(utc_ago 4 M)
printf '{"time":"%s","stage":"open-pr","result":"PR open FAILED: push rejected for error-tracker"}\n' "$TS4" >> "$SF/logs/factory.jsonl"
rc=0; bash "$REPORT" --sf "$SF" --out "$T/propenedreal.md" > "$T/propenedreal.out" 2> "$T/propenedreal.err" || rc=$?
ok "a real failure for the same repository is still listed as an error next to the ignored success line" "[ $rc = 0 ] && grep -q '^| $TS4 | open-pr | other |\$' '$T/propenedreal.md' && grep -q '^error entries in window: 1\$' '$T/propenedreal.md'"
mv "$T/log.keep-propened" "$SF/logs/factory.jsonl" || exit 2

echo "--- DEV-818: root-cause is a known stage and the new log lines are not errors"
cp "$SF/logs/factory.jsonl" "$T/log.keep-818"
mkclaim ZZQ-16 root-cause impl ''
TR1=$(utc_ago 5 M); TR2=$(utc_ago 4 M); TR3=$(utc_ago 3 M)
{
  printf '{"time":"%s","project":"Secret Project Alpha","issue":"ZZQ-16","stage":"fix","result":"fix round recorded for PR 77","event":"fix_round","cause":"failed_check","pr":77,"dispatch":"d77"}\n' "$TR1"
  printf '{"time":"%s","project":"Secret Project Alpha","issue":"ZZQ-16","stage":"root-cause","result":"root-cause step recorded for PR 77","event":"root_cause","pr":77,"dispatch":"d78"}\n' "$TR2"
  printf '{"time":"%s","project":"Secret Project Alpha","issue":"ZZQ-16","stage":"remediate","result":"started the root-cause step for PR 77; no fix round charged"}\n' "$TR3"
} > "$SF/logs/factory.jsonl"
rc=0; bash "$REPORT" --sf "$SF" --out "$T/rootcause.md" > "$T/rootcause.out" 2> "$T/rootcause.err" || rc=$?
ok "report exits 0 with root-cause claims and new log lines" "[ $rc = 0 ] && [ -f '$T/rootcause.md' ]"
ok "root-cause is a known claim stage in the report table" "grep -q '^| root-cause | impl | 1 | 0 |\$' '$T/rootcause.md'"
ok "the new fix_round and root_cause log lines are not listed as errors" "grep -q '^error entries in window: 0\$' '$T/rootcause.md' && grep -q '^errors shown: 0\$' '$T/rootcause.md'"
ok "no new log line appears in the recent error table" "! grep -q \"^| $TR1 |\" '$T/rootcause.md' && ! grep -q \"^| $TR2 |\" '$T/rootcause.md' && ! grep -q \"^| $TR3 |\" '$T/rootcause.md'"
mv "$T/log.keep-818" "$SF/logs/factory.jsonl" || exit 2

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
