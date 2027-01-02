#!/bin/bash
# tests/install-fix-suite.sh [REPO_DIR]
# Stub suite for bin/install-fix.sh. Uses a fake HOME, a temporary template repository, and stub gh, orca and git.
# It never touches your real ~/.orca, gh, orca, git config or network. Exit 0 only if every test passes.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-install-fix-suite.XXXXXX") || exit 2
. "$(dirname "$0")/portable.sh" || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/checkout" "$T/template/docs" "$T/template/tests"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SFT="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$STUB_GH_LOG"
case "$*" in
  "auth status") echo "Logged in"; exit 0;;
  "pr view "*)
    jqexpr=""; prev=""
    for a in "$@"; do
      [ "$prev" = "--jq" ] && jqexpr="$a"
      prev="$a"
    done
    if [ -n "$jqexpr" ]; then printf '%s\n' "$STUB_PR_JSON" | jq -c "$jqexpr"
    else printf '%s\n' "$STUB_PR_JSON"; fi
    exit 0;;
esac
echo "stub gh unexpected: $*" >&2; exit 99
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_ORCA_LOG"
case "$1 $2" in
  "linear issue")
    labels="${STUB_LABELS-install-approved}"
    atts="${STUB_ATTACHMENTS-https://github.com/acme/template/pull/1}"
    first=1
    printf '{"result":{"issue":{"identifier":"%s","labels":[' "$3"
    for l in $labels; do
      [ $first = 1 ] || printf ,
      first=0
      printf '{"name":"%s"}' "$l"
    done
    printf ']},"attachments":['
    first=1
    for u in $atts; do
      [ $first = 1 ] || printf ,
      first=0
      printf '{"url":"%s"}' "$u"
    done
    printf ']}}\n'
    exit 0;;
esac
echo "stub orca unexpected: $*" >&2; exit 99
EOF
cat > "$T/stub/git" <<'EOF'
#!/bin/bash
echo "git $*" >> "$STUB_GIT_LOG"
case "$*" in
  *" fetch "*) exit 0;;
esac
exec /usr/bin/git "$@"
EOF
chmod +x "$T/stub/"*
export STUB_GH_LOG="$T/gh.log" STUB_ORCA_LOG="$T/orca.log" STUB_GIT_LOG="$T/git.log"
unset STUB_LABELS STUB_PR_JSON STUB_ATTACHMENTS

for p in setup bin shim prechecks automations bots ofs policy; do copy_tree "$D/$p" "$T/template/$p" || exit 2; done
cp "$D/docs/PLAYBOOK.md" "$T/template/docs/PLAYBOOK.md" || exit 2
copy_tree "$D/docs/playbook" "$T/template/docs/playbook" || exit 2
cp "$D/VERSION" "$T/template/VERSION" || exit 2
cat > "$T/template/tests/pass-suite.sh" <<'EOF'
#!/bin/bash
echo "PASS  template test suite"
exit 0
EOF
chmod +x "$T/template/tests/pass-suite.sh"
git_init_fast "$T/template" || exit 2
git -C "$T/template" remote add origin https://github.com/acme/template.git || exit 2
git -C "$T/template" add -A || exit 2
git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qm initial || exit 2

install_base() {
  env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws \
    CHECKOUT_PATH="$T/checkout" CHECKS_RE='^(build|test)' "$T/template/setup/init.sh" </dev/null > "$T/init.log" 2>&1
}
install_base || { cat "$T/init.log" >&2; exit 2; }
copy_tree "$HOME" "$T/basehome" || exit 2
reset_home() { rm -rf "$HOME"; copy_tree "$T/basehome" "$HOME" || exit 2; }
reset_home

# The PR branch changes bin/merge.sh. Main later gets an unrelated bin/lib.sh change and a squash commit for the fix,
# so the merge-base..head diff of the PR still contains only bin/merge.sh while the template checkout at HEAD has both.
git -C "$T/template" checkout -q -b factory/DEV-1 || exit 2
printf '%s\n' '# INSTALL FIX MARKER' >> "$T/template/bin/merge.sh"
git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qam "fix: install marker (DEV-1)" || exit 2
FIX_SHA=$(git -C "$T/template" rev-parse HEAD)
git -C "$T/template" checkout -q main || exit 2
printf '%s\n' '# UNRELATED TEMPLATE CHANGE' >> "$T/template/bin/lib.sh"
git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qam "chore: unrelated template change" || exit 2
printf '0.2.0\n' > "$T/template/VERSION"
printf '%s\n' '# INSTALL FIX MARKER' >> "$T/template/bin/merge.sh"
git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qam "fix: install marker (DEV-1) (#1)" || exit 2
export STUB_PR_JSON
STUB_PR_JSON=$(jq -nc --arg sha "$FIX_SHA" '{baseRefName:"main",headRefName:"factory/DEV-1",headRefOid:$sha,state:"open",title:"fix: install marker (DEV-1)",body:"",url:"https://github.com/acme/template/pull/1"}')

run_install() { "$T/template/bin/install-fix.sh" "$@" > "$T/out" 2> "$T/err"; }

echo "--- safe install, backup, rendering and rollback"
reset_home
cp "$SFT/bin/merge.sh" "$T/merge.before"
cp "$SFT/bin/lib.sh" "$T/lib.before"
cp "$SFT/snapshot/bin/merge.sh" "$T/snapmerge.before"
cp "$SFT/snapshot/manifest.json" "$T/manifest.before"
cp "$SFT/PLAYBOOK.md" "$T/playbook.before"
: > "$STUB_GH_LOG"; : > "$STUB_ORCA_LOG"; : > "$STUB_GIT_LOG"
run_install 1; rc=$?
if [ "$rc" != 0 ]; then cat "$T/err" >&2; fi
ok "install of the PR exits 0" "[ $rc = 0 ]"
ok "only the PR's template file was re-rendered into the live install" "grep -q 'INSTALL FIX MARKER' '$SFT/bin/merge.sh' && grep -q 'INSTALL FIX MARKER' '$SFT/snapshot/bin/merge.sh'"
ok "unchanged template files were not applied" "cmp '$T/lib.before' '$SFT/bin/lib.sh' && ! grep -q 'UNRELATED TEMPLATE CHANGE' '$SFT/bin/lib.sh' && cmp '$T/playbook.before' '$SFT/PLAYBOOK.md'"
ok "the snapshot manifest names the template commit at HEAD" "[ \"\$(jq -r .templateCommit '$SFT/snapshot/manifest.json')\" = \"\$(git -C '$T/template' rev-parse HEAD)\" ]"
ok "selected-subset apply from a newer template version leaves the recorded version unchanged and records no incomplete version while templateCommit advances" "[ \"\$(jq -r .version '$SFT/snapshot/manifest.json')\" = \"\$(sed -n '1p' '$D/VERSION')\" ] && [ \"\$(jq -r .version '$SFT/snapshot/manifest.json')\" = \"\$(jq -r .version '$T/manifest.before')\" ] && [ \"\$(jq -r .incompleteVersion '$SFT/snapshot/manifest.json')\" = '' ] && [ \"\$(sed -n '1p' '$T/template/VERSION')\" = 0.2.0 ] && [ \"\$(jq -r .templateCommit '$SFT/snapshot/manifest.json')\" != \"\$(jq -r .templateCommit '$T/manifest.before')\" ]"
BK=$(sed -n 's/^Backup: //p' "$T/out" | tail -1)
ok "the backup path was printed under backups/install-<stamp>" "[ -n '$BK' ] && [ -d '$BK' ] && case '$BK' in '$SFT'/backups/install-*) true;; *) false;; esac"
ok "the backup holds the changed live file and the prior manifest" "[ -f '$BK/bin/merge.sh' ] && [ -f '$BK/snapshot/manifest.json' ] && cmp '$T/merge.before' '$BK/bin/merge.sh' && cmp '$T/manifest.before' '$BK/snapshot/manifest.json'"
ok "the backup holds only changed files, not unrelated live files" "[ ! -e '$BK/bin/lib.sh' ] && [ ! -e '$BK/PLAYBOOK.md' ]"
ok "a one-line rollback command was printed" "grep -q '^Rollback: cp -pR .*backups/install-' '$T/out' && [ \$(grep -c '^Rollback:' '$T/out') = 1 ]"
RB=$(sed -n 's/^Rollback: //p' "$T/out" | tail -1)
( bash -c "$RB" ) >/dev/null 2>&1; rc=$?
ok "the printed rollback command restores the live files and manifest byte for byte" "[ $rc = 0 ] && cmp '$T/merge.before' '$SFT/bin/merge.sh' && cmp '$T/snapmerge.before' '$SFT/snapshot/bin/merge.sh' && cmp '$T/manifest.before' '$SFT/snapshot/manifest.json'"
ok "the install lock is released after a successful install" "[ ! -d '$SFT/state/locks/install' ]"

