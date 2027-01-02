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
BLOCK6=$(STUB_FILES_JSON='[{"path":"src/changed.py"},{"path":"src/new name.ts","previousPath":"src/old name.ts"}]' "$SF/bin/review-rules.sh" block ENG-6 "abcdef1234567890" 9 2>&1)
ok "forge fallback block annotates the rename from previousPath" "printf '%s\n' \"\$BLOCK6\" | grep -qxF -- '- src/new name.ts (renamed from src/old name.ts)'"

echo "--- trailing whitespace on FILE lines is ignored while the path stays byte for byte"
claim ENG-12
W12=$(worktree ENG-12)
git -C "$W12" pull -q origin main
printf 'edge\n' > "$W12/ edge.txt"
printf 'trail\n' > "$W12/trail "
printf 'plain\n' > "$W12/plain.txt"
printf '{}\n' > "$W12/deps.lock"
git -C "$W12" add -A
git -C "$W12" commit -q -m "paths with edge spaces and a lock file"
HEAD12=$(git -C "$W12" rev-parse HEAD)
"$SF/bin/review-rules.sh" block ENG-12 "$HEAD12" >/dev/null 2>&1
LIST12=$("$SF/bin/review-rules.sh" list ENG-12 "$HEAD12")
ok "trailing whitespace scenario: the list keeps the leading and trailing space paths byte for byte" "grep -qxF 'A	 edge.txt' '$LIST12' && grep -qxF 'A	trail ' '$LIST12' && grep -qxF 'A	plain.txt' '$LIST12' && grep -qxF 'A	deps.lock' '$LIST12'"
{
  printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\n' "$HEAD12"
  printf 'FILE  edge.txt: reviewed \r   \n'
  printf 'FILE trail : reviewed\t\n'
  printf 'FILE plain.txt: reviewed   \r\n'
  printf 'FILE deps.lock: skipped - generated lock file \r  \n'
} > "$T/reply12"
OUT=$("$SF/bin/review-rules.sh" verify ENG-12 "$HEAD12" "$T/reply12"); rc=$?
ok "trailing whitespace: reviewed lines with trailing spaces, a tab and CR plus spaces verify complete" "[ $rc = 0 ] && printf '%s\n' \"\$OUT\" | grep -q 'Files: 4 of 4 accounted for, 1 skipped.'"
ok "trailing whitespace: the skipped line with trailing CR plus spaces keeps its reason" "! printf '%s\n' \"\$OUT\" | grep -q -E '^(MISSING|NOREASON|EXTRA) '"
{
  printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\n' "$HEAD12"
  printf 'FILE  edge.txt: reviewed\n'
  printf 'FILE trail : reviewed\n'
  printf 'FILE plain.txt: reviewed\n'
  printf 'FILE deps.lock: skipped -   \n'
} > "$T/reply12b"
OUT=$("$SF/bin/review-rules.sh" verify ENG-12 "$HEAD12" "$T/reply12b"); rc=$?
ok "trailing whitespace: a skipped line with only trailing spaces is NOREASON, not missing" "[ $rc = 3 ] && printf '%s\n' \"\$OUT\" | grep -qx 'NOREASON deps.lock' && ! printf '%s\n' \"\$OUT\" | grep -q -E '^(MISSING|EXTRA) '"

echo "--- block refreshes the base branch and rebuilds the list; verify and summary use the shown list"
worktree_on() { # KEY ORIGIN -> prints the worktree path, a fresh clone of ORIGIN
  local w
  w="$HOME/orca/workspaces/test-app/$(echo "$1" | tr A-Z a-z)-wt"
  rm -rf "$w"
  git clone -q "$2" "$w"
  git -C "$w" config user.email factory@example.com
  git -C "$w" config user.name "Software Factory"
  printf '%s\n' "$w"
}

