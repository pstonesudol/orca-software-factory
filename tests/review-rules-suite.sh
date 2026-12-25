#!/bin/bash
# shellcheck disable=SC2034 # test variables are used inside the eval'd ok() assertions
# tests/review-rules-suite.sh [REPO_DIR]
# Stub test for bin/review-rules.sh: the canonical changed-file list, the review request block,
# language rule selection, and the verify and summary comparison. Uses a fake HOME, a real local
# git repository and a local bare origin, plus stub gh and orca; never touches the network.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-review-rules.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/seed"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
case "$*" in
  "pr view "*) echo '{"files":[]}'; exit 0;;
  api\ repos/*/pulls/*/files*) if [ -n "${STUB_FILES_JSON:-}" ]; then printf '%s\n' "$STUB_FILES_JSON" | jq -c '.[] | {path: .path, previousPath: (.previousPath // null), additions: 0, deletions: 0}'; fi; exit 0;;
esac
exit 0
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
exit 0
EOS
chmod +x "$T/stub/"*
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"

git init -q -b main "$T/seed"
git -C "$T/seed" -c user.email=factory@example.com -c user.name="Software Factory" commit -q --allow-empty -m init
git init -q --bare -b main "$T/origin.git"
git -C "$T/seed" remote add origin "$T/origin.git"
git -C "$T/seed" push -q origin main
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/seed" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null >/dev/null 2>&1
SF="$HOME/.orca/software-factory"
jq '.enabled=true' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
mkdir -p "$SF/state/claims/test-app"
claim() { mkdir -p "$SF/state/claims/test-app/$1"; echo '{"issue":"'"$1"'","stage":"review"}' > "$SF/state/claims/test-app/$1/state.json"; }
worktree() { # KEY -> prints the worktree path, a clone of the local origin
  local w
  w="$HOME/orca/workspaces/test-app/$(echo "$1" | tr A-Z a-z)-wt"
  git clone -q "$T/origin.git" "$w"
  git -C "$w" config user.email factory@example.com
  git -C "$w" config user.name "Software Factory"
  printf '%s\n' "$w"
}

# Seed the base files used by the main scenario.
BASE="$T/base"
git clone -q "$T/origin.git" "$BASE"
git -C "$BASE" config user.email factory@example.com
git -C "$BASE" config user.name "Software Factory"
printf 'old\nnamed\n' > "$BASE/old name.ts"
printf 'gone\n' > "$BASE/gone.txt"
printf 'print(1)\n' > "$BASE/lib b.py"
git -C "$BASE" add .
git -C "$BASE" commit -q -m base
git -C "$BASE" push -q origin main

claim ENG-1
W1=$(worktree ENG-1)
git -C "$W1" pull -q origin main
# Modified, deleted, renamed, added, generated lock file, files with spaces and an extensionless shell script.
printf 'print(2)\n' > "$W1/lib b.py"
rm "$W1/gone.txt"
git -C "$W1" mv "old name.ts" "new name.ts"
printf '#!/usr/bin/env bash\necho deploy\n' > "$W1/deploy"
mkdir -p "$W1/src"
printf 'spaced\n' > "$W1/src/with space.txt"
printf '{}\n' > "$W1/package-lock.json"
for i in 1 2 3 4 5 6; do printf 'extra %s\n' "$i" > "$W1/extra0$i.txt"; done
git -C "$W1" add -A
git -C "$W1" commit -q -m "change many files"
HEAD1=$(git -C "$W1" rev-parse HEAD)

echo "--- the canonical list comes from git with status, spaces, rename and deleted files"
LIST1=$("$SF/bin/review-rules.sh" list ENG-1 "$HEAD1"); rc=$?
ok "list exits 0 and prints the cache path" "[ $rc = 0 ] && [ -f '$LIST1' ] && [ \"\${LIST1##*/}\" = 'review-files-ENG-1-${HEAD1:0:12}.tsv' ]"
ok "list has 12 rows" "[ \$(wc -l < '$LIST1' | tr -d ' ') = 12 ]"
ok "list records the modified file" "grep -qxF 'M	lib b.py' '$LIST1'"
ok "list records the deleted file" "grep -qxF 'D	gone.txt' '$LIST1'"
ok "list records the rename with its old path" "grep -qxF 'R old name.ts	new name.ts' '$LIST1'"
ok "list records a path with spaces byte for byte" "grep -qxF 'A	src/with space.txt' '$LIST1'"
ok "list records the extensionless shell script" "grep -qxF 'A	deploy' '$LIST1'"
ok "the cached list is reused for the same head" "[ \"\$('$SF/bin/review-rules.sh' list ENG-1 '$HEAD1')\" = '$LIST1' ]"