echo "--- safety gate: active claim"
reset_home
mkdir -p "$SFT/state/claims/test-app/DEV-9"
printf '%s\n' '{"issue":"DEV-9","repo":"acme/test-app","stage":"claimed"}' > "$SFT/state/claims/test-app/DEV-9/state.json"
run_install 1; rc=$?
ok "refuses while an implementation claim is active" "[ $rc != 0 ] && grep -q 'active claim' '$T/err' && grep -q 'DEV-9' '$T/err'"
ok "active claim refusal writes no backup and changes no live file" "! ls -d '$SFT'/backups/install-* >/dev/null 2>&1 && cmp '$T/merge.before' '$SFT/bin/merge.sh'"
rm -rf "$SFT/state/claims/test-app/DEV-9"
mkdir -p "$SFT/state/claims/test-app/DEV-10"
printf '%s\n' '{"issue":"DEV-10","repo":"acme/test-app","stage":"claiming","kind":"idea"}' > "$SFT/state/claims/test-app/DEV-10/state.json"
run_install 1; rc=$?
ok "refuses while an idea claim is active" "[ $rc != 0 ] && grep -q 'active claim' '$T/err' && grep -q 'DEV-10' '$T/err'"
rm -rf "$SFT/state/claims/test-app/DEV-10"

echo "--- safety gate: held locks"
reset_home
mkdir -p "$SFT/state/locks/merge-queue"
printf '{"owner":"tester","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SFT/state/locks/merge-queue/owner.json"
run_install 1; rc=$?
ok "refuses while the legacy merge-queue lock is held" "[ $rc != 0 ] && grep -q 'lock merge-queue is held' '$T/err' && ! ls -d '$SFT'/backups/install-* >/dev/null 2>&1"
rm -rf "$SFT/state/locks/merge-queue"
mkdir -p "$SFT/state/locks/merge-queue-test-app"
printf '{"owner":"tester","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SFT/state/locks/merge-queue-test-app/owner.json"
run_install 1; rc=$?
ok "refuses while the per-repository merge-queue-test-app lock is held" "[ $rc != 0 ] && grep -q 'lock merge-queue-test-app is held' '$T/err' && ! ls -d '$SFT'/backups/install-* >/dev/null 2>&1"
rm -rf "$SFT/state/locks/merge-queue-test-app"
mkdir -p "$SFT/state/locks/e2e"
printf '{"owner":"tester","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SFT/state/locks/e2e/owner.json"
run_install 1; rc=$?
ok "refuses while the e2e lock is held" "[ $rc != 0 ] && grep -q 'lock e2e is held' '$T/err'"
rm -rf "$SFT/state/locks/e2e"
mkdir -p "$SFT/state/locks/settings"
printf '{"owner":"settings-actor","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SFT/state/locks/settings/owner.json"
run_install 1; rc=$?
ok "refuses while the settings lock is held and names its owner" "[ $rc != 0 ] && grep -q 'lock settings is held by settings-actor' '$T/err' && ! ls -d '$SFT'/backups/install-* >/dev/null 2>&1"
rm -rf "$SFT/state/locks/settings"

echo "--- safety gate: on-disk merge locks with no project selected"
reset_home
env PROJECT_NAME="Other App" GITHUB_REPO=acme/other-app TEAM=ENG LINEAR_WORKSPACE=acme-ws \
  CHECKOUT_PATH="$T/checkout" CHECKS_RE='^(build|test)' "$T/template/setup/init.sh" add-repo </dev/null >"$T/add-repo.log" 2>&1 || { cat "$T/add-repo.log" >&2; exit 2; }
unset FACTORY_PROJECT
mkdir -p "$SFT/state/locks/merge-queue" "$SFT/state/locks/merge-queue-test-app"
printf '{"owner":"legacy-tester","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SFT/state/locks/merge-queue/owner.json"
printf '{"owner":"repo-tester","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SFT/state/locks/merge-queue-test-app/owner.json"
run_install 1; rc=$?
ok "refuses the legacy merge-queue lock itself and names its owner when a per-repository lock also exists" "[ $rc != 0 ] && grep -q 'lock merge-queue is held by legacy-tester' '$T/err' && ! ls -d '$SFT'/backups/install-* >/dev/null 2>&1"
rm -rf "$SFT/state/locks/merge-queue"
run_install 1; rc=$?
ok "refuses a held merge-queue-<slug> lock with no project selected and names it" "[ $rc != 0 ] && grep -q 'lock merge-queue-test-app is held by repo-tester' '$T/err' && ! ls -d '$SFT'/backups/install-* >/dev/null 2>&1"
rm -rf "$SFT/state/locks/merge-queue-test-app"
mkdir -p "$SFT/state/locks/merge-queue"
printf '{"owner":"stale-tester","since":"2000-01-01T00:00:00Z"}\n' > "$SFT/state/locks/merge-queue/owner.json"
run_install 1; rc=$?
ok "a legacy merge-queue directory older than 90 minutes does not block install with no project selected" "[ $rc = 0 ] && grep -q 'INSTALL FIX MARKER' '$SFT/bin/merge.sh'"
rm -rf "$SFT/state/locks/merge-queue"

echo "--- F1 (DEV-596 fix round 1): an owner.json whose since cannot be parsed is held, not a crash, with no project selected"
BKCOUNT_BEFORE=$(ls -d "$SFT"/backups/install-* 2>/dev/null | wc -l | tr -d ' ')
mkdir -p "$SFT/state/locks/merge-queue"
printf '{"owner":"garbled-tester","since":"garbage"}\n' > "$SFT/state/locks/merge-queue/owner.json"
run_install 1; rc=$?
BKCOUNT_AFTER=$(ls -d "$SFT"/backups/install-* 2>/dev/null | wc -l | tr -d ' ')
ok "refuses a fresh unparsable-since legacy merge-queue lock and names its owner, with no shell error in stderr" "[ $rc != 0 ] && grep -q 'lock merge-queue is held by garbled-tester' '$T/err' && ! grep -qi 'syntax error' '$T/err' && [ '$BKCOUNT_AFTER' = '$BKCOUNT_BEFORE' ]"
touch -t 202001010000 "$SFT/state/locks/merge-queue"
run_install 1; rc=$?
ok "an unparsable since older than 90 minutes by directory mtime does not block install, with no shell error" "[ $rc = 0 ] && grep -q 'INSTALL FIX MARKER' '$SFT/bin/merge.sh' && ! grep -qi 'syntax error' '$T/err'"
rm -rf "$SFT/state/locks/merge-queue"

