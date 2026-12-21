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
  "pr view"*) echo '{"headSha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}'; exit 0;;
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
  "orchestration worker-show")
    if [ -n "${REVIEW_SHOW_FAIL:-}" ] && grep -q '^orca orchestration worker-stop ' "$STUB_LOG" 2>/dev/null; then
      if [ "$REVIEW_SHOW_FAIL" = invalid ]; then echo 'not-json'; exit 0; fi
      echo 'not-json'
      exit 1
    fi
    if [ -n "${REVIEW_SETTLED_MARKER:-}" ] && [ -f "$REVIEW_SETTLED_MARKER" ]; then echo '{"ok":true,"result":{"stage":"settled"}}'; else echo '{"ok":true,"result":{"stage":"running"}}'; fi;;
  "orchestration worker-stop")
    if [ -n "${REVIEW_STOP_FAIL:-}" ]; then
      [ -z "${REVIEW_STOP_SETTLES:-}" ] || : > "$REVIEW_STOP_SETTLES"
      echo '{"ok":false,"error":"stub worker-stop failure"}'
      exit 1
    fi
    echo '{"ok":true}';;
  "orchestration worker-start") echo '{"ok":true,"result":{"dispatchId":"disp-1"}}';;
esac
exit 0
EOF
chmod +x "$T/stub/"*
export STUB_LOG="$T/log/calls"
export STUB_BODY="$T/log/review-body"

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
"$SFT/bin/claimctl.sh" set-field ENG-8 reviewPostedHead bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
"$SFT/bin/claimctl.sh" set-field ENG-8 reviewPostedAt "2026-12-14T10:01:00Z"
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
ok "failed send: preserves reviewPostedHead" "[ \"\$(field ENG-8 reviewPostedHead)\" = bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb ]"
ok "failed send: preserves reviewPostedAt" "[ \"\$(field ENG-8 reviewPostedAt)\" = 2026-12-14T10:01:00Z ]"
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

# 12. A late reply for the current head is accepted while the fallback worker reviewer is still running.
fresh_claim ENG-12
"$SFT/bin/claimctl.sh" set-field ENG-12 reviewRoute worker-fallback
"$SFT/bin/claimctl.sh" set-field ENG-12 dispatchId disp-1
"$SFT/bin/claimctl.sh" set-field ENG-12 botSentAt "$(date -u -v-20M +%FT%TZ)"
printf 'REVIEW: APPROVED\nHEAD: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nMODEL: stub/reviewer-model\nNo findings.\n' > "$T/reply12"
printf 'QA: PASS\nQA evidence\n' > "$T/qa12"
: > "$STUB_LOG"
"$SFT/bin/review-stage.sh" finish ENG-12 12 "$T/reply12" "$T/qa12" stub/qa-model > "$T/log/r12" 2>&1; rc=$?
ok "late reply while worker runs: finish exits 0" "[ $rc = 0 ]"
ok "late reply while worker runs: posts exactly one PR comment" "[ \$(grep -c '^gh pr comment ' '$STUB_LOG') = 1 ]"
ok "late reply while worker runs: stops the fallback worker" "grep -q '^orca orchestration worker-stop --dispatch disp-1 ' '$STUB_LOG'"
ok "late reply while worker runs: records botReplyAt" "[ -n \"\$(field ENG-12 botReplyAt)\" ]"
ok "late reply while worker runs: records botVerdict APPROVED" "[ \"\$(field ENG-12 botVerdict)\" = APPROVED ]"
ok "late reply while worker runs: records botLateAccepted" "[ -n \"\$(field ENG-12 botLateAccepted)\" ]"
ok "late reply while worker runs: sets reviewRoute back to bot" "[ \"\$(field ENG-12 reviewRoute)\" = bot ]"
ok "late reply while worker runs: logs the acceptance" "grep -q 'late bot reply accepted for head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa: fallback worker disp-1 stopped' '$SFT/logs/factory.jsonl'"
ok "late reply while worker runs: records the posted review head" "[ \"\$(field ENG-12 reviewPostedHead)\" = aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa ]"