echo "--- the block lists every file, annotates deleted and renamed files, and asks for FILE lines"
BLOCK1=$("$SF/bin/review-rules.sh" block ENG-1 "$HEAD1" 2>&1); rc=$?
ok "block exits 0" "[ $rc = 0 ]"
ok "block shows the FILE reviewed shape" "printf '%s\n' \"\$BLOCK1\" | grep -qx 'FILE <path>: reviewed'"
ok "block shows the FILE skipped shape with a reason" "printf '%s\n' \"\$BLOCK1\" | grep -qx 'FILE <path>: skipped - <reason>'"
ok "block lists the deleted file with an annotation" "printf '%s\n' \"\$BLOCK1\" | grep -qxF -- '- gone.txt (deleted)'"
ok "block lists the renamed file with its old path" "printf '%s\n' \"\$BLOCK1\" | grep -qxF -- '- new name.ts (renamed from old name.ts)'"
ok "block lists a path with spaces verbatim" "printf '%s\n' \"\$BLOCK1\" | grep -qxF -- '- src/with space.txt'"
ok "block lists the lock file so it can be skipped" "printf '%s\n' \"\$BLOCK1\" | grep -qxF -- '- package-lock.json'"
ok "block tells the reviewer to write only the path without the bracketed note" "printf '%s\n' \"\$BLOCK1\" | grep -q 'Write only the path in the FILE line, without the note in brackets.'"
ok "block carries the concrete failure closing rule" "printf '%s\n' \"\$BLOCK1\" | grep -q 'Report only a problem you can explain with a concrete failure'"

echo "--- verify accepts a complete list and summary prints one line"
REPLY1="$T/reply1"
{
  printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\n' "$HEAD1"
  for f in "lib b.py" "gone.txt" "new name.ts" "deploy" "src/with space.txt" extra01.txt extra02.txt extra03.txt extra04.txt extra05.txt extra06.txt; do
    printf 'FILE %s: reviewed\n' "$f"
  done
  printf 'FILE package-lock.json: skipped - generated lock file\n'
} > "$REPLY1"
OUT=$("$SF/bin/review-rules.sh" verify ENG-1 "$HEAD1" "$REPLY1"); rc=$?
ok "complete reply: verify exits 0" "[ $rc = 0 ]"
ok "complete reply: verify prints the 12 of 12 summary" "printf '%s\n' \"\$OUT\" | grep -qx 'SUMMARY: Files: 12 of 12 accounted for, 1 skipped.'"
SUM=$("$SF/bin/review-rules.sh" summary ENG-1 "$HEAD1" "$REPLY1"); rc=$?
ok "complete reply: summary exits 0 and prints only the summary line" "[ $rc = 0 ] && [ '$SUM' = 'Files: 12 of 12 accounted for, 1 skipped.' ]"

