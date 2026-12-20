#!/bin/bash
# tests/backup-worktree-suite.sh [REPO_DIR]
# Runs bin/backup-worktree.sh against throwaway local git repositories in a fake HOME.
# Uses SF_TARGET as the backup root override and checks copying, no-ops, retention and pruning.
# Real tools and the real HOME untouched. Exit 0 only if every test passes.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-backup-worktree-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co" "$T/target"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
unset FACTORY_WORKSPACE_BACKUP_KEEP SF_TARGET
SF="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
exit 0
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$T/stub/"*
export STUB_LOG="$T/stub.log"

git init -q -b main "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=w CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null >/dev/null 2>&1 || exit 2
HELPER="$SF/bin/backup-worktree.sh"
[ -x "$HELPER" ] || { echo "missing installed helper $HELPER" >&2; exit 2; }

make_repo() { # PATH
  mkdir -p "$1" || return 1
  git init -q -b main "$1" || return 1
  git -C "$1" config user.name Test
  git -C "$1" config user.email test@example.com
  mkdir -p "$1/src"
  printf 'base\n' > "$1/README.md"
  printf 'original\n' > "$1/src/mod.txt"
  printf 'keep\n' > "$1/src/keep.txt"
  git -C "$1" add -A
  git -C "$1" commit -qm initial
}
count_backups() { find "$1/backups" -mindepth 1 -maxdepth 1 -type d -name 'workspace-*' 2>/dev/null | wc -l | tr -d ' '; }

echo "--- copies untracked and modified files preserving relative paths"
WT="$T/wt1"; make_repo "$WT" || exit 2
printf 'modified\n' > "$WT/src/mod.txt"
mkdir -p "$WT/docs/nested"
printf 'new file\n' > "$WT/docs/nested/new.txt"
printf 'root untracked\n' > "$WT/notes.txt"
BEFORE=0; [ -f "$SF/logs/factory.jsonl" ] && BEFORE=$(wc -l < "$SF/logs/factory.jsonl")
out=$(SF_TARGET="$T/target" "$HELPER" "$WT" ENG-1); rc=$?
BK=$(printf '%s\n' "$out" | tail -1)
ok "helper exits 0 and prints the backup path under SF_TARGET" "[ $rc = 0 ] && case '$BK' in '$T/target'/backups/workspace-*) true;; *) false;; esac && [ -d '$BK' ]"
ok "modified tracked file is copied with its new contents" "[ -f '$BK/src/mod.txt' ] && grep -qx modified '$BK/src/mod.txt'"
ok "untracked nested and root files are copied at the same relative paths" "[ -f '$BK/docs/nested/new.txt' ] && grep -qx 'new file' '$BK/docs/nested/new.txt' && [ -f '$BK/notes.txt' ] && grep -qx 'root untracked' '$BK/notes.txt'"
ok "untouched tracked files are not copied" "[ ! -e '$BK/src/keep.txt' ] && [ ! -e '$BK/src/untouched' ]"
AFTER=0; [ -f "$SF/logs/factory.jsonl" ] && AFTER=$(wc -l < "$SF/logs/factory.jsonl")
ok "helper writes one valid factory.jsonl log entry naming the backup" "[ '$((AFTER - BEFORE))' = 1 ] && tail -1 '$SF/logs/factory.jsonl' | jq -e --arg b '$BK' '.stage==\"backup\" and .issue==\"ENG-1\" and (.result|contains(\$b))' >/dev/null"

echo "--- clean worktree is a no-op"
WT2="$T/wt2"; make_repo "$WT2" || exit 2
before=$(count_backups "$T/target")
out=$(SF_TARGET="$T/target" "$HELPER" "$WT2" ENG-2); rc=$?
after=$(count_backups "$T/target")
ok "clean worktree exits 0, prints nothing to back up and creates no backup" "[ $rc = 0 ] && printf '%s' '$out' | grep -q 'nothing to back up' && [ '$before' = '$after' ]"

