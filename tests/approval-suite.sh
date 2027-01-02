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
gh_ctx_shift() { printf 'diff --git a/f.py b/f.py\n--- a/f.py\n+++ b/f.py\n@@ -%s,4 +%s,4 @@\n ctx13\n-enabled = False\n+enabled = True\n ctx14\n ctx15\n' "$1" "$1"; }
gh_pr74_old() { printf 'diff --git a/README.md b/README.md\n--- a/README.md\n+++ b/README.md\n@@ -27,7 +27,7 @@ See [docs/INIT.md](docs/INIT.md) for the step-by-step install and [docs/GUIDE.md\n line one\n line two\n line three\n-old label line\n+new label line\n line four\n line five\n line six\n'; }
gh_pr74_new() { printf 'diff --git a/README.md b/README.md\n--- a/README.md\n+++ b/README.md\n@@ -27,7 +27,7 @@ See [setup/INSTALL.md](setup/INSTALL.md) for the step-by-step install and [docs/\n line one\n line two\n line three\n-old label line\n+new label line\n line four\n line five\n line six\n'; }
gh_diff() { case "${1:-same}" in changed) printf 'diff --git a c\n';; shift-a) gh_shift 1 'def one():';; shift-b) gh_shift 50 'def one():';; ctx-shift-a) gh_ctx_shift 13;; ctx-shift-b) gh_ctx_shift 14;; pr74-old) gh_pr74_old;; pr74-new) gh_pr74_new;; *) printf 'diff --git a b\n';; esac; }
gh_base_insert_before() { printf 'diff --git a/f.py b/f.py\n--- a/f.py\n+++ b/f.py\n@@ -0,0 +1,49 @@\n'; i=1; while [ "$i" -le 49 ]; do echo "+# added line $i"; i=$((i+1)); done; }
gh_base_trailing_context_insert() { printf 'diff --git a/f.py b/f.py\n--- a/f.py\n+++ b/f.py\n@@ -11,5 +11,6 @@\n-old11\n+new11a\n+new11b\n ctx12\n ctx13\n ctx14\n ctx15\n'; }
lbl_init() { [ -f "$STUB_LABELS_FILE" ] || { if [ "${STUB_HAS_APPROVED:-0}" = 1 ]; then printf 'merge-approved\n' > "$STUB_LABELS_FILE"; else : > "$STUB_LABELS_FILE"; fi; }; }
should_fail_remove() {
  case "${STUB_REMOVE_FAIL:-0}" in
    0) return 1;;
    always) return 0;;
    *) n=$(cat "$STUB_REMOVE_COUNT" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$STUB_REMOVE_COUNT"; [ "$n" -le "$STUB_REMOVE_FAIL" ];;
  esac
}
should_fail_add() {
  case "${STUB_ADD_FAIL:-0}" in
    0) return 1;;
    always) return 0;;
    *) n=$(cat "$STUB_ADD_COUNT" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$STUB_ADD_COUNT"; [ "$n" -le "$STUB_ADD_FAIL" ];;
  esac
}
should_fail_swap() {
  case "${STUB_SWAP_FAIL:-0}" in
    0) return 1;;
    always) return 0;;
    *) n=$(cat "$STUB_SWAP_COUNT" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$STUB_SWAP_COUNT"; [ "$n" -le "$STUB_SWAP_FAIL" ];;
  esac
}
should_fail_comment() {
  case "${STUB_COMMENT_FAIL:-0}" in
    0) return 1;;
    always) return 0;;
    *) n=$(cat "$STUB_COMMENT_COUNT" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$STUB_COMMENT_COUNT"; [ "$n" -le "$STUB_COMMENT_FAIL" ];;
  esac
}
case "$*" in
  *"--json labels "*)
    if [ "${STUB_LABELS_FAIL:-0}" = 1 ]; then echo "gh: simulated labels read failure" >&2; exit 1; fi
    lbl_init
    printf '{"labels":%s}\n' "$(jq -Rn '[inputs]' < "$STUB_LABELS_FILE")"
    exit 0;;
  *"--json state "*) printf '{"state":"%s"}\n' "${STUB_PR_STATE:-open}"; exit 0;;
  *"--json headRefOid"*)
    if [ "${STUB_HEAD_READ_FAIL:-0}" = 1 ]; then echo "gh: simulated head read failure" >&2; exit 1; fi
    echo "{\"headSha\":\"$(gh_head)\"}"; exit 0;;
  "api -H"*"/compare/"*)
    if [[ "$*" == *"/compare/oldmb...newmb"* ]]; then
      [ "${STUB_BASE_DIFF:-}" = insert-before ] && gh_base_insert_before
      [ "${STUB_BASE_DIFF:-}" = trailing-context-insert ] && gh_base_trailing_context_insert
      exit 0
    fi
    if [[ "$*" == *"...${STUB_OLD_HEAD:-abc123}"* ]]; then d="${STUB_COMPARE_OLD:-same}"; else d="${STUB_COMPARE_NEW:-same}"; fi
    case "$d" in
      fail) exit 1;;
      refused) exit 2;;
      empty) exit 0;;
      shift-a) gh_shift 1 'def one():'; exit 0;;
      shift-b) gh_shift 50 'def one():'; exit 0;;
      ctx-shift-a) gh_ctx_shift 13; exit 0;;
      ctx-shift-b) gh_ctx_shift 14; exit 0;;
      pr74-old) gh_pr74_old; exit 0;;
      pr74-new) gh_pr74_new; exit 0;;
      changed) printf 'diff --git a c\n'; exit 0;;
      *) printf 'diff --git a b\n'; exit 0;;
    esac;;
  "api repos/"*"/compare/"*"--jq .merge_base_commit.sha"*)
    if [[ "$*" == *"...${STUB_OLD_HEAD:-abc123}"* ]]; then echo "${STUB_OLD_MB:-oldmb}"; else echo "${STUB_NEW_MB:-newmb}"; fi; exit 0;;
  "api repos/"*"/compare/"*"--jq .files"*)
    for f in ${STUB_BASE_FILES:-}; do echo "$f"; done; exit 0;;
  "api repos/"*"/comments"*)
    [ "${STUB_COMMENTS_FAIL:-0}" = 1 ] && { echo "gh: simulated comments read failure" >&2; exit 1; }
    if [ "${STUB_COMMENTS_FAIL_ONCE:-0}" = 1 ]; then
      n=$(cat "$STUB_COMMENTS_FAIL_COUNT" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$STUB_COMMENTS_FAIL_COUNT"
      [ "$n" -le 1 ] && { echo "gh: simulated comments read failure" >&2; exit 1; }
    fi
    [ "${STUB_NOREVIEW:-0}" = 1 ] && exit 0
    _review_head=${STUB_REVIEW_HEAD:-$(gh_head)}
    echo "{\"id\":1,\"author\":\"owner\",\"authorIsBot\":false,\"body\":\"<!-- factory-review:v1 head=${_review_head} diff=$(gh_diff "${STUB_REVIEW_DIFF:-same}" | shasum -a 256 | cut -c1-16) verdict=${STUB_VERDICT:-APPROVED} -->\",\"createdAt\":\"2026-01-01T00:00:00Z\"}"
    exit 0;;
  "pr diff"*)
    case "${STUB_DIFF:-same}" in
      fail) echo "gh: simulated diff read failure" >&2; exit 1;;
      *) gh_diff "${STUB_DIFF:-same}"; exit 0;;
    esac;;
  "pr edit"*)
    lbl_init
    args="$*"
    has_add=0; has_remove=0
    case "$args" in *"--add-label "*) has_add=1;; esac
    case "$args" in *"--remove-label "*) has_remove=1;; esac
    if [ "$has_add" = 1 ] && [ "$has_remove" = 1 ]; then
      # A single label-swap call (--add-label and --remove-label together): one failure knob for the whole
      # call, plus STUB_SWAP_PARTIAL to reproduce a swap that removes but does not add (gh's own two label
      # operations behind one CLI invocation do not have to both land).
      if should_fail_swap; then echo "gh: simulated label swap failure" >&2; exit 1; fi
      add_name=$(expr "$args" : '.*--add-label \([^ ]*\)')
      rm_name=$(expr "$args" : '.*--remove-label \([^ ]*\)')
      grep -vx -- "$rm_name" "$STUB_LABELS_FILE" > "$STUB_LABELS_FILE.tmp" || true
      mv "$STUB_LABELS_FILE.tmp" "$STUB_LABELS_FILE"
      if [ "${STUB_SWAP_PARTIAL:-0}" != 1 ]; then
        grep -qx -- "$add_name" "$STUB_LABELS_FILE" || printf '%s\n' "$add_name" >> "$STUB_LABELS_FILE"
      fi
    elif [ "$has_remove" = 1 ]; then
      if should_fail_remove; then echo "gh: simulated label removal failure" >&2; exit 1; fi
      name=${args##*--remove-label }
      grep -vx -- "$name" "$STUB_LABELS_FILE" > "$STUB_LABELS_FILE.tmp" || true
      mv "$STUB_LABELS_FILE.tmp" "$STUB_LABELS_FILE"
    elif [ "$has_add" = 1 ]; then
      if should_fail_add; then echo "gh: simulated label add failure" >&2; exit 1; fi
      name=${args##*--add-label }
      grep -qx -- "$name" "$STUB_LABELS_FILE" || printf '%s\n' "$name" >> "$STUB_LABELS_FILE"
    fi
    exit 0;;
  "pr comment"*)
    if should_fail_comment; then echo "gh: simulated comment post failure" >&2; exit 1; fi
    exit 0;;
  "label create"*|"label list"*) exit 0;;
