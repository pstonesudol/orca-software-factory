#!/bin/bash
# shellcheck disable=SC2034
# tests/shellcheck-changed-suite.sh [REPO_DIR]
# Tests bin/shellcheck-changed.sh in temporary git repositories: committed, staged,
# unstaged and untracked changes, shebang detection, deleted, renamed and spaced names,
# a base-only commit, the SKIPPED path with and without shellcheck, severity and version
# arguments, findings, and fail-closed errors for bad inputs, missing shellcheck and a
# crashing shellcheck, including runs from a subdirectory and from outside the repository.
set -eo pipefail
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-shellcheck-changed.XXXXXX") || exit 2
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

SCRIPT="$D/bin/shellcheck-changed.sh"
SC_BIN="$SCRIPT"
STUB_DIR="$T/stub"
mkdir -p "$STUB_DIR"
cat > "$STUB_DIR/shellcheck" <<'EOS'
#!/bin/bash
if [ "$1" = "--version" ]; then
  printf '%s\n' "--version" >> "$STUB_LOG"
  if [ "${STUB_VERSION_RC:-0}" != 0 ]; then echo "stub version failure" >&2; exit "$STUB_VERSION_RC"; fi
  printf 'ShellCheck - shell script analysis tool\nversion: %s\n' "${STUB_VERSION:-0.11.0}"
  exit 0
fi
printf '%s\n' "$*" >> "$STUB_LOG"
[ -n "${STUB_OUT:-}" ] && printf '%s\n' "$STUB_OUT"
exit "${STUB_RC:-0}"
EOS
chmod +x "$STUB_DIR/shellcheck"

NO_SC="$T/no-shellcheck"
mkdir -p "$NO_SC"
for c in bash git awk head tr sort grep mktemp rm cat sed; do
  p=$(command -v "$c" 2>/dev/null || true)
  [ -n "$p" ] && ln -sf "$p" "$NO_SC/$c"
done
RUN_PATH="$STUB_DIR:$PATH"

STUB_VERSION=0.11.0
STUB_RC=0
STUB_OUT=""
STUB_VERSION_RC=0
reset_stub() { STUB_VERSION=0.11.0; STUB_RC=0; STUB_OUT=""; STUB_VERSION_RC=0; }

run_sc() { # CWD PATH [ARGS...]
  local cwd="$1" path="$2"; shift 2
  : > "$T/calls"
  RC=0
  ( cd "$cwd" && PATH="$path" STUB_LOG="$T/calls" STUB_VERSION="$STUB_VERSION" \
      STUB_RC="$STUB_RC" STUB_OUT="$STUB_OUT" STUB_VERSION_RC="$STUB_VERSION_RC" \
      /bin/bash "$SC_BIN" "$@" > "$T/out" 2> "$T/err" ) || RC=$?
}

new_repo() { # NAME
  R="$T/$1"
  mkdir -p "$R"
  git -C "$R" init -q -b main
  git -C "$R" config user.email test@example.invalid
  git -C "$R" config user.name test
}

commit_all() { # REPO MSG
  git -C "$1" add -A
  git -C "$1" commit -q -m "$2"
}

ok "the script is executable" "[ -x '$SCRIPT' ]"

echo "--- committed, staged, unstaged and untracked .sh files are checked; an unchanged script is not"
reset_stub
new_repo kinds
printf '#!/bin/bash\necho base\n' > "$R/base.sh"
printf '#!/bin/bash\necho same\n' > "$R/unchanged.sh"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '#!/bin/bash\necho committed\n' > "$R/committed.sh"
commit_all "$R" commit-script
printf '#!/bin/bash\necho staged\n' > "$R/staged.sh"
git -C "$R" add staged.sh
printf '#!/bin/bash\necho base changed\n' > "$R/base.sh"
printf '#!/bin/bash\necho untracked\n' > "$R/untracked.sh"
run_sc "$R" "$RUN_PATH" --base main
ok "changed scripts: exit 0" '[ "$RC" = 0 ]'
for f in base.sh committed.sh staged.sh untracked.sh; do
  ok "changed scripts: lists $f" "grep -qx '$f' '$T/out'"
done
ok "changed scripts: leaves out the unchanged script" '! grep -q "unchanged.sh" "$T/out" && ! grep -q "unchanged.sh" "$T/calls"'
ok "changed scripts: runs shellcheck once with the four changed scripts" 'grep -qxF -- "-S warning -- base.sh committed.sh staged.sh untracked.sh" "$T/calls" && [ "$(grep -c "^-S " "$T/calls")" = 1 ]'
ok "changed scripts: prints version and severity before the check" 'grep -qx "shellcheck 0.11.0, severity warning" "$T/out"'