echo "--- missing or empty worktree path is a no-op"
out=$(SF_TARGET="$T/target" "$HELPER" "$T/does-not-exist" ENG-3); rc=$?
after=$(count_backups "$T/target")
ok "missing worktree exits 0 and creates no backup" "[ $rc = 0 ] && printf '%s' '$out' | grep -q 'nothing to back up' && [ '$after' = '$before' ]"
out=$(SF_TARGET="$T/target" "$HELPER" "" ENG-3); rc=$?
after=$(count_backups "$T/target")
ok "empty worktree argument exits 0 and creates no backup" "[ $rc = 0 ] && printf '%s' '$out' | grep -q 'nothing to back up' && [ '$after' = '$before' ]"

echo "--- retention keeps the newest KEEP backups (default 10)"
RT="$T/retention-target"; WT3="$T/wt3"; make_repo "$WT3" || exit 2
printf 'retained\n' > "$WT3/untracked.txt"
mkdir -p "$RT/backups"
for i in $(seq -w 1 11); do mkdir -p "$RT/backups/workspace-20000101T0000${i}Z"; done
out=$(SF_TARGET="$RT" "$HELPER" "$WT3" ENG-4); rc=$?
newbk=$(printf '%s\n' "$out" | tail -1)
cnt=$(count_backups "$RT")
ok "after a backup only the newest KEEP workspace backups remain" "[ $rc = 0 ] && [ '$cnt' = 10 ] && [ -d '$newbk' ] && [ ! -d '$RT/backups/workspace-20000101T000001Z' ] && [ ! -d '$RT/backups/workspace-20000101T000002Z' ]"
ok "oldest pre-created backup is deleted and newer ones remain" "[ ! -d '$RT/backups/workspace-20000101T000001Z' ] && [ -d '$RT/backups/workspace-20000101T000003Z' ] && [ -d '$RT/backups/workspace-20000101T000011Z' ]"

echo "--- file names with a quote or a space are backed up, not silently skipped"
WT5="$T/wt5"; make_repo "$WT5" || exit 2
SNAME='has space.txt'; QNAME='has"quote.txt'
printf 'spacey\n' > "$WT5/$SNAME"
printf 'quoted\n' > "$WT5/$QNAME"
out=$(SF_TARGET="$T/target" "$HELPER" "$WT5" ENG-8); rc=$?
# shellcheck disable=SC2034 # used inside the eval'd ok() assertions below
BK5=$(printf '%s\n' "$out" | tail -1)
ok "helper exits 0 when a worktree has a space-named file" '[ "$rc" = 0 ]'
ok "a file name with a space is backed up with its contents" '[ -f "$BK5/$SNAME" ] && grep -qx spacey "$BK5/$SNAME"'
ok "a file name with a double quote is backed up with its contents" '[ -f "$BK5/$QNAME" ] && grep -qx quoted "$BK5/$QNAME"'

echo "--- two backups stamped the same second get different destinations"
mkdir -p "$T/datestub"
cat > "$T/datestub/date" <<'EOS'
#!/bin/bash
if [ "$1" = -u ] && [ "$2" = "+%Y%m%dT%H%M%SZ" ]; then echo "20260101T000000Z"; exit 0; fi
exec /bin/date "$@"
EOS
chmod +x "$T/datestub/date"
CT="$T/collision-target"
WTA="$T/wta"; make_repo "$WTA" || exit 2
printf 'from A\n' > "$WTA/same.txt"
WTB="$T/wtb"; make_repo "$WTB" || exit 2
printf 'from B\n' > "$WTB/same.txt"
outA=$(PATH="$T/datestub:$PATH" SF_TARGET="$CT" "$HELPER" "$WTA" ENG-9)
# shellcheck disable=SC2034 # used inside the eval'd ok() assertions below
rcA=$?
# shellcheck disable=SC2034 # used inside the eval'd ok() assertions below
BKA=$(printf '%s\n' "$outA" | tail -1)
outB=$(PATH="$T/datestub:$PATH" SF_TARGET="$CT" "$HELPER" "$WTB" ENG-10)
# shellcheck disable=SC2034 # used inside the eval'd ok() assertions below
rcB=$?
# shellcheck disable=SC2034 # used inside the eval'd ok() assertions below
BKB=$(printf '%s\n' "$outB" | tail -1)
ok "both same-second backups exit 0" '[ "$rcA" = 0 ] && [ "$rcB" = 0 ]'
ok "two backups stamped the same second get different destinations" '[ "$BKA" != "$BKB" ]'
ok "both same-second backups keep their own file contents, no overwrite" 'grep -qx "from A" "$BKA/same.txt" && grep -qx "from B" "$BKB/same.txt"'