# 13. A late reply after the worker review posted is still ignored.
fresh_claim ENG-13
"$SFT/bin/claimctl.sh" set-field ENG-13 reviewRoute worker-fallback
"$SFT/bin/claimctl.sh" set-field ENG-13 dispatchId disp-1
"$SFT/bin/claimctl.sh" set-field ENG-13 reviewPostedHead aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
"$SFT/bin/claimctl.sh" set-field ENG-13 botSentAt "$(date -u -v-20M +%FT%TZ)"
printf 'REVIEW: APPROVED\nHEAD: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nMODEL: stub/reviewer-model\nNo findings.\n' > "$T/reply13"
printf 'QA: PASS\nQA evidence\n' > "$T/qa13"
: > "$STUB_LOG"
"$SFT/bin/review-stage.sh" finish ENG-13 12 "$T/reply13" "$T/qa13" stub/qa-model > "$T/log/r13" 2>&1; rc=$?
ok "late reply after worker posted: finish exits 4" "[ $rc = 4 ]"
ok "late reply after worker posted: reports the posted review for the head" "grep -q '^IGNORED: late bot reply ignored: the worker review is already posted for head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' '$T/log/r13'"
ok "late reply after worker posted: logs the ignored reply" "grep -q 'late bot reply ignored: the worker review is already posted for head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' '$SFT/logs/factory.jsonl'"
ok "late reply after worker posted: posts no comment" "! grep -q '^gh pr comment ' '$STUB_LOG'"
ok "late reply after worker posted: stops no worker" "! grep -q '^orca orchestration worker-stop ' '$STUB_LOG'"
ok "late reply after worker posted: records no botReplyAt" "[ -z \"\$(field ENG-13 botReplyAt)\" ]"

# 14. A CHANGES REQUESTED late reply while the worker runs exits 3, posts the comment and stops the worker.
fresh_claim ENG-14
"$SFT/bin/claimctl.sh" set-field ENG-14 reviewRoute worker-fallback
"$SFT/bin/claimctl.sh" set-field ENG-14 dispatchId disp-1
"$SFT/bin/claimctl.sh" set-field ENG-14 botSentAt "$(date -u -v-20M +%FT%TZ)"
printf 'REVIEW: CHANGES REQUESTED\nHEAD: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nMODEL: stub/reviewer-model\nFix the bug.\n' > "$T/reply14"
printf 'QA: PASS\nQA evidence\n' > "$T/qa14"
: > "$STUB_LOG"
"$SFT/bin/review-stage.sh" finish ENG-14 12 "$T/reply14" "$T/qa14" stub/qa-model > "$T/log/r14" 2>&1; rc=$?
ok "late changes requested while worker runs: finish exits 3" "[ $rc = 3 ]"
ok "late changes requested while worker runs: posts exactly one PR comment" "[ \$(grep -c '^gh pr comment ' '$STUB_LOG') = 1 ]"
ok "late changes requested while worker runs: stops the fallback worker" "grep -q '^orca orchestration worker-stop --dispatch disp-1 ' '$STUB_LOG'"
ok "late changes requested while worker runs: records botVerdict CHANGES_REQUESTED" "[ \"\$(field ENG-14 botVerdict)\" = CHANGES_REQUESTED ]"
ok "late changes requested while worker runs: sets reviewRoute back to bot" "[ \"\$(field ENG-14 reviewRoute)\" = bot ]"
ok "late changes requested while worker runs: records no approval" "[ -z \"\$(field ENG-14 reviewApproved)\" ]"