esac
exit 0
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "terminal show") echo '{"ok":true,"result":{"terminal":{"handle":"term_a","connected":true,"writable":true}}}'; exit 0;;
  "terminal create") echo '{"ok":true,"result":{"terminal":{"handle":"term_a"}}}'; exit 0;;
  "orchestration worker-list")
    [ "${STUB_WORKER_LIST_FAIL:-0}" = 1 ] && exit 1
    if [ -n "${STUB_WORKER_LIST_RAW:-}" ]; then printf '%s\n' "$STUB_WORKER_LIST_RAW"; exit 0; fi
    if [ -n "${STUB_WORKER_LIST:-}" ]; then printf '%s\n' "$STUB_WORKER_LIST"; exit 0; fi
    printf '{"ok":true,"result":{"workers":[],"scope":{"source":"all"},"nextCursor":null}}\n'; exit 0;;
esac
echo '{"result":{"issue":{"identifier":"ENG-1","title":"Test","labels":[]}}}'
exit 0
EOS
chmod +x "$T/stub/"*
export STUB_LOG="$T/calls" STUB_HEAD_FILE="$T/head" STUB_HAS_APPROVED=0 STUB_DIFF=same STUB_LABELS_FILE="$T/labels" STUB_REMOVE_COUNT="$T/remove-count" STUB_ADD_COUNT="$T/add-count" STUB_SWAP_COUNT="$T/swap-count" STUB_COMMENT_COUNT="$T/comment-count" STUB_COMMENTS_FAIL_COUNT="$T/comments-fail-count"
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
printf 'diff --git a/README.md b/README.md\n--- a/README.md\n+++ b/README.md\n@@ -27,7 +27,7 @@ See [docs/INIT.md](docs/INIT.md) for the step-by-step install and [docs/GUIDE.md\n line one\n line two\n line three\n-old label line\n+new label line\n line four\n line five\n line six\n' > "$T/pr74.diff"
diff_fingerprints "$T/pr74.diff"; PR74_PID=$PATCH_ID; PR74_SHAPE=$PATCH_SHAPE
printf 'diff --git a/f.py b/f.py\n--- a/f.py\n+++ b/f.py\n@@ -13,4 +13,4 @@\n ctx13\n-enabled = False\n+enabled = True\n ctx14\n ctx15\n' > "$T/ctx.diff"
diff_fingerprints "$T/ctx.diff"; CTX_PID=$PATCH_ID; CTX_SHAPE=$PATCH_SHAPE
claim() { # HEAD DIFF_SHA PATCH_ID PATCH_SHAPE
  jq -n --arg h "$1" --arg ds "$2" --arg p "$3" --arg sh "$4" \
    '{issue:"ENG-1",stage:"awaiting-approval",reviewApproved:true,prNumber:5,repo:"acme/test-app",awaitingSince:"2026-01-01T00:00:00Z",awaitingHead:$h,awaitingDiffSha:$ds,awaitingPatchId:$p,awaitingPatchShape:$sh}' > "$ST"
}
claim_nobase() { # HEAD: a claim in stage review with no awaiting baseline
  jq -n --arg h "$1" '{issue:"ENG-1",stage:"review",reviewApproved:true,prNumber:5,repo:"acme/test-app"}' > "$ST"
}
clear_review() { jq '.reviewApproved=false' "$ST" > "$ST.tmp" && mv "$ST.tmp" "$ST"; }
run() { : > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"; rm -f "$STUB_LABELS_FILE" "$STUB_REMOVE_COUNT" "$STUB_ADD_COUNT" "$STUB_SWAP_COUNT" "$STUB_COMMENT_COUNT" "$STUB_COMMENTS_FAIL_COUNT"; GH_TRY_FAST=1 "$SF/bin/clear-approval.sh" ENG-1 5 > "$T/out" 2>&1 </dev/null; echo $?; }
run_dry() { : > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"; rm -f "$STUB_LABELS_FILE" "$STUB_REMOVE_COUNT" "$STUB_ADD_COUNT" "$STUB_SWAP_COUNT" "$STUB_COMMENT_COUNT" "$STUB_COMMENTS_FAIL_COUNT"; GH_TRY_FAST=1 "$SF/bin/clear-approval.sh" --dry ENG-1 5 > "$T/out" 2>&1 </dev/null; echo $?; }
unset STUB_COMPARE_OLD STUB_COMPARE_NEW STUB_BASE_FILES STUB_BASE_DIFF

echo "--- diff-changing head clears the stale approval"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed run)
ok "a diff-changing head exits 0" "[ $rc = 0 ]"
ok "it removes merge-approved" "grep -q -- '--remove-label merge-approved' '$STUB_LOG'"
ok "it adds awaiting-merge-approval" "grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG'"
ok "it posts a comment saying the code changed after approval and to approve again" "grep -q '^gh pr comment 5 ' '$STUB_LOG' && grep -q 'changed after approval' '$STUB_LOG' && grep -qi 'approve again' '$STUB_LOG'"
ok "it logs the cleared approval and prints why" "grep -q 'approval cleared: PR diff changed' '$SF/logs/factory.jsonl' && grep -q 'cleared merge-approved' '$T/out'"
ok "the clear comment and log name the reason (patch id differs)" "grep -q 'reason: patch id differs' '$STUB_LOG' && grep -q 'approval cleared: PR diff changed (patch id differs) (PR 5)' '$SF/logs/factory.jsonl'"
ok "the clear is a single label-swap call, not separate remove and add calls" "[ \$(grep -c -- 'pr edit 5 -R acme/test-app --add-label awaiting-merge-approval --remove-label merge-approved' '$STUB_LOG') = 1 ]"

echo "--- unchanged head and diff keeps the approval"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo abc123 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=same run)
ok "unchanged diff is a no-op" "[ $rc = 0 ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q '^gh pr comment' '$STUB_LOG'"

echo "--- base-only update keeps merge-approved"
claim abc123 "$SAME_SHA" "$SHIFT_PID" "$SHIFT_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_COMPARE_OLD=shift-a STUB_COMPARE_NEW=shift-b STUB_BASE_FILES=f.py STUB_BASE_DIFF=insert-before run)
ok "base-only move with matching patch id and shape keeps the approval" "[ $rc = 0 ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q '^gh pr comment' '$STUB_LOG' && ! grep -q 'cleared merge-approved' '$T/out'"
ok "base-only move checked the old and new compare diffs, merge-bases and base-window diff" "grep -q 'compare/main...abc123' '$STUB_LOG' && grep -q 'compare/main...def456' '$STUB_LOG' && grep -q 'compare/oldmb...newmb' '$STUB_LOG' && grep -q 'vnd.github.v3.diff' '$STUB_LOG'"

echo "--- base-only move that changes only hunk section context keeps merge-approved without rewriting the baseline"
claim abc123 "$SAME_SHA" "$PR74_PID" "$PR74_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_COMPARE_OLD=pr74-old STUB_COMPARE_NEW=pr74-new STUB_BASE_FILES=README.md run)
ok "PR 74 shape case keeps the approval and posts no void comment" "[ $rc = 0 ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q '^gh pr comment' '$STUB_LOG' && ! grep -q 'cleared merge-approved' '$T/out'"
ok "PR 74 shape case leaves the awaiting baseline untouched" "jq -e --arg ds '$SAME_SHA' --arg p '$PR74_PID' --arg sh '$PR74_SHAPE' '.awaitingDiffSha==\$ds and .awaitingHead==\"abc123\" and .awaitingPatchId==\$p and .awaitingPatchShape==\$sh and .awaitingSince==\"2026-01-01T00:00:00Z\"' '$ST' >/dev/null"