echo "--- a deleted tracked file and a dangling symlink do not fail the backup"
WT6="$T/wt6"; make_repo "$WT6" || exit 2
rm "$WT6/src/keep.txt"
ln -s /does-not-exist "$WT6/dangling-link"
printf 'untracked\n' > "$WT6/notes.txt"
out=$(SF_TARGET="$T/target" "$HELPER" "$WT6" ENG-6); rc=$?
# shellcheck disable=SC2034 # used inside the eval'd ok() assertions below
BK6=$(printf '%s\n' "$out" | tail -1)
ok "helper exits 0 when a tracked file is deleted and a symlink is dangling" '[ "$rc" = 0 ] && [ -d "$BK6" ]'
ok "the deleted tracked file is not present in the backup" '[ ! -e "$BK6/src/keep.txt" ]'
ok "the dangling symlink is backed up as a symlink" '[ -L "$BK6/dangling-link" ]'
ok "the untracked file alongside the deletion is still backed up" '[ -f "$BK6/notes.txt" ] && grep -qx untracked "$BK6/notes.txt"'

echo "--- git status failure is propagated instead of reporting a clean workspace"
WT7="$T/wt7"; make_repo "$WT7" || exit 2
printf 'untracked\n' > "$WT7/untracked.txt"
printf 'garbage not an index' > "$WT7/.git/index"
before=$(count_backups "$T/target")
out=$(SF_TARGET="$T/target" "$HELPER" "$WT7" ENG-7 2>"$T/wt7-err.log"); rc=$?
after=$(count_backups "$T/target")
ok "git status failure makes the helper exit 1" '[ "$rc" = 1 ]'
ok "git status failure leaves stdout empty and creates no backup" "[ -z '$out' ] && [ '$after' = '$before' ]"
ok "git status failure is reported on stderr" "grep -q 'git status failed' '$T/wt7-err.log'"

echo "--- an unstaged rename marked with git add -N (status \" R\") is backed up, not mis-parsed"
WT9="$T/wt9"; make_repo "$WT9" || exit 2
printf 'rename me\n' > "$WT9/old.txt"
git -C "$WT9" add old.txt
git -C "$WT9" commit -qm "add old.txt"
mv "$WT9/old.txt" "$WT9/new.txt"
git -C "$WT9" add -N new.txt
out=$(SF_TARGET="$T/target" "$HELPER" "$WT9" ENG-11); rc=$?
# shellcheck disable=SC2034 # used inside the eval'd ok() assertions below
BK9=$(printf '%s\n' "$out" | tail -1)
ok "helper exits 0 instead of mis-parsing the original path as a bogus status entry" '[ "$rc" = 0 ] && [ -d "$BK9" ]'
ok "the renamed file is backed up under its new path with its contents" '[ -f "$BK9/new.txt" ] && grep -qx "rename me" "$BK9/new.txt"'
ok "no stray entry from the mis-parsed original path is created" '[ ! -e "$BK9/old.txt" ] && [ ! -e "$BK9/.txt" ]'

echo "--- retention never deletes the backup just created, even on a name-sort collision"
mkdir -p "$T/datestub2"
cat > "$T/datestub2/date" <<'EOS'
#!/bin/bash
if [ "$1" = -u ] && [ "$2" = "+%Y%m%dT%H%M%SZ" ]; then echo "20260101T000000Z"; exit 0; fi
exec /bin/date "$@"
EOS
chmod +x "$T/datestub2/date"
CT2="$T/collision-keep1-target"
mkdir -p "$CT2/backups/workspace-20260101T000000Z.zzzzzz"
WT8="$T/wt8"; make_repo "$WT8" || exit 2
printf 'untracked\n' > "$WT8/untracked.txt"
out=$(PATH="$T/datestub2:$PATH" FACTORY_WORKSPACE_BACKUP_KEEP=1 SF_TARGET="$CT2" "$HELPER" "$WT8" ENG-9b); rc=$?
# shellcheck disable=SC2034 # used inside the eval'd ok() assertions below
BK8=$(printf '%s\n' "$out" | tail -1)
ok "the just-created backup survives a same-stamp name-sort collision" '[ "$rc" = 0 ] && [ -d "$BK8" ]'
ok "the older same-stamp backup is pruned instead of the new one" '[ "$(count_backups "$CT2")" = 1 ] && [ ! -d "$CT2/backups/workspace-20260101T000000Z.zzzzzz" ]'

