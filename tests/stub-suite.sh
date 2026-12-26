#!/bin/bash
# tests/stub-suite.sh [REPO_DIR]
# Stub test suite for setup/init.sh and prechecks/precheck-health.sh. Uses a fake HOME and stub gh and orca in a temp folder that is
# deleted at the end. It never touches your real ~/.orca, your real gh or orca, or the network. Exit 0 only if every test passes.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-stub-suite.XXXXXX") || exit 2
. "$(dirname "$0")/portable.sh" || exit 2
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/checkout"
cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
[ "$1 $2" = "auth status" ] && exit 0
case "$STUB_GH" in
  fail) echo "HTTP 504 stub failure" >&2; exit 1;;
  work) echo '[{"number":1,"headBranch":"factory/ENG-1","labels":[],"mergeable":"conflict"}]'; exit 0;;
  two) echo '[{"number":1,"headBranch":"factory/ENG-1","labels":[],"mergeable":"clean"},{"number":2,"headBranch":"factory/ENG-2","labels":[],"mergeable":"clean"}]'; exit 0;;
  zero|"") echo '[]'; exit 0;;
esac
echo stub
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
case "$1 $2" in
  "linear issue") printf '{"result":{"issue":{"identifier":"ENG-1","state":{"name":"In Progress"}}}}\n';;
  *) echo stub;;