echo "--- base-only move with the PR hunk in a base hunk's trailing context keeps merge-approved without rewriting the baseline"
claim abc123 "$SAME_SHA" "$CTX_PID" "$CTX_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_COMPARE_OLD=ctx-shift-a STUB_COMPARE_NEW=ctx-shift-b STUB_BASE_FILES=f.py STUB_BASE_DIFF=trailing-context-insert run)
ok "trailing-context net shift keeps the approval and posts no void comment" "[ $rc = 0 ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q '^gh pr comment' '$STUB_LOG' && ! grep -q 'cleared merge-approved' '$T/out'"
ok "trailing-context net shift leaves the awaiting baseline untouched" "jq -e --arg ds '$SAME_SHA' --arg p '$CTX_PID' --arg sh '$CTX_SHAPE' '.awaitingDiffSha==\$ds and .awaitingHead==\"abc123\" and .awaitingPatchId==\$p and .awaitingPatchShape==\$sh and .awaitingSince==\"2026-01-01T00:00:00Z\"' '$ST' >/dev/null"

echo "--- without merge-approved the approval block does nothing (the review void still runs)"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=0 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed STUB_REVIEW_HEAD=abc123 STUB_REVIEW_DIFF=same run)
ok "without merge-approved no labels are edited and merge-approved stays absent" "[ $rc = 0 ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -qx merge-approved '$STUB_LABELS_FILE' 2>/dev/null"
ok "without merge-approved there is no approval-cleared comment or log line" "! grep -q 'changed after approval' '$STUB_LOG' && ! grep -q 'approval cleared' '$SF/logs/factory.jsonl' && ! grep -q 'cleared merge-approved' '$T/out'"
ok "with a stale marker the review is the only void and nothing else is commented" "[ \$(grep -c '^gh pr comment 5 ' '$STUB_LOG') = 1 ] && grep -q 'own code changed after the review' '$STUB_LOG' && jq -e '.reviewApproved == false' '$ST' >/dev/null && grep -q 'review void: the PR own change differs from the reviewed head' '$SF/logs/factory.jsonl'"

echo "--- unreadable diff is a no-op"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=fail STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed run)
ok "an unreadable current diff never clears the approval (exit 0, no labels or comment)" "[ $rc = 0 ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q '^gh pr comment' '$STUB_LOG'"

echo "--- failed label swap does not announce a clear"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed STUB_SWAP_FAIL=always run)
ok "a failed swap exits 0 without posting the cleared comment or log line" "[ $rc = 0 ] && ! grep -q '^gh pr comment' '$STUB_LOG' && ! grep -q 'approval cleared' '$SF/logs/factory.jsonl' && ! grep -q 'cleared merge-approved' '$T/out'"
ok "a failed swap prints and logs the failure" "grep -q 'failed to clear merge-approved' '$T/out' && grep -q 'failed to clear merge-approved' '$SF/logs/factory.jsonl'"
ok "a failed swap leaves the approval label, awaiting label and baseline untouched" "grep -qx merge-approved '$STUB_LABELS_FILE' && ! grep -qx awaiting-merge-approval '$STUB_LABELS_FILE' && jq -e --arg ds '$SAME_SHA' '.awaitingDiffSha==\$ds and .awaitingHead==\"abc123\" and .awaitingSince==\"2026-01-01T00:00:00Z\"' '$ST' >/dev/null"

echo "--- transient label swap failure is retried"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed STUB_SWAP_FAIL=1 run)
ok "a transient swap failure is retried until the labels change and the clear is announced" "[ $rc = 0 ] && [ \$(grep -c -- '--add-label awaiting-merge-approval --remove-label merge-approved' '$STUB_LOG') -ge 2 ] && ! grep -qx merge-approved '$STUB_LABELS_FILE' && grep -qx awaiting-merge-approval '$STUB_LABELS_FILE' && grep -q '^gh pr comment 5 ' '$STUB_LOG' && grep -q 'cleared merge-approved' '$T/out'"

echo "--- a swap that removes but does not add is restored on a later sweep"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed STUB_SWAP_PARTIAL=1 run)
ok "a swap that does not add still clears merge-approved and records awaitingLabelPending" "[ $rc = 0 ] && ! grep -qx merge-approved '$STUB_LABELS_FILE' && ! grep -qx awaiting-merge-approval '$STUB_LABELS_FILE' && jq -e '.awaitingLabelPending == true' '$ST' >/dev/null && grep -q 'failed to add awaiting-merge-approval' '$SF/logs/factory.jsonl'"
: > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"
STUB_HAS_APPROVED=0 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed GH_TRY_FAST=1 "$SF/bin/clear-approval.sh" ENG-1 5 > "$T/out" 2>&1 </dev/null; rc=$?
ok "the next sweep adds the awaiting label even though merge-approved is already absent" "[ $rc = 0 ] && grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && grep -qx awaiting-merge-approval '$STUB_LABELS_FILE' && jq -e '.awaitingLabelPending == false' '$ST' >/dev/null"
ok "the restoration sweep does not remove labels or post another comment" "! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q '^gh pr comment' '$STUB_LOG' && grep -q 'restored awaiting-merge-approval' '$SF/logs/factory.jsonl'"

echo "--- re-approval on the new head is not cleared by the next sweep"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
printf 'diff --git a c\n' > "$T/changed.diff"; diff_fingerprints "$T/changed.diff"; CHANGED_PID=$PATCH_ID; CHANGED_SHAPE=$PATCH_SHAPE
CHANGED_SHA=$(shasum -a 256 < "$T/changed.diff" | cut -c1-16)
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed run)
ok "clearing a stale approval refreshes the baseline to the new head, diff sha and patch fingerprints" "[ $rc = 0 ] && jq -e --arg ds '$CHANGED_SHA' --arg pid '$CHANGED_PID' --arg sh '$CHANGED_SHAPE' '.awaitingDiffSha==\$ds and .awaitingHead==\"def456\" and .awaitingPatchId==\$pid and .awaitingPatchShape==\$sh' '$ST' >/dev/null"
ok "clearing a stale approval advances awaitingSince" "jq -e '.awaitingSince != \"2026-01-01T00:00:00Z\" and .awaitingSince > \"2026-01-01T00:00:00Z\"' '$ST' >/dev/null"
: > "$STUB_LOG"; rm -f "$STUB_LABELS_FILE" "$STUB_REMOVE_COUNT"
STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed GH_TRY_FAST=1 FACTORY_PROJECT="Test App" "$SF/bin/approvals.sh" > "$T/out" 2>&1 </dev/null; rc=$?
ok "the next approvals.sh sweep keeps the fresh approval on the new head" "[ $rc = 0 ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q '^gh pr comment' '$STUB_LOG' && grep -qx merge-approved '$STUB_LABELS_FILE' && grep -q 'waiting for manual merge' '$T/out'"

echo "--- diff-changing head voids the recorded review"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=0 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed STUB_REVIEW_HEAD=abc123 STUB_REVIEW_DIFF=same run)
ok "a diff-changing head sets reviewApproved false on the claim" "[ $rc = 0 ] && jq -e '.reviewApproved == false' '$ST' >/dev/null"
ok "it posts one comment saying the PR own code changed after review and a new review is needed" "[ \$(grep -c '^gh pr comment 5 ' '$STUB_LOG') = 1 ] && grep -q 'own code changed after the review' '$STUB_LOG' && grep -q 'a new review is needed' '$STUB_LOG'"
ok "the review void comment ends with Authored by AI" "grep '^gh pr comment 5 ' '$STUB_LOG' | grep -q 'needed\\. Authored by AI'"
ok "it logs the review void" "grep -q 'review void: the PR own change differs from the reviewed head' '$SF/logs/factory.jsonl'"

echo "--- unchanged head keeps the recorded review"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo abc123 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=0 STUB_DIFF=same STUB_REVIEW_HEAD=abc123 STUB_REVIEW_DIFF=same run)
ok "an unchanged head keeps reviewApproved true and posts no review-void comment" "[ $rc = 0 ] && jq -e '.reviewApproved == true' '$ST' >/dev/null && ! grep -q '^gh pr comment' '$STUB_LOG' && ! grep -q 'review void' '$SF/logs/factory.jsonl'"

