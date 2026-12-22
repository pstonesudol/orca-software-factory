#!/bin/bash
# tests/stage-suite.sh [REPO_DIR]
# Stub test for the QA and developer stage prompts in bin/stage.sh: the QA spec must require, per
# acceptance criterion, the exact command run, its result, and PASS or FAIL, and say why when no
# command was run; the developer spec must list the named pre-handoff checks and the reply line shape.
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

echo "--- the developer stage spec lists the named pre-handoff checks"
DEV=$("$SF/bin/stage.sh" ENG-1 dev 2>"$T/err"); rc=$?
ok "stage.sh dev: exit 0" "[ $rc = 0 ]"
ok "stage.sh dev: prints a spec file" "[ -n '$DEV' ] && [ -s '$DEV' ]"
ok "dev spec: starts with Stage 4 DEVELOPER" "[ \"\$(head -n1 '$DEV')\" = 'Stage 4 DEVELOPER. Follow FACTORY_PLAN.md.' ] || head -n1 '$DEV' | grep -q '^Stage 4 DEVELOPER'"
ok "dev spec: names the pre-handoff checks" "grep -q 'named pre-handoff checks' '$DEV'"
ok "dev spec: lists lint, typecheck, unit tests and e2e" "grep -q 'lint' '$DEV' && grep -q 'typecheck' '$DEV' && grep -q 'unit tests' '$DEV' && grep -q 'e2e' '$DEV'"
ok "dev spec: requires shellcheck only for a shell repository" "grep -q 'shellcheck, only when this is a shell repository' '$DEV' && grep -q 'never invent shellcheck for a repository that has no shell scripts' '$DEV'"
ok "dev spec: allows a stated skip of an absent check" "grep -q 'skip shellcheck with that reason' '$DEV' && grep -q 'Skip a check the repository does not have with a stated reason' '$DEV'"
ok "dev spec: requires one line per check with exact command and PASS, FAIL or SKIPPED" "grep -q 'one line per pre-handoff check' '$DEV' && grep -q 'exact command' '$DEV' && grep -q 'PASS, FAIL or SKIPPED' '$DEV'"
ok "dev spec: keeps branch factory/ENG-1" "grep -q 'branch factory/ENG-1' '$DEV'"
ok "dev spec: keeps Conventional Commit types" "grep -q 'Conventional Commits type (feat, fix, docs, chore, refactor, test)' '$DEV'"
ok "dev spec: keeps never commit FACTORY_PLAN.md" "grep -q 'Never stage or commit FACTORY_PLAN.md' '$DEV'"
ok "dev spec: names changelog.d entries and forbids editing CHANGELOG.md directly" "grep -q 'When the repository has a changelog.d directory' '$DEV' && grep -q 'changelog.d/ENG-1.md' '$DEV' && grep -q 'never edit CHANGELOG.md directly' '$DEV'"
ok "dev spec: keeps do not push" "grep -q 'Do not push' '$DEV'"
ok "dev spec: keeps the e2e lock text" "grep -q 'with-lock.sh e2e' '$DEV'"
ok "dev spec: keeps the DEV: DONE verdict" "grep -q \"Reply 'DEV: DONE'\" '$DEV'"

echo "--- the review stage spec requires the worker-finish reply shape"
REVIEW=$("$SF/bin/stage.sh" ENG-1 review 2>"$T/err"); rc=$?
ok "stage.sh review: exit 0" "[ $rc = 0 ]"
ok "stage.sh review: prints a spec file" "[ -n '$REVIEW' ] && [ -s '$REVIEW' ]"
ok "review spec: starts with Stage 6 CODE-REVIEWER" "grep -q '^Stage 6 CODE-REVIEWER' '$REVIEW'"
ok "review spec: requires the REVIEW verdict line" "grep -q 'REVIEW: APPROVED' '$REVIEW' && grep -q 'REVIEW: CHANGES REQUESTED' '$REVIEW'"
ok "review spec: requires the HEAD line with the head commit reviewed" "grep -q 'HEAD: <the head commit you reviewed>' '$REVIEW' && grep -q 'full head sha' '$REVIEW'"
ok "review spec: requires the MODEL line" "grep -q 'MODEL: <your model id>' '$REVIEW'"
ok "review spec: keeps the marked finding shapes and why-missed" "grep -q 'FINDING <n> \[blocking\]: <finding text>' '$REVIEW' && grep -q 'FINDING <n> \[non-blocking\]: <finding text>' '$REVIEW' && grep -q 'why-missed' '$REVIEW'"

echo "passed: $pass, failed: $fail"
[ "$fail" = 0 ]
