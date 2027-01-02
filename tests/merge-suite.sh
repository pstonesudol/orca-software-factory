#!/bin/bash
# tests/merge-suite.sh [REPO_DIR]
# Runs bin/merge.sh against stub gh and orca in a fake HOME (deleted at the end). Checks the onApproval stop when bot merging is
# off (it must park the PR as green, reviewed and ready, never merge), and that a missing review still fails. Real tools untouched.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-merge-suite.XXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
. "$(dirname "$0")/portable.sh" || exit 2
mkdir -p "$T/home" "$T/stub" "$T/co"; export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SF="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
echo "--- unit: hunk_positions_ok verifies each shifted hunk's position against the base's own edit positions"
. "$D/bin/diff-checks.sh"
U="$T/hunk-unit"; mkdir -p "$U"; printf 'f.py\n' > "$U/base_files.txt"
cat > "$U/before.base" <<'EOF'
diff --git a/f.py b/f.py
--- a/f.py
+++ b/f.py
@@ -0,0 +1,2 @@
+# added one
+# added two
EOF
cat > "$U/before.old" <<'EOF'
diff --git a/f.py b/f.py
--- a/f.py
+++ b/f.py
@@ -10 +10 @@ def f():
 context1
-enabled = False
+enabled = True
EOF
cat > "$U/before.new" <<'EOF'
diff --git a/f.py b/f.py
--- a/f.py
+++ b/f.py
@@ -12 +12 @@ def f():
 context1
-enabled = False
+enabled = True
EOF
rc=0; hunk_positions_ok "$U/before.old" "$U/before.new" "$U/base_files.txt" "$U/before.base" || rc=$?
ok "unit: base edit entirely before the hunk shifts its start line and matches" "[ $rc = 0 ]"
cat > "$U/after.base" <<'EOF'
diff --git a/f.py b/f.py
--- a/f.py
+++ b/f.py
@@ -100 +100 @@ def tail():
-old tail
+new tail
EOF
cat > "$U/after.old" <<'EOF'
diff --git a/f.py b/f.py
--- a/f.py
+++ b/f.py
@@ -10,3 +10,3 @@ def f():
 context1
-enabled = False
+enabled = True
EOF
cat > "$U/after.new" <<'EOF'
diff --git a/f.py b/f.py
--- a/f.py
+++ b/f.py
@@ -10,3 +10,4 @@ def f():
 context1
-enabled = False
+enabled = True
EOF
rc=0; hunk_positions_ok "$U/after.old" "$U/after.new" "$U/base_files.txt" "$U/after.base" || rc=$?
ok "unit: base edit entirely after the hunk applies no offset and matches" "[ $rc = 0 ]"
cat > "$U/overlap.base" <<'EOF'
diff --git a/f.py b/f.py
--- a/f.py
+++ b/f.py
@@ -11,2 +11,2 @@
-old
+new
EOF
cat > "$U/overlap.old" <<'EOF'
diff --git a/f.py b/f.py
--- a/f.py
+++ b/f.py
@@ -12,3 +12,3 @@ def f():
 context1
-enabled = False
+enabled = True
EOF
cat > "$U/overlap.new" <<'EOF'
diff --git a/f.py b/f.py
--- a/f.py
+++ b/f.py
@@ -12,3 +12,4 @@ def f():
 context1
-enabled = False
+enabled = True
EOF
rc=0; hunk_positions_ok "$U/overlap.old" "$U/overlap.new" "$U/base_files.txt" "$U/overlap.base" || rc=$?
ok "unit: a base edit overlapping the hunk's own old range is not explained (fails even when the start line matches)" "[ $rc = 1 ]"
# PR 74 reproduction (shape): the base rewrote a README line above the PR hunk, changing only the section context text
# in the @@ header while the hunk body, path and line range stayed identical. Same patch id and shape after the fix.
cat > "$U/pr74.old" <<'EOF'
diff --git a/README.md b/README.md
--- a/README.md
+++ b/README.md
@@ -27,7 +27,7 @@ See [docs/INIT.md](docs/INIT.md) for the step-by-step install and [docs/GUIDE.md
 line one
 line two
 line three
-old label line
+new label line
 line four
 line five
 line six
EOF
cat > "$U/pr74.new" <<'EOF'
diff --git a/README.md b/README.md
--- a/README.md
+++ b/README.md
@@ -27,7 +27,7 @@ See [setup/INSTALL.md](setup/INSTALL.md) for the step-by-step install and [docs/
 line one
 line two
 line three
-old label line
+new label line
 line four
 line five
 line six
EOF
diff_fingerprints "$U/pr74.old"; pr74_opid=$PATCH_ID; pr74_oshape=$PATCH_SHAPE
diff_fingerprints "$U/pr74.new"; pr74_npid=$PATCH_ID; pr74_nshape=$PATCH_SHAPE
ok "unit: PR 74 reproduction (base changed only the hunk section context text) keeps the same patch id and shape" "[ \"$pr74_opid\" = \"$pr74_npid\" ] && [ \"$pr74_oshape\" = \"$pr74_nshape\" ]"
# PR 74 reproduction (hunk window): a well-formed base hunk edits old line 11 and carries trailing context through old
# lines 12 to 15, net +1. The PR hunk starts at old line 13 (trailing context) and moved to new line 14, exactly the base
# net insertion, so it is explained. Before the fix the whole base header range treated line 13 as an overlap.
cat > "$U/trailing.base" <<'EOF'
diff --git a/f.py b/f.py
--- a/f.py
+++ b/f.py
@@ -11,5 +11,6 @@
-old11
+new11a
+new11b
 ctx12
 ctx13
 ctx14
 ctx15
EOF
cat > "$U/trailing.old" <<'EOF'
diff --git a/f.py b/f.py
--- a/f.py
+++ b/f.py
@@ -13,4 +13,4 @@
 ctx13
-enabled = False
+enabled = True
 ctx14
 ctx15
EOF
cat > "$U/trailing.new" <<'EOF'
diff --git a/f.py b/f.py
--- a/f.py
+++ b/f.py
@@ -14,4 +14,4 @@
 ctx13
-enabled = False
+enabled = True
 ctx14
 ctx15
EOF
rc=0; hunk_positions_ok "$U/trailing.old" "$U/trailing.new" "$U/base_files.txt" "$U/trailing.base" || rc=$?
ok "unit: PR 74 reproduction (PR hunk start in a base hunk's trailing context, shifted by the base net insertion) is explained" "[ $rc = 0 ]"
cat > "$U/edit-start.base" <<'EOF'
diff --git a/f.py b/f.py
--- a/f.py
+++ b/f.py
@@ -11,5 +11,5 @@
 ctx11
 ctx12
-old13
+new13
 ctx14
 ctx15
EOF
cat > "$U/edit-start.old" <<'EOF'
diff --git a/f.py b/f.py
--- a/f.py
+++ b/f.py
@@ -13,4 +13,4 @@
 ctx13
-enabled = False
+enabled = True
 ctx14
 ctx15
EOF
cp "$U/edit-start.old" "$U/edit-start.new"
rc=0; hunk_positions_ok "$U/edit-start.old" "$U/edit-start.new" "$U/base_files.txt" "$U/edit-start.base" || rc=$?
ok "unit: a base hunk that really edits the PR hunk's start line is still an unexplained overlap" "[ $rc = 1 ]"
cat > "$U/repeated.base" <<'EOF'
diff --git a/f.py b/f.py
--- a/f.py
+++ b/f.py
@@ -4,0 +5,16 @@
+context1
+enabled = False
+context2
+context3
+context4
+context5
+context6
+# repeated block line 1
+# repeated block line 2
+# repeated block line 3
+# repeated block line 4
+# repeated block line 5
+# repeated block line 6
+# repeated block line 7
+# repeated block line 8
+# repeated block line 9
EOF
cat > "$U/repeated.old" <<'EOF'
diff --git a/f.py b/f.py
--- a/f.py
+++ b/f.py
@@ -5,7 +5,7 @@ def one():
 context1
-enabled = False
+enabled = True
 context2
 context3
 context4
 context5
 context6
EOF
cp "$U/repeated.old" "$U/repeated.new"
rc=0; hunk_positions_ok "$U/repeated.old" "$U/repeated.new" "$U/base_files.txt" "$U/repeated.base" || rc=$?
ok "unit: identical raw hunk headers still fail when the base inserted a repeated block before the approved hunk (approved line 5 moved to 21)" "[ $rc = 1 ]"
sed 's/^@@ -5,7 +5,7 @@/@@ -21,7 +21,7 @@/' "$U/repeated.old" > "$U/repeated-shifted.new"
rc=0; hunk_positions_ok "$U/repeated.old" "$U/repeated-shifted.new" "$U/base_files.txt" "$U/repeated.base" || rc=$?
ok "unit: the hunk remapped through the base's inserted block matches its new start line 21" "[ $rc = 0 ]"
cat > "$U/repro.base" <<'EOF'
diff --git a/f.py b/f.py
--- a/f.py
+++ b/f.py
@@ -100,0 +101,1 @@
+# unrelated comment
EOF
cat > "$U/repro.old" <<'EOF'
diff --git a/f.py b/f.py
--- a/f.py
+++ b/f.py
@@ -1,7 +1,7 @@ def one():
 context1
-enabled = False
+enabled = True
 context2
 context3
 context4
 context5
 context6
EOF
cat > "$U/repro.new" <<'EOF'
diff --git a/f.py b/f.py
--- a/f.py
+++ b/f.py
@@ -50,7 +50,7 @@ def one():
 context1
-enabled = False
+enabled = True
 context2
 context3
 context4
 context5
 context6
EOF
rc=0; hunk_positions_ok "$U/repro.old" "$U/repro.new" "$U/base_files.txt" "$U/repro.base" || rc=$?
ok "unit: reviewer reproduction (base appends an unrelated line elsewhere, PR hunk moved for another reason) fails" "[ $rc = 1 ]"
cat > "$U/malformed.base" <<'EOF'
diff --git a/f.py b/f.py
@@ broken header
EOF
rc=0; hunk_positions_ok "$U/before.old" "$U/before.new" "$U/base_files.txt" "$U/malformed.base" || rc=$?
ok "unit: an unparseable base diff is an unknown/retry exit 3, never a match" "[ $rc = 3 ]"
echo "--- unit: git_clean_base_merge_ok accepts only clean automatic merges of the base branch"
GP="$T/gitproof"; mkdir -p "$GP"
git init -q --bare -b main "$GP/origin.git"
git -C "$GP/origin.git" config uploadpack.allowAnySHA1InWant true
git clone -q "$GP/origin.git" "$GP/co" 2>/dev/null
git -C "$GP/co" config user.email tester@example.com
git -C "$GP/co" config user.name Tester
gp_edit() { awk -v n="$2" -v t="$3" 'NR==n{print t; next}{print}' "$1" > "$1.tmp" && mv "$1.tmp" "$1"; }
i=1; : > "$GP/co/f.txt"; while [ "$i" -le 10 ]; do echo "line$i" >> "$GP/co/f.txt"; i=$((i+1)); done
git -C "$GP/co" add f.txt
git -C "$GP/co" commit -q -m base
git -C "$GP/co" branch -M main
git -C "$GP/co" push -q -u origin main
GP_BASE=$(git -C "$GP/co" rev-parse HEAD)
git -C "$GP/co" checkout -q -b pr
gp_edit "$GP/co/f.txt" 5 "line5-pr"
git -C "$GP/co" commit -q -am "pr change"
git -C "$GP/co" push -q -u origin pr
GP_OLD=$(git -C "$GP/co" rev-parse HEAD)
git -C "$GP/co" checkout -q main
gp_edit "$GP/co/f.txt" 7 "line7-main"
git -C "$GP/co" commit -q -am "main nearby"
GP_MAIN1=$(git -C "$GP/co" rev-parse HEAD)
git -C "$GP/co" push -q origin main
git -C "$GP/co" checkout -q pr
git -C "$GP/co" merge -q --no-edit main
GP_CLEAN1=$(git -C "$GP/co" rev-parse HEAD)
rc=0; out=$(git_clean_base_merge_ok "$GP/co" origin main "$GP_OLD" "$GP_CLEAN1") || rc=$?
ok "unit: clean merge of main into the pull request branch is accepted" "[ $rc = 0 ] && [ -z \"\$out\" ]"
git -C "$GP/co" checkout -q main
gp_edit "$GP/co/f.txt" 8 "line8-main"
git -C "$GP/co" commit -q -am "main second change"
GP_MAIN2=$(git -C "$GP/co" rev-parse HEAD)
git -C "$GP/co" push -q origin main
git -C "$GP/co" checkout -q pr
git -C "$GP/co" merge -q --no-edit main
GP_CLEAN2=$(git -C "$GP/co" rev-parse HEAD)
rc=0; git_clean_base_merge_ok "$GP/co" origin main "$GP_OLD" "$GP_CLEAN2" || rc=$?
ok "unit: two clean merges of main in a row are accepted from the approved head" "[ $rc = 0 ]"
rc=0; git_clean_base_merge_ok "$GP/co" origin main "$GP_CLEAN1" "$GP_CLEAN2" || rc=$?
ok "unit: two clean merges of main in a row are accepted from the first merge" "[ $rc = 0 ]"
git -C "$GP/co" checkout -q -b conflict-pr "$GP_OLD"
git -C "$GP/co" checkout -q main
gp_edit "$GP/co/f.txt" 5 "line5-main-conflict"
git -C "$GP/co" commit -q -am "main conflicting change"
git -C "$GP/co" push -q origin main
git -C "$GP/co" checkout -q conflict-pr
git -C "$GP/co" merge main >/dev/null 2>&1 || true
gp_edit "$GP/co/f.txt" 5 "line5-resolved"
git -C "$GP/co" add f.txt
git -C "$GP/co" commit -q -m "hand resolved merge"
GP_CONFLICT=$(git -C "$GP/co" rev-parse HEAD)
rc=0; git_clean_base_merge_ok "$GP/co" origin main "$GP_OLD" "$GP_CONFLICT" || rc=$?
ok "unit: a merge with a conflict resolved by hand is rejected" "[ $rc = 1 ]"
git -C "$GP/co" checkout -q -b extra-pr "$GP_OLD"
git -C "$GP/co" merge -q --no-edit "$GP_MAIN1"
printf 'extra\n' > "$GP/co/extra.txt"
git -C "$GP/co" add extra.txt
git -C "$GP/co" commit -q --amend --no-edit
GP_EXTRA=$(git -C "$GP/co" rev-parse HEAD)
rc=0; git_clean_base_merge_ok "$GP/co" origin main "$GP_OLD" "$GP_EXTRA" || rc=$?
ok "unit: a merge commit whose tree carries one extra edit git would not have made is rejected" "[ $rc = 1 ]"
git -C "$GP/co" checkout -q -b after-pr "$GP_CLEAN1"
gp_edit "$GP/co/f.txt" 10 "line10-after"
git -C "$GP/co" commit -q -am "normal commit after merge"
GP_AFTER=$(git -C "$GP/co" rev-parse HEAD)
rc=0; git_clean_base_merge_ok "$GP/co" origin main "$GP_OLD" "$GP_AFTER" || rc=$?
ok "unit: a normal commit after a clean merge is rejected" "[ $rc = 1 ]"
git -C "$GP/co" checkout -q -b between-pr "$GP_CLEAN1"
gp_edit "$GP/co/f.txt" 10 "line10-between"
git -C "$GP/co" commit -q -am "normal commit between merges"
git -C "$GP/co" merge -q --no-edit "$GP_MAIN2"
GP_BETWEEN=$(git -C "$GP/co" rev-parse HEAD)
rc=0; git_clean_base_merge_ok "$GP/co" origin main "$GP_OLD" "$GP_BETWEEN" || rc=$?
ok "unit: a normal commit between two clean merges is rejected" "[ $rc = 1 ]"
git -C "$GP/co" checkout -q -b rebase-pr "$GP_MAIN1"
git -C "$GP/co" cherry-pick "$GP_OLD" >/dev/null 2>&1
GP_REBASE=$(git -C "$GP/co" rev-parse HEAD)
rc=0; git_clean_base_merge_ok "$GP/co" origin main "$GP_OLD" "$GP_REBASE" || rc=$?
ok "unit: a branch rebased onto main instead of merged is rejected" "[ $rc = 1 ]"
git -C "$GP/co" checkout -q -b side "$GP_BASE"
printf 'side\n' > "$GP/co/side.txt"
git -C "$GP/co" add side.txt
git -C "$GP/co" commit -q -m "unrelated side commit"
git -C "$GP/co" checkout -q -b unrelated-pr "$GP_OLD"
git -C "$GP/co" merge -q --no-edit side
GP_UNRELATED=$(git -C "$GP/co" rev-parse HEAD)
rc=0; git_clean_base_merge_ok "$GP/co" origin main "$GP_OLD" "$GP_UNRELATED" || rc=$?
ok "unit: a merge whose second parent is not on the base branch is rejected" "[ $rc = 1 ]"
GP_MISSING=0123456789abcdef0123456789abcdef01234567
rc=0; git_clean_base_merge_ok "$GP/co" origin main "$GP_MISSING" "$GP_CLEAN1" || rc=$?
ok "unit: an approved head object absent from both the clone and the origin is rejected" "[ $rc = 1 ]"
git init -q --bare -b main "$GP/origin2.git"
git clone -q "$GP/origin2.git" "$GP/maker2" 2>/dev/null
git -C "$GP/maker2" config user.email tester@example.com
git -C "$GP/maker2" config user.name Tester
echo one > "$GP/maker2/f.txt"
git -C "$GP/maker2" add f.txt
git -C "$GP/maker2" commit -q -m base
git -C "$GP/maker2" branch -M main
git -C "$GP/maker2" push -q -u origin main
git -C "$GP/maker2" checkout -q -b pr
echo pr > "$GP/maker2/pr.txt"
git -C "$GP/maker2" add pr.txt
git -C "$GP/maker2" commit -q -m "pr change"
GP_OLD2=$(git -C "$GP/maker2" rev-parse HEAD)
git -C "$GP/maker2" push -q -u origin pr
git -C "$GP/maker2" checkout -q main
echo two > "$GP/maker2/m.txt"
git -C "$GP/maker2" add m.txt
git -C "$GP/maker2" commit -q -m "main change"
git -C "$GP/maker2" push -q origin main
git -C "$GP/maker2" checkout -q pr
git -C "$GP/maker2" merge -q --no-edit main
GP_NEW2=$(git -C "$GP/maker2" rev-parse HEAD)
git clone -q --single-branch --branch main "$GP/origin2.git" "$GP/view2" 2>/dev/null
mv "$GP/origin2.git" "$GP/origin2.gone"
rc=0
# shellcheck disable=SC2034 # referenced by the ok assertion below
out=$(git_clean_base_merge_ok "$GP/view2" origin main "$GP_OLD2" "$GP_NEW2") || rc=$?
ok "unit: a failed fetch with objects missing locally is rejected and prints no keep" "[ $rc = 1 ] && [ -z \"\$out\" ]"
GP_REAL_GIT=$(command -v git)
mkdir -p "$T/gitwrap-base"
cat > "$T/gitwrap-base/git" <<EOF
#!/bin/bash
case " \$* " in *" fetch "*"refs/heads/main:"*) exit 1;; esac
exec "$GP_REAL_GIT" "\$@"
EOF
chmod +x "$T/gitwrap-base/git"
rc=0
# shellcheck disable=SC2034 # referenced by the ok assertion below
out=$(PATH="$T/gitwrap-base:$PATH" git_clean_base_merge_ok "$GP/co" origin main "$GP_OLD" "$GP_CLEAN1") || rc=$?
ok "unit: a failed base fetch is rejected even when both heads are already local (no stale tracking ref fallback)" "[ $rc = 1 ] && [ -z \"\$out\" ]"
mkdir -p "$T/gitwrap"
cat > "$T/gitwrap/git" <<EOF
#!/bin/bash
case " \$* " in *" merge-tree "*"--write-tree"*) exit 129;; esac
exec "$GP_REAL_GIT" "\$@"
EOF
chmod +x "$T/gitwrap/git"
rc=0; PATH="$T/gitwrap:$PATH" git_clean_base_merge_ok "$GP/co" origin main "$GP_OLD" "$GP_CLEAN1" || rc=$?
ok "unit: a git without merge-tree --write-tree (exit 129) is rejected even for a really clean merge" "[ $rc = 1 ]"
rc=0; git_clean_base_merge_ok "$GP/co" origin main "$GP_OLD" "$GP_OLD" || rc=$?
ok "unit: the same sha for both heads is rejected" "[ $rc = 1 ]"
rc=0; git_clean_base_merge_ok "$GP/co" origin main "" "$GP_CLEAN1" || rc=$?
ok "unit: an empty argument is rejected" "[ $rc = 1 ]"
rc=0; git_clean_base_merge_ok "$GP/co" origin main "not-a-sha" "$GP_CLEAN1" || rc=$?
ok "unit: a non-hex approved head is rejected" "[ $rc = 1 ]"
cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
JQEXPR=""; _prev=""
for _a in "$@"; do [ "$_prev" = "--jq" ] && JQEXPR="$_a"; _prev="$_a"; done
gh_head() {
  local n
  if [ -n "${STUB_HEAD_MOVE_AFTER:-}" ] || [ -n "${STUB_HEAD_FAIL_N:-}" ]; then
    n=$(cat "$STUB_HEAD_COUNTER" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$STUB_HEAD_COUNTER"
    if [ -n "${STUB_HEAD_MOVE_AFTER:-}" ] && [ "$n" -gt "$STUB_HEAD_MOVE_AFTER" ] && [ "${STUB_HEAD_MOVED_TO+x}" = x ]; then printf '%s\n' "$STUB_HEAD_MOVED_TO"; return 0; fi
    if [ -n "${STUB_HEAD_FAIL_N:-}" ] && [ "$n" = "$STUB_HEAD_FAIL_N" ]; then echo "stub head read failure" >&2; return 1; fi
  fi
  if [ -f "$STUB_HEAD_FILE" ]; then cat "$STUB_HEAD_FILE"; else echo abc123; fi
}
gh_diff() { if [ "${1:-same}" = changed ]; then printf 'diff --git a c\n'; else printf 'diff --git a b\n'; fi; }
gh_stderr_noise() { [ "${STUB_GH_STDERR_NOISE:-0}" = 1 ] && echo "hint: gh 2.108 detected an AI agent" >&2; return 0; }
gh_collide() { printf 'diff --git a/f.py b/f.py\n--- a/f.py\n+++ b/f.py\n@@ -%s,7 +%s,7 @@ %s\n context1\n context2\n context3\n-enabled = False\n+enabled = True\n context4\n context5\n context6\n' "$1" "$1" "$2"; }
gh_shift() { gh_collide "$1" 'def one():'; }
gh_old_ref() { echo "${STUB_OLD_HEAD:-abc123}"; }
gh_base_insert_before() { printf 'diff --git a/f.py b/f.py\n--- a/f.py\n+++ b/f.py\n@@ -0,0 +1,49 @@\n'; i=1; while [ "$i" -le 49 ]; do echo "+# added line $i"; i=$((i+1)); done; }
gh_base_append_end() { printf 'diff --git a/f.py b/f.py\n--- a/f.py\n+++ b/f.py\n@@ -100,0 +101,1 @@\n+# unrelated comment\n'; }
gh_repeat_edit() { printf 'diff --git a/f.py b/f.py\n--- a/f.py\n+++ b/f.py\n@@ -5,7 +5,7 @@ def one():\n context1\n-enabled = False\n+enabled = True\n context2\n context3\n context4\n context5\n context6\n'; }
gh_base_insert_repeat_before() { printf 'diff --git a/f.py b/f.py\n--- a/f.py\n+++ b/f.py\n@@ -4,0 +5,16 @@\n+context1\n+enabled = False\n+context2\n+context3\n+context4\n+context5\n+context6\n'; i=1; while [ "$i" -le 9 ]; do echo "+# repeated block line $i"; i=$((i+1)); done; }
gh_pr74_old() { printf 'diff --git a/README.md b/README.md\n--- a/README.md\n+++ b/README.md\n@@ -27,7 +27,7 @@ See [docs/INIT.md](docs/INIT.md) for the step-by-step install and [docs/GUIDE.md\n line one\n line two\n line three\n-old label line\n+new label line\n line four\n line five\n line six\n'; }
gh_pr74_new() { printf 'diff --git a/README.md b/README.md\n--- a/README.md\n+++ b/README.md\n@@ -27,7 +27,7 @@ See [setup/INSTALL.md](setup/INSTALL.md) for the step-by-step install and [docs/\n line one\n line two\n line three\n-old label line\n+new label line\n line four\n line five\n line six\n'; }
gh_ctx_shift() { printf 'diff --git a/f.py b/f.py\n--- a/f.py\n+++ b/f.py\n@@ -%s,4 +%s,4 @@\n ctx13\n-enabled = False\n+enabled = True\n ctx14\n ctx15\n' "$1" "$1"; }
gh_base_trailing_context_insert() { printf 'diff --git a/f.py b/f.py\n--- a/f.py\n+++ b/f.py\n@@ -11,5 +11,6 @@\n-old11\n+new11a\n+new11b\n ctx12\n ctx13\n ctx14\n ctx15\n'; }
case "$*" in
  "pr merge"*)
    if [ -n "${STUB_MERGE_OUT:-}" ]; then printf '%s\n' "$STUB_MERGE_OUT" >&2; fi
    if [ "${STUB_MERGE_RC:-0}" != 0 ]; then exit "${STUB_MERGE_RC}"; fi
    echo MERGE-CALLED >> "$STUB_LOG.merge"; exit 0;;
  "pr update-branch"*)
    if [ -n "${STUB_UPDATE_OUT:-}" ]; then echo "$STUB_UPDATE_OUT"; else echo "Updated branch"; fi
    if [ -n "$STUB_UPDATE_HEAD" ]; then echo "$STUB_UPDATE_HEAD" > "$STUB_HEAD_FILE"; fi
    if [ -n "${STUB_ON_UPDATE_BRANCH:-}" ]; then "$STUB_ON_UPDATE_BRANCH"; fi
    exit "${STUB_UPDATE_RC:-0}";;
  "pr list "*) if [ -e "$STUB_LOG.merge" ]; then echo '[{"number":5,"state":"merged","title":"Test (#5)"}]'; else echo '[{"number":5,"state":"open","title":"Test (#5)"}]'; fi; exit 0;;
  *"--json isDraft"*)
    [ "${STUB_IS_DRAFT_FAIL:-0}" = 1 ] && { echo "gh: simulated draft status read failure" >&2; exit 1; }
    printf '{"isDraft":%s}\n' "${STUB_IS_DRAFT:-false}"; exit 0;;
  *"--json labels "*)
    LBL_JSON='[]'
    [ "${STUB_APPROVED:-0}" = 1 ] && LBL_JSON='["merge-approved"]'
    if [ -n "${STUB_LABELS_PRE:-}" ]; then
      LBL_JSON=$(printf '%s' "$LBL_JSON" | jq -c --argjson extra "$STUB_LABELS_PRE" '. + $extra')
    fi
    if [ -f "$STUB_LABEL_REMOVED" ]; then
      LBL_JSON=$(printf '%s' "$LBL_JSON" | jq -c --rawfile rm "$STUB_LABEL_REMOVED" 'map(select(. as $l | ($rm | split("\n") | index($l)) | not))')
    fi
    if [ -f "$STUB_LABEL_ADDED" ]; then
      LBL_JSON=$(printf '%s' "$LBL_JSON" | jq -c --rawfile add "$STUB_LABEL_ADDED" '. as $a | . + (($add | split("\n") | map(select(length>0)) | map(select(. as $x | ($a | index($x)) | not))))')
    fi
    printf '{"labels":%s}\n' "$LBL_JSON"; exit 0;;
  *"--json state "*) if [ -e "$STUB_LOG.merge" ]; then echo '{"state":"merged"}'; else echo '{"state":"open"}'; fi; exit 0;;
  *"--json state,mergeCommit"*) if [ -e "$STUB_LOG.merge" ]; then echo '{"state":"merged","mergeCommitSha":"deadbeef"}'; else echo '{"state":"open","mergeCommitSha":null}'; fi; exit 0;;
  *"--json number,title,"*) echo '{"headBranch":"factory/ENG-1","headSha":"abc123","files":[]}'; exit 0;;
  *"--json statusCheckRollup"*)
    if [ -n "${STUB_CHECKS_SEQ_DIR:-}" ] && [ -d "$STUB_CHECKS_SEQ_DIR" ]; then
      SC=$(cat "$STUB_CHECKS_SEQ_DIR/count" 2>/dev/null || echo 0); SC=$((SC+1)); echo "$SC" > "$STUB_CHECKS_SEQ_DIR/count"
      if [ -f "$STUB_CHECKS_SEQ_DIR/checks-$SC.json" ]; then cat "$STUB_CHECKS_SEQ_DIR/checks-$SC.json"; exit 0; fi
      if [ -f "$STUB_CHECKS_SEQ_DIR/checks-last.json" ]; then cat "$STUB_CHECKS_SEQ_DIR/checks-last.json"; exit 0; fi
    fi
    CC=$(cat "$STUB_CHECKS_COUNTER" 2>/dev/null || echo 0); CC=$((CC+1)); echo "$CC" > "$STUB_CHECKS_COUNTER"
    if [ -n "${STUB_CHECKS_UPDATE_MARKER:-}" ] && [ -f "$STUB_CHECKS_UPDATE_MARKER" ]; then
      UC=$(cat "${STUB_CHECKS_UPDATE_MARKER}.count" 2>/dev/null || echo 0); UC=$((UC+1)); echo "$UC" > "${STUB_CHECKS_UPDATE_MARKER}.count"
      if [ -n "${STUB_HEAD_MOVE_ON_UPDATE_CHECKS:-}" ] && [ "$UC" = "$STUB_HEAD_MOVE_ON_UPDATE_CHECKS" ] && [ "${STUB_HEAD_MOVED_TO+x}" = x ]; then printf '%s\n' "$STUB_HEAD_MOVED_TO" > "$STUB_HEAD_FILE"; fi
      if [ -n "${STUB_CHECKS_AFTER_UPDATE_PENDING:-}" ] && [ "$UC" -le "$STUB_CHECKS_AFTER_UPDATE_PENDING" ]; then
        echo '[{"name":"build","state":"pending"},{"name":"test","state":"pending"}]'; exit 0
      fi
      if [ -n "${STUB_CHECKS_AFTER_UPDATE_FAIL_FROM:-}" ] && [ "$UC" -ge "$STUB_CHECKS_AFTER_UPDATE_FAIL_FROM" ]; then
        echo '[{"name":"build","state":"fail"},{"name":"test","state":"pass"}]'; exit 0
      fi
    fi
    if [ -n "${STUB_CHECKS_QUEUED_POLLS:-}" ] && [ "$CC" -le "$STUB_CHECKS_QUEUED_POLLS" ]; then
      echo '[{"name":"build","state":"pending","queued":true},{"name":"test","state":"pending","queued":true}]'; exit 0
    fi
    if [ -n "${STUB_CHECKS_AFTER_QUEUED_JSON:-}" ] && [ -n "${STUB_CHECKS_QUEUED_POLLS:-}" ] && [ "$CC" -gt "$STUB_CHECKS_QUEUED_POLLS" ]; then
      echo "$STUB_CHECKS_AFTER_QUEUED_JSON"; exit 0
    fi
    if [ -n "${STUB_CHECKS_RED_AFTER:-}" ] && [ "$CC" -gt "$STUB_CHECKS_RED_AFTER" ]; then
      echo '[{"name":"build","state":"fail"},{"name":"test","state":"pass"}]'; exit 0
    fi
    # item 1 (round 9): STUB_CI_FAIL_N simulates a transient outage that clears on its own: the call fails outright
    # (no JSON at all, a real gh network/API error) for the first N calls (counted in a file, since each call is its
    # own process), then succeeds from call N+1 onward. 0 or unset is the original, always-succeeds behaviour.
    if [ -n "${STUB_CHECKS_FAIL_AFTER:-}" ] && [ "$CC" -gt "$STUB_CHECKS_FAIL_AFTER" ]; then
      echo "stub checks api failure" >&2; exit 1
    fi
    if [ -n "$STUB_CI_FAIL_N" ]; then
      CNT=$(cat "$STUB_CI_FAIL_COUNTER" 2>/dev/null || echo 0); CNT=$((CNT+1)); echo "$CNT" > "$STUB_CI_FAIL_COUNTER"
      if [ "$CNT" -le "$STUB_CI_FAIL_N" ]; then echo "gh: transient API error (simulated outage, call $CNT)" >&2; exit 1; fi
    fi
    gh_stderr_noise
    CJSON="$STUB_CHECKS_JSON"; [ -n "$CJSON" ] || CJSON='[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'; echo "$CJSON"; exit 0;;
  *"--json mergeStateStatus,mergeable,baseRefName,headRefOid"*)
    if [ -f "$STUB_HEAD_FILE" ]; then HN=$(cat "$STUB_HEAD_FILE"); else HN=abc123; fi
    echo '{"mergeable":"'"${STUB_MERGE_STATE_PR:-behind}"'","baseBranch":"main","headSha":"'"$HN"'"}'; exit 0;;
  "api repos/acme/test-app/branches/"*" --jq .commit.sha") echo "${STUB_BRANCH_TIP:-${STUB_NEW_MB:-newmb}}"; exit 0;;
  *"--json mergeStateStatus,mergeable"*)
    if [ -n "${STUB_MERGEABLE_COUNTER:-}" ]; then
      MCNT=$(cat "$STUB_MERGEABLE_COUNTER" 2>/dev/null || echo 0); MCNT=$((MCNT+1)); echo "$MCNT" > "$STUB_MERGEABLE_COUNTER"
      MFROM=${STUB_MERGEABLE_UNSTABLE_FROM:-1}
      if [ -n "${STUB_MERGEABLE_UNSTABLE_READS:-}" ] && [ "$MCNT" -ge "$MFROM" ] && [ "$MCNT" -lt $((MFROM + STUB_MERGEABLE_UNSTABLE_READS)) ]; then echo '{"mergeable":"unstable"}'; exit 0; fi
    fi
    echo "{\"mergeable\":\"${STUB_MERGEABLE:-clean}\"}"; exit 0;;
  *"--json baseRefName"*) echo '{"baseBranch":"main"}'; exit 0;;
  *"--json headRefOid"*)
    HSHA=$(gh_head); hrc=$?
    [ $hrc -eq 0 ] || exit 1
    echo "{\"headSha\":\"$HSHA\"}"; exit 0;;
  "api -H"*"compare/"*)
    if [[ "$*" == *"compare/${STUB_OLD_MB:-oldmb}...${STUB_NEW_MB:-newmb}"* ]]; then
      [ "${STUB_BASE_DIFF_FAIL:-0}" = 1 ] && exit 1
      [ "${STUB_BASE_DIFF_REFUSED:-0}" = 1 ] && exit 2 # bin/forge-gitlab.sh's FG_COMPARE_DIFF_REFUSED
      case "${STUB_BASE_DIFF:-}" in
        insert-before) gh_base_insert_before; exit 0;;
        insert-repeat-before) gh_base_insert_repeat_before; exit 0;;
        trailing-context-insert) gh_base_trailing_context_insert; exit 0;;
        append-end) gh_base_append_end; exit 0;;
        malformed) printf 'diff --git a/f.py b/f.py\n@@ broken header\n'; exit 0;;
        *) exit 0;;
      esac
    fi
    c="${STUB_COMPARE:-same}"
    if [ -n "$STUB_COMPARE_OLD" ] && [[ "$*" == *"...$(gh_old_ref)"* ]]; then c="$STUB_COMPARE_OLD"; fi
    if [ -n "$STUB_UPDATE_HEAD" ] && [[ "$*" == *"...$STUB_UPDATE_HEAD"* ]]; then c="${STUB_COMPARE_NEW:-$c}"; fi
    case "$c" in fail) exit 1;; empty) exit 0;; changed) gh_diff changed; exit 0;; collide-a) gh_collide 1 'def one():'; exit 0;; collide-b) gh_collide 30 'def two():'; exit 0;; shift-a) gh_shift 1; exit 0;; shift-b) gh_shift 50; exit 0;; repeat-edit) gh_repeat_edit; exit 0;; pr74-old) gh_pr74_old; exit 0;; pr74-new) gh_pr74_new; exit 0;; ctx-shift-a) gh_ctx_shift 13; exit 0;; ctx-shift-b) gh_ctx_shift 14; exit 0;; *) gh_diff same; exit 0;; esac;;
  "api repos/"*"/compare/"*"--jq .merge_base_commit.sha"*)
    [ "${STUB_MB_FAIL:-0}" = 1 ] && exit 1
    if [[ "$*" == *"...$(gh_old_ref)"* ]]; then echo "${STUB_OLD_MB:-oldmb}"; else echo "${STUB_NEW_MB:-newmb}"; fi; exit 0;;
  "api repos/"*"/compare/"*"--jq .files"*)
    [ "${STUB_BASE_FILES_FAIL:-0}" = 1 ] && exit 1
    for f in ${STUB_BASE_FILES:-}; do echo "$f"; done; exit 0;;
  "pr diff"*) gh_diff "${STUB_DIFF:-same}"; exit 0;;
  "api graphql"*)
    if [[ "$*" == *"pageInfo{hasNextPage endCursor}"* ]]; then
      n=$(cat "$STUB_THREADS_COUNTER" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$STUB_THREADS_COUNTER"
      if [ -n "${STUB_THREADS_MOVE_HEAD_ON:-}" ] && [ "$n" = "$STUB_THREADS_MOVE_HEAD_ON" ] && [ -n "${STUB_THREADS_MOVED_TO:-}" ]; then printf '%s\n' "$STUB_THREADS_MOVED_TO" > "$STUB_HEAD_FILE"; fi
      [ "${STUB_THREADS_FAIL_ALWAYS:-0}" = 1 ] && { echo "stub review thread read failure" >&2; exit 1; }
      case " ${STUB_THREADS_FAIL_ON:-} " in *" $n "*) echo "stub review thread read failure" >&2; exit 1;; esac
      case " ${STUB_THREADS_MALFORMED_ON:-} " in *" $n "*) echo 'not json'; exit 0;; esac
      turl="${STUB_THREAD_URL-https://github.com/acme/test-app/pull/5#discussion_r1}"
      if [ "${STUB_THREADS_OPEN:-0}" = 1 ] || { [ -n "${STUB_THREADS_OPEN_AFTER:-}" ] && [ "$n" -gt "$STUB_THREADS_OPEN_AFTER" ]; }; then
        jq -cn --arg id "${STUB_THREAD_ID:-PRRT_1}" --arg author "${STUB_THREAD_AUTHOR:-alice}" \
          --arg path "${STUB_THREAD_PATH:-src/app.sh}" --argjson line "${STUB_THREAD_LINE:-42}" \
          --arg url "$turl" --arg body "${STUB_THREAD_BODY:-stub thread body}" \
          '{pageInfo:{hasNextPage:false,endCursor:null},nodes:[{id:$id,isResolved:false,path:$path,line:$line,comments:{pageInfo:{hasNextPage:false},nodes:[{url:(if $url=="" then null else $url end),body:$body,author:{login:$author,__typename:"User"}}]}}]}'
      else
        printf '{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[]}\n'
      fi
      exit 0
    fi
    if [ -n "${STUB_UNRESOLVED_COUNTER:-}" ]; then
      uc=$(cat "$STUB_UNRESOLVED_COUNTER" 2>/dev/null || echo 0); uc=$((uc+1)); echo "$uc" > "$STUB_UNRESOLVED_COUNTER"
    else
      uc=999
    fi
    if [ -n "${STUB_UNRESOLVED_AFTER_COUNT:-}" ] && [ "$uc" -le "$STUB_UNRESOLVED_AFTER_COUNT" ]; then
      echo 0
    else
      echo "${STUB_UNRESOLVED_THREADS:-0}"
    fi
    exit 0;;
  "api repos/"*"/pulls/"*"/reviews"*"authorIsBot"*)
    # forge_github_list_reviews's own --jq filter is the only one of the two reviews readers that asks for authorIsBot.
    [ "$STUB_REVIEWS_FAIL" = 1 ] && { echo "stub reviews api failure" >&2; exit 1; }
    gh_stderr_noise
    if [ -n "$STUB_REVIEWS_JSON" ]; then printf '%s' "$STUB_REVIEWS_JSON" | jq -c '.[]'; else echo '{"author":"chatgpt-codex-connector[bot]","authorIsBot":true,"state":"COMMENTED","commitId":"abc123","submittedAt":"2026-01-01T00:00:00Z"}'; fi
    exit 0;;
  "api repos/"*"/activity"*)
    [ "$STUB_HEAD_PUSHED_FAIL" = 1 ] && { echo "stub activity api failure" >&2; exit 1; }
    gh_stderr_noise
    [ "${STUB_HEAD_PUSHED_EMPTY:-0}" = 1 ] && exit 0
    echo "${STUB_HEAD_PUSHED:-$(date -u +%FT%TZ)}"; exit 0;;
  "api repos/"*"/comments"*)
    CMCNT=$(cat "$STUB_COMMENTS_COUNTER" 2>/dev/null || echo 0); CMCNT=$((CMCNT+1)); echo "$CMCNT" > "$STUB_COMMENTS_COUNTER"
    [ "$STUB_COMMENTS_FAIL" = 1 ] && { echo "stub comments api failure" >&2; exit 1; }
    if [ -n "${STUB_COMMENTS_FAIL_ON:-}" ] && [ "$CMCNT" -ge "$STUB_COMMENTS_FAIL_ON" ]; then echo "stub comments api failure" >&2; exit 1; fi
    [ "$STUB_NOREVIEW" = 1 ] && exit 0
    echo "{\"id\":1,\"author\":\"owner\",\"authorIsBot\":false,\"body\":\"<!-- factory-review:v1 head=${STUB_REVIEW_HEAD:-abc123} diff=$(gh_diff "${STUB_REVIEW_DIFF:-same}" | shasum -a 256 | cut -c1-16) verdict=${STUB_VERDICT:-APPROVED} -->\",\"createdAt\":\"2026-01-01T00:00:00Z\"}"
    printf '%s' "${STUB_PR_COMMENTS_JSON:-[]}" | jq -c '.[]'
    exit 0;;
  "api repos/"*"/commits/"*"/status")
    reqsha="${2#*/commits/}"; reqsha="${reqsha%/status}"
    st="$STUB_MACOS_STATUS"; cnt=""
    if [ -n "${STUB_MACOS_COUNTER:-}" ]; then
      cnt=$(cat "$STUB_MACOS_COUNTER" 2>/dev/null || echo 0); cnt=$((cnt+1)); echo "$cnt" > "$STUB_MACOS_COUNTER"
      if [ -n "${STUB_MACOS_PENDING_READS:-}" ] && [ "$cnt" -le "$STUB_MACOS_PENDING_READS" ]; then st=pending; fi
      if [ -n "${STUB_MACOS_NONE_READS:-}" ] && [ "$cnt" -le "$STUB_MACOS_NONE_READS" ]; then st=""; fi
      if [ -n "${STUB_MACOS_FAIL_AFTER_READS:-}" ] && [ "$cnt" -gt "$STUB_MACOS_FAIL_AFTER_READS" ]; then st=failure; fi
      if [ -n "${STUB_MACOS_SUCCESS_AFTER_READS:-}" ] && [ "$cnt" -ge "$STUB_MACOS_SUCCESS_AFTER_READS" ]; then st=success; fi
      if [ -n "${STUB_MACOS_FAIL_FROM_READS:-}" ] && [ "$cnt" -ge "$STUB_MACOS_FAIL_FROM_READS" ]; then st=failure; fi
    fi
    lf="$HOME/.orca/software-factory/state/locks/merge-queue-test-app/owner.json"
    if [ -n "${STUB_MACOS_AGE_LOCK_AT:-}" ] && [ "$cnt" = "$STUB_MACOS_AGE_LOCK_AT" ] && [ -f "$lf" ]; then
      jq '.since="2020-01-01T00:00:00Z"' "$lf" > "$lf.tmp" && mv "$lf.tmp" "$lf"
    fi
    if [ -n "${STUB_MACOS_LOCK_SEEN:-}" ] && [ "$cnt" = "${STUB_MACOS_LOCK_SEEN_AT:-0}" ] && [ -f "$lf" ]; then
      jq -r .since "$lf" > "$STUB_MACOS_LOCK_SEEN"
    fi
    clf="$HOME/.orca/software-factory/state/locks/claim-test-app-ENG-1/owner.json"
    if [ -n "${STUB_MACOS_AGE_CLAIM_LOCK_AT:-}" ] && [ "$cnt" = "$STUB_MACOS_AGE_CLAIM_LOCK_AT" ] && [ -f "$clf" ]; then
      jq '.since="2020-01-01T00:00:00Z"' "$clf" > "$clf.tmp" && mv "$clf.tmp" "$clf"
    fi
    if [ -n "${STUB_MACOS_CLAIM_LOCK_SEEN:-}" ] && [ "$cnt" = "${STUB_MACOS_CLAIM_LOCK_SEEN_AT:-0}" ] && [ -f "$clf" ]; then
      jq -r .since "$clf" > "$STUB_MACOS_CLAIM_LOCK_SEEN"
    fi
    if [ -n "${STUB_MACOS_MOVE_HEAD:-}" ] && [ "$cnt" = "${STUB_MACOS_MOVE_AFTER:-1}" ]; then echo "$STUB_MACOS_MOVE_HEAD" > "$STUB_HEAD_FILE"; fi
    url="${STUB_MACOS_TARGET_URL:-}"
    if [ -n "${STUB_MACOS_URL_SWITCH_AFTER:-}" ] && [ -n "$cnt" ] && [ "$cnt" -gt "$STUB_MACOS_URL_SWITCH_AFTER" ]; then url="${STUB_MACOS_REPLACEMENT_URL:-$url}"; fi
    if [ -n "$url" ] && [ -n "${STUB_MACOS_URL_AFTER_READS:-}" ] && [ -n "$cnt" ] && [ "$cnt" -le "$STUB_MACOS_URL_AFTER_READS" ]; then url=""; fi
    ctxs='[]'
    if [ -n "$st" ] && [ "$reqsha" = "${STUB_MACOS_STATUS_SHA:-abc123}" ]; then
      ctxs=$(jq -cn --arg c "${STUB_MACOS_CONTEXT:-tests macOS}" --arg s "$st" --arg u "$url" '[{context:$c,state:$s,target_url:(if $u=="" then null else $u end)}]')
    fi
    printf '{"state":"pending","statuses":%s}\n' "$ctxs"; exit 0;;
  "api repos/acme/test-app/actions/runs?head_sha="*" --paginate --jq "*)
    sha=${2#*head_sha=}; sha=${sha%%&*}
    if [ -n "${STUB_ACTIONS_DIR:-}" ]; then
      [ -f "$STUB_ACTIONS_DIR/runs-$sha.fail" ] && { echo "stub commit runs failure" >&2; exit 1; }
      if [ -f "$STUB_ACTIONS_DIR/runs-$sha.raw" ]; then
        if [ -n "$JQEXPR" ]; then jq -c "$JQEXPR" < "$STUB_ACTIONS_DIR/runs-$sha.raw"; else cat "$STUB_ACTIONS_DIR/runs-$sha.raw"; fi
        exit $?
      fi
    fi
    exit 0;;
  "api repos/acme/test-app/actions/runs/"*"/jobs?per_page=100 --paginate --jq "*)
    rest=${2#repos/acme/test-app/actions/runs/}; rid=${rest%%/jobs*}
    if [ -n "${STUB_ACTIONS_DIR:-}" ]; then
      [ -f "$STUB_ACTIONS_DIR/run-jobs-$rid.fail" ] && { echo "stub run jobs failure" >&2; exit 1; }
      if [ -n "${STUB_RUN_JOBS_SEQ:-}" ]; then
        n=$(cat "$STUB_ACTIONS_DIR/run-jobs-$rid.count" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$STUB_ACTIONS_DIR/run-jobs-$rid.count"
        f="$STUB_ACTIONS_DIR/run-jobs-$rid-$n.raw"; [ -f "$f" ] || f="$STUB_ACTIONS_DIR/run-jobs-$rid.raw"
        if [ -f "$f" ]; then
          if [ -n "$JQEXPR" ]; then jq -c "$JQEXPR" < "$f"; else cat "$f"; fi
          exit $?
        fi
      elif [ -f "$STUB_ACTIONS_DIR/run-jobs-$rid.raw" ]; then
        if [ -n "$JQEXPR" ]; then jq -c "$JQEXPR" < "$STUB_ACTIONS_DIR/run-jobs-$rid.raw"; else cat "$STUB_ACTIONS_DIR/run-jobs-$rid.raw"; fi
        exit $?
      fi
    fi
    exit 0;;
  "api --allow-escape-sequences repos/acme/test-app/actions/jobs/"*"/logs")
    ep=""; for _arg in "$@"; do case "$_arg" in repos/acme/test-app/actions/jobs/*/logs) ep=$_arg;; esac; done
    rest=${ep#repos/acme/test-app/actions/jobs/}; jid=${rest%/logs}
    if [ -n "${STUB_ACTIONS_DIR:-}" ]; then
      [ -f "$STUB_ACTIONS_DIR/job-log-$jid.fail" ] && { echo "stub job log failure" >&2; exit 1; }
      if [ -f "$STUB_ACTIONS_DIR/job-log-$jid.txt" ]; then cat "$STUB_ACTIONS_DIR/job-log-$jid.txt"; exit 0; fi
    fi
    [ "${STUB_JOB_LOG_UNREADABLE:-0}" = 1 ] && { echo "stub job log failure" >&2; exit 1; }
    exit 0;;
  "api repos/acme/test-app/actions/jobs/"*"/logs")
    ep=""; for _arg in "$@"; do case "$_arg" in repos/acme/test-app/actions/jobs/*/logs) ep=$_arg;; esac; done
    rest=${ep#repos/acme/test-app/actions/jobs/}; jid=${rest%/logs}
    if [ -n "${STUB_ACTIONS_DIR:-}" ] && [ -f "$STUB_ACTIONS_DIR/job-log-$jid.txt" ]; then cat "$STUB_ACTIONS_DIR/job-log-$jid.txt"; exit 0; fi
    exit 0;;
  "api -X POST repos/acme/test-app/actions/runs/"*"/rerun-failed-jobs")
    rest=${4#repos/acme/test-app/actions/runs/}; rid=${rest%/rerun-failed-jobs}
    echo "$rid" >> "$STUB_LOG.rerun"
    [ "${STUB_RERUN_FAIL:-0}" = 1 ] && { echo "stub rerun failure" >&2; exit 1; }
    echo '{}'; exit 0;;
  "api repos/acme/test-app/actions/runs/"*)
    rid=${2#repos/acme/test-app/actions/runs/}; rid=${rid%%/*}
    if [ -n "${STUB_ACTIONS_DIR:-}" ] && [ -n "$rid" ]; then
      if [ -f "$STUB_ACTIONS_DIR/run-detail-$rid.fail" ]; then echo "stub run detail failure" >&2; exit 1; fi
      if compgen -G "$STUB_ACTIONS_DIR/run-detail-$rid*.json" >/dev/null 2>&1; then
        n=$(cat "$STUB_ACTIONS_DIR/run-detail-$rid.count" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$STUB_ACTIONS_DIR/run-detail-$rid.count"
        f="$STUB_ACTIONS_DIR/run-detail-$rid-$n.json"; [ -f "$f" ] || f="$STUB_ACTIONS_DIR/run-detail-$rid.json"
        if [ -f "$f" ]; then cat "$f"; exit 0; fi
      fi
    fi
    if [ "${STUB_RUN_STATE_FAIL:-0}" = 1 ]; then echo "stub run state failure" >&2; exit 1; fi
    case "${STUB_RUN_STATE:-live}" in
      cancelled) echo '{"id":424242,"name":"CI","run_attempt":1,"status":"completed","conclusion":"cancelled","head_sha":"abc123"}';;
      completed) echo '{"id":424242,"name":"CI","run_attempt":1,"status":"completed","conclusion":"success","head_sha":"abc123"}';;
      *) echo '{"id":424242,"name":"CI","run_attempt":1,"status":"in_progress","conclusion":null,"head_sha":"abc123"}';;
    esac
    exit 0;;
  "api -X POST repos/acme/test-app/actions/runs/"*"/cancel")
    rid="${4#repos/acme/test-app/actions/runs/}"; rid="${rid%/cancel}"
    echo "$rid" >> "$STUB_LOG.cancel"
    [ "${STUB_CANCEL_FAIL:-0}" = 1 ] && { echo "stub cancel failure" >&2; exit 1; }
    echo '{}'; exit 0;;
  "api user "*) echo "${STUB_WHOAMI:-factory-bot}"; exit 0;;
  "api repos/"*"/pulls/"*"/reviews"*)
    [ "$STUB_REVIEWS_FAIL" = 1 ] && { echo "stub reviews failure" >&2; exit 1; }
    gh_stderr_noise
    RJ="$STUB_REVIEWS_JSON"; [ -n "$RJ" ] || RJ='[]'
    # Model gh --paginate --jq: the forge's per-review filter emits one object per submitted review, and forge.sh
    # aggregates the combined stream itself.
    printf '%s' "$RJ" | jq -c '.[] | {login: (.login // .user.login), state, at: (.submitted_at // "")}'
    exit 0;;
  "pr edit"*)
    case "$*" in
      *"--add-label"*"--remove-label"*|*"--remove-label"*"--add-label"*)
        case "${STUB_LABEL_SWAP_FAIL:-0}" in
          1) exit 1;;
          silent) exit 0;;
        esac;;
    esac
    args="$*"
    rm_name=""; add_name=""
    case "$args" in *"--remove-label "*) rm_name=$(expr "$args" : '.*--remove-label \([^ ]*\)' || true);; esac
    case "$args" in *"--add-label "*) add_name=$(expr "$args" : '.*--add-label \([^ ]*\)' || true);; esac
    [ -n "$rm_name" ] && printf '%s\n' "$rm_name" >> "$STUB_LABEL_REMOVED"
    [ -n "$add_name" ] && printf '%s\n' "$add_name" >> "$STUB_LABEL_ADDED"
    exit 0;;
  "pr comment"*|"label create"*|"api"*) exit 0;;