# 15. The bot reply timeout is read from stageRouting.botReplyTimeoutMinutes and validated.
fresh_claim ENG-15
"$SFT/bin/claimctl.sh" set-field ENG-15 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-15 botSentAt "$(date -u -v-11M +%FT%TZ)"
cp "$SFT/intake-policy.json" "$T/policy.before-timeout"
jq '.stageRouting.botReplyTimeoutMinutes=20' "$SFT/intake-policy.json" > "$T/pol15" && mv "$T/pol15" "$SFT/intake-policy.json"
"$SFT/bin/review-stage.sh" check ENG-15 > "$T/log/r15a" 2>&1; rc=$?
ok "timeout setting: check exits 0 within a 20 minute window" "[ $rc = 0 ]"
ok "timeout setting: check reports waiting 11 of 20 minutes" "grep -q 'waiting: 11 of 20 minutes' '$T/log/r15a'"
ok "timeout setting: check prints no FALLBACK within the window" "! grep -q 'FALLBACK' '$T/log/r15a'"
ok "timeout setting: check keeps the bot route within the window" "[ \"\$(field ENG-15 reviewRoute)\" = bot ]"
: > "$STUB_LOG"
"$SFT/bin/recover.sh" > "$T/log/r15rec" 2>&1; rc=$?
ok "timeout setting: recover exits 0" "[ $rc = 0 ]"
ok "timeout setting: recover reports bot review running 11 of 20 minutes" "grep -q 'bot review running (11 of 20 minutes)' '$T/log/r15rec'"
ok "timeout setting: recover keeps the bot route within the window" "[ \"\$(field ENG-15 reviewRoute)\" = bot ]"
"$SFT/bin/claimctl.sh" set-field ENG-15 botSentAt "$(date -u -v-21M +%FT%TZ)"
"$SFT/bin/review-stage.sh" check ENG-15 > "$T/log/r15b" 2>&1; rc=$?
ok "timeout setting: check exits 0 past the 20 minute window" "[ $rc = 0 ]"
ok "timeout setting: check reports FALLBACK past the window" "grep -q 'FALLBACK' '$T/log/r15b'"
ok "timeout setting: check records worker-fallback past the window" "[ \"\$(field ENG-15 reviewRoute)\" = worker-fallback ]"
for v in 3 20 30; do
  jq --argjson v "$v" '.stageRouting.botReplyTimeoutMinutes=$v' "$SFT/intake-policy.json" > "$T/pol15" && mv "$T/pol15" "$SFT/intake-policy.json"
  "$D/setup/validate-policy.sh" "$SFT/intake-policy.json" > "$T/log/val15" 2>&1; rc=$?
  ok "timeout setting: validate-policy accepts $v" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/val15'"
done
jq 'del(.stageRouting.botReplyTimeoutMinutes)' "$SFT/intake-policy.json" > "$T/pol15" && mv "$T/pol15" "$SFT/intake-policy.json"
"$D/setup/validate-policy.sh" "$SFT/intake-policy.json" > "$T/log/val15" 2>&1; rc=$?
ok "timeout setting: validate-policy accepts an absent setting" "[ $rc = 0 ] && ! grep -q '^FAIL' '$T/log/val15'"
for v in 2 31 '"10"'; do
  jq --argjson v "$v" '.stageRouting.botReplyTimeoutMinutes=$v' "$SFT/intake-policy.json" > "$T/pol15" && mv "$T/pol15" "$SFT/intake-policy.json"
  "$D/setup/validate-policy.sh" "$SFT/intake-policy.json" > "$T/log/val15" 2>&1; rc=$?
  ok "timeout setting: validate-policy rejects $v" "[ $rc != 0 ] && grep -q '^FAIL  optional stageRouting.botReplyTimeoutMinutes' '$T/log/val15'"
done
cp "$T/policy.before-timeout" "$SFT/intake-policy.json"

# 16. An invalid late reply while the fallback worker is live is ignored, leaving the worker running.
fresh_claim ENG-16
"$SFT/bin/claimctl.sh" set-field ENG-16 reviewRoute worker-fallback
"$SFT/bin/claimctl.sh" set-field ENG-16 dispatchId disp-1
"$SFT/bin/claimctl.sh" set-field ENG-16 botSentAt "$(date -u -v-20M +%FT%TZ)"
printf 'REVIEW: APPROVED\nHEAD: bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb\nMODEL: stub/reviewer-model\nNo findings.\n' > "$T/reply16"
printf 'QA: PASS\nQA evidence\n' > "$T/qa16"
: > "$STUB_LOG"
"$SFT/bin/review-stage.sh" finish ENG-16 12 "$T/reply16" "$T/qa16" stub/qa-model > "$T/log/r16" 2>&1; rc=$?
ok "stale head while worker runs: finish exits 4 to leave the worker alone" "[ $rc = 4 ]"
ok "stale head while worker runs: reports IGNORED, not REJECTED" "grep -q '^IGNORED: late bot reply ignored: invalid reply while fallback worker disp-1 is still live: reply is for head bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb, current head is aaaaaaa' '$T/log/r16' && ! grep -q 'REJECTED' '$T/log/r16'"
ok "stale head while worker runs: logs the ignored reply, not a rejection" "grep -q 'late bot reply ignored: invalid reply while fallback worker disp-1 is still live: reply is for head' '$SFT/logs/factory.jsonl' && ! grep -q 'bot reply rejected:' '$SFT/logs/factory.jsonl'"
ok "stale head while worker runs: suggests no second worker" "! grep -q 'run.sh' '$T/log/r16'"
ok "stale head while worker runs: stops no worker" "! grep -q '^orca orchestration worker-stop ' '$STUB_LOG'"
ok "stale head while worker runs: posts no comment" "! grep -q '^gh pr comment ' '$STUB_LOG'"
ok "stale head while worker runs: keeps reviewRoute worker-fallback" "[ \"\$(field ENG-16 reviewRoute)\" = worker-fallback ]"
ok "stale head while worker runs: records no botLateAccepted" "[ -z \"\$(field ENG-16 botLateAccepted)\" ]"
ok "stale head while worker runs: records no botReplyAt" "[ -z \"\$(field ENG-16 botReplyAt)\" ]"
ok "stale head while worker runs: records no reviewPostedHead" "[ -z \"\$(field ENG-16 reviewPostedHead)\" ]"

