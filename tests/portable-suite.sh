#!/bin/bash
# tests/portable-suite.sh [REPO_DIR]
# Direct coverage for the helpers in tests/portable.sh: wait_for, copy_tree and git_init_fast.
# Uses throwaway directories and never touches the real environment.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-portable-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
. "$(dirname "$0")/portable.sh" || exit 2
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

echo "--- wait_for"
start=$(date +%s)
wait_for 10 true; rc=$?
elapsed=$(( $(date +%s) - start ))
ok "wait_for returns 0 as soon as the command holds" "[ $rc = 0 ] && [ $elapsed -le 1 ]"
start=$(date +%s)
wait_for 1 false; rc=$?
elapsed=$(( $(date +%s) - start ))
ok "wait_for returns 1 after the timeout when the command never holds" "[ $rc = 1 ] && [ $elapsed -le 3 ]"
( sleep 0.2; : > "$T/marker" ) &
waiter=$!
wait_for 10 test -f "$T/marker"; rc=$?
wait "$waiter"
ok "wait_for succeeds once a delayed condition appears" "[ $rc = 0 ]"
start=$(date +%s)
wait_for 20 true; rc=$?
elapsed=$(( $(date +%s) - start ))
ok "wait_for does not wait the full timeout on success" "[ $rc = 0 ] && [ $elapsed -le 1 ]"

echo "--- copy_tree"
mkdir -p "$T/src/sub"
printf 'hello\n' > "$T/src/file.txt"
printf '#!/bin/bash\necho hi\n' > "$T/src/sub/run.sh"
chmod +x "$T/src/sub/run.sh"
ln -s file.txt "$T/src/link.txt"
before=$(tree_stat "$T/src")
copy_tree "$T/src" "$T/dst" || exit 2
ok "copy_tree reproduces a tree byte for byte" "[ \"\$(tree_stat '$T/dst' | cut -d' ' -f1-2)\" = \"\$(printf '%s\n' '$before' | cut -d' ' -f1-2)\" ] && cmp -s '$T/src/file.txt' '$T/dst/file.txt'"
ok "copy_tree copies symlinks and executable bits" "[ -L '$T/dst/link.txt' ] && [ -x '$T/dst/sub/run.sh' ] && [ \"\$(readlink '$T/dst/link.txt')\" = file.txt ]"
printf 'changed\n' > "$T/dst/file.txt"
ok "copy_tree leaves the source untouched after the destination is modified" "[ \"\$(cat '$T/src/file.txt')\" = hello ]"

# Still works when the clone path is refused: run in a fresh shell with a cp shim that rejects -c.
mkdir -p "$T/cpstub"
real_cp=$(command -v cp)
cat > "$T/cpstub/cp" <<EOF
#!/bin/bash
for a in "\$@"; do case "\$a" in *c*) case "\$a" in -*c*) exit 1;; esac;; esac; done
exec "$real_cp" "\$@"
EOF
chmod +x "$T/cpstub/cp"
rm -rf "$T/dst2"
PATH="$T/cpstub:$PATH" bash -c '. "$1"; copy_tree "$2" "$3"' _ "$(dirname "$0")/portable.sh" "$T/src" "$T/dst2"; rc=$?
ok "copy_tree still works when the clone path is refused" "[ $rc = 0 ] && cmp -s '$T/src/file.txt' '$T/dst2/file.txt' && [ -L '$T/dst2/link.txt' ] && [ -x '$T/dst2/sub/run.sh' ]"

echo "--- git_init_fast"
git_init_fast "$T/repo" main || exit 2
ok "git_init_fast creates a repository on the named branch" "[ \"\$(git -C '$T/repo' symbolic-ref --short HEAD)\" = main ] && [ \"\$(git -C '$T/repo' rev-parse --is-inside-work-tree)\" = true ]"
ok "git_init_fast copies no sample hooks" "[ ! -e '$T/repo/.git/hooks/pre-commit.sample' ] && [ ! -e '$T/repo/.git/hooks/pre-commit' ]"
git_init_fast "$T/repo2" topic/DEV-1 || exit 2
ok "git_init_fast honours a custom branch name" "[ \"\$(git -C '$T/repo2' symbolic-ref --short HEAD)\" = topic/DEV-1 ]"
printf 'x\n' > "$T/repo2/f"
git -C "$T/repo2" add -A
git -C "$T/repo2" -c user.name=Test -c user.email=test@example.com commit -qm init || exit 2
ok "git_init_fast creates a usable repository that can commit" "[ -n \"\$(git -C '$T/repo2' rev-parse HEAD)\" ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