esac
exit 0
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear issue")
    if [ "${STUB_TICKET_FAIL:-0}" = 1 ]; then echo "simulated linear read failure" >&2; exit 1; fi
    if [ "${STUB_TICKET_RAW_SET:-0}" = 1 ]; then printf '%s' "${STUB_TICKET_RAW:-}"; exit 0; fi
    if [ -n "${STUB_TICKET_LABELS:-}" ]; then jq -cn --arg l "$STUB_TICKET_LABELS" '{result:{issue:{identifier:"ENG-1",title:"Test",state:{name:"Done"},labels:($l|split(",")|map({name:.})),description:"Test ticket"},comments:[]}}'; else echo '{"result":{"issue":{"identifier":"ENG-1","title":"Test","state":{"name":"Done"},"labels":[],"description":"Test ticket"},"comments":[]}}'; fi;;
  "worktree create")
    shift 2; _repo=""; _name=""; _branch=""
    while [ $# -gt 0 ]; do case "$1" in --repo) _repo=${2#name:};; --name) _name=$2;; --branch) _branch=$2;; esac; shift; done
    if [ "${STUB_WORKTREE_NO_PATH:-0}" = 1 ]; then exit 0; fi
    _p="$HOME/orca/workspaces/$_repo/$_name"; mkdir -p "$_p"
    if [ "${STUB_WORKTREE_SLOW:-0}" = 1 ]; then
      if [ -n "${STUB_REPO_DIR:-}" ] && [ -n "$_branch" ]; then
        git -C "$STUB_REPO_DIR" branch "$_branch" >/dev/null 2>&1 || true
      fi
      if [ -n "${STUB_SLOW_MARK:-}" ]; then
        printf '%s\n%s\n' "$_p" "$_branch" > "$STUB_SLOW_MARK"
      fi
      /bin/sleep 2
    fi
    if [ "${STUB_WORKTREE_PARTIAL_FAIL:-0}" = 1 ]; then
      if [ -n "${STUB_REPO_DIR:-}" ] && [ -n "$_branch" ]; then
        git -C "$STUB_REPO_DIR" branch "$_branch" >/dev/null 2>&1
        if [ -n "${STUB_PARTIAL_MARK:-}" ] && git -C "$STUB_REPO_DIR" show-ref --verify --quiet "refs/heads/$_branch"; then
          printf '%s\n%s\n' "$_p" "$_branch" > "$STUB_PARTIAL_MARK"
        fi
      fi
      exit 1
    fi
    printf '{"ok":true,"result":{"path":"%s"}}\n' "$_p";;
  "worktree set") :;;
  "worktree rm")
    shift 2; _p=""; _del=0
    while [ $# -gt 0 ]; do case "$1" in --worktree) _p=${2#path:};; --delete-branch) _del=1;; esac; shift; done
    rm -rf "$_p"
    if [ "$_del" = 1 ] && [ -n "$_p" ] && [ -n "${STUB_REPO_DIR:-}" ]; then
      git -C "$STUB_REPO_DIR" branch -D "$(basename "$_p")" >/dev/null 2>&1 || true
    fi;;
  "orchestration worker-start") echo '{"result":{"dispatchId":"stub-dispatch-1"}}';;
  "orchestration worker-list")
    if [ -n "${STUB_WORKER_LIST:-}" ]; then printf '%s\n' "$STUB_WORKER_LIST"; exit 0; fi
    printf '{"ok":true,"result":{"workers":[],"scope":{"source":"all"},"nextCursor":null}}\n';;
  "orchestration worker-read")
    if [ "${STUB_JUDGE_BLOCK:-0}" = 1 ]; then echo '{"result":{"transcript":{"messages":[]}}}'
    elif [ "${STUB_BAD_JUDGE:-0}" = 1 ]; then echo '{"result":{"transcript":{"messages":[{"role":"assistant","blocks":[{"type":"text","text":"No score line here."}]}]}}}'
    else echo '{"result":{"transcript":{"messages":[{"role":"assistant","blocks":[{"type":"text","text":"SCORE_JSON: {\"label\":\"good\",\"evidence\":\"diff --git a b shows a small change.\"}\nReasoning line."}]}]}}}'; fi;;
  "orchestration worker-show")
    if [ "${STUB_JUDGE_BLOCK:-0}" = 1 ]; then echo '{"result":{"state":"running"}}'; else echo '{"result":{"state":"succeeded"}}'; fi;;
esac
exit 0
EOS
cat > "$T/stub/sleep" <<'EOS'
#!/bin/bash
echo "sleep $*" >> "$STUB_LOG"
if [ "${STUB_JUDGE_BLOCK:-0}" = 1 ]; then /bin/sleep 0.05; fi
exit 0
EOS
chmod +x "$T/stub/"*; export STUB_LOG="$T/calls" STUB_HEAD_FILE="$T/head" STUB_LABEL_REMOVED="$T/labels-removed" STUB_LABEL_ADDED="$T/labels-added" STUB_HEAD_COUNTER="$T/head-count" STUB_CHECKS_COUNTER="$T/checks-count" STUB_COMMENTS_COUNTER="$T/comments-count" STUB_THREADS_COUNTER="$T/threads-count" STUB_UNRESOLVED_COUNTER="$T/unresolved-count" STUB_ACTIONS_DIR="$T/actions" STUB_CHECKS_SEQ_DIR="$T/checks"
git_init_fast "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=w CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null >/dev/null 2>&1
jq '.enabled=true' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
# the stub diff hash must match what bin/lib.sh or merge.sh computes; the review comment line is rebuilt from the real hash below
mkdir -p "$SF/state/claims/test-app/ENG-1"; echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$SF/state/claims/test-app/ENG-1/state.json"
run() { : > "$STUB_LOG"; : > "$STUB_LABEL_REMOVED"; : > "$STUB_LABEL_ADDED"; rm -f "$STUB_LOG.merge" "$STUB_LOG.cancel" "$STUB_HEAD_COUNTER" "$STUB_CHECKS_COUNTER" "$STUB_COMMENTS_COUNTER" "$STUB_THREADS_COUNTER" "$STUB_UNRESOLVED_COUNTER"; "$SF/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/out" 2>&1 </dev/null; echo $?; }
actions_reset() { rm -rf "$T/actions" "$T/checks"; mkdir -p "$T/actions" "$T/checks"; : > "$STUB_LOG.rerun"; : > "$STUB_LOG.cancel"; rm -f "$STUB_LOG.merge"; }
actions_run_obj() { # RID ATTEMPT STATUS CONCLUSION [HEAD]
  jq -cn --argjson id "$1" --argjson a "$2" --arg st "$3" --arg c "$4" --arg h "${5:-abc123}" '{id:$id,name:"CI",run_attempt:$a,status:$st,conclusion:(if $c=="" then null else $c end),head_sha:$h,created_at:"2026-01-01T00:00:00Z"}'
}
actions_set_runs() { # SHA RUN_OBJ...
  local sha=$1; shift
  printf '%s\n' "$@" | jq -s '{total_count:length, workflow_runs:.}' > "$T/actions/runs-$sha.raw"
}
actions_detail() { # RID ATTEMPT STATUS CONCLUSION [SEQ] [HEAD]
  local rid=$1 a=$2 st=$3 c=$4 n=${5:-} h=${6:-abc123}
  actions_run_obj "$rid" "$a" "$st" "$c" "$h" > "$T/actions/run-detail-$rid${n:+-$n}.json"
}
actions_job_obj() { # ID NAME STATUS CONCLUSION
  jq -cn --argjson id "$1" --arg name "$2" --arg st "$3" --arg c "$4" '{id:$id,name:$name,status:$st,conclusion:(if $c=="" then null else $c end)}'
}
actions_jobs() { # RID JOB_OBJ...
  local rid=$1; shift
  printf '%s\n' "$@" | jq -s '{total_count:length, jobs:.}' > "$T/actions/run-jobs-$rid${STUB_JOBS_SEQ_SUFFIX:-}.raw"
}
actions_log() { # JID TEXT
  printf '%s\n' "$2" > "$T/actions/job-log-$1.txt"
}
checks_seq() { # READ_NUMBER JSON
  printf '%s\n' "$2" > "$T/checks/checks-$1.json"
}
checks_last() { printf '%s\n' "$1" > "$T/checks/checks-last.json"; }

# DEV-658: a start killed before it recorded its dispatch leaves a live mark, so merge.sh stops without touching the claim.
WT_MARK="$HOME/orca/workspaces/test-app/eng-1-wt"
mkdir -p "$WT_MARK"
jq --arg w "$WT_MARK" '.startInProgress={stage:"fix",worktree:$w,at:"2026-12-25T17:00:00Z",by:"run-ENG-1-1"}' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/eng1-mark.json" && mv "$T/eng1-mark.json" "$SF/state/claims/test-app/ENG-1/state.json"
cp "$SF/state/claims/test-app/ENG-1/state.json" "$T/eng1-mark.before"
rc=$(STUB_WORKER_LIST="$(jq -nc --arg w "$WT_MARK" '{ok:true,result:{workers:[{workspace:$w,liveness:"live",dispatchId:"disp-mark-1",terminalState:"active"}],scope:{source:"all"},nextCursor:null}}')" run)
ok "a live mark: merge.sh exits 8 and does not touch the claim" "[ $rc = 8 ] && cmp -s '$SF/state/claims/test-app/ENG-1/state.json' '$T/eng1-mark.before'"
ok "a live mark: no merge call is made and the stop is logged" "[ ! -e '$STUB_LOG.merge' ] && grep -q 'start in progress (live dispatch disp-mark-1 for stage fix); not touching the claim' '$SF/logs/factory.jsonl'"
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$SF/state/claims/test-app/ENG-1/state.json"

rc=$(STUB_IS_DRAFT=true STUB_NOREVIEW=1 GH_TRY_FAST=1 run)
ok "draftDuringQa off: a draft pull request is not refused and reaches the normal review gate" "[ $rc = 2 ] && grep -q 'no factory review comment' '$T/out' && ! grep -q 'still a draft' '$T/out'"
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$SF/state/claims/test-app/ENG-1/state.json"
jq '.repositories["Test App"].draftDuringQa=true' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
rc=$(STUB_IS_DRAFT=true DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 run)
ok "draft pull request: merge.sh refuses with exit 2 and says it is a draft" "[ $rc = 2 ] && grep -q 'PR 5 is still a draft' '$T/out'"
ok "draft pull request: no CI wait, no macOS label or status, no awaiting label and no merge" "! grep -q 'statusCheckRollup' '$STUB_LOG' && ! grep -q -- '--add-label' '$STUB_LOG' && ! grep -q '/commits/abc123/status' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'DRY_MERGE' '$T/out'"
rc=$(STUB_IS_DRAFT_FAIL=1 GH_TRY_FAST=1 DRY_MERGE=1 STUB_APPROVED=1 run)
ok "unreadable draft status: merge.sh stops with exit 6 and says it could not tell" "[ $rc = 6 ] && grep -q 'cannot tell whether PR 5 is a draft' '$T/out'"
ok "unreadable draft status: no CI wait, macOS label or status, awaiting label or merge" "! grep -q 'statusCheckRollup' '$STUB_LOG' && ! grep -q -- '--add-label' '$STUB_LOG' && ! grep -q '/commits/abc123/status' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'DRY_MERGE' '$T/out'"
jq 'del(.repositories["Test App"].draftDuringQa)' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"