# 17. A failed worker-stop while the fallback worker is still live does not accept the late reply and posts nothing.
fresh_claim ENG-17
"$SFT/bin/claimctl.sh" set-field ENG-17 reviewRoute worker-fallback
"$SFT/bin/claimctl.sh" set-field ENG-17 dispatchId disp-1
"$SFT/bin/claimctl.sh" set-field ENG-17 botSentAt "$(date -u -v-20M +%FT%TZ)"
printf 'REVIEW: APPROVED\nHEAD: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nMODEL: stub/reviewer-model\nNo findings.\n' > "$T/reply17"
printf 'QA: PASS\nQA evidence\n' > "$T/qa17"
: > "$STUB_LOG"
REVIEW_STOP_FAIL=1 "$SFT/bin/review-stage.sh" finish ENG-17 12 "$T/reply17" "$T/qa17" stub/qa-model > "$T/log/r17" 2>&1; rc=$?
ok "failed stop with live worker: finish exits 5 to retry" "[ $rc = 5 ]"
ok "failed stop with live worker: reports BUSY and not accepted" "grep -q '^BUSY: late bot reply not accepted' '$T/log/r17' && ! grep -q 'posted on PR' '$T/log/r17'"
ok "failed stop with live worker: attempts to stop the fallback worker" "grep -q '^orca orchestration worker-stop --dispatch disp-1 ' '$STUB_LOG'"
ok "failed stop with live worker: re-checks whether the worker is live" "grep -q '^orca orchestration worker-show --dispatch disp-1 ' '$STUB_LOG'"
ok "failed stop with live worker: posts no comment" "! grep -q '^gh pr comment ' '$STUB_LOG'"
ok "failed stop with live worker: keeps reviewRoute worker-fallback" "[ \"\$(field ENG-17 reviewRoute)\" = worker-fallback ]"
ok "failed stop with live worker: records no botLateAccepted" "[ -z \"\$(field ENG-17 botLateAccepted)\" ]"
ok "failed stop with live worker: records no botReplyAt" "[ -z \"\$(field ENG-17 botReplyAt)\" ]"
ok "failed stop with live worker: records no reviewPostedHead" "[ -z \"\$(field ENG-17 reviewPostedHead)\" ]"
ok "failed stop with live worker: logs the retryable refusal" "grep -q 'late bot reply not accepted: fallback worker disp-1 is still live or its status is unknown after worker-stop failed' '$SFT/logs/factory.jsonl'"

# 18. A failed worker-stop is accepted when the worker is no longer live afterwards.
fresh_claim ENG-18
"$SFT/bin/claimctl.sh" set-field ENG-18 reviewRoute worker-fallback
"$SFT/bin/claimctl.sh" set-field ENG-18 dispatchId disp-1
"$SFT/bin/claimctl.sh" set-field ENG-18 botSentAt "$(date -u -v-20M +%FT%TZ)"
printf 'REVIEW: APPROVED\nHEAD: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nMODEL: stub/reviewer-model\nNo findings.\n' > "$T/reply18"
printf 'QA: PASS\nQA evidence\n' > "$T/qa18"
: > "$STUB_LOG"
REVIEW_STOP_FAIL=1 REVIEW_STOP_SETTLES="$T/log/worker18-settled" REVIEW_SETTLED_MARKER="$T/log/worker18-settled" "$SFT/bin/review-stage.sh" finish ENG-18 12 "$T/reply18" "$T/qa18" stub/qa-model > "$T/log/r18" 2>&1; rc=$?
ok "failed stop with gone worker: finish exits 0" "[ $rc = 0 ]"
ok "failed stop with gone worker: posts exactly one PR comment" "[ \$(grep -c '^gh pr comment ' '$STUB_LOG') = 1 ]"
ok "failed stop with gone worker: records botLateAccepted" "[ -n \"\$(field ENG-18 botLateAccepted)\" ]"
ok "failed stop with gone worker: sets reviewRoute back to bot" "[ \"\$(field ENG-18 reviewRoute)\" = bot ]"
ok "failed stop with gone worker: logs the acceptance without claiming a stop" "grep -q 'late bot reply accepted for head aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa: fallback worker disp-1 no longer live' '$SFT/logs/factory.jsonl'"