echo "--- verify reports missing, no-reason and extra paths and the summary names them"
REPLY2="$T/reply2"
grep -v '^FILE src/with space.txt: reviewed$' "$REPLY1" > "$REPLY2"
printf 'FILE ghost.txt: reviewed\n' >> "$REPLY2"
OUT=$("$SF/bin/review-rules.sh" verify ENG-1 "$HEAD1" "$REPLY2"); rc=$?
ok "incomplete reply: verify exits 3" "[ $rc = 3 ]"
ok "incomplete reply: names exactly the missing path with spaces" "printf '%s\n' \"\$OUT\" | grep -qxF 'MISSING src/with space.txt'"
ok "incomplete reply: names the path that is not in the diff" "printf '%s\n' \"\$OUT\" | grep -qx 'EXTRA ghost.txt'"
ok "incomplete reply: summary line counts accounted files and names the missing paths" "printf '%s\n' \"\$OUT\" | grep -q '^SUMMARY: Files: 11 of 12 accounted for, 1 skipped, 1 not accounted for: src/with space.txt, 1 not in the diff: ghost.txt.$'"
SUM=$("$SF/bin/review-rules.sh" summary ENG-1 "$HEAD1" "$REPLY2"); rc=$?
ok "incomplete reply: summary still prints one line and exits 0" "[ $rc = 0 ] && printf '%s\n' \"\$SUM\" | grep -q '11 of 12 accounted for' && ! printf '%s\n' \"\$SUM\" | grep -q '^FILE '"

echo "--- followup prints the shared explanation grouped under plain headings"
printf '%s\n' "$OUT" > "$T/verify-out"
FOLLOWUP=$("$SF/bin/review-rules.sh" followup "$HEAD1" "$T/verify-out")
ok "followup: states the full head does not account for every changed file" "printf '%s\n' \"\$FOLLOWUP\" | grep -qF \"The reply for head \$HEAD1 does not account for every changed file.\""
ok "followup: groups the missing path under a plain heading" "printf '%s\n' \"\$FOLLOWUP\" | grep -qx 'No FILE line:' && printf '%s\n' \"\$FOLLOWUP\" | grep -qxF 'src/with space.txt'"
ok "followup: groups the extra path under a plain heading" "printf '%s\n' \"\$FOLLOWUP\" | grep -qx 'Not in the diff:' && printf '%s\n' \"\$FOLLOWUP\" | grep -qxF 'ghost.txt'"
ok "followup: names the exact two FILE line shapes" "printf '%s\n' \"\$FOLLOWUP\" | grep -qx 'FILE <path>: reviewed' && printf '%s\n' \"\$FOLLOWUP\" | grep -qx 'FILE <path>: skipped - <reason>'"
ok "followup: asks for the complete review again and to read missing files first" "printf '%s\n' \"\$FOLLOWUP\" | grep -q 'Send the complete review again' && printf '%s\n' \"\$FOLLOWUP\" | grep -q 'Read the missing files before marking them reviewed.'"
ok "followup: tells the reviewer to write only the path without the bracketed note" "printf '%s\n' \"\$FOLLOWUP\" | grep -qx 'Write only the path in the FILE line, without the note in brackets.'"
printf 'FILE package-lock.json: skipped - \n' > "$T/reply-noreason"
OUT=$("$SF/bin/review-rules.sh" verify ENG-1 "$HEAD1" "$T/reply-noreason"); rc=$?
ok "skipped without a reason: verify exits 3 and names NOREASON" "[ $rc = 3 ] && printf '%s\n' \"\$OUT\" | grep -qx 'NOREASON package-lock.json' && printf '%s\n' \"\$OUT\" | grep -q 'NOREASON package-lock.json'"

echo "--- only the matching language rules reach the request"
REPLY_SHELL="$T/reply-shell"
claim ENG-2
W2=$(worktree ENG-2)
git -C "$W2" pull -q origin main
printf '#!/bin/bash\necho one\n' > "$W2/only.sh"
git -C "$W2" add only.sh
git -C "$W2" commit -q -m "shell only"
HEAD2=$(git -C "$W2" rev-parse HEAD)
BLOCK2=$("$SF/bin/review-rules.sh" block ENG-2 "$HEAD2" 2>&1)
ok "shell-only block has the shell rules" "printf '%s\n' \"\$BLOCK2\" | grep -q '^### Shell review rules$'"
ok "shell-only block has no Python rules" "! printf '%s\n' \"\$BLOCK2\" | grep -q '^### Python review rules$'"
ok "shell-only block has no TypeScript rules" "! printf '%s\n' \"\$BLOCK2\" | grep -q '^### TypeScript and JavaScript review rules$'"
LIST2=$("$SF/bin/review-rules.sh" list ENG-2 "$HEAD2")
RULES2=$("$SF/bin/review-rules.sh" rules "$LIST2")
ok "rules subcommand on a shell-only list prints only the shell block" "printf '%s\n' \"\$RULES2\" | grep -q '^### Shell review rules$' && ! printf '%s\n' \"\$RULES2\" | grep -q '^### Python review rules$' && ! printf '%s\n' \"\$RULES2\" | grep -q '^### TypeScript and JavaScript review rules$'"
ok "mixed block carries all three language headings" "printf '%s\n' \"\$BLOCK1\" | grep -q '^### Shell review rules$' && printf '%s\n' \"\$BLOCK1\" | grep -q '^### Python review rules$' && printf '%s\n' \"\$BLOCK1\" | grep -q '^### TypeScript and JavaScript review rules$'"
ok "mixed block rules come from the shared rules subcommand" "printf '%s\n' \"\$BLOCK1\" | grep -q 'a self-reference, redirect, ownership or duplicate check' && printf '%s\n' \"\$BLOCK1\" | grep -q 'Pending state and ordering'"