echo "--- approval gate"
reset_home
STUB_LABELS="" run_install 1; rc=$?
ok "refuses without the owner's install-approved label" "[ $rc != 0 ] && grep -q 'owner approval missing' '$T/err' && ! ls -d '$SFT'/backups/install-* >/dev/null 2>&1"
STUB_LABELS="install-approved install-approval-required" run_install 1; rc=$?
ok "install-approval-required blocks even when install-approved is present" "[ $rc != 0 ] && grep -q 'install-approval-required' '$T/err'"
ok "approval refusals change no live file" "cmp '$T/merge.before' '$SFT/bin/merge.sh'"

echo "--- failure rolls back the backup"
reset_home
cat > "$T/template/tests/zz-fail-suite.sh" <<'EOF'
#!/bin/bash
echo "intentional test failure"
exit 1
EOF
chmod +x "$T/template/tests/zz-fail-suite.sh"
run_install 1; rc=$?
rm -f "$T/template/tests/zz-fail-suite.sh"
ok "a failing template test suite makes the install exit nonzero" "[ $rc != 0 ] && grep -q 'FAILED: checks failed' '$T/err' && grep -q 'test suite failed' '$T/err'"
ok "the failing suite output is still shown in stderr" "grep -q 'intentional test failure' '$T/err'"
ok "the failed install restored live files byte for byte" "cmp '$T/merge.before' '$SFT/bin/merge.sh' && ! grep -q 'INSTALL FIX MARKER' '$SFT/bin/merge.sh'"
ok "the failed install restored the snapshot copy and manifest" "cmp '$T/snapmerge.before' '$SFT/snapshot/bin/merge.sh' && cmp '$T/manifest.before' '$SFT/snapshot/manifest.json'"
BK2=$(sed -n 's/^Backup: //p' "$T/out" | tail -1)
ok "the failed install kept its backup and printed the same one-line rollback command" "[ -n '$BK2' ] && [ -d '$BK2' ] && cmp '$T/merge.before' '$BK2/bin/merge.sh' && grep -q '^Rollback: cp -pR .*backups/install-' '$T/out'"
ok "the install lock is released after a failed install" "[ ! -d '$SFT/state/locks/install' ]"

MAIN_M2=$(git -C "$T/template" rev-parse main)
PR_JSON_ORIG="$STUB_PR_JSON"
restore_template() {
  git -C "$T/template" checkout -q main || exit 2
  git -C "$T/template" reset -q --hard "$MAIN_M2" || exit 2
}

echo "--- approval ticket source and PR linkage"
reset_home
STUB_PR_JSON=$(jq -nc --arg sha "$FIX_SHA" '{baseRefName:"main",headRefName:"feature/no-ticket",headRefOid:$sha,state:"open",title:"fix (DEV-1)",body:"Fixes DEV-1",url:"https://github.com/acme/template/pull/1"}')
run_install 1; rc=$?
ok "does not take the approval ticket from PR title or body" "[ $rc != 0 ] && grep -q 'needs a Linear ticket key' '$T/err' && ! ls -d '$SFT'/backups/install-* >/dev/null 2>&1"
run_install 1 DEV-1; rc=$?
if [ "$rc" != 0 ]; then cat "$T/err" >&2; fi
ok "explicit ticket installs when the branch has no ticket" "[ $rc = 0 ]"
reset_home
STUB_ATTACHMENTS="" run_install 1 DEV-1; rc=$?
ok "refuses when the ticket is not linked to the PR" "[ $rc != 0 ] && grep -q 'not linked to PR 1' '$T/err' && ! ls -d '$SFT'/backups/install-* >/dev/null 2>&1"
STUB_ATTACHMENTS="https://github.com/acme/template/pull/99" run_install 1 DEV-1; rc=$?
ok "refuses when the attachment points at another PR" "[ $rc != 0 ] && grep -q 'not linked to PR 1' '$T/err'"
reset_home
STUB_PR_JSON="$PR_JSON_ORIG"
run_install "$FIX_SHA"; rc=$?
ok "commit mode does not take the ticket from the commit message" "[ $rc != 0 ] && grep -q 'commit messages are not trusted' '$T/err'"
reset_home
STUB_PR_JSON="$PR_JSON_ORIG"
run_install 1; rc=$?
ok "first install records the approved head SHA" "[ $rc = 0 ] && jq -e --arg h '$FIX_SHA' '.headSha==\$h and .source==\"pr:1\"' '$SFT/state/install-approvals/DEV-1.json' >/dev/null"
B_SHA=$(git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit-tree "$(git -C "$T/template" rev-parse "$FIX_SHA^{tree}")" -p "$FIX_SHA" -m "fix: second head (DEV-1)")
STUB_PR_JSON=$(jq -nc --arg sha "$B_SHA" '{baseRefName:"main",headRefName:"factory/DEV-1",headRefOid:$sha,state:"open",title:"fix (DEV-1)",body:"",url:"https://github.com/acme/template/pull/1"}')
run_install 1; rc=$?
ok "refuses when the recorded approved head SHA differs" "[ $rc != 0 ] && grep -q 'recorded approved head' '$T/err' && grep -q '$FIX_SHA' '$T/err' && grep -q '$B_SHA' '$T/err'"
STUB_PR_JSON="$PR_JSON_ORIG"

echo "--- install lock held during the install"
reset_home
mkdir -p "$SFT/state/locks/install"
printf '{"owner":"other","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SFT/state/locks/install/owner.json"
run_install 1; rc=$?
ok "refuses while the install lock is held" "[ $rc != 0 ] && grep -q 'lock install is held by other' '$T/err' && ! ls -d '$SFT'/backups/install-* >/dev/null 2>&1"
ok "a held install lock is left for its owner" "[ -d '$SFT/state/locks/install' ]"
rc=0; "$SFT/bin/claimctl.sh" claim DEV-91 > "$T/claimout" 2> "$T/claimerr" || rc=$?
ok "claimctl.sh claim refuses while the install lock is held" "[ $rc = 1 ] && grep -q 'lock install is held' '$T/claimerr' && [ ! -d '$SFT/state/claims/test-app/DEV-91' ]"
jq '.enabled=true' "$SFT/intake-policy.json" > "$T/pol.lock" && mv "$T/pol.lock" "$SFT/intake-policy.json"
rc=0; "$SFT/precheck-intake.sh" > "$T/preout" 2> "$T/preerr" || rc=$?
ok "the intake sweep gate refuses while the install lock is held" "[ $rc = 1 ] && grep -q 'lock install is held' '$T/preerr'"
rc=0; "$SFT/bin/lock.sh" acquire pr-9 remediator > "$T/lockout" 2> "$T/lockerr" || rc=$?
ok "per-PR lock acquisition refuses while the install lock is held" "[ $rc = 1 ] && [ ! -d '$SFT/state/locks/pr-test-app-9' ]"
rc=0; "$SFT/bin/lock.sh" acquire e2e e2e-actor > "$T/lockout" 2> "$T/lockerr" || rc=$?
ok "e2e lock acquisition refuses while the install lock is held" "[ $rc = 1 ] && [ ! -d '$SFT/state/locks/e2e' ]"
rc=0; "$SFT/bin/lock.sh" acquire merge-queue merge-actor > "$T/lockout" 2> "$T/lockerr" || rc=$?
ok "merge-queue lock acquisition refuses while the install lock is held" "[ $rc = 1 ] && [ ! -d '$SFT/state/locks/merge-queue-test-app' ]"
rc=0; "$SFT/bin/lock.sh" acquire settings settings-actor > "$T/lockout" 2> "$T/lockerr" || rc=$?
ok "settings lock acquisition refuses while the install lock is held" "[ $rc = 1 ] && [ ! -d '$SFT/state/locks/settings' ]"
rc=0; "$SFT/bin/lock.sh" with e2e 0 -- touch "$T/should-not-run" > "$T/without" 2> "$T/witherr" || rc=$?
ok "with-lock e2e does not run its command while the install lock is held" "[ $rc = 75 ] && [ ! -e '$T/should-not-run' ]"
rm -rf "$SFT/state/locks/install"
rc=0; "$SFT/bin/lock.sh" acquire pr-9 remediator >/dev/null 2>&1 || rc=$?
ok "per-PR lock acquisition works again after the install lock is released" "[ $rc = 0 ] && [ -d '$SFT/state/locks/pr-test-app-9' ]"
"$SFT/bin/lock.sh" release pr-9