# (a) stale origin/main, and (b) the same head asked twice after the base moves again.
git init -q --bare -b main "$T/refresh-origin.git"
git init -q -b main "$T/refresh-base"
git -C "$T/refresh-base" config user.email factory@example.com
git -C "$T/refresh-base" config user.name "Software Factory"
printf 'base\n' > "$T/refresh-base/base.txt"
git -C "$T/refresh-base" add base.txt
git -C "$T/refresh-base" commit -q -m "base commit"
git -C "$T/refresh-base" remote add origin "$T/refresh-origin.git"
git -C "$T/refresh-base" push -q origin main

claim ENG-7
W7=$(worktree_on ENG-7 "$T/refresh-origin.git")
printf 'included\n' > "$W7/included.sh"
git -C "$W7" add included.sh
git -C "$W7" commit -q -m "branch commit included by base later"
git -C "$W7" branch -f stage1 HEAD
printf 'remaining\n' > "$W7/remaining.sh"
git -C "$W7" add remaining.sh
git -C "$W7" commit -q -m "branch commit still on the branch"
H7=$(git -C "$W7" rev-parse HEAD)
# The base on the forge now contains the first branch commit; the worktree origin/main is stale.
git -C "$T/refresh-base" fetch -q "$W7" stage1
git -C "$T/refresh-base" merge -q --ff-only FETCH_HEAD
git -C "$T/refresh-base" push -q origin main

BLOCK7=$("$SF/bin/review-rules.sh" block ENG-7 "$H7" 2>"$T/err7"); rc=$?
LIST7=$("$SF/bin/review-rules.sh" list ENG-7 "$H7")
ok "stale origin/main: block fetches the base and lists only the refreshed diff" "[ $rc = 0 ] && printf '%s\n' \"\$BLOCK7\" | grep -qxF -- '- remaining.sh' && ! printf '%s\n' \"\$BLOCK7\" | grep -qF 'included.sh' && ! printf '%s\n' \"\$BLOCK7\" | grep -qF 'base.txt' && [ \$(wc -l < '$LIST7' | tr -d ' ') = 1 ]"
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE remaining.sh: reviewed\nNo findings.\n' "$H7" > "$T/reply7a"
OUT=$("$SF/bin/review-rules.sh" verify ENG-7 "$H7" "$T/reply7a"); rc=$?
ok "stale origin/main: a complete reply for the refreshed list verifies as complete" "[ $rc = 0 ] && printf '%s\n' \"\$OUT\" | grep -q 'Files: 1 of 1 accounted for, 0 skipped.'"

# Move the base again to include the second branch commit, then ask for the same head again.
git -C "$T/refresh-base" fetch -q "$W7" main
git -C "$T/refresh-base" merge -q --ff-only FETCH_HEAD
git -C "$T/refresh-base" push -q origin main
BLOCK7B=$("$SF/bin/review-rules.sh" block ENG-7 "$H7" 2>"$T/err7b"); rc=$?
LIST7B=$("$SF/bin/review-rules.sh" list ENG-7 "$H7")
ok "same head asked twice: the moved base rebuilds and replaces the list with the new diff" "[ $rc = 0 ] && printf '%s\n' \"\$BLOCK7B\" | grep -q '0 files' && ! printf '%s\n' \"\$BLOCK7B\" | grep -qF 'remaining.sh' && [ \$(wc -l < '$LIST7B' | tr -d ' ') = 0 ]"
OUT=$("$SF/bin/review-rules.sh" verify ENG-7 "$H7" "$T/reply7a"); rc=$?
ok "same head asked twice: the old complete reply is now extra against the refreshed list" "[ $rc = 3 ] && printf '%s\n' \"\$OUT\" | grep -qx 'EXTRA remaining.sh'"

# (c) the base moves after block: verify and summary still accept the list that was shown.
git init -q --bare -b main "$T/shown-origin.git"
git init -q -b main "$T/shown-base"
git -C "$T/shown-base" config user.email factory@example.com
git -C "$T/shown-base" config user.name "Software Factory"
printf 'base\n' > "$T/shown-base/base.txt"
git -C "$T/shown-base" add base.txt
git -C "$T/shown-base" commit -q -m "base commit"
git -C "$T/shown-base" remote add origin "$T/shown-origin.git"
git -C "$T/shown-base" push -q origin main