rc=$(STUB_NOREVIEW=1 run)
ok "no factory review comment: still fails (needs human)" "[ $rc = 2 ] && grep -q 'no factory review comment' '$T/out'"
ok "bot merging off, no review: the failure is the review, not the policy" "! grep -q 'policy forbids merge' '$T/out'"
ok "no merge call was made" "[ ! -e '$STUB_LOG.merge' ]"
rc=$(GH_TRY_FAST=1 STUB_COMMENTS_FAIL=1 run)
ok "comments API failure: exit 6 (retry next sweep), not NEEDS HUMAN" "[ $rc = 6 ] && grep -q 'api error, will retry on next sweep' '$T/out' && ! grep -q 'NEEDS HUMAN' '$T/out'"
ok "no merge call was made on an api error" "[ ! -e '$STUB_LOG.merge' ]"
ok "the claim stage is kept (not released) so the next sweep retries" "[ \"\$(jq -r .stage '$SF/state/claims/test-app/ENG-1/state.json')\" = review ]"
rc=$(run)
ok "bot merging off, green and reviewed: parks as ready, exit 5, no merge" "[ $rc = 5 ] && grep -q 'awaiting approval' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
ok "it tells the owner to merge it by hand (not to approve a bot merge)" "grep -q 'ready for the owner to merge' '$STUB_LOG' && ! grep -q 'policy forbids' '$T/out'"
ok "a behind manual-merge comment says the branch must be updated from main before merging" "grep -q 'The branch is behind main and the branch rule requires it to be up to date, so update it from main before merging' '$STUB_LOG'"
ok "the claim is parked at awaiting-approval" "[ \"\$(jq -r .stage '$SF/state/claims/test-app/ENG-1/state.json')\" = awaiting-approval ]"
ok "no merge-queue entry is left behind after the approval stop" "[ ! -e '$SF/state/merge-queue/test-app-5.json' ]"
ok "Linear asks for manual merge only" "grep -q 'linear comment add .*ready for manual merge' '$STUB_LOG' && ! grep -E 'linear comment add .*merge-approved|linear comment add .*/merge' '$STUB_LOG'"
export STUB_APPROVED=1
ok "approval signal exists" "'$SF/bin/approval.sh' ENG-1 5 | grep -q merge-approved"
rc=$(run)
ok "approval cannot unpark a manual PR" "[ $rc = 5 ] && ! grep -q 'pr update-branch' '$STUB_LOG' && jq -e '.stage==\"awaiting-approval\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"
ok "sweep ignores approval for manual PR" "'$SF/bin/approvals.sh' --dry | grep -q 'waiting for manual merge ENG-1'"
jq '.merge.mode="auto"' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
rc=$(run)
ok "auto mode cannot override manual policy" "[ $rc = 5 ] && ! grep -q 'pr update-branch' '$STUB_LOG'"
unset STUB_APPROVED
jq '.merge.allowBotMerge=true | .merge.mode="onApproval"' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$SF/state/claims/test-app/ENG-1/state.json"
rc=$(run)
ok "bot merging on: same stop, but asks for the owner's merge approval" "[ $rc = 5 ] && grep -q 'waiting for the owner' '$STUB_LOG' && ! grep -q 'ready for the owner to merge' '$STUB_LOG'"
echo "--- per-repository allowBotMerge"
cp "$SF/intake-policy.json" "$T/policy.before-repo-allow"
set_repo_pol() { jq "$1" "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"; }
fresh_claim() { echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$SF/state/claims/test-app/ENG-1/state.json"; unset STUB_APPROVED STUB_TICKET_LABELS STUB_TICKET_FAIL STUB_TICKET_RAW_SET STUB_TICKET_RAW STUB_ON_UPDATE_BRANCH; rm -f "$STUB_HEAD_FILE"; : > "$SF/logs/factory.jsonl"; }

# missing repository value follows the global switch
set_repo_pol 'del(.repositories["Test App"].allowBotMerge) | .merge.allowBotMerge=true | .merge.mode="onApproval"'
fresh_claim
rc=$(run)
ok "repository allowBotMerge missing, global true: follows global and asks for owner approval" "[ $rc = 5 ] && grep -q 'waiting for the owner' '$STUB_LOG' && ! grep -q 'ready for the owner to merge' '$STUB_LOG' && ! grep -q 'pr update-branch' '$STUB_LOG'"
set_repo_pol '.merge.allowBotMerge=false'
fresh_claim
rc=$(STUB_APPROVED=1 run)
ok "repository allowBotMerge missing, global false: follows global and parks as manual, no merge" "[ $rc = 5 ] && grep -q 'ready for the owner to merge' '$STUB_LOG' && ! grep -q 'pr update-branch' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ]"

# true with global true: approved PR merges
set_repo_pol '.merge.allowBotMerge=true | .merge.mode="onApproval" | .repositories["Test App"].allowBotMerge=true'
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 run)
ok "repository allowBotMerge true with global true: approved PR reaches the merge step" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && grep -q 'pr update-branch' '$STUB_LOG'"
ok "no merge-queue entry is left behind after a DRY_MERGE run" "[ ! -e '$SF/state/merge-queue/test-app-5.json' ]"

# false with global true: builds, reviews and readies the PR, then stops for manual merge
set_repo_pol '.merge.allowBotMerge=true | .merge.mode="onApproval" | .repositories["Test App"].allowBotMerge=false'
fresh_claim
rc=$(run)
ok "repository allowBotMerge false with global true: exit 5, awaiting-approval, no update-branch, no merge" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null && ! grep -q 'pr update-branch' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ]"
ok "forbidden repository comment keeps the manual phrases and names the repository setting" "grep -q 'ready for the owner to merge' '$STUB_LOG' && grep -q 'allowBotMerge is false for this repository' '$STUB_LOG' && grep -q 'linear comment add .*ready for manual merge' '$STUB_LOG'"
ok "forbidden repository behind comment warns the branch must be updated before merging" "grep -q 'The branch is behind main and the branch rule requires it to be up to date, so update it from main before merging' '$STUB_LOG'"
fresh_claim
rc=$(GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean STUB_BRANCH_TIP=basetip000 STUB_OLD_MB=basetip000 run)
ok "an up to date manual-merge comment says ready without a behind warning" "[ $rc = 5 ] && grep -q 'ready for the owner to merge' '$STUB_LOG' && ! grep -q 'The branch is behind main' '$STUB_LOG'"

# global false with repository true: still manual, no merge
set_repo_pol '.merge.allowBotMerge=false | .merge.mode="onApproval" | .repositories["Test App"].allowBotMerge=true'
fresh_claim
rc=$(STUB_APPROVED=1 run)
ok "global allowBotMerge false with repository true: still manual, no merge" "[ $rc = 5 ] && grep -q 'ready for the owner to merge' '$STUB_LOG' && ! grep -q 'pr update-branch' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ]"
ok "global allowBotMerge false behind comment warns the branch must be updated before merging" "grep -q 'The branch is behind main and the branch rule requires it to be up to date, so update it from main before merging' '$STUB_LOG'"

# invalid repository values: no merge
for badval in '"true"' 1 null; do
  set_repo_pol ".merge.allowBotMerge=true | .merge.mode=\"onApproval\" | .repositories[\"Test App\"].allowBotMerge=$badval"
  fresh_claim
  rc=$(STUB_APPROVED=1 run)
  ok "invalid repository allowBotMerge ($badval): no merge, parks as manual" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'pr update-branch' '$STUB_LOG'"
done

# approval signals do not override a forbidden repository
set_repo_pol '.merge.allowBotMerge=true | .merge.mode="onApproval" | .repositories["Test App"].allowBotMerge=false'
fresh_claim
rc=$(STUB_APPROVED=1 run)
ok "approval in a forbidden repository does not unpark or merge" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null && ! grep -q 'pr update-branch' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ]"
ok "approvals sweep reports waiting for manual merge in a forbidden repository" "'$SF/bin/approvals.sh' --dry | grep -q 'waiting for manual merge ENG-1'"
set_repo_pol '.merge.allowBotMerge=true | .merge.mode="auto" | .repositories["Test App"].allowBotMerge=false'
fresh_claim
export STUB_TICKET_LABELS=auto-merge-ok
rc=$(STUB_APPROVED=1 run)
unset STUB_TICKET_LABELS
ok "auto mode with the ticket label auto-merge-ok cannot override a forbidden repository" "[ $rc = 5 ] && grep -q 'merge mode for ENG-1: auto' '$T/out' && ! grep -q 'pr update-branch' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ]"

# policy change while waiting: (a) parked with merging allowed, then set to false before approval
set_repo_pol '.merge.allowBotMerge=true | .merge.mode="onApproval" | .repositories["Test App"].allowBotMerge=true'
fresh_claim
rc=$(run)
ok "policy change test: parks with owner approval allowed" "[ $rc = 5 ] && grep -q 'waiting for the owner' '$STUB_LOG' && jq -e '.stage==\"awaiting-approval\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"
set_repo_pol '.repositories["Test App"].allowBotMerge=false'
ok "policy change during the wait: approvals sweep reports waiting for manual merge" "'$SF/bin/approvals.sh' --dry | grep -q 'waiting for manual merge ENG-1'"
rc=$(STUB_APPROVED=1 run)
ok "policy change during the wait: approved rerun does not merge" "[ $rc = 5 ] && ! grep -q 'pr update-branch' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ]"

# policy change while waiting: (b) flipped to false after update-branch, before the final verify_common
set_repo_pol '.merge.allowBotMerge=true | .merge.mode="onApproval" | .repositories["Test App"].allowBotMerge=true'
cat > "$T/flip-repo-merge.sh" <<'EOS'
#!/bin/bash
P="$HOME/.orca/software-factory/intake-policy.json"
jq '.repositories["Test App"].allowBotMerge=false' "$P" > "$P.tmp" && mv "$P.tmp" "$P"
EOS
chmod +x "$T/flip-repo-merge.sh"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 STUB_ON_UPDATE_BRANCH="$T/flip-repo-merge.sh" run)
ok "policy flip after update-branch stops the merge at the final check" "[ $rc = 2 ] && grep -q 'policy forbids merge' '$T/out' && ! grep -q 'DRY_MERGE' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
ok "the final check ran after update-branch and saw the repository false" "grep -q 'pr update-branch' '$STUB_LOG' && jq -e '.repositories[\"Test App\"].allowBotMerge==false' '$SF/intake-policy.json' >/dev/null"
cp "$T/policy.before-repo-allow" "$SF/intake-policy.json"

echo "--- no-changes-requested: a standing changes-requested review blocks like an unresolved thread"
streset() { echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$SF/state/claims/test-app/ENG-1/state.json"; unset STUB_APPROVED; rm -f "$STUB_HEAD_FILE"; }
streset
rc=$(STUB_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED","submitted_at":"2026-01-01T00:00:00Z"}]' run)
ok "(a) changes requested blocks with exit 2, names the reviewer and does not merge" "[ $rc = 2 ] && grep -q 'changes requested by alice' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
streset
rc=$(STUB_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED","submitted_at":"2026-01-01T00:00:00Z"},{"login":"alice","state":"APPROVED","submitted_at":"2026-01-02T00:00:00Z"}]' run)
ok "(b) changes requested then approved by the same reviewer passes the check" "[ $rc = 5 ] && ! grep -q 'changes requested by' '$T/out' && grep -q 'awaiting approval for PR 5' '$T/out'"
streset
rc=$(STUB_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED","submitted_at":"2026-01-01T00:00:00Z"},{"login":"alice","state":"DISMISSED","submitted_at":"2026-01-02T00:00:00Z"}]' run)
ok "(c) changes requested then dismissed passes the check" "[ $rc = 5 ] && ! grep -q 'changes requested by' '$T/out' && grep -q 'awaiting approval for PR 5' '$T/out'"
streset
rc=$(GH_TRY_FAST=1 STUB_REVIEWS_FAIL=1 run)
ok "(d) reviews read error gives exit 6, an API error message and no merge" "[ $rc = 6 ] && grep -q 'api error, will retry on next sweep' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
streset
rc=$(STUB_WHOAMI=alice STUB_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED","submitted_at":"2026-01-01T00:00:00Z"}]' run)
ok "the factory account's own changes-requested review is ignored" "[ $rc = 5 ] && ! grep -q 'changes requested by' '$T/out' && grep -q 'awaiting approval for PR 5' '$T/out'"
unset STUB_WHOAMI
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$SF/state/claims/test-app/ENG-1/state.json"
score() { FACTORY_POLICY="$T/scoring" "$SF/bin/score-pr.sh" 5 --dry --only scope-adherence --builder-model "$1"; }
# Acceptance 1: a Claude-built stage is judged by DeepSeek even when models.spec-validator lists only Claude models.
jq '.scoring={families:{claude:["claude-"], deepseek:["deepseek-"]}, judgeFor:{claude:"opencode-go/deepseek-v4.1-flash", deepseek:"claude-agent/claude-sonnet-5"}} |
    .models["spec-validator"]=["claude-agent/claude-sonnet-5"]' "$SF/intake-policy.json" > "$T/scoring"
ok "a Claude-built stage with only Claude in models.spec-validator is judged by DeepSeek" "score claude-agent/claude-sonnet-5 | grep -q 'judge=opencode-go/deepseek-v4.1-flash'"
jq '.scoring={families:{alpha:["alpha-"], beta:["beta-"]}, judgeFor:{alpha:"vendor/beta-2"}} |
    .models["spec-validator"]=["vendor/beta-2"]' "$SF/intake-policy.json" > "$T/scoring"
ok "scoring selects the configured cross-family judge" "score vendor/alpha-1 | grep -q 'judge=vendor/beta-2'"
ok "the dry plan starts no worker" "score vendor/alpha-1 | grep -q 'no worker started'"
: > "$SF/logs/factory.jsonl"
jq '.scoring={families:{alpha:["alpha-"], beta:["beta-"]}, judgeFor:{alpha:"vendor/beta-2"}, judgeModels:["vendor/gamma-1"]}' "$SF/intake-policy.json" > "$T/scoring"
rc=0; score vendor/alpha-1 > "$T/out" 2>&1 || rc=$?
ok "a judge missing from explicit scoring.judgeModels is refused with its reason and the run still exits 0" "[ $rc = 0 ] && grep -q 'judge vendor/beta-2 is not in policy scoring.judgeModels for scope-adherence' '$T/out' && ! grep -q 'DRY scope-adherence' '$T/out'"
jq '.scoring={families:{alpha:["alpha-"], beta:["beta-"]}, judgeFor:{alpha:"vendor/beta-2"}, judgeModels:["vendor/beta-2"]} | .forbiddenProviders=["vendor"]' "$SF/intake-policy.json" > "$T/scoring"
rc=0; score vendor/alpha-1 > "$T/out" 2>&1 || rc=$?
ok "a judge from a forbidden provider is refused with its reason" "[ $rc = 0 ] && grep -q 'judge vendor/beta-2 is from forbidden provider vendor for scope-adherence' '$T/out' && ! grep -q 'DRY scope-adherence' '$T/out'"
jq '.scoring={families:{alpha:["alpha-"], beta:["beta-"]}, judgeFor:{alpha:"vendor/alpha-2"}, judgeModels:["vendor/alpha-2"]}' "$SF/intake-policy.json" > "$T/scoring"
rc=0; score vendor/alpha-1 > "$T/out" 2>&1 || rc=$?
ok "a judge from the builder's own family is refused with the different-family reason" "[ $rc = 0 ] && grep -q 'judge vendor/alpha-2 must belong to a different known family from alpha for scope-adherence' '$T/out' && ! grep -q 'DRY scope-adherence' '$T/out'"
jq '.scoring={families:{alpha:["alpha-"], beta:["beta-"]}, judgeFor:{alpha:"vendor/beta-2"}}' "$SF/intake-policy.json" > "$T/scoring"
rc=0; score vendor/unknown-1 > "$T/out" 2>&1 || rc=$?
ok "an unknown builder family is refused with its reason" "[ $rc = 0 ] && grep -q \"unknown or ambiguous builder family for 'vendor/unknown-1' for scope-adherence\" '$T/out' && ! grep -q 'DRY scope-adherence' '$T/out'"
jq '.scoring={families:{alpha:["alpha-"], beta:["beta-"]}, judgeFor:{beta:"vendor/alpha-2"}, judgeModels:["vendor/alpha-2"]}' "$SF/intake-policy.json" > "$T/scoring"
rc=0; score vendor/alpha-1 > "$T/out" 2>&1 || rc=$?
ok "a builder family with no judgeFor entry is refused with its reason" "[ $rc = 0 ] && grep -q 'no judge configured for builder family alpha for scope-adherence' '$T/out'"
ok "refused --dry runs record no score_failed event in logs/factory.jsonl" "! grep -q 'score_failed' '$SF/logs/factory.jsonl'"
ok "refused --dry runs leave logs/factory.jsonl empty" "[ ! -s '$SF/logs/factory.jsonl' ]"
jq 'del(.scoring) | .models["spec-validator"]=["claude-agent/claude-sonnet-5"]' "$T/scoring" > "$T/p" && mv "$T/p" "$T/scoring"
ok "legacy policy uses the default judge" "score deepseek-test | grep -q 'judge=claude-agent/claude-sonnet-5'"

echo "--- real scoring: repository name, duplicate skip and lock"
jq '.scoring={families:{alpha:["alpha-"], beta:["beta-"]}, judgeFor:{alpha:"vendor/beta-2"}} |
    .models["spec-validator"]=["vendor/beta-2"]' "$SF/intake-policy.json" > "$T/scoring"
jq '.scoring={families:{claude:["claude-"], deepseek:["deepseek-"]}, judgeFor:{claude:"opencode-go/deepseek-v4.1-flash", deepseek:"claude-agent/claude-sonnet-5"}} |
    .models["spec-validator"]=["claude-agent/claude-sonnet-5"]' "$SF/intake-policy.json" > "$T/scoring-claude"
rm -f "$SF/logs/scores.jsonl"
FACTORY_POLICY="$T/scoring-claude" "$SF/bin/score-pr.sh" 5 --only scope-adherence --builder-model claude-agent/claude-sonnet-5 > "$T/score-out" 2>&1; rc=$?
ok "a Claude-built stage with only Claude in models.spec-validator is judged by DeepSeek and gets a score" "[ $rc = 0 ] && jq -e '.scorer==\"scope-adherence\" and .judge_model==\"opencode-go/deepseek-v4.1-flash\" and .score!=null' '$SF/logs/scores.jsonl' >/dev/null"
rm -f "$SF/logs/scores.jsonl"; : > "$SF/logs/factory.jsonl"
real_score() { : > "$STUB_LOG"; FACTORY_POLICY="$T/scoring" "$SF/bin/score-pr.sh" 5 --only scope-adherence --builder-model vendor/alpha-1; }
real_score > "$T/score-out" 2>&1; rc=$?
ok "real scoring appends one score line naming the repository" "[ $rc = 0 ] && [ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 1 ] && jq -e '.repo==\"acme/test-app\" and .pr==5' '$SF/logs/scores.jsonl' >/dev/null"
ok "the lock is released after a successful run" "[ ! -d '$SF/state/locks/score-test-app-5' ]"
ok "the judge start records a structured worker_start line with ticket, stage and model and no cost key" "jq -se 'map(select(.event==\"worker_start\" and .stage==\"score\")) | length==1 and (.[0] | .issue==\"ENG-1\" and .model==\"vendor/beta-2\" and .dispatch==\"stub-dispatch-1\" and (has(\"cost\")|not))' '$SF/logs/factory.jsonl' >/dev/null"
jwpath=$(sed -n 's/^orca orchestration worker-start --worktree path:\([^ ]*\) .*/\1/p' "$STUB_LOG" | head -1)
ok "the judge runs in a throwaway worktree, never the main checkout" "[ -n '$jwpath' ] && [ '$jwpath' != '$T/co' ] && printf '%s' '$jwpath' | grep -q '/orca/workspaces/test-app/score-test-app-5-' && grep -q '^orca orchestration worker-start --worktree path:$jwpath ' '$STUB_LOG' && ! grep -q '^orca orchestration worker-start --worktree path:$T/co ' '$STUB_LOG'"
ok "the throwaway worktree is cleared of bot lineage with --no-parent" "grep -qx 'orca worktree set --worktree path:$jwpath --no-parent' '$STUB_LOG'"
ok "the throwaway worktree is removed after a successful run" "[ ! -e '$jwpath' ] && grep -q '^orca worktree rm --worktree path:$jwpath --force --delete-branch' '$STUB_LOG'"
real_score > "$T/score-out" 2>&1; rc=$?
ok "a second run after one completes skips without a duplicate score" "[ $rc = 0 ] && grep -q 'already scored' '$T/score-out' && [ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 1 ]"
real_score_tm() { : > "$STUB_LOG"; FACTORY_POLICY="$T/scoring" "$SF/bin/score-pr.sh" 5 --only test-and-migration-quality --builder-model vendor/alpha-1; }
real_score_tm > "$T/score-out" 2>&1; rc=$?
ok "a missing rubric is still scored when another rubric is already on file" "[ $rc = 0 ] && [ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 2 ] && jq -es 'map(.scorer)|sort==[\"scope-adherence\",\"test-and-migration-quality\"]' '$SF/logs/scores.jsonl' >/dev/null"
real_score_tm > "$T/score-out" 2>&1; rc=$?
ok "a rerun skips only the already scored rubric and adds no duplicate line for it" "[ $rc = 0 ] && grep -q 'already scored' '$T/score-out' && [ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 2 ] && [ \"\$(jq -rs '[.[]|select(.scorer==\"test-and-migration-quality\")]|length' '$SF/logs/scores.jsonl' | tr -d ' ')\" = 1 ]"
rm -f "$SF/logs/scores.jsonl"
printf '%s\n' '{"ts":"2026-01-01T00:00:00Z","repo":"acme/test-app","pr":5,"ticket":"ENG-1","scorer":"scope-adherence","score":null,"scale3":null,"label":"invalid","evidence":"judge output missing a valid SCORE_JSON line"}' > "$SF/logs/scores.jsonl"
real_score > "$T/score-out" 2>&1; rc=$?
ok "an invalid rubric line is not a completed score and the rubric is retried" "[ $rc = 0 ] && ! grep -q 'already scored' '$T/score-out' && [ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 2 ] && [ \"\$(jq -rs '[.[]|select(.scorer==\"scope-adherence\" and .label!=\"invalid\")]|length' '$SF/logs/scores.jsonl' | tr -d ' ')\" = 1 ]"
rm -f "$SF/logs/scores.jsonl"
STUB_BAD_JUDGE=1 real_score > "$T/score-out" 2>&1; rc=$?
jwpath=$(sed -n 's/^orca orchestration worker-start --worktree path:\([^ ]*\) .*/\1/p' "$STUB_LOG" | head -1)
ok "a judge with no valid SCORE_JSON logs invalid and still removes the throwaway worktree" "[ $rc = 0 ] && grep -q 'judge output missing a valid SCORE_JSON line' '$T/score-out' && jq -e '.label==\"invalid\"' '$SF/logs/scores.jsonl' >/dev/null && [ -n '$jwpath' ] && [ ! -e '$jwpath' ]"
rm -f "$SF/logs/scores.jsonl"
mkdir -p "$SF/state/locks/score-test-app-5"
echo "{\"owner\":\"other\",\"since\":\"$(date -u +%FT%TZ)\"}" > "$SF/state/locks/score-test-app-5/owner.json"
real_score > "$T/score-out" 2>&1; rc=$?
ok "a pre-created lock makes a concurrent run skip without writing" "[ $rc = 0 ] && grep -q 'holds the lock' '$T/score-out' && [ ! -s '$SF/logs/scores.jsonl' ]"
ok "a skipped run leaves the other scorer's lock in place" "[ -d '$SF/state/locks/score-test-app-5' ]"
rm -rf "$SF/state/locks/score-test-app-5"

echo "--- fail safe: no judge runs in the main checkout when the throwaway worktree cannot be created"
rm -f "$SF/logs/scores.jsonl"; : > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"
STUB_WORKTREE_NO_PATH=1 FACTORY_POLICY="$T/scoring" "$SF/bin/score-pr.sh" 5 --only scope-adherence --builder-model vendor/alpha-1 > "$T/score-out" 2>&1; rc=$?
ok "worktree create with no path logs a failure and starts no judge in the main checkout" "[ $rc = 0 ] && grep -q 'judge worktree create failed for scope-adherence' '$T/score-out' && grep -q 'FAILED: judge worktree create failed for scope-adherence' '$SF/logs/factory.jsonl' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q -- '--worktree path:$T/co' '$STUB_LOG' && [ ! -s '$SF/logs/scores.jsonl' ]"
ok "the lock is released after a failed worktree create" "[ ! -d '$SF/state/locks/score-test-app-5' ]"

echo "--- half-created worktree: create makes the directory and branch, then fails"
rm -f "$SF/logs/scores.jsonl"; : > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"; rm -f "$T/partial"
rm -rf "$T/jw-repo"; git_init_fast "$T/jw-repo"; git -C "$T/jw-repo" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
STUB_WORKTREE_PARTIAL_FAIL=1 STUB_REPO_DIR="$T/jw-repo" STUB_PARTIAL_MARK="$T/partial" FACTORY_POLICY="$T/scoring" "$SF/bin/score-pr.sh" 5 --only scope-adherence --builder-model vendor/alpha-1 > "$T/score-out" 2>&1; rc=$?
hp=$(sed -n '1p' "$T/partial"); hb=$(sed -n '2p' "$T/partial")
ok "worktree create made the directory and branch before failing" "[ -s '$T/partial' ] && [ -n '$hp' ] && [ -n '$hb' ]"
ok "the half-created worktree directory is removed after create fails" "[ -n '$hp' ] && [ ! -e '$hp' ] && grep -q '^orca worktree rm --worktree path:$hp --force --delete-branch' '$STUB_LOG'"
ok "the half-created branch is removed after create fails" "[ -n '$hb' ] && ! git -C '$T/jw-repo' show-ref --verify --quiet refs/heads/$hb"
ok "a failed partial worktree create still logs a failure and starts no judge" "[ $rc = 0 ] && grep -q 'judge worktree create failed for scope-adherence' '$T/score-out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ ! -s '$SF/logs/scores.jsonl' ]"

# own_pgid PID: the process group id of PID, trimmed for BSD and GNU ps.
own_pgid() { ps -o pgid= -p "$1" 2>/dev/null | tr -d '[:space:]'; }
# sigint_can_be_trapped: succeeds when a subshell can install its own INT trap, which proves this suite did not inherit
# SIGINT ignored (a signal ignored at shell startup cannot be trapped, and trap -p prints nothing on bash 3.2).
sigint_can_be_trapped() {
  local seen
  seen=$( ( trap ':' INT 2>/dev/null; trap -p INT 2>/dev/null ) )
  case "$seen" in
    *"trap -- ':' SIGINT"*) return 0;;
    *) return 1;;
  esac
}
# wait_signalled PID LABEL [MAX_ROUNDS]: wait up to MAX_ROUNDS tenths of a second (default 600, 60 seconds) for PID to stop,
# print its exit status through wait, or fail one case clearly, kill its process group when it leads one, reap it and
# return non-zero so no process is left behind.
wait_signalled() {
  local pid=$1 label=$2 max=${3:-600} i=0 rc pgid limit
  limit=$((max / 10))
  while [ "$i" -lt "$max" ] && kill -0 "$pid" 2>/dev/null; do i=$((i+1)); /bin/sleep 0.1; done
  if kill -0 "$pid" 2>/dev/null; then
    echo "FAIL  $label: the scorer was still running ${limit}s after the signal"
    fail=$((fail+1))
    pgid=$(own_pgid "$pid")
    kill -KILL "$pid" 2>/dev/null
    if [ -n "$pgid" ] && [ "$pgid" = "$pid" ]; then kill -KILL -- "-$pid" 2>/dev/null; fi
    wait "$pid" 2>/dev/null
    return 124
  fi
  wait "$pid"; rc=$?
  return "$rc"
}

echo "--- interruption: SIGTERM removes the throwaway worktree"
rm -f "$SF/logs/scores.jsonl"; : > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"
term_case_fail=$fail
STUB_JUDGE_BLOCK=1 FACTORY_POLICY="$T/scoring" "$SF/bin/score-pr.sh" 5 --only scope-adherence --builder-model vendor/alpha-1 > "$T/score-out" 2>&1 &
spid=$!
i=0; while [ "$i" -lt 100 ] && ! grep -q '^orca orchestration worker-start ' "$STUB_LOG"; do i=$((i+1)); /bin/sleep 0.05; done
jwpath=$(sed -n 's/^orca orchestration worker-start --worktree path:\([^ ]*\) .*/\1/p' "$STUB_LOG" | head -1)
kill -TERM "$spid" 2>/dev/null
wait_signalled "$spid" "SIGTERM"; termrc=$?
ok "SIGTERM interrupts the scorer and logs STOPPED" "[ $termrc = 143 ] && grep -q 'STOPPED: scorer killed by SIGTERM for PR 5' '$SF/logs/factory.jsonl'"
ok "SIGTERM logs a structured score_failed event for the interrupted run" "jq -es 'map(select(.event==\"score_failed\" and .pr==5 and .scorer==null and (.reason|contains(\"killed by SIGTERM\"))))|length==1' '$SF/logs/factory.jsonl' >/dev/null"
FACTORY_SF="$SF" FACTORY_SCORE_FAILURES_STATE="$T/score-failures-state.json" "$D/bin/score-failures.sh" --dry > "$T/report.out" 2>&1; rrc=$?
ok "the interrupted run is reported by score-failures.sh" "[ $rrc = 0 ] && grep -q 'PR #5' '$T/report.out' && grep -q 'killed by SIGTERM' '$T/report.out'"
ok "the throwaway worktree is removed after SIGTERM" "[ -n '$jwpath' ] && [ ! -e '$jwpath' ] && grep -q '^orca worktree rm --worktree path:$jwpath --force --delete-branch' '$STUB_LOG'"
ok "the lock is released after SIGTERM" "[ ! -d '$SF/state/locks/score-test-app-5' ]"
if [ "$fail" -ne "$term_case_fail" ]; then rm -rf "$SF/state/locks/score-test-app-5"; rm -rf "$SF/tmp"/score-5.*; fi
rm -f "$SF/logs/scores.jsonl"

echo "--- interruption during create: SIGTERM while worktree create is still running"
rm -f "$SF/logs/scores.jsonl"; : > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"; rm -f "$T/slow"
slow_case_fail=$fail
STUB_WORKTREE_SLOW=1 STUB_REPO_DIR="$T/jw-repo" STUB_SLOW_MARK="$T/slow" FACTORY_POLICY="$T/scoring" "$SF/bin/score-pr.sh" 5 --only scope-adherence --builder-model vendor/alpha-1 > "$T/score-out" 2>&1 &
spid=$!
i=0; while [ "$i" -lt 100 ] && [ ! -s "$T/slow" ]; do i=$((i+1)); /bin/sleep 0.05; done
kill -TERM "$spid" 2>/dev/null
wait_signalled "$spid" "SIGTERM during worktree create"; termrc=$?
slowp=$(sed -n '1p' "$T/slow"); slowb=$(sed -n '2p' "$T/slow")
ok "slow worktree create made the worktree and branch before SIGTERM" "[ -s '$T/slow' ] && [ -n '$slowp' ] && [ -n '$slowb' ]"
ok "SIGTERM during worktree create interrupts the scorer and logs STOPPED" "[ $termrc = 143 ] && grep -q 'STOPPED: scorer killed by SIGTERM for PR 5' '$SF/logs/factory.jsonl'"
ok "SIGTERM during worktree create logs a structured score_failed event" "jq -es 'map(select(.event==\"score_failed\" and .pr==5 and (.reason|contains(\"killed by SIGTERM\"))))|length==1' '$SF/logs/factory.jsonl' >/dev/null"
ok "the worktree being created is removed after SIGTERM during create" "[ -n '$slowp' ] && [ ! -e '$slowp' ] && grep -q '^orca worktree rm --worktree path:$slowp --force --delete-branch' '$STUB_LOG'"
ok "the branch being created is removed after SIGTERM during create" "[ -n '$slowb' ] && ! git -C '$T/jw-repo' show-ref --verify --quiet refs/heads/$slowb"
ok "the lock is released after SIGTERM during create" "[ ! -d '$SF/state/locks/score-test-app-5' ]"
if [ "$fail" -ne "$slow_case_fail" ]; then rm -rf "$SF/state/locks/score-test-app-5"; rm -rf "$SF/tmp"/score-5.*; fi
rm -f "$SF/logs/scores.jsonl"

echo "--- scoring temp folder: removed on a normal exit and on SIGINT"
rm -f "$SF/logs/scores.jsonl"; rm -rf "$SF/tmp"/score-5.*
real_score > "$T/score-out" 2>&1; rc=$?
scoretmp=$(find "$SF/tmp" -maxdepth 1 -name 'score-5.*' -print)
ok "the scoring temp folder is removed after a normal exit" "[ $rc = 0 ] && [ -z '$scoretmp' ]"

rm -f "$SF/logs/scores.jsonl"; : > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"; rm -rf "$SF/tmp"/score-5.*
int_case_fail=$fail
# Background jobs in a non-interactive shell ignore SIGINT, so enable job control for the scorer to receive it.
set -m
STUB_JUDGE_BLOCK=1 FACTORY_POLICY="$T/scoring" "$SF/bin/score-pr.sh" 5 --only scope-adherence --builder-model vendor/alpha-1 > "$T/score-out" 2>&1 &
spid=$!
set +m
int_case_jc=1
if ! sigint_can_be_trapped; then
  echo "FAIL  SIGINT: this suite inherited SIGINT ignored, so the scorer cannot receive it"
  fail=$((fail+1))
  int_case_jc=0
  kill -KILL "$spid" 2>/dev/null
  wait "$spid" 2>/dev/null
elif [ "$(own_pgid "$spid")" = "$(own_pgid "$$")" ]; then
  echo "FAIL  SIGINT: the scorer would ignore SIGINT because job control did not take effect"
  fail=$((fail+1))
  int_case_jc=0
  kill -KILL "$spid" 2>/dev/null
  wait "$spid" 2>/dev/null
fi
if [ "$int_case_jc" = 1 ]; then
  i=0; while [ "$i" -lt 100 ] && ! grep -q '^orca orchestration worker-start ' "$STUB_LOG"; do i=$((i+1)); /bin/sleep 0.05; done
  scoretmp=$(find "$SF/tmp" -maxdepth 1 -name 'score-5.*' -print | head -1)
  kill -INT "$spid" 2>/dev/null
  wait_signalled "$spid" "SIGINT"; intrc=$?
  ok "SIGINT interrupts the scorer and logs STOPPED" "[ $intrc = 130 ] && grep -q 'STOPPED: scorer interrupted for PR 5' '$SF/logs/factory.jsonl'"
  ok "SIGINT logs a structured score_failed event for the interrupted run" "jq -es 'map(select(.event==\"score_failed\" and .pr==5 and .scorer==null and (.reason|contains(\"interrupted\"))))|length==1' '$SF/logs/factory.jsonl' >/dev/null"
  FACTORY_SF="$SF" FACTORY_SCORE_FAILURES_STATE="$T/score-failures-state-int.json" "$D/bin/score-failures.sh" --dry > "$T/report.out" 2>&1; rrc=$?
  ok "the SIGINT-interrupted run is reported by score-failures.sh" "[ $rrc = 0 ] && grep -q 'PR #5' '$T/report.out' && grep -q 'interrupted' '$T/report.out'"
  ok "the scoring temp folder is removed after SIGINT" "[ -n '$scoretmp' ] && [ ! -e '$scoretmp' ]"
  ok "the lock is released after SIGINT" "[ ! -d '$SF/state/locks/score-test-app-5' ]"
fi
if [ "$fail" -ne "$int_case_fail" ]; then rm -rf "$SF/state/locks/score-test-app-5"; rm -rf "$SF/tmp"/score-5.*; fi
rm -f "$SF/logs/scores.jsonl"

echo "--- a scorer that inherits an ignored SIGINT says so and still stops on SIGTERM"
rm -f "$SF/logs/scores.jsonl"; : > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"; rm -rf "$SF/tmp"/score-5.*
ign_case_fail=$fail
# A plain background job of a shell without job control inherits SIGINT ignored, so the scorer cannot trap it.
STUB_JUDGE_BLOCK=1 FACTORY_POLICY="$T/scoring" "$SF/bin/score-pr.sh" 5 --only scope-adherence --builder-model vendor/alpha-1 > "$T/score-out" 2>&1 &
spid=$!
i=0; while [ "$i" -lt 100 ] && ! grep -q '^orca orchestration worker-start ' "$STUB_LOG"; do i=$((i+1)); /bin/sleep 0.05; done
ok "a scorer started with SIGINT ignored says so on stderr" "grep -q 'started with SIGINT ignored' '$T/score-out' && grep -q 'SIGTERM is the stop signal' '$T/score-out'"
# Give this case a 15 second inner bound so it cannot become the next hang.
kill -INT "$spid" 2>/dev/null
i=0; while [ "$i" -lt 10 ]; do i=$((i+1)); /bin/sleep 0.1; done
ok "a scorer that inherited SIGINT ignored is still running after SIGINT" "kill -0 '$spid' 2>/dev/null"
kill -TERM "$spid" 2>/dev/null
wait_signalled "$spid" "ignored-SIGINT scorer SIGTERM" 150; termrc=$?
ok "SIGTERM still stops a scorer that inherited SIGINT ignored" "[ $termrc = 143 ] && grep -q 'STOPPED: scorer killed by SIGTERM for PR 5' '$SF/logs/factory.jsonl'"
ok "the lock is released after SIGTERM stops the ignored-SIGINT scorer" "[ ! -d '$SF/state/locks/score-test-app-5' ]"
if [ "$fail" -ne "$ign_case_fail" ]; then rm -rf "$SF/state/locks/score-test-app-5"; rm -rf "$SF/tmp"/score-5.*; fi
rm -f "$SF/logs/scores.jsonl"

echo "--- item 1 (round 9): a transient CI-check-read failure (a real gh outage, not a GitLab pipeline-with-no-jobs) must not stop the sweep at once"
echo "    on main, an unreadable check only waits for the next round; GitHub never took the round-8 'stop at once' path, and still must not"
jq '.merge.allowBotMerge=true | .merge.mode="onApproval"' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$SF/state/claims/test-app/ENG-1/state.json"
export STUB_CI_FAIL_COUNTER="$T/ci_fail_count"; rm -f "$STUB_CI_FAIL_COUNTER"
rc=$(GH_TRY_FAST=1 STUB_CI_FAIL_N=5 run)
ok "outage clears within the loop's own budget: merge.sh does not stop at once, and still parks as ready once CI reads clean" "[ $rc = 5 ] && grep -q 'awaiting approval' '$T/out' && ! grep -q 'NEEDS HUMAN' '$T/out'"
ok "at least 5 CI read attempts actually happened (the outage outlasted retry()'s own 4 tries, so wait_ci's own outer loop had to try again)" '[ "$(cat "$STUB_CI_FAIL_COUNTER")" -ge 5 ]'
unset STUB_CI_FAIL_N; rm -f "$STUB_CI_FAIL_COUNTER"

echo "--- DEV-255: merge.reviewWait waits for automated reviews before parking"
CH="$SF/state/claims/test-app/ENG-1/state.json"
RW_POL='.merge.allowBotMerge=true | .merge.mode="onApproval" | .merge.reviewWait={checks:["Claude review"],bots:["chatgpt-codex-connector[bot]"],maxMinutes:20}'
CLAUDE_CHECKS='[{"name":"build","state":"pass"},{"name":"test","state":"pass"},{"name":"Claude review","state":"pass"}]'
RW_CLAIM='{"issue":"ENG-1","stage":"ci-wait","reviewApproved":true}'
set_rw_policy() { jq "$1" "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"; }
set_rw_claim() { printf '%s\n' "$1" > "$CH"; }

# (a) every listed check completed and the listed bot reviewed the current head: parks at once.
set_rw_policy "$RW_POL"; set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" run)
ok "(a) all listed checks and the bot review on the head: parks at once, exit 5" "[ $rc = 5 ] && grep -q 'awaiting approval' '$T/out'"
ok "(a) awaiting-merge-approval label added and claim parked" "grep -q 'pr edit 5 -R acme/test-app --add-label awaiting-merge-approval' '$STUB_LOG' && jq -e '.stage==\"awaiting-approval\"' '$CH' >/dev/null"

# (b) Codex missing and under maxMinutes: does not park, exit 7, stage unchanged.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" run)
ok "(b) missing bot under the limit: does not park, exit 7" "[ $rc = 7 ] && ! grep -q 'awaiting approval' '$T/out'"
ok "(b) stage unchanged, no label, no awaiting-approval, no PR or Linear comment" "jq -e '.stage==\"ci-wait\"' '$CH' >/dev/null && ! grep -q 'awaiting-merge-approval' '$STUB_LOG' && ! grep -q 'pr comment' '$STUB_LOG' && ! grep -q 'linear comment add' '$STUB_LOG'"
ok "(b) reviewWaitUntil, prNumber and mergeSubject are recorded" "jq -e '.reviewWaitUntil != null and .prNumber==5 and .mergeSubject==\"Test (#5)\"' '$CH' >/dev/null && [ \"\$(jq -r .reviewWaitUntil '$CH')\" -gt \"\$(date -u +%s)\" ]"
ok "(b) it is not marked NEEDS HUMAN" "! grep -q 'NEEDS HUMAN' '$T/out'"

# (c) Codex missing past maxMinutes: parks on timeout and names the missing review in both messages.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="2020-01-01T00:00:00Z" run)
ok "(c) missing bot past the limit: parks on timeout, exit 5" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\" and (.reviewWaitUntil==null)' '$CH' >/dev/null"
ok "(c) the PR comment names the missing bot, head and limit" "grep -q 'chatgpt-codex-connector\\[bot\\] did not review head abc123 within 20 minutes' '$STUB_LOG'"
ok "(c) the Linear message names the missing bot too" "grep -q 'linear comment add .*chatgpt-codex-connector\\[bot\\] did not review head abc123 within 20 minutes' '$STUB_LOG'"
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"pass"},{"name":"Claude review","state":"pending"}]' STUB_HEAD_PUSHED="2020-01-01T00:00:00Z" run)
ok "(c2) a missing check past the limit names the check" "[ $rc = 5 ] && grep -q 'check Claude review did not complete on head abc123 within 20 minutes' '$STUB_LOG'"

# (d) an unresolved thread during the wait still takes the existing needs-human path (exit 2).
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" STUB_UNRESOLVED_THREADS=1 run)
ok "(d) a new unresolved thread during the wait: still exit 2 needs human" "[ $rc = 2 ] && grep -q 'unresolved review threads: 1' '$T/out' && grep -q 'NEEDS HUMAN: unresolved review threads: 1' '$SF/logs/factory.jsonl'"
ok "(d) it is not parked and no wait deadline is recorded" "jq -e '.stage==\"ci-wait\" and (.reviewWaitUntil==null)' '$CH' >/dev/null && ! grep -q 'awaiting-merge-approval' '$STUB_LOG'"

# (e) no reviewWait configured: no bot-review or head-push reads; the no-changes-requested check (DEV-263) still reads
# reviews on every merge attempt, reviewWait or not.
set_rw_policy 'del(.merge.reviewWait) | .merge.allowBotMerge=true | .merge.mode="onApproval"'; set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' run)
ok "(e) no reviewWait: missing reviews do not wait, parks as today" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\"' '$CH' >/dev/null && ! grep -q '/activity' '$STUB_LOG'"

# (f) an already approved PR whose base moved merges without waiting.
set_rw_policy "$RW_POL"
DSHA=$(echo 'diff --git a b' | shasum -a 256 | cut -c1-16)
set_rw_claim '{"issue":"ENG-1","stage":"awaiting-approval","reviewApproved":true,"awaitingSince":"2020-01-01T00:00:00Z","prNumber":5,"repo":"acme/test-app","mergeSubject":"Test (#5)","awaitingDiffSha":"'"$DSHA"'"}'
rc=$(DRY_MERGE=1 STUB_APPROVED=1 STUB_UPDATE_HEAD=def456 STUB_REVIEWS_JSON='[]' run)
ok "(f) approved PR whose base moved reaches DRY_MERGE without waiting" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out'"
ok "(f) base was updated and no head-push wait read was made" "grep -q 'pr update-branch' '$STUB_LOG' && ! grep -q '/activity' '$STUB_LOG'"
rm -f "$STUB_HEAD_FILE"

# (g) a gh read error on reviews is caught by the no-changes-requested check (DEV-263) before reviewWait ever reads
# reviews itself: an immediate exit 6, never a review-wait timeout.
set_rw_policy "$RW_POL"; set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_FAIL=1 STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" run)
ok "(g) reviews read error: caught by the no-changes-requested check, exit 6, no merge" "[ $rc = 6 ] && grep -q 'could not read the reviews of PR 5 from GitHub after 3 attempts' '$T/out' && jq -e '.stage==\"ci-wait\" and (.reviewWaitUntil==null)' '$CH' >/dev/null"

# (h) a gh read error on the head push time falls back to first-observed time plus maxMinutes, then times out.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_HEAD_PUSHED_FAIL=1 run)
UNTIL1=$(jq -r .reviewWaitUntil "$CH")
ok "(h) head push time read error: not settled now, exit 7" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\"' '$CH' >/dev/null && [ -n '$UNTIL1' ] && [ '$UNTIL1' -gt \"\$(date -u +%s)\" ]"
ok "(h) fallback deadline is first-observed time plus maxMinutes" "[ '$UNTIL1' -le $(( $(date -u +%s) + 1205 )) ]"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_HEAD_PUSHED_FAIL=1 run)
UNTIL2=$(jq -r .reviewWaitUntil "$CH")
ok "(h) repeated sweep keeps the recorded deadline, never extends it" "[ $rc = 7 ] && [ '$UNTIL2' = '$UNTIL1' ]"
jq --argjson t "$(( $(date -u +%s) - 10 ))" '.reviewWaitUntil=($t|tostring)' "$CH" > "$T/claim" && mv "$T/claim" "$CH"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_HEAD_PUSHED_FAIL=1 run)
ok "(h) past the fallback window: parks timeout, exit 5, reason named" "[ $rc = 5 ] && grep -q 'could not read head push time for head abc123 within 20 minutes: stub activity api failure' '$STUB_LOG'"