echo "--- safety gate: per-PR locks"
reset_home
mkdir -p "$SFT/state/locks/pr-test-app-7"
printf '{"owner":"remediator","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SFT/state/locks/pr-test-app-7/owner.json"
run_install 1; rc=$?
ok "refuses while a per-PR lock is held" "[ $rc != 0 ] && grep -q 'lock pr-test-app-7 is held by remediator' '$T/err' && ! ls -d '$SFT'/backups/install-* >/dev/null 2>&1"
rm -rf "$SFT/state/locks/pr-test-app-7"
mkdir -p "$SFT/state/locks/pr-other-app-3"
printf '{"owner":"other","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SFT/state/locks/pr-other-app-3/owner.json"
run_install 1; rc=$?
ok "refuses for per-PR locks across projects" "[ $rc != 0 ] && grep -q 'lock pr-other-app-3 is held' '$T/err'"
rm -rf "$SFT/state/locks/pr-other-app-3"

echo "--- post-apply lock acquisition is excluded during an install"
reset_home
cat > "$T/template/tests/zz-lock-acquire-suite.sh" <<'EOF'
#!/bin/bash
SFT="$HOME/.orca/software-factory"
for spec in "pr-77 per-pr" "e2e e2e"; do
  set -- $spec
  name=$1; label=$2
  if "$SFT/bin/lock.sh" acquire "$name" post-apply >/dev/null 2>&1; then
    echo "unexpectedly acquired $label lock during install"
    exit 1
  fi
done
[ ! -d "$SFT/state/locks/pr-test-app-77" ] || { echo "per-PR lock directory was created during install"; exit 1; }
[ ! -d "$SFT/state/locks/e2e" ] || { echo "e2e lock directory was created during install"; exit 1; }
"$SFT/bin/lock.sh" show install >/dev/null 2>&1 || { echo "install lock not held during post-apply suite"; exit 1; }
exit 0
EOF
chmod +x "$T/template/tests/zz-lock-acquire-suite.sh"
run_install 1; rc=$?
rm -f "$T/template/tests/zz-lock-acquire-suite.sh"
if [ "$rc" != 0 ]; then cat "$T/err" >&2; fi
ok "a post-apply suite cannot acquire per-PR or e2e locks while the install lock is held" "[ $rc = 0 ]"
ok "the post-apply suite left no per-PR or e2e lock behind" "[ ! -d '$SFT/state/locks/pr-test-app-77' ] && [ ! -d '$SFT/state/locks/e2e' ]"
ok "the install lock is released after the post-apply suite" "[ ! -d '$SFT/state/locks/install' ]"