echo "--- branch update only, reviewed diff hash unchanged, keeps the recorded review"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=0 STUB_DIFF=changed STUB_REVIEW_HEAD=abc123 STUB_REVIEW_DIFF=changed run)
ok "a branch update whose reviewed diff hash equals the current diff hash keeps reviewApproved true" "[ $rc = 0 ] && jq -e '.reviewApproved == true' '$ST' >/dev/null && ! grep -q '^gh pr comment' '$STUB_LOG' && ! grep -q 'review void' '$SF/logs/factory.jsonl'"

echo "--- base-only move keeps the recorded review"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=0 STUB_DIFF=changed STUB_COMPARE_OLD=shift-a STUB_COMPARE_NEW=shift-b STUB_BASE_FILES=f.py STUB_BASE_DIFF=insert-before STUB_REVIEW_HEAD=abc123 STUB_REVIEW_DIFF=same run)
ok "a base-only move with matching patch id and shape keeps reviewApproved true" "[ $rc = 0 ] && jq -e '.reviewApproved == true' '$ST' >/dev/null && ! grep -q '^gh pr comment' '$STUB_LOG' && ! grep -q 'review void' '$SF/logs/factory.jsonl'"
ok "the base-only review check read the compare diffs and base-window diff" "grep -q 'compare/main...abc123' '$STUB_LOG' && grep -q 'compare/main...def456' '$STUB_LOG' && grep -q 'compare/oldmb...newmb' '$STUB_LOG' && grep -q 'vnd.github.v3.diff' '$STUB_LOG'"

echo "--- unreadable comments or diff never voids the review"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=0 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed STUB_REVIEW_HEAD=abc123 STUB_REVIEW_DIFF=same STUB_COMMENTS_FAIL=1 run)
ok "an unreadable comment list exits 0, keeps reviewApproved true and posts no comment" "[ $rc = 0 ] && jq -e '.reviewApproved == true' '$ST' >/dev/null && ! grep -q '^gh pr comment' '$STUB_LOG' && ! grep -q 'review void' '$SF/logs/factory.jsonl'"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=0 STUB_DIFF=fail STUB_REVIEW_HEAD=abc123 STUB_REVIEW_DIFF=changed run)
ok "an unreadable current diff exits 0, keeps reviewApproved true and posts no comment" "[ $rc = 0 ] && jq -e '.reviewApproved == true' '$ST' >/dev/null && ! grep -q '^gh pr comment' '$STUB_LOG' && ! grep -q 'review void' '$SF/logs/factory.jsonl'"

echo "--- a transient comments read failure still voids the review"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=0 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed STUB_REVIEW_HEAD=abc123 STUB_REVIEW_DIFF=same STUB_COMMENTS_FAIL_ONCE=1 run)
ok "a comments read that fails once then succeeds still voids the review" "[ $rc = 0 ] && jq -e '.reviewApproved == false' '$ST' >/dev/null && [ \$(grep -c '^gh pr comment 5 ' '$STUB_LOG') = 1 ] && grep -q 'a new review is needed' '$STUB_LOG' && grep -q 'review void: the PR own change differs from the reviewed head' '$SF/logs/factory.jsonl'"
ok "the recovered comments read diagnostic goes to the script log, not into the state token" "grep -q 'gh call failed (attempt 1 of 3)' '$T/out'"

echo "--- a refused comparison still voids the review"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=0 STUB_DIFF=changed STUB_COMPARE_OLD=refused STUB_COMPARE_NEW=changed STUB_REVIEW_HEAD=abc123 STUB_REVIEW_DIFF=same run)
ok "a comparison the forge permanently refuses still voids the review" "[ $rc = 0 ] && jq -e '.reviewApproved == false' '$ST' >/dev/null && [ \$(grep -c '^gh pr comment 5 ' '$STUB_LOG') = 1 ] && grep -q 'a new review is needed' '$STUB_LOG' && grep -q 'review void: the PR own change differs from the reviewed head' '$SF/logs/factory.jsonl'"
ok "the refused comparison diagnostic goes to the script log" "grep -q 'permanently refused' '$T/out'"

echo "--- a failed review void comment is retried on the next sweep"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=0 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed STUB_REVIEW_HEAD=abc123 STUB_REVIEW_DIFF=same STUB_COMMENT_FAIL=always run)
ok "a failed void comment keeps reviewApproved false and records reviewVoidCommentPending" "[ $rc = 0 ] && jq -e '.reviewApproved == false and .reviewVoidCommentPending == true' '$ST' >/dev/null"
ok "a failed void comment does not announce or log the void" "! grep -q 'voided the code review' '$T/out' && ! grep -q 'review void: the PR own change differs from the reviewed head' '$SF/logs/factory.jsonl' && grep -q 'failed to post the new-review notice' '$T/out'"
rc=$(STUB_HAS_APPROVED=0 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed STUB_REVIEW_HEAD=abc123 STUB_REVIEW_DIFF=same run)
ok "the next sweep posts the pending void comment and clears reviewVoidCommentPending" "[ $rc = 0 ] && jq -e '.reviewApproved == false and .reviewVoidCommentPending == false' '$ST' >/dev/null && [ \$(grep -c '^gh pr comment 5 ' '$STUB_LOG') = 1 ] && grep -q 'a new review is needed' '$STUB_LOG' && grep -q 'voided the code review on PR 5' '$T/out' && grep -q 'review void: the PR own change differs from the reviewed head' '$SF/logs/factory.jsonl'"

echo "--- no marker or a non-approved marker is a no-op"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=0 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed STUB_NOREVIEW=1 run)
ok "no review marker leaves reviewApproved true and posts nothing" "[ $rc = 0 ] && jq -e '.reviewApproved == true' '$ST' >/dev/null && ! grep -q '^gh pr comment' '$STUB_LOG' && ! grep -q 'review void' '$SF/logs/factory.jsonl'"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=0 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed STUB_REVIEW_HEAD=abc123 STUB_REVIEW_DIFF=same STUB_VERDICT=CHANGES_REQUESTED run)
ok "a CHANGES_REQUESTED marker leaves reviewApproved true and posts nothing" "[ $rc = 0 ] && jq -e '.reviewApproved == true' '$ST' >/dev/null && ! grep -q '^gh pr comment' '$STUB_LOG' && ! grep -q 'review void' '$SF/logs/factory.jsonl'"

echo "--- a claim in stage review with no awaiting baseline still voids the review"
claim_nobase abc123; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed STUB_REVIEW_HEAD=abc123 STUB_REVIEW_DIFF=same run)
ok "the review is voided at stage review with no awaiting baseline and no label edit" "[ $rc = 0 ] && jq -e '.reviewApproved == false and .stage == \"review\"' '$ST' >/dev/null && grep -q 'a new review is needed' '$STUB_LOG' && ! grep -q -- '--remove-label' '$STUB_LOG' && ! grep -q -- '--add-label' '$STUB_LOG'"

echo "--- a second run after the review is voided is a no-op"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=0 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed STUB_REVIEW_HEAD=abc123 STUB_REVIEW_DIFF=same run)
ok "the first run voids the review with one comment" "[ $rc = 0 ] && jq -e '.reviewApproved == false' '$ST' >/dev/null && [ \$(grep -c '^gh pr comment 5 ' '$STUB_LOG') = 1 ]"
rc=$(STUB_HAS_APPROVED=0 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed STUB_REVIEW_HEAD=abc123 STUB_REVIEW_DIFF=same run)
ok "a second run posts no second comment and makes no change" "[ $rc = 0 ] && jq -e '.reviewApproved == false' '$ST' >/dev/null && [ \$(grep -c '^gh pr comment 5 ' '$STUB_LOG') = 0 ] && ! grep -q 'review void' '$SF/logs/factory.jsonl' && ! grep -q -- '--remove-label' '$STUB_LOG'"

echo "--- dry run reports both voids and changes nothing"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed STUB_REVIEW_HEAD=abc123 STUB_REVIEW_DIFF=same run_dry)
ok "--dry prints WOULD void the code review and WOULD clear the approval" "[ $rc = 0 ] && grep -q 'WOULD void the code review on PR 5: the PR own code changed after the review' '$T/out' && grep -q 'WOULD clear merge-approved' '$T/out'"
ok "--dry changes neither the claim nor the PR" "jq -e '.reviewApproved == true' '$ST' >/dev/null && grep -qx merge-approved '$STUB_LABELS_FILE' && ! grep -q -- '--remove-label' '$STUB_LOG' && ! grep -q -- '--add-label' '$STUB_LOG' && ! grep -q '^gh pr comment' '$STUB_LOG' && ! grep -q 'review void' '$SF/logs/factory.jsonl'"