# (i) a delayed push (old commit, recent push timestamp) gets the full window, and a sweep mid-window parks as soon as
# the review lands without waiting out the deadline or charging an attempt.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" run)
MID_UNTIL=$(jq -r .reviewWaitUntil "$CH")
ok "(i) missing review with a recent push timestamp under the limit: exits 7, not a timeout" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\"' '$CH' >/dev/null"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" run)
ok "(i) review lands mid-window: the recheck parks at once, exit 5, deadline still in the future" "[ $rc = 5 ] && [ '$MID_UNTIL' -gt \"\$(date -u +%s)\" ] && jq -e '.stage==\"awaiting-approval\" and (.reviewWaitUntil==null) and (.reviewWaitHead==null)' '$CH' >/dev/null"
ok "(i) parking mid-window posts the normal approval request with no timeout note" "grep -q 'linear comment add .*Waiting for merge approval' '$STUB_LOG' && ! grep -q 'Review wait timed out' '$STUB_LOG'"

# (j) a non-wait failure after exiting 7 clears the wait fields so recovery and stale-claim handling resume.
set_rw_claim '{"issue":"ENG-1","stage":"ci-wait","reviewApproved":true,"prNumber":5,"repo":"acme/test-app","mergeSubject":"Test (#5)","reviewWaitHead":"abc123","reviewWaitUntil":"9999999999"}'
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_UNRESOLVED_THREADS=1 run)
ok "(j) unresolved thread during a recheck: exits 2 needs human and clears the wait fields" "[ $rc = 2 ] && grep -q 'unresolved review threads: 1' '$T/out' && jq -e '.stage==\"ci-wait\" and (.reviewWaitUntil==null) and (.reviewWaitHead==null)' '$CH' >/dev/null"
set_rw_claim '{"issue":"ENG-1","stage":"ci-wait","reviewApproved":true,"prNumber":5,"repo":"acme/test-app","mergeSubject":"Test (#5)","reviewWaitHead":"abc123","reviewWaitUntil":"9999999999"}'
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"fail"},{"name":"test","state":"pass"}]' run)
ok "(j) CI failure during a recheck: exits 2 and clears the wait fields too" "[ $rc = 2 ] && grep -q 'CI not green' '$T/out' && jq -e '.stage==\"ci-wait\" and (.reviewWaitUntil==null) and (.reviewWaitHead==null)' '$CH' >/dev/null"

# (k) a newer pending run of a configured check keeps the wait open even when an older completed run is still listed.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"pass"},{"name":"Claude review","state":"pass"},{"name":"Claude review","state":"pending"}]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" run)
ok "(k) older completed run plus pending replacement: not settled, exit 7, not parked" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\" and .reviewWaitUntil != null' '$CH' >/dev/null && ! grep -q 'awaiting-merge-approval' '$STUB_LOG'"
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"pass"},{"name":"Claude review","state":"pass"},{"name":"Claude review","state":"pass"}]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" run)
ok "(k) only completed runs for the check: settles and parks, exit 5" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\"' '$CH' >/dev/null"

# (l) owner approval arrives during a live review wait (the watchdog rerun path). The approved merge succeeds, retires the
# wait ownership fields, and normal recovery finishes the claim instead of leaving it in stage merging with stale wait fields.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" run)
ok "(l) review wait starts with stale wait fields recorded" "[ $rc = 7 ] && jq -e '.reviewWaitUntil != null and .reviewWaitHead==\"abc123\" and .stage==\"ci-wait\"' '$CH' >/dev/null"
rc=$(STUB_APPROVED=1 run)
ok "(l) owner approves during the wait: the rerun merges through the approved path, exit 0" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ]"
ok "(l) a successful merge clears reviewWaitHead and reviewWaitUntil" "jq -e '(.reviewWaitUntil==null) and (.reviewWaitHead==null)' '$CH' >/dev/null"
"$SF/bin/recover.sh" > "$T/recover-l.out" 2>&1; rrc=$?
ok "(l) next recovery sweep finishes the merged claim instead of leaving it in merging" "[ $rrc = 0 ] && grep -q 'ENG-1 done' '$T/recover-l.out' && jq -e '.stage==\"done\" and (.reviewWaitUntil==null) and (.reviewWaitHead==null)' '$CH' >/dev/null"

# (m) gh hint text on stderr with exit 0 must not count as a failed read.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_GH_STDERR_NOISE=1 STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" run)
ok "(m) stderr noise with valid answers settles the wait and parks, exit 5" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\"' '$CH' >/dev/null"
ok "(m) no read error is named in the output, PR comment, Linear comment or log" "! grep -q 'could not read' '$T/out' && ! grep -q 'could not read' '$STUB_LOG' && ! tail -n1 '$SF/logs/factory.jsonl' | grep -q 'could not read'"
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_GH_STDERR_NOISE=1 STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" run)
ok "(m) stderr noise with a missing bot review still exits 7 for the missing review only" "[ $rc = 7 ] && grep -q 'chatgpt-codex-connector\\[bot\\] did not review head abc123 within 20 minutes' '$T/out' && ! grep -q 'could not read' '$T/out'"
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_CHECKS_FAIL_AFTER=1 STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" run)
ok "(m) a failing checks read still waits, exit 7, and names the stderr error" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\" and .reviewWaitUntil != null' '$CH' >/dev/null && grep -q 'could not read checks for head abc123 within 20 minutes: stub checks api failure' '$T/out'"
jq --argjson t "$(( $(date -u +%s) - 10 ))" '.reviewWaitUntil=($t|tostring)' "$CH" > "$T/claim" && mv "$T/claim" "$CH"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_CHECKS_FAIL_AFTER=1 STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" run)
ok "(m) past the deadline a failing checks read times out and names the stderr error" "[ $rc = 5 ] && grep -q 'Review wait timed out: could not read checks for head abc123 within 20 minutes: stub checks api failure' '$STUB_LOG'"
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_HEAD_PUSHED_FAIL=1 run)
ok "(m) a failing head push read still waits, exit 7, and names the stderr error" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\" and .reviewWaitUntil != null' '$CH' >/dev/null && grep -q 'could not read head push time for head abc123 within 20 minutes: stub activity api failure' '$T/out'"
jq --argjson t "$(( $(date -u +%s) - 10 ))" '.reviewWaitUntil=($t|tostring)' "$CH" > "$T/claim" && mv "$T/claim" "$CH"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_HEAD_PUSHED_FAIL=1 run)
ok "(m) past the deadline a failing head push read times out and names the stderr error" "[ $rc = 5 ] && grep -q 'Review wait timed out: could not read head push time for head abc123 within 20 minutes: stub activity api failure' '$STUB_LOG'"

set_rw_policy 'del(.merge.reviewWait) | .merge.allowBotMerge=true | .merge.mode="onApproval"'

echo "--- DEV-619: a listed bot counts as done when its comment reports a completed review for the head or a usage limit"
codex_comment() { # SHA STATUS HAS_FINDINGS AUTHOR [CREATED_AT]
  local sha="$1" st="$2" findings="$3" author="$4" created="${5:-$(date -u +%FT%TZ)}" body
  body=$(jq -rn --arg sha "$sha" --arg st "$st" --argjson f "$findings" \
    '"<!-- codex-pull-request-review-summary -->\n<!-- codex-review-state:v1 " + ({code_review:{commit_sha:$sha,has_any_findings:$f,has_unresolved_findings:$f,status:$st}} | tojson) + " -->"')
  jq -cn --arg a "$author" --arg b "$body" --arg c "$created" '{id:2,author:$a,authorIsBot:true,body:$b,createdAt:$c}'
}
set_rw_policy "$RW_POL"; : > "$SF/logs/factory.jsonl"

# 1. completed state line for the current head: parks at once, exit 5.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" STUB_PR_COMMENTS_JSON="[$(codex_comment abc123 completed false 'chatgpt-codex-connector[bot]')]" run)
ok "DEV-619 (1) completed for the current head: parks at once, exit 5" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\"' '$CH' >/dev/null && grep -q 'awaiting approval' '$T/out'"
ok "DEV-619 (1) PR comment carries no did not review head text" "! grep -q 'did not review head' '$STUB_LOG'"
ok "DEV-619 (1) log names the completed comment" "grep -q 'chatgpt-codex-connector\\[bot\\] reported its review complete on head abc123 with no review submitted' '$SF/logs/factory.jsonl'"

# 2. completed state line for an older head: still waits, exit 7.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" STUB_PR_COMMENTS_JSON="[$(codex_comment old456 completed false 'chatgpt-codex-connector[bot]')]" run)
ok "DEV-619 (2) completed for an older head: still waits, exit 7" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\" and (.reviewWaitUntil != null)' '$CH' >/dev/null"

# 3. running for the current head: still waits, exit 7.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" STUB_PR_COMMENTS_JSON="[$(codex_comment abc123 running false 'chatgpt-codex-connector[bot]')]" run)
ok "DEV-619 (3) status running for the current head: still waits, exit 7" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\"' '$CH' >/dev/null"

# 4. a byte for byte copy of a completed comment by another account: still waits, exit 7.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" STUB_PR_COMMENTS_JSON="[$(codex_comment abc123 completed false 'someone-else')]" run)
ok "DEV-619 (4) same comment authored by another account: still waits, exit 7" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\"' '$CH' >/dev/null"

# 5. a state line whose JSON is broken: still waits, exit 7.
set_rw_claim "$RW_CLAIM"
BROKEN_BODY=$(printf '%s\n%s' '<!-- codex-pull-request-review-summary -->' '<!-- codex-review-state:v1 {"code_review":{"status":"completed","commit_sha":"abc123" -->')
BROKEN_COMMENT=$(jq -cn --arg b "$BROKEN_BODY" '{id:2,author:"chatgpt-codex-connector[bot]",authorIsBot:true,body:$b,createdAt:"2026-01-01T00:00:00Z"}')
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" STUB_PR_COMMENTS_JSON="[$BROKEN_COMMENT]" run)
ok "DEV-619 (5) broken JSON in the state line: still waits, exit 7" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\"' '$CH' >/dev/null"

# 6. a usage limit answer created after a recent head push: stops the wait early, exit 5, parks, log names the usage limit.
PUSH_RECENT=$(jq -rn 'now - 120 | strftime("%Y-%m-%dT%H:%M:%SZ")')
COMMENT_LATER=$(jq -rn 'now - 60 | strftime("%Y-%m-%dT%H:%M:%SZ")')
set_rw_claim "$RW_CLAIM"
USAGE_AFTER=$(jq -cn --arg a 'chatgpt-codex-connector[bot]' --arg b 'You have reached your Codex usage limits for code reviews. Please try again later.' --arg c "$COMMENT_LATER" '{id:3,author:$a,authorIsBot:true,body:$b,createdAt:$c}')
: > "$SF/logs/factory.jsonl"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$PUSH_RECENT" STUB_PR_COMMENTS_JSON="[$USAGE_AFTER]" run)
ok "DEV-619 (6) usage limit answer after a recent head push: stops waiting early, parks, exit 5" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\"' '$CH' >/dev/null && ! grep -q 'did not review head' '$STUB_LOG' && ! grep -q 'Review wait timed out' '$STUB_LOG'"
ok "DEV-619 (6) the log names the usage limit and the bot" "grep -q 'stopped waiting for chatgpt-codex-connector\\[bot\\]: it reported its usage limit reached after head abc123 was pushed' '$SF/logs/factory.jsonl'"

# 7. the same usage limit answer created before the head push time: still waits, exit 7.
set_rw_claim "$RW_CLAIM"
USAGE_BEFORE=$(jq -cn --arg a 'chatgpt-codex-connector[bot]' --arg b 'You have reached your Codex usage limits for code reviews. Please try again later.' --arg c '2020-01-01T00:00:00Z' '{id:4,author:$a,authorIsBot:true,body:$b,createdAt:$c}')
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" STUB_PR_COMMENTS_JSON="[$USAGE_BEFORE]" run)
ok "DEV-619 (7) usage limit answer before the head push: still waits, exit 7" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\"' '$CH' >/dev/null"

# 8. a completed review with findings plus an open thread: exit 2 needs human, not parked, wait fields cleared.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$(date -u +%FT%TZ)" STUB_UNRESOLVED_THREADS=1 STUB_PR_COMMENTS_JSON="[$(codex_comment abc123 completed true 'chatgpt-codex-connector[bot]')]" run)
ok "DEV-619 (8) completed with findings and an open thread: exit 2 needs human, not parked, wait fields cleared" "[ $rc = 2 ] && grep -q 'unresolved review threads: 1' '$T/out' && jq -e '.stage==\"ci-wait\" and (.reviewWaitUntil==null)' '$CH' >/dev/null && ! grep -q 'awaiting-merge-approval' '$STUB_LOG'"

# 9. a non qualifying comment (older head) past the deadline: parks on timeout and names the bot as today.
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="2020-01-01T00:00:00Z" STUB_PR_COMMENTS_JSON="[$(codex_comment old456 completed false 'chatgpt-codex-connector[bot]')]" run)
ok "DEV-619 (9) non qualifying comment past the deadline: parks on timeout, exit 5" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\" and (.reviewWaitUntil==null)' '$CH' >/dev/null"
ok "DEV-619 (9) timeout PR comment names the bot, head and limit" "grep -q 'chatgpt-codex-connector\\[bot\\] did not review head abc123 within 20 minutes' '$STUB_LOG'"

# 10. a failed comments read during the review wait leaves the bot missing: still waits, exit 7, names the read error.
set_rw_claim "$RW_CLAIM"
: > "$SF/logs/factory.jsonl"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$PUSH_RECENT" STUB_COMMENTS_FAIL_ON=2 STUB_PR_COMMENTS_JSON="[$(codex_comment abc123 completed false 'chatgpt-codex-connector[bot]')]" run)
ok "DEV-619 (10) failed comments read during the wait: still waits, exit 7, reviewWaitUntil recorded" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\" and (.reviewWaitUntil != null)' '$CH' >/dev/null"
ok "DEV-619 (10) the comments read error is named and the completed comment is not used" "grep -q 'could not read comments for head abc123 within 20 minutes: stub comments api failure' '$SF/logs/factory.jsonl' && ! grep -q 'reported its review complete' '$SF/logs/factory.jsonl' && ! grep -q 'awaiting-merge-approval' '$STUB_LOG'"

# 11. an unreadable head push time disables the usage-limit rule even with a recent bot usage-limit answer: still waits, exit 7.
set_rw_claim "$RW_CLAIM"
: > "$SF/logs/factory.jsonl"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED_FAIL=1 STUB_PR_COMMENTS_JSON="[$USAGE_AFTER]" run)
ok "DEV-619 (11) unreadable head push time with a usage limit answer: still waits, exit 7" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\" and (.reviewWaitUntil != null)' '$CH' >/dev/null"
ok "DEV-619 (11) the push time read error is named and the usage limit rule did not apply" "grep -q 'could not read head push time for head abc123 within 20 minutes: stub activity api failure' '$SF/logs/factory.jsonl' && ! grep -q 'stopped waiting for' '$SF/logs/factory.jsonl' && ! grep -q 'awaiting-merge-approval' '$STUB_LOG'"

# 12. a later comment with a state line for another commit does not hide an earlier completed comment for the head.
CODEX_BOT='chatgpt-codex-connector[bot]'
LATER_OTHER=$(codex_comment old456 completed false "$CODEX_BOT" "$COMMENT_LATER")
COMPLETED_HEAD=$(codex_comment abc123 completed false "$CODEX_BOT" "$COMMENT_LATER")
set_rw_claim "$RW_CLAIM"
: > "$SF/logs/factory.jsonl"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$PUSH_RECENT" STUB_PR_COMMENTS_JSON="[$COMPLETED_HEAD,$LATER_OTHER]" run)
ok "DEV-619 (12) a later state line for another commit does not hide a completed comment: parks, exit 5" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\"' '$CH' >/dev/null && grep -q 'reported its review complete' '$SF/logs/factory.jsonl'"

# 13. within one comment the last state line wins: a completed line followed by running still waits, exit 7.
MULTI_BODY=$(printf '%s\n%s\n%s' '<!-- codex-pull-request-review-summary -->' '<!-- codex-review-state:v1 {"code_review":{"commit_sha":"abc123","status":"completed"}} -->' '<!-- codex-review-state:v1 {"code_review":{"commit_sha":"abc123","status":"running"}} -->')
MULTI_COMMENT=$(jq -cn --arg a "$CODEX_BOT" --arg b "$MULTI_BODY" --arg c "$COMMENT_LATER" '{id:5,author:$a,authorIsBot:true,body:$b,createdAt:$c}')
set_rw_claim "$RW_CLAIM"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$PUSH_RECENT" STUB_PR_COMMENTS_JSON="[$MULTI_COMMENT]" run)
ok "DEV-619 (13) last state line wins within one comment: completed then running still waits, exit 7" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\"' '$CH' >/dev/null"

# 14. a bot comment that only discusses usage limits in the code is not the usage-limit answer: still waits, exit 7.
USAGE_DISCUSSION=$(jq -cn --arg a "$CODEX_BOT" --arg b 'This change handles usage limit responses and adds tests for usage limits in the code.' --arg c "$COMMENT_LATER" '{id:6,author:$a,authorIsBot:true,body:$b,createdAt:$c}')
set_rw_claim "$RW_CLAIM"
: > "$SF/logs/factory.jsonl"
rc=$(STUB_CHECKS_JSON="$CLAUDE_CHECKS" STUB_REVIEWS_JSON='[]' STUB_HEAD_PUSHED="$PUSH_RECENT" STUB_PR_COMMENTS_JSON="[$USAGE_DISCUSSION]" run)
ok "DEV-619 (14) a comment only mentioning usage limits in the code does not stop the wait: exit 7" "[ $rc = 7 ] && jq -e '.stage==\"ci-wait\"' '$CH' >/dev/null && ! grep -q 'stopped waiting for' '$SF/logs/factory.jsonl'"

set_rw_policy 'del(.merge.reviewWait) | .merge.allowBotMerge=true | .merge.mode="onApproval"'; set_rw_claim "$RW_CLAIM"

