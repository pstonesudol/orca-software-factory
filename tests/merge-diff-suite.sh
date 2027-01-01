#!/bin/bash
# shellcheck disable=SC2034,SC2154
# tests/merge-diff-suite.sh [REPO_DIR]
# Diff unit tests and the clean base merge end to end cases.
# Stubbed suite for bin/merge.sh; uses the shared stubs and fixture in tests/merge-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/merge-lib.sh"

set_repo_pol '.merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | del(.repositories["Test App"].preMergeStatus, .repositories["Test App"].preMergeStatusLabel) | .repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=2'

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


echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
