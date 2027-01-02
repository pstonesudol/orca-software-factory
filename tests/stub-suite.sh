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
export FACTORY_REPORTS_SWEEP=0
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
add() { base env PROJECT_NAME="Other App" GITHUB_REPO=acme/other TEAM=OPS CHECKS_RE='^test\.unit$' "$@" "$D/setup/init.sh" add-repo </dev/null; }
S0=$(snap)
base env PROJECT_NAME="Other App" GITHUB_REPO=acme/other "$D/setup/init.sh" add-repo --dry-run </dev/null >"$T/plan"; rc=$?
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

echo "--- optional extra test before merging"
cat > "$T/pty_run.py" <<'PY'
import os, pty, select, sys, time
out_path, ans_path = sys.argv[1], sys.argv[2]
cmd = sys.argv[3:]
with open(ans_path, "r") as f:
    answers = [line.rstrip("\n") for line in f]
pid, fd = pty.fork()
if pid == 0:
    if "CHILD_HOME" in os.environ:
        os.environ["HOME"] = os.environ["CHILD_HOME"]
    os.execvp(cmd[0], cmd)
buf = b""
idx = 0
deadline = time.time() + 600
while time.time() < deadline:
    r, _, _ = select.select([fd], [], [], 30)
    if not r:
        continue
    try:
        data = os.read(fd, 4096)
    except OSError:
        break
    if not data:
        break
    buf += data
    if idx < len(answers) and (buf.endswith(b"[y/N] ") or buf.endswith(b": ")):
        os.write(fd, (answers[idx] + "\n").encode())
        idx += 1
if time.time() >= deadline:
    try:
        os.kill(pid, 9)
    except OSError:
        pass
_, status = os.waitpid(pid, 0)
with open(out_path, "wb") as f:
    f.write(buf.replace(b"\r\n", b"\n"))
if os.WIFEXITED(status):
    sys.exit(os.WEXITSTATUS(status))
sys.exit(1)
PY
run_pm_pty() { # TARGET OUT ANSWERS [ARGS...]
  local target=$1 out=$2 ans=$3; shift 3
  env SF_TARGET="$target" PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/checkout" CHECKS_RE='^(build|test)' \
    python3 "$T/pty_run.py" "$out" "$ans" "$D/setup/init.sh" "$@"
  echo $?
}
pm_expected_block() {
  jq -nc --arg path "$T/checkout" --arg github "acme/test-app" --arg slug "test-app" --arg team "ENG" --arg checksRe '^(build|test)' \
    '{ $path, $github, $slug, $team, $checksRe, baseBranch:"main", requiredCheckCount:2 }' | jq -S .
}
pm_block() { jq -S --arg p "Test App" '.repositories[$p]' "$1"; }
pm_expected_block > "$T/pm-expected.json"

SF_TARGET="$T/home/pm1" base "$D/setup/init.sh" </dev/null >"$T/pm1.out" 2>&1; rc=$?
pm_block "$T/home/pm1/intake-policy.json" > "$T/pm1.block"
ok "no terminal and no environment value adds no extra test keys" "[ $rc = 0 ] && cmp -s '$T/pm-expected.json' '$T/pm1.block' && ! grep -q 'Extra test before merging: tests' '$T/pm1.out'"

printf '\n' > "$T/pm2.ans"
rc=$(run_pm_pty "$T/home/pm2" "$T/pm2.out" "$T/pm2.ans")
pm_block "$T/home/pm2/intake-policy.json" > "$T/pm2.block"
ok "just Enter on the extra test question writes no extra test keys" "[ $rc = 0 ] && cmp -s '$T/pm-expected.json' '$T/pm2.block'"

printf 'y\ntests macOS\n\n' > "$T/pm3.ans"
rc=$(run_pm_pty "$T/home/pm3" "$T/pm3.out" "$T/pm3.ans")
ok "yes on the extra test question writes status and default label" "[ $rc = 0 ] && jq -e '.repositories[\"Test App\"].preMergeStatus==\"tests macOS\" and .repositories[\"Test App\"].preMergeStatusLabel==\"ci: macos\"' '$T/home/pm3/intake-policy.json' >/dev/null"