# Approval fingerprint cases: park a fresh claim, approve, then re-run with the stub diff, compare diff and head changed or failing.
ST="$SF/state/claims/test-app/ENG-1/state.json"
park() { echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$ST"; unset STUB_APPROVED; rm -f "$STUB_HEAD_FILE"; : > "$SF/logs/factory.jsonl"; rc=$(STUB_DIFF='' STUB_COMPARE="${1:-}" run); }
park
ok "park records awaitingDiffSha and awaitingPatchId" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\" and (.awaitingDiffSha|length)==16 and (.awaitingPatchId|length)>0' '$ST' >/dev/null"
ok "park records awaitingPatchShape" "jq -e '(.awaitingPatchShape|length)==16' '$ST' >/dev/null"
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_COMPARE=same STUB_UPDATE_HEAD=def456 run)
ok "case A: base-only update with a new head and changed diff keeps review and approval and merges" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ]"
ok "case A: review comment carried over to the new head via matching patch id" "grep -q 'factory-review:v1 head=def456' '$STUB_LOG' && grep -q 'same patch id' '$STUB_LOG' && ! grep -q 'the PR diff is unchanged' '$STUB_LOG'"
ok "case A: log says approval kept: only base moved" "grep -q 'approval kept: only base moved' '$SF/logs/factory.jsonl'"
ok "case A: kept approval does not add awaiting-merge-approval or remove merge-approved" "! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG'"
park
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_COMPARE=same STUB_COMPARE_NEW=changed STUB_UPDATE_HEAD=def456 run)
ok "case A: new head with a different patch id is not carried over (needs human, no merge)" "[ $rc = 2 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'no factory review comment' '$T/out'"
park
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_COMPARE=changed run)
newpid=$(printf 'diff --git a c\n' | git patch-id --verbatim | cut -d' ' -f1)
ok "case B: real code change voids approval, exit 5, no merge" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && jq -e --arg p \"$newpid\" '.stage==\"awaiting-approval\" and .awaitingPatchId==\$p' '$ST' >/dev/null"
ok "case B: voided approval adds awaiting-merge-approval alongside removing merge-approved" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
ok "case B: void comment and log name the reason (patch id differs)" "grep -q 'reason: patch id differs' '$STUB_LOG' && grep -q 'approval voided: PR diff changed (patch id differs)' '$SF/logs/factory.jsonl'"
# Case V: a failed label swap on the approval-void path must not refresh the approval baseline while merge-approved
# remains on the PR, or the next approvals sweep could merge code the owner never approved.
park shift-a
export STUB_APPROVED=1
OLD_DIFF=$(jq -r '.awaitingDiffSha' "$ST"); OLD_HEAD=$(jq -r '.awaitingHead' "$ST")
OLD_PID=$(jq -r '.awaitingPatchId' "$ST"); OLD_SHAPE=$(jq -r '.awaitingPatchShape' "$ST")
rc=$(GH_TRY_FAST=1 STUB_LABEL_SWAP_FAIL=1 STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_REVIEW_DIFF=changed STUB_OLD_HEAD=abc123 STUB_COMPARE=changed STUB_COMPARE_OLD=shift-a STUB_UPDATE_HEAD=def456 run)
ok "case V: failed merge-approved swap exits 6 as an API error and does not merge" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'could not clear merge-approved on PR 5' '$T/out'"
ok "case V: the approval baseline is not refreshed while merge-approved is still present" "jq -e --arg d '$OLD_DIFF' --arg h '$OLD_HEAD' --arg p '$OLD_PID' --arg s '$OLD_SHAPE' '.awaitingDiffSha==\$d and .awaitingHead==\$h and .awaitingPatchId==\$p and .awaitingPatchShape==\$s' '$ST' >/dev/null"
ok "case V: no approval-void comment or log is posted when the swap failed" "! grep -q 'earlier approval is void' '$STUB_LOG' && ! grep -q 'approval voided' '$SF/logs/factory.jsonl'"
ok "case V: merge-approved is still on the PR and awaiting-merge-approval was not added" "'$SF/bin/approval.sh' ENG-1 5 | grep -q 'label merge-approved' && ! grep -qx awaiting-merge-approval '$STUB_LABEL_ADDED'"
# Case V2: a swap command that exits 0 without actually removing merge-approved is caught by re-reading the labels.
park shift-a
export STUB_APPROVED=1
rc=$(GH_TRY_FAST=1 STUB_LABEL_SWAP_FAIL=silent STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_REVIEW_DIFF=changed STUB_OLD_HEAD=abc123 STUB_COMPARE=changed STUB_COMPARE_OLD=shift-a STUB_UPDATE_HEAD=def456 run)
ok "case V2: a silent swap failure is caught by the label re-read, exit 6, no merge, baseline kept" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'could not clear merge-approved on PR 5' '$T/out' && jq -e --arg d '$OLD_DIFF' --arg h '$OLD_HEAD' '.awaitingDiffSha==\$d and .awaitingHead==\$h' '$ST' >/dev/null"
park
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=same STUB_COMPARE_NEW=fail STUB_UPDATE_HEAD=def456 run)
ok "case C: transient compare failure keeps approval, exit 6, no merge" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q 'approval voided' '$T/out' && jq -e '.stage!=\"awaiting-approval\"' '$ST' >/dev/null && grep -q 'could not read the compare diff' '$T/out'"
ok "case C: transient compare failure does not add awaiting-merge-approval" "! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
park
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_COMPARE=empty run)
ok "case C: empty compare diff, approval voided, exit 5, no merge" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && jq -e '.stage==\"awaiting-approval\"' '$ST' >/dev/null"
ok "case C: empty compare diff void adds awaiting-merge-approval alongside removing merge-approved" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
park
export STUB_APPROVED=1
jq 'del(.awaitingPatchId)' "$ST" > "$T/p" && mv "$T/p" "$ST"
rc=$(STUB_DIFF=changed STUB_COMPARE=same run)
ok "case C: pre-change claim with no patch id, approval voided, exit 5, no merge" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && jq -e '.stage==\"awaiting-approval\"' '$ST' >/dev/null"
ok "case C: pre-change claim void adds awaiting-merge-approval alongside removing merge-approved" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
# Old review head unreachable: compare of the old head fails, so the review is stale (needs human), not an API error retry.
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$ST"
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_APPROVED=1 STUB_DIFF=changed STUB_REVIEW_HEAD=abc123 STUB_COMPARE=same STUB_COMPARE_OLD=fail run)
ok "case D: unreachable old review head is treated as a stale review (exit 2, not exit 6)" "[ $rc = 2 ] && ! grep -q 'api error' '$T/out' && grep -q 'no factory review comment' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
# Patch id collision: identical hunk text at a different line range has the same patch id but a different shape.
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$ST"
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_APPROVED=1 STUB_DIFF=changed STUB_REVIEW_HEAD=abc123 STUB_UPDATE_HEAD=def456 STUB_COMPARE_OLD=collide-a STUB_COMPARE_NEW=collide-b run)
ok "case E: same patch id at a different hunk location does not carry a review over (exit 2, no merge)" "[ $rc = 2 ] && ! grep -q 'factory-review:v1 head=def456' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ] && grep -q 'no factory review comment' '$T/out'"
# Same collision on the approval re-check: new head already has a fresh factory review, but the owner approval was for the old hunk location.
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$ST"
unset STUB_APPROVED; rm -f "$STUB_HEAD_FILE"; : > "$SF/logs/factory.jsonl"
rc=$(STUB_DIFF='' STUB_COMPARE=collide-a run)
ok "park records the patch shape for collide-a" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\" and (.awaitingPatchShape|length)==16' '$ST' >/dev/null"
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_COMPARE=collide-b STUB_COMPARE_OLD=collide-a run)
ok "case E: same patch id at a different hunk location voids owner approval (exit 5, no merge)" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && jq -e '.stage==\"awaiting-approval\"' '$ST' >/dev/null && grep -q 'approval voided' '$T/out'"
ok "case E: voided approval adds awaiting-merge-approval alongside removing merge-approved" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
ok "case E: approval void comment names the reason (base did not touch f.py)" "grep -q 'reason: base did not touch f.py' '$STUB_LOG' && grep -q 'approval voided: PR diff changed (base did not touch f.py)' '$SF/logs/factory.jsonl'"
# Base-only move that renumbers the PR's own hunk: line ranges shift but file path, hunk count and context stay the same.
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$ST"
unset STUB_APPROVED; rm -f "$STUB_HEAD_FILE"; : > "$SF/logs/factory.jsonl"
rc=$(STUB_DIFF='' STUB_COMPARE=shift-a run)
ok "park records the patch shape for shift-a" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\" and (.awaitingPatchShape|length)==16' '$ST' >/dev/null"
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_COMPARE=shift-a STUB_COMPARE_NEW=shift-b STUB_UPDATE_HEAD=def456 STUB_BASE_FILES=f.py STUB_BASE_DIFF=insert-before run)
ok "case F: shifted hunk line ranges with same path, count and context keep review and approval and merge" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && grep -q 'same patch id' '$STUB_LOG' && grep -q 'approval kept: only base moved' '$SF/logs/factory.jsonl'"
ok "case F: kept approval does not add awaiting-merge-approval or remove merge-approved" "! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG'"
# Case G: genuine base-only move confirmed by the base branch's own history: the base changed f.py, explaining the hunk shift.
park shift-a
ok "case G: park records the approved head as awaitingHead" "[ $rc = 5 ] && jq -e '.awaitingHead==\"abc123\"' '$ST' >/dev/null"
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_COMPARE=shift-a STUB_COMPARE_NEW=shift-b STUB_UPDATE_HEAD=def456 STUB_BASE_FILES=f.py STUB_BASE_DIFF=insert-before run)
ok "case G: genuine base-only move with base touching the shifted file keeps approval and merges" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && grep -q 'approval kept: only base moved' '$SF/logs/factory.jsonl'"
ok "case G: kept approval does not add awaiting-merge-approval or remove merge-approved" "! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG'"
ok "case G: base-window check read both merge-bases, the base's changed files and the base's own diff" "grep -q 'compare/main...abc123 --jq .merge_base_commit.sha' '$STUB_LOG' && grep -q 'compare/main...def456 --jq .merge_base_commit.sha' '$STUB_LOG' && grep -q 'compare/oldmb...newmb --jq .files' '$STUB_LOG' && grep -q 'compare/oldmb...newmb' '$STUB_LOG' && grep -q 'vnd.github.v3.diff' '$STUB_LOG'"
# Case H: adversarial relocation: same hunk content and context moved to another line, merge-bases differ, but the base did not touch f.py.
park shift-a
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=shift-b STUB_COMPARE_OLD=shift-a run)
ok "case H: relocated hunk in a file the base did not change voids approval (exit 5, no merge)" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && grep -q 'approval voided' '$T/out' && jq -e '.stage==\"awaiting-approval\"' '$ST' >/dev/null"
ok "case H: voided approval adds awaiting-merge-approval alongside removing merge-approved" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
ok "case H: base-window check queried base changed files and found no f.py" "grep -q 'compare/oldmb...newmb --jq .files' '$STUB_LOG' && ! grep -q 'approval kept' '$SF/logs/factory.jsonl'"
# Case I: OLD_MB equals NEW_MB: no base movement, so exact unnormalized hunk headers must match even when patch id and shape do.
park shift-a
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=shift-b STUB_COMPARE_OLD=shift-a STUB_OLD_MB=same STUB_NEW_MB=same STUB_BASE_FILES=f.py run)
ok "case I: same merge-base with shifted hunks voids approval (exit 5, no merge)" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && jq -e '.stage==\"awaiting-approval\"' '$ST' >/dev/null"
ok "case I: same merge-base shifted hunk void adds awaiting-merge-approval alongside removing merge-approved" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
ok "case I: same merge-base does not consult the base changed-file list" "! grep -q -- '--jq .files' '$STUB_LOG'"
park shift-a
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=changed STUB_COMPARE_OLD=shift-a STUB_OLD_MB=same STUB_NEW_MB=same run)
ok "case I: same merge-base with an unrelated diff change voids approval (exit 5, no merge)" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && grep -q 'approval voided' '$T/out'"
ok "case I: same merge-base unrelated diff void adds awaiting-merge-approval alongside removing merge-approved" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
# Case J: API error fetching a merge-base is unknown: exit 6, keep approval, neither void nor merge.
park shift-a
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=shift-b STUB_COMPARE_OLD=shift-a STUB_MB_FAIL=1 run)
ok "case J: merge-base API error on the approval re-check keeps approval, exit 6, no merge" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q 'approval voided' '$T/out' && jq -e '.stage!=\"awaiting-approval\"' '$ST' >/dev/null && grep -q 'could not read the compare diff' '$T/out'"
park shift-a
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_COMPARE=shift-a STUB_COMPARE_NEW=shift-b STUB_UPDATE_HEAD=def456 STUB_BASE_FILES=f.py STUB_MB_FAIL=1 run)
ok "case J: merge-base API error during review carry-over exits 6, no void, no merge" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q 'approval voided' '$T/out' && grep -q 'api error' '$T/out'"
# Case K: API error fetching the base's changed-file list is unknown: exit 6, keep approval, neither void nor merge.
park shift-a
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=shift-b STUB_COMPARE_OLD=shift-a STUB_BASE_FILES_FAIL=1 run)
ok "case K: base changed-file list API error keeps approval, exit 6, no merge" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q 'approval voided' '$T/out' && jq -e '.stage!=\"awaiting-approval\"' '$ST' >/dev/null && grep -q 'could not read the compare diff' '$T/out'"
# Case O: a permanent forge refusal (on GitLab, an unrelated collapsed/too-large/binary file, or a compare timeout) on
# the base-window's own old_mb...new_mb comparison will never read differently later: it voids the approval (exit 5),
# the same as a permanent refusal on the new head's own compare, instead of retrying forever (exit 6) like a real API error.
park shift-a
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=shift-b STUB_COMPARE_OLD=shift-a STUB_BASE_FILES=f.py STUB_BASE_DIFF_REFUSED=1 run)
ok "case O: permanent refusal of the base-window comparison voids approval, exit 5, no merge" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && jq -e '.stage==\"awaiting-approval\"' '$ST' >/dev/null"
ok "case O: voided approval adds awaiting-merge-approval alongside removing merge-approved" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
park shift-a
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_COMPARE=shift-a STUB_COMPARE_NEW=shift-b STUB_UPDATE_HEAD=def456 STUB_BASE_FILES=f.py STUB_BASE_DIFF_REFUSED=1 run)
ok "case O: permanent refusal of the base-window comparison during review carry-over does not retry forever (exit 2, no merge, no wrongly-kept review)" "[ $rc = 2 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'api error' '$T/out' && grep -q 'no factory review comment' '$T/out'"
# Case L: the owner-approved head itself is unreachable (force-push or rebase) on the approval re-check: that can never be
# read, so it must void the approval (exit 5) and ask again, the same as the review path's case D, not retry forever.
park shift-a
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=shift-b STUB_COMPARE_OLD=fail run)
ok "case L: unreachable approved head on the approval re-check voids approval (exit 5), not a retry" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && grep -q 'approval voided' '$T/out' && jq -e '.stage==\"awaiting-approval\"' '$ST' >/dev/null"
ok "case L: voided approval adds awaiting-merge-approval alongside removing merge-approved" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
# Case M: reviewer reproduction: the base only appends an unrelated comment line to f.py (so f.py is in the base's
# changed-file list), while the PR's own hunk moved from line 1 to line 50 for an unrelated reason. File membership alone
# must not carry the approval: the base's own edit positions do not shift line 1 to line 50, so the approval is void.
park shift-a
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=shift-b STUB_COMPARE_OLD=shift-a STUB_BASE_FILES=f.py STUB_BASE_DIFF=append-end run)
ok "case M: reviewer reproduction (base only touches an unrelated line elsewhere in the file) voids approval (exit 5, no merge)" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && grep -q 'approval voided' '$T/out' && jq -e '.stage==\"awaiting-approval\"' '$ST' >/dev/null"
ok "case M: voided approval adds awaiting-merge-approval alongside removing merge-approved" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
ok "case M: base-window check fetched the base's own diff for oldmb...newmb" "grep -q 'compare/oldmb...newmb' '$STUB_LOG' && grep -q 'vnd.github.v3.diff' '$STUB_LOG'"
# Case P: the base inserts a repeated 16-line block before the approved hunk, then a later PR edit targets the
# inserted block at the original coordinates. The raw hunk headers, patch id and shape are identical, but the
# approved hunk now belongs at line 21 (5 + 16), so the remapped position must void the approval.
park repeat-edit
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=repeat-edit STUB_COMPARE_OLD=repeat-edit STUB_BASE_FILES=f.py STUB_BASE_DIFF=insert-repeat-before run)
ok "case P: repeated inserted block at original coordinates voids approval despite identical hunk headers, patch id and shape (exit 5, no merge)" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && grep -q 'approval voided' '$T/out' && jq -e '.stage==\"awaiting-approval\"' '$ST' >/dev/null"
ok "case P: voided approval adds awaiting-merge-approval alongside removing merge-approved" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
ok "case P: approval void comment and log name the reason (hunk position not explained in f.py)" "grep -q 'reason: hunk position not explained in f.py' '$STUB_LOG' && grep -q 'approval voided: PR diff changed (hunk position not explained in f.py)' '$SF/logs/factory.jsonl'"
ok "case P: base-window check consulted base files and own diff, and did not keep approval" "grep -q 'compare/oldmb...newmb --jq .files' '$STUB_LOG' && grep -q 'compare/oldmb...newmb' '$STUB_LOG' && ! grep -q 'approval kept' '$SF/logs/factory.jsonl'"
# Case N: base diff fetch failure or parse failure is unknown (API error): exit 6, keep approval, neither void nor merge.
park shift-a
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(GH_TRY_FAST=1 STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=shift-b STUB_COMPARE_OLD=shift-a STUB_BASE_FILES=f.py STUB_BASE_DIFF_FAIL=1 run)
ok "case N: base diff API error keeps approval, exit 6, no merge" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q 'approval voided' '$T/out' && jq -e '.stage!=\"awaiting-approval\"' '$ST' >/dev/null && grep -q 'could not read the compare diff' '$T/out'"
park shift-a
export STUB_APPROVED=1
echo def456 > "$STUB_HEAD_FILE"
rc=$(GH_TRY_FAST=1 STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_OLD_HEAD=abc123 STUB_COMPARE=shift-b STUB_COMPARE_OLD=shift-a STUB_BASE_FILES=f.py STUB_BASE_DIFF=malformed run)
ok "case N: unparseable base diff keeps approval, exit 6, no merge" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q 'approval voided' '$T/out' && jq -e '.stage!=\"awaiting-approval\"' '$ST' >/dev/null && grep -q 'could not read the compare diff' '$T/out'"
# Case Q: PR 74 reproduction end to end. The base only rewrote a README line above the PR hunk, changing the section
# context text in the @@ header; the PR's own patch id, hunk body, path and line range stayed identical. Both the
# carried review and the owner's approval must be kept and the PR must merge.
park pr74-old
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_COMPARE=pr74-old STUB_COMPARE_NEW=pr74-new STUB_UPDATE_HEAD=def456 STUB_BASE_FILES=README.md run)
ok "case Q: PR 74 reproduction keeps review and approval when only hunk section context changed and merges" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && grep -q 'same patch id' '$STUB_LOG' && grep -q 'approval kept: only base moved' '$SF/logs/factory.jsonl'"
ok "case Q: kept approval does not add awaiting-merge-approval or remove merge-approved" "! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG'"
# Case R: PR 74 reproduction for the base window: the PR hunk starts in the trailing context of a base hunk and moved by
# exactly the base hunk's net insertion. The review and approval must be kept and the PR must merge.
park ctx-shift-a
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_COMPARE=ctx-shift-a STUB_COMPARE_NEW=ctx-shift-b STUB_UPDATE_HEAD=def456 STUB_BASE_FILES=f.py STUB_BASE_DIFF=trailing-context-insert run)
ok "case R: base hunk trailing context covering the PR hunk start with an exact net shift keeps review and approval and merges" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && grep -q 'same patch id' '$STUB_LOG' && grep -q 'approval kept: only base moved' '$SF/logs/factory.jsonl'"
ok "case R: kept approval does not add awaiting-merge-approval or remove merge-approved" "! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG'"
# Case S: a hand-resolved conflict that changes the PR's own code (a new patch id on the new head) still voids the
# old owner approval even when the new head has its own fresh APPROVED review, and names the reason.
park shift-a
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_REVIEW_DIFF=changed STUB_OLD_HEAD=abc123 STUB_COMPARE=changed STUB_COMPARE_OLD=shift-a STUB_UPDATE_HEAD=def456 run)
ok "case S: hand-resolved conflict changing the PR's own code voids approval (exit 5, no merge) and names the reason" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && grep -q 'reason: patch id differs' '$STUB_LOG' && grep -q 'approval voided: PR diff changed (patch id differs)' '$SF/logs/factory.jsonl'"
# Case T: the same hand-resolved conflict with no fresh review also stops the carried review (exit 2, no merge).
park shift-a
export STUB_APPROVED=1
rc=$(STUB_DIFF=changed STUB_REVIEW_HEAD=abc123 STUB_OLD_HEAD=abc123 STUB_COMPARE=changed STUB_COMPARE_OLD=shift-a STUB_UPDATE_HEAD=def456 run)
ok "case T: hand-resolved conflict changing the PR's own code voids the carried review (exit 2, no merge)" "[ $rc = 2 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'no factory review comment' '$T/out' && grep -q 'patch id differs' '$T/out' && ! grep -q 'factory-review:v1 head=def456' '$STUB_LOG'"
# Case U: a transient failure fetching the base-window comparison during the approval re-check is unknown: exit 6,
# approval kept, no label change, no merge. The fresh review on the new head passes first so the approval path is reached.
park shift-a
export STUB_APPROVED=1
rc=$(GH_TRY_FAST=1 STUB_DIFF=changed STUB_REVIEW_HEAD=def456 STUB_REVIEW_DIFF=changed STUB_UPDATE_HEAD=def456 STUB_COMPARE=shift-a STUB_COMPARE_NEW=shift-b STUB_BASE_FILES=f.py STUB_BASE_DIFF_FAIL=1 run)
ok "case U: transient base-window compare failure during the approval re-check keeps approval, exit 6, no merge" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q 'approval voided' '$T/out' && jq -e '.stage!=\"awaiting-approval\"' '$ST' >/dev/null && grep -q 'approval kept, not merging' '$T/out'"
unset STUB_APPROVED

echo "--- DEV-605: preMergeStatus requires a passing commit status on the exact merged head"
pms_pol() {
  set_repo_pol '.merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | .repositories["Test App"].preMergeStatus="tests macOS" | del(.repositories["Test App"].preMergeStatusLabel, .repositories["Test App"].preMergeStatusWaitMinutes)'
}
# No preMergeStatus in the policy: the gate is off, no status is read and no label is touched.
set_repo_pol '.merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | del(.repositories["Test App"].preMergeStatus, .repositories["Test App"].preMergeStatusLabel, .repositories["Test App"].preMergeStatusWaitMinutes)'
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 run)
ok "no preMergeStatus: reaches DRY_MERGE with no status read and no ci: macos label" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && ! grep -q '/commits/.*/status' '$STUB_LOG' && ! grep -q 'ci: macos' '$STUB_LOG'"

# Without preMergeStatus an unstable merge state still fails immediately, exactly as before the gate existed.
rm -f "$T/mergeable-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGEABLE=unstable STUB_MERGEABLE_COUNTER="$T/mergeable-count" run)
ok "no preMergeStatus: unstable fails immediately without retry, exit 2, no merge" "[ $rc = 2 ] && grep -q 'not clean: unstable' '$T/out' && [ \"\$(cat '$T/mergeable-count')\" = 2 ] && ! grep -q 'DRY_MERGE' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"

pms_pol

# Missing status, label added, then the requested run passes: proceeds to merge without requesting a second run.
rm -f "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MACOS_NONE_READS=1 STUB_MACOS_COUNTER="$T/macos-count" run)
ok "missing macOS status: label added once, then the run passes and reaches DRY_MERGE" "[ $rc = 0 ] && grep -q 'preMergeStatus tests macOS: requested run on abc123' '$T/out' && grep -q 'preMergeStatus tests macOS passed on abc123' '$T/out' && [ \"\$(grep -c -- '--add-label ci: macos' '$STUB_LOG')\" = 1 ] && grep -q 'DRY_MERGE' '$T/out'"
rm -f "$T/macos-count"

# Status already passing on the head: merge proceeds and no second macOS run is requested.
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success run)
ok "passing macOS status on the head: reaches DRY_MERGE and never adds the label" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && grep -q '/commits/abc123/status' '$STUB_LOG' && ! grep -q -- '--add-label ci: macos' '$STUB_LOG'"

# Missing status: remove an existing label and re-add it once, wait out the start grace period, exit 2.
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_LABELS_PRE='["ci: macos"]' run)
ok "missing macOS status: label removed and re-added once, wait times out, exit 2, no merge" "[ $rc = 2 ] && grep -q 'preMergeStatus tests macOS: no run reported within 5 minutes' '$T/out' && [ \"\$(grep -c -- '--remove-label ci: macos' '$STUB_LOG')\" = 1 ] && [ \"\$(grep -c -- '--add-label ci: macos' '$STUB_LOG')\" = 1 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'DRY_MERGE' '$T/out'"

# Failed status: exit 2 at once, message names the context, no merge and no new run.
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=failure run)
ok "failing macOS status: exit 2, message names tests macOS, no label and no merge" "[ $rc = 2 ] && grep -q 'preMergeStatus tests macOS failed on abc123' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && ! grep -q -- '--add-label ci: macos' '$STUB_LOG'"

# Cancelled run (reported as error) and GitHub's own error state: exit 2, no merge.
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=error run)
ok "error macOS status (cancelled run): exit 2, message names tests macOS, no merge" "[ $rc = 2 ] && grep -q 'preMergeStatus tests macOS failed on abc123' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'DRY_MERGE' '$T/out'"

# Outdated run: the status exists only for the old head sha while update-branch moved the head, so the merged commit
# has no status and the gate never merges it.
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_UPDATE_HEAD=def456 STUB_MACOS_STATUS=success STUB_MACOS_STATUS_SHA=abc123 run)
ok "outdated macOS status only on the old head: new head has none, exit 2, no merge" "[ $rc = 2 ] && grep -q 'preMergeStatus tests macOS: no run reported within 5 minutes on def456' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'DRY_MERGE' '$T/out'"

# A status that starts pending and passes a few reads later merges without requesting another run.
rm -f "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MACOS_PENDING_READS=2 STUB_MACOS_COUNTER="$T/macos-count" run)
ok "pending then passing status across reads: reaches DRY_MERGE without adding the label" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && grep -q 'preMergeStatus tests macOS passed on abc123' '$T/out' && ! grep -q -- '--add-label ci: macos' '$STUB_LOG'"

# The wait is configurable (preMergeStatusWaitMinutes, default 180) and a status stuck pending is restarted once after
# half the wait by removing and re-adding the label, because a run whose report job failed to post leaves it pending.
set_repo_pol '.repositories["Test App"].preMergeStatusWaitMinutes=1'
rm -f "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_LABELS_PRE='["ci: macos"]' STUB_MACOS_STATUS=success STUB_MACOS_PENDING_READS=2 STUB_MACOS_COUNTER="$T/macos-count" run)
ok "stuck pending status is restarted once by relabeling and then passes to DRY_MERGE" "[ $rc = 0 ] && grep -q 'preMergeStatus tests macOS: status stayed pending, restarting run on abc123' '$T/out' && [ \"\$(grep -c -- '--remove-label ci: macos' '$STUB_LOG')\" = 1 ] && [ \"\$(grep -c -- '--add-label ci: macos' '$STUB_LOG')\" = 1 ] && grep -q 'preMergeStatus tests macOS passed on abc123' '$T/out' && grep -q 'DRY_MERGE' '$T/out'"

# A permanently pending status restarts only once and then times out at the configured total wait, never looping.
rm -f "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_LABELS_PRE='["ci: macos"]' STUB_MACOS_STATUS=pending STUB_MACOS_COUNTER="$T/macos-count" run)
ok "a permanently pending status restarts the run once, then times out at the configured wait, exit 2, no merge" "[ $rc = 2 ] && grep -q 'preMergeStatus tests macOS: status stayed pending, restarting run on abc123' '$T/out' && grep -q 'preMergeStatus tests macOS timed out after 1 minutes on abc123' '$T/out' && [ \"\$(grep -c -- '--remove-label ci: macos' '$STUB_LOG')\" = 1 ] && [ \"\$(grep -c -- '--add-label ci: macos' '$STUB_LOG')\" = 1 ] && ! grep -q 'DRY_MERGE' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
pms_pol
ok "preMergeStatus wait defaults to 180 minutes when unset" "[ \"\$(FACTORY_PROJECT='Test App' bash -c '. \"\$1/bin/lib.sh\"; pre_merge_status_wait_minutes' _ '$SF')\" = 180 ]"

# Head moves while waiting for the status: exit 6 (API error) so the next sweep starts over, never a merge.
rm -f "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=pending STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_MOVE_HEAD=def456 STUB_MACOS_MOVE_AFTER=2 run)
ok "head moving during the macOS wait: exit 6, names the move, no merge" "[ $rc = 6 ] && grep -q 'head moved from abc123 to def456 while waiting for tests macOS' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'DRY_MERGE' '$T/out' && jq -e '.stage!=\"awaiting-approval\"' '$ST' >/dev/null"
rm -f "$T/macos-count"
# A push after the status gate passed (status already pass, head moves before verify_common re-reads it with the same
# diff and a fresh review on the new head): exit 6, never merge the un-gated head.
rm -f "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_MOVE_HEAD=def456 STUB_MACOS_MOVE_AFTER=1 STUB_REVIEW_HEAD=def456 run)
ok "head moves after the macOS status passed: exit 6, names both heads, no merge" "[ $rc = 6 ] && grep -q \"head moved after preMergeStatus tests macOS passed on abc123 (now def456)\" '$T/out' && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'DRY_MERGE' '$T/out'"
rm -f "$T/macos-count"

# The real merge call is pinned to the gated and verified head with --match-head-commit.
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success run)
ok "merge call pins the GitHub squash merge to the gated head with --match-head-commit" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && grep -q -- 'gh pr merge 5 -R acme/test-app --squash --subject Test (#5) --body Authored by AI --match-head-commit abc123' '$STUB_LOG'"

# A refused merge call after the macOS gate on an unchanged head reports the refusal reason and ends as needs human.
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MERGE_RC=1 STUB_MERGE_OUT='Protected branch update failed: approvals required.' run)
ok "refused merge after the macOS gate reports its reason, keeps the gated pin and exits 2" "[ $rc = 2 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'preMergeStatus tests macOS already passed on abc123' '$T/out' && grep -q 'merge did not complete: open.* (merge call exit 1: Protected branch update failed: approvals required.)' '$T/out' && grep -qF 'pr merge 5 -R acme/test-app --squash --subject Test (#5) --body Authored by AI --match-head-commit abc123' '$STUB_LOG'"

echo "--- DEV-605 round 2: auto mode checks review before the macOS gate, locks refresh and release by owner"
# Auto mode previously skipped the pre-queue block and started the macOS run before verify_common checked the review.
set_repo_pol '.merge.allowBotMerge=true | .merge.mode="auto" | del(.merge.reviewWait) | .repositories["Test App"].preMergeStatus="tests macOS" | del(.repositories["Test App"].preMergeStatusLabel)'
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 STUB_VERDICT=CHANGES_REQUESTED GH_TRY_FAST=1 run)
ok "auto mode without an approved review stops before the gate: exit 2, no macOS label, no status read" "[ $rc = 2 ] && grep -q 'no factory review comment' '$T/out' && ! grep -q -- '--add-label ci: macos' '$STUB_LOG' && ! grep -q '/commits/abc123/status' '$STUB_LOG' && ! grep -q 'DRY_MERGE' '$T/out'"

# Auto mode with a passing macOS gate merges pinned to the gated verified head.
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success run)
ok "auto mode merge call pins the gated head with --match-head-commit" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && grep -q 'preMergeStatus tests macOS already passed on abc123' '$T/out' && grep -qF 'pr merge 5 -R acme/test-app --squash --subject Test (#5) --body Authored by AI --match-head-commit abc123' '$STUB_LOG'"

