#!/bin/bash
# tests/approval-suite.sh [REPO_DIR]
# Runs bin/clear-approval.sh and bin/approvals.sh against stub gh and orca in a fake HOME (deleted at the end).
# Covers each acceptance case: a diff-changing head clears merge-approved, adds awaiting-merge-approval and comments;
# a base-only update that leaves the PR's own change unchanged keeps merge-approved; no merge-approved label is a
# no-op; an unreadable diff is a no-op (never a false clear). Real tools and network untouched.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-approval-suite.XXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co"; export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SF="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
gh_head() { if [ -f "$STUB_HEAD_FILE" ]; then cat "$STUB_HEAD_FILE"; else echo abc123; fi; }
gh_shift() { printf 'diff --git a/f.py b/f.py\n--- a/f.py\n+++ b/f.py\n@@ -%s,7 +%s,7 @@ %s\n context1\n context2\n context3\n-enabled = False\n+enabled = True\n context4\n context5\n context6\n' "$1" "$1" "$2"; }
gh_base_insert_before() { printf 'diff --git a/f.py b/f.py\n--- a/f.py\n+++ b/f.py\n@@ -0,0 +1,49 @@\n'; i=1; while [ "$i" -le 49 ]; do echo "+# added line $i"; i=$((i+1)); done; }
case "$*" in
  *"--json labels "*) if [ "$STUB_HAS_APPROVED" = 1 ]; then echo '{"labels":["merge-approved"]}'; else echo '{"labels":[]}'; fi; exit 0;;
  *"--json state "*) echo '{"state":"open"}'; exit 0;;
  *"--json headRefOid"*) echo "{\"headSha\":\"$(gh_head)\"}"; exit 0;;
  "api -H"*"/compare/"*)
    if [[ "$*" == *"/compare/oldmb...newmb"* ]]; then
      [ "${STUB_BASE_DIFF:-}" = insert-before ] && gh_base_insert_before
      exit 0
    fi
    if [[ "$*" == *"...${STUB_OLD_HEAD:-abc123}"* ]]; then d="${STUB_COMPARE_OLD:-same}"; else d="${STUB_COMPARE_NEW:-same}"; fi
    case "$d" in
      fail) exit 1;;
      empty) exit 0;;
      shift-a) gh_shift 1 'def one():'; exit 0;;
      shift-b) gh_shift 50 'def one():'; exit 0;;
      changed) printf 'diff --git a c\n'; exit 0;;
      *) printf 'diff --git a b\n'; exit 0;;
    esac;;
  "api repos/"*"/compare/"*"--jq .merge_base_commit.sha"*)
    if [[ "$*" == *"...${STUB_OLD_HEAD:-abc123}"* ]]; then echo "${STUB_OLD_MB:-oldmb}"; else echo "${STUB_NEW_MB:-newmb}"; fi; exit 0;;
  "api repos/"*"/compare/"*"--jq .files"*)
    for f in ${STUB_BASE_FILES:-}; do echo "$f"; done; exit 0;;
  "pr diff"*)
    case "${STUB_DIFF:-same}" in
      fail) echo "gh: simulated diff read failure" >&2; exit 1;;
      shift-a) gh_shift 1 'def one():'; exit 0;;
      shift-b) gh_shift 50 'def one():'; exit 0;;
      changed) printf 'diff --git a c\n'; exit 0;;
      *) printf 'diff --git a b\n'; exit 0;;
    esac;;
  "pr edit"*|"pr comment"*|"label create"*|"label list"*) exit 0;;
