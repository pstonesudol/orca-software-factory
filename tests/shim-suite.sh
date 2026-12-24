#!/bin/bash
# shellcheck disable=SC2034
# tests/shim-suite.sh [REPO_DIR]
# Tests shim/gh, shim/glab and shim/orca against a fake HOME and stub real binaries. Checks that shim/gh hides AI agent
# environment markers from the real gh and passes arguments, stdout, stderr and the exit code through unchanged.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-shim-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/log"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

SFT="$HOME/.orca/software-factory"
mkdir -p "$SFT/bin"
cp "$D/bin/nodash.sh" "$SFT/bin/nodash.sh"
chmod +x "$SFT/bin/nodash.sh"

MARKERS="AI_AGENT AGENT CLAUDECODE CLAUDE_CODE CLAUDE_CODE_IS_COWORK CLAUDE_CODE_ENTRYPOINT OPENCODE CODEX_SANDBOX CODEX_CI CODEX_THREAD_ID"
cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
for v in AI_AGENT AGENT CLAUDECODE CLAUDE_CODE CLAUDE_CODE_IS_COWORK CLAUDE_CODE_ENTRYPOINT OPENCODE CODEX_SANDBOX CODEX_CI CODEX_THREAD_ID; do
  if printenv "$v" >/dev/null 2>&1; then echo "SEEN:$v"; fi
done
line="ARGS"
for a in "$@"; do line="$line|$a"; done
line="$line|GH_TOKEN=$(printenv GH_TOKEN 2>/dev/null)|TERM_PROGRAM=$(printenv TERM_PROGRAM 2>/dev/null)|HOME=$(printenv HOME 2>/dev/null)|PATH=$(printenv PATH 2>/dev/null)"
printf 'OUT:%s\n' "$line"
printf 'ERR:%s\n' "$line" >&2
exit "${FAKE_GH_RC:-0}"
EOS
printf '#!/bin/bash\necho "GLAB:$*"\n' > "$T/stub/glab"
printf '#!/bin/bash\necho "ORCA:$*"\n' > "$T/stub/orca"
chmod +x "$T/stub/"*

# Run the real shim with every marker set and an unrelated TERM_PROGRAM and GH_TOKEN that must survive.
set_markers() {
  local v
  for v in $MARKERS; do export "$v=$v-exported"; done
  export GH_TOKEN=secret-token TERM_PROGRAM=Apple_Terminal
}
clear_markers() {
  local v
  for v in $MARKERS; do unset "$v"; done
  unset GH_TOKEN TERM_PROGRAM
}

set_markers
out=$("$D/shim/gh" "pr view" "a value with spaces" 2> "$T/log/err"); rc=$?
err=$(cat "$T/log/err")
line="OUT:ARGS|pr view|a value with spaces|GH_TOKEN=secret-token|TERM_PROGRAM=Apple_Terminal|HOME=$HOME|PATH=$PATH"
errline="ERR:ARGS|pr view|a value with spaces|GH_TOKEN=secret-token|TERM_PROGRAM=Apple_Terminal|HOME=$HOME|PATH=$PATH"
ok "shim/gh exits 0 with the real gh success code" "[ $rc = 0 ]"
ok "shim/gh passes arguments through unchanged, including one with spaces" "[ \"\$out\" = '$line' ]"
ok "shim/gh passes stdout through unchanged on its own stream" "[ \"\$(printf '%s\\n' \"\$out\" | head -n1)\" = '$line' ]"
ok "shim/gh passes stderr through separately and unchanged" "[ \"\$err\" = '$errline' ]"
ok "no agent marker reaches the real gh" "! printf '%s\\n%s\\n' \"\$out\" \"\$err\" | grep -q '^SEEN:'"
ok "GH_TOKEN, TERM_PROGRAM, PATH and HOME survive for the real gh" "printf '%s' \"\$out\" | grep -q 'GH_TOKEN=secret-token' && printf '%s' \"\$out\" | grep -q 'TERM_PROGRAM=Apple_Terminal' && printf '%s' \"\$out\" | grep -q 'HOME=$HOME' && printf '%s' \"\$out\" | grep -q 'PATH=$PATH'"

out=$(FAKE_GH_RC=7 "$D/shim/gh" "api" "repos/acme/repo/pulls/5" 2> "$T/log/err2"); rc=$?
err2=$(cat "$T/log/err2")
ok "shim/gh preserves a nonzero exit code from the real gh" "[ $rc = 7 ]"
ok "shim/gh still passes stdout and stderr separately on failure" "printf '%s' \"\$out\" | grep -q '^OUT:ARGS|api|repos/acme/repo/pulls/5|' && printf '%s\\n' \"\$err2\" | grep -q '^ERR:ARGS|api|repos/acme/repo/pulls/5|'"
clear_markers

# shim/glab and shim/orca still resolve and run their real binaries with their arguments intact.
out=$(bash "$D/shim/glab" mr view 5 2>&1); rc=$?
ok "shim/glab runs the real glab and passes arguments through" "[ $rc = 0 ] && [ \"\$out\" = 'GLAB:mr view 5' ]"
out=$(bash "$D/shim/orca" worktree list --json 2>&1); rc=$?
ok "shim/orca runs the real orca and passes arguments through" "[ $rc = 0 ] && [ \"\$out\" = 'ORCA:worktree list --json' ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