pms_pol
# Every merge lock owner name carries the process PID, so two merge.sh runs for the same ticket never share an owner.
cat > "$T/owner-pids.sh" <<'EOS'
#!/bin/bash
d="$HOME/.orca/software-factory/state/locks"
for f in "$d/pr-test-app-5/owner.json" "$d/merge-queue-test-app/owner.json" "$d/claim-test-app-ENG-1/owner.json"; do jq -r .owner "$f"; done > "$STUB_OWNER_FILE"
EOS
chmod +x "$T/owner-pids.sh"
rm -f "$T/owner-pids"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_ON_UPDATE_BRANCH="$T/owner-pids.sh" STUB_OWNER_FILE="$T/owner-pids" run)
ok "merge.sh lock owners include the process PID" "[ $rc = 0 ] && [ \"\$(wc -l < '$T/owner-pids' | tr -d ' ')\" = 3 ] && grep -Eq '^merge-ENG-1-pr5-[0-9]+$' '$T/owner-pids' && grep -Eq '^merge-ENG-1-[0-9]+$' '$T/owner-pids' && grep -Eq '^merge-ENG-1-claim-[0-9]+$' '$T/owner-pids' && [ \"\$(sed -E 's/.*-([0-9]+)$/\\1/' '$T/owner-pids' | sort -u | wc -l | tr -d ' ')\" = 1 ]"

rm -rf "$SF/state/locks/dev-605-refresh"
ok "lock acquire for refresh test" "'$SF/bin/lock.sh' acquire dev-605-refresh owner-one 60"
printf '{"owner":"owner-one","since":"2020-01-01T00:00:00Z"}\n' > "$SF/state/locks/dev-605-refresh/owner.json"
rc=0; "$SF/bin/lock.sh" refresh dev-605-refresh owner-two >/dev/null 2>&1 || rc=$?
ok "refresh by another owner is refused and leaves since untouched" "[ $rc = 1 ] && grep -q '2020-01-01T00:00:00Z' '$SF/state/locks/dev-605-refresh/owner.json' && jq -e '.owner==\"owner-one\"' '$SF/state/locks/dev-605-refresh/owner.json' >/dev/null"
rc=0; "$SF/bin/lock.sh" refresh dev-605-refresh owner-one >/dev/null 2>&1 || rc=$?
ok "refresh by the owner renews since so the lock does not turn stale" "[ $rc = 0 ] && ! grep -q '2020-01-01T00:00:00Z' '$SF/state/locks/dev-605-refresh/owner.json' && jq -e '.owner==\"owner-one\"' '$SF/state/locks/dev-605-refresh/owner.json' >/dev/null"
rc=0; "$SF/bin/lock.sh" acquire dev-605-refresh owner-two 60 >/dev/null 2>&1 || rc=$?
ok "a renewed lock rejects a second acquirer" "[ $rc = 1 ] && jq -e '.owner==\"owner-one\"' '$SF/state/locks/dev-605-refresh/owner.json' >/dev/null"
rc=0; "$SF/bin/lock.sh" release dev-605-refresh owner-two >/dev/null 2>&1 || rc=$?
ok "release by another owner leaves the lock in place" "[ $rc = 1 ] && [ -d '$SF/state/locks/dev-605-refresh' ]"
"$SF/bin/lock.sh" release dev-605-refresh owner-one
ok "release by the owner removes the lock" "[ ! -d '$SF/state/locks/dev-605-refresh' ]"

# An old merge process whose lock was taken over by a newer process with a different PID owner cannot refresh or release
# the new holder's lock.
old_owner="merge-ENG-1-claim-11111"; new_owner="merge-ENG-1-claim-22222"
rm -rf "$SF/state/locks/claim-test-app-ENG-1"
ok "old process acquires the claim lock" "'$SF/bin/lock.sh' acquire claim-test-app-ENG-1 '$old_owner' 60"
printf '{"owner":"%s","since":"2020-01-01T00:00:00Z"}\n' "$old_owner" > "$SF/state/locks/claim-test-app-ENG-1/owner.json"
rc=0; "$SF/bin/lock.sh" acquire claim-test-app-ENG-1 "$new_owner" 60 >/dev/null 2>&1 || rc=$?
ok "a second process takes over a stale claim lock with a new PID owner" "[ $rc = 0 ] && jq -e --arg o '$new_owner' '.owner==\$o' '$SF/state/locks/claim-test-app-ENG-1/owner.json' >/dev/null"
since_before=$(jq -r .since "$SF/state/locks/claim-test-app-ENG-1/owner.json")
rc=0; "$SF/bin/lock.sh" refresh claim-test-app-ENG-1 "$old_owner" >/dev/null 2>&1 || rc=$?
ok "the old process owner cannot refresh the new holder's claim lock" "[ $rc = 1 ] && jq -e --arg o '$new_owner' '.owner==\$o' '$SF/state/locks/claim-test-app-ENG-1/owner.json' >/dev/null && [ \"\$(jq -r .since '$SF/state/locks/claim-test-app-ENG-1/owner.json')\" = '$since_before' ]"
rc=0; "$SF/bin/lock.sh" release claim-test-app-ENG-1 "$old_owner" >/dev/null 2>&1 || rc=$?
ok "the old process owner cannot release the new holder's claim lock" "[ $rc = 1 ] && [ -d '$SF/state/locks/claim-test-app-ENG-1' ] && jq -e --arg o '$new_owner' '.owner==\$o' '$SF/state/locks/claim-test-app-ENG-1/owner.json' >/dev/null"
ok "the new holder can refresh and release its own claim lock" "'$SF/bin/lock.sh' refresh claim-test-app-ENG-1 '$new_owner' >/dev/null 2>&1 && '$SF/bin/lock.sh' release claim-test-app-ENG-1 '$new_owner' >/dev/null 2>&1 && [ ! -d '$SF/state/locks/claim-test-app-ENG-1' ]"

# A stale since on the merge-queue lock is renewed in the preMergeStatus wait loop before the next status read.
rm -f "$T/macos-count" "$T/lock-since"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MACOS_PENDING_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_AGE_LOCK_AT=1 STUB_MACOS_LOCK_SEEN="$T/lock-since" STUB_MACOS_LOCK_SEEN_AT=2 run)
ok "the merge-queue lock since is refreshed in the preMergeStatus wait loop" "[ $rc = 0 ] && [ -s '$T/lock-since' ] && ! grep -qx '2020-01-01T00:00:00Z' '$T/lock-since' && grep -q 'preMergeStatus tests macOS passed on abc123' '$T/out' && grep -q 'DRY_MERGE' '$T/out'"

# The per-ticket claim lock is renewed in the same wait rounds, so the watchdog cannot take the claim over at its hard cap.
rm -f "$T/macos-count" "$T/claim-lock-since"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MACOS_PENDING_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_AGE_CLAIM_LOCK_AT=1 STUB_MACOS_CLAIM_LOCK_SEEN="$T/claim-lock-since" STUB_MACOS_CLAIM_LOCK_SEEN_AT=2 run)
ok "the per-ticket claim lock since is refreshed in the preMergeStatus wait loop" "[ $rc = 0 ] && [ -s '$T/claim-lock-since' ] && ! grep -qx '2020-01-01T00:00:00Z' '$T/claim-lock-since' && grep -q 'preMergeStatus tests macOS passed on abc123' '$T/out' && grep -q 'DRY_MERGE' '$T/out'"

# A second run takes over the merge-queue lock mid-run: the first run stops with exit 6 and its cleanup does not delete the
# takeover owner's lock.
cat > "$T/takeover-merge-lock.sh" <<'EOS'
#!/bin/bash
lf="$HOME/.orca/software-factory/state/locks/merge-queue-test-app/owner.json"
[ -f "$lf" ] && jq '.owner="merge-ENG-1-pr5-99999"' "$lf" > "$lf.tmp" && mv "$lf.tmp" "$lf"
EOS
chmod +x "$T/takeover-merge-lock.sh"
rm -f "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_ON_UPDATE_BRANCH="$T/takeover-merge-lock.sh" run)
ok "a merge-queue lock taken over mid-run stops the first run (exit 6) instead of merging" "[ $rc = 6 ] && grep -q 'lost lock merge-queue' '$T/out' && ! grep -q 'DRY_MERGE' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
ok "cleanup leaves the takeover owner's merge-queue lock in place" "jq -e '.owner==\"merge-ENG-1-pr5-99999\"' '$SF/state/locks/merge-queue-test-app/owner.json' >/dev/null 2>&1"
"$SF/bin/lock.sh" release merge-queue merge-ENG-1-pr5-99999
rm -f "$T/macos-count" "$T/lock-since"

# A second owner takes over the claim lock during a wait: the run stops with exit 6, cleanup does not delete the new
# owner's lock, and no claim state is written after the takeover (not even clear_review_wait clearing wait fields).
cat > "$T/takeover-claim-lock.sh" <<'EOS'
#!/bin/bash
ld="$HOME/.orca/software-factory/state/locks/claim-test-app-ENG-1"
jq '.owner="merge-ENG-1-claim-99999"' "$ld/owner.json" > "$ld/owner.json.tmp" && mv "$ld/owner.json.tmp" "$ld/owner.json"
cp "$HOME/.orca/software-factory/state/claims/test-app/ENG-1/state.json" "$STUB_CLAIM_STATE_BEFORE"
EOS
chmod +x "$T/takeover-claim-lock.sh"
rm -f "$T/macos-count" "$T/claim-state-before"
fresh_claim
jq '.reviewWaitHead="abc123" | .reviewWaitUntil="9999999999"' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/claim" && mv "$T/claim" "$SF/state/claims/test-app/ENG-1/state.json"
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_ON_UPDATE_BRANCH="$T/takeover-claim-lock.sh" STUB_CLAIM_STATE_BEFORE="$T/claim-state-before" run)
ok "a claim lock taken over during a wait stops the run (exit 6) instead of merging" "[ $rc = 6 ] && grep -q 'lost lock claim-test-app-ENG-1' '$T/out' && ! grep -q 'DRY_MERGE' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
ok "cleanup leaves the takeover owner's claim lock in place" "[ -f '$SF/state/locks/claim-test-app-ENG-1/owner.json' ] && jq -e '.owner==\"merge-ENG-1-claim-99999\"' '$SF/state/locks/claim-test-app-ENG-1/owner.json' >/dev/null"
ok "no claim state is written after the claim lock is lost" "cmp -s '$T/claim-state-before' '$SF/state/claims/test-app/ENG-1/state.json'"
"$SF/bin/lock.sh" release claim-test-app-ENG-1 merge-ENG-1-claim-99999

# A normal exit still releases the claim lock it owns (and the PR and merge-queue locks).
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success run)
ok "a normal exit still releases the claim lock it owns" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && [ ! -d '$SF/state/locks/claim-test-app-ENG-1' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ] && [ ! -d '$SF/state/locks/merge-queue-test-app' ]"
rm -f "$T/macos-count" "$T/lock-since"

echo "--- DEV-605 round 4: unstable mergeStateStatus after the macOS gate"
# The first mergeable read happens before the merge queue (call 1); unstable begins on the post-gate read (call 2).
rm -f "$T/mergeable-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGEABLE_UNSTABLE_FROM=2 STUB_MERGEABLE_UNSTABLE_READS=3 STUB_MERGEABLE_COUNTER="$T/mergeable-count" STUB_MACOS_STATUS=success run)
ok "unstable after the macOS gate is retried until clean and reaches DRY_MERGE" "[ $rc = 0 ] && grep -q 'state: clean' '$T/out' && grep -q 'DRY_MERGE' '$T/out' && [ \"\$(cat '$T/mergeable-count')\" = 5 ]"

# Persistent unstable is retried a bounded number of times, then fails as not clean with exit 2 and no merge.
rm -f "$T/mergeable-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGEABLE_UNSTABLE_FROM=2 STUB_MERGEABLE_UNSTABLE_READS=99 STUB_MERGEABLE_COUNTER="$T/mergeable-count" STUB_MACOS_STATUS=success run)
ok "persistent unstable is retried 12 times after the gate, then exit 2, no merge" "[ $rc = 2 ] && grep -q 'not clean: unstable' '$T/out' && [ \"\$(cat '$T/mergeable-count')\" = 13 ] && [ ! -e '$STUB_LOG.merge' ]"
rm -f "$T/mergeable-count"

echo "--- DEV-765: macOS run requested right after the branch update and both gates waited together"
cat > "$T/mark-updated.sh" <<EOS
#!/bin/bash
: > "$T/updated"
EOS
chmod +x "$T/mark-updated.sh"

# Label added before the post-update checks finish, then both sides pass and merge pinned to the head.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MACOS_NONE_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_PENDING=2 run)
add_line=$(grep -n -- '--add-label ci: macos' "$STUB_LOG" | head -1 | cut -d: -f1)
last_check_line=$(grep -n 'statusCheckRollup' "$STUB_LOG" | tail -1 | cut -d: -f1)
ok "checks pending: macOS label added before post-update checks finish, both pass, merge pinned to the head" "[ $rc = 0 ] && [ -n '$add_line' ] && [ -n '$last_check_line' ] && [ '$add_line' -lt '$last_check_line' ] && [ \"\$(cat '$T/updated.count')\" -ge 3 ] && grep -q 'preMergeStatus tests macOS passed on abc123' '$T/out' && grep -qF 'pr merge 5 -R acme/test-app --squash --subject Test (#5) --body Authored by AI --match-head-commit abc123' '$STUB_LOG'"

# Linux fails while the macOS status is pending: stop at once and cancel the run this merge started.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=pending STUB_MACOS_NONE_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_FAIL_FROM=1 run)
ok "Linux fails while macOS status pending: exit 2, Linux message, no merge, run cancelled once" "[ $rc = 2 ] && grep -q 'CI not green after update-branch: CI failed' '$T/out' && ! grep -q 'DRY_MERGE' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && [ \"\$(wc -l < '$STUB_LOG.cancel' | tr -d ' ')\" = 1 ] && grep -qx '424242' '$STUB_LOG.cancel' && [ \"\$(grep -c -- '--add-label ci: macos' '$STUB_LOG')\" = 1 ]"

# A status already pending before this merge arrived: no label and no cancel.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=pending STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_FAIL_FROM=1 run)
ok "Linux fails while macOS status was already pending: no label and no cancel call" "[ $rc = 2 ] && grep -q 'CI not green after update-branch: CI failed' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && [ ! -s '$STUB_LOG.cancel' ] && ! grep -q -- '--add-label ci: macos' '$STUB_LOG' && ! grep -q -- '--remove-label ci: macos' '$STUB_LOG'"

# No target url posted yet: no cancel call, one log line, still exit 2.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=pending STUB_MACOS_NONE_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_FAIL_FROM=1 run)
ok "Linux fails with no macOS target url yet: no cancel call, one log line, still exit 2" "[ $rc = 2 ] && grep -q 'CI not green after update-branch: CI failed' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && [ ! -s '$STUB_LOG.cancel' ] && [ \"\$(grep -c 'no run url posted yet' '$T/out')\" = 1 ]"

# F2: Linux fails before the pending job posts the target url: wait a bounded time with locks and claim refreshed, then cancel.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count" "$T/lock-since" "$T/claim-lock-since"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=pending STUB_MACOS_NONE_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' STUB_MACOS_URL_AFTER_READS=2 STUB_MACOS_AGE_LOCK_AT=2 STUB_MACOS_LOCK_SEEN="$T/lock-since" STUB_MACOS_LOCK_SEEN_AT=3 STUB_MACOS_AGE_CLAIM_LOCK_AT=2 STUB_MACOS_CLAIM_LOCK_SEEN="$T/claim-lock-since" STUB_MACOS_CLAIM_LOCK_SEEN_AT=3 STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_FAIL_FROM=1 run)
ok "F2: Linux failure waits for the run url, refreshes locks and claim each round, then cancels the run once" "[ $rc = 2 ] && grep -q 'CI not green after update-branch: CI failed' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && [ \"\$(wc -l < '$STUB_LOG.cancel' | tr -d ' ')\" = 1 ] && grep -qx '424242' '$STUB_LOG.cancel' && grep -q 'preMergeStatus tests macOS: cancelled run 424242' '$T/out' && [ \"\$(cat '$T/macos-count')\" -ge 3 ] && [ -s '$T/lock-since' ] && ! grep -qx '2020-01-01T00:00:00Z' '$T/lock-since' && [ -s '$T/claim-lock-since' ] && ! grep -qx '2020-01-01T00:00:00Z' '$T/claim-lock-since'"
rm -f "$T/lock-since" "$T/claim-lock-since"

# F1+F2: a merge that replaced a cancelled run and then sees Linux fail before the new url is posted ignores the old
# cancelled run url and cancels only the new run once its url appears on the same commit.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_LABELS_PRE='["ci: macos"]' STUB_MACOS_STATUS=pending STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' STUB_MACOS_REPLACEMENT_URL='https://github.com/acme/test-app/actions/runs/777777' STUB_MACOS_URL_SWITCH_AFTER=2 STUB_RUN_STATE=cancelled STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_FAIL_FROM=1 run)
ok "F1+F2: a replaced cancelled run url is ignored and only the new run is cancelled once its url appears" "[ $rc = 2 ] && grep -q 'was cancelled, starting a new run' '$T/out' && grep -q 'CI not green after update-branch: CI failed' '$T/out' && [ \"\$(wc -l < '$STUB_LOG.cancel' | tr -d ' ')\" = 1 ] && grep -qx '777777' '$STUB_LOG.cancel' && ! grep -qx '424242' '$STUB_LOG.cancel' && grep -q 'preMergeStatus tests macOS: cancelled run 777777' '$T/out' && [ \"\$(grep -c -- '--add-label ci: macos' '$STUB_LOG')\" = 1 ] && [ \"\$(grep -c -- '--remove-label ci: macos' '$STUB_LOG')\" = 1 ]"

# Finding B: the run recorded for this merge is replaced by another run on the same head while Linux is still running.
# Linux then fails: only the recorded run could be cancelled, so the replacement is left alone with one log line.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=pending STUB_MACOS_NONE_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' STUB_MACOS_REPLACEMENT_URL='https://github.com/acme/test-app/actions/runs/777777' STUB_MACOS_URL_SWITCH_AFTER=2 STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_PENDING=1 STUB_CHECKS_AFTER_UPDATE_FAIL_FROM=2 run)
ok "B: a replacement run on the same head is not cancelled after Linux fails and one line says so" "[ $rc = 2 ] && grep -q 'CI not green after update-branch: CI failed' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && [ ! -s '$STUB_LOG.cancel' ] && [ \"\$(grep -c 'is not the run 424242 this merge started, leaving it alone' '$T/out')\" = 1 ] && [ \"\$(grep -c 'leaving it alone' '$T/out')\" = 1 ]"
rm -f "$T/macos-count"

# A failed cancel is logged and never changes the exit code.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_CANCEL_FAIL=1 STUB_MACOS_STATUS=pending STUB_MACOS_NONE_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_FAIL_FROM=1 run)
ok "a failed cancel is logged once and still exits 2 as needs human for the Linux checks" "[ $rc = 2 ] && grep -q 'CI not green after update-branch: CI failed' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && [ \"\$(grep -c 'could not cancel run 424242' '$T/out')\" = 1 ]"

# F1: the next merge of the same head sees the pending status whose run was cancelled and starts one new run at once.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc1=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=pending STUB_MACOS_NONE_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_FAIL_FROM=1 run)
cancelled_first=$(cat "$STUB_LOG.cancel" 2>/dev/null | tr '\n' ' ')
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc2=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_LABELS_PRE='["ci: macos"]' STUB_MACOS_STATUS=success STUB_MACOS_PENDING_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' STUB_RUN_STATE=cancelled run)
ok "F1: a later merge of the same head sees the cancelled run behind the pending status and starts one new run at once" "[ $rc1 = 2 ] && [ '$cancelled_first' = '424242 ' ] && [ $rc2 = 0 ] && grep -q 'preMergeStatus tests macOS: run 424242 on abc123 was cancelled, starting a new run' '$T/out' && [ \"\$(grep -c -- '--add-label ci: macos' '$STUB_LOG')\" = 1 ] && [ \"\$(grep -c -- '--remove-label ci: macos' '$STUB_LOG')\" = 1 ] && grep -q 'preMergeStatus tests macOS passed on abc123' '$T/out' && grep -q 'DRY_MERGE' '$T/out' && ! grep -q 'run already in flight' '$T/out'"
rm -f "$T/macos-count"

# F1: a pending status whose run is still live is never restarted beside the live run.
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MACOS_PENDING_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' STUB_RUN_STATE=live run)
ok "F1: a pending status with a live run state is not restarted and no second run starts beside it" "[ $rc = 0 ] && grep -q 'preMergeStatus tests macOS: run already in flight on abc123' '$T/out' && ! grep -q 'was cancelled, starting a new run' '$T/out' && ! grep -q -- '--add-label ci: macos' '$STUB_LOG' && ! grep -q -- '--remove-label ci: macos' '$STUB_LOG' && grep -q 'DRY_MERGE' '$T/out'"
rm -f "$T/macos-count"

# F1: an unreadable run state counts as still running, so no second run is started.
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MACOS_PENDING_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' STUB_RUN_STATE_FAIL=1 run)
ok "F1: an unreadable run state counts as still running and is not restarted" "[ $rc = 0 ] && grep -q 'preMergeStatus tests macOS: run already in flight on abc123' '$T/out' && ! grep -q 'was cancelled, starting a new run' '$T/out' && ! grep -q -- '--add-label ci: macos' '$STUB_LOG' && grep -q 'DRY_MERGE' '$T/out'"
rm -f "$T/macos-count"

# macOS fails while the Linux checks are still pending: stop without waiting Linux out.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=failure STUB_MACOS_PENDING_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_PENDING=5 run)
ok "macOS fails while Linux checks are pending: exit 2, macOS message, no merge, Linux wait ended at once" "[ $rc = 2 ] && grep -q 'preMergeStatus tests macOS failed on abc123' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && [ \"\$(cat '$T/updated.count')\" = 1 ]"

# A status pending on arrival is not started twice and adds no labels.
rm -f "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MACOS_PENDING_READS=2 STUB_MACOS_COUNTER="$T/macos-count" run)
ok "macOS status pending on arrival: new in-flight line, no label added or removed, then passes" "[ $rc = 0 ] && grep -q 'preMergeStatus tests macOS: run already in flight on abc123' '$T/out' && ! grep -q -- '--add-label ci: macos' '$STUB_LOG' && ! grep -q -- '--remove-label ci: macos' '$STUB_LOG' && grep -q 'preMergeStatus tests macOS passed on abc123' '$T/out' && grep -q 'DRY_MERGE' '$T/out'"

# F3: when the macOS status already passed, the wait still reads the head while Linux checks are pending, so a head
# push during the Linux poll that reports the failure ends as exit 6 for the moved head instead of a CI failure from
# the old head's checks. The stub moves the head on the second post-update checks poll, not after a fixed number of
# head reads, so extra head reads from timing or new code cannot make the head move before the macOS status is read.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MACOS_COUNTER="$T/macos-count" STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_PENDING=1 STUB_CHECKS_AFTER_UPDATE_FAIL_FROM=2 STUB_HEAD_MOVE_ON_UPDATE_CHECKS=2 STUB_HEAD_MOVED_TO=def456 run)
ok "F3: moved head while waiting for Linux after the macOS status passed exits 6, not CI failed" "[ $rc = 6 ] && grep -q \"head moved after preMergeStatus tests macOS passed on abc123 (now def456)\" '$T/out' && ! grep -q 'CI failed' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'DRY_MERGE' '$T/out'"
rm -f "$T/macos-count"

# Finding A: an early macOS pass on the head is read again once both sides finished. A later failure on the same commit
# while the Linux checks were still running must not merge and the message names the macOS side.
rm -f "$T/updated" "$T/updated.count" "$T/macos-count"
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MACOS_STATUS=success STUB_MACOS_FAIL_AFTER_READS=1 STUB_MACOS_COUNTER="$T/macos-count" STUB_ON_UPDATE_BRANCH="$T/mark-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/updated" STUB_CHECKS_AFTER_UPDATE_PENDING=2 run)
ok "A: early macOS pass then failure on the same head while Linux runs exits 2, names the macOS side and does not merge" "[ $rc = 2 ] && grep -q 'preMergeStatus tests macOS failed on abc123 before merging' '$T/out' && ! grep -q 'DRY_MERGE' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && ! grep -q -- '--add-label ci: macos' '$STUB_LOG' && [ \"\$(cat '$T/macos-count')\" -ge 2 ]"