esac
exit 0
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
echo '{"result":{"issue":{"identifier":"ENG-1","title":"Test","labels":[]}}}'
exit 0
EOS
chmod +x "$T/stub/"*
export STUB_LOG="$T/calls" STUB_HEAD_FILE="$T/head" STUB_HAS_APPROVED=0 STUB_DIFF=same
git init -q -b main "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=w CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null >/dev/null 2>&1
jq '.enabled=true | .merge.allowBotMerge=false' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
ST="$SF/state/claims/test-app/ENG-1/state.json"
mkdir -p "$(dirname "$ST")"
. "$D/bin/diff-checks.sh"
printf 'diff --git a b\n' > "$T/same.diff"; diff_fingerprints "$T/same.diff"; SAME_PID=$PATCH_ID; SAME_SHAPE=$PATCH_SHAPE
SAME_SHA=$(shasum -a 256 < "$T/same.diff" | cut -c1-16)
printf 'diff --git a/f.py b/f.py\n--- a/f.py\n+++ b/f.py\n@@ -1,7 +1,7 @@ def one():\n context1\n context2\n context3\n-enabled = False\n+enabled = True\n context4\n context5\n context6\n' > "$T/shift.diff"
diff_fingerprints "$T/shift.diff"; SHIFT_PID=$PATCH_ID; SHIFT_SHAPE=$PATCH_SHAPE
claim() { # HEAD DIFF_SHA PATCH_ID PATCH_SHAPE
  jq -n --arg h "$1" --arg ds "$2" --arg p "$3" --arg sh "$4" \
    '{issue:"ENG-1",stage:"awaiting-approval",reviewApproved:true,prNumber:5,repo:"acme/test-app",awaitingSince:"2026-01-01T00:00:00Z",awaitingHead:$h,awaitingDiffSha:$ds,awaitingPatchId:$p,awaitingPatchShape:$sh}' > "$ST"
}
run() { : > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"; GH_TRY_FAST=1 "$SF/bin/clear-approval.sh" ENG-1 5 > "$T/out" 2>&1 </dev/null; echo $?; }
unset STUB_COMPARE_OLD STUB_COMPARE_NEW STUB_BASE_FILES STUB_BASE_DIFF

echo "--- diff-changing head clears the stale approval"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed run)
ok "a diff-changing head exits 0" "[ $rc = 0 ]"
ok "it removes merge-approved" "grep -q -- '--remove-label merge-approved' '$STUB_LOG'"
ok "it adds awaiting-merge-approval" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
ok "it posts a comment saying the code changed after approval and to approve again" "grep -q '^gh pr comment 5 ' '$STUB_LOG' && grep -q 'changed after approval' '$STUB_LOG' && grep -qi 'approve again' '$STUB_LOG'"
ok "it logs the cleared approval and prints why" "grep -q 'approval cleared: PR diff changed' '$SF/logs/factory.jsonl' && grep -q 'cleared merge-approved' '$T/out'"
ok "the removal command is issued before the add" "awk '/--remove-label merge-approved/{r=NR} /--add-label awaiting-merge-approval/{a=NR} END{exit !(r && a && r<a)}' '$STUB_LOG'"

echo "--- unchanged head and diff keeps the approval"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo abc123 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=same run)
ok "unchanged diff is a no-op" "[ $rc = 0 ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q '^gh pr comment' '$STUB_LOG'"

echo "--- base-only update keeps merge-approved"
claim abc123 "$SAME_SHA" "$SHIFT_PID" "$SHIFT_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_COMPARE_OLD=shift-a STUB_COMPARE_NEW=shift-b STUB_BASE_FILES=f.py STUB_BASE_DIFF=insert-before run)
ok "base-only move with matching patch id and shape keeps the approval" "[ $rc = 0 ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q '^gh pr comment' '$STUB_LOG' && ! grep -q 'cleared merge-approved' '$T/out'"
ok "base-only move checked the old and new compare diffs, merge-bases and base-window diff" "grep -q 'compare/main...abc123' '$STUB_LOG' && grep -q 'compare/main...def456' '$STUB_LOG' && grep -q 'compare/oldmb...newmb' '$STUB_LOG' && grep -q 'vnd.github.v3.diff' '$STUB_LOG'"

echo "--- no merge-approved label is a no-op"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=0 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed run)
ok "without merge-approved nothing is edited, commented or read further" "[ $rc = 0 ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q '^gh pr comment' '$STUB_LOG' && ! grep -q 'pr diff' '$STUB_LOG'"

echo "--- unreadable diff is a no-op"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=fail STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed run)
ok "an unreadable current diff never clears the approval (exit 0, no labels or comment)" "[ $rc = 0 ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q '^gh pr comment' '$STUB_LOG'"

echo "--- approvals.sh wiring"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
: > "$STUB_LOG"
STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed GH_TRY_FAST=1 FACTORY_PROJECT="Test App" "$SF/bin/approvals.sh" --dry > "$T/dry-out" 2>&1 </dev/null
ok "approvals.sh --dry reports WOULD clear without changing labels or comments" "grep -q 'WOULD clear merge-approved' '$T/dry-out' && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q '^gh pr comment' '$STUB_LOG'"
: > "$STUB_LOG"
STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed GH_TRY_FAST=1 FACTORY_PROJECT="Test App" "$SF/bin/approvals.sh" > "$T/out" 2>&1 </dev/null; rc=$?
ok "approvals.sh clears a stale approval at sweep start" "[ $rc = 0 ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && grep -q '^gh pr comment 5 ' '$STUB_LOG'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