echo "--- shell shebangs without a suffix count; a markdown comment, a binary and another interpreter do not"
reset_stub
new_repo shebangs
printf '# notes\n' > "$R/README.md"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '#!/bin/sh\necho sh\n' > "$R/shscript"
printf '#!/usr/bin/env bash\necho bash\n' > "$R/envbash"
printf '#!/bin/dash\necho dash\n' > "$R/dashscript"
printf '#!/usr/bin/env ksh\necho ksh\n' > "$R/kshscript"
printf '# Notes\n#!/bin/bash\n' > "$R/notes.md"
printf '\177ELF\000\001\002\003\000binary\n' > "$R/blob.bin"
printf '#!/usr/bin/python3\nprint(1)\n' > "$R/tool"
printf '#!/bin/bash\necho tagged\n' > "$R/plain.sh"
run_sc "$R" "$RUN_PATH" --base main
ok "shebangs: exit 0" '[ "$RC" = 0 ]'
for f in dashscript envbash kshscript plain.sh shscript; do
  ok "shebangs: checks $f" "grep -qx '$f' '$T/out' && grep -qF ' $f' '$T/calls'"
done
ok "shebangs: checks exactly the five shell files" 'grep -qxF -- "-S warning -- dashscript envbash kshscript plain.sh shscript" "$T/calls"'
ok "shebangs: leaves out markdown, binary and python files" '! grep -q "notes.md" "$T/out" && ! grep -q "blob.bin" "$T/out" && ! grep -q "tool" "$T/out" && ! grep -q "README.md" "$T/out"'

echo "--- extension-only .sh, .bash and .ksh files count without a shebang"
reset_stub
new_repo extensions
printf '# base\n' > "$R/README.md"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf 'echo sourced\n' > "$R/lib.bash"
printf 'echo ksh\n' > "$R/lib.ksh"
printf 'echo plain\n' > "$R/plain.sh"
printf 'echo no suffix\n' > "$R/sourced"
run_sc "$R" "$RUN_PATH" --base main
ok "extensions: exit 0" '[ "$RC" = 0 ]'
ok "extensions: checks .bash, .ksh and .sh without a shebang" "grep -qx 'lib.bash' '$T/out' && grep -qx 'lib.ksh' '$T/out' && grep -qx 'plain.sh' '$T/out' && grep -qxF -- '-S warning -- lib.bash lib.ksh plain.sh' '$T/calls'"
ok "extensions: leaves out the suffixless file without a shebang" '! grep -q "sourced" "$T/out" && ! grep -q "sourced" "$T/calls"'

echo "--- a deleted script is left out, a rename uses the new name, and a name with a space works"
reset_stub
new_repo moves
printf '#!/bin/bash\necho gone\n' > "$R/gone.sh"
printf '#!/bin/bash\necho old\n' > "$R/old.sh"
commit_all "$R" base
git -C "$R" checkout -q -b feature
git -C "$R" rm -q gone.sh
git -C "$R" mv old.sh new.sh
printf '#!/bin/bash\necho space\n' > "$R/space name.sh"
run_sc "$R" "$RUN_PATH" --base main
ok "moves: exit 0" '[ "$RC" = 0 ]'
ok "moves: lists the new name and the spaced name" "grep -qx 'new.sh' '$T/out' && grep -qx 'space name.sh' '$T/out'"
ok "moves: leaves out the deleted and old names" '! grep -q "gone.sh" "$T/out" && ! grep -q "old.sh" "$T/out" && ! grep -q "gone.sh" "$T/calls" && ! grep -q "old.sh" "$T/calls"'
ok "moves: passes the new name and the spaced name to shellcheck" 'grep -qxF -- "-S warning -- new.sh space name.sh" "$T/calls"'

echo "--- a commit only on the base branch is not a change"
reset_stub
new_repo baseonly
printf '# base\n' > "$R/README.md"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '#!/bin/bash\necho feature\n' > "$R/feature.sh"
commit_all "$R" feature-script
git -C "$R" checkout -q main
printf '#!/bin/bash\necho base only\n' > "$R/baseonly.sh"
commit_all "$R" base-script
git -C "$R" checkout -q feature
run_sc "$R" "$RUN_PATH" --base main
ok "base-only commit: exit 0" '[ "$RC" = 0 ]'
ok "base-only commit: checks the feature script only" "grep -qx 'feature.sh' '$T/out' && ! grep -q 'baseonly.sh' '$T/out' && grep -qxF -- '-S warning -- feature.sh' '$T/calls'"