claim ENG-8
W8=$(worktree_on ENG-8 "$T/shown-origin.git")
printf 'alpha\n' > "$W8/alpha.sh"
git -C "$W8" add alpha.sh
git -C "$W8" commit -q -m "add alpha"
git -C "$W8" branch -f stage1 HEAD
printf 'beta\n' > "$W8/beta.sh"
git -C "$W8" add beta.sh
git -C "$W8" commit -q -m "add beta"
H8=$(git -C "$W8" rev-parse HEAD)
BLOCK8=$("$SF/bin/review-rules.sh" block ENG-8 "$H8" 2>"$T/err8"); rc=$?
LIST8=$("$SF/bin/review-rules.sh" list ENG-8 "$H8")
ok "base moves after block: block shows both changed files" "[ $rc = 0 ] && printf '%s\n' \"\$BLOCK8\" | grep -qxF -- '- alpha.sh' && printf '%s\n' \"\$BLOCK8\" | grep -qxF -- '- beta.sh' && [ \$(wc -l < '$LIST8' | tr -d ' ') = 2 ]"
# The base on the forge now includes alpha.sh, but the reviewer's displayed list is not refreshed.
git -C "$T/shown-base" fetch -q "$W8" stage1
git -C "$T/shown-base" merge -q --ff-only FETCH_HEAD
git -C "$T/shown-base" push -q origin main
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE alpha.sh: reviewed\nFILE beta.sh: reviewed\nNo findings.\n' "$H8" > "$T/reply8"
OUT=$("$SF/bin/review-rules.sh" verify ENG-8 "$H8" "$T/reply8"); rc=$?
SUM=$("$SF/bin/review-rules.sh" summary ENG-8 "$H8" "$T/reply8"); src=$?
ok "base moves after block: verify still accepts the complete reply to the shown list" "[ $rc = 0 ] && printf '%s\n' \"\$OUT\" | grep -q 'Files: 2 of 2 accounted for, 0 skipped.'"
ok "base moves after block: summary still uses the shown list" "[ $src = 0 ] && [ '$SUM' = 'Files: 2 of 2 accounted for, 0 skipped.' ] && [ \$(wc -l < '$LIST8' | tr -d ' ') = 2 ] && grep -qxF 'A	alpha.sh' '$LIST8' && grep -qxF 'A	beta.sh' '$LIST8'"

# (d) fetch fails: the list is still built from the existing origin/<base> ref.
claim ENG-9
W9=$(worktree_on ENG-9 "$T/shown-origin.git")
printf 'delta\n' > "$W9/delta.sh"
git -C "$W9" add delta.sh
git -C "$W9" commit -q -m "add delta"
H9=$(git -C "$W9" rev-parse HEAD)
git -C "$W9" remote set-url origin "$T/no-such-remote.git"
BLOCK9=$("$SF/bin/review-rules.sh" block ENG-9 "$H9" 2>"$T/err9"); rc=$?
LIST9=$("$SF/bin/review-rules.sh" list ENG-9 "$H9")
ok "fetch fails: block warns on stderr and still builds the list from the existing ref" "[ $rc = 0 ] && grep -q 'fetch of origin/main failed' '$T/err9' && grep -q 'using the existing ref' '$T/err9' && printf '%s\n' \"\$BLOCK9\" | grep -qxF -- '- delta.sh' && ! printf '%s\n' \"\$BLOCK9\" | grep -qF 'alpha.sh' && grep -qxF 'A	delta.sh' '$LIST9'"
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE delta.sh: reviewed\nNo findings.\n' "$H9" > "$T/reply9"
OUT=$("$SF/bin/review-rules.sh" verify ENG-9 "$H9" "$T/reply9"); rc=$?
ok "fetch fails: a complete reply for the existing ref list verifies as complete" "[ $rc = 0 ] && printf '%s\n' \"\$OUT\" | grep -q 'Files: 1 of 1 accounted for, 0 skipped.'"

