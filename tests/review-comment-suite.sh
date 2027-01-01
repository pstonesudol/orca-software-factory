#!/bin/bash
# tests/review-comment-suite.sh [REPO_DIR]
# Stub test for the QA file guard in bin/review-comment.sh: a QA file that is the QA stage prompt or has no
# result line must be refused with a clear message and post nothing, while a QA file with a result line and
# per-criterion evidence is accepted. Uses a fake HOME, stub gh and orca in a temp folder deleted at the end;
# never touches a real gh, orca or the network.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-review-comment.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$*" in
  *"--json isDraft"*)
    [ "${STUB_IS_DRAFT_FAIL:-0}" = 1 ] && { echo "gh: simulated draft status read failure" >&2; exit 1; }
    printf '{"isDraft":%s}\n' "${STUB_IS_DRAFT:-false}"; exit 0;;
  "pr view"*) echo '{"headSha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}'; exit 0;;
  "pr diff"*) echo "diff --git a/file b/file"; exit 0;;
  "pr comment"*) exit 0;;
esac
exit 0
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$T/stub/"*
export STUB_LOG="$T/calls"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
git init -q -b main "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null >/dev/null 2>&1
SF="$HOME/.orca/software-factory"
jq '.enabled=true' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
mkdir -p "$SF/state/claims/test-app/ENG-1"
echo '{"issue":"ENG-1","stage":"review","reviewApproved":false}' > "$SF/state/claims/test-app/ENG-1/state.json"
echo "findings" > "$T/review.md"

echo "--- the QA stage prompt is refused and posts nothing"
printf 'Stage 5 QA-VALIDATOR\nRun the checks and report evidence per acceptance criterion.\n' > "$T/qa-prompt.md"
: > "$STUB_LOG"
rc=0; "$SF/bin/review-comment.sh" ENG-1 12 APPROVED "$T/review.md" "$T/qa-prompt.md" reviewer-model qa-model > "$T/rc1.out" 2>&1 || rc=$?
ok "QA stage prompt: exit non-zero" "[ $rc -ne 0 ]"
ok "QA stage prompt: clear refusal message" "grep -q 'QA file is the QA stage prompt, not the QA results; refusing to post' '$T/rc1.out'"
ok "QA stage prompt: posts no comment" "! grep -q '^gh pr comment' '$STUB_LOG'"
ok "QA stage prompt: records no approval" "[ \"\$(jq -r .reviewApproved '$SF/state/claims/test-app/ENG-1/state.json')\" = false ]"

echo "--- a QA file with no result line is refused and posts nothing"
echo "qa" > "$T/qa-bare.md"
: > "$STUB_LOG"
rc=0; "$SF/bin/review-comment.sh" ENG-1 12 APPROVED "$T/review.md" "$T/qa-bare.md" reviewer-model qa-model > "$T/rc2.out" 2>&1 || rc=$?
ok "no result line: exit non-zero" "[ $rc -ne 0 ]"
ok "no result line: clear refusal message" "grep -q \"QA file has no QA result line\" '$T/rc2.out'"
ok "no result line: posts no comment" "! grep -q '^gh pr comment' '$STUB_LOG'"
ok "no result line: records no approval" "[ \"\$(jq -r .reviewApproved '$SF/state/claims/test-app/ENG-1/state.json')\" = false ]"

echo "--- a QA file with a result line and per-criterion evidence is accepted and posted"
printf 'QA: PASS\nAC1: review comment posts QA evidence\nAC2: guard rejects the QA prompt\nAC3: docs describe the QA file\n' > "$T/qa-valid.md"
: > "$STUB_LOG"
rc=0; "$SF/bin/review-comment.sh" ENG-1 12 APPROVED "$T/review.md" "$T/qa-valid.md" reviewer-model qa-model > "$T/rc3.out" 2>&1 || rc=$?
ok "valid QA file: exit 0" "[ $rc = 0 ]"
ok "valid QA file: posts the comment" "grep -q '^gh pr comment 12 -R acme/test-app --body-file' '$STUB_LOG'"
ok "valid QA file: records reviewApproved on the claim" "[ \"\$(jq -r .reviewApproved '$SF/state/claims/test-app/ENG-1/state.json')\" = true ]"
ok "valid QA file: records reviewPostedHead on the claim" "[ \"\$(jq -r .reviewPostedHead '$SF/state/claims/test-app/ENG-1/state.json')\" = aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa ]"

echo "--- draftDuringQa on: a draft pull request is refused and posts nothing"
jq '.repositories["Test App"].draftDuringQa=true' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
: > "$STUB_LOG"
rc=0; STUB_IS_DRAFT=true "$SF/bin/review-comment.sh" ENG-1 12 APPROVED "$T/review.md" "$T/qa-valid.md" reviewer-model qa-model > "$T/rc-draft.out" 2>&1 || rc=$?
ok "draft PR: review-comment refuses and posts no comment" "[ $rc -ne 0 ] && grep -q 'refusing to post a review comment on draft pull request 12' '$T/rc-draft.out' && ! grep -q '^gh pr comment' '$STUB_LOG'"
: > "$STUB_LOG"
rc=0; STUB_IS_DRAFT_FAIL=1 GH_TRY_FAST=1 "$SF/bin/review-comment.sh" ENG-1 12 APPROVED "$T/review.md" "$T/qa-valid.md" reviewer-model qa-model > "$T/rc-draft-fail.out" 2>&1 || rc=$?
ok "unreadable draft status: review-comment refuses and posts no comment" "[ $rc -ne 0 ] && grep -q 'cannot tell whether pull request 12 is a draft' '$T/rc-draft-fail.out' && ! grep -q '^gh pr comment' '$STUB_LOG'"
jq 'del(.repositories["Test App"].draftDuringQa)' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
echo "--- draftDuringQa off: a draft pull request still posts as before"
: > "$STUB_LOG"
rc=0; STUB_IS_DRAFT=true "$SF/bin/review-comment.sh" ENG-1 12 APPROVED "$T/review.md" "$T/qa-valid.md" reviewer-model qa-model > "$T/rc-draft-off.out" 2>&1 || rc=$?
ok "draft PR with setting off: review-comment posts the comment" "[ $rc = 0 ] && grep -q '^gh pr comment 12 -R acme/test-app --body-file' '$STUB_LOG'"