unset STUB_MACOS_STATUS STUB_MACOS_STATUS_SHA STUB_MACOS_CONTEXT STUB_MACOS_PENDING_READS STUB_MACOS_NONE_READS STUB_MACOS_COUNTER STUB_MACOS_MOVE_HEAD STUB_MACOS_MOVE_AFTER STUB_MACOS_AGE_LOCK_AT STUB_MACOS_LOCK_SEEN STUB_MACOS_LOCK_SEEN_AT STUB_MACOS_AGE_CLAIM_LOCK_AT STUB_MACOS_CLAIM_LOCK_SEEN STUB_MACOS_CLAIM_LOCK_SEEN_AT STUB_MACOS_TARGET_URL STUB_MACOS_URL_AFTER_READS STUB_MACOS_URL_SWITCH_AFTER STUB_MACOS_REPLACEMENT_URL STUB_RUN_STATE STUB_RUN_STATE_FAIL STUB_LABELS_PRE STUB_REVIEW_HEAD STUB_MERGEABLE STUB_MERGEABLE_COUNTER STUB_MERGEABLE_UNSTABLE_READS STUB_MERGEABLE_UNSTABLE_FROM STUB_CHECKS_UPDATE_MARKER STUB_CHECKS_AFTER_UPDATE_PENDING STUB_CHECKS_AFTER_UPDATE_FAIL_FROM STUB_HEAD_MOVE_ON_UPDATE_CHECKS STUB_CANCEL_FAIL
echo "--- DEV-591: distinct check names, newest run per name"
set_check_policy() { jq --arg re "$1" --argjson n "$2" '.repositories["Test App"].checksRe=$re | .repositories["Test App"].requiredCheckCount=$n' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"; }
checks_lines() { FACTORY_CHECKS_RE="$1" bash -c '. "$1/bin/lib.sh"; checks_by_name' _ "$SF" <<< "$2"; }
checks_green() { FACTORY_CHECKS_RE="$1" bash -c '. "$1/bin/lib.sh"; lines=$(checks_by_name); checks_ok "$lines"' _ "$SF" <<< "$2"; }
checks_brief_for() { FACTORY_CHECKS_RE="$1" bash -c '. "$1/bin/lib.sh"; checks_brief "$(checks_by_name)"' _ "$SF" <<< "$2"; }
checks_re_names_for() { FACTORY_CHECKS_RE="$1" bash -c '. "$1/bin/lib.sh"; checks_re_names' _ "$SF"; }
LIT_RE='^(lint|tests|PR title|PR description)$'
PR92_JSON='[{"name":"lint","state":"pass"},{"name":"PR title","state":"pass"},{"name":"PR title","state":"pass"},{"name":"PR description","state":"pass"},{"name":"PR description","state":"pass"}]'
PR92_PASS_JSON='[{"name":"lint","state":"pass"},{"name":"PR title","state":"pass"},{"name":"PR title","state":"pass"},{"name":"PR description","state":"pass"},{"name":"PR description","state":"pass"},{"name":"tests","state":"pass"}]'
set_check_policy "$LIT_RE" 4
rc=0; checks_green "$LIT_RE" "$PR92_JSON" || rc=$?
ok "unit: duplicate passes with a required check absent is not green" "[ $rc -ne 0 ]"
rc=0; checks_green "$LIT_RE" "$PR92_PASS_JSON" || rc=$?
ok "unit: the same shape with tests present and passing is green" "[ $rc = 0 ]"
lines=$(checks_lines "$LIT_RE" "$PR92_JSON")
ok "unit: checks_by_name prints one line per distinct check name, sorted" "[ \"\$(printf '%s\\n' \"\$lines\" | wc -l | tr -d ' ')\" = 3 ] && printf '%s\\n' \"\$lines\" | grep -qxF \$'pass\tPR title' && ! printf '%s\\n' \"\$lines\" | grep -q 'tests'"
brief=$(checks_brief_for "$LIT_RE" "$PR92_JSON")
ok "unit: checks_brief names the required check still missing" "printf '%s\\n' \"\$brief\" | grep -q 'missing: tests'"
OLD_FAIL_JSON='[{"name":"lint","state":"fail","at":"2026-12-22T10:00:00Z"},{"name":"lint","state":"pass","at":"2026-12-22T11:00:00Z"},{"name":"tests","state":"pass","at":"2026-12-22T11:00:00Z"},{"name":"PR title","state":"pass","at":"2026-12-22T11:00:00Z"},{"name":"PR description","state":"pass","at":"2026-12-22T11:00:00Z"}]'
set_check_policy '^(lint|tests)$' 2
rc=0; checks_green '^(lint|tests)$' "$OLD_FAIL_JSON" || rc=$?
ok "unit: an older fail followed by a newer pass is green" "[ $rc = 0 ]"
OLD_PASS_PENDING_JSON='[{"name":"lint","state":"pass","at":"2026-12-22T10:00:00Z"},{"name":"lint","state":"pending","at":"2026-12-22T11:00:00Z"},{"name":"tests","state":"pass","at":"2026-12-22T11:00:00Z"}]'
rc=0; checks_green '^(lint|tests)$' "$OLD_PASS_PENDING_JSON" || rc=$?
# shellcheck disable=SC2034 # referenced by the ok assertion below
lines=$(checks_lines '^(lint|tests)$' "$OLD_PASS_PENDING_JSON")
ok "unit: an older pass with a newer pending run is not green and reports that name as pending" "[ $rc -ne 0 ] && printf '%s\\n' \"\$lines\" | grep -qxF \$'pending\tlint'"
NO_AT_LAST_PASS='[{"name":"lint","state":"fail"},{"name":"lint","state":"pass"},{"name":"tests","state":"pass"}]'
rc=0; checks_green '^(lint|tests)$' "$NO_AT_LAST_PASS" || rc=$?
# shellcheck disable=SC2034 # referenced by the ok assertion below
lines=$(checks_lines '^(lint|tests)$' "$NO_AT_LAST_PASS")
ok "unit: conflicting terminal runs with no at fail closed instead of taking the last pass" "[ $rc -ne 0 ] && printf '%s\\n' \"\$lines\" | grep -qxF \$'fail\tlint'"
NO_AT_LAST_FAIL='[{"name":"lint","state":"pass"},{"name":"lint","state":"fail"},{"name":"tests","state":"pass"}]'
rc=0; checks_green '^(lint|tests)$' "$NO_AT_LAST_FAIL" || rc=$?
ok "unit: conflicting terminal runs with no at fail closed when the fail is last too" "[ $rc -ne 0 ]"
NO_AT_SAME_PASS='[{"name":"lint","state":"pass"},{"name":"lint","state":"pass"},{"name":"tests","state":"pass"}]'
rc=0; checks_green '^(lint|tests)$' "$NO_AT_SAME_PASS" || rc=$?
ok "unit: duplicate passes with no at still agree on pass" "[ $rc = 0 ]"
NO_AT_PASS_AFTER_TIMESTAMP='[{"name":"lint","state":"pass","at":"2026-12-22T11:00:00Z"},{"name":"lint","state":"fail"},{"name":"tests","state":"pass"}]'
rc=0; checks_green '^(lint|tests)$' "$NO_AT_PASS_AFTER_TIMESTAMP" || rc=$?
# shellcheck disable=SC2034 # referenced by the ok assertion below
lines=$(checks_lines '^(lint|tests)$' "$NO_AT_PASS_AFTER_TIMESTAMP")
ok "unit: a terminal run without at cannot be ordered before or after a conflicting timestamped run" "[ $rc -ne 0 ] && printf '%s\\n' \"\$lines\" | grep -qxF \$'fail\tlint'"
NO_AT_OTHER_CONFLICT='[{"name":"lint","state":"pass","at":"2026-12-22T11:00:00Z"},{"name":"lint","state":"other"},{"name":"tests","state":"pass"}]'
rc=0; checks_green '^(lint|tests)$' "$NO_AT_OTHER_CONFLICT" || rc=$?
# shellcheck disable=SC2034 # referenced by the ok assertion below
lines=$(checks_lines '^(lint|tests)$' "$NO_AT_OTHER_CONFLICT")
ok "unit: a terminal run without at mixed with other states fails closed as other, not pass" "[ $rc -ne 0 ] && printf '%s\\n' \"\$lines\" | grep -qxF \$'other\tlint'"
EQUAL_AT_CONFLICT='[{"name":"lint","state":"pass","at":"2026-12-22T11:00:00Z"},{"name":"lint","state":"fail","at":"2026-12-22T11:00:00Z"},{"name":"tests","state":"pass"}]'
rc=0; checks_green '^(lint|tests)$' "$EQUAL_AT_CONFLICT" || rc=$?
# shellcheck disable=SC2034 # referenced by the ok assertion below
lines=$(checks_lines '^(lint|tests)$' "$EQUAL_AT_CONFLICT")
ok "unit: equal timestamps with conflicting terminal states fail closed" "[ $rc -ne 0 ] && printf '%s\\n' \"\$lines\" | grep -qxF \$'fail\tlint'"
# Start order and finish order differ: run A starts at 10:00 and passes at 10:05 on finish time but is older by start
# time than run B, which starts at 10:01 and fails at 10:02. Ordering by start time must keep the newer failure, so an
# older run that finished late can never turn it into a false green.
START_FINISH_DIFFER_FAIL='[{"name":"lint","state":"pass","at":"2026-12-22T10:00:00Z"},{"name":"lint","state":"fail","at":"2026-12-22T10:01:00Z"},{"name":"tests","state":"pass","at":"2026-12-22T10:00:00Z"}]'
rc=0; checks_green '^(lint|tests)$' "$START_FINISH_DIFFER_FAIL" || rc=$?
# shellcheck disable=SC2034 # referenced by the ok assertion below
lines=$(checks_lines '^(lint|tests)$' "$START_FINISH_DIFFER_FAIL")
ok "unit: start order beats finish order, older pass finishing late does not override newer fail" "[ $rc -ne 0 ] && printf '%s\\n' \"\$lines\" | grep -qxF \$'fail\tlint'"
# The mirror: an older fail starts at 10:00 and finishes at 10:05, a newer pass starts at 10:01 and finishes at 10:02.
START_FINISH_DIFFER_PASS='[{"name":"lint","state":"pass","at":"2026-12-22T10:01:00Z"},{"name":"lint","state":"fail","at":"2026-12-22T10:00:00Z"},{"name":"tests","state":"pass","at":"2026-12-22T10:01:00Z"}]'
rc=0; checks_green '^(lint|tests)$' "$START_FINISH_DIFFER_PASS" || rc=$?
ok "unit: start order beats finish order, newer pass started after an older fail is green" "[ $rc = 0 ]"
ZERO_AT_JSON='[{"name":"lint","state":"fail","at":"0001-01-01T00:00:00Z"},{"name":"lint","state":"pass"},{"name":"tests","state":"pass"}]'
rc=0; checks_green '^(lint|tests)$' "$ZERO_AT_JSON" || rc=$?
# shellcheck disable=SC2034 # referenced by the ok assertion below
lines=$(checks_lines '^(lint|tests)$' "$ZERO_AT_JSON")
ok "unit: the zero timestamp is ignored like a missing at and conflicting runs fail closed" "[ $rc -ne 0 ] && printf '%s\\n' \"\$lines\" | grep -qxF \$'fail\tlint'"
names=$(checks_re_names_for "$LIT_RE")
ok "unit: checks_re_names returns the literal required names for an anchored alternation" "[ \"\$names\" = \$'lint\\ntests\\nPR title\\nPR description' ]"
# shellcheck disable=SC2034 # referenced by the ok assertion below
names=$(checks_re_names_for '^(build|test)')
ok "unit: checks_re_names returns nothing for an unanchored regex" "[ -z \"\$names\" ]"
# A mixed literal/metacharacter alternation must print nothing, never the literal parts before the metacharacter,
# and checks_brief must fall back to the shortfall count rather than naming a partial required list.
# shellcheck disable=SC2034 # referenced by the ok assertion below
names=$(checks_re_names_for '^(lint|tests-.*)$')
ok "unit: checks_re_names returns nothing for a mixed literal and metacharacter alternation" "[ -z \"\$names\" ]"
set_check_policy '^(lint|tests-.*)$' 2
# shellcheck disable=SC2034 # referenced by the ok assertion below
brief=$(checks_brief_for '^(lint|tests-.*)$' '[{"name":"lint","state":"pass"}]')
ok "unit: checks_brief reports the shortfall count for a mixed pattern, not a partial required list" "printf '%s\\n' \"\$brief\" | grep -q '1 of 2 required checks reported' && ! printf '%s\\n' \"\$brief\" | grep -q 'missing:'"
set_check_policy '^(build|test)' 4
# shellcheck disable=SC2034 # referenced by the ok assertion below
brief=$(checks_brief_for '^(build|test)' '[{"name":"build","state":"pass"}]')
ok "unit: checks_brief reports the shortfall count when names are not literal" "printf '%s\\n' \"\$brief\" | grep -q '1 of 4 required checks reported'"

echo "--- DEV-606: queued runs, checks_queued_wait and ci_total_wait_minutes"
set_check_policy '^(lint|tests)$' 2
QUEUED_ONLY='[{"name":"lint","state":"pending","queued":true},{"name":"tests","state":"pass"}]'
# shellcheck disable=SC2034 # referenced by the ok assertion below
lines=$(checks_lines '^(lint|tests)$' "$QUEUED_ONLY")
ok "unit: a name whose only run is queued prints queued" "printf '%s\\n' \"\$lines\" | grep -qxF \$'queued\tlint'"
rc=0; checks_green '^(lint|tests)$' "$QUEUED_ONLY" || rc=$?
ok "unit: a queued required check is not green" "[ $rc -ne 0 ]"
QUEUED_AND_RUNNING='[{"name":"lint","state":"pending","queued":true},{"name":"lint","state":"pending"},{"name":"tests","state":"pass"}]'
# shellcheck disable=SC2034 # referenced by the ok assertion below
lines=$(checks_lines '^(lint|tests)$' "$QUEUED_AND_RUNNING")
ok "unit: a name with a queued run and a running run prints pending" "printf '%s\\n' \"\$lines\" | grep -qxF \$'pending\tlint'"
rc=0; checks_green '^(lint|tests)$' "$QUEUED_AND_RUNNING" || rc=$?
ok "unit: a queued run next to a running run is not green" "[ $rc -ne 0 ]"
NO_QUEUED_FIELD='[{"name":"lint","state":"pending"},{"name":"tests","state":"pass"}]'
# shellcheck disable=SC2034 # referenced by the ok assertion below
lines=$(checks_lines '^(lint|tests)$' "$NO_QUEUED_FIELD")
ok "unit: a fixture with no queued field keeps printing pending" "printf '%s\\n' \"\$lines\" | grep -qxF \$'pending\tlint'"
rc=0; checks_green '^(lint|tests)$' "$NO_QUEUED_FIELD" || rc=$?
ok "unit: a pending run without a queued field is not green" "[ $rc -ne 0 ]"
queued_wait() { bash -c '. "$1/bin/lib.sh"; checks_queued_wait "$2"' _ "$SF" "$1"; }
rc=0; queued_wait $'queued\tlint\nqueued\ttests' || rc=$?
ok "unit: checks_queued_wait is true when every unfinished check is queued" "[ $rc = 0 ]"
rc=0; queued_wait $'queued\tlint\npending\ttests' || rc=$?
ok "unit: checks_queued_wait is false for queued plus pending" "[ $rc = 1 ]"
rc=0; queued_wait $'queued\tlint\nother\ttests' || rc=$?
ok "unit: checks_queued_wait is false for queued plus other" "[ $rc = 1 ]"
rc=0; queued_wait $'pass\tlint\npass\ttests' || rc=$?
ok "unit: checks_queued_wait is false when all checks pass" "[ $rc = 1 ]"
rc=0; queued_wait '' || rc=$?
ok "unit: checks_queued_wait is false for empty input" "[ $rc = 1 ]"
ci_total_for() { jq "$1" "$SF/intake-policy.json" > "$T/ctp.json" && FACTORY_POLICY="$T/ctp.json" bash -c '. "$1/bin/lib.sh"; ci_total_wait_minutes' _ "$SF"; }
ok "unit: ci_total_wait_minutes falls back to 60 when the setting is missing" "[ \"\$(ci_total_for 'del(.merge.ciTotalWaitMaxMinutes)')\" = 60 ]"
for bad in 0 12.5 '"x"' null; do
  ok "unit: ci_total_wait_minutes falls back to 60 for $bad" "[ \"\$(ci_total_for \".merge.ciTotalWaitMaxMinutes=\$bad\")\" = 60 ]"
done
ok "unit: ci_total_wait_minutes returns a valid value" "[ \"\$(ci_total_for '.merge.ciTotalWaitMaxMinutes=90')\" = 90 ]"
ok "unit: ci_total_wait_minutes normalizes a decimal whole number to a plain integer" "[ \"\$(ci_total_for '.merge.ciTotalWaitMaxMinutes=90.0')\" = 90 ]"
ok "unit: ci_total_wait_minutes normalizes scientific notation to a plain integer" "[ \"\$(ci_total_for '.merge.ciTotalWaitMaxMinutes=1e2')\" = 100 ]"

# End to end through bin/merge.sh: PR 92 shape with the required tests check absent must not park.
set_check_policy "$LIT_RE" 4
fresh_claim
rc=$(GH_TRY_FAST=1 STUB_CHECKS_JSON="$PR92_JSON" run)
ok "e2e: duplicate passes with tests absent does not exit 5 or park awaiting approval" "[ $rc != 5 ] && jq -e '.stage!=\"awaiting-approval\"' '$ST' >/dev/null && ! grep -q 'awaiting-merge-approval' '$STUB_LOG'"
ok "e2e: no This PR is green comment is posted" "! grep -q 'This PR is green' '$STUB_LOG'"
ok "e2e: output names tests as still missing" "grep -q 'tests' '$T/out' && grep -q 'missing: tests' '$T/out'"

# End to end with tests present and passing parks as before.
fresh_claim
rc=$(GH_TRY_FAST=1 STUB_CHECKS_JSON="$PR92_PASS_JSON" run)
ok "e2e: the same policy with a passing tests run parks as awaiting-approval (exit 5)" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\"' '$ST' >/dev/null && grep -q 'pr edit 5 -R acme/test-app --add-label awaiting-merge-approval' '$STUB_LOG'"

# End to end older fail plus newer pass does not stop the sweep with CI failed.
fresh_claim
rc=$(GH_TRY_FAST=1 STUB_CHECKS_JSON="$OLD_FAIL_JSON" run)
ok "e2e: older fail plus newer pass does not stop with CI failed and parks" "[ $rc = 5 ] && ! grep -q 'CI failed' '$T/out' && jq -e '.stage==\"awaiting-approval\"' '$ST' >/dev/null"

# End to end start order and finish order differ: run A starts earlier and passes later (finish 10:05), run B starts
# later and fails earlier (finish 10:02). Newest by start is the failure, so the gate must not pass it.
fresh_claim
set_check_policy '^(lint|tests)$' 2
START_FINISH_E2E='[{"name":"lint","state":"pass","at":"2026-12-22T10:00:00Z"},{"name":"lint","state":"fail","at":"2026-12-22T10:01:00Z"},{"name":"tests","state":"pass","at":"2026-12-22T10:00:00Z"}]'
rc=$(GH_TRY_FAST=1 STUB_CHECKS_JSON="$START_FINISH_E2E" run)
ok "e2e: a newer failure whose predecessor passed later stops with CI failed" "[ $rc != 5 ] && grep -q 'CI failed' '$T/out' && jq -e '.stage!=\"awaiting-approval\"' '$ST' >/dev/null"

echo "--- DEV-606: queued required jobs do not count toward the 40 minute CI timeout"
set_check_policy '^(build|test)' 2
jq '.merge.allowBotMerge=false | del(.merge.ciTotalWaitMaxMinutes)' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
fresh_claim
rc=$(GH_TRY_FAST=1 FACTORY_CI_POLL_SECONDS=300 STUB_CHECKS_QUEUED_POLLS=10 run)
ok "e2e: a required job queued past the active budget then passing still parks without CI timeout or NEEDS HUMAN" "[ $rc = 5 ] && ! grep -q 'CI timeout' '$T/out' && ! grep -q 'NEEDS HUMAN' '$T/out' && grep -q 'awaiting approval' '$T/out'"
fresh_claim
rc=$(GH_TRY_FAST=1 FACTORY_CI_POLL_SECONDS=300 STUB_CHECKS_JSON='[{"name":"build","state":"pending"},{"name":"test","state":"pass"}]' run)
ok "e2e: a running required job past the active budget still fails with CI timeout and exit 2" "[ $rc = 2 ] && grep -q 'CI timeout' '$T/out' && grep -q 'build=pending' '$T/out'"
jq '.merge.ciTotalWaitMaxMinutes=90' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
fresh_claim
rc=$(GH_TRY_FAST=1 FACTORY_CI_POLL_SECONDS=300 STUB_CHECKS_QUEUED_POLLS=100 run)
ok "e2e: a job queued for the whole wait ends at the total limit with the queue timeout message and exit 2" "[ $rc = 2 ] && grep -q 'CI queue timeout after 90 minutes: required jobs never got a machine' '$T/out' && grep -q 'build=queued' '$T/out' && ! grep -q 'CI timeout:' '$T/out'"
ok "e2e: the queued whole-wait case polled exactly the 90 minute total budget" "[ \"\$(cat '$STUB_CHECKS_COUNTER')\" = 18 ]"
fresh_claim
rc=$(GH_TRY_FAST=1 FACTORY_CI_POLL_SECONDS=300 STUB_CHECKS_QUEUED_POLLS=12 STUB_CHECKS_AFTER_QUEUED_JSON='[{"name":"build","state":"pending"},{"name":"test","state":"pass"}]' run)
ok "e2e: queued then running past the total limit fails with CI timeout, not the queue message" "[ $rc = 2 ] && grep -q 'CI timeout:.*build=pending' '$T/out' && ! grep -q 'queue timeout' '$T/out' && [ \"\$(cat '$STUB_CHECKS_COUNTER')\" = 18 ]"
fresh_claim
rc=$(GH_TRY_FAST=1 FACTORY_CI_POLL_SECONDS=300 STUB_CHECKS_QUEUED_POLLS=12 STUB_CHECKS_FAIL_AFTER=12 run)
ok "e2e: queued polls then a failed read past the total limit do not claim the jobs never got a machine" "[ $rc = 2 ] && grep -q 'CI timeout, last error:' '$T/out' && ! grep -q 'queue timeout' '$T/out'"
jq 'del(.merge.ciTotalWaitMaxMinutes)' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
fresh_claim
rc=$(GH_TRY_FAST=1 FACTORY_CI_POLL_SECONDS=300 STUB_CHECKS_JSON='[{"name":"build","state":"pending","queued":true},{"name":"test","state":"pending","queued":false}]' run)
ok "e2e: a running job is not sheltered by a queued sibling and hits CI timeout" "[ $rc = 2 ] && grep -q 'CI timeout' '$T/out' && ! grep -q 'queue timeout' '$T/out'"
fresh_claim
rc=$(GH_TRY_FAST=1 FACTORY_CI_POLL_SECONDS=300 STUB_CHECKS_QUEUED_POLLS=100 run)
ok "e2e: with merge.ciTotalWaitMaxMinutes missing the wait ends at the 60 minute default with the new message" "[ $rc = 2 ] && grep -q 'CI queue timeout after 60 minutes: required jobs never got a machine' '$T/out' && [ \"\$(cat '$STUB_CHECKS_COUNTER')\" = 12 ]"

echo "--- DEV-592: merge only the verified commit on GitHub"
jq '.merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | del(.repositories["Test App"].preMergeStatus, .repositories["Test App"].preMergeStatusLabel) | .repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=2' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
ST592="$SF/state/claims/test-app/ENG-1/state.json"
dev592_fresh() { echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$ST592"; rm -f "$STUB_HEAD_FILE"; : > "$SF/logs/factory.jsonl"; }
export STUB_APPROVED=1
dev592_fresh
rc=$(GH_TRY_FAST=1 run)
ok "approved GitHub merge pins the verified head as --match-head-commit" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && grep -qF 'pr merge 5 -R acme/test-app --squash --subject Test (#5) --body Authored by AI --match-head-commit abc123' '$STUB_LOG'"
dev592_fresh
rc=$(GH_TRY_FAST=1 STUB_MERGE_RC=1 STUB_MERGE_OUT='Head branch was modified. Review and try the merge again.' STUB_HEAD_MOVE_AFTER=5 STUB_HEAD_MOVED_TO=def456 run)
ok "a refused merge call after a push (head moved during the merge call) exits 6, logs the reason and never merges" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'NEEDS HUMAN' '$T/out' && grep -q 'api error, will retry on next sweep: squash merge of PR 5 failed (exit 1): Head branch was modified. Review and try the merge again.; PR head moved from abc123 to def456, will re-verify on next sweep' '$T/out' && jq -e '.stage==\"merging\"' '$ST592' >/dev/null"
ok "the refused merge reason and exit code are logged" "grep -q 'api error, will retry on next sweep: squash merge of PR 5 failed (exit 1): Head branch was modified. Review and try the merge again.; PR head moved from abc123 to def456' '$SF/logs/factory.jsonl' && ! grep -q 'NEEDS HUMAN' '$SF/logs/factory.jsonl'"
ok "the refused merge call still carried the verified head pin" "grep -qF 'pr merge 5 -R acme/test-app --squash --subject Test (#5) --body Authored by AI --match-head-commit abc123' '$STUB_LOG'"
dev592_fresh
rc=$(GH_TRY_FAST=1 STUB_MERGE_RC=1 STUB_MERGE_OUT='Protected branch update failed: approvals required.' run)
ok "a refused GitHub merge call on an unchanged head exits 2 as needs human, not an API error retry" "[ $rc = 2 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'merge did not complete: open.* (merge call exit 1: Protected branch update failed: approvals required.)' '$T/out' && ! grep -q 'api error' '$T/out'"
ok "the refused GitHub merge reason and exit code are logged as needs human" "grep -q 'NEEDS HUMAN: merge did not complete: open.* (merge call exit 1: Protected branch update failed: approvals required.)' '$SF/logs/factory.jsonl' && ! grep -q 'api error' '$SF/logs/factory.jsonl'"
ok "the refused GitHub merge call still carried the verified head pin" "grep -qF 'pr merge 5 -R acme/test-app --squash --subject Test (#5) --body Authored by AI --match-head-commit abc123' '$STUB_LOG'"
dev592_fresh
rc=$(GH_TRY_FAST=1 STUB_MERGE_RC=1 STUB_MERGE_OUT='Head branch was modified. Review and try the merge again.' STUB_HEAD_MOVE_AFTER=5 STUB_HEAD_MOVED_TO='' run)
ok "an unreadable head after a refused GitHub merge call exits 6 and never retries a permanent refusal as unchanged" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'could not read the PR head to check whether it moved' '$T/out'"
dev592_fresh
rc=$(GH_TRY_FAST=1 STUB_HEAD_MOVE_AFTER=4 STUB_HEAD_MOVED_TO=def456 run)
ok "a head that moves between verify_common and the final recheck exits 6 and never merges" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'head moved after the last check' '$T/out'"
ok "the moved head reason is logged" "grep -q 'head moved after the last check (was abc123, now def456)' '$SF/logs/factory.jsonl'"
dev592_fresh
rc=$(GH_TRY_FAST=1 STUB_CHECKS_RED_AFTER=3 run)
ok "CI no longer green at the final recheck exits 6 and never merges" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'CI is no longer green on PR 5 before merging' '$T/out'"
dev592_fresh
rc=$(GH_TRY_FAST=1 STUB_HEAD_MOVE_AFTER=4 STUB_HEAD_MOVED_TO='' run)
ok "an unreadable head at the final recheck exits 6, says the read was empty and never merges" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q \"could not read PR 5's head before the final check: the answer was empty\" '$T/out' && ! grep -q 'head moved after the last check' '$T/out'"
dev592_fresh
rc=$(GH_TRY_FAST=1 STUB_UPDATE_RC=1 STUB_UPDATE_OUT='HTTP 500' run)
ok "a non-conflict update-branch failure exits 6 and never merges" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'could not update PR 5 from main' '$T/out' && grep -q 'HTTP 500' '$T/out'"
ok "the non-conflict update failure keeps the owner approval and leaves the claim stage at merging" "'$SF/bin/approval.sh' ENG-1 5 | grep -q 'label merge-approved' && jq -e '.stage==\"merging\"' '$ST592' >/dev/null && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG'"
dev592_fresh
rc=$(GH_TRY_FAST=1 STUB_UPDATE_RC=1 STUB_UPDATE_OUT='Rebase conflict' run)
ok "a conflict reported by update-branch still ends as exit 4" "[ $rc = 4 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'merge conflicts with main' '$T/out'"
dev592_fresh
cp "$SF/bin/merge.sh" "$T/merge.real"
sed '/^\[ -n "\$VERIFIED_HEAD" \]/s/^/VERIFIED_HEAD=""; /' "$T/merge.real" > "$SF/bin/merge.sh"; chmod +x "$SF/bin/merge.sh"
rc=$(GH_TRY_FAST=1 run)
mv "$T/merge.real" "$SF/bin/merge.sh"; chmod +x "$SF/bin/merge.sh"
ok "the no verified head guard exits 6 with its reason and never calls merge" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'no verified head sha was recorded before merging PR 5' '$T/out' && ! grep -q '^gh pr merge' '$STUB_LOG'"

echo "--- DEV-593: merge time update from base only when behind, skipped when already up to date"
dev593_fresh() { echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$ST592"; rm -f "$STUB_HEAD_FILE"; : > "$SF/logs/factory.jsonl"; }
dev593_fresh
rc=$(GH_TRY_FAST=1 run)
ok "(a) behind at merge time calls pr update-branch, waits 60 seconds, re-reads checks and merges" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && grep -q 'pr update-branch' '$STUB_LOG' && grep -qx 'sleep 60' '$STUB_LOG' && grep -q '^update from base: updated$' '$T/out' && [ \$(grep -c 'statusCheckRollup' '$STUB_LOG') -ge 3 ]"
dev593_fresh
rc=$(GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean STUB_BRANCH_TIP=basetip000 STUB_OLD_MB=basetip000 run)
ok "(b) already up to date never calls pr update-branch, never sleeps 60, re-reads checks and still merges" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && ! grep -q 'pr update-branch' '$STUB_LOG' && ! grep -q '^sleep 60' '$STUB_LOG' && [ \$(grep -c 'statusCheckRollup' '$STUB_LOG') -ge 3 ]"
ok "(b) prints and logs the skip line" "grep -q '^update from base: skipped, PR 5 is already up to date with main$' '$T/out' && grep -q 'update from base: skipped, PR 5 is already up to date with main' '$SF/logs/factory.jsonl'"
dev593_fresh
rc=$(GH_TRY_FAST=1 STUB_MERGE_STATE_PR=conflict run)
ok "(c) a conflict reported before the update exits 4 with no update call and no merge" "[ $rc = 4 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'pr update-branch' '$STUB_LOG' && grep -q 'merge conflicts with main, remediation needed' '$T/out'"
dev593_fresh
rc=$(GH_TRY_FAST=1 STUB_MERGE_STATE_PR=unknown run)
ok "(d) unknown at merge time still updates the branch, waits 60 seconds and merges" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && grep -q 'pr update-branch' '$STUB_LOG' && grep -qx 'sleep 60' '$STUB_LOG'"

echo "--- DEV-741: checksGreenHead and checksGreenAt are recorded after the pre-update green CI wait"
dev593_fresh
rc=$(GH_TRY_FAST=1 STUB_UPDATE_RC=1 STUB_UPDATE_OUT='HTTP 500' run)
ok "checksGreenHead and checksGreenAt are recorded before a branch update" "[ $rc = 6 ] && jq -e \".checksGreenHead==\\\"abc123\\\" and (.checksGreenAt | type) == \\\"string\\\" and (.checksGreenAt | length) == 20\" '$ST592' >/dev/null"
dev593_fresh
rc=$(GH_TRY_FAST=1 STUB_CHECKS_RED_AFTER=1 run)
ok "checksGreenHead and checksGreenAt are not written when the pre-update CI wait fails" "[ $rc = 2 ] && ! grep -q 'pr update-branch' '$STUB_LOG' && jq -e \"(has(\\\"checksGreenHead\\\")|not) and (has(\\\"checksGreenAt\\\")|not)\" '$ST592' >/dev/null"
dev593_fresh
rc=$(GH_TRY_FAST=1 STUB_UPDATE_RC=1 STUB_UPDATE_OUT='HTTP 500' STUB_HEAD_MOVE_AFTER=2 STUB_HEAD_MOVED_TO=def456 run)
ok "checksGreenHead and checksGreenAt are cleared when the head moved around the pre-update CI wait" "[ $rc = 6 ] && jq -e \"(.checksGreenHead // null) == null and (.checksGreenAt // null) == null\" '$ST592' >/dev/null"
dev593_fresh
rc=$(GH_TRY_FAST=1 STUB_UPDATE_RC=1 STUB_UPDATE_OUT='HTTP 500' STUB_HEAD_FAIL_N=3 run)
ok "a failed head read around the pre-update CI wait clears the green head and does not stop the update" "[ $rc = 6 ] && grep -q 'could not update PR 5 from main' '$T/out' && jq -e \"(.checksGreenHead // null) == null and (.checksGreenAt // null) == null\" '$ST592' >/dev/null"
unset STUB_APPROVED

echo "--- DEV-614: a clean base merge keeps the review and approval in onApproval"
rm -rf "$T/co"
git init -q --bare -b main "$T/e2e-origin.git"
git -C "$T/e2e-origin.git" config uploadpack.allowAnySHA1InWant true
git clone -q "$T/e2e-origin.git" "$T/co" 2>/dev/null
git -C "$T/co" config user.email tester@example.com
git -C "$T/co" config user.name Tester
i=1; : > "$T/co/f.txt"; while [ "$i" -le 10 ]; do echo "line$i" >> "$T/co/f.txt"; i=$((i+1)); done
git -C "$T/co" add f.txt
git -C "$T/co" commit -q -m base
git -C "$T/co" branch -M main
git -C "$T/co" push -q -u origin main
git -C "$T/co" checkout -q -b pr
gp_edit "$T/co/f.txt" 5 "line5-pr"
git -C "$T/co" commit -q -am "pr change"
git -C "$T/co" push -q -u origin pr
E2E_OLD=$(git -C "$T/co" rev-parse HEAD)
git -C "$T/co" checkout -q main
gp_edit "$T/co/f.txt" 7 "line7-main"
git -C "$T/co" commit -q -am "main nearby change"
git -C "$T/co" push -q origin main
git -C "$T/co" checkout -q pr
git -C "$T/co" merge -q --no-edit main
E2E_NEW=$(git -C "$T/co" rev-parse HEAD)
git -C "$T/co" checkout -q -b conflict-pr "$E2E_OLD"
git -C "$T/co" checkout -q main
gp_edit "$T/co/f.txt" 5 "line5-main-conflict"
git -C "$T/co" commit -q -am "main conflicting change"
git -C "$T/co" push -q origin main
git -C "$T/co" checkout -q conflict-pr
git -C "$T/co" merge main >/dev/null 2>&1 || true
gp_edit "$T/co/f.txt" 5 "line5-resolved"
git -C "$T/co" add f.txt
git -C "$T/co" commit -q -m "hand resolved merge"
E2E_DIRTY=$(git -C "$T/co" rev-parse HEAD)
ST="$SF/state/claims/test-app/ENG-1/state.json"
e2e_park() {
  unset STUB_APPROVED
  echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$ST"
  echo "$E2E_OLD" > "$STUB_HEAD_FILE"
  : > "$SF/logs/factory.jsonl"
  STUB_DIFF='' STUB_COMPARE=shift-a STUB_OLD_HEAD="$E2E_OLD" STUB_REVIEW_HEAD="$E2E_OLD" run
}
rc=$(e2e_park)
ok "DEV-614 e2e: park records the approved head as awaitingHead" "[ $rc = 5 ] && jq -e --arg h '$E2E_OLD' '.stage==\"awaiting-approval\" and .awaitingHead==\$h' '$ST' >/dev/null"
E2E_DIFF=$(jq -r '.awaitingDiffSha' "$ST"); E2E_PID=$(jq -r '.awaitingPatchId' "$ST"); E2E_SHAPE=$(jq -r '.awaitingPatchShape' "$ST"); E2E_SINCE=$(jq -r '.awaitingSince' "$ST")
git -C "$T/co" branch -f factory/ENG-1 "$E2E_OLD"
export STUB_APPROVED=1
rc=$(GH_TRY_FAST=1 STUB_DIFF=changed STUB_REVIEW_HEAD="$E2E_OLD" STUB_REVIEW_DIFF=same STUB_OLD_HEAD="$E2E_OLD" STUB_UPDATE_HEAD="$E2E_NEW" STUB_COMPARE_OLD=shift-a STUB_COMPARE_NEW=changed run)
ok "DEV-614 e2e: clean base merge keeps review and approval and merges" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && jq -e '.stage!=\"awaiting-approval\"' '$ST' >/dev/null"
ok "DEV-614 e2e: the carried review comment names the clean automatic base merge with no new code" "grep -q 'factory-review:v1 head=$E2E_NEW' '$STUB_LOG' && grep -q 'clean, automatic merge of the base branch' '$STUB_LOG' && grep -q 'with no new code' '$STUB_LOG'"
ok "DEV-614 e2e: the carried review records reviewPostedHead and the superseded local head" "jq -e --arg h '$E2E_NEW' --arg l '$E2E_OLD' '.reviewPostedHead==\$h and .reviewPostedLocalHead==\$l' '$ST' >/dev/null"
ok "DEV-614 e2e: kept approval leaves merge-approved untouched and posts no void comment" "! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q 'earlier approval is void' '$STUB_LOG' && ! grep -q 'own code changed after the review' '$STUB_LOG'"
ok "DEV-614 e2e: the awaiting baseline is not rewritten on a clean-merge keep" "jq -e --arg d '$E2E_DIFF' --arg h '$E2E_OLD' --arg p '$E2E_PID' --arg sh '$E2E_SHAPE' --arg s '$E2E_SINCE' '.awaitingDiffSha==\$d and .awaitingHead==\$h and .awaitingPatchId==\$p and .awaitingPatchShape==\$sh and .awaitingSince==\$s' '$ST' >/dev/null"
ok "DEV-614 e2e: log and output name the clean base merge keep reason" "grep -q 'approval kept: clean merge of the base branch, no new code' '$SF/logs/factory.jsonl' && grep -q 'approval kept: clean merge of the base branch, no new code' '$T/out'"
ok "DEV-614 e2e: log names the clean base merge review keep reason" "grep -q 'review kept: clean merge of the base branch, no new code' '$SF/logs/factory.jsonl'"
rc=$(e2e_park)
ok "DEV-614 e2e: the dirty-merge twin parks again at the approved head" "[ $rc = 5 ] && jq -e --arg h '$E2E_OLD' '.awaitingHead==\$h' '$ST' >/dev/null"
rc=$(GH_TRY_FAST=1 STUB_DIFF=changed STUB_REVIEW_HEAD="$E2E_DIRTY" STUB_REVIEW_DIFF=changed STUB_OLD_HEAD="$E2E_OLD" STUB_UPDATE_HEAD="$E2E_DIRTY" STUB_COMPARE_OLD=shift-a STUB_COMPARE_NEW=changed run)
ok "DEV-614 e2e: hand-resolved merge head still voids approval, exit 5, no merge" "[ $rc = 5 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
ok "DEV-614 e2e: hand-resolved merge head logs approval voided (patch id differs)" "grep -q 'approval voided: PR diff changed (patch id differs)' '$SF/logs/factory.jsonl' && grep -q 'reason: patch id differs' '$STUB_LOG' && ! grep -q 'approval kept: clean merge' '$SF/logs/factory.jsonl'"
unset STUB_APPROVED

echo "--- F11: a failed, empty or malformed ticket label read is an API error, never no blocking label"
set_repo_pol '.enabled=true | .merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | del(.repositories["Test App"].preMergeStatus, .repositories["Test App"].preMergeStatusLabel) | .repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=2'
export STUB_APPROVED=1
fresh_claim
rc=$(GH_TRY_FAST=1 STUB_TICKET_FAIL=1 run)
ok "failed label read is an API error (exit 6), never no blocking label and never merges" "[ $rc = 6 ] && grep -q 'could not read the labels of ENG-1 from Linear' '$T/out' && ! grep -q 'blocking label' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
fresh_claim
rc=$(GH_TRY_FAST=1 STUB_TICKET_RAW_SET=1 STUB_TICKET_RAW='{"result":{"issue":{"identifier":"ENG-1"}}}' run)
ok "malformed label answer (missing labels) is an API error (exit 6), never no blocking label and never merges" "[ $rc = 6 ] && grep -q 'could not parse the labels of ENG-1 from Linear' '$T/out' && ! grep -q 'blocking label' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
fresh_claim
rc=$(GH_TRY_FAST=1 STUB_TICKET_RAW_SET=1 STUB_TICKET_RAW='' run)
ok "empty label answer is an API error (exit 6), never no blocking label and never merges" "[ $rc = 6 ] && grep -q 'labels of ENG-1 from Linear' '$T/out' && ! grep -q 'blocking label' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
fresh_claim
rc=$(GH_TRY_FAST=1 STUB_TICKET_LABELS=auto-merge-ok DRY_MERGE=1 run)
ok "readable labels with no blocking label pass and reach DRY_MERGE" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out'"
fresh_claim
rc=$(GH_TRY_FAST=1 STUB_TICKET_LABELS=needs-human run)
ok "a readable blocking label still fails as needs human (exit 2) and never merges" "[ $rc = 2 ] && grep -q 'blocking label on ENG-1' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
fresh_claim
rc=$(GH_TRY_FAST=1 STUB_TICKET_LABELS=security-review run)
ok "a label only containing security still fails as needs human (exit 2) and never merges" "[ $rc = 2 ] && grep -q 'blocking label on ENG-1' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
unset STUB_APPROVED

ok "merge.sh sources the shared bin/merge-verify.sh with verify_common and review_comment_ok" "grep -q 'merge-verify.sh' '$D/bin/merge.sh' && grep -q 'verify_common()' '$D/bin/merge-verify.sh' && grep -q 'review_comment_ok()' '$D/bin/merge-verify.sh'"

echo "--- DEV-857: one automatic rerun of failed test groups in bin/merge.sh"
set_repo_pol '.enabled=true | .merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | del(.repositories["Test App"].preMergeStatus, .repositories["Test App"].preMergeStatusLabel, .repositories["Test App"].preMergeStatusWaitMinutes) | .repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=2'

# Linux pass on rerun: one POST, pass logged once with names, same head merged, counters and approval kept, no label.
actions_reset
actions_set_runs abc123 "$(actions_run_obj 500 1 completed failure)"
actions_detail 500 1 completed failure 1
actions_detail 500 2 completed success 2
actions_detail 500 2 completed success
actions_jobs 500 "$(actions_job_obj 501 test completed failure)"
actions_log 501 $'2026-01-02T00:00:01.0000000Z FAILED: tests/a-suite.sh (exit 1)\n2026-01-02T00:00:02.0000000Z FAIL  a flaky test'
checks_seq 1 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'
fresh_claim
jq '.attempts=1 | .clashRounds=2 | .extraReviewRounds=3' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/ch" && mv "$T/ch" "$SF/state/claims/test-app/ENG-1/state.json"
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean run)
ok "Linux pass on rerun merges the same head with one POST and logs the pass once with suite and test names" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && grep -qx 500 '$STUB_LOG.rerun' && [ \"\$(grep -c 'test_rerun_pass' '$SF/logs/factory.jsonl')\" = 1 ] && grep -q 'test rerun passed: test on abc123: test: suites tests/a-suite.sh; tests a flaky test' '$SF/logs/factory.jsonl'"
ok "Linux rerun pass keeps attempts, clashRounds and the approval and adds no label" "jq -e '.attempts==1 and .clashRounds==2 and .extraReviewRounds==3 and .reviewApproved==true and .testReruns.abc123.test.result==\"pass\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q -- '--add-label ci: macos' '$STUB_LOG'"

# Linux second failure: today's message and exit 2, one POST; a second merge on the same commit sends none.
actions_reset
actions_set_runs abc123 "$(actions_run_obj 510 1 completed failure)"
actions_detail 510 1 completed failure 1
actions_detail 510 2 completed failure 2
actions_detail 510 2 completed failure
actions_jobs 510 "$(actions_job_obj 511 test completed failure)"
actions_log 511 $'2026-01-02T00:00:01.0000000Z FAIL  still broken test'
checks_seq 1 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean run)
ok "Linux second failure exits 2 with today's CI failed message and exactly one POST" "[ $rc = 2 ] && grep -q 'CI failed' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && jq -e '.testReruns.abc123.test.result==\"fail\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean run)
ok "a second merge.sh on the same failed commit sends no second POST" "[ $rc = 2 ] && grep -q 'CI failed' '$T/out' && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && [ ! -e '$STUB_LOG.merge' ]"

# Moved commit before the request: no POST and no merge.
actions_reset
actions_set_runs abc123 "$(actions_run_obj 520 1 completed failure)"
actions_detail 520 1 completed failure
actions_jobs 520 "$(actions_job_obj 521 test completed failure)"
actions_log 521 $'2026-01-02T00:00:01.0000000Z FAIL  old head test'
checks_seq 1 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean STUB_HEAD_MOVE_AFTER=1 STUB_HEAD_MOVED_TO=def456 run)
ok "a moved commit before the request sends no POST and never merges" "[ $rc = 2 ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 0 ] && [ ! -e '$STUB_LOG.merge' ] && jq -e '.testReruns == null' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"

# Moved commit during the rerun: the old result is never merged.
actions_reset
actions_set_runs abc123 "$(actions_run_obj 530 1 completed failure)"
actions_detail 530 1 completed failure 1
actions_detail 530 2 in_progress none 2
actions_detail 530 2 in_progress none
actions_jobs 530 "$(actions_job_obj 531 test completed failure)"
actions_log 531 $'2026-01-02T00:00:01.0000000Z FAIL  moving head test'
checks_seq 1 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean STUB_HEAD_MOVE_AFTER=2 STUB_HEAD_MOVED_TO=def456 run)
ok "a commit that moves during the rerun never merges the old result" "[ $rc -ne 0 ] && [ ! -e '$STUB_LOG.merge' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ]"