echo "--- shell detection also reads the shebang of an extensionless file"
ok "mixed block detects the extensionless bash script as shell" "printf '%s\n' \"\$BLOCK1\" | grep -q '^### Shell review rules$'"

echo "--- a path shaped like a command substitution is compared and printed as data"
claim ENG-3
W3=$(worktree ENG-3)
git -C "$W3" pull -q origin main
printf 'x\n' > "$W3/\$(touch pwned)"
printf 'y\n' > "$W3/; touch pwned"
printf 'z\n' > "$W3/safe.txt"
git -C "$W3" add -- '$(touch pwned)' '; touch pwned' safe.txt
git -C "$W3" commit -q -m "odd names"
HEAD3=$(git -C "$W3" rev-parse HEAD)
LIST3=$("$SF/bin/review-rules.sh" list ENG-3 "$HEAD3")
ok "list stores the command-shaped paths verbatim" "grep -qxF 'A	\$(touch pwned)' '$LIST3' && grep -qxF 'A	; touch pwned' '$LIST3'"
BLOCK3=$(cd "$T" && "$SF/bin/review-rules.sh" block ENG-3 "$HEAD3" 2>&1)
ok "block prints the command-shaped paths verbatim" "printf '%s\n' \"\$BLOCK3\" | grep -qxF -- '- \$(touch pwned)' && printf '%s\n' \"\$BLOCK3\" | grep -qxF -- '- ; touch pwned'"
printf 'FILE safe.txt: reviewed\n' > "$T/reply3"
OUT=$(cd "$T" && "$SF/bin/review-rules.sh" verify ENG-3 "$HEAD3" "$T/reply3" 2>&1); rc=$?
ok "verify exits 3 and prints the command-shaped paths verbatim" "[ $rc = 3 ] && printf '%s\n' \"\$OUT\" | grep -qxF 'MISSING \$(touch pwned)' && printf '%s\n' \"\$OUT\" | grep -qxF 'MISSING ; touch pwned'"
ok "no command substitution ran and no pwned file was created" "[ ! -e '$T/pwned' ] && [ ! -e '$W3/pwned' ] && [ -z \"\$(find '$T' -name pwned -print 2>/dev/null)\" ]"

echo "--- no list available falls back to asking the reviewer for its own FILE lines"
claim ENG-4
OUT=$("$SF/bin/review-rules.sh" list ENG-4 "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" 2>&1); rc=$?
ok "list with no worktree and no PR exits 4 and prints no path" "[ $rc = 4 ] && [ -z \"\$OUT\" ]"
BLOCK4=$("$SF/bin/review-rules.sh" block ENG-4 "" 2>&1); rc=$?
ok "block without a list still exits 0" "[ $rc = 0 ]"
ok "block fallback says the list could not be read and asks for FILE lines" "printf '%s\n' \"\$BLOCK4\" | grep -q 'changed file list could not be read automatically' && printf '%s\n' \"\$BLOCK4\" | grep -qx 'FILE <path>: reviewed' && printf '%s\n' \"\$BLOCK4\" | grep -qx 'FILE <path>: skipped - <reason>'"
ok "block fallback tells the reviewer to write only the path without the bracketed note" "printf '%s\n' \"\$BLOCK4\" | grep -q 'Write only the path in the FILE line, without the note in brackets.'"
ok "block fallback keeps the concrete failure closing rule once" "[ \$(printf '%s\n' \"\$BLOCK4\" | grep -c 'Report only a problem you can explain with a concrete failure') = 1 ]"
OUT=$("$SF/bin/review-rules.sh" verify ENG-4 "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" "$T/reply3" 2>&1); rc=$?
ok "verify without a list or worktree exits 4" "[ $rc = 4 ] && [ -z \"\$OUT\" ]"