echo "--- template suites run through with-check.sh with FACTORY_SF unset"
reset_home
restore_template
cat > "$T/template/tests/zz-wrapper-suite.sh" <<'EOF'
#!/bin/bash
[ -z "${FACTORY_SF+x}" ] || { echo "FACTORY_SF is set inside the suite"; exit 1; }
case "${FACTORY_CHECK_TICKET:-}" in
  */state/checks/*.json) ;;
  *) echo "suite did not run through with-check.sh"; exit 1;;
esac
[ -f "$FACTORY_CHECK_TICKET" ] || { echo "the check ticket is missing"; exit 1; }
exit 0
EOF
chmod +x "$T/template/tests/zz-wrapper-suite.sh"
STUB_PR_JSON="$PR_JSON_ORIG"
run_install 1; rc=$?
rm -f "$T/template/tests/zz-wrapper-suite.sh"
if [ "$rc" != 0 ]; then cat "$T/err" >&2; fi
ok "template suites run through with-check.sh with FACTORY_SF unset" "[ $rc = 0 ]"
ok "no check tickets are left in the live target after the template suites" "[ -z \"\$(ls '$SFT/state/checks'/*.json 2>/dev/null)\" ]"
restore_template

echo "--- template suite loop skips wrapper suites and runs their parts"
reset_home
STUB_PR_JSON="$PR_JSON_ORIG"
rm -f "$T/wrap-part-ran"
cat > "$T/template/tests/zz-part-suite.sh" <<EOF
#!/bin/bash
touch "$T/wrap-part-ran"
echo "PASS  wrapper part ran"
exit 0
EOF
printf '#!/bin/bash\n# suite-parts: zz-part-suite.sh\necho "wrapper should have been skipped"\nexit 1\n' > "$T/template/tests/zz-wrapper-suite.sh"
chmod +x "$T/template/tests/zz-part-suite.sh" "$T/template/tests/zz-wrapper-suite.sh"
run_install 1; rc=$?
rm -f "$T/template/tests/zz-part-suite.sh" "$T/template/tests/zz-wrapper-suite.sh"
if [ "$rc" != 0 ]; then cat "$T/err" >&2; fi
ok "template suite loop skips wrapper suites and runs their parts" "[ $rc = 0 ] && [ -f '$T/wrap-part-ran' ] && ! grep -q 'wrapper should have been skipped' '$T/out' '$T/err'"
restore_template

echo "--- the install lock is refreshed while a template suite waits in the check queue"
reset_home
restore_template
STUB_PR_JSON="$PR_JSON_ORIG"
jq '.limits.maxConcurrentChecks = 1' "$SFT/intake-policy.json" > "$T/pol.refresh" && mv "$T/pol.refresh" "$SFT/intake-policy.json"
: > "$T/hold.started"
FACTORY_SF="$SFT" FACTORY_CHECK_POLL_SECONDS=0.05 "$SFT/bin/with-check.sh" -- bash -c 'touch "$1"; while [ ! -e "$2" ]; do sleep 0.05; done' _ "$T/hold.started" "$T/hold.release" >/dev/null 2>"$T/hold.err" &
hold_pid=$!
wait_for 5 test -f "$T/hold.started"
FACTORY_INSTALL_LOCK_REFRESH_SECONDS=1 "$T/template/bin/install-fix.sh" 1 >"$T/out" 2>"$T/err" &
install_pid=$!
two_tickets() { [ "$(ls "$SFT/state/checks"/*.json 2>/dev/null | wc -l | tr -d ' ')" = 2 ]; }
ok "refresh: the install lock is held while its suite waits in the check queue" "wait_for 30 two_tickets && [ -f '$SFT/state/locks/install/owner.json' ]"
since1=$(jq -r .since "$SFT/state/locks/install/owner.json" 2>/dev/null || true)
since_refreshed() { [ -n "$1" ] && [ "$(jq -r .since "$SFT/state/locks/install/owner.json" 2>/dev/null)" != "$1" ]; }
ok "refresh: the install lock since time is updated while one wait continues" "wait_for 5 since_refreshed '$since1'"
: > "$T/hold.release"
wait "$hold_pid" 2>/dev/null || true
rc=0; wait "$install_pid" || rc=$?
if [ "$rc" != 0 ]; then cat "$T/err" >&2; fi
ok "refresh: the install finishes after the wait and releases the lock" "[ '$rc' = 0 ] && [ ! -d '$SFT/state/locks/install' ]"

echo "--- killing the installer stops its install lock refresh heartbeat"
reset_home
restore_template
STUB_PR_JSON="$PR_JSON_ORIG"
jq '.limits.maxConcurrentChecks = 1' "$SFT/intake-policy.json" > "$T/pol.refresh2" && mv "$T/pol.refresh2" "$SFT/intake-policy.json"
: > "$T/hold2.started"
FACTORY_SF="$SFT" FACTORY_CHECK_POLL_SECONDS=0.05 "$SFT/bin/with-check.sh" -- bash -c 'touch "$1"; while [ ! -e "$2" ]; do sleep 0.05; done' _ "$T/hold2.started" "$T/hold2.release" >/dev/null 2>"$T/hold2.err" &
hold2_pid=$!
wait_for 5 test -f "$T/hold2.started"
FACTORY_INSTALL_LOCK_REFRESH_SECONDS=1 "$T/template/bin/install-fix.sh" 1 >"$T/out2" 2>"$T/err2" &
kill_install_pid=$!
two_tickets2() { [ "$(ls "$SFT/state/checks"/*.json 2>/dev/null | wc -l | tr -d ' ')" = 2 ]; }
ok "kill test: the installer holds the install lock while its suite waits in the check queue" "wait_for 30 two_tickets2 && [ -f '$SFT/state/locks/install/owner.json' ]"
since_before=$(jq -r .since "$SFT/state/locks/install/owner.json" 2>/dev/null || true)
since_changed() { [ -n "$1" ] && [ "$(jq -r .since "$SFT/state/locks/install/owner.json" 2>/dev/null)" != "$1" ]; }
ok "kill test: the install lock refresh heartbeat is running" "wait_for 5 since_changed '$since_before'"
hb_pid=$(LC_ALL=C ps -e -o pid=,ppid=,args= 2>/dev/null | awk -v p="$kill_install_pid" '$2==p && /install-fix\.sh/ {print $1; exit}')
ok "kill test: the install lock refresh subshell is a child of the installer" "[ -n '$hb_pid' ]"
kill -KILL "$kill_install_pid" 2>/dev/null || true
wait "$kill_install_pid" 2>/dev/null || true
pid_gone() { ! kill -0 "$1" 2>/dev/null; }
no_check_tickets() { [ -z "$(ls "$SFT/state/checks"/*.json 2>/dev/null)" ]; }
ok "kill test: the orphaned refresh subshell exits after the installer is killed" "wait_for 5 pid_gone '$hb_pid'"
since_final=$(jq -r .since "$SFT/state/locks/install/owner.json" 2>/dev/null || true)
ok "kill test: the install lock since time stops advancing after the installer dies" "[ -n '$since_final' ] && ! wait_for 2 since_changed '$since_final'"
: > "$T/hold2.release"
wait "$hold2_pid" 2>/dev/null || true
ok "kill test: the orphaned suite waiter finishes and leaves no check ticket" "wait_for 10 no_check_tickets"
rm -rf "$SFT/state/locks/install"

echo "--- merged PR with a merge commit"
reset_home
restore_template
git -C "$T/template" checkout -q -b factory/DEV-2 main || exit 2
printf '%s\n' '# MERGE COMMIT MARKER' >> "$T/template/bin/finish.sh"
git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qam "fix: merge commit marker (DEV-2)" || exit 2
M_HEAD=$(git -C "$T/template" rev-parse HEAD)
git -C "$T/template" checkout -q main || exit 2
git -C "$T/template" -c user.name=Test -c user.email=test@example.com merge -q --no-ff -m "Merge factory/DEV-2" factory/DEV-2 || exit 2
M_COMMIT=$(git -C "$T/template" rev-parse HEAD)
STUB_PR_JSON=$(jq -nc --arg sha "$M_HEAD" --arg mc "$M_COMMIT" '{baseRefName:"main",headRefName:"factory/DEV-2",headRefOid:$sha,state:"merged",mergeCommitSha:$mc,title:"fix (DEV-2)",body:"",url:"https://github.com/acme/template/pull/1"}')
run_install 1 DEV-2; rc=$?
if [ "$rc" != 0 ]; then cat "$T/err" >&2; fi
ok "a PR merged with a merge commit installs its changed files" "[ $rc = 0 ] && grep -q 'MERGE COMMIT MARKER' '$SFT/bin/finish.sh'"
reset_home
STUB_PR_JSON=$(jq -nc --arg sha "$M_HEAD" '{baseRefName:"main",headRefName:"factory/DEV-2",headRefOid:$sha,state:"merged",title:"fix (DEV-2)",body:"",url:"https://github.com/acme/template/pull/1"}')
run_install 1 DEV-2; rc=$?
if [ "$rc" != 0 ]; then cat "$T/err" >&2; fi
ok "a merged PR resolves changes when mergeCommitSha is absent" "[ $rc = 0 ] && grep -q 'MERGE COMMIT MARKER' '$SFT/bin/finish.sh'"
restore_template
git -C "$T/template" branch -q -D factory/DEV-2

echo "--- merged PR with a fast-forward"
reset_home
restore_template
git -C "$T/template" checkout -q -b factory/DEV-3 main || exit 2
printf '%s\n' '# FAST FORWARD MARKER' >> "$T/template/bin/finish.sh"
git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qam "fix: fast forward marker (DEV-3)" || exit 2
FF_HEAD=$(git -C "$T/template" rev-parse HEAD)
git -C "$T/template" checkout -q main || exit 2
git -C "$T/template" merge -q --ff-only factory/DEV-3 || exit 2
STUB_PR_JSON=$(jq -nc --arg sha "$FF_HEAD" '{baseRefName:"main",headRefName:"factory/DEV-3",headRefOid:$sha,state:"merged",title:"fix (DEV-3)",body:"",url:"https://github.com/acme/template/pull/1"}')
run_install 1 DEV-3; rc=$?
if [ "$rc" != 0 ]; then cat "$T/err" >&2; fi
ok "a fast-forward merged PR installs its changed files" "[ $rc = 0 ] && grep -q 'FAST FORWARD MARKER' '$SFT/bin/finish.sh'"
restore_template
git -C "$T/template" branch -q -D factory/DEV-3

echo "--- additive fix (new file only)"
reset_home
restore_template
git -C "$T/template" checkout -q -b factory/DEV-4 main || exit 2
printf '%s\n' '#!/bin/bash' 'echo new fix' > "$T/template/bin/new-fix.sh"
git -C "$T/template" add bin/new-fix.sh || exit 2
git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qm "fix: add new file (DEV-4)" || exit 2
NEW_HEAD=$(git -C "$T/template" rev-parse HEAD)
STUB_PR_JSON=$(jq -nc --arg sha "$NEW_HEAD" '{baseRefName:"main",headRefName:"factory/DEV-4",headRefOid:$sha,state:"open",title:"fix (DEV-4)",body:"",url:"https://github.com/acme/template/pull/1"}')
run_install 1 DEV-4; rc=$?
if [ "$rc" != 0 ]; then cat "$T/err" >&2; fi
ok "a new-file-only fix creates the snapshot backup folder and exits 0" "[ $rc = 0 ]"
ok "the new file is installed into the live factory" "[ -x '$SFT/bin/new-fix.sh' ] && [ -f '$SFT/snapshot/bin/new-fix.sh' ]"
BK_NEW=$(sed -n 's/^Backup: //p' "$T/out" | tail -1)
ok "the backup holds the prior manifest for a new-file-only fix" "[ -n '$BK_NEW' ] && [ -f '$BK_NEW/snapshot/manifest.json' ] && cmp '$T/manifest.before' '$BK_NEW/snapshot/manifest.json'"
RB_NEW=$(sed -n 's/^Rollback: //p' "$T/out" | tail -1)
( bash -c "$RB_NEW" ) >/dev/null 2>&1; rc=$?
ok "the rollback removes the newly added live and snapshot files" "[ $rc = 0 ] && [ ! -e '$SFT/bin/new-fix.sh' ] && [ ! -e '$SFT/snapshot/bin/new-fix.sh' ] && cmp '$T/manifest.before' '$SFT/snapshot/manifest.json'"
restore_template
git -C "$T/template" branch -q -D factory/DEV-4

echo "--- staging-only forge helpers stay out of the upgrade set"
reset_home
restore_template
rm -f "$SFT/bin/forge-gitlab.sh" "$SFT/snapshot/bin/forge-gitlab.sh"
jq 'del(.files["bin/forge-gitlab.sh"])' "$SFT/snapshot/manifest.json" > "$T/man.tmp" && mv "$T/man.tmp" "$SFT/snapshot/manifest.json"
STUB_PR_JSON="$PR_JSON_ORIG"
run_install 1; rc=$?
if [ "$rc" != 0 ]; then cat "$T/err" >&2; fi
ok "an unrelated fix still installs when an old snapshot lacks a forge helper" "[ $rc = 0 ] && grep -q 'INSTALL FIX MARKER' '$SFT/bin/merge.sh'"
ok "the staging-only forge helper is not installed" "[ ! -e '$SFT/bin/forge-gitlab.sh' ] && [ ! -e '$SFT/snapshot/bin/forge-gitlab.sh' ] && ! jq -e '.files|has(\"bin/forge-gitlab.sh\")' '$SFT/snapshot/manifest.json' >/dev/null"
RB6=$(sed -n 's/^Rollback: //p' "$T/out" | tail -1)
( bash -c "$RB6" ) >/dev/null 2>&1; rc=$?
ok "rollback does not leave the staging-only helper behind" "[ $rc = 0 ] && [ ! -e '$SFT/bin/forge-gitlab.sh' ] && [ ! -e '$SFT/snapshot/bin/forge-gitlab.sh' ]"

echo "--- changelog entry files are ignored instead of refused"
reset_home
restore_template
git -C "$T/template" checkout -q -b factory/DEV-8 main || exit 2
printf '%s\n' '# CHANGELOG FIX MARKER' >> "$T/template/bin/lib.sh"
mkdir -p "$T/template/changelog.d"
printf '%s\n' '### Added' '' '- changelog entry marker.' > "$T/template/changelog.d/DEV-900.md"
git -C "$T/template" add bin/lib.sh changelog.d/DEV-900.md || exit 2
git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qm "fix: changelog entry ignored (DEV-8)" || exit 2
CL_HEAD=$(git -C "$T/template" rev-parse HEAD)
STUB_PR_JSON=$(jq -nc --arg sha "$CL_HEAD" '{baseRefName:"main",headRefName:"factory/DEV-8",headRefOid:$sha,state:"open",title:"fix: changelog entry ignored (DEV-8)",body:"",url:"https://github.com/acme/template/pull/1"}')
run_install 1 DEV-8; rc=$?
if [ "$rc" != 0 ]; then cat "$T/err" >&2; fi
ok "a fix that changes bin/lib.sh and adds changelog.d/DEV-900.md installs the code file" "[ $rc = 0 ] && grep -q 'CHANGELOG FIX MARKER' '$SFT/bin/lib.sh'"
ok "the changelog entry file is ignored by the installer" "[ ! -e '$SFT/changelog.d/DEV-900.md' ] && [ ! -e '$SFT/snapshot/changelog.d/DEV-900.md' ]"
restore_template
git -C "$T/template" branch -q -D factory/DEV-8

echo "--- playbook topic file fix installs to playbook/"
reset_home
restore_template
cp "$SFT/playbook/merge.md" "$T/live-merge.before"
cp "$SFT/snapshot/playbook/merge.md" "$T/snap-merge.before"
cp "$SFT/playbook/events.md" "$T/live-events.before"
cp "$SFT/snapshot/playbook/events.md" "$T/snap-events.before"
cp "$SFT/PLAYBOOK.md" "$T/live-playbook.before"
git -C "$T/template" checkout -q -b factory/DEV-10 main || exit 2
printf '%s\n' '# PLAYBOOK TOPIC FIX MARKER' >> "$T/template/docs/playbook/merge.md"
git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qam "docs: playbook topic marker (DEV-10)" || exit 2
TOPIC_HEAD=$(git -C "$T/template" rev-parse HEAD)
STUB_PR_JSON=$(jq -nc --arg sha "$TOPIC_HEAD" '{baseRefName:"main",headRefName:"factory/DEV-10",headRefOid:$sha,state:"open",title:"docs: playbook topic marker (DEV-10)",body:"",url:"https://github.com/acme/template/pull/1"}')
run_install 1 DEV-10; rc=$?
if [ "$rc" != 0 ]; then cat "$T/err" >&2; fi
ok "a fix touching docs/playbook/*.md exits 0" "[ $rc = 0 ]"
ok "the changed playbook topic file lands at playbook/merge.md and refreshes its snapshot" "grep -q 'PLAYBOOK TOPIC FIX MARKER' '$SFT/playbook/merge.md' && grep -q 'PLAYBOOK TOPIC FIX MARKER' '$SFT/snapshot/playbook/merge.md'"
ok "unrelated topic files and PLAYBOOK.md stay untouched" "cmp '$T/live-events.before' '$SFT/playbook/events.md' && cmp '$T/snap-events.before' '$SFT/snapshot/playbook/events.md' && cmp '$T/live-playbook.before' '$SFT/PLAYBOOK.md'"
BK_TOPIC=$(sed -n 's/^Backup: //p' "$T/out" | tail -1)
ok "the backup holds the changed topic file and not unrelated topic files or PLAYBOOK.md" "[ -n '$BK_TOPIC' ] && [ -f '$BK_TOPIC/playbook/merge.md' ] && cmp '$T/live-merge.before' '$BK_TOPIC/playbook/merge.md' && [ ! -e '$BK_TOPIC/playbook/events.md' ] && [ ! -e '$BK_TOPIC/PLAYBOOK.md' ]"
RB_TOPIC=$(sed -n 's/^Rollback: //p' "$T/out" | tail -1)
( bash -c "$RB_TOPIC" ) >/dev/null 2>&1; rc=$?
ok "the rollback restores the changed playbook topic file and its snapshot" "[ $rc = 0 ] && cmp '$T/live-merge.before' '$SFT/playbook/merge.md' && cmp '$T/snap-merge.before' '$SFT/snapshot/playbook/merge.md'"
restore_template
git -C "$T/template" branch -q -D factory/DEV-10

echo "--- installed-layout playbook path fix applies the changed file"
reset_home
restore_template
cp "$SFT/playbook/merge.md" "$T/live-merge.before"
cp "$SFT/snapshot/playbook/merge.md" "$T/snap-merge.before"
git -C "$T/template" checkout -q -b factory/DEV-11 main || exit 2
mkdir -p "$T/template/playbook" || exit 2
cp "$T/template/docs/playbook/merge.md" "$T/template/playbook/merge.md" || exit 2
printf '%s\n' '# INSTALLED LAYOUT TOPIC MARKER' >> "$T/template/playbook/merge.md"
git -C "$T/template" add playbook/merge.md || exit 2
git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qm "docs: installed layout topic marker (DEV-11)" || exit 2
INSTALLED_HEAD=$(git -C "$T/template" rev-parse HEAD)
STUB_PR_JSON=$(jq -nc --arg sha "$INSTALLED_HEAD" '{baseRefName:"main",headRefName:"factory/DEV-11",headRefOid:$sha,state:"open",title:"docs: installed layout topic marker (DEV-11)",body:"",url:"https://github.com/acme/template/pull/1"}')
run_install 1 DEV-11; rc=$?
if [ "$rc" != 0 ]; then cat "$T/err" >&2; fi
ok "a fix touching installed-layout playbook/*.md exits 0" "[ $rc = 0 ]"
ok "the changed installed-layout topic file lands at playbook/merge.md and refreshes its snapshot" "grep -q 'INSTALLED LAYOUT TOPIC MARKER' '$SFT/playbook/merge.md' && grep -q 'INSTALLED LAYOUT TOPIC MARKER' '$SFT/snapshot/playbook/merge.md'"
BK_INSTALLED=$(sed -n 's/^Backup: //p' "$T/out" | tail -1)
ok "the backup holds the prior installed-layout topic file" "[ -n '$BK_INSTALLED' ] && [ -f '$BK_INSTALLED/playbook/merge.md' ] && cmp '$T/live-merge.before' '$BK_INSTALLED/playbook/merge.md'"
restore_template
git -C "$T/template" branch -q -D factory/DEV-11

echo "--- a path outside the installer ownership is refused"
reset_home
restore_template
git -C "$T/template" checkout -q -b factory/DEV-9 main || exit 2
printf '%s\n' 'outside file marker' > "$T/template/outside.txt"
git -C "$T/template" add outside.txt || exit 2
git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qm "fix: outside file (DEV-9)" || exit 2
OUT_HEAD=$(git -C "$T/template" rev-parse HEAD)
STUB_PR_JSON=$(jq -nc --arg sha "$OUT_HEAD" '{baseRefName:"main",headRefName:"factory/DEV-9",headRefOid:$sha,state:"open",title:"fix: outside file (DEV-9)",body:"",url:"https://github.com/acme/template/pull/1"}')
run_install 1 DEV-9; rc=$?
ok "a fix changing a path outside the ownership list is refused" "[ $rc != 0 ] && grep -q \"outside the installer's ownership: outside.txt\" '$T/err' && [ ! -e '$SFT/outside.txt' ] && ! ls -d '$SFT'/backups/install-* >/dev/null 2>&1"
restore_template
git -C "$T/template" branch -q -D factory/DEV-9

echo "--- a dead leftover record does not block the install"
reset_home
restore_template
STUB_PR_JSON="$PR_JSON_ORIG"
printf '%s\n' '{"pid":5000095,"startedAt":"Thu Jan  1 00:00:00 1970","script":"dead-leftover.sh","at":"x"}' > "$SFT/state/running/5000095.json"
run_install 1; rc=$?
if [ "$rc" != 0 ]; then cat "$T/err" >&2; fi
ok "a dead leftover record does not block the install" "[ $rc = 0 ] && grep -q 'INSTALL FIX MARKER' '$SFT/bin/merge.sh'"
rm -f "$SFT/state/running/5000095.json"

echo "--- a live recorded script refuses the install before any change"
reset_home
restore_template
STUB_PR_JSON="$PR_JSON_ORIG"
cp "$SFT/bin/merge.sh" "$T/merge.runbefore"
sleep 30 & wpid=$!
wstart=$(LC_ALL=C TZ=UTC0 ps -o lstart= -p "$wpid" 2>/dev/null | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
jq -nc --argjson pid "$wpid" --arg startedAt "$wstart" --arg script "watchdog.sh" --arg at "$(date -u +%FT%TZ)" \
  '{pid:$pid,startedAt:$startedAt,script:$script,at:$at}' > "$SFT/state/running/$wpid.json"
run_install 1; rc=$?
kill "$wpid" 2>/dev/null; wait "$wpid" 2>/dev/null || true
rm -f "$SFT/state/running/$wpid.json"
ok "a live recorded watchdog.sh refuses the install with exit 1 and names it" "[ $rc = 1 ] && grep -q 'running work found' '$T/err' && grep -q 'watchdog.sh' '$T/err'"
ok "the live script refusal prints no FAILED, restored or Rollback line and leaves no install backup" "! grep -Eq 'FAILED|restored|Rollback:' '$T/out' '$T/err' && ! ls -d '$SFT'/backups/install-* >/dev/null 2>&1"
ok "the live script refusal writes no approval record and leaves bin/merge.sh unchanged" "[ ! -e '$SFT/state/install-approvals/DEV-1.json' ] && cmp -s '$T/merge.runbefore' '$SFT/bin/merge.sh' && [ ! -e '$SFT/state/replacing.json' ]"
ok "the live script refusal releases the install lock" "[ ! -d '$SFT/state/locks/install' ]"

echo "--- a script that starts before the upgrade refuses the install without a rollback"
reset_home
restore_template
STUB_PR_JSON="$PR_JSON_ORIG"
cp "$SFT/bin/merge.sh" "$T/merge.racebefore"
cp "$SFT/bin/claimctl.sh" "$SFT/bin/claimctl.real"
cat > "$T/claimctl-wrap.sh" <<'EOF'
#!/bin/bash
if [ "$1" = "active" ] && [ "$2" = "all" ]; then
  n=0
  [ -f "$RACE_COUNT" ] && n=$(cat "$RACE_COUNT")
  n=$((n + 1))
  printf '%s\n' "$n" > "$RACE_COUNT"
  if [ "$n" = 2 ]; then
    sleep 30 >/dev/null 2>&1 </dev/null &
    rp=$!
    rs=$(LC_ALL=C TZ=UTC0 ps -o lstart= -p "$rp" 2>/dev/null | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    printf '%s\n' "$rp" > "$RACE_PID"
    jq -nc --argjson pid "$rp" --arg startedAt "$rs" --arg script "cleanup.sh" --arg at "$(date -u +%FT%TZ)" \
      '{pid:$pid,startedAt:$startedAt,script:$script,at:$at}' > "$RACE_SFT/state/running/$rp.json"
  fi
fi
exec "$RACE_REAL_CLAIMCTL" "$@"
EOF
cp "$T/claimctl-wrap.sh" "$SFT/bin/claimctl.sh"
chmod +x "$SFT/bin/claimctl.sh"
rm -f "$T/race.count" "$T/race.pid"
RACE_COUNT="$T/race.count" RACE_PID="$T/race.pid" RACE_SFT="$SFT" RACE_REAL_CLAIMCTL="$SFT/bin/claimctl.real" run_install 1; rc=$?
race_pid=$(cat "$T/race.pid" 2>/dev/null || true)
ok "a script started before the upgrade makes the install refuse with exit 1 and name it" "[ $rc = 1 ] && grep -q 'running work found' '$T/err' && grep -q 'cleanup.sh' '$T/err'"
ok "the late script refusal prints no FAILED, restored or Rollback line and leaves no install or upgrade backup" "! grep -Eq 'FAILED|restored|Rollback:' '$T/out' '$T/err' && ! ls -d '$SFT'/backups/install-* >/dev/null 2>&1 && ! ls -d '$SFT'/backups/upgrade-* >/dev/null 2>&1"
ok "the late script refusal leaves bin/merge.sh unchanged, no marker and releases the install lock" "cmp -s '$T/merge.racebefore' '$SFT/bin/merge.sh' && [ ! -e '$SFT/state/replacing.json' ] && [ ! -d '$SFT/state/locks/install' ]"
if [ -n "$race_pid" ]; then kill "$race_pid" 2>/dev/null || true; fi
i=0; while [ -n "$race_pid" ] && kill -0 "$race_pid" 2>/dev/null && [ "$i" -lt 100 ]; do sleep 0.05; i=$((i+1)); done
if [ -f "$SFT/bin/claimctl.real" ]; then
  cp -p "$SFT/bin/claimctl.real" "$SFT/bin/claimctl.sh" || exit 2
  chmod +x "$SFT/bin/claimctl.sh"
  rm -f "$SFT/bin/claimctl.real"
fi
run_install 1; rc=$?
if [ "$rc" != 0 ]; then cat "$T/err" >&2; fi
ok "after the late script ends and with the dead leftover record gone a second run installs the fix" "[ $rc = 0 ] && grep -q 'INSTALL FIX MARKER' '$SFT/bin/merge.sh'"

echo "--- a fix that bumps a compatibility number still refuses while a recorded script runs"
reset_home
restore_template
git -C "$T/template" checkout -q -b factory/DEV-12 main || exit 2
sed 's/^FACTORY_COMPAT_RECORDS=.*/FACTORY_COMPAT_RECORDS=2/' "$T/template/bin/lib.sh" > "$T/lib.compat.tmp"
cp "$T/lib.compat.tmp" "$T/template/bin/lib.sh"
git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qam "fix: bump records compatibility (DEV-12)" || exit 2
COMPAT_HEAD=$(git -C "$T/template" rev-parse HEAD)
STUB_PR_JSON=$(jq -nc --arg sha "$COMPAT_HEAD" '{baseRefName:"main",headRefName:"factory/DEV-12",headRefOid:$sha,state:"open",title:"fix: bump records compatibility (DEV-12)",body:"",url:"https://github.com/acme/template/pull/1"}')
cp "$SFT/bin/lib.sh" "$T/lib.compat.before"
cp "$SFT/bin/merge.sh" "$T/merge.compat.before"
sleep 30 & compat_wpid=$!
compat_wstart=$(LC_ALL=C TZ=UTC0 ps -o lstart= -p "$compat_wpid" 2>/dev/null | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
jq -nc --argjson pid "$compat_wpid" --arg startedAt "$compat_wstart" --arg script "compat-watchdog.sh" --arg at "$(date -u +%FT%TZ)" \
  '{pid:$pid,startedAt:$startedAt,script:$script,at:$at}' > "$SFT/state/running/$compat_wpid.json"
run_install 1 DEV-12; rc=$?
kill "$compat_wpid" 2>/dev/null; wait "$compat_wpid" 2>/dev/null || true
rm -f "$SFT/state/running/$compat_wpid.json"
ok "a compatibility bump while a recorded script runs refuses with exit 1 and names it" "[ $rc = 1 ] && grep -q 'running work found' '$T/err' && grep -q 'compat-watchdog.sh' '$T/err'"
ok "the compatibility bump refusal changes no file and leaves no install backup, approval record or lock" "! grep -Eq 'FAILED|restored|Rollback:' '$T/out' '$T/err' && ! ls -d '$SFT'/backups/install-* >/dev/null 2>&1 && [ ! -e '$SFT/state/install-approvals/DEV-12.json' ] && cmp -s '$T/lib.compat.before' '$SFT/bin/lib.sh' && cmp -s '$T/merge.compat.before' '$SFT/bin/merge.sh' && [ ! -d '$SFT/state/locks/install' ]"

REAL_LS=$(command -v ls)
mkdir -p "$T/compat-lsbin"
cat > "$T/compat-lsbin/ls" <<'EOF'
#!/bin/bash
if [ "$*" = "-A $LS_SFT/state/running" ]; then
  n=0
  [ -f "$LS_COUNT" ] && n=$(cat "$LS_COUNT")
  n=$((n + 1))
  printf '%s\n' "$n" > "$LS_COUNT"
  if [ "$n" = "$LS_TRIGGER" ]; then
    sleep 30 >/dev/null 2>&1 </dev/null &
    rp=$!
    rs=$(LC_ALL=C TZ=UTC0 ps -o lstart= -p "$rp" 2>/dev/null | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    printf '%s\n' "$rp" > "$LS_PID"
    jq -nc --argjson pid "$rp" --arg startedAt "$rs" --arg script "compat-late.sh" --arg at "$(date -u +%FT%TZ)" \
      '{pid:$pid,startedAt:$startedAt,script:$script,at:$at}' > "$LS_SFT/state/running/$rp.json"
  fi
fi
exec "$LS_REAL" "$@"
EOF
chmod +x "$T/compat-lsbin/ls"

echo "--- a compatibility bump still checks the records just before the upgrade"
reset_home
rm -f "$T/compat-ls.count" "$T/compat-ls.pid"
cp "$SFT/bin/lib.sh" "$T/lib.compat.before"
cp "$SFT/bin/merge.sh" "$T/merge.compat.before"
LS_TRIGGER=2 LS_COUNT="$T/compat-ls.count" LS_PID="$T/compat-ls.pid" LS_SFT="$SFT" LS_REAL="$REAL_LS" PATH="$T/compat-lsbin:$PATH" run_install 1 DEV-12; rc=$?
compat_late_pid=$(cat "$T/compat-ls.pid" 2>/dev/null || true)
ok "a script that appears after the first gate still refuses under a compatibility bump" "[ $rc = 1 ] && grep -q 'running work found' '$T/err' && grep -q 'compat-late.sh' '$T/err'"
ok "the late compatibility refusal changes no file and removes the install backup and lock" "! grep -Eq 'FAILED|restored|Rollback:' '$T/out' '$T/err' && ! ls -d '$SFT'/backups/install-* >/dev/null 2>&1 && ! ls -d '$SFT'/backups/upgrade-* >/dev/null 2>&1 && cmp -s '$T/lib.compat.before' '$SFT/bin/lib.sh' && [ ! -e '$SFT/state/replacing.json' ] && [ ! -d '$SFT/state/locks/install' ]"
if [ -n "$compat_late_pid" ]; then kill "$compat_late_pid" 2>/dev/null || true; fi

echo "--- the staged upgrade checks the records in strict mode just before replacing files"
reset_home
rm -f "$T/compat-ls.count" "$T/compat-ls.pid"
cp "$SFT/bin/lib.sh" "$T/lib.compat.before"
cp "$SFT/bin/merge.sh" "$T/merge.compat.before"
LS_TRIGGER=3 LS_COUNT="$T/compat-ls.count" LS_PID="$T/compat-ls.pid" LS_SFT="$SFT" LS_REAL="$REAL_LS" PATH="$T/compat-lsbin:$PATH" run_install 1 DEV-12; rc=$?
compat_stage_pid=$(cat "$T/compat-ls.pid" 2>/dev/null || true)
ok "a script that appears during the staged upgrade scan still refuses under a compatibility bump" "[ $rc = 1 ] && grep -q 'running work found' '$T/err' && grep -q 'compat-late.sh' '$T/err'"
ok "the staged compatibility refusal leaves the live files unchanged, removes the install backup and releases the lock" "! grep -Eq 'FAILED|restored|Rollback:' '$T/out' '$T/err' && ! ls -d '$SFT'/backups/install-* >/dev/null 2>&1 && ! ls -d '$SFT'/backups/upgrade-* >/dev/null 2>&1 && cmp -s '$T/lib.compat.before' '$SFT/bin/lib.sh' && cmp -s '$T/merge.compat.before' '$SFT/bin/merge.sh' && [ ! -e '$SFT/state/replacing.json' ] && [ ! -d '$SFT/state/locks/install' ]"
if [ -n "$compat_stage_pid" ]; then kill "$compat_stage_pid" 2>/dev/null || true; fi
restore_template
git -C "$T/template" branch -q -D factory/DEV-12

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