echo "--- dry mode propagates read failures as exit 2"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; clear_review; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_LABELS_FAIL=1 run_dry)
ok "clear-approval --dry exits 2 when the approval labels cannot be read" "[ $rc = 2 ] && grep -q 'simulated labels read failure' '$T/out' && grep -q 'cannot read labels for PR 5' '$T/out'"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; clear_review; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_HEAD_READ_FAIL=1 run_dry)
ok "clear-approval --dry exits 2 when the PR head cannot be read in the approval block" "[ $rc = 2 ] && grep -q 'simulated head read failure' '$T/out' && grep -q 'cannot read the PR head for PR 5' '$T/out'"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; clear_review; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=fail run_dry)
ok "clear-approval --dry exits 2 when the PR diff cannot be read in the approval block" "[ $rc = 2 ] && grep -q 'simulated diff read failure' '$T/out' && grep -q 'cannot read the PR diff for PR 5' '$T/out'"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; clear_review; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=fail run_dry)
ok "clear-approval --dry exits 2 when the compare diff cannot be read" "[ $rc = 2 ] && grep -q 'cannot read the compare diff for PR 5' '$T/out'"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_HEAD_READ_FAIL=1 run_dry)
ok "clear-approval --dry exits 2 when the PR head cannot be read in the review block" "[ $rc = 2 ] && grep -q 'simulated head read failure' '$T/out' && grep -q 'cannot read the PR head for PR 5' '$T/out'"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed STUB_REVIEW_HEAD=abc123 STUB_REVIEW_DIFF=same STUB_COMMENTS_FAIL=1 run_dry)
ok "clear-approval --dry exits 2 when the recorded review comments cannot be read" "[ $rc = 2 ] && grep -q 'simulated comments read failure' '$T/out' && grep -q 'cannot read the recorded review state for PR 5' '$T/out'"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=fail STUB_REVIEW_HEAD=abc123 STUB_REVIEW_DIFF=changed run_dry)
ok "clear-approval --dry exits 2 when the PR diff cannot be read in the review block" "[ $rc = 2 ] && grep -q 'simulated diff read failure' '$T/out' && grep -q 'cannot read the PR diff for PR 5' '$T/out'"

echo "--- review void is issued before the approval is cleared"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed STUB_REVIEW_HEAD=abc123 STUB_REVIEW_DIFF=same run)
ok "when both apply, reviewApproved is false and merge-approved is removed" "[ $rc = 0 ] && jq -e '.reviewApproved == false' '$ST' >/dev/null && ! grep -qx merge-approved '$STUB_LABELS_FILE' && grep -qx awaiting-merge-approval '$STUB_LABELS_FILE'"
ok "the review void comment is issued before the merge-approved removal" "awk '/a new review is needed/{v=NR} /--remove-label merge-approved/{r=NR} END{exit !(v && r && v<r)}' '$STUB_LOG'"

echo "--- approvals.sh wiring"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; echo def456 > "$STUB_HEAD_FILE"
: > "$STUB_LOG"; rm -f "$STUB_LABELS_FILE" "$STUB_REMOVE_COUNT"
STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed GH_TRY_FAST=1 FACTORY_PROJECT="Test App" "$SF/bin/approvals.sh" --dry > "$T/dry-out" 2>&1 </dev/null
ok "approvals.sh --dry reports WOULD clear without changing labels or comments" "grep -q 'WOULD clear merge-approved' '$T/dry-out' && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q '^gh pr comment' '$STUB_LOG'"
: > "$STUB_LOG"; rm -f "$STUB_LABELS_FILE" "$STUB_REMOVE_COUNT"
STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed GH_TRY_FAST=1 FACTORY_PROJECT="Test App" "$SF/bin/approvals.sh" > "$T/out" 2>&1 </dev/null; rc=$?
ok "approvals.sh clears a stale approval at sweep start" "[ $rc = 0 ] && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && grep -q '^gh pr comment 5 ' '$STUB_LOG'"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"; clear_review; echo def456 > "$STUB_HEAD_FILE"
: > "$STUB_LOG"; rm -f "$STUB_LABELS_FILE" "$STUB_REMOVE_COUNT"
rc=0
STUB_HAS_APPROVED=1 STUB_LABELS_FAIL=1 GH_TRY_FAST=1 FACTORY_PROJECT="Test App" "$SF/bin/approvals.sh" --dry > "$T/out" 2>&1 </dev/null || rc=$?
ok "approvals.sh --dry exits 2 when clear-approval --dry cannot read labels" "[ $rc = 2 ] && grep -q 'simulated labels read failure' '$T/out' && grep -q 'approval cleanup failed for ENG-1 PR 5 (exit 2)' '$T/out' && ! grep -q 'waiting for manual merge' '$T/out'"

echo "--- DEV-658 PR 153 (B1): approvals.sh probes the mark before releasing a claim whose pull request was closed"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"
WT="$T/co-worktree-mark"
"$SF/bin/claimctl.sh" set-json ENG-1 startInProgress "$(jq -nc --arg s fix --arg w "$WT" --arg at "2026-12-25T17:00:00Z" --arg by run-ENG-1-1 '{stage:$s,worktree:$w,at:$at,by:$by}')"
: > "$STUB_LOG"
STUB_PR_STATE=closed STUB_WORKER_LIST="$(jq -nc --arg w "repo-id::${WT}" '{ok:true,result:{workers:[{workspace:$w,liveness:"live",dispatchId:"disp-closed-live",terminalState:"active"}],scope:{source:"all"},nextCursor:null}}')" GH_TRY_FAST=1 FACTORY_PROJECT="Test App" "$SF/bin/approvals.sh" > "$T/out" 2>&1 </dev/null; rc=$?
ok "a live mark on a closed PR's claim: left untouched instead of released blind, no needs-human label" "[ $rc = 0 ] && grep -q 'start in progress for ENG-1 (live dispatch disp-closed-live for stage fix); not touching the claim' '$T/out' && jq -e '.stage==\"awaiting-approval\" and .startInProgress.stage==\"fix\"' '$ST' >/dev/null && ! grep -q 'orca linear label add' '$STUB_LOG'"
: > "$STUB_LOG"
STUB_PR_STATE=closed STUB_WORKER_LIST_RAW='not json' GH_TRY_FAST=1 FACTORY_PROJECT="Test App" "$SF/bin/approvals.sh" > "$T/out" 2>&1 </dev/null; rc=$?
ok "an unreadable mark on a closed PR's claim: also left untouched, no needs-human label" "[ $rc = 0 ] && grep -q 'start in progress for ENG-1 and Orca could not be read; not touching the claim' '$T/out' && jq -e '.stage==\"awaiting-approval\" and .startInProgress.stage==\"fix\"' '$ST' >/dev/null && ! grep -q 'orca linear label add' '$STUB_LOG'"
"$SF/bin/claimctl.sh" set-field ENG-1 startInProgress null

echo "--- DEV-866: approvals.sh prunes short review scopes when a pull request closes"
claim abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE"
printf '%s\n' '{"shortReviewsUsed":1,"missesTotal":0,"sameMisses":{},"stopped":false,"stoppedReason":null,"stoppedAt":null,"scopes":[{"repo":"acme/test-app","pr":5,"head":"a","approvedBase":"b","paths":["a.sh"],"at":"x"},{"repo":"acme/test-app","pr":6,"head":"c","approvedBase":"d","paths":["b.sh"],"at":"x"}]}' > "$SF/state/short-review.json"
: > "$STUB_LOG"
STUB_PR_STATE=closed STUB_WORKER_LIST='{"ok":true,"result":{"workers":[],"scope":{"source":"all"},"nextCursor":null}}' GH_TRY_FAST=1 FACTORY_PROJECT="Test App" "$SF/bin/approvals.sh" > "$T/out" 2>&1 </dev/null; rc=$?
ok "a closed pull request prunes only its short review scope" "[ $rc = 0 ] && [ \"\$(jq -r '.scopes|length' '$SF/state/short-review.json')\" = 1 ] && [ \"\$(jq -r '.scopes[0].pr' '$SF/state/short-review.json')\" = 6 ]"
rm -f "$SF/state/short-review.json"