esac
EOS
chmod +x "$T/stub/gh" "$T/stub/orca"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
if command -v shasum >/dev/null 2>&1; then SHA="shasum -a 256"
elif command -v sha256sum >/dev/null 2>&1; then SHA="sha256sum"
else echo "missing required command: shasum or sha256sum" >&2; exit 2
fi
SFT="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
base() { env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/checkout" CHECKS_RE='^(build|test)' "$@"; }
snap() { tree_stat "$HOME" | $SHA | cut -c1-16; }

echo "--- install basics"
base "$D/setup/init.sh" --dry-run </dev/null >"$T/o1" 2>&1; rc=$?
ok "dry run on a clean machine: exit 0, nothing created" "[ $rc = 0 ] && [ ! -e '$SFT' ] && [ ! -e '$SFT/snapshot' ]"
base env -u CHECKS_RE "$D/setup/init.sh" </dev/null >"$T/o2" 2>&1; rc=$?
ok "CHECKS_RE is required" "[ $rc = 1 ] && grep -q 'missing value: CHECKS_RE' '$T/o2'"
base "$D/setup/init.sh" </dev/null >"$T/o3" 2>&1; rc=$?
ok "install exits 0" "[ $rc = 0 ]"
ok "policy valid JSON, enabled false, onApproval, no bot merge" "[ \"\$(jq -r '[.enabled,.merge.mode,.merge.allowBotMerge]|@tsv' '$SFT/intake-policy.json')\" = \"\$(printf 'false\tonApproval\tfalse')\" ]"
ok "project, repo, team and checkout filled in the policy" "jq -e '.repositories[\"Test App\"].github==\"acme/test-app\" and .linear.teams==[\"ENG\"]' '$SFT/intake-policy.json' >/dev/null"
ok "installed scripts pass bash -n and are executable" "[ -x '$SFT/bin/merge.sh' ] && for f in '$SFT'/bin/*.sh '$SFT'/precheck-*.sh; do bash -n \"\$f\" || exit 1; done"
ok "no template placeholder left anywhere that is scanned" "! grep -rqE '<(Project Name|TEAM|repo|github-owner|path-to-checkout|linear-workspace|CHECKS_RE|project-slug)>' '$SFT/bin' '$SFT'/precheck-*.sh '$SFT/prompts' '$SFT/scorers' '$SFT/bots-rendered'"
ok "ten bot templates rendered and ~/.orca/bots untouched" "[ \$(ls '$SFT/bots-rendered' | wc -l | tr -d ' ') = 10 ] && [ ! -e '$HOME/.orca/bots' ]"

echo "--- snapshot"
ok "snapshot manifest exists and is valid JSON" "[ -f '$SFT/snapshot/manifest.json' ] && jq -e . '$SFT/snapshot/manifest.json' >/dev/null"
ok "snapshot templateCommit is a 40-char lowercase hex sha" "jq -e '.templateCommit|test(\"^[0-9a-f]{40}\$\")' '$SFT/snapshot/manifest.json' >/dev/null"
ok "snapshot version matches the repository VERSION" "jq -e '.version|test(\"^[0-9]+\\\\.[0-9]+\\\\.[0-9]+\$\")' '$SFT/snapshot/manifest.json' >/dev/null && [ \"\$(jq -r .version '$SFT/snapshot/manifest.json')\" = \"\$(sed -n '1p' '$D/VERSION')\" ]"
ok "snapshot manifest lists expected files and excludes policy" "jq -e '.files|has(\"bin/merge.sh\") and has(\"PLAYBOOK.md\") and has(\"playbook/merge.md\") and has(\"precheck-health.sh\") and has(\"bots-rendered/architect/SOUL.md\") and has(\"prompts/create-automations.sh\") and (has(\"intake-policy.json\")|not)' '$SFT/snapshot/manifest.json' >/dev/null"
ok "snapshot manifest checksums match installed files" "for p in \$(jq -r '.files|keys[]' '$SFT/snapshot/manifest.json'); do [ \"\$($SHA '$SFT/'\$p | cut -d' ' -f1)\" = \"\$(jq -r --arg p \"\$p\" '.files[\$p]' '$SFT/snapshot/manifest.json')\" ] || exit 1; done"
ok "snapshot copy is byte-identical to the installed file" "cmp '$SFT/snapshot/bin/merge.sh' '$SFT/bin/merge.sh'"
installed_keys=$(cd "$SFT" && { find bin -type f -name '*.sh'; find shim -type f; find . -maxdepth 1 -type f -name 'precheck-*.sh' | sed 's|^\./||'; echo PLAYBOOK.md; find playbook -type f -name '*.md'; find prompts -type f; find scorers -type f -name '*.md'; find bots-rendered -type f -name '*.md'; } | sort -u)
manifest_keys=$(jq -r '.files|keys[]' "$SFT/snapshot/manifest.json" | sort -u)
ok "snapshot manifest keys match the installed files exactly" "[ '$installed_keys' = '$manifest_keys' ]"
base "$D/setup/init.sh" </dev/null >"$T/o4" 2>&1; rc=$?
ok "second real install refused" "[ $rc = 1 ] && grep -q 'already exists' '$T/o4'"

echo "--- fix 1: secret check blocks real secret shapes, not ordinary names"
for name in task-manager desk-app risk-tracker "My Disk-Utils" "sk-short"; do
  SF_TARGET="$T/home/n1" base env PROJECT_NAME="$name" "$D/setup/init.sh" --dry-run </dev/null >"$T/s1" 2>&1; rc=$?
  ok "name accepted: $name" "[ $rc = 0 ] && ! grep -q 'looks like a secret' '$T/s1'"
done
SF_TARGET="$T/home/n2" base env GITHUB_REPO=acme/task-manager "$D/setup/init.sh" --dry-run </dev/null >"$T/s2" 2>&1; rc=$?
ok "repo acme/task-manager accepted" "[ $rc = 0 ]"
SF_TARGET="$T/home/n3" base env CHECKOUT_PATH="$T/checkout" PROJECT_SLUG=desk-nice "$D/setup/init.sh" --dry-run </dev/null >"$T/s3" 2>&1; rc=$?
ok "slug desk-nice accepted" "[ $rc = 0 ]"
# Fixtures are assembled at run time so this file holds no token-shaped literal for secret scanners to flag.
A=abcdefghijklmnopqrstuvwxyz0123456789
for secret in "gh""p_$A" "github""_pat_11AAAAAAA0abcdefghijkl" "xo""xb-1234567890-abcdef" "lin""_api_abcdefgh12345678" "s""k-abcdefghijklmnopqrstuvwx" "-----BEGIN RSA PRIVATE ""KEY-----" "Bear""er abcdefghijklmnop1234" "AK""IAABCDEFGHIJKLMNOP"; 
do
  SF_TARGET="$T/home/n4" base env PROJECT_NAME="$secret" "$D/setup/init.sh" --dry-run </dev/null >"$T/s4" 2>&1; rc=$?
  ok "secret refused: $(echo "$secret" | cut -c1-12)..." "[ $rc = 1 ] && grep -q 'looks like a secret' '$T/s4' && [ ! -e '$T/home/n4' ]"
done

echo "--- fix 3: --dry-run changes nothing, also when an install already exists"
S0=$(snap)
base "$D/setup/init.sh" --dry-run </dev/null >"$T/d1" 2>&1; rc=$?
ok "dry run with an existing install: exit 0 and prints a plan" "[ $rc = 0 ] && grep -q 'already exists' '$T/d1' && grep -q 'Nothing written' '$T/d1'"
ok "dry run with an existing install changed no file" "[ \"\$(snap)\" = \"$S0\" ]"
base "$D/setup/init.sh" --dry-run --force </dev/null >"$T/d2" 2>&1; rc=$?
ok "dry run with --force: exit 0 and says what --force would do" "[ $rc = 0 ] && grep -q 'backups' '$T/d2' && grep -q 'Nothing written' '$T/d2'"
ok "dry run with --force changed no file and made no backup" "[ \"\$(snap)\" = \"$S0\" ] && [ -z \"\$(ls '$SFT/backups' 2>/dev/null)\" ]"
base "$D/setup/init.sh" --force </dev/null >"$T/d3" 2>&1; rc=$?
ok "--force installs and moves the old policy to backups" "[ $rc = 0 ] && ls '$SFT'/backups/init-*/intake-policy.json >/dev/null 2>&1"
ok "--force backs up the previous snapshot manifest" "ls '$SFT'/backups/init-*/snapshot/manifest.json >/dev/null 2>&1"

echo "--- fix 4: placeholder scan covers prompts, scorers and bots-rendered"
# FACTORY_LEAD_BOT_ID is substituted last, so a value holding an installer token leaves that token behind in bots-rendered only.
SF_TARGET="$T/home/p4" base env FACTORY_LEAD_BOT_ID='bot-<repo>' "$D/setup/init.sh" </dev/null >"$T/p1" 2>&1; rc=$?
ok "a leftover placeholder in bots-rendered fails the install" "[ $rc = 1 ] && grep -q 'unreplaced placeholders: .*<repo>' '$T/p1'"
ok "the leftover sits only in bots-rendered (bin and policy are clean)" "grep -q '<repo>' '$T/home/p4/bots-rendered/architect/SOUL.md' && ! grep -rq '<repo>' '$T/home/p4/bin' '$T/home/p4/intake-policy.json' '$T/home/p4/prompts'"

echo "--- fix 2: precheck-health.sh exit codes (0 work, 1 nothing, 2 broken)"
# The per-pull-request action gate is covered in tests/precheck-health-suite.sh; here the two-PR stub entries have no
# claim directory, so the orphaned-claim test decides the wake before any deeper stub answer is needed.
HP="$SFT/precheck-health.sh"
POL="$SFT/intake-policy.json"; cp "$POL" "$T/policy.orig"
ph() { env "$@" bash "$HP" </dev/null; }
ph STUB_GH=zero >"$T/h0" 2>&1; rc=$?
ok "enabled false: exit 1, silent" "[ $rc = 1 ] && [ ! -s '$T/h0' ]"
jq '.enabled=true' "$T/policy.orig" > "$POL"
ph STUB_GH=zero >"$T/h1" 2>&1; rc=$?
ok "enabled, no claims, no open PR: exit 1" "[ $rc = 1 ]"
ph STUB_GH=two >"$T/h2b" 2>&1; rc=$?
ok "enabled, 2 open factory PRs with no claims: exit 0 (work exists)" "[ $rc = 0 ]"
ph STUB_GH=work >"$T/h2" 2>&1; rc=$?
ok "enabled, a conflicting factory PR: exit 0 (work exists)" "[ $rc = 0 ]"
ph STUB_GH=fail >"$T/h3" 2>&1; rc=$?
ok "gh fails: exit 2 with an error, never exit 1" "[ $rc = 2 ] && grep -q 'PRECHECK ERROR (precheck-health.sh): gh pr list failed' '$T/h3'"
system_tools_without_gh "$T/nogh"
ph PRECHECK_EXTRA_PATH= PATH="$T/nogh" STUB_GH=zero >"$T/h4" 2>&1; rc=$?
ok "gh not on PATH: exit 2 with a message" "[ $rc = 2 ] && grep -q 'gh not found' '$T/h4'"
mkdir -p "$SFT/state/claims/test-app/ENG-1"
printf '%s\n' '{"issue":"ENG-1","repo":"acme/test-app","stage":"dev","stageStartedAt":"2020-01-01T00:00:00Z","updatedAt":"2020-01-01T00:00:00Z"}' > "$SFT/state/claims/test-app/ENG-1/state.json"
ph STUB_GH=zero >"$T/h5" 2>&1; rc=$?
ok "a stale claim that makes watchdog --dry print WOULD release wakes the AI: exit 0" "[ $rc = 0 ]"
rm -rf "$SFT/state/claims/test-app/ENG-1"
echo '{ not json' > "$POL"
ph STUB_GH=zero >"$T/h6" 2>&1; rc=$?
ok "policy not valid JSON: exit 2" "[ $rc = 2 ] && grep -q 'not valid JSON' '$T/h6'"
rm -f "$POL"
ph STUB_GH=zero >"$T/h7" 2>&1; rc=$?
ok "policy missing: exit 2" "[ $rc = 2 ] && grep -q 'policy file not readable' '$T/h7'"
jq . "$T/policy.orig" >/dev/null; cp "$T/policy.orig" "$POL"; env PRECHECK_EXTRA_PATH= PATH="$T/nojq" STUB_GH=zero /bin/bash "$HP" </dev/null >"$T/h8" 2>&1; rc=$?
ok "jq not on PATH: exit 2 with a message" "[ $rc = 2 ] && grep -q 'jq not found' '$T/h8'"

echo "--- add-repo"
add() { base env PROJECT_NAME="Other App" GITHUB_REPO=acme/other TEAM=OPS CHECKS_RE='^test\.unit$' "$@" "$D/setup/init.sh" add-repo; }
S0=$(snap)
base env PROJECT_NAME="Other App" GITHUB_REPO=acme/other "$D/setup/init.sh" add-repo --dry-run >"$T/plan"; rc=$?
ok "add-repo dry run leaves the install alone" "[ $rc = 0 ] && grep -q 'Nothing written' '$T/plan' && [ \"\$(snap)\" = '$S0' ]"
add CHECKS_RE="gh""p_$A" >"$T/refuse" 2>&1; rc=$?
ok "add-repo rejects secrets before writing" "[ $rc = 1 ] && grep -q 'looks like a secret' '$T/refuse' && cmp '$POL' '$T/policy.orig'"
add PROJECT_SLUG=test-app >"$T/refuse" 2>&1; rc=$?
ok "duplicate slug refused" "[ $rc = 1 ] && cmp '$POL' '$T/policy.orig'"
add >"$T/add"; rc=$?
ok "add-repo preserves first block and regex, adds team" "[ $rc = 0 ] && jq -e --slurpfile old '$T/policy.orig' '.repositories[\"Test App\"]==\$old[0].repositories[\"Test App\"] and .repositories[\"Other App\"].checksRe==\"^test\\\\.unit$\" and .linear.teams==[\"ENG\",\"OPS\"]' '$POL' >/dev/null"
cp "$POL" "$T/both"
add >"$T/refuse" 2>&1; rc=$?
ok "duplicate project refused" "[ $rc = 1 ] && cmp '$POL' '$T/both'"
echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