echo "--- a CHANGES REQUESTED review clears an earlier approval and records the posted head too"
mkdir -p "$SF/state/claims/test-app/ENG-2"
echo '{"issue":"ENG-2","stage":"review","reviewApproved":true}' > "$SF/state/claims/test-app/ENG-2/state.json"
: > "$STUB_LOG"
rc=0; "$SF/bin/review-comment.sh" ENG-2 12 CHANGES_REQUESTED "$T/review.md" "$T/qa-valid.md" reviewer-model qa-model > "$T/rc4.out" 2>&1 || rc=$?
ok "changes requested: exit 0" "[ $rc = 0 ]"
ok "changes requested: records reviewPostedHead on the claim" "[ \"\$(jq -r .reviewPostedHead '$SF/state/claims/test-app/ENG-2/state.json')\" = aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa ]"
ok "changes requested: records no approval" "[ \"\$(jq -r .reviewApproved '$SF/state/claims/test-app/ENG-2/state.json')\" = false ]"

echo "--- mode values, visible scope line and the two verdict line"
mkdir -p "$SF/state/claims/test-app/ENG-3"
echo '{"issue":"ENG-3","stage":"review","reviewApproved":false}' > "$SF/state/claims/test-app/ENG-3/state.json"
: > "$STUB_LOG"
rc=0; REVIEW_MODE=short REVIEW_SHORT_BASE=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb REVIEW_SHORT_VERDICT=APPROVED REVIEW_FULL_VERDICT=CHANGES_REQUESTED REVIEW_SHORT_MISS=1 "$SF/bin/review-comment.sh" ENG-3 12 APPROVED "$T/review.md" "$T/qa-valid.md" reviewer-model qa-model > "$T/rc5.out" 2>&1 || rc=$?
ok "short mode: exit 0 and posts once" "[ $rc = 0 ] && [ \"\$(grep -c '^gh pr comment ' '$STUB_LOG')\" = 1 ]"
BODY3="$SF/tmp/review-comment-ENG-3-12.md"
ok "short mode: marker carries mode=short" "grep -q '^<!-- factory-review:v1 head=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa diff=.* verdict=APPROVED mode=short -->$' '$BODY3'"
ok "short mode: visible line says Short with the base and touched code" "grep -qx 'Review scope: Short (difference since bbbbbbb plus touched code)' '$BODY3'"
ok "short mode: visible line carries both verdicts" "grep -qx 'Short review verdict: APPROVED. Full review verdict: CHANGES_REQUESTED.' '$BODY3'"
ok "short mode: visible miss line names the missed blocking finding" "grep -qx 'Short review miss: the short review approved, but the full review requested changes over a blocking finding.' '$BODY3'"
ok "short mode: one findings record call adds one round" "jq -e '(.reviewRounds.rounds|length)==1 and .reviewRounds.rounds[0].mode==\"short\" and .reviewRounds.rounds[0].approvedBase==\"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\" and .reviewRounds.rounds[0].shortVerdict==\"APPROVED\" and .reviewRounds.rounds[0].fullVerdict==\"CHANGES_REQUESTED\"' '$SF/state/claims/test-app/ENG-3/state.json' >/dev/null"
mkdir -p "$SF/state/claims/test-app/ENG-4"
echo '{"issue":"ENG-4","stage":"review","reviewApproved":false}' > "$SF/state/claims/test-app/ENG-4/state.json"
: > "$STUB_LOG"
rc=0; "$SF/bin/review-comment.sh" ENG-4 12 APPROVED "$T/review.md" "$T/qa-valid.md" reviewer-model qa-model > "$T/rc6.out" 2>&1 || rc=$?
BODY4="$SF/tmp/review-comment-ENG-4-12.md"
ok "no environment values: full mode marker and Full scope line" "[ $rc = 0 ] && grep -q 'mode=full -->$' '$BODY4' && grep -qx 'Review scope: Full' '$BODY4' && ! grep -q 'Short review verdict:' '$BODY4'"

echo "--- a posted full review clears the one-head needs full marker"
mkdir -p "$SF/state/claims/test-app/ENG-5"
echo '{"issue":"ENG-5","stage":"review","reviewApproved":false,"reviewNeedsFullHead":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}' > "$SF/state/claims/test-app/ENG-5/state.json"
: > "$STUB_LOG"
rc=0; "$SF/bin/review-comment.sh" ENG-5 12 APPROVED "$T/review.md" "$T/qa-valid.md" reviewer-model qa-model > "$T/rc7.out" 2>&1 || rc=$?
ok "posted review clears reviewNeedsFullHead and records approval" "[ $rc = 0 ] && jq -e '.reviewApproved==true and (has(\"reviewNeedsFullHead\")|not)' '$SF/state/claims/test-app/ENG-5/state.json' >/dev/null"

echo "passed: $pass, failed: $fail"
[ "$fail" = 0 ]