echo "--- with no changed shell files the step is skipped with the reason, even without shellcheck"
reset_stub
new_repo skipped
printf '# docs\n' > "$R/README.md"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '# docs changed\n' > "$R/README.md"
run_sc "$R" "$RUN_PATH" --base main
ok "skipped: exit 0 with the stub shellcheck" '[ "$RC" = 0 ]'
ok "skipped: prints the SKIPPED line with the base" 'grep -qx "SKIPPED: no changed shell files against main" "$T/out"'
ok "skipped: never calls shellcheck" '[ ! -s "$T/calls" ]'
run_sc "$R" "$NO_SC" --base main
ok "skipped without shellcheck: exit 0" '[ "$RC" = 0 ]'
ok "skipped without shellcheck: prints the SKIPPED line with the base" 'grep -qx "SKIPPED: no changed shell files against main" "$T/out"'

echo "--- severity defaults to warning and --severity is passed through"
reset_stub
new_repo severity
printf '# base\n' > "$R/README.md"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '#!/bin/bash\necho s\n' > "$R/s.sh"
run_sc "$R" "$RUN_PATH" --base main
ok "severity default: exit 0" '[ "$RC" = 0 ]'
ok "severity default: prints warning and passes -S warning" 'grep -qx "shellcheck 0.11.0, severity warning" "$T/out" && grep -qxF -- "-S warning -- s.sh" "$T/calls"'
run_sc "$R" "$RUN_PATH" --base main --severity error
ok "severity option: exit 0" '[ "$RC" = 0 ]'
ok "severity option: prints error and passes -S error" 'grep -qx "shellcheck 0.11.0, severity error" "$T/out" && grep -qxF -- "-S error -- s.sh" "$T/calls"'

echo "--- --want-version accepts a leading v and prints DIFFERENCE only on a mismatch"
run_sc "$R" "$RUN_PATH" --base main --want-version 0.11.0
ok "want-version same: no DIFFERENCE and exit 0" '[ "$RC" = 0 ] && ! grep -q "DIFFERENCE" "$T/out"'
run_sc "$R" "$RUN_PATH" --base main --want-version v0.11.0
ok "want-version same with v: no DIFFERENCE and exit 0" '[ "$RC" = 0 ] && ! grep -q "DIFFERENCE" "$T/out"'
run_sc "$R" "$RUN_PATH" --base main --want-version 0.12.0
ok "want-version mismatch: prints DIFFERENCE and keeps exit 0" '[ "$RC" = 0 ] && grep -qx "DIFFERENCE: local shellcheck 0.11.0, lint uses 0.12.0" "$T/out"'
run_sc "$R" "$RUN_PATH" --base main --want-version v0.12.0
ok "want-version mismatch with v: prints DIFFERENCE without the leading v" '[ "$RC" = 0 ] && grep -qx "DIFFERENCE: local shellcheck 0.11.0, lint uses 0.12.0" "$T/out"'
STUB_RC=1
run_sc "$R" "$RUN_PATH" --base main --want-version 0.12.0
ok "want-version mismatch: exit code still comes from the check" '[ "$RC" = 1 ] && grep -q "DIFFERENCE:" "$T/out"'

echo "--- findings exit 1, and bad base, bad arguments, non-repo and shellcheck failures exit 2 without SKIPPED"
reset_stub
new_repo failures
printf '# base\n' > "$R/README.md"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '#!/bin/bash\necho s\n' > "$R/s.sh"
STUB_RC=1
STUB_OUT="s.sh:1:1: warning: stub finding"
run_sc "$R" "$RUN_PATH" --base main
ok "findings: exit 1" '[ "$RC" = 1 ]'
ok "findings: prints the shellcheck finding and no SKIPPED" 'grep -q "warning: stub finding" "$T/out" && ! grep -q "SKIPPED" "$T/out" && ! grep -q "SKIPPED" "$T/err"'

reset_stub
run_sc "$R" "$RUN_PATH" --base no-such-ref
ok "bad base: exit 2 without SKIPPED" '[ "$RC" = 2 ] && grep -q "cannot read base no-such-ref" "$T/err" && ! grep -q "SKIPPED" "$T/out" && ! grep -q "SKIPPED" "$T/err"'