SF_TARGET="$T/home/pm4" base env PRE_MERGE_STATUS='tests Windows' PRE_MERGE_STATUS_LABEL='ci: windows' "$D/setup/init.sh" </dev/null >"$T/pm4.out" 2>&1; rc=$?
ok "environment values write status and label without asking" "[ $rc = 0 ] && jq -e '.repositories[\"Test App\"].preMergeStatus==\"tests Windows\" and .repositories[\"Test App\"].preMergeStatusLabel==\"ci: windows\"' '$T/home/pm4/intake-policy.json' >/dev/null && ! grep -q '\[y/N\]' '$T/pm4.out'"

SF_TARGET="$T/home/pm5" base env PRE_MERGE_STATUS='' "$D/setup/init.sh" </dev/null >"$T/pm5.out" 2>&1; rc=$?
pm_block "$T/home/pm5/intake-policy.json" > "$T/pm5.block"
ok "an empty environment value means no extra test and no question" "[ $rc = 0 ] && cmp -s '$T/pm-expected.json' '$T/pm5.block' && ! grep -q '\[y/N\]' '$T/pm5.out'"

pm_bad_env() { # NAME ENV_ASSIGNMENT...
  local name="$1"; shift
  local target="$T/home/pm6$name" rc=0
  SF_TARGET="$target" base env "$@" "$D/setup/init.sh" </dev/null >"$T/pm6$name.out" 2>&1 || rc=$?
  ok "invalid extra test value refused: $name" "[ $rc = 1 ] && grep -q 'refusing:' '$T/pm6$name.out' && [ ! -e '$target' ]"
}
TAB_STATUS=$(printf 'tests\tmacOS')
L60=$(printf '%060d' 0 | tr '0' 'a')
pm_bad_env empty 'PRE_MERGE_STATUS=   '
pm_bad_env control "PRE_MERGE_STATUS=$TAB_STATUS"
pm_bad_env longlabel 'PRE_MERGE_STATUS=tests macOS' "PRE_MERGE_STATUS_LABEL=$L60"
pm_bad_env secret "PRE_MERGE_STATUS=gh""p_$A"

printf 'y\n   \ntests macOS\n\n' > "$T/pm7.ans"
rc=$(run_pm_pty "$T/home/pm7" "$T/pm7.out" "$T/pm7.ans")
ok "invalid status on a terminal is re-asked and the valid value is written" "[ $rc = 0 ] && grep -q 'must not be empty' '$T/pm7.out' && jq -e '.repositories[\"Test App\"].preMergeStatus==\"tests macOS\" and .repositories[\"Test App\"].preMergeStatusLabel==\"ci: macos\"' '$T/home/pm7/intake-policy.json' >/dev/null"

S0=$(snap)
base env PRE_MERGE_STATUS='tests macOS' "$D/setup/init.sh" --dry-run </dev/null >"$T/pm8.out" 2>&1; rc=$?
ok "dry run names the chosen extra test and its wait and writes nothing" "[ $rc = 0 ] && grep -q 'Nothing written' '$T/pm8.out' && grep -q 'Extra test before merging: tests macOS' '$T/pm8.out' && grep -q 'wait 180 minutes by default' '$T/pm8.out' && [ \"\$(snap)\" = '$S0' ]"