# 19. A failed worker-stop plus a failed or invalid worker-show is not treated as the worker gone.
n=19
for mode in error invalid; do
  fresh_claim "ENG-$n"
  "$SFT/bin/claimctl.sh" set-field "ENG-$n" reviewRoute worker-fallback
  "$SFT/bin/claimctl.sh" set-field "ENG-$n" dispatchId disp-1
  "$SFT/bin/claimctl.sh" set-field "ENG-$n" botSentAt "$(date -u -v-20M +%FT%TZ)"
  printf 'REVIEW: APPROVED\nHEAD: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nMODEL: stub/reviewer-model\nNo findings.\n' > "$T/reply$n"
  printf 'QA: PASS\nQA evidence\n' > "$T/qa$n"
  : > "$STUB_LOG"
  REVIEW_STOP_FAIL=1 REVIEW_SHOW_FAIL="$mode" "$SFT/bin/review-stage.sh" finish "ENG-$n" 12 "$T/reply$n" "$T/qa$n" stub/qa-model > "$T/log/r$n" 2>&1; rc=$?
  ok "failed stop with unreadable worker ($mode): finish exits 5" "[ $rc = 5 ]"
  ok "failed stop with unreadable worker ($mode): reports BUSY and not accepted" "grep -q '^BUSY: late bot reply not accepted' '$T/log/r$n' && ! grep -q 'posted on PR' '$T/log/r$n'"
  ok "failed stop with unreadable worker ($mode): attempts stop and status check" "grep -q '^orca orchestration worker-stop --dispatch disp-1 ' '$STUB_LOG' && grep -q '^orca orchestration worker-show --dispatch disp-1 ' '$STUB_LOG'"
  ok "failed stop with unreadable worker ($mode): posts no comment" "! grep -q '^gh pr comment ' '$STUB_LOG'"
  ok "failed stop with unreadable worker ($mode): keeps reviewRoute worker-fallback" "[ \"\$(field ENG-$n reviewRoute)\" = worker-fallback ]"
  ok "failed stop with unreadable worker ($mode): records no botLateAccepted" "[ -z \"\$(field ENG-$n botLateAccepted)\" ]"
  ok "failed stop with unreadable worker ($mode): records no botReplyAt" "[ -z \"\$(field ENG-$n botReplyAt)\" ]"
  ok "failed stop with unreadable worker ($mode): records no reviewPostedHead" "[ -z \"\$(field ENG-$n reviewPostedHead)\" ]"
  n=$((n + 1))
done

# 21. A late reply without a verdict while the fallback worker is live is ignored, not rejected.
fresh_claim ENG-21
"$SFT/bin/claimctl.sh" set-field ENG-21 reviewRoute worker-fallback
"$SFT/bin/claimctl.sh" set-field ENG-21 dispatchId disp-1
"$SFT/bin/claimctl.sh" set-field ENG-21 botSentAt "$(date -u -v-20M +%FT%TZ)"
printf 'HEAD: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nMODEL: stub/reviewer-model\nNo verdict line.\n' > "$T/reply21"
printf 'QA: PASS\nQA evidence\n' > "$T/qa21"
: > "$STUB_LOG"
"$SFT/bin/review-stage.sh" finish ENG-21 12 "$T/reply21" "$T/qa21" stub/qa-model > "$T/log/r21" 2>&1; rc=$?
ok "missing verdict while worker runs: finish exits 4" "[ $rc = 4 ]"
ok "missing verdict while worker runs: reports IGNORED for no verdict line" "grep -q '^IGNORED: late bot reply ignored: invalid reply while fallback worker disp-1 is still live: no verdict line' '$T/log/r21' && ! grep -q 'REJECTED' '$T/log/r21'"
ok "missing verdict while worker runs: stops no worker and posts no comment" "! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && ! grep -q '^gh pr comment ' '$STUB_LOG'"
ok "missing verdict while worker runs: records no botLateAccepted or botReplyAt" "[ -z \"\$(field ENG-21 botLateAccepted)\" ] && [ -z \"\$(field ENG-21 botReplyAt)\" ]"

