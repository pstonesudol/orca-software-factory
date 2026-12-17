#!/bin/bash
# tests/stage-suite.sh [REPO_DIR]
# Stub test for the QA stage prompt in bin/stage.sh: the generated spec must require, per acceptance
# criterion, the exact command run, its result, and PASS or FAIL, and say why when no command was run.
# Uses a fake HOME and stub orca returning a fixed issue; never touches a real orca or the network.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-stage.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
exit 0
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
case "$*" in
  "linear issue "*) echo '{"result":{"issue":{"identifier":"ENG-1","title":"QA names the command and result","description":"QA Validator instructions require the command and result per acceptance criterion in the stage spec."}}}'; exit 0;;
esac
exit 0
EOS
chmod +x "$T/stub/"*
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
git init -q -b main "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null >/dev/null 2>&1
SF="$HOME/.orca/software-factory"
jq '.enabled=true' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"

echo "--- the QA stage spec requires command, result and verdict per criterion"
SPEC=$("$SF/bin/stage.sh" ENG-1 qa 2>"$T/err"); rc=$?
ok "stage.sh qa: exit 0" "[ $rc = 0 ]"
ok "stage.sh qa: prints a spec file" "[ -n '$SPEC' ] && [ -s '$SPEC' ]"
ok "qa spec: is the QA stage prompt" "grep -q '^Stage 5 QA-VALIDATOR' '$SPEC'"
ok "qa spec: requires per-criterion evidence" "grep -q 'For EACH acceptance criterion' '$SPEC'"
ok "qa spec: requires the exact command run" "grep -q 'exact command run' '$SPEC'"
ok "qa spec: requires the result" "grep -q 'its result' '$SPEC'"
ok "qa spec: requires PASS or FAIL" "grep -q 'PASS or FAIL' '$SPEC'"
ok "qa spec: says why when no command was run" "grep -q 'no command was run' '$SPEC' && grep -q 'say why' '$SPEC'"
ok "qa spec: keeps the QA verdict and evidence line rule" "grep -q \"Reply 'QA: PASS' or 'QA: FAIL' with one evidence line per criterion\" '$SPEC'"
ok "qa spec: keeps the e2e lock text" "grep -q 'with-lock.sh e2e' '$SPEC'"
ok "qa spec: keeps the read-only and no-commit rules" "grep -q 'do not change source files, no commits' '$SPEC'"
ok "qa spec: keeps the orchestrator PR note" "grep -q 'not a QA criterion' '$SPEC'"

echo "passed: $pass, failed: $fail"
[ "$fail" = 0 ]