echo "--- a path with a newline is dropped, counted and reported as unlistable"
claim ENG-5
W5=$(worktree ENG-5)
git -C "$W5" pull -q origin main
printf 'n\n' > "$W5/$(printf 'odd\nname.txt')"
printf 'ok\n' > "$W5/plain.txt"
git -C "$W5" add -A
git -C "$W5" commit -q -m "newline path"
HEAD5=$(git -C "$W5" rev-parse HEAD)
LIST5=$("$SF/bin/review-rules.sh" list ENG-5 "$HEAD5"); rc=$?
ok "list with a newline path exits 0 and keeps the listable path" "[ $rc = 0 ] && grep -qxF 'A	plain.txt' '$LIST5' && ! grep -q 'odd' '$LIST5'"
ok "list counts the unlistable path in the sidecar" "[ \"\$(cat '$LIST5.unlistable' 2>/dev/null)\" = 1 ]"
BLOCK5=$("$SF/bin/review-rules.sh" block ENG-5 "$HEAD5" 2>&1)
ok "block reports the unlistable path" "printf '%s\n' \"\$BLOCK5\" | grep -q 'Unlistable paths: 1 path'"
printf 'FILE plain.txt: reviewed\n' > "$T/reply5"
OUT=$("$SF/bin/review-rules.sh" verify ENG-5 "$HEAD5" "$T/reply5" 2>&1); rc=$?
ok "verify reports the unlistable path and still accepts the listable files" "[ $rc = 0 ] && printf '%s\n' \"\$OUT\" | grep -q '^UNLISTABLE 1 path' && printf '%s\n' \"\$OUT\" | grep -q '1 of 1 accounted for'"
ok "summary mentions the unlistable path" "'$SF/bin/review-rules.sh' summary ENG-5 '$HEAD5' '$T/reply5' | grep -q '1 unlistable path'"

echo "--- forge file list fallback when git is unavailable and a PR is passed"
claim ENG-6
LIST6=$(STUB_FILES_JSON='[{"path":"src/changed.py"},{"path":"src/new name.ts","previousPath":"src/old name.ts"}]' "$SF/bin/review-rules.sh" list ENG-6 "abcdef1234567890" 9); rc=$?
ok "forge fallback writes a list with M and rename source" "[ $rc = 0 ] && grep -qxF 'M	src/changed.py' '$LIST6' && grep -qxF 'R src/old name.ts	src/new name.ts' '$LIST6'"
BLOCK6=$("$SF/bin/review-rules.sh" block ENG-6 "abcdef1234567890" 9 2>&1)
ok "forge fallback block annotates the rename from previousPath" "printf '%s\n' \"\$BLOCK6\" | grep -qxF -- '- src/new name.ts (renamed from src/old name.ts)'"

echo "--- no em or en dash in the script, block or rule text"
DASH=$(LC_ALL=C grep -nE $'\xe2\x80\x94|\xe2\x80\x93' "$D/bin/review-rules.sh" 2>/dev/null || true)
ok "bin/review-rules.sh has no em or en dash" "[ -z \"\$DASH\" ]"
DASH=$(printf '%s\n%s\n' "$BLOCK1" "$BLOCK4" | LC_ALL=C grep -nE $'\xe2\x80\x94|\xe2\x80\x93' || true)
ok "the review block and rule text have no em or en dash" "[ -z \"\$DASH\" ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ "$fail" = 0 ]