# (e) the unlistable side file is removed together with the replaced list when it is no longer needed.
git init -q --bare -b main "$T/odd-origin.git"
git init -q -b main "$T/odd-base"
git -C "$T/odd-base" config user.email factory@example.com
git -C "$T/odd-base" config user.name "Software Factory"
printf 'base\n' > "$T/odd-base/base.txt"
git -C "$T/odd-base" add base.txt
git -C "$T/odd-base" commit -q -m "base commit"
git -C "$T/odd-base" remote add origin "$T/odd-origin.git"
git -C "$T/odd-base" push -q origin main

claim ENG-10
W10=$(worktree_on ENG-10 "$T/odd-origin.git")
printf 'odd\n' > "$W10/$(printf 'line\nbreak.txt')"
git -C "$W10" add -A
git -C "$W10" commit -q -m "add a path with a newline"
git -C "$W10" branch -f stage1 HEAD
printf 'plain\n' > "$W10/plain.txt"
git -C "$W10" add plain.txt
git -C "$W10" commit -q -m "add a plain file"
H10=$(git -C "$W10" rev-parse HEAD)
"$SF/bin/review-rules.sh" block ENG-10 "$H10" >/dev/null 2>&1
LIST10=$("$SF/bin/review-rules.sh" list ENG-10 "$H10")
ok "unlistable side file: the first block writes the side file with one unlistable path" "[ \"\$(cat '$LIST10.unlistable' 2>/dev/null)\" = 1 ] && grep -qxF 'A	plain.txt' '$LIST10'"
git -C "$T/odd-base" fetch -q "$W10" stage1
git -C "$T/odd-base" merge -q --ff-only FETCH_HEAD
git -C "$T/odd-base" push -q origin main
BLOCK10=$("$SF/bin/review-rules.sh" block ENG-10 "$H10" 2>"$T/err10"); rc=$?
LIST10B=$("$SF/bin/review-rules.sh" list ENG-10 "$H10")
ok "unlistable side file: rebuilding the list removes the stale side file together with it" "[ $rc = 0 ] && [ ! -e '$LIST10B.unlistable' ] && [ ! -e '$LIST10.unlistable' ] && ! printf '%s\n' \"\$BLOCK10\" | grep -q 'Unlistable paths' && grep -qxF 'A	plain.txt' '$LIST10B' && [ \$(wc -l < '$LIST10B' | tr -d ' ') = 1 ]"
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE plain.txt: reviewed\nNo findings.\n' "$H10" > "$T/reply10"
OUT=$("$SF/bin/review-rules.sh" verify ENG-10 "$H10" "$T/reply10"); rc=$?
ok "unlistable side file: verify is clean once the newline path is in the base" "[ $rc = 0 ] && printf '%s\n' \"\$OUT\" | grep -q 'Files: 1 of 1 accounted for, 0 skipped.' && ! printf '%s\n' \"\$OUT\" | grep -q 'UNLISTABLE'"

# A failed rebuild behaves as no list instead of silently reusing the old cache.
claim ENG-11
W11=$(worktree_on ENG-11 "$T/shown-origin.git")
printf 'old\n' > "$W11/old.sh"
git -C "$W11" add old.sh
git -C "$W11" commit -q -m "add old file"
H11=$(git -C "$W11" rev-parse HEAD)
"$SF/bin/review-rules.sh" block ENG-11 "$H11" >/dev/null 2>&1
LIST11=$("$SF/bin/review-rules.sh" list ENG-11 "$H11")
rm -rf "$W11"
BLOCK11=$("$SF/bin/review-rules.sh" block ENG-11 "$H11" 2>/dev/null); rc=$?
ok "failed rebuild: block behaves as no list instead of reusing the old cache" "[ $rc = 0 ] && printf '%s\n' \"\$BLOCK11\" | grep -q 'changed file list could not be read automatically' && [ ! -e '$LIST11' ] && ! find '$SF/tmp' -maxdepth 1 -name 'review-files-ENG-11-*.tmp.*' -print 2>/dev/null | grep -q ."
OUT=$("$SF/bin/review-rules.sh" verify ENG-11 "$H11" "$T/reply10" 2>&1); rc=$?
ok "failed rebuild: verify has no old list to compare against and exits 4" "[ $rc = 4 ] && [ -z \"\$OUT\" ]"