SF_TARGET="$T/home/pm9" base "$D/setup/init.sh" </dev/null >/dev/null 2>&1
jq '.repositories["Test App"] += {preMergeStatus:"tests macOS", preMergeStatusLabel:"ci: macos"}' "$T/home/pm9/intake-policy.json" > "$T/pm9.tmp" && mv "$T/pm9.tmp" "$T/home/pm9/intake-policy.json"
jq -cS '.repositories["Test App"]' "$T/home/pm9/intake-policy.json" > "$T/pm9.before"
SF_TARGET="$T/home/pm9" base env PROJECT_NAME="Web App" GITHUB_REPO=acme/web TEAM=WEB CHECKS_RE='^test\.unit$' PRE_MERGE_STATUS='tests Windows' PRE_MERGE_STATUS_LABEL='ci: windows' "$D/setup/init.sh" add-repo </dev/null >"$T/pm9.out" 2>&1; rc=$?
jq -cS '.repositories["Test App"]' "$T/home/pm9/intake-policy.json" > "$T/pm9.after"
ok "add-repo keeps an existing extra test setting byte identical" "[ $rc = 0 ] && cmp -s '$T/pm9.before' '$T/pm9.after' && jq -e '.repositories[\"Web App\"].preMergeStatus==\"tests Windows\" and .repositories[\"Web App\"].preMergeStatusLabel==\"ci: windows\"' '$T/home/pm9/intake-policy.json' >/dev/null"

SF_TARGET="$T/home/pm10" base "$D/setup/init.sh" </dev/null >/dev/null 2>&1
jq '.repositories["Test App"] += {preMergeStatus:"tests Custom", preMergeStatusLabel:"ci: custom", preMergeStatusWaitMinutes:300}' "$T/home/pm10/intake-policy.json" > "$T/pm10.tmp" && mv "$T/pm10.tmp" "$T/home/pm10/intake-policy.json"
SF_TARGET="$T/home/pm10" base "$D/setup/init.sh" --force </dev/null >"$T/pm10.out" 2>&1; rc=$?
ok "--force keeps an existing extra test setting, its wait and says so" "[ $rc = 0 ] && grep -q 'keeping the extra test setting already in the policy for Test App: tests Custom' '$T/pm10.out' && grep -q 'wait 300 minutes' '$T/pm10.out' && jq -e '.repositories[\"Test App\"].preMergeStatus==\"tests Custom\" and .repositories[\"Test App\"].preMergeStatusLabel==\"ci: custom\" and .repositories[\"Test App\"].preMergeStatusWaitMinutes==300' '$T/home/pm10/intake-policy.json' >/dev/null && ! grep -q '\[y/N\]' '$T/pm10.out'"

SF_TARGET="$T/home/pm12" base "$D/setup/init.sh" </dev/null >/dev/null 2>&1
printf '{ not json\n' > "$T/home/pm12/intake-policy.json"
pm12_before=$(cat "$T/home/pm12/intake-policy.json")
SF_TARGET="$T/home/pm12" base env -u PRE_MERGE_STATUS -u PRE_MERGE_STATUS_LABEL "$D/setup/init.sh" --force </dev/null >"$T/pm12.out" 2>&1; rc=$?
ok "--force refuses when the existing policy is unreadable and leaves it unchanged" "[ $rc = 1 ] && grep -q 'could not be read' '$T/pm12.out' && [ '$(cat "$T/home/pm12/intake-policy.json")' = '$pm12_before' ]"

SF_TARGET="$T/home/pm13" base "$D/setup/init.sh" </dev/null >/dev/null 2>&1
printf '{ not json\n' > "$T/home/pm13/intake-policy.json"
SF_TARGET="$T/home/pm13" base env PRE_MERGE_STATUS='' "$D/setup/init.sh" --force </dev/null >"$T/pm13.out" 2>&1; rc=$?
ok "--force replaces an unreadable policy when PRE_MERGE_STATUS is set to empty" "[ $rc = 0 ] && jq -e '.repositories[\"Test App\"] | has(\"preMergeStatus\") | not' '$T/home/pm13/intake-policy.json' >/dev/null"

