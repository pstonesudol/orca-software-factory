#!/bin/bash
# tests/install-fix-suite.sh [REPO_DIR]
# Stub suite for bin/install-fix.sh. Uses a fake HOME, a temporary template repository, and stub gh, orca and git.
# It never touches your real ~/.orca, gh, orca, git config or network. Exit 0 only if every test passes.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-install-fix-suite.XXXXXX") || exit 2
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
    first=1
    printf '{"result":{"issue":{"identifier":"%s","labels":[' "$3"
    for l in $labels; do
      [ $first = 1 ] || printf ,
      first=0
      printf '{"name":"%s"}' "$l"
    done
    printf ']}}}\n'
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
unset STUB_LABELS STUB_PR_JSON

for p in setup bin shim prechecks automations bots ofs policy; do cp -R "$D/$p" "$T/template/$p" || exit 2; done
cp "$D/docs/PLAYBOOK.md" "$T/template/docs/PLAYBOOK.md" || exit 2
cat > "$T/template/tests/pass-suite.sh" <<'EOF'
#!/bin/bash
echo "PASS  template test suite"
exit 0
EOF
chmod +x "$T/template/tests/pass-suite.sh"
git -C "$T/template" init -q -b main || exit 2
git -C "$T/template" remote add origin https://github.com/acme/template.git || exit 2
git -C "$T/template" add -A || exit 2
git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qm initial || exit 2

install_base() {
  env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws \
    CHECKOUT_PATH="$T/checkout" CHECKS_RE='^(build|test)' "$T/template/setup/init.sh" </dev/null > "$T/init.log" 2>&1
}
install_base || { cat "$T/init.log" >&2; exit 2; }
cp -R "$HOME" "$T/basehome" || exit 2
reset_home() { rm -rf "$HOME"; cp -R "$T/basehome" "$HOME" || exit 2; }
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
printf '%s\n' '# INSTALL FIX MARKER' >> "$T/template/bin/merge.sh"
git -C "$T/template" -c user.name=Test -c user.email=test@example.com commit -qam "fix: install marker (DEV-1) (#1)" || exit 2
export STUB_PR_JSON
STUB_PR_JSON=$(jq -nc --arg sha "$FIX_SHA" '{baseRefName:"main",headRefName:"factory/DEV-1",headRefOid:$sha,title:"fix: install marker (DEV-1)",body:""}')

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
BK=$(sed -n 's/^Backup: //p' "$T/out" | tail -1)
ok "the backup path was printed under backups/install-<stamp>" "[ -n '$BK' ] && [ -d '$BK' ] && case '$BK' in '$SFT'/backups/install-*) true;; *) false;; esac"
ok "the backup holds the changed live file and the prior manifest" "[ -f '$BK/bin/merge.sh' ] && [ -f '$BK/snapshot/manifest.json' ] && cmp '$T/merge.before' '$BK/bin/merge.sh' && cmp '$T/manifest.before' '$BK/snapshot/manifest.json'"
ok "the backup holds only changed files, not unrelated live files" "[ ! -e '$BK/bin/lib.sh' ] && [ ! -e '$BK/PLAYBOOK.md' ]"
ok "a one-line rollback command was printed" "grep -q '^Rollback: cp -pR .*backups/install-' '$T/out' && [ \$(grep -c '^Rollback:' '$T/out') = 1 ]"
RB=$(sed -n 's/^Rollback: //p' "$T/out" | tail -1)
( bash -c "$RB" ) >/dev/null 2>&1; rc=$?
ok "the printed rollback command restores the live files and manifest byte for byte" "[ $rc = 0 ] && cmp '$T/merge.before' '$SFT/bin/merge.sh' && cmp '$T/snapmerge.before' '$SFT/snapshot/bin/merge.sh' && cmp '$T/manifest.before' '$SFT/snapshot/manifest.json'"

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
ok "refuses while the merge-queue lock is held" "[ $rc != 0 ] && grep -q 'lock merge-queue is held' '$T/err' && ! ls -d '$SFT'/backups/install-* >/dev/null 2>&1"
rm -rf "$SFT/state/locks/merge-queue"
mkdir -p "$SFT/state/locks/e2e"
printf '{"owner":"tester","since":"%s"}\n' "$(date -u +%FT%TZ)" > "$SFT/state/locks/e2e/owner.json"
run_install 1; rc=$?
ok "refuses while the e2e lock is held" "[ $rc != 0 ] && grep -q 'lock e2e is held' '$T/err'"
rm -rf "$SFT/state/locks/e2e"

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
ok "the failed install restored live files byte for byte" "cmp '$T/merge.before' '$SFT/bin/merge.sh' && ! grep -q 'INSTALL FIX MARKER' '$SFT/bin/merge.sh'"
ok "the failed install restored the snapshot copy and manifest" "cmp '$T/snapmerge.before' '$SFT/snapshot/bin/merge.sh' && cmp '$T/manifest.before' '$SFT/snapshot/manifest.json'"
BK2=$(sed -n 's/^Backup: //p' "$T/out" | tail -1)
ok "the failed install kept its backup and printed the same one-line rollback command" "[ -n '$BK2' ] && [ -d '$BK2' ] && cmp '$T/merge.before' '$BK2/bin/merge.sh' && grep -q '^Rollback: cp -pR .*backups/install-' '$T/out'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
