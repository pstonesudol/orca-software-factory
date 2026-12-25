#!/bin/bash
# tests/nodash-suite.sh [REPO_DIR]
# Tests bin/nodash.sh directly against stand-in orca and gh binaries: attachments passed with --file reach the real
# command at their own path, under their own name, byte for byte; every text-file flag, including its --flag=value
# form and orca linear comment add, is cleaned; a failed clean (mktemp or sed) makes the command exit non-zero without
# running the real command; scalar flags, "-", "-F key=value", read-only orca linear commands and non-matching
# subcommands pass through as before.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-nodash-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/log" "$T/cap" "$T/fix" "$T/tmp"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
export TMPDIR="$T/tmp" STUB_LOG="$T/log/args" STUB_CAPTURE="$T/cap"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

# A PNG-shaped fixture with bytes that are not valid UTF-8, including dash byte pairs that must not be rewritten.
printf '\211PNG\r\n\032\n\377\376\200\000bogus\342\200\224bytes\342\200\223end' > "$T/fix/picture.png"
# A real text fixture with an em dash and an en dash, and the cleaned text expected from it.
printf 'First \342\200\224 em, second \342\200\223 en.\nRest stays.\n' > "$T/fix/text.txt"
printf 'First - em, second - en.\nRest stays.\n' > "$T/fix/text.expected"
EM=$(printf '\342\200\224'); EN=$(printf '\342\200\223')