# Unreadable run and unreadable jobs: no POST and today's path.
actions_reset
actions_set_runs abc123 "$(actions_run_obj 540 1 completed failure)"
touch "$T/actions/run-detail-540.fail"
checks_seq 1 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean run)
ok "an unreadable run sends no POST and follows today's CI failed path" "[ $rc = 2 ] && grep -q 'CI failed' '$T/out' && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 0 ] && [ ! -e '$STUB_LOG.merge' ]"
actions_reset
actions_set_runs abc123 "$(actions_run_obj 541 1 completed failure)"
actions_detail 541 1 completed failure
touch "$T/actions/run-jobs-541.fail"
checks_seq 1 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean run)
ok "unreadable jobs send no POST and follow today's CI failed path" "[ $rc = 2 ] && grep -q 'CI failed' '$T/out' && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 0 ] && [ ! -e '$STUB_LOG.merge' ]"

# Unreadable check result: no POST and today's timeout path.
actions_reset
actions_set_runs abc123 "$(actions_run_obj 542 1 completed failure)"
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean STUB_CHECKS_FAIL_AFTER=0 FACTORY_CI_POLL_SECONDS=2400 run)
ok "an unreadable check result sends no POST and takes today's timeout path" "[ $rc = 2 ] && grep -q 'CI timeout' '$T/out' && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 0 ] && [ ! -e '$STUB_LOG.merge' ]"

# Lint failing alone, and lint failing together with tests: never rerun.
set_check_policy '^(lint|tests)$' 2
actions_reset
checks_last '[{"name":"lint","state":"fail"},{"name":"tests","state":"pass"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean run)
ok "failing lint alone sends no POST and follows today's CI failed path" "[ $rc = 2 ] && grep -q 'CI failed' '$T/out' && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 0 ] && [ ! -e '$STUB_LOG.merge' ]"
checks_last '[{"name":"lint","state":"fail"},{"name":"tests","state":"fail"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean run)
ok "lint failing beside tests sends no POST and follows today's CI failed path" "[ $rc = 2 ] && grep -q 'CI failed' '$T/out' && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 0 ] && [ ! -e '$STUB_LOG.merge' ]"
set_check_policy '^(build|test)$' 2

# Stale fail row while the new attempt is live is not a second failure; a vanished row is not a pass.
actions_reset
actions_set_runs abc123 "$(actions_run_obj 550 1 completed failure)"
actions_detail 550 1 completed failure 1
actions_detail 550 2 completed success 2
actions_detail 550 2 completed success
actions_jobs 550 "$(actions_job_obj 551 test completed failure)"
actions_log 551 $'2026-01-02T00:00:01.0000000Z FAIL  stale row test'
checks_seq 1 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_seq 2 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_seq 3 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean run)
ok "a stale fail row while the new attempt passed is not a second failure and the merge still happens" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && ! grep -q 'CI failed' '$T/out' && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && [ \"\$(grep -c 'test_rerun_pass' '$SF/logs/factory.jsonl')\" = 1 ]"

actions_reset
actions_set_runs abc123 "$(actions_run_obj 560 1 completed failure)"
actions_detail 560 1 completed failure 1
actions_detail 560 2 completed success 2
actions_detail 560 2 completed success
actions_jobs 560 "$(actions_job_obj 561 test completed failure)"
actions_log 561 $'2026-01-02T00:00:01.0000000Z FAIL  vanished row test'
checks_seq 1 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_seq 2 '[{"name":"build","state":"pass"}]'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean run)
ok "a covered row that vanishes is not a pass: the wait continues for the fresh row before merging" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && [ \"\$(cat '$T/checks/count')\" -ge 6 ]"

# A timed out test job is rerun.
actions_reset
actions_set_runs abc123 "$(actions_run_obj 570 1 completed failure)"
actions_detail 570 1 completed failure 1
actions_detail 570 2 completed success 2
actions_detail 570 2 completed success
actions_jobs 570 "$(actions_job_obj 571 test completed timed_out)"
actions_log 571 $'2026-01-02T00:00:01.0000000Z FAILED: tests/slow-suite.sh (timed out after 60s)'
checks_seq 1 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean run)
ok "a timed out test job is rerun once and the pass is logged" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && grep -q 'test rerun passed: test on abc123: test: suites tests/slow-suite.sh' '$SF/logs/factory.jsonl'"

# Active limit with time left stops the live test run once and reruns its failed jobs.
set_repo_pol '.enabled=true | .merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | del(.repositories["Test App"].preMergeStatus, .repositories["Test App"].preMergeStatusLabel, .repositories["Test App"].preMergeStatusWaitMinutes) | .repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=2 | .merge.ciTotalWaitMaxMinutes=43'
actions_reset
actions_set_runs abc123 "$(actions_run_obj 580 1 in_progress "")"
actions_detail 580 1 in_progress "" 1
actions_detail 580 1 completed cancelled 2
actions_detail 580 2 completed success 3
actions_detail 580 2 completed success
actions_jobs 580 "$(actions_job_obj 581 test in_progress "")"
cp "$T/actions/run-jobs-580.raw" "$T/actions/run-jobs-580-1.raw"
cp "$T/actions/run-jobs-580.raw" "$T/actions/run-jobs-580-2.raw"
actions_jobs 580 "$(actions_job_obj 581 test completed cancelled)"
cp "$T/actions/run-jobs-580.raw" "$T/actions/run-jobs-580-3.raw"
rm -f "$T/actions/run-jobs-580.raw"
actions_log 581 $'2026-01-02T00:00:01.0000000Z FAILED: tests/stopped-suite.sh (timed out after 60s)'
_r=1; while [ "$_r" -le 41 ]; do checks_seq "$_r" '[{"name":"build","state":"pass"},{"name":"test","state":"pending"}]'; _r=$((_r+1)); done
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean DRY_MERGE=1 FACTORY_CI_POLL_SECONDS=60 STUB_RUN_JOBS_SEQ=1 run)
ok "the active limit with time left stops the run, reruns its cancelled jobs once and reaches the merge step" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && grep -qx 580 '$STUB_LOG.rerun' && grep -qx 580 '$STUB_LOG.cancel' && grep -q 'test rerun: active limit reached, stopping run 580' '$SF/logs/factory.jsonl' && grep -q 'test_rerun_pass' '$SF/logs/factory.jsonl'"

# A failed test check with a sibling job still running in the same workflow counts as active time, so the active limit
# still reaches the stop-and-rerun path instead of freezing until the overall timeout.
set_repo_pol '.enabled=true | .merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | del(.repositories["Test App"].preMergeStatus, .repositories["Test App"].preMergeStatusLabel, .repositories["Test App"].preMergeStatusWaitMinutes) | .repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=2 | .merge.ciTotalWaitMaxMinutes=43'
actions_reset
actions_set_runs abc123 "$(actions_run_obj 585 1 in_progress "")"
_inprog_job=$(jq -cn '{total_count:1,jobs:[{id:586,name:"test",status:"in_progress",conclusion:null}]}')
_cancelled_job=$(jq -cn '{total_count:1,jobs:[{id:586,name:"test",status:"completed",conclusion:"cancelled"}]}')
_i=1; while [ "$_i" -le 42 ]; do printf '%s\n' "$_inprog_job" > "$T/actions/run-jobs-585-$_i.raw"; _i=$((_i+1)); done
printf '%s\n' "$_cancelled_job" > "$T/actions/run-jobs-585-43.raw"
actions_detail 585 1 in_progress ""
actions_detail 585 1 completed cancelled 42
actions_detail 585 2 completed success 43
actions_detail 585 2 completed success 44
actions_log 586 $'2026-01-02T00:00:01.0000000Z FAILED: tests/active-suite.sh (exit 1)\n2026-01-02T00:00:02.0000000Z FAIL  active clock flake'
_r=1; while [ "$_r" -le 41 ]; do checks_seq "$_r" '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'; _r=$((_r+1)); done
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean DRY_MERGE=1 FACTORY_CI_POLL_SECONDS=60 STUB_RUN_JOBS_SEQ=1 run)
ok "a failed test check with a running sibling counts active time and reaches the stop-and-rerun path" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && grep -qx 585 '$STUB_LOG.rerun' && grep -qx 585 '$STUB_LOG.cancel' && grep -q 'test rerun: active limit reached, stopping run 585' '$SF/logs/factory.jsonl' && grep -q 'test_rerun_pass' '$SF/logs/factory.jsonl'"

# Overall limit used up does not rerun.
set_repo_pol '.enabled=true | .merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | del(.repositories["Test App"].preMergeStatus, .repositories["Test App"].preMergeStatusLabel, .repositories["Test App"].preMergeStatusWaitMinutes) | .repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=2 | .merge.ciTotalWaitMaxMinutes=41'
actions_reset
checks_seq 1 '[{"name":"build","state":"pass"},{"name":"test","state":"pending","queued":true}]'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pending"}]'
fresh_claim
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean DRY_MERGE=1 FACTORY_CI_POLL_SECONDS=60 run)
ok "the overall limit used up ends in today's timeout path with no cancel and no POST" "[ $rc = 2 ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 0 ] && [ ! -s '$STUB_LOG.cancel' ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'CI timeout' '$T/out'"

# Restart while a rerun is in flight sends no second POST and still logs the pass.
set_repo_pol '.enabled=true | .merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | del(.repositories["Test App"].preMergeStatus, .repositories["Test App"].preMergeStatusLabel, .repositories["Test App"].preMergeStatusWaitMinutes) | .repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=2 | del(.merge.ciTotalWaitMaxMinutes)'
actions_reset
actions_set_runs abc123 "$(actions_run_obj 620 1 completed failure)"
actions_detail 620 2 in_progress none 1
actions_detail 620 2 completed success 2
actions_detail 620 2 completed success
checks_seq 1 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_seq 2 '[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'
fresh_claim
jq '.attempts=1 | .testReruns={abc123:{test:{runId:620,attempt:1,phase:"requested",at:"2026-01-01T00:00:00Z",jobs:[{name:"test",suites:["tests/a-suite.sh"],tests:["a restart test"],readable:true}],result:null}}}' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/ch" && mv "$T/ch" "$SF/state/claims/test-app/ENG-1/state.json"
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean run)
ok "a restart during an in-flight rerun sends no second POST and still logs the pass once" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 0 ] && [ \"\$(grep -c 'test_rerun_pass' '$SF/logs/factory.jsonl')\" = 1 ] && jq -e '.testReruns.abc123.test.result==\"pass\" and .attempts==1' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"

# Mac pass on rerun: recorded under tests macOS, logged once, merges with counters and approval kept.
set_repo_pol '.enabled=true | .merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | .repositories["Test App"].preMergeStatus="tests macOS" | del(.repositories["Test App"].preMergeStatusLabel, .repositories["Test App"].preMergeStatusWaitMinutes) | .repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=2'
actions_reset
actions_detail 630 1 completed failure 1
actions_detail 630 2 in_progress none 2
actions_detail 630 2 completed success 3
actions_detail 630 2 completed success
actions_jobs 630 "$(actions_job_obj 631 "macOS suites 1" completed failure)"
actions_log 631 $'2026-01-02T00:00:01.0000000Z FAILED: tests/mac-suite.sh (exit 1)\n2026-01-02T00:00:02.0000000Z FAIL  mac flaky test'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'
fresh_claim
jq '.attempts=2 | .clashRounds=1' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/ch" && mv "$T/ch" "$SF/state/claims/test-app/ENG-1/state.json"
rm -f "$T/macos-count"
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean STUB_MACOS_STATUS=failure STUB_MACOS_SUCCESS_AFTER_READS=4 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/630' run)
ok "Mac pass on rerun is recorded under tests macOS, logged once and merges on the same head" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && grep -qx 630 '$STUB_LOG.rerun' && [ \"\$(grep -c 'test_rerun_pass' '$SF/logs/factory.jsonl')\" = 1 ] && grep -q 'test rerun passed: tests macOS on abc123: macOS suites 1: suites tests/mac-suite.sh; tests mac flaky test' '$SF/logs/factory.jsonl'"
ok "Mac rerun pass keeps attempts, clashRounds and approval and adds no label" "jq -e '.attempts==2 and .clashRounds==1 and .reviewApproved==true and .testReruns.abc123[\"tests macOS\"].result==\"pass\" and (.testReruns.abc123.tests == null)' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null && ! grep -q -- '--add-label ci: macos' '$STUB_LOG' && ! grep -q -- '--remove-label ci: macos' '$STUB_LOG' && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"

# Mac second failure exits 2 with today's message and one POST; a second merge sends none.
actions_reset
actions_detail 640 1 completed failure 1
actions_detail 640 2 completed failure 2
actions_detail 640 2 completed failure
actions_jobs 640 "$(actions_job_obj 641 "macOS suites 1" completed failure)"
actions_log 641 $'2026-01-02T00:00:01.0000000Z FAIL  mac still broken'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'
fresh_claim
rm -f "$T/macos-count"
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean STUB_MACOS_STATUS=failure STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/640' run)
ok "Mac second failure exits 2 with today's preMergeStatus message and exactly one POST" "[ $rc = 2 ] && grep -q 'preMergeStatus tests macOS failed on abc123' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && jq -e '.testReruns.abc123[\"tests macOS\"].result==\"fail\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean STUB_MACOS_STATUS=failure STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/640' run)
ok "a second merge.sh on the same failed Mac commit sends no second POST" "[ $rc = 2 ] && grep -q 'preMergeStatus tests macOS failed on abc123' '$T/out' && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ] && [ ! -e '$STUB_LOG.merge' ]"

# Mac passes on rerun but the final status read fails: never merge.
actions_reset
actions_detail 650 1 completed failure 1
actions_detail 650 2 in_progress none 2
actions_detail 650 2 completed success 3
actions_detail 650 2 completed success
actions_jobs 650 "$(actions_job_obj 651 "macOS suites 1" completed failure)"
actions_log 651 $'2026-01-02T00:00:01.0000000Z FAIL  mac pass then final fail'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'
fresh_claim
rm -f "$T/macos-count"
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean STUB_MACOS_STATUS=failure STUB_MACOS_SUCCESS_AFTER_READS=4 STUB_MACOS_FAIL_FROM_READS=5 STUB_MACOS_COUNTER="$T/macos-count" STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/650' run)
ok "Mac passes on rerun but a failed final status read prevents the merge" "[ $rc = 2 ] && grep -q 'test_rerun_pass' '$SF/logs/factory.jsonl' && grep -q 'preMergeStatus tests macOS failed on abc123 before merging' '$T/out' && [ ! -e '$STUB_LOG.merge' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 1 ]"

# A Mac rerun that passed while no merge.sh was running is logged by the next merge on the same commit.
actions_reset
actions_detail 660 2 completed success 1
actions_detail 660 2 completed success 2
actions_detail 660 2 completed success
actions_jobs 660 "$(actions_job_obj 661 "macOS suites 1" completed failure)"
actions_log 661 $'2026-01-02T00:00:01.0000000Z FAILED: tests/mac-suite.sh (exit 1)\n2026-01-02T00:00:02.0000000Z FAIL  mac late pass test'
checks_last '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'
fresh_claim
jq '.attempts=1 | .testReruns={abc123:{"tests macOS":{runId:660,attempt:1,phase:"requested",at:"2026-01-01T00:00:00Z",jobs:[{name:"macOS suites 1",suites:["tests/mac-suite.sh"],tests:["mac late pass test"],readable:true}],result:null}}}' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/ch" && mv "$T/ch" "$SF/state/claims/test-app/ENG-1/state.json"
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean STUB_MACOS_STATUS=success STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/660' run)
ok "a Mac rerun pass that happened before this merge run is logged once without a new POST and the merge proceeds" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && [ \"\$(grep -c . '$STUB_LOG.rerun')\" = 0 ] && [ \"\$(grep -c 'test_rerun_pass' '$SF/logs/factory.jsonl')\" = 1 ] && grep -q 'test rerun passed: tests macOS on abc123: macOS suites 1: suites tests/mac-suite.sh; tests mac late pass test' '$SF/logs/factory.jsonl' && grep '\"event\":\"test_rerun_pass\"' '$SF/logs/factory.jsonl' | grep -q '\"prs\":\\[5\\]' && jq -e '.testReruns.abc123[\"tests macOS\"].result==\"pass\" and .attempts==1 and .reviewApproved==true' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG'"
echo "--- DEV-862: review thread polling during the gated merge wait"
cat > "$T/d862-updated.sh" <<EOS
#!/bin/bash
: > "$T/d862-updated"
EOS
chmod +x "$T/d862-updated.sh"
# 1. The interval helper reads at 180, 360 and 540 seconds and never between, recording THREAD_POLL_LAST on a due
#    check, and an invalid factory override falls back to 180 seconds.
interval_out=$(bash -c '
  . "$1/bin/merge-verify.sh"
  T_NOW=0
  now_epoch() { echo "$T_NOW"; }
  FACTORY_THREAD_POLL_SECONDS=180
  thread_poll_start
  due=""
  t=0
  while [ "$t" -le 600 ]; do
    T_NOW=$t
    if thread_poll_due; then due="$due $t"; fi
    t=$((t + 30))
  done
  echo "due:$due"
  FACTORY_THREAD_POLL_SECONDS=abc
  thread_poll_start
  echo "invalid:$THREAD_POLL_SECONDS"
  FACTORY_THREAD_POLL_SECONDS=-3
  thread_poll_start
  echo "negative:$THREAD_POLL_SECONDS"
  T_NOW=0
  FACTORY_THREAD_POLL_SECONDS=0
  thread_poll_start
  T_NOW=1
  echo "zero-last:$THREAD_POLL_LAST"
  T_NOW=5
  thread_poll_due && echo "zero-due"
' _ "$SF" 2>&1)
ok "interval helper reads at 180, 360 and 540 seconds and not between" "printf '%s\n' '$interval_out' | grep -qx 'due: 180 360 540'"
ok "an invalid or negative override falls back to 180 seconds" "printf '%s\n' '$interval_out' | grep -qx 'invalid:180' && printf '%s\n' '$interval_out' | grep -qx 'negative:180'"
ok "a zero override is accepted and reads every round" "printf '%s\n' '$interval_out' | grep -qx 'zero-last:0' && printf '%s\n' '$interval_out' | grep -qx 'zero-due'"

# 2. A thread opens while both sides are pending: exit 2, the message names the comment without merging, the macOS
#    run this merge started is cancelled once, and the locks are released with the claim still at stage merging.
pms_pol
fresh_claim
rm -f "$T/macos-count" "$T/d862-updated" "$T/d862-updated.count"
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 FACTORY_THREAD_POLL_SECONDS=0 \
  STUB_ON_UPDATE_BRANCH="$T/d862-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/d862-updated" STUB_CHECKS_AFTER_UPDATE_PENDING=10 \
  STUB_THREADS_OPEN_AFTER=1 STUB_THREAD_AUTHOR=alice STUB_THREAD_PATH=src/app.sh STUB_THREAD_LINE=42 \
  STUB_THREAD_URL='https://github.com/acme/test-app/pull/5#discussion_r4242' \
  STUB_MACOS_STATUS=pending STUB_MACOS_NONE_READS=1 STUB_MACOS_COUNTER="$T/macos-count" \
  STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' run)
ok "thread opens during the both-sides-pending wait: exit 2, names author, path, line and url, no merge" "[ $rc = 2 ] && grep -q 'unresolved review threads: 1: alice src/app.sh:42 https://github.com/acme/test-app/pull/5#discussion_r4242' '$T/out' && ! grep -q 'DRY_MERGE' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
ok "thread stop logs NEEDS HUMAN under the ticket" "grep -q 'NEEDS HUMAN: unresolved review threads: 1:' '$SF/logs/factory.jsonl'"
ok "thread stop cancels the macOS run this merge started once on the same head" "[ \"\$(wc -l < '$STUB_LOG.cancel' | tr -d ' ')\" = 1 ] && grep -qx '424242' '$STUB_LOG.cancel' && grep -q 'preMergeStatus tests macOS: cancelled run 424242 on abc123' '$T/out'"
ok "thread stop releases the PR, claim and merge-queue locks and leaves the claim at stage merging" "[ ! -d '$SF/state/locks/claim-test-app-ENG-1' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ] && [ ! -d '$SF/state/locks/merge-queue-test-app' ] && jq -e '.stage==\"merging\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"

# 3. The comment body and control characters never reach the output or the log; dashes become hyphens and the name is
#    capped.
pms_pol
fresh_claim
bad_author=$(printf 'bob\n\033bad\342\200\224name')
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 FACTORY_THREAD_POLL_SECONDS=0 STUB_THREADS_OPEN=1 \
  STUB_THREAD_AUTHOR="$bad_author" STUB_THREAD_PATH='src/app.sh' STUB_THREAD_LINE=7 \
  STUB_THREAD_BODY='SECRET_COMMENT_BODY_DO_NOT_PRINT' STUB_MACOS_STATUS=success run)
ok "thread stop prints a cleaned name with control characters stripped and dashes replaced" "[ $rc = 2 ] && grep -q '^unresolved review threads: 1: bobbad-name src/app.sh:7 ' '$T/out' && ! LC_ALL=C grep -q \"\$(printf '\\033')\" '$T/out' && ! LC_ALL=C grep -q \"\$(printf '\\342\\200\\224')\" '$T/out'"
ok "the comment body never reaches the output or the log" "! grep -q 'SECRET_COMMENT_BODY_DO_NOT_PRINT' '$T/out' && ! grep -q 'SECRET_COMMENT_BODY_DO_NOT_PRINT' '$SF/logs/factory.jsonl'"

# 4. The macOS run was already pending on arrival: exit 2 and no cancel call.
pms_pol
fresh_claim
rm -f "$T/macos-count"
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 FACTORY_THREAD_POLL_SECONDS=0 STUB_THREADS_OPEN=1 \
  STUB_MACOS_STATUS=pending STUB_MACOS_COUNTER="$T/macos-count" \
  STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' run)
ok "a macOS run already pending on arrival: thread stop exits 2 with no cancel call" "[ $rc = 2 ] && grep -q 'unresolved review threads: 1:' '$T/out' && [ ! -s '$STUB_LOG.cancel' ]"

# 5. The status names a different run than the recorded one: exit 2 and no cancel call.
pms_pol
fresh_claim
rm -f "$T/macos-count"
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 FACTORY_THREAD_POLL_SECONDS=0 \
  STUB_THREADS_OPEN_AFTER=1 STUB_MACOS_STATUS=pending STUB_MACOS_NONE_READS=1 STUB_MACOS_COUNTER="$T/macos-count" \
  STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' \
  STUB_MACOS_URL_SWITCH_AFTER=2 STUB_MACOS_REPLACEMENT_URL='https://github.com/acme/test-app/actions/runs/777777' run)
ok "a replacement run behind the status is never cancelled as this merge's own" "[ $rc = 2 ] && grep -q 'unresolved review threads: 1:' '$T/out' && [ ! -s '$STUB_LOG.cancel' ] && grep -q 'run 777777 .* is not the run 424242 this merge started, leaving it alone' '$T/out'"

# 6. The macOS side already passed and only Linux is pending: exit 2 and no cancel call.
pms_pol
fresh_claim
rm -f "$T/d862-updated" "$T/d862-updated.count"
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 FACTORY_THREAD_POLL_SECONDS=0 STUB_THREADS_OPEN=1 \
  STUB_ON_UPDATE_BRANCH="$T/d862-updated.sh" STUB_CHECKS_UPDATE_MARKER="$T/d862-updated" STUB_CHECKS_AFTER_UPDATE_PENDING=10 \
  STUB_MACOS_STATUS=success run)
ok "macOS already passed with only Linux pending: thread stop exits 2 and makes no cancel call" "[ $rc = 2 ] && grep -q 'unresolved review threads: 1:' '$T/out' && [ ! -s '$STUB_LOG.cancel' ]"

# 7. The head moves in the same round as a new thread: exit 6 wins and no cancel call is made.
pms_pol
fresh_claim
rm -f "$T/macos-count"
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 FACTORY_THREAD_POLL_SECONDS=0 STUB_THREADS_OPEN=1 \
  STUB_THREADS_MOVE_HEAD_ON=1 STUB_THREADS_MOVED_TO=def456 \
  STUB_MACOS_STATUS=pending STUB_MACOS_NONE_READS=1 STUB_MACOS_COUNTER="$T/macos-count" \
  STUB_MACOS_TARGET_URL='https://github.com/acme/test-app/actions/runs/424242' run)
ok "a head move in the same round as a new thread exits 6 and never cancels the run" "[ $rc = 6 ] && grep -q 'head moved from abc123 to def456 while waiting for tests macOS' '$T/out' && ! grep -q 'unresolved review threads' '$T/out' && [ ! -s '$STUB_LOG.cancel' ]"

# 8. A failed read and a malformed answer do not stop the wait: one output and log line per failed read and the merge
#    completes.
pms_pol
fresh_claim
rm -f "$T/macos-count"
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 FACTORY_THREAD_POLL_SECONDS=0 STUB_THREADS_FAIL_ON=1 STUB_THREADS_MALFORMED_ON=2 \
  STUB_MACOS_STATUS=success STUB_MACOS_PENDING_READS=3 STUB_MACOS_COUNTER="$T/macos-count" run)
ok "a failed list read and a malformed answer keep the wait going and the merge completes" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && ! grep -q 'NEEDS HUMAN' '$T/out'"
ok "each failed or malformed list read logs one output line and one log line" "[ \$(grep -c 'could not read the review threads of PR 5 while waiting, still waiting' '$T/out') = 2 ] && [ \$(grep -c 'could not read the review threads of PR 5 while waiting, still waiting' '$SF/logs/factory.jsonl') = 2 ]"

# 9. Every list read fails and the final count read reports one thread: no merge, exit 2 from verify_common.
pms_pol
fresh_claim
rm -f "$T/macos-count"
rc=$(STUB_APPROVED=1 GH_TRY_FAST=1 FACTORY_THREAD_POLL_SECONDS=0 STUB_THREADS_FAIL_ALWAYS=1 \
  STUB_UNRESOLVED_THREADS=1 STUB_UNRESOLVED_AFTER_COUNT=2 \
  STUB_MACOS_STATUS=success STUB_MACOS_PENDING_READS=2 STUB_MACOS_COUNTER="$T/macos-count" run)
ok "all list reads failing still leaves the final check to block with exit 2" "[ $rc = 2 ] && grep -q 'unresolved review threads: 1' '$T/out' && ! grep -q 'DRY_MERGE' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
ok "the wait logged its failed list reads before the final check blocked" "grep -q 'could not read the review threads of PR 5 while waiting, still waiting' '$SF/logs/factory.jsonl'"

# 10. No preMergeStatus: no list query is made even with a zero poll interval.
set_repo_pol '.enabled=true | .merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | del(.repositories["Test App"].preMergeStatus, .repositories["Test App"].preMergeStatusLabel, .repositories["Test App"].preMergeStatusWaitMinutes)'
fresh_claim
rc=$(DRY_MERGE=1 STUB_APPROVED=1 GH_TRY_FAST=1 FACTORY_THREAD_POLL_SECONDS=0 run)
ok "without preMergeStatus no review thread list query is made" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && ! grep -q 'pageInfo{hasNextPage endCursor}' '$STUB_LOG' && ! grep -q 'could not read the review threads' '$SF/logs/factory.jsonl'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