echo "--- FACTORY_WORKSPACE_BACKUP_KEEP override is respected"
OT="$T/override-target"; WT4="$T/wt4"; make_repo "$WT4" || exit 2
printf 'override\n' > "$WT4/untracked.txt"
mkdir -p "$OT/backups"
mkdir -p "$OT/backups/workspace-20000101T000001Z" "$OT/backups/workspace-20000101T000002Z"
out=$(FACTORY_WORKSPACE_BACKUP_KEEP=2 SF_TARGET="$OT" "$HELPER" "$WT4" ENG-5); rc=$?
cnt=$(count_backups "$OT")
newbk=$(printf '%s\n' "$out" | tail -1)
ok "KEEP=2 leaves the new backup plus the newest older one" "[ $rc = 0 ] && [ '$cnt' = 2 ] && [ -d '$newbk' ] && [ ! -d '$OT/backups/workspace-20000101T000001Z' ] && [ -d '$OT/backups/workspace-20000101T000002Z' ]"

echo "--- DEV-271: two overlapping backups with KEEP=1 are serialized, not raced"
mkdir -p "$T/cpstub-hold"
cat > "$T/cpstub-hold/cp" <<'EOS'
#!/bin/bash
if [ -n "${BACKUP_TEST_HOLD:-}" ] && [ ! -f "$BACKUP_TEST_HOLD/released" ]; then
  touch "$BACKUP_TEST_HOLD/started"
  until [ -f "$BACKUP_TEST_HOLD/released" ]; do sleep 0.05; done
fi
exec /bin/cp "$@"
EOS
chmod +x "$T/cpstub-hold/cp"
CT3="$T/concurrent-target"
WTC="$T/wtc"; make_repo "$WTC" || exit 2
printf 'from C\n' > "$WTC/untracked.txt"
WTD="$T/wtd"; make_repo "$WTD" || exit 2
printf 'from D\n' > "$WTD/untracked.txt"
HOLD="$T/concurrent-hold"; mkdir -p "$HOLD"
PATH="$T/cpstub-hold:$PATH" BACKUP_TEST_HOLD="$HOLD" FACTORY_WORKSPACE_BACKUP_KEEP=1 SF_TARGET="$CT3" "$HELPER" "$WTC" ENG-20 > "$T/outC" 2>&1 &
pA=$!
i=0
until [ -f "$HOLD/started" ] || [ "$i" -ge 100 ]; do sleep 0.05; i=$((i+1)); done
ok "the first backup reaches its copy step (holds the shared lock)" "[ -f '$HOLD/started' ]"
cnt=$(count_backups "$CT3")
ok "the first backup's destination exists while it is still copying" "[ '$cnt' = 1 ]"
FACTORY_WORKSPACE_BACKUP_KEEP=1 SF_TARGET="$CT3" "$HELPER" "$WTD" ENG-21 > "$T/outD" 2>&1 &
pB=$!
sleep 0.5
ok "the second overlapping backup waits instead of racing ahead" "kill -0 $pB 2>/dev/null"
cnt=$(count_backups "$CT3")
ok "the second backup has not created its own destination while waiting" "[ '$cnt' = 1 ]"
touch "$HOLD/released"
rcA=0; wait "$pA" || rcA=$?
# shellcheck disable=SC2034 # used inside the eval'd ok() assertions below
BKC=$(tail -1 "$T/outC")
rcB=0; wait "$pB" || rcB=$?
# shellcheck disable=SC2034 # used inside the eval'd ok() assertions below
BKD=$(tail -1 "$T/outD")
ok "both overlapping backups exit 0 once serialized" "[ $rcA = 0 ] && [ $rcB = 0 ]"
ok "the two overlapping backups get distinct destinations" '[ "$BKC" != "$BKD" ]'
cnt=$(count_backups "$CT3")
ok "KEEP=1 leaves exactly one backup once both have finished" "[ '$cnt' = 1 ]"
ok "the surviving backup is the second one, with its own uncorrupted content" '[ -d "$BKD" ] && [ ! -d "$BKC" ] && grep -qx "from D" "$BKD/untracked.txt"'

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