echo "--- DEV-614: a clean base merge keeps the review and approval"
APG="$T/gitproof"; mkdir -p "$APG"
git init -q --bare -b main "$APG/origin.git"
git -C "$APG/origin.git" config uploadpack.allowAnySHA1InWant true
git clone -q "$APG/origin.git" "$APG/co" 2>/dev/null
git -C "$APG/co" config user.email tester@example.com
git -C "$APG/co" config user.name Tester
ap_edit() { awk -v n="$2" -v t="$3" 'NR==n{print t; next}{print}' "$1" > "$1.tmp" && mv "$1.tmp" "$1"; }
i=1; : > "$APG/co/f.txt"; while [ "$i" -le 10 ]; do echo "line$i" >> "$APG/co/f.txt"; i=$((i+1)); done
git -C "$APG/co" add f.txt
git -C "$APG/co" commit -q -m base
git -C "$APG/co" branch -M main
git -C "$APG/co" push -q -u origin main
git -C "$APG/co" checkout -q -b pr
ap_edit "$APG/co/f.txt" 5 "line5-pr"
git -C "$APG/co" commit -q -am "pr change"
git -C "$APG/co" push -q -u origin pr
AP_OLD=$(git -C "$APG/co" rev-parse HEAD)
git -C "$APG/co" checkout -q main
ap_edit "$APG/co/f.txt" 7 "line7-main"
git -C "$APG/co" commit -q -am "main nearby change"
git -C "$APG/co" push -q origin main
git -C "$APG/co" checkout -q pr
git -C "$APG/co" merge -q --no-edit main
AP_CLEAN=$(git -C "$APG/co" rev-parse HEAD)
git -C "$APG/co" checkout -q -b conflict-pr "$AP_OLD"
git -C "$APG/co" checkout -q main
ap_edit "$APG/co/f.txt" 5 "line5-main-conflict"
git -C "$APG/co" commit -q -am "main conflicting change"
git -C "$APG/co" push -q origin main
git -C "$APG/co" checkout -q conflict-pr
git -C "$APG/co" merge main >/dev/null 2>&1 || true
ap_edit "$APG/co/f.txt" 5 "line5-resolved"
git -C "$APG/co" add f.txt
git -C "$APG/co" commit -q -m "hand resolved merge"
AP_DIRTY=$(git -C "$APG/co" rev-parse HEAD)
ap_policy_path() { jq --arg p "$1" '.repositories["Test App"].path=$p' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"; }
ap_policy_path "$APG/co"
claim "$AP_OLD" "$SAME_SHA" "$SHIFT_PID" "$SHIFT_SHAPE"; echo "$AP_CLEAN" > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_OLD_HEAD="$AP_OLD" STUB_COMPARE_OLD=shift-a STUB_COMPARE_NEW=changed run)
ok "DEV-614: clean merge of main into the approved head keeps the approval, exit 0" "[ $rc = 0 ] && grep -qx merge-approved '$STUB_LABELS_FILE' && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG' && ! grep -q -- '--add-label awaiting-merge-approval' '$STUB_LOG' && ! grep -q '^gh pr comment' '$STUB_LOG'"
ok "DEV-614: clean merge keeps the awaiting baseline untouched and is logged and printed" "jq -e --arg d '$SAME_SHA' --arg h '$AP_OLD' --arg p '$SHIFT_PID' --arg sh '$SHIFT_SHAPE' '.awaitingDiffSha==\$d and .awaitingHead==\$h and .awaitingPatchId==\$p and .awaitingPatchShape==\$sh and .awaitingSince==\"2026-01-01T00:00:00Z\"' '$ST' >/dev/null && grep -q 'approval kept: clean merge of the base branch, no new code' '$SF/logs/factory.jsonl' && grep -q 'approval kept: clean merge of the base branch, no new code' '$T/out'"
git -C "$APG/co" branch -f factory/ENG-1 "$AP_OLD"
claim "$AP_OLD" "$SAME_SHA" "$SHIFT_PID" "$SHIFT_SHAPE"; echo "$AP_CLEAN" > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=0 STUB_DIFF=changed STUB_OLD_HEAD="$AP_OLD" STUB_COMPARE_OLD=shift-a STUB_COMPARE_NEW=changed STUB_REVIEW_HEAD="$AP_OLD" STUB_REVIEW_DIFF=same run)
ok "DEV-614: recorded review marker on the old head is kept across a clean merge with no new-review comment" "[ $rc = 0 ] && jq -e '.reviewApproved == true' '$ST' >/dev/null && ! grep -q 'a new review is needed' '$STUB_LOG' && ! grep -q '^gh pr comment' '$STUB_LOG' && ! grep -q 'review void' '$SF/logs/factory.jsonl'"
ok "DEV-614: review-only clean merge keep logs the reason to factory.jsonl" "grep -q 'review kept: clean merge of the base branch, no new code' '$SF/logs/factory.jsonl'"
ok "DEV-614: review-only clean merge keep records the carried reviewPostedHead and local head" "jq -e --arg h '$AP_CLEAN' --arg l '$AP_OLD' '.reviewPostedHead==\$h and .reviewPostedLocalHead==\$l' '$ST' >/dev/null && grep -q 'review kept: recorded reviewPostedHead updated to ${AP_CLEAN:0:7}' '$SF/logs/factory.jsonl'"
claim "$AP_OLD" "$SAME_SHA" "$SHIFT_PID" "$SHIFT_SHAPE"; echo "$AP_CLEAN" > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_OLD_HEAD="$AP_OLD" STUB_COMPARE_OLD=shift-a STUB_COMPARE_NEW=changed run_dry)
ok "DEV-614: --dry on a clean merge prints the keep line and no WOULD clear line" "[ $rc = 0 ] && ! grep -q 'WOULD clear' '$T/out' && grep -q 'approval kept: clean merge of the base branch, no new code' '$T/out' && grep -qx merge-approved '$STUB_LABELS_FILE' && ! grep -q -- '--remove-label' '$STUB_LOG' && jq -e --arg h '$AP_OLD' '.awaitingHead==\$h and .awaitingDiffSha==\"$SAME_SHA\"' '$ST' >/dev/null"
claim "$AP_OLD" "$SAME_SHA" "$SHIFT_PID" "$SHIFT_SHAPE"; echo "$AP_DIRTY" > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_OLD_HEAD="$AP_OLD" STUB_COMPARE_OLD=shift-a STUB_COMPARE_NEW=changed run)
ok "DEV-614: hand-resolved merge head voids the approval with today's reason" "[ $rc = 0 ] && ! grep -qx merge-approved '$STUB_LABELS_FILE' && grep -q -- '--remove-label merge-approved' '$STUB_LOG' && grep -q 'reason: patch id differs' '$STUB_LOG' && grep -q 'approval cleared: PR diff changed (patch id differs)' '$SF/logs/factory.jsonl' && ! grep -q 'approval kept: clean merge' '$SF/logs/factory.jsonl'"
ap_policy_path "$T/co"
claim "$AP_OLD" "$SAME_SHA" "$SHIFT_PID" "$SHIFT_SHAPE"; echo "$AP_CLEAN" > "$STUB_HEAD_FILE"
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_OLD_HEAD="$AP_OLD" STUB_COMPARE_OLD=shift-a STUB_COMPARE_NEW=changed run)
ok "DEV-614: clean merge in a checkout with no origin and no objects still voids as today" "[ $rc = 0 ] && ! grep -qx merge-approved '$STUB_LABELS_FILE' && grep -q 'reason: patch id differs' '$STUB_LOG' && grep -q 'approval cleared: PR diff changed (patch id differs)' '$SF/logs/factory.jsonl' && ! grep -q 'approval kept: clean merge' '$SF/logs/factory.jsonl'"

# Read-only dry sweep: clone only main before advancing origin/main, so proving the clean merge needs a base fetch plus
# fetches of both heads and a merge-tree write, all of which a dry run must keep out of the checkout.
git -C "$APG/co" push -q origin "$AP_CLEAN:refs/heads/pr-clean"
git clone -q --single-branch --branch main "file://$APG/origin.git" "$APG/dryco" 2>/dev/null
git -C "$APG/co" checkout -q main
ap_edit "$APG/co/f.txt" 9 "line9-main-later"
git -C "$APG/co" commit -q -am "main later change for dry fetch"
git -C "$APG/co" push -q origin main
ap_snap() {
  {
    git -C "$1" for-each-ref --format='%(refname) %(objectname)'
    find "$1/.git/objects" -type f -print | LC_ALL=C sort | while IFS= read -r f; do shasum -a 256 "$f"; done
    if [ -f "$1/.git/FETCH_HEAD" ]; then shasum -a 256 "$1/.git/FETCH_HEAD"; else echo no-fetch-head; fi
  } | shasum -a 256 | awk '{print $1}'
}
ap_policy_path "$APG/dryco"
claim "$AP_OLD" "$SAME_SHA" "$SHIFT_PID" "$SHIFT_SHAPE"; echo "$AP_CLEAN" > "$STUB_HEAD_FILE"
DRY_MAIN_REF=$(git -C "$APG/dryco" rev-parse refs/remotes/origin/main)
DRY_SNAP_BEFORE=$(ap_snap "$APG/dryco")
rc=$(STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_OLD_HEAD="$AP_OLD" STUB_COMPARE_OLD=shift-a STUB_COMPARE_NEW=changed STUB_REVIEW_HEAD="$AP_OLD" STUB_REVIEW_DIFF=same run_dry)
ok "DEV-614: --dry clean merge with objects missing locally still keeps via a throwaway git dir" "[ $rc = 0 ] && ! grep -q 'WOULD clear' '$T/out' && grep -q 'approval kept: clean merge of the base branch, no new code' '$T/out'"
ok "DEV-614: --dry clean merge leaves the checkout refs and object store untouched" "[ \"\$(ap_snap '$APG/dryco')\" = '$DRY_SNAP_BEFORE' ] && [ \"\$(git -C '$APG/dryco' rev-parse refs/remotes/origin/main)\" = '$DRY_MAIN_REF' ] && ! git -C '$APG/dryco' cat-file -e \"$AP_CLEAN^{commit}\" 2>/dev/null && ! git -C '$APG/dryco' cat-file -e \"$AP_OLD^{commit}\" 2>/dev/null"