SF_TARGET="$T/home/pm14" base "$D/setup/init.sh" </dev/null >/dev/null 2>&1
jq '.repositories["Test App"] += {preMergeStatus:"tests Old", preMergeStatusLabel:"ci: old", preMergeStatusWaitMinutes:300}' "$T/home/pm14/intake-policy.json" > "$T/pm14.tmp" && mv "$T/pm14.tmp" "$T/home/pm14/intake-policy.json"
SF_TARGET="$T/home/pm14" base env PRE_MERGE_STATUS='tests New' PRE_MERGE_STATUS_LABEL='ci: new' "$D/setup/init.sh" --force </dev/null >"$T/pm14.out" 2>&1; rc=$?
ok "--force with an environment value names the replaced old status and keeps its wait" "[ $rc = 0 ] && grep -q 'replacing the extra test setting already in the policy for Test App: tests Old (replaced by tests New)' '$T/pm14.out' && grep -q 'wait 300 minutes' '$T/pm14.out' && jq -e '.repositories[\"Test App\"].preMergeStatus==\"tests New\" and .repositories[\"Test App\"].preMergeStatusLabel==\"ci: new\" and .repositories[\"Test App\"].preMergeStatusWaitMinutes==300' '$T/home/pm14/intake-policy.json' >/dev/null"

SF_TARGET="$T/home/pm15" base "$D/setup/init.sh" </dev/null >/dev/null 2>&1
jq '.repositories["Test App"] += {preMergeStatus:"tests Old", preMergeStatusLabel:"ci: old", preMergeStatusWaitMinutes:300}' "$T/home/pm15/intake-policy.json" > "$T/pm15.tmp" && mv "$T/pm15.tmp" "$T/home/pm15/intake-policy.json"
SF_TARGET="$T/home/pm15" base env PRE_MERGE_STATUS='' "$D/setup/init.sh" --force </dev/null >"$T/pm15.out" 2>&1; rc=$?
ok "--force with an empty environment value names the removed old status and removes its wait" "[ $rc = 0 ] && grep -q 'removing the extra test setting already in the policy for Test App: tests Old (removed because PRE_MERGE_STATUS is empty)' '$T/pm15.out' && jq -e '.repositories[\"Test App\"] | (has(\"preMergeStatus\") or has(\"preMergeStatusLabel\") or has(\"preMergeStatusWaitMinutes\")) | not' '$T/home/pm15/intake-policy.json' >/dev/null"