# 22. A late reply from a disallowed model while the fallback worker is live is ignored, not rejected.
fresh_claim ENG-22
"$SFT/bin/claimctl.sh" set-field ENG-22 reviewRoute worker-fallback
"$SFT/bin/claimctl.sh" set-field ENG-22 dispatchId disp-1
"$SFT/bin/claimctl.sh" set-field ENG-22 botSentAt "$(date -u -v-20M +%FT%TZ)"
printf 'REVIEW: APPROVED\nHEAD: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nMODEL: evil/model\nNo findings.\n' > "$T/reply22"
printf 'QA: PASS\nQA evidence\n' > "$T/qa22"
: > "$STUB_LOG"
"$SFT/bin/review-stage.sh" finish ENG-22 12 "$T/reply22" "$T/qa22" stub/qa-model > "$T/log/r22" 2>&1; rc=$?
ok "disallowed model while worker runs: finish exits 4" "[ $rc = 4 ]"
ok "disallowed model while worker runs: reports IGNORED for the model" "grep -q '^IGNORED: late bot reply ignored: invalid reply while fallback worker disp-1 is still live: model evil/model is not in policy models.code-reviewer' '$T/log/r22' && ! grep -q 'REJECTED' '$T/log/r22'"
ok "disallowed model while worker runs: stops no worker and posts no comment" "! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && ! grep -q '^gh pr comment ' '$STUB_LOG'"
ok "disallowed model while worker runs: records no botLateAccepted or botReplyAt" "[ -z \"\$(field ENG-22 botLateAccepted)\" ] && [ -z \"\$(field ENG-22 botReplyAt)\" ]"

# 23. An explicit new bot review request clears the posted-review marker so the fresh reply is accepted.
fresh_claim ENG-23
"$SFT/bin/claimctl.sh" set-field ENG-23 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-23 reviewPostedHead aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
"$SFT/bin/claimctl.sh" set-field ENG-23 reviewPostedAt "2026-12-14T10:01:00Z"
"$SFT/bin/claimctl.sh" set-field ENG-23 botReplyAt "2026-12-14T10:00:00Z"
"$SFT/bin/claimctl.sh" set-field ENG-23 botVerdict APPROVED
"$SFT/bin/claimctl.sh" set-field ENG-23 botModel stub/old-model
"$SFT/bin/claimctl.sh" set-field ENG-23 botSentAt "2026-12-14T09:00:00Z"
printf 'REVIEW: APPROVED\nHEAD: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nMODEL: stub/reviewer-model\nNo findings.\n' > "$T/reply23"
printf 'QA: PASS\nQA evidence\n' > "$T/qa23"
: > "$STUB_LOG"
"$SFT/bin/review-stage.sh" start ENG-23 12 > "$T/log/r23start" 2>&1; rc=$?
ok "new bot request: start exits 0" "[ $rc = 0 ]"
ok "new bot request: clears reviewPostedHead" "[ -z \"\$(field ENG-23 reviewPostedHead)\" ]"
ok "new bot request: clears reviewPostedAt" "[ -z \"\$(field ENG-23 reviewPostedAt)\" ]"
ok "new bot request: clears botReplyAt" "[ -z \"\$(field ENG-23 botReplyAt)\" ]"
: > "$STUB_LOG"
"$SFT/bin/review-stage.sh" finish ENG-23 12 "$T/reply23" "$T/qa23" stub/qa-model > "$T/log/r23finish" 2>&1; rc=$?
ok "new bot request: fresh reply is posted, not ignored" "[ $rc = 0 ] && [ \$(grep -c '^gh pr comment ' '$STUB_LOG') = 1 ] && ! grep -q 'IGNORED' '$T/log/r23finish'"
ok "new bot request: records reviewPostedHead for the current head" "[ \"\$(field ENG-23 reviewPostedHead)\" = aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa ]"
ok "new bot request: records botReplyAt" "[ -n \"\$(field ENG-23 botReplyAt)\" ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
