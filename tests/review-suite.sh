#!/bin/bash
# tests/review-suite.sh [REPO_DIR]
# Stub test for bin/review-stage.sh and bin/recover.sh on the bot review route.
# Uses a fake HOME, a local bare remote and stub gh and orca that record every call.
# Real tools and network untouched.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-review-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/log"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SFT="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$*" in
  "auth status") echo "Logged in"; exit 0;;
  *"--json mergeStateStatus,mergeable,"*)
    CNT=$(cat "$STUB_MERGE_COUNTER" 2>/dev/null || echo 0); CNT=$((CNT+1)); echo "$CNT" > "$STUB_MERGE_COUNTER"
    MS="${STUB_MERGE_STATE:-clean}"
    if [ -n "${STUB_MERGE_SEQ:-}" ]; then
      MS=$(printf '%s\n' "$STUB_MERGE_SEQ" | sed -n "${CNT}p")
      [ -n "$MS" ] || MS="${STUB_MERGE_STATE:-clean}"
    fi
    printf '{"mergeable":"%s","baseBranch":"%s","headSha":"%s"}\n' "$MS" "${STUB_BASE_BRANCH:-main}" "${STUB_PR_HEAD:-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa}"; exit 0;;
  *"--json headRefOid"*)
    printf '{"headSha":"%s"}\n' "${STUB_PR_HEAD:-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa}"; exit 0;;
  api\ repos/acme/test-app/branches/*\ --jq\ .commit.sha)
    [ "$STUB_BRANCH_TIP_FAIL" = 1 ] && { echo "stub branch tip failure" >&2; exit 1; }
    echo "${STUB_BRANCH_TIP_SHA:-basetip000}"; exit 0;;
  api\ repos/acme/test-app/compare/*\ --jq\ .merge_base_commit.sha)
    [ "$STUB_MERGE_BASE_FAIL" = 1 ] && { echo "stub merge base failure" >&2; exit 1; }
    echo "${STUB_MERGE_BASE_SHA:-basetip000}"; exit 0;;
  "pr view"*) echo "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"; exit 0;;
  "pr diff"*) echo "diff --git a/file b/file"; exit 0;;
esac
exit 0
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear issue") echo '{"result":{"issue":{"identifier":"ENG-1","title":"Recover the claim","description":"A worktree must exist before the review worker starts."},"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}';;
  "orchestration send")
    shift 2
    while [ $# -gt 0 ]; do
      if [ "$1" = --body-file ] && [ -n "${2:-}" ] && [ -n "${STUB_BODY:-}" ]; then cp "$2" "$STUB_BODY"; shift; fi
      shift
    done
    if [ -n "${REVIEW_SEND_FAIL:-}" ]; then
      echo '{"ok":false,"error":"stub send failure"}'
      exit 0
    fi
    if [ -n "${REVIEW_RACE_KEY:-}" ]; then
      "$HOME/.orca/software-factory/bin/review-stage.sh" check "$REVIEW_RACE_KEY" > "$STUB_LOG.check" 2>&1
    fi
    echo '{"ok":true,"result":{"messageId":"msg-1","chatId":"chat-1"}}';;
  "orchestration worker-show") echo '{"ok":true,"result":{"stage":"running"}}';;
  "orchestration worker-start") echo '{"ok":true,"result":{"dispatchId":"disp-1"}}';;
esac
exit 0
EOF
chmod +x "$T/stub/"*
export STUB_LOG="$T/log/calls"
export STUB_BODY="$T/log/review-body"
export STUB_MERGE_COUNTER="$T/log/merge-state-calls"

# A real checkout with a local bare origin so recover.sh's fetch succeeds without the network.
git init -q -b main "$T/co"
git -C "$T/co" -c user.email=factory@example.com -c user.name="Software Factory" commit -q --allow-empty -m init
git init -q --bare -b main "$T/origin.git"
git -C "$T/co" remote add origin "$T/origin.git"
git -C "$T/co" push -q origin main

env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/log/init" 2>&1; rc=$?
ok "install exits 0" "[ $rc = 0 ]"
jq '.enabled=true | .models |= with_entries(.value=["stub/a","stub/b"]) | .models["code-reviewer"]=["stub/reviewer-model","stub/other-model"] | .stageRouting.codeReviewer="bot"' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"

fresh_claim() { # KEY
  local k
  for k in $("$SFT/bin/claimctl.sh" active); do "$SFT/bin/claimctl.sh" set-stage "$k" "done"; done
  "$SFT/bin/claimctl.sh" claim "$1" || exit 1
  mkdir -p "$HOME/orca/workspaces/test-app/$(echo "$1" | tr A-Z a-z)-wt"
  "$SFT/bin/claimctl.sh" set-stage "$1" review
}
field() { jq -r --arg f "$2" '.[$f] // ""' "$SFT/state/claims/test-app/$1/state.json"; }

# 1. Bot review within the time.
fresh_claim ENG-1
"$SFT/bin/claimctl.sh" set-field ENG-1 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-1 botSentAt "$(date -u +%FT%TZ)"
: > "$STUB_LOG"
"$SFT/bin/recover.sh" > "$T/log/r1" 2>&1; rc=$?
ok "bot review within the time: recover exits 0" "[ $rc = 0 ]"
ok "bot review within the time: reports bot review running" "grep -q 'bot review running' '$T/log/r1'"
ok "bot review within the time: uses no attempt" "[ \"\$(field ENG-1 attempts)\" = 0 ]"
ok "bot review within the time: never starts a worker" "! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
ok "bot review within the time: keeps the bot route" "[ \"\$(field ENG-1 reviewRoute)\" = bot ]"

# 2. Bot review past the time.
fresh_claim ENG-2
"$SFT/bin/claimctl.sh" set-field ENG-2 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-2 botSentAt "$(date -u -v-11M +%FT%TZ)"
: > "$STUB_LOG"
"$SFT/bin/recover.sh" > "$T/log/r2" 2>&1; rc=$?
ok "bot review past the time: recover exits 0" "[ $rc = 0 ]"
ok "bot review past the time: records worker fallback" "[ \"\$(field ENG-2 reviewRoute)\" = worker-fallback ]"
ok "bot review past the time: starts exactly one worker reviewer" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ]"
ok "bot review past the time: increments attempts by one" "[ \"\$(field ENG-2 attempts)\" = 1 ]"
ok "bot review past the time: logs the fallback" "grep -q 'falling back to the worker route' '$SFT/logs/factory.jsonl'"
# A later sweep must not start a second worker for the same claim.
: > "$STUB_LOG"
"$SFT/bin/recover.sh" > "$T/log/r2b" 2>&1
ok "bot review past the time: a later sweep skips the live worker" "grep -q 'worker disp-1 alive in stage review' '$T/log/r2b'"
ok "bot review past the time: a later sweep starts no second worker" "! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
ok "bot review past the time: a later sweep does not use the bot fallback again" "! grep -q 'falling back to the worker route' '$T/log/r2b'"

# 3. Replied but not continued.
fresh_claim ENG-3
"$SFT/bin/claimctl.sh" set-field ENG-3 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-3 botSentAt "$(date -u -v-11M +%FT%TZ)"
"$SFT/bin/claimctl.sh" set-field ENG-3 botReplyAt "$(date -u +%FT%TZ)"
: > "$STUB_LOG"
"$SFT/bin/recover.sh" > "$T/log/r3" 2>&1; rc=$?
ok "replied but not continued: recover exits 0" "[ $rc = 0 ]"
ok "replied but not continued: relaunches the worker once" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ]"
ok "replied but not continued: increments attempts by one" "[ \"\$(field ENG-3 attempts)\" = 1 ]"

# 4. Second request after an earlier reply.
fresh_claim ENG-4
"$SFT/bin/claimctl.sh" set-field ENG-4 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-4 botSentAt "$(date -u -v-20M +%FT%TZ)"
"$SFT/bin/claimctl.sh" set-field ENG-4 botReplyAt "$(date -u -v-18M +%FT%TZ)"
"$SFT/bin/claimctl.sh" set-field ENG-4 botVerdict APPROVED
"$SFT/bin/claimctl.sh" set-field ENG-4 botModel stub/old-model
: > "$STUB_LOG"
"$SFT/bin/review-stage.sh" start ENG-4 12 > "$T/log/r4" 2>&1; rc=$?
ok "second request: start exits 0" "[ $rc = 0 ]"
ok "second request: clears botReplyAt" "[ -z \"\$(field ENG-4 botReplyAt)\" ]"
ok "second request: clears botVerdict" "[ -z \"\$(field ENG-4 botVerdict)\" ]"
ok "second request: clears botModel" "[ -z \"\$(field ENG-4 botModel)\" ]"
ok "second request: resets reviewRoute to bot" "[ \"\$(field ENG-4 reviewRoute)\" = bot ]"
ok "second request: records a fresh request time and message" "[ -n \"\$(field ENG-4 botSentAt)\" ] && [ \"\$(field ENG-4 botMsgId)\" = msg-1 ]"
ISSUE_LINE=$(grep -n '^- Linear issue:' "$STUB_BODY" | head -1 | cut -d: -f1)
PLAN_LINE=$(grep -n '^- Plan and acceptance criteria' "$STUB_BODY" | head -1 | cut -d: -f1)
ok "second request: review request lists the Linear issue before the plan" "[ -n '$ISSUE_LINE' ] && [ -n '$PLAN_LINE' ] && [ '$ISSUE_LINE' -lt '$PLAN_LINE' ]"
ok "second request: review request tells the reviewer to read the ticket first" "grep -q 'read the Linear ticket first and treat FACTORY_PLAN.md as secondary' '$STUB_BODY'"
ok "second request: review request names the conflict rule" "grep -q 'if the Linear ticket and the plan disagree, report the conflict and do not reject on the plan alone' '$STUB_BODY'"
"$SFT/bin/review-stage.sh" check ENG-4 > "$T/log/r4check" 2>&1; rc=$?
ok "second request: check exits 0" "[ $rc = 0 ]"
ok "second request: check waits instead of reporting bot already replied" "grep -q 'waiting:' '$T/log/r4check' && ! grep -q 'bot already replied' '$T/log/r4check'"

# 5. Late reply after the fallback.
fresh_claim ENG-5
"$SFT/bin/claimctl.sh" set-field ENG-5 reviewRoute worker-fallback
"$SFT/bin/claimctl.sh" set-field ENG-5 botSentAt "$(date -u -v-20M +%FT%TZ)"
printf 'REVIEW: APPROVED\nHEAD: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nMODEL: stub/reviewer-model\nNo findings.\n' > "$T/reply5"
echo "QA evidence" > "$T/qa5"
: > "$STUB_LOG"
"$SFT/bin/review-stage.sh" finish ENG-5 12 "$T/reply5" "$T/qa5" stub/qa-model > "$T/log/r5" 2>&1; rc=$?
ok "late reply after fallback: finish exits 4" "[ $rc = 4 ]"
ok "late reply after fallback: reports IGNORED instead of REJECTED" "grep -q '^IGNORED: late bot reply ignored' '$T/log/r5' && ! grep -q 'REJECTED' '$T/log/r5'"
ok "late reply after fallback: logs an ignored reply, not a rejection" "grep -q 'late bot reply ignored: fallback already started' '$SFT/logs/factory.jsonl' && ! grep -q 'bot reply rejected: late bot reply ignored' '$SFT/logs/factory.jsonl'"
ok "late reply after fallback: does not suggest starting another worker" "! grep -q 'run.sh' '$T/log/r5' && grep -q 'nothing to do' '$T/log/r5'"
ok "late reply after fallback: posts no comment" "! grep -q '^gh pr comment ' '$STUB_LOG'"
ok "late reply after fallback: records no botReplyAt" "[ -z \"\$(field ENG-5 botReplyAt)\" ]"
ok "late reply after fallback: records no approval" "[ -z \"\$(field ENG-5 reviewApproved)\" ]"

# 6. Worker route unchanged.
fresh_claim ENG-6
: > "$STUB_LOG"
"$SFT/bin/recover.sh" > "$T/log/r6" 2>&1; rc=$?
ok "worker route unchanged: recover exits 0" "[ $rc = 0 ]"
ok "worker route unchanged: relaunches the worker once" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ]"
ok "worker route unchanged: increments attempts by one" "[ \"\$(field ENG-6 attempts)\" = 1 ]"
ok "worker route unchanged: leaves reviewRoute unset" "[ -z \"\$(field ENG-6 reviewRoute)\" ]"

# 7. Renewed request with an expired previous request: no false fallback window.
fresh_claim ENG-7
"$SFT/bin/claimctl.sh" set-field ENG-7 reviewRoute bot
OLD_SENT=$(date -u -v-20M +%FT%TZ)
"$SFT/bin/claimctl.sh" set-field ENG-7 botSentAt "$OLD_SENT"
: > "$STUB_LOG"; rm -f "$STUB_LOG.check"
REVIEW_RACE_KEY=ENG-7 "$SFT/bin/review-stage.sh" start ENG-7 12 > "$T/log/r7" 2>&1; rc=$?
ok "renewed request: start exits 0" "[ $rc = 0 ]"
ok "renewed request: check during send does not report FALLBACK" "[ -f '$STUB_LOG.check' ] && grep -q 'waiting:' '$STUB_LOG.check' && ! grep -q 'FALLBACK' '$STUB_LOG.check'"
ok "renewed request: keeps the bot route and a fresh request time" "[ \"\$(field ENG-7 reviewRoute)\" = bot ] && [ \"\$(field ENG-7 botSentAt)\" != '$OLD_SENT' ]"
"$SFT/bin/review-stage.sh" check ENG-7 > "$T/log/r7check" 2>&1; rc=$?
ok "renewed request: check exits 0 after start" "[ $rc = 0 ]"
ok "renewed request: check waits instead of reporting FALLBACK" "grep -q 'waiting:' '$T/log/r7check' && ! grep -q 'FALLBACK' '$T/log/r7check'"

# 8. Failed send must restore the previous review state.
fresh_claim ENG-8
"$SFT/bin/claimctl.sh" set-field ENG-8 reviewRoute worker-fallback
"$SFT/bin/claimctl.sh" set-field ENG-8 botReplyAt "2026-12-14T10:00:00Z"
"$SFT/bin/claimctl.sh" set-field ENG-8 botVerdict APPROVED
"$SFT/bin/claimctl.sh" set-field ENG-8 botModel stub/old-model
"$SFT/bin/claimctl.sh" set-field ENG-8 botMsgId msg-old
"$SFT/bin/claimctl.sh" set-field ENG-8 botChatId chat-old
"$SFT/bin/claimctl.sh" set-field ENG-8 botSentAt "2026-12-14T09:00:00Z"
"$SFT/bin/claimctl.sh" set-field ENG-8 botHead bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
: > "$STUB_LOG"
REVIEW_SEND_FAIL=1 "$SFT/bin/review-stage.sh" start ENG-8 12 > "$T/log/r8" 2>&1; rc=$?
ok "failed send: start exits 1" "[ $rc = 1 ]"
ok "failed send: reports send failed" "grep -q 'send failed' '$T/log/r8'"
ok "failed send: preserves reviewRoute" "[ \"\$(field ENG-8 reviewRoute)\" = worker-fallback ]"
ok "failed send: preserves botReplyAt" "[ \"\$(field ENG-8 botReplyAt)\" = 2026-12-14T10:00:00Z ]"
ok "failed send: preserves botVerdict" "[ \"\$(field ENG-8 botVerdict)\" = APPROVED ]"
ok "failed send: preserves botModel" "[ \"\$(field ENG-8 botModel)\" = stub/old-model ]"
ok "failed send: preserves botMsgId" "[ \"\$(field ENG-8 botMsgId)\" = msg-old ]"
ok "failed send: preserves botChatId" "[ \"\$(field ENG-8 botChatId)\" = chat-old ]"
ok "failed send: preserves botSentAt" "[ \"\$(field ENG-8 botSentAt)\" = 2026-12-14T09:00:00Z ]"
ok "failed send: preserves botHead" "[ \"\$(field ENG-8 botHead)\" = bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb ]"
ok "failed send: logs the failed request" "grep -q 'bot review request FAILED to send' '$SFT/logs/factory.jsonl'"

# 9. Attempt cap must not release a claim whose bot review is healthy and still inside the window.
# The cap release used to run before the bot-wait check, so a claim that used up its attempts in
# earlier stages was released as needs-human while the bot was still reviewing.
fresh_claim ENG-9
MAXA=$(jq -r '.limits.maxRemediationAttempts // 3' "$SFT/intake-policy.json")
"$SFT/bin/claimctl.sh" set-field ENG-9 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-9 botSentAt "$(date -u +%FT%TZ)"
"$SFT/bin/claimctl.sh" set-field ENG-9 attempts "$MAXA"
: > "$STUB_LOG"
"$SFT/bin/recover.sh" > "$T/log/r9" 2>&1; rc=$?
ok "attempt cap with a fresh bot review: recover exits 0" "[ $rc = 0 ]"
ok "attempt cap with a fresh bot review: reports bot review running" "grep -q 'bot review running' '$T/log/r9'"
ok "attempt cap with a fresh bot review: does not release with needs-human" "! grep -q 'released ENG-9 (needs-human)' '$T/log/r9' && ! grep -q 'label add ENG-9 --label needs-human' '$STUB_LOG'"
ok "attempt cap with a fresh bot review: keeps the claim in review on the bot route" "[ \"\$(field ENG-9 stage)\" = review ] && [ \"\$(field ENG-9 reviewRoute)\" = bot ]"
ok "attempt cap with a fresh bot review: uses no further attempt" "[ \"\$(field ENG-9 attempts)\" = $MAXA ]"
ok "attempt cap with a fresh bot review: never starts a worker" "! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"

# 10. A busy claim lock makes finish exit 5 (retry on the next sweep), not 0 (posted), and keeps the reply file.
fresh_claim ENG-10
"$SFT/bin/claimctl.sh" set-field ENG-10 reviewRoute bot
printf 'REVIEW: APPROVED\nHEAD: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nMODEL: stub/reviewer-model\nNo findings.\n' > "$T/reply10"
echo "QA evidence" > "$T/qa10"
"$SFT/bin/claimctl.sh" lock ENG-10 || exit 1
: > "$STUB_LOG"
"$SFT/bin/review-stage.sh" finish ENG-10 12 "$T/reply10" "$T/qa10" stub/qa-model > "$T/log/r10" 2>&1; rc=$?
ok "busy claim lock: finish exits 5, not 0" "[ $rc = 5 ]"
ok "busy claim lock: reports claim busy, not posted" "grep -q 'claim busy' '$T/log/r10' && ! grep -q 'posted' '$T/log/r10'"
ok "busy claim lock: keeps the reply file" "[ -s '$T/reply10' ]"
ok "busy claim lock: posts no review comment" "! grep -q '^gh pr comment ' '$STUB_LOG'"
ok "busy claim lock: records no botReplyAt" "[ -z \"\$(field ENG-10 botReplyAt)\" ]"
"$SFT/bin/claimctl.sh" unlock ENG-10

# 11. A busy claim lock makes start exit 5 (retry on the next sweep), not 0 (sent), and sends no request.
fresh_claim ENG-11
"$SFT/bin/claimctl.sh" lock ENG-11 || exit 1
: > "$STUB_LOG"
"$SFT/bin/review-stage.sh" start ENG-11 12 > "$T/log/r11" 2>&1; rc=$?
ok "busy claim lock: start exits 5, not 0" "[ $rc = 5 ]"
ok "busy claim lock: start reports claim busy" "grep -q 'claim busy' '$T/log/r11'"
ok "busy claim lock: start sends no review request" "! grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "busy claim lock: start records no bot route" "[ -z \"\$(field ENG-11 reviewRoute)\" ]"
"$SFT/bin/claimctl.sh" unlock ENG-11

# 12. Mergeability gate: conflict refuses a bot review request and leaves the claim untouched.
fresh_claim ENG-12
BEFORE=$(cat "$SFT/state/claims/test-app/ENG-12/state.json")
: > "$STUB_LOG"; rm -f "$STUB_MERGE_COUNTER"
rc=0; GH_TRY_FAST=1 STUB_MERGE_STATE=conflict "$SFT/bin/review-stage.sh" start ENG-12 42 > "$T/log/r12" 2>&1 || rc=$?
ok "mergeability conflict: start exits 2" "[ $rc = 2 ]"
ok "mergeability conflict: message names the conflict step" "grep -q '^refusing to request a review for ENG-12: PR 42 conflicts with main (state: conflict). No review was requested.' '$T/log/r12' && grep -q 'Run the conflict step first (bin/run.sh ENG-12 fix <model>, the pr-maintenance stage)' '$T/log/r12' && grep -q 'bin/review-stage.sh start ENG-12 42 again' '$T/log/r12'"
ok "mergeability conflict: sends no review request" "! grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "mergeability conflict: leaves the claim untouched" "[ \"\$(cat '$SFT/state/claims/test-app/ENG-12/state.json')\" = '$BEFORE' ]"
ok "mergeability conflict: records no reviewRoute or botSentAt" "[ -z \"\$(field ENG-12 reviewRoute)\" ] && [ -z \"\$(field ENG-12 botSentAt)\" ]"
ok "mergeability conflict: releases the claim lock" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-12' ]"
ok "mergeability conflict: no ancestry read is needed" "! grep -q 'repos/acme/test-app/branches' '$STUB_LOG' && ! grep -q 'repos/acme/test-app/compare' '$STUB_LOG'"

# 13. Mergeability gate: behind refuses a bot review request and leaves the claim untouched.
fresh_claim ENG-13
BEFORE=$(cat "$SFT/state/claims/test-app/ENG-13/state.json")
: > "$STUB_LOG"; rm -f "$STUB_MERGE_COUNTER"
rc=0; GH_TRY_FAST=1 STUB_MERGE_STATE=behind "$SFT/bin/review-stage.sh" start ENG-13 42 > "$T/log/r13" 2>&1 || rc=$?
ok "mergeability behind: start exits 2" "[ $rc = 2 ]"
ok "mergeability behind: message names the update-branch step" "grep -q '^refusing to request a review for ENG-13: PR 42 is behind main (state: behind). No review was requested.' '$T/log/r13' && grep -q 'Run the update-branch step first (bin/run.sh ENG-13 fix <model>, the pr-maintenance stage, updates the branch from main and pushes)' '$T/log/r13'"
ok "mergeability behind: sends no review request" "! grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "mergeability behind: leaves the claim untouched" "[ \"\$(cat '$SFT/state/claims/test-app/ENG-13/state.json')\" = '$BEFORE' ]"
ok "mergeability behind: releases the claim lock" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-13' ]"

# 14. Mergeability gate: clean proceeds and sends the request.
fresh_claim ENG-14
: > "$STUB_LOG"; rm -f "$STUB_MERGE_COUNTER"
rc=0; GH_TRY_FAST=1 STUB_MERGE_STATE=clean "$SFT/bin/review-stage.sh" start ENG-14 42 > "$T/log/r14" 2>&1 || rc=$?
ok "mergeability clean: start exits 0" "[ $rc = 0 ]"
ok "mergeability clean: request is sent" "grep -q '^orca orchestration send ' '$STUB_LOG' && grep -q '^sent msg-1 chat chat-1' '$T/log/r14'"
ok "mergeability clean: records the bot route" "[ \"\$(field ENG-14 reviewRoute)\" = bot ]"
ok "mergeability clean: ancestry is confirmed against the base branch tip" "grep -q 'repos/acme/test-app/branches/main --jq .commit.sha' '$STUB_LOG' && grep -q 'repos/acme/test-app/compare/basetip000...aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --jq .merge_base_commit.sha' '$STUB_LOG'"

# 15. Mergeability gate: unknown forever retries briefly, then proceeds and logs the unknown state.
fresh_claim ENG-15
: > "$STUB_LOG"; rm -f "$STUB_MERGE_COUNTER"; : > "$SFT/logs/factory.jsonl"
rc=0; GH_TRY_FAST=1 STUB_MERGE_STATE=unknown "$SFT/bin/review-stage.sh" start ENG-15 42 > "$T/log/r15" 2>&1 || rc=$?
ok "mergeability unknown: start exits 0" "[ $rc = 0 ]"
ok "mergeability unknown: retries the read more than once" "[ \$(cat '$STUB_MERGE_COUNTER') -gt 1 ]"
ok "mergeability unknown: request is sent" "grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "mergeability unknown: prints the unknown line" "grep -q 'mergeability of PR 42 could not be read after 3 reads (state: unknown); requesting the review anyway' '$T/log/r15'"
ok "mergeability unknown: logs the unknown state" "grep -q '\"stage\":\"mergeability\"' '$SFT/logs/factory.jsonl' && grep -q 'mergeability unknown' '$SFT/logs/factory.jsonl'"

# 16. Mergeability gate: unknown then clean proceeds without refusing.
fresh_claim ENG-16
: > "$STUB_LOG"; rm -f "$STUB_MERGE_COUNTER"
rc=0; GH_TRY_FAST=1 STUB_MERGE_SEQ=$'unknown\nclean' "$SFT/bin/review-stage.sh" start ENG-16 42 > "$T/log/r16" 2>&1 || rc=$?
ok "mergeability unknown then clean: start exits 0" "[ $rc = 0 ]"
ok "mergeability unknown then clean: reads twice before proceeding" "[ \$(cat '$STUB_MERGE_COUNTER') = 2 ]"
ok "mergeability unknown then clean: request is sent and nothing is refused" "grep -q '^orca orchestration send ' '$STUB_LOG' && ! grep -q 'refusing' '$T/log/r16'"

# 17. GitHub ancestry check: forge reports clean but the base tip is not contained in the head, so start refuses.
fresh_claim ENG-17
BEFORE=$(cat "$SFT/state/claims/test-app/ENG-17/state.json")
: > "$STUB_LOG"; rm -f "$STUB_MERGE_COUNTER"
rc=0; GH_TRY_FAST=1 STUB_MERGE_STATE=clean STUB_BRANCH_TIP_SHA=newhead STUB_MERGE_BASE_SHA=oldbase "$SFT/bin/review-stage.sh" start ENG-17 42 > "$T/log/r17" 2>&1 || rc=$?
ok "github ancestry behind: start exits 2" "[ $rc = 2 ]"
ok "github ancestry behind: message has the prefix and names the update-branch step" "grep -q '^refusing to request a review for ENG-17: PR 42 is behind main (state: behind). No review was requested.' '$T/log/r17' && grep -q 'Run the update-branch step first (bin/run.sh ENG-17 fix <model>, the pr-maintenance stage, updates the branch from main and pushes)' '$T/log/r17'"
ok "github ancestry behind: reads the base tip and compares it with the head" "grep -q 'repos/acme/test-app/branches/main --jq .commit.sha' '$STUB_LOG' && grep -q 'repos/acme/test-app/compare/newhead...aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --jq .merge_base_commit.sha' '$STUB_LOG'"
ok "github ancestry behind: sends no review request" "! grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "github ancestry behind: leaves the claim untouched" "[ \"\$(cat '$SFT/state/claims/test-app/ENG-17/state.json')\" = '$BEFORE' ]"
ok "github ancestry behind: releases the claim lock" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-17' ]"

# 18. GitHub conflict keeps priority over the ancestry check: no branch tip or compare read is needed.
fresh_claim ENG-18
BEFORE=$(cat "$SFT/state/claims/test-app/ENG-18/state.json")
: > "$STUB_LOG"; rm -f "$STUB_MERGE_COUNTER"
rc=0; GH_TRY_FAST=1 STUB_MERGE_STATE=conflict STUB_BRANCH_TIP_SHA=newhead STUB_MERGE_BASE_SHA=oldbase "$SFT/bin/review-stage.sh" start ENG-18 42 > "$T/log/r18" 2>&1 || rc=$?
ok "github conflict priority: start exits 2" "[ $rc = 2 ]"
ok "github conflict priority: message has the prefix and names the conflict step, not behind" "grep -q '^refusing to request a review for ENG-18: PR 42 conflicts with main (state: conflict). No review was requested.' '$T/log/r18' && ! grep -q 'is behind main' '$T/log/r18'"
ok "github conflict priority: no ancestry read is needed" "! grep -q 'repos/acme/test-app/branches' '$STUB_LOG' && ! grep -q 'repos/acme/test-app/compare' '$STUB_LOG'"
ok "github conflict priority: sends no review request" "! grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "github conflict priority: leaves the claim untouched" "[ \"\$(cat '$SFT/state/claims/test-app/ENG-18/state.json')\" = '$BEFORE' ]"

# 19. GitHub ancestry check unreadable (base branch tip): retries briefly, logs unknown and proceeds.
fresh_claim ENG-19
: > "$STUB_LOG"; rm -f "$STUB_MERGE_COUNTER"; : > "$SFT/logs/factory.jsonl"
rc=0; GH_TRY_FAST=1 STUB_MERGE_STATE=clean STUB_BRANCH_TIP_FAIL=1 "$SFT/bin/review-stage.sh" start ENG-19 42 > "$T/log/r19" 2>&1 || rc=$?
ok "github ancestry unknown tip: start exits 0" "[ $rc = 0 ]"
ok "github ancestry unknown tip: the base branch tip read retried three times" "[ \$(grep -c 'repos/acme/test-app/branches/main' '$STUB_LOG') = 3 ]"
ok "github ancestry unknown tip: prints the unknown line" "grep -q 'mergeability of PR 42 could not be read after 3 reads (state: unknown); requesting the review anyway' '$T/log/r19'"
ok "github ancestry unknown tip: the request is sent anyway" "grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "github ancestry unknown tip: logs the unknown state" "grep -q '\"stage\":\"mergeability\"' '$SFT/logs/factory.jsonl' && grep -q 'mergeability unknown; proceeding to request a review' '$SFT/logs/factory.jsonl'"
ok "github ancestry unknown tip: records the bot route" "[ \"\$(field ENG-19 reviewRoute)\" = bot ]"

# 20. GitHub ancestry check unreadable (merge base): retries briefly, logs unknown and proceeds.
fresh_claim ENG-20
: > "$STUB_LOG"; rm -f "$STUB_MERGE_COUNTER"; : > "$SFT/logs/factory.jsonl"
rc=0; GH_TRY_FAST=1 STUB_MERGE_STATE=clean STUB_MERGE_BASE_FAIL=1 "$SFT/bin/review-stage.sh" start ENG-20 42 > "$T/log/r20" 2>&1 || rc=$?
ok "github ancestry unknown merge base: start exits 0" "[ $rc = 0 ]"
ok "github ancestry unknown merge base: the compare read retried three times" "[ \$(grep -c 'repos/acme/test-app/compare/basetip000' '$STUB_LOG') = 3 ]"
ok "github ancestry unknown merge base: prints the unknown line" "grep -q 'mergeability of PR 42 could not be read after 3 reads (state: unknown); requesting the review anyway' '$T/log/r20'"
ok "github ancestry unknown merge base: the request is sent anyway" "grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "github ancestry unknown merge base: logs the unknown state" "grep -q '\"stage\":\"mergeability\"' '$SFT/logs/factory.jsonl' && grep -q 'mergeability unknown; proceeding to request a review' '$SFT/logs/factory.jsonl'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