pm_table_case() { # NAME EXISTING STATUS_MODE LABEL_MODE RC EXPECTED_STATUS EXPECTED_LABEL EXPECTED_WAIT EXPECTED_LINE
  local name="$1" exist="$2" s_mode="$3" l_mode="$4" exp_rc="$5" exp_status="$6" exp_label="$7" exp_wait="$8" exp_line="$9"
  local target="$T/home/pmt-$name" out="$T/pmt-$name.out" before="$T/pmt-$name.before" rc=0 polok=0
  local -a eargs=()
  if [ "$exist" = yes ]; then
    SF_TARGET="$target" base "$D/setup/init.sh" </dev/null >/dev/null 2>&1 || true
    jq '.repositories["Test App"] += {preMergeStatus:"tests Old", preMergeStatusLabel:"ci: old", preMergeStatusWaitMinutes:300}' "$target/intake-policy.json" > "$target.pol.tmp" && mv "$target.pol.tmp" "$target/intake-policy.json"
  fi
  [ "$s_mode" = unset ] && eargs+=(-u PRE_MERGE_STATUS)
  [ "$l_mode" = unset ] && eargs+=(-u PRE_MERGE_STATUS_LABEL)
  case "$s_mode" in
    empty) eargs+=(PRE_MERGE_STATUS=);;
    given) eargs+=(PRE_MERGE_STATUS='tests New');;
  esac
  [ "$l_mode" = given ] && eargs+=(PRE_MERGE_STATUS_LABEL='ci: new')
  if [ "$exist" = yes ]; then
    cp "$target/intake-policy.json" "$before"
    SF_TARGET="$target" base env "${eargs[@]}" "$D/setup/init.sh" --force </dev/null >"$out" 2>&1; rc=$?
  else
    SF_TARGET="$target" base env "${eargs[@]}" "$D/setup/init.sh" </dev/null >"$out" 2>&1; rc=$?
  fi
  if [ "$exp_rc" = 1 ]; then
    if [ "$exist" = yes ]; then
      cmp -s "$before" "$target/intake-policy.json" && polok=1
    else
      [ ! -e "$target" ] && polok=1
    fi
  elif [ "$exp_status" = none ]; then
    jq -e '.repositories["Test App"] | (has("preMergeStatus") or has("preMergeStatusLabel") or has("preMergeStatusWaitMinutes")) | not' "$target/intake-policy.json" >/dev/null 2>&1 && polok=1
  else
    jq -e --arg s "$exp_status" --arg l "$exp_label" --arg w "$exp_wait" '
      .repositories["Test App"] as $r
      | $r.preMergeStatus == $s and $r.preMergeStatusLabel == $l
        and (if $w == "none" then ($r | has("preMergeStatusWaitMinutes") | not) else $r.preMergeStatusWaitMinutes == ($w | tonumber) end)
    ' "$target/intake-policy.json" >/dev/null 2>&1 && polok=1
  fi
  ok "extra test table: $name (rc $exp_rc, line and policy)" "[ $rc = $exp_rc ] && [ $polok = 1 ] && grep -qF '$exp_line' '$out'"
}
pm_table_case fresh-unset-unset no unset unset 0 none none none 'Extra test before merging: none (most projects)'
pm_table_case fresh-label-only no unset given 1 '' '' '' 'PRE_MERGE_STATUS is needed too'
pm_table_case fresh-empty-unset no empty unset 0 none none none 'Extra test before merging: none (most projects)'
pm_table_case fresh-empty-given no empty given 1 '' '' '' 'a label cannot be kept without a commit status'
pm_table_case fresh-given-unset no given unset 0 'tests New' 'ci: macos' none 'Extra test before merging: tests New, started by the pull request label ci: macos (wait 180 minutes by default)'
pm_table_case fresh-given-given no given given 0 'tests New' 'ci: new' none 'Extra test before merging: tests New, started by the pull request label ci: new (wait 180 minutes by default)'
pm_table_case existing-unset-unset yes unset unset 0 'tests Old' 'ci: old' 300 'keeping the extra test setting already in the policy for Test App: tests Old'
pm_table_case existing-unset-given yes unset given 0 'tests Old' 'ci: new' 300 'changing the pull request label of the extra test setting already in the policy for Test App: ci: old (changed to ci: new); keeping the commit status tests Old'
pm_table_case existing-empty-unset yes empty unset 0 none none none 'removing the extra test setting already in the policy for Test App: tests Old (removed because PRE_MERGE_STATUS is empty)'
pm_table_case existing-empty-given yes empty given 1 '' '' '' 'a label cannot be kept without a commit status'
pm_table_case existing-given-unset yes given unset 0 'tests New' 'ci: old' 300 'replacing the extra test setting already in the policy for Test App: tests Old (replaced by tests New), keeping the pull request label ci: old'
pm_table_case existing-given-given yes given given 0 'tests New' 'ci: new' 300 'replacing the extra test setting already in the policy for Test App: tests Old (replaced by tests New), pull request label ci: old (replaced by ci: new)'

SF_TARGET="$T/home/pm9b" base "$D/setup/init.sh" </dev/null >/dev/null 2>&1
cp "$T/home/pm9b/intake-policy.json" "$T/pm9b.before"
SF_TARGET="$T/home/pm9b" base env PROJECT_NAME="Web App" GITHUB_REPO=acme/web TEAM=WEB CHECKS_RE='^test\.unit$' PRE_MERGE_STATUS_LABEL='ci: new' "$D/setup/init.sh" add-repo </dev/null >"$T/pm9b.out" 2>&1; rc=$?
ok "add-repo with the label only stops before anything is written" "[ $rc = 1 ] && grep -q 'PRE_MERGE_STATUS is needed too' '$T/pm9b.out' && cmp -s '$T/pm9b.before' '$T/home/pm9b/intake-policy.json'"

bash "$D/setup/validate-policy.sh" "$T/home/pm7/intake-policy.json" --offline >"$T/pm11.out" 2>&1; rc=$?
ok "policy written with an extra test passes validate-policy.sh" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/pm11.out'"
echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