echo "--- DEV-764: a hostile pull request title"
set_policy() { jq "$1" "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"; }
wait_for() { local i=0 max=${2:-50}; while [ "$i" -lt "$max" ]; do eval "$1" && return 0; i=$((i+1)); sleep 0.2; done; return 1; }
DEV764_OLD_ALLOW=$(jq -r '.merge.allowBotMerge' "$SF/intake-policy.json")
set_policy '.merge.allowBotMerge=true'
cp "$SF/bin/merge.sh" "$T/merge.real"
cp "$SF/bin/finish.sh" "$T/finish.real"
cat > "$SF/bin/merge.sh" <<'EOS'
#!/bin/bash
: > "$DEV764_MERGE_ARGV"
for a in "$@"; do printf '%s\n' "$a" >> "$DEV764_MERGE_ARGV"; done
: > "$DEV764_MERGE_ARGV.done"
exit "${DEV764_MERGE_RC:-0}"
EOS
cat > "$SF/bin/finish.sh" <<'EOS'
#!/bin/bash
: > "$DEV764_FINISH_ARGV"
for a in "$@"; do printf '%s\n' "$a" >> "$DEV764_FINISH_ARGV"; done
: > "$DEV764_FINISH_ARGV.done"
echo "$1 done"
exit "${DEV764_FINISH_RC:-0}"
EOS
chmod +x "$SF/bin/merge.sh" "$SF/bin/finish.sh"
HOSTILE_TITLE="list the owner's \"open\" questions \$(touch $T/CANARY1) \`touch $T/CANARY2\` \$HOME; rm -rf $T/CANARY3"
printf '%s\n' "$HOSTILE_TITLE" > "$T/hostile-title"
PLAIN_TITLE='A plain title (#5)'
printf '%s\n' "$PLAIN_TITLE" > "$T/plain-title"
claim_subj() { # HEAD DIFF_SHA PATCH_ID PATCH_SHAPE SUBJECT
  claim "$1" "$2" "$3" "$4"
  jq --arg s "$5" '. + {mergeSubject:$s}' "$ST" > "$ST.tmp" && mv "$ST.tmp" "$ST"
}
dev764_reset() {
  rm -f "$T/merge.argv" "$T/merge.argv.done" "$T/finish.argv" "$T/finish.argv.done" \
    "$T/CANARY1" "$T/CANARY2" "$T/CANARY3" "$SF/logs/approve-ENG-1.log"
  : > "$STUB_LOG"; rm -f "$STUB_LABELS_FILE" "$STUB_REMOVE_COUNT"
  echo abc123 > "$STUB_HEAD_FILE"
}
dev764_run() { # SUBJECT DRY MERGE_RC
  local dry=$2 mrc=${3:-0} rc=0
  dev764_reset
  claim_subj abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE" "$1"
  if [ "$dry" = 1 ]; then
    STUB_HAS_APPROVED=1 STUB_DIFF=same GH_TRY_FAST=1 FACTORY_PROJECT="Test App" \
      DEV764_MERGE_ARGV="$T/merge.argv" DEV764_FINISH_ARGV="$T/finish.argv" DEV764_MERGE_RC="$mrc" \
      "$SF/bin/approvals.sh" --dry > "$T/out" 2>&1 </dev/null || rc=$?
  else
    STUB_HAS_APPROVED=1 STUB_DIFF=same GH_TRY_FAST=1 FACTORY_PROJECT="Test App" \
      DEV764_MERGE_ARGV="$T/merge.argv" DEV764_FINISH_ARGV="$T/finish.argv" DEV764_MERGE_RC="$mrc" \
      "$SF/bin/approvals.sh" > "$T/out" 2>&1 </dev/null || rc=$?
  fi
  return "$rc"
}

dev764_run "$HOSTILE_TITLE" 0 0; rc=$?
wait_for "[ -f '$T/merge.argv.done' ]"; w=$?
ok "DEV-764: the background merge starts with a hostile title and logs no syntax error" "[ $rc = 0 ] && [ $w = 0 ] && [ -f '$SF/logs/approve-ENG-1.log' ] && ! grep -qiE 'syntax error|unexpected EOF' '$SF/logs/approve-ENG-1.log'"
sed -n '3p' "$T/merge.argv" > "$T/merge.third"
ok "DEV-764: merge.sh receives exactly three arguments and the title byte for byte" "[ \"\$(wc -l < '$T/merge.argv' | tr -d ' ')\" = 3 ] && cmp -s '$T/merge.third' '$T/hostile-title'"
ok "DEV-764: no command in the hostile title ran and the literal text is preserved" "[ ! -e '$T/CANARY1' ] && [ ! -e '$T/CANARY2' ] && [ ! -e '$T/CANARY3' ] && grep -Fq '\$(touch ' '$T/merge.argv' && grep -Fq '\`touch ' '$T/merge.argv' && grep -Fq '\$HOME' '$T/merge.argv' && grep -Fq 'rm -rf ' '$T/merge.argv'"
wait_for "[ -f '$T/finish.argv.done' ]"; w=$?
ok "DEV-764: finish.sh runs after a successful merge with the key and PR number and nothing else" "[ $w = 0 ] && [ \"\$(wc -l < '$T/finish.argv' | tr -d ' ')\" = 2 ] && [ \"\$(sed -n '1p' '$T/finish.argv')\" = 'ENG-1' ] && [ \"\$(sed -n '2p' '$T/finish.argv')\" = '5' ]"

dev764_run "$HOSTILE_TITLE" 0 1; rc=$?
wait_for "[ -f '$T/merge.argv.done' ]"; w=$?
sleep 0.5
ok "DEV-764: finish.sh does not run when merge.sh exits nonzero" "[ $rc = 0 ] && [ $w = 0 ] && [ ! -e '$T/finish.argv.done' ] && [ ! -e '$T/finish.argv' ]"

dev764_run "$HOSTILE_TITLE" 1 0; rc=$?
sleep 0.5
ok "DEV-764: the dry sweep starts no merge or finish with the hostile title" "[ $rc = 0 ] && grep -q 'WOULD merge ENG-1 PR 5' '$T/out' && [ ! -e '$T/merge.argv' ] && [ ! -e '$T/merge.argv.done' ] && [ ! -e '$T/finish.argv' ] && [ ! -e '$SF/logs/approve-ENG-1.log' ]"

dev764_run "$PLAIN_TITLE" 0 0; rc=$?
wait_for "[ -f '$T/finish.argv.done' ]"; w=$?
sed -n '3p' "$T/merge.argv" > "$T/merge.third"
ok "DEV-764: a plain title still reaches merge.sh unchanged and runs finish.sh" "[ $rc = 0 ] && [ $w = 0 ] && [ \"\$(wc -l < '$T/merge.argv' | tr -d ' ')\" = 3 ] && cmp -s '$T/merge.third' '$T/plain-title' && [ \"\$(wc -l < '$T/finish.argv' | tr -d ' ')\" = 2 ] && ! grep -qiE 'syntax error|unexpected EOF' '$SF/logs/approve-ENG-1.log'"