# Stand-in binaries: log every argument, and copy each argument that is a regular file to STUB_CAPTURE/<position>
# (1-based, counting the subcommand arguments after the real binary's own path).
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
{
  printf 'ARGS'
  for a in "$@"; do printf '|%s' "$a"; done
  printf '\n'
} >> "$STUB_LOG"
n=0
for a in "$@"; do
  n=$((n+1))
  if [ -f "$a" ]; then cp "$a" "$STUB_CAPTURE/$n"; fi
  case "$a" in --*=*) p=${a#*=}; if [ -f "$p" ]; then cp "$p" "$STUB_CAPTURE/$n"; fi;; esac
done
exit "${STUB_RC:-0}"
EOS
cp "$T/stub/orca" "$T/stub/gh"
chmod +x "$T/stub/"*

reset_run() { : > "$STUB_LOG"; rm -rf "$T/cap"; mkdir -p "$T/cap"; }

# Attachment through bot item comment and bot reply: same path, same name, same bytes.
reset_run
REALNAME=orca "$D/bin/nodash.sh" "$T/stub/orca" bot item comment 3 --file "$T/fix/picture.png" > "$T/log/out" 2> "$T/log/err"; rc=$?
ok "orca bot item comment --file exits 0" "[ $rc = 0 ]"
ok "orca bot item comment --file passes the original path and name" "grep -qxF 'ARGS|bot|item|comment|3|--file|$T/fix/picture.png' '$STUB_LOG'"
ok "the picture keeps its own basename" "[ \"\$(basename \"\$(sed 's/.*|//' '$STUB_LOG')\")\" = picture.png ]"
ok "orca bot item comment --file copies the picture byte for byte" "cmp -s '$T/cap/6' '$T/fix/picture.png'"
ok "no temporary nodash file is left behind after a success" "! ls '$T/tmp'/nodash.* >/dev/null 2>&1"

reset_run
REALNAME=orca "$D/bin/nodash.sh" "$T/stub/orca" bot reply abc123 --file "$T/fix/picture.png" > "$T/log/out" 2> "$T/log/err"; rc=$?
ok "orca bot reply --file exits 0" "[ $rc = 0 ]"
ok "orca bot reply --file passes the original path and name" "grep -qxF 'ARGS|bot|reply|abc123|--file|$T/fix/picture.png' '$STUB_LOG'"
ok "orca bot reply --file copies the picture byte for byte" "cmp -s '$T/cap/5' '$T/fix/picture.png'"

# Every text-file flag lets the real command receive the cleaned text.
for flag in --body-file --text-file --comment-file --note-file --description-file; do
  reset_run
  REALNAME=orca "$D/bin/nodash.sh" "$T/stub/orca" bot item comment 3 "$flag" "$T/fix/text.txt" > "$T/log/out" 2> "$T/log/err"; rc=$?
  ok "orca $flag exits 0" "[ $rc = 0 ]"
  ok "orca $flag hands over a cleaned file" "cmp -s '$T/cap/6' '$T/fix/text.expected'"
done
reset_run
REALNAME=gh "$D/bin/nodash.sh" "$T/stub/gh" pr comment 5 -F "$T/fix/text.txt" > "$T/log/out" 2> "$T/log/err"; rc=$?
ok "gh -F exits 0" "[ $rc = 0 ]"
ok "gh -F hands over a cleaned file" "cmp -s '$T/cap/5' '$T/fix/text.expected'"
reset_run
REALNAME=gh "$D/bin/nodash.sh" "$T/stub/gh" pr comment 5 --body-file "$T/fix/text.txt" > "$T/log/out" 2> "$T/log/err"; rc=$?
ok "gh --body-file exits 0" "[ $rc = 0 ]"
ok "gh --body-file hands over a cleaned file" "cmp -s '$T/cap/5' '$T/fix/text.expected'"

# Every text-file flag also cleans its --flag=value form, on orca and gh.
for flag in --body-file --text-file --comment-file --note-file --description-file; do
  reset_run
  REALNAME=orca "$D/bin/nodash.sh" "$T/stub/orca" bot item comment 3 "$flag=$T/fix/text.txt" > "$T/log/out" 2> "$T/log/err"; rc=$?
  ok "orca $flag= exits 0" "[ $rc = 0 ]"
  ok "orca $flag= hands over a cleaned file" "cmp -s '$T/cap/5' '$T/fix/text.expected'"
  ok "orca $flag= does not pass the original path" "! grep -qF '$T/fix/text.txt' '$STUB_LOG'"
done
reset_run
REALNAME=gh "$D/bin/nodash.sh" "$T/stub/gh" pr comment 5 "--body-file=$T/fix/text.txt" > "$T/log/out" 2> "$T/log/err"; rc=$?
ok "gh --body-file= exits 0" "[ $rc = 0 ]"
ok "gh --body-file= hands over a cleaned file" "cmp -s '$T/cap/4' '$T/fix/text.expected'"
reset_run
REALNAME=gh "$D/bin/nodash.sh" "$T/stub/gh" issue create "--body-file=$T/fix/text.txt" > "$T/log/out" 2> "$T/log/err"; rc=$?
ok "gh issue create --body-file= exits 0" "[ $rc = 0 ]"
ok "gh issue create --body-file= hands over a cleaned file" "cmp -s '$T/cap/3' '$T/fix/text.expected'"
reset_run
REALNAME=orca "$D/bin/nodash.sh" "$T/stub/orca" bot item comment 3 "--file=$T/fix/picture.png" > "$T/log/out" 2> "$T/log/err"; rc=$?
ok "orca --file= stays an attachment" "[ $rc = 0 ] && grep -qxF 'ARGS|bot|item|comment|3|--file=$T/fix/picture.png' '$STUB_LOG'"
ok "orca --file= copies the picture byte for byte" "cmp -s '$T/cap/5' '$T/fix/picture.png'"
reset_run
REALNAME=orca "$D/bin/nodash.sh" "$T/stub/orca" bot item comment 3 "--body-file=$T/fix/missing.md" > "$T/log/out" 2> "$T/log/err"; rc=$?
ok "a missing --body-file= passes through unchanged" "[ $rc = 0 ] && grep -qxF 'ARGS|bot|item|comment|3|--body-file=$T/fix/missing.md' '$STUB_LOG'"
reset_run
REALNAME=orca "$D/bin/nodash.sh" "$T/stub/orca" bot item comment 3 "--body-file=-" > "$T/log/out" 2> "$T/log/err"; rc=$?
ok "--body-file=- passes through unchanged" "[ $rc = 0 ] && grep -qxF 'ARGS|bot|item|comment|3|--body-file=-' '$STUB_LOG'"

# orca linear comment add is cleaned for both --body and --body-file; read-only linear commands pass through.
reset_run
REALNAME=orca "$D/bin/nodash.sh" "$T/stub/orca" linear comment add ENG-1 --body "a${EM}b" > "$T/log/out" 2> "$T/log/err"; rc=$?
ok "orca linear comment add --body exits 0" "[ $rc = 0 ]"
ok "orca linear comment add --body is cleaned" "grep -qxF 'ARGS|linear|comment|add|ENG-1|--body|a-b' '$STUB_LOG'"
reset_run
REALNAME=orca "$D/bin/nodash.sh" "$T/stub/orca" linear comment add ENG-1 --body-file "$T/fix/text.txt" > "$T/log/out" 2> "$T/log/err"; rc=$?
ok "orca linear comment add --body-file exits 0" "[ $rc = 0 ]"
ok "orca linear comment add --body-file hands over a cleaned file" "cmp -s '$T/cap/6' '$T/fix/text.expected'"
reset_run
REALNAME=orca "$D/bin/nodash.sh" "$T/stub/orca" linear comment add ENG-1 "--body-file=$T/fix/text.txt" > "$T/log/out" 2> "$T/log/err"; rc=$?
ok "orca linear comment add --body-file= exits 0" "[ $rc = 0 ]"
ok "orca linear comment add --body-file= hands over a cleaned file" "cmp -s '$T/cap/5' '$T/fix/text.expected'"
reset_run
REALNAME=orca "$D/bin/nodash.sh" "$T/stub/orca" linear issue ENG-1 --json > "$T/log/out" 2> "$T/log/err"; rc=$?
ok "read-only orca linear issue passes through unchanged" "[ $rc = 0 ] && grep -qxF 'ARGS|linear|issue|ENG-1|--json' '$STUB_LOG'"
reset_run
REALNAME=orca "$D/bin/nodash.sh" "$T/stub/orca" linear list-issues --query "a${EM}b" > "$T/log/out" 2> "$T/log/err"; rc=$?
ok "read-only orca linear list-issues is not cleaned" "[ $rc = 0 ] && grep -qxF 'ARGS|linear|list-issues|--query|a${EM}b' '$STUB_LOG'"

# Scalar flags are still cleaned.
reset_run
REALNAME=orca "$D/bin/nodash.sh" "$T/stub/orca" bot item comment 3 --body "a${EM}b" --title "c${EN}d" > "$T/log/out" 2> "$T/log/err"; rc=$?
ok "scalar --body and --title still exit 0" "[ $rc = 0 ]"
ok "scalar --body and --title are still cleaned" "grep -qxF 'ARGS|bot|item|comment|3|--body|a-b|--title|c-d' '$STUB_LOG'"
reset_run
REALNAME=orca "$D/bin/nodash.sh" "$T/stub/orca" orchestration send --subject "e${EM}f" > "$T/log/out" 2> "$T/log/err"; rc=$?
ok "scalar --subject is still cleaned" "[ $rc = 0 ] && grep -qxF 'ARGS|orchestration|send|--subject|e-f' '$STUB_LOG'"
reset_run
REALNAME=orca "$D/bin/nodash.sh" "$T/stub/orca" bot item comment 3 "--body=g${EM}h" > "$T/log/out" 2> "$T/log/err"; rc=$?
ok "scalar --body=... is still cleaned" "[ $rc = 0 ] && grep -qxF 'ARGS|bot|item|comment|3|--body=g-h' '$STUB_LOG'"

# A failed clean stops before the real command and leaves nothing behind.
reset_run
TMPDIR="$T/missing" REALNAME=orca "$D/bin/nodash.sh" "$T/stub/orca" bot item comment 3 --body-file "$T/fix/text.txt" > "$T/log/out" 2> "$T/log/err"; rc=$?
ok "a failed clean exits non-zero" "[ $rc != 0 ]"
ok "a failed clean names the file on stderr" "grep -qF 'could not clean text file: $T/fix/text.txt' '$T/log/err'"
ok "a failed clean does not run the real command" "[ ! -s '$STUB_LOG' ]"
ok "a failed clean prints nothing on stdout" "[ ! -s '$T/log/out' ]"
ok "a failed clean leaves no temporary nodash file behind" "! find '$T' -name 'nodash.*' -print -quit | grep -q ."

# A failed clean of the --flag=value form behaves the same way.
reset_run
TMPDIR="$T/missing" REALNAME=orca "$D/bin/nodash.sh" "$T/stub/orca" bot item comment 3 "--body-file=$T/fix/text.txt" > "$T/log/out" 2> "$T/log/err"; rc=$?
ok "a failed --body-file= clean exits non-zero" "[ $rc != 0 ]"
ok "a failed --body-file= clean names the file on stderr" "grep -qF 'could not clean text file: $T/fix/text.txt' '$T/log/err'"
ok "a failed --body-file= clean does not run the real command" "[ ! -s '$STUB_LOG' ]"
ok "a failed --body-file= clean leaves no temporary nodash file behind" "! find '$T' -name 'nodash.*' -print -quit | grep -q ."

# mktemp succeeds but sed fails: a stand-in sed keeps this independent of file permissions (CI may run as root).
mkdir -p "$T/badbin"
printf '#!/bin/bash\nexit 1\n' > "$T/badbin/sed"
chmod +x "$T/badbin/sed"
reset_run
PATH="$T/badbin:$PATH" REALNAME=orca "$D/bin/nodash.sh" "$T/stub/orca" bot item comment 3 --body-file "$T/fix/text.txt" > "$T/log/out" 2> "$T/log/err"; rc=$?
ok "a failed clean after mktemp exits non-zero" "[ $rc != 0 ]"
ok "a failed clean after mktemp names the file on stderr" "grep -qF 'could not clean text file: $T/fix/text.txt' '$T/log/err'"
ok "a failed clean after mktemp does not run the real command" "[ ! -s '$STUB_LOG' ]"
ok "a failed clean after mktemp prints nothing on stdout" "[ ! -s '$T/log/out' ]"
ok "a failed clean after mktemp leaves no temporary nodash file behind" "! find '$T' -name 'nodash.*' -print -quit | grep -q ."

# "-", "-F key=value" and non-matching subcommands pass through unchanged.
reset_run
REALNAME=orca "$D/bin/nodash.sh" "$T/stub/orca" bot item comment 3 --body-file - > "$T/log/out" 2> "$T/log/err"; rc=$?
ok "--body-file - passes through unchanged" "[ $rc = 0 ] && grep -qxF 'ARGS|bot|item|comment|3|--body-file|-' '$STUB_LOG'"
reset_run
REALNAME=gh "$D/bin/nodash.sh" "$T/stub/gh" pr comment 5 -F key=value > "$T/log/out" 2> "$T/log/err"; rc=$?
ok "-F key=value passes through unchanged" "[ $rc = 0 ] && grep -qxF 'ARGS|pr|comment|5|-F|key=value' '$STUB_LOG'"
reset_run
REALNAME=orca "$D/bin/nodash.sh" "$T/stub/orca" worktree list --json > "$T/log/out" 2> "$T/log/err"; rc=$?
ok "a non-matching subcommand reaches the real binary with its arguments intact" "[ $rc = 0 ] && grep -qxF 'ARGS|worktree|list|--json' '$STUB_LOG'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