reset_stub
run_sc "$R" "$RUN_PATH" --base main --bogus
ok "unknown option: exit 2 without SKIPPED" '[ "$RC" = 2 ] && [ -s "$T/err" ] && ! grep -q "SKIPPED" "$T/out" && ! grep -q "SKIPPED" "$T/err"'
run_sc "$R" "$RUN_PATH" --base
ok "missing base value: exit 2 without SKIPPED" '[ "$RC" = 2 ] && [ -s "$T/err" ] && ! grep -q "SKIPPED" "$T/err"'
run_sc "$R" "$RUN_PATH" --severity warning
ok "missing base option: exit 2 without SKIPPED" '[ "$RC" = 2 ] && grep -q -- "--base is required" "$T/err" && ! grep -q "SKIPPED" "$T/err"'
run_sc "$R" "$RUN_PATH" --base main --severity
ok "missing severity value: exit 2 without SKIPPED" '[ "$RC" = 2 ] && [ -s "$T/err" ] && ! grep -q "SKIPPED" "$T/err"'
run_sc "$R" "$RUN_PATH" --base main --want-version
ok "missing want-version value: exit 2 without SKIPPED" '[ "$RC" = 2 ] && [ -s "$T/err" ] && ! grep -q "SKIPPED" "$T/err"'
run_sc "$R" "$RUN_PATH" --base main extra
ok "unexpected argument: exit 2 without SKIPPED" '[ "$RC" = 2 ] && [ -s "$T/err" ] && ! grep -q "SKIPPED" "$T/err"'

mkdir -p "$T/notgit"
run_sc "$T/notgit" "$RUN_PATH" --base main
ok "not a git repository: exit 2 without SKIPPED" '[ "$RC" = 2 ] && grep -q "not a git repository" "$T/err" && ! grep -q "SKIPPED" "$T/out" && ! grep -q "SKIPPED" "$T/err"'

run_sc "$R" "$NO_SC" --base main
ok "missing shellcheck: exit 2 without SKIPPED" '[ "$RC" = 2 ] && grep -q "shellcheck not found" "$T/err" && ! grep -q "SKIPPED" "$T/out" && ! grep -q "SKIPPED" "$T/err"'

reset_stub
STUB_RC=3
STUB_OUT="stub crash output"
run_sc "$R" "$RUN_PATH" --base main
ok "shellcheck crash: exit 2 without SKIPPED" '[ "$RC" = 2 ] && grep -q "shellcheck failed with exit code 3" "$T/err" && ! grep -q "SKIPPED" "$T/out" && ! grep -q "SKIPPED" "$T/err"'

reset_stub
STUB_VERSION_RC=1
run_sc "$R" "$RUN_PATH" --base main
ok "unreadable shellcheck version: exit 2 without SKIPPED" '[ "$RC" = 2 ] && grep -q "could not read shellcheck version" "$T/err" && ! grep -q "SKIPPED" "$T/out" && ! grep -q "SKIPPED" "$T/err"'

echo "--- an unreadable changed file fails closed with exit 2 instead of SKIPPED"
reset_stub
new_repo unreadable
printf '# base\n' > "$R/README.md"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '#!/bin/bash\necho hidden\n' > "$R/hidden"
chmod 000 "$R/hidden"
run_sc "$R" "$RUN_PATH" --base main
ok "unreadable file: exit 2 without SKIPPED" '[ "$RC" = 2 ] && grep -q "cannot read hidden" "$T/err" && ! grep -q "SKIPPED" "$T/out" && ! grep -q "SKIPPED" "$T/err"'
chmod 644 "$R/hidden"

echo "--- it works from a subdirectory and when the script is outside the repository"
reset_stub
new_repo where
mkdir -p "$R/sub"
printf '# base\n' > "$R/README.md"
commit_all "$R" base
git -C "$R" checkout -q -b feature
printf '#!/bin/bash\necho root\n' > "$R/root.sh"
printf '#!/bin/bash\necho inner\n' > "$R/sub/inner.sh"
commit_all "$R" feature-scripts
run_sc "$R/sub" "$RUN_PATH" --base main
ok "subdirectory: exit 0" '[ "$RC" = 0 ]'
ok "subdirectory: prints repository-relative paths" "grep -qx 'root.sh' '$T/out' && grep -qx 'sub/inner.sh' '$T/out'"
ok "subdirectory: checks both scripts from the repository root" 'grep -qxF -- "-S warning -- root.sh sub/inner.sh" "$T/calls"'
mkdir -p "$T/elsewhere"
cp "$SCRIPT" "$T/elsewhere/shellcheck-changed.sh"
chmod +x "$T/elsewhere/shellcheck-changed.sh"
SC_BIN="$T/elsewhere/shellcheck-changed.sh"
run_sc "$R/sub" "$RUN_PATH" --base main
SC_BIN="$SCRIPT"
ok "outside script: exit 0" '[ "$RC" = 0 ]'
ok "outside script: prints repository-relative paths" "grep -qx 'root.sh' '$T/out' && grep -qx 'sub/inner.sh' '$T/out'"
ok "outside script: checks both scripts from the repository root" 'grep -qxF -- "-S warning -- root.sh sub/inner.sh" "$T/calls"'

echo; echo "RESULT: $pass passed, $fail failed"; [ "$fail" = 0 ]