BAD_C_OUT=$(grep -nE '(^|[^[:alnum:]_])(bash|sh)[[:space:]]+-c[[:space:]]*"' "$D"/bin/*.sh 2>/dev/null); BAD_C_RC=$?
ok "DEV-764: no script in bin/ passes a double quoted command string to bash -c or sh -c" "[ $BAD_C_RC -eq 1 ]"
[ $BAD_C_RC -eq 1 ] || printf '%s\n' "$BAD_C_OUT"

echo "--- DEV-816: owner approval, a changed diff and locks behave the same when bin/sweep.sh runs the approval sweep"
# The real precheck-approvals.sh gate, approvals.sh, approval.sh and clear-approval.sh run under bin/sweep.sh;
# only merge.sh and finish.sh are the recording stubs from the DEV-764 block above.
SWR="$SF/state/sweeps/approvals/report.json"
sw_prep() { # HEAD_NOW
  dev764_reset; rm -rf "$SF/state/sweeps"; : > "$SF/logs/factory.jsonl"
  claim_subj abc123 "$SAME_SHA" "$SAME_PID" "$SAME_SHAPE" "$PLAIN_TITLE"
  echo "${1:-abc123}" > "$STUB_HEAD_FILE"
}
sw_run() { # ENV...
  SW_RC=0
  env GH_TRY_FAST=1 DEV764_MERGE_ARGV="$T/merge.argv" DEV764_FINISH_ARGV="$T/finish.argv" DEV764_MERGE_RC=0 "$@" \
    "$SF/bin/sweep.sh" approvals > "$T/sw.out" 2> "$T/sw.err" </dev/null || SW_RC=$?
}
no_merge() { sleep 0.6; [ ! -e "$T/merge.argv" ] && [ ! -e "$T/merge.argv.done" ] && [ ! -e "$T/finish.argv" ]; }

sw_prep; sw_run STUB_HAS_APPROVED=1 STUB_DIFF=same
wait_for "[ -f '$T/merge.argv.done' ]"; w=$?
ok "sweep: an owner approval on an unchanged diff starts exactly the merge approvals.sh starts today" "[ $w = 0 ] && [ \"\$(sed -n '1p' '$T/merge.argv')\" = ENG-1 ] && [ \"\$(sed -n '2p' '$T/merge.argv')\" = 5 ] && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG'"
ok "sweep: the approval it acted on starts no session because the merge is already launched" "[ $SW_RC = 1 ] && jq -e '.outcome==\"quiet\" and ([.decisions[]|select(startswith(\"approved ENG-1 PR 5 via \"))]|length)==0 and (.failures|length)==0' '$SWR' >/dev/null"
wait_for "[ -f '$T/finish.argv.done' ]"

sw_prep; sw_run STUB_HAS_APPROVED=0 STUB_DIFF=same
ok "sweep: no owner approval means no merge, no label change, no comment and no session" "[ $SW_RC = 1 ] && [ ! -s '$T/sw.out' ] && no_merge && ! grep -q '^gh pr edit\|^gh pr comment\|^gh pr merge' '$STUB_LOG' && jq -e '.outcome==\"quiet\"' '$SWR' >/dev/null"
ok "sweep: a quiet approval gate never runs approvals.sh" "! jq -e '[.outputs[]|select(.script==\"approvals.sh\")]|length>0' '$SWR' >/dev/null"

sw_prep abc123
sw_run STUB_HAS_APPROVED=1 STUB_DIFF=same STUB_PR_STATE=merged
ok "sweep: a PR merged elsewhere that finish.sh completes starts no session" "[ $SW_RC = 1 ] && jq -e '.outcome==\"quiet\" and (.decisions|length)==0 and (.failures|length)==0' '$SWR' >/dev/null && jq -e '[.outputs[]|select(.script==\"approvals.sh\")|.lines[]|select(test(\"^ENG-1 done$\"))]|length==1' '$SWR' >/dev/null && [ -f '$T/finish.argv.done' ]"

ap_policy_path "$APG/co"
dev764_reset; rm -rf "$SF/state/sweeps"; : > "$SF/logs/factory.jsonl"
claim_subj "$AP_OLD" "$SAME_SHA" "$SHIFT_PID" "$SHIFT_SHAPE" "$PLAIN_TITLE"
echo "$AP_CLEAN" > "$STUB_HEAD_FILE"
sw_run STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_OLD_HEAD="$AP_OLD" STUB_COMPARE_OLD=shift-a STUB_COMPARE_NEW=changed
wait_for "[ -f '$T/merge.argv.done' ]"; w=$?
ok "sweep: an approval kept across a clean base merge starts no session" "[ $SW_RC = 1 ] && [ $w = 0 ] && jq -e '.outcome==\"quiet\" and (.decisions|length)==0 and (.failures|length)==0' '$SWR' >/dev/null && jq -e '[.outputs[]|select(.script==\"approvals.sh\")|.lines[]|select(test(\"^approval kept: clean merge of the base branch, no new code$\"))]|length==1' '$SWR' >/dev/null && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG'"
ap_policy_path "$T/co"

sw_prep def456; sw_run STUB_HAS_APPROVED=1 STUB_DIFF=changed STUB_COMPARE_OLD=same STUB_COMPARE_NEW=changed
ok "sweep: an approval on a changed diff is cancelled and nothing is merged" "no_merge && [ \$(grep -c -- 'pr edit 5 -R acme/test-app --add-label awaiting-merge-approval --remove-label merge-approved' '$STUB_LOG') = 1 ] && grep -q '^gh pr comment 5 ' '$STUB_LOG' && grep -q 'changed after approval' '$STUB_LOG' && grep -q 'approval cleared: PR diff changed' '$SF/logs/factory.jsonl' && ! grep -qx merge-approved '$STUB_LABELS_FILE'"
ok "sweep: the cancelled approval leaves the claim awaiting approval and is reported" "[ $SW_RC = 0 ] && jq -e '.stage==\"awaiting-approval\"' '$ST' >/dev/null && jq -e '.outcome==\"decision\" and ([.decisions[]|select(test(\"cleared merge-approved\"))]|length)==1 and ([.decisions[]|select(startswith(\"approved \"))]|length)==0' '$SWR' >/dev/null"

sw_prep
"$SF/bin/lock.sh" acquire claim-test-app-ENG-1 other-owner 600 >/dev/null 2>&1; lrc=$?
sw_run STUB_HAS_APPROVED=1 STUB_DIFF=same
ok "sweep: a held claim lock blocks the merge and no label is changed" "[ $lrc = 0 ] && no_merge && ! grep -q '^gh pr edit\|^gh pr comment' '$STUB_LOG' && jq -e '[.outputs[]|select(.script==\"approvals.sh\")|.lines[]|select(test(\"skip ENG-1: claim busy\"))]|length==1' '$SWR' >/dev/null && [ -d '$SF/state/locks/claim-test-app-ENG-1' ]"
ok "sweep: a held claim lock starts no session" "[ $SW_RC = 1 ] && jq -e '.outcome==\"quiet\" and (.decisions|length)==0' '$SWR' >/dev/null"
"$SF/bin/lock.sh" release claim-test-app-ENG-1 other-owner >/dev/null 2>&1

sw_prep
"$SF/bin/lock.sh" acquire install other-owner >/dev/null 2>&1
sw_run STUB_HAS_APPROVED=1 STUB_DIFF=same
"$SF/bin/lock.sh" release install other-owner >/dev/null 2>&1
ok "sweep: a held install lock starts no job, no session, no forge call and no merge" "[ $SW_RC = 1 ] && [ ! -s '$T/sw.out' ] && no_merge && ! grep -q '^gh ' '$STUB_LOG' && [ ! -d '$SF/state/sweeps/approvals' ]"

sw_prep; set_policy '.repositories["Test App"].allowBotMerge=false'
sw_run STUB_HAS_APPROVED=1 STUB_DIFF=same
ok "sweep: allowBotMerge false for the repository still means no merge and no session" "[ $SW_RC = 1 ] && no_merge && ! grep -q '^gh pr edit' '$STUB_LOG'"
set_policy 'del(.repositories["Test App"].allowBotMerge)'

sw_prep; sw_run STUB_HAS_APPROVED=1 STUB_LABELS_FAIL=1
ok "sweep: an unreadable approval signal is a failure report for a session, never a silent skip and never a merge" "[ $SW_RC = 0 ] && no_merge && grep -q 'Outcome: failure' '$T/sw.out' && jq -e '.outcome==\"failure\" and .failures[0].script==\"precheck-approvals.sh\" and .failures[0].exitCode==2' '$SWR' >/dev/null"
rm -rf "$SF/state/sweeps"

mv "$T/merge.real" "$SF/bin/merge.sh"; chmod +x "$SF/bin/merge.sh"
mv "$T/finish.real" "$SF/bin/finish.sh"; chmod +x "$SF/bin/finish.sh"
set_policy ".merge.allowBotMerge=$DEV764_OLD_ALLOW"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