echo "--- scoped checklist uses the approved base and never collides with the full list"
git init -q --bare -b main "$T/scoped-origin.git"
git init -q -b main "$T/scoped-base"
git -C "$T/scoped-base" config user.email factory@example.com
git -C "$T/scoped-base" config user.name "Software Factory"
printf 'base\n' > "$T/scoped-base/base.txt"
git -C "$T/scoped-base" add base.txt
git -C "$T/scoped-base" commit -q -m "base commit"
git -C "$T/scoped-base" remote add origin "$T/scoped-origin.git"
git -C "$T/scoped-base" push -q origin main
claim ENG-12
W12=$(worktree_on ENG-12 "$T/scoped-origin.git")
printf 'approved\n' > "$W12/approved.sh"
git -C "$W12" add approved.sh
git -C "$W12" commit -q -m "approved commit"
A12=$(git -C "$W12" rev-parse HEAD)
printf 'new\n' > "$W12/new.sh"
git -C "$W12" add new.sh
git -C "$W12" commit -q -m "small follow-up"
H12=$(git -C "$W12" rev-parse HEAD)
FULL12=$("$SF/bin/review-rules.sh" list ENG-12 "$H12")
SCOPED12=$("$SF/bin/review-rules.sh" list ENG-12 "$H12" 101 "$A12")
ok "scoped list uses a different cache file from the full list for the same head" "[ -f '$FULL12' ] && [ -f '$SCOPED12' ] && [ '$FULL12' != '$SCOPED12' ]"
ok "full list has both files and scoped list has only the file since the approved head" "grep -qxF 'A	approved.sh' '$FULL12' && grep -qxF 'A	new.sh' '$FULL12' && ! grep -qF 'approved.sh' '$SCOPED12' && grep -qxF 'A	new.sh' '$SCOPED12'"
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nSCOPE: SHORT %s\nFILE new.sh: reviewed\nNo findings.\n' "$H12" "${A12:0:7}" > "$T/reply12"
OUT=$("$SF/bin/review-rules.sh" verify ENG-12 "$H12" "$T/reply12" "$A12"); rc=$?
ok "scoped verify checks only the file since the approved head" "[ $rc = 0 ] && printf '%s\n' \"\$OUT\" | grep -q 'Files: 1 of 1 accounted for, 0 skipped.'"
BLOCK12=$("$SF/bin/review-rules.sh" block ENG-12 "$H12" 101 "$A12" 2>/dev/null)
ok "scoped block lists only the file since the approved head" "printf '%s\n' \"\$BLOCK12\" | grep -qxF -- '- new.sh' && ! printf '%s\n' \"\$BLOCK12\" | grep -qF 'approved.sh'"

echo "--- no em or en dash in the script, block or rule text"
DASH=$(LC_ALL=C grep -nE $'\xe2\x80\x94|\xe2\x80\x93' "$D/bin/review-rules.sh" 2>/dev/null || true)
ok "bin/review-rules.sh has no em or en dash" "[ -z \"\$DASH\" ]"
DASH=$(printf '%s\n%s\n' "$BLOCK1" "$BLOCK4" | LC_ALL=C grep -nE $'\xe2\x80\x94|\xe2\x80\x93' || true)
ok "the review block and rule text have no em or en dash" "[ -z \"\$DASH\" ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ "$fail" = 0 ]
