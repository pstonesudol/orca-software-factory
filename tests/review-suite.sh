#!/bin/bash
# tests/review-suite.sh [REPO_DIR]
# Stub test for bin/review-stage.sh and bin/recover.sh on the bot review route.
# Uses a fake HOME, a local bare remote and stub gh and orca that record every call.
# Real tools and network untouched.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-review-suite.XXXXXX") || exit 2
. "$(dirname "$0")/portable.sh" || exit 2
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
  *"--json isDraft"*)
    [ "${STUB_IS_DRAFT_FAIL:-0}" = 1 ] && { echo "gh: simulated draft status read failure" >&2; exit 1; }
    printf '{"isDraft":%s}\n' "${STUB_IS_DRAFT:-false}"; exit 0;;
  "pr view"*) echo '{"headSha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}'; exit 0;;
  "pr diff"*) echo "diff --git a/file b/file"; exit 0;;
esac
exit 0
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear issue") echo '{"result":{"issue":{"identifier":"ENG-1","title":"Recover the claim","state":{"name":"In Progress"},"description":"A worktree must exist before the review worker starts."},"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}';;
  "orchestration send")
    shift 2
    HAS_SUBJECT=0
    while [ $# -gt 0 ]; do
      case "$1" in
        --body-file) [ -n "${2:-}" ] && [ -n "${STUB_BODY:-}" ] && cp "$2" "$STUB_BODY"; shift 2; continue;;
        --subject) [ -n "${2:-}" ] && HAS_SUBJECT=1; shift 2; continue;;
        --to|--chat|--type) shift 2; continue;;
        *) shift; continue;;
      esac
    done
    if [ "$HAS_SUBJECT" != 1 ]; then
      echo '{"ok":false,"error":"missing required flag: --subject"}'
      exit 1
    fi
    if [ -n "${REVIEW_SEND_FAIL:-}" ]; then
      echo '{"ok":false,"error":"stub send failure"}'
      exit 0
    fi
    if [ -n "${REVIEW_RACE_KEY:-}" ]; then
      "$HOME/.orca/software-factory/bin/review-stage.sh" check "$REVIEW_RACE_KEY" > "$STUB_LOG.check" 2>&1
    fi
    if [ -n "${REVIEW_SEND_NO_CHATID:-}" ]; then
      echo '{"ok":true,"result":{"messageId":"msg-1"}}'
    else
      echo '{"ok":true,"result":{"messageId":"msg-1","chatId":"chat-1"}}'
    fi;;
  "bot chats")
    if [ -n "${REVIEW_CHATS_FAIL:-}" ]; then
      echo '{"ok":false,"error":"stub chats failure"}'
      exit 0
    fi
    if [ -n "${REVIEW_CHATS_JSON:-}" ] && [ -f "${REVIEW_CHATS_JSON:-}" ]; then
      cat "$REVIEW_CHATS_JSON"
    else
      echo '{"ok":true,"result":{"chats":[]}}'
    fi;;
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
  "orchestration worker-list")
    if [ -n "${STUB_WORKER_LIST:-}" ]; then printf '%s\n' "$STUB_WORKER_LIST"; exit 0; fi
    printf '{"ok":true,"result":{"workers":[],"scope":{"source":"all"},"nextCursor":null}}\n';;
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
"$SFT/bin/claimctl.sh" set-field ENG-2 botSentAt "$(utc_ago 11 M)"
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
"$SFT/bin/claimctl.sh" set-field ENG-3 botSentAt "$(utc_ago 11 M)"
"$SFT/bin/claimctl.sh" set-field ENG-3 botReplyAt "$(date -u +%FT%TZ)"
: > "$STUB_LOG"
"$SFT/bin/recover.sh" > "$T/log/r3" 2>&1; rc=$?
ok "replied but not continued: recover exits 0" "[ $rc = 0 ]"
ok "replied but not continued: relaunches the worker once" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ]"
ok "replied but not continued: increments attempts by one" "[ \"\$(field ENG-3 attempts)\" = 1 ]"

# 4. Second request after an earlier reply.
fresh_claim ENG-4
"$SFT/bin/claimctl.sh" set-field ENG-4 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-4 botSentAt "$(utc_ago 20 M)"
"$SFT/bin/claimctl.sh" set-field ENG-4 botReplyAt "$(utc_ago 18 M)"
"$SFT/bin/claimctl.sh" set-field ENG-4 botVerdict APPROVED
"$SFT/bin/claimctl.sh" set-field ENG-4 botModel stub/old-model
"$SFT/bin/claimctl.sh" set-field ENG-4 reviewApproved true
: > "$STUB_LOG"
"$SFT/bin/review-stage.sh" start ENG-4 12 > "$T/log/r4" 2>&1; rc=$?
ok "second request: start exits 0" "[ $rc = 0 ]"
ok "second request: clears botReplyAt" "[ -z \"\$(field ENG-4 botReplyAt)\" ]"
ok "second request: clears botVerdict" "[ -z \"\$(field ENG-4 botVerdict)\" ]"
ok "second request: clears botModel" "[ -z \"\$(field ENG-4 botModel)\" ]"
ok "second request: clears the earlier review approval" "jq -e '.reviewApproved==false' '$SFT/state/claims/test-app/ENG-4/state.json' >/dev/null"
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

# 4b. DEV-658: a start killed before it recorded its dispatch leaves a live mark, so start stops without touching the claim.
fresh_claim ENG-50
WT50=$(ls -d "$HOME/orca/workspaces/test-app/eng-50-"* | head -1)
"$SFT/bin/claimctl.sh" set-json ENG-50 startInProgress "$(jq -nc --arg w "$WT50" --arg at "2026-12-25T17:00:00Z" --arg by run-ENG-50-1 '{stage:"fix",worktree:$w,at:$at,by:$by}')"
cp "$SFT/state/claims/test-app/ENG-50/state.json" "$T/eng50.before"
: > "$STUB_LOG"
STUB_WORKER_LIST=$(jq -nc --arg w "$WT50" '{ok:true,result:{workers:[{workspace:$w,liveness:"live",dispatchId:"disp-mark-50",terminalState:"active"}],scope:{source:"all"},nextCursor:null}}') \
  "$SFT/bin/review-stage.sh" start ENG-50 12 > "$T/log/r50" 2>&1; rc=$?
ok "a live mark: start exits 7 and does not touch the claim" "[ $rc = 7 ] && cmp -s '$SFT/state/claims/test-app/ENG-50/state.json' '$T/eng50.before'"
ok "a live mark: no review request is sent and the stop is logged" "! grep -q '^orca orchestration send ' '$STUB_LOG' && grep -q 'start in progress (live dispatch disp-mark-50 for stage fix); not touching the claim' '$SFT/logs/factory.jsonl'"

# 5. Late reply after the fallback.
fresh_claim ENG-5
"$SFT/bin/claimctl.sh" set-field ENG-5 reviewRoute worker-fallback
"$SFT/bin/claimctl.sh" set-field ENG-5 botSentAt "$(utc_ago 20 M)"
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
OLD_SENT=$(utc_ago 20 M)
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
"$SFT/bin/claimctl.sh" set-field ENG-8 reviewApproved true
: > "$STUB_LOG"
REVIEW_SEND_FAIL=1 "$SFT/bin/review-stage.sh" start ENG-8 12 > "$T/log/r8" 2>&1; rc=$?
ok "failed send: start exits 1" "[ $rc = 1 ]"
ok "failed send: reports send failed" "grep -q 'send failed' '$T/log/r8'"
ok "failed send: preserves reviewApproved" "[ \"\$(field ENG-8 reviewApproved)\" = true ]"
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
"$SFT/bin/claimctl.sh" set-field ENG-12 botSentAt "$(utc_ago 20 M)"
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
"$SFT/bin/claimctl.sh" set-field ENG-13 botSentAt "$(utc_ago 20 M)"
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
"$SFT/bin/claimctl.sh" set-field ENG-14 botSentAt "$(utc_ago 20 M)"
printf 'REVIEW: CHANGES REQUESTED\nHEAD: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nMODEL: stub/reviewer-model\nFix the bug.\n' > "$T/reply14"
printf 'QA: PASS\nQA evidence\n' > "$T/qa14"
: > "$STUB_LOG"
"$SFT/bin/review-stage.sh" finish ENG-14 12 "$T/reply14" "$T/qa14" stub/qa-model > "$T/log/r14" 2>&1; rc=$?
ok "late changes requested while worker runs: finish exits 3" "[ $rc = 3 ]"
ok "late changes requested while worker runs: posts exactly one PR comment" "[ \$(grep -c '^gh pr comment ' '$STUB_LOG') = 1 ]"
ok "late changes requested while worker runs: stops the fallback worker" "grep -q '^orca orchestration worker-stop --dispatch disp-1 ' '$STUB_LOG'"
ok "late changes requested while worker runs: records botVerdict CHANGES_REQUESTED" "[ \"\$(field ENG-14 botVerdict)\" = CHANGES_REQUESTED ]"
ok "late changes requested while worker runs: sets reviewRoute back to bot" "[ \"\$(field ENG-14 reviewRoute)\" = bot ]"
ok "late changes requested while worker runs: records no approval" "jq -e '.reviewApproved==false' '$SFT/state/claims/test-app/ENG-14/state.json' >/dev/null"

# 15. The bot reply timeout is read from stageRouting.botReplyTimeoutMinutes and validated.
fresh_claim ENG-15
"$SFT/bin/claimctl.sh" set-field ENG-15 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-15 botSentAt "$(utc_ago 11 M)"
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
ok "timeout setting: recover reports bot review running 11 of 20 minutes" "grep -qF 'bot review running (11 of 20 minutes) [repo=acme/test-app]' '$T/log/r15rec'"
ok "timeout setting: recover keeps the bot route within the window" "[ \"\$(field ENG-15 reviewRoute)\" = bot ]"
"$SFT/bin/claimctl.sh" set-field ENG-15 botSentAt "$(utc_ago 21 M)"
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
"$SFT/bin/claimctl.sh" set-field ENG-16 botSentAt "$(utc_ago 20 M)"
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
"$SFT/bin/claimctl.sh" set-field ENG-17 botSentAt "$(utc_ago 20 M)"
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
"$SFT/bin/claimctl.sh" set-field ENG-18 botSentAt "$(utc_ago 20 M)"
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
  "$SFT/bin/claimctl.sh" set-field "ENG-$n" botSentAt "$(utc_ago 20 M)"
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
"$SFT/bin/claimctl.sh" set-field ENG-21 botSentAt "$(utc_ago 20 M)"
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
"$SFT/bin/claimctl.sh" set-field ENG-22 botSentAt "$(utc_ago 20 M)"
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

# 24. Mergeability gate: conflict refuses a bot review request and leaves the claim untouched.
fresh_claim ENG-24
BEFORE=$(cat "$SFT/state/claims/test-app/ENG-24/state.json")
: > "$STUB_LOG"; rm -f "$STUB_MERGE_COUNTER"
rc=0; GH_TRY_FAST=1 STUB_MERGE_STATE=conflict "$SFT/bin/review-stage.sh" start ENG-24 42 > "$T/log/r24" 2>&1 || rc=$?
ok "mergeability conflict: start exits 2" "[ $rc = 2 ]"
ok "mergeability conflict: message names the conflict step" "grep -q '^refusing to request a review for ENG-24: PR 42 conflicts with main (state: conflict). No review was requested.' '$T/log/r24' && grep -q 'Run the conflict step first (bin/run.sh ENG-24 fix <model>, the pr-maintenance stage)' '$T/log/r24' && grep -q 'bin/review-stage.sh start ENG-24 42 again' '$T/log/r24'"
ok "mergeability conflict: sends no review request" "! grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "mergeability conflict: leaves the claim untouched" "[ \"\$(cat '$SFT/state/claims/test-app/ENG-24/state.json')\" = '$BEFORE' ]"
ok "mergeability conflict: records no reviewRoute or botSentAt" "[ -z \"\$(field ENG-24 reviewRoute)\" ] && [ -z \"\$(field ENG-24 botSentAt)\" ]"
ok "mergeability conflict: releases the claim lock" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-24' ]"
ok "mergeability conflict: no ancestry read is needed" "! grep -q 'repos/acme/test-app/branches' '$STUB_LOG' && ! grep -q 'repos/acme/test-app/compare' '$STUB_LOG'"

# 25. Mergeability gate: behind proceeds with the bot review request and records it.
fresh_claim ENG-25
: > "$STUB_LOG"; rm -f "$STUB_MERGE_COUNTER"; : > "$SFT/logs/factory.jsonl"
rc=0; GH_TRY_FAST=1 STUB_MERGE_STATE=behind "$SFT/bin/review-stage.sh" start ENG-25 42 > "$T/log/r25" 2>&1 || rc=$?
ok "mergeability behind: start exits 0" "[ $rc = 0 ]"
ok "mergeability behind: message says it merges cleanly and requests the review anyway" "grep -q '^PR 42 is behind main (state: behind) but merges cleanly; requesting the review anyway.$' '$T/log/r25' && ! grep -q 'refusing' '$T/log/r25'"
ok "mergeability behind: sends the review request" "grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "mergeability behind: records the bot route and review fields" "[ \"\$(field ENG-25 reviewRoute)\" = bot ] && [ -n \"\$(field ENG-25 botSentAt)\" ] && [ \"\$(field ENG-25 botMsgId)\" = msg-1 ] && [ \"\$(field ENG-25 botChatId)\" = chat-1 ] && [ \"\$(field ENG-25 botHead)\" = aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa ]"
ok "mergeability behind: logs one mergeability line naming behind" "[ \$(grep -c '\"stage\":\"mergeability\"' '$SFT/logs/factory.jsonl') = 1 ] && grep -q 'behind the base but merges cleanly; proceeding to request a review' '$SFT/logs/factory.jsonl'"
ok "mergeability behind: releases the claim lock" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-25' ]"
ok "mergeability behind: no ancestry read is needed" "! grep -q 'repos/acme/test-app/branches' '$STUB_LOG' && ! grep -q 'repos/acme/test-app/compare' '$STUB_LOG'"

# 41. GitHub reported behind with a failing ancestry read still proceeds: behind is never downgraded to unknown.
fresh_claim ENG-41
: > "$STUB_LOG"; rm -f "$STUB_MERGE_COUNTER"
rc=0; GH_TRY_FAST=1 STUB_MERGE_STATE=behind STUB_BRANCH_TIP_FAIL=1 STUB_MERGE_BASE_FAIL=1 "$SFT/bin/review-stage.sh" start ENG-41 42 > "$T/log/r41" 2>&1 || rc=$?
ok "github reported behind with failing ancestry read: start exits 0" "[ $rc = 0 ]"
ok "github reported behind with failing ancestry read: message says merges cleanly and not unknown" "grep -q '^PR 42 is behind main (state: behind) but merges cleanly; requesting the review anyway.$' '$T/log/r41' && ! grep -q 'state: unknown' '$T/log/r41'"
ok "github reported behind with failing ancestry read: no ancestry read is needed" "! grep -q 'repos/acme/test-app/branches' '$STUB_LOG' && ! grep -q 'repos/acme/test-app/compare' '$STUB_LOG'"
ok "github reported behind with failing ancestry read: sends the review request" "grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "github reported behind with failing ancestry read: records the bot route" "[ \"\$(field ENG-41 reviewRoute)\" = bot ]"
ok "github reported behind with failing ancestry read: releases the claim lock" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-41' ]"

# 26. Mergeability gate: clean proceeds and sends the request.
fresh_claim ENG-26
: > "$STUB_LOG"; rm -f "$STUB_MERGE_COUNTER"
rc=0; GH_TRY_FAST=1 STUB_MERGE_STATE=clean "$SFT/bin/review-stage.sh" start ENG-26 42 > "$T/log/r26" 2>&1 || rc=$?
ok "mergeability clean: start exits 0" "[ $rc = 0 ]"
ok "mergeability clean: request is sent" "grep -q '^orca orchestration send ' '$STUB_LOG' && grep -q '^sent msg-1 chat chat-1' '$T/log/r26'"
ok "mergeability clean: records the bot route" "[ \"\$(field ENG-26 reviewRoute)\" = bot ]"
ok "mergeability clean: ancestry is confirmed against the base branch tip" "grep -q 'repos/acme/test-app/branches/main --jq .commit.sha' '$STUB_LOG' && grep -q 'repos/acme/test-app/compare/basetip000...aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --jq .merge_base_commit.sha' '$STUB_LOG'"

# 27. Mergeability gate: unknown forever retries briefly, then proceeds and logs the unknown state.
fresh_claim ENG-27
: > "$STUB_LOG"; rm -f "$STUB_MERGE_COUNTER"; : > "$SFT/logs/factory.jsonl"
rc=0; GH_TRY_FAST=1 STUB_MERGE_STATE=unknown "$SFT/bin/review-stage.sh" start ENG-27 42 > "$T/log/r27" 2>&1 || rc=$?
ok "mergeability unknown: start exits 0" "[ $rc = 0 ]"
ok "mergeability unknown: retries the read more than once" "[ \$(cat '$STUB_MERGE_COUNTER') -gt 1 ]"
ok "mergeability unknown: request is sent" "grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "mergeability unknown: prints the unknown line" "grep -q 'mergeability of PR 42 could not be read after 3 reads (state: unknown); requesting the review anyway' '$T/log/r27'"
ok "mergeability unknown: logs the unknown state" "grep -q '\"stage\":\"mergeability\"' '$SFT/logs/factory.jsonl' && grep -q 'mergeability unknown' '$SFT/logs/factory.jsonl'"

# 28. Mergeability gate: unknown then clean proceeds without refusing.
fresh_claim ENG-28
: > "$STUB_LOG"; rm -f "$STUB_MERGE_COUNTER"
rc=0; GH_TRY_FAST=1 STUB_MERGE_SEQ=$'unknown\nclean' "$SFT/bin/review-stage.sh" start ENG-28 42 > "$T/log/r28" 2>&1 || rc=$?
ok "mergeability unknown then clean: start exits 0" "[ $rc = 0 ]"
ok "mergeability unknown then clean: reads twice before proceeding" "[ \$(cat '$STUB_MERGE_COUNTER') = 2 ]"
ok "mergeability unknown then clean: request is sent and nothing is refused" "grep -q '^orca orchestration send ' '$STUB_LOG' && ! grep -q 'refusing' '$T/log/r28'"

# 29. GitHub ancestry check: forge reports clean but the base tip is not contained in the head, so start proceeds as behind.
fresh_claim ENG-29
: > "$STUB_LOG"; rm -f "$STUB_MERGE_COUNTER"
rc=0; GH_TRY_FAST=1 STUB_MERGE_STATE=clean STUB_BRANCH_TIP_SHA=newhead STUB_MERGE_BASE_SHA=oldbase "$SFT/bin/review-stage.sh" start ENG-29 42 > "$T/log/r29" 2>&1 || rc=$?
ok "github ancestry behind: start exits 0" "[ $rc = 0 ]"
ok "github ancestry behind: message says it merges cleanly and requests the review anyway" "grep -q '^PR 42 is behind main (state: behind) but merges cleanly; requesting the review anyway.$' '$T/log/r29' && ! grep -q 'refusing' '$T/log/r29'"
ok "github ancestry behind: reads the base tip and compares it with the head" "grep -q 'repos/acme/test-app/branches/main --jq .commit.sha' '$STUB_LOG' && grep -q 'repos/acme/test-app/compare/newhead...aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --jq .merge_base_commit.sha' '$STUB_LOG'"
ok "github ancestry behind: sends the review request" "grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "github ancestry behind: records the bot route" "[ \"\$(field ENG-29 reviewRoute)\" = bot ]"
ok "github ancestry behind: releases the claim lock" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-29' ]"

# 30. GitHub conflict keeps priority over the ancestry check: no branch tip or compare read is needed.
fresh_claim ENG-30
BEFORE=$(cat "$SFT/state/claims/test-app/ENG-30/state.json")
: > "$STUB_LOG"; rm -f "$STUB_MERGE_COUNTER"
rc=0; GH_TRY_FAST=1 STUB_MERGE_STATE=conflict STUB_BRANCH_TIP_SHA=newhead STUB_MERGE_BASE_SHA=oldbase "$SFT/bin/review-stage.sh" start ENG-30 42 > "$T/log/r30" 2>&1 || rc=$?
ok "github conflict priority: start exits 2" "[ $rc = 2 ]"
ok "github conflict priority: message has the prefix and names the conflict step, not behind" "grep -q '^refusing to request a review for ENG-30: PR 42 conflicts with main (state: conflict). No review was requested.' '$T/log/r30' && ! grep -q 'is behind main' '$T/log/r30'"
ok "github conflict priority: no ancestry read is needed" "! grep -q 'repos/acme/test-app/branches' '$STUB_LOG' && ! grep -q 'repos/acme/test-app/compare' '$STUB_LOG'"
ok "github conflict priority: sends no review request" "! grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "github conflict priority: leaves the claim untouched" "[ \"\$(cat '$SFT/state/claims/test-app/ENG-30/state.json')\" = '$BEFORE' ]"

# 31. GitHub ancestry check unreadable (base branch tip): retries briefly, logs unknown and proceeds.
fresh_claim ENG-31
: > "$STUB_LOG"; rm -f "$STUB_MERGE_COUNTER"; : > "$SFT/logs/factory.jsonl"
rc=0; GH_TRY_FAST=1 STUB_MERGE_STATE=clean STUB_BRANCH_TIP_FAIL=1 "$SFT/bin/review-stage.sh" start ENG-31 42 > "$T/log/r31" 2>&1 || rc=$?
ok "github ancestry unknown tip: start exits 0" "[ $rc = 0 ]"
ok "github ancestry unknown tip: the base branch tip read retried three times" "[ \$(grep -c 'repos/acme/test-app/branches/main' '$STUB_LOG') = 3 ]"
ok "github ancestry unknown tip: prints the unknown line" "grep -q 'mergeability of PR 42 could not be read after 3 reads (state: unknown); requesting the review anyway' '$T/log/r31'"
ok "github ancestry unknown tip: the request is sent anyway" "grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "github ancestry unknown tip: logs the unknown state" "grep -q '\"stage\":\"mergeability\"' '$SFT/logs/factory.jsonl' && grep -q 'mergeability unknown; proceeding to request a review' '$SFT/logs/factory.jsonl'"
ok "github ancestry unknown tip: records the bot route" "[ \"\$(field ENG-31 reviewRoute)\" = bot ]"

# 32. GitHub ancestry check unreadable (merge base): retries briefly, logs unknown and proceeds.
fresh_claim ENG-32
: > "$STUB_LOG"; rm -f "$STUB_MERGE_COUNTER"; : > "$SFT/logs/factory.jsonl"
rc=0; GH_TRY_FAST=1 STUB_MERGE_STATE=clean STUB_MERGE_BASE_FAIL=1 "$SFT/bin/review-stage.sh" start ENG-32 42 > "$T/log/r32" 2>&1 || rc=$?
ok "github ancestry unknown merge base: start exits 0" "[ $rc = 0 ]"
ok "github ancestry unknown merge base: the compare read retried three times" "[ \$(grep -c 'repos/acme/test-app/compare/basetip000' '$STUB_LOG') = 3 ]"
ok "github ancestry unknown merge base: prints the unknown line" "grep -q 'mergeability of PR 42 could not be read after 3 reads (state: unknown); requesting the review anyway' '$T/log/r32'"
ok "github ancestry unknown merge base: the request is sent anyway" "grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "github ancestry unknown merge base: logs the unknown state" "grep -q '\"stage\":\"mergeability\"' '$SFT/logs/factory.jsonl' && grep -q 'mergeability unknown; proceeding to request a review' '$SFT/logs/factory.jsonl'"

# 33-40. GitHub ancestry check runs for every reported state except conflict and unknown: unstable, blocked,
# draft and not_approved are allowed through with a note when ancestry is behind, and also allowed through when
# ancestry is up to date.
for spec in "33 unstable" "34 blocked" "35 draft" "36 not_approved" "37 unstable" "38 blocked" "39 draft" "40 not_approved"; do
  set -- $spec; key="ENG-$1"; state=$2
  fresh_claim "$key"
  : > "$STUB_LOG"; rm -f "$STUB_MERGE_COUNTER"
  case "$key" in
    ENG-33|ENG-34|ENG-35|ENG-36)
      rc=0; GH_TRY_FAST=1 STUB_MERGE_STATE="$state" STUB_BRANCH_TIP_SHA=newhead STUB_MERGE_BASE_SHA=oldbase "$SFT/bin/review-stage.sh" start "$key" 42 > "$T/log/r$1" 2>&1 || rc=$?
      ok "github $state behind: start exits 0" "[ $rc = 0 ]"
      ok "github $state behind: message says it merges cleanly and requests the review anyway" "grep -q '^PR 42 is behind main (state: behind) but merges cleanly; requesting the review anyway.$' '$T/log/r$1' && ! grep -q 'refusing' '$T/log/r$1'"
      ok "github $state behind: reads the base tip and compares it with the head" "grep -q 'repos/acme/test-app/branches/main --jq .commit.sha' '$STUB_LOG' && grep -q 'repos/acme/test-app/compare/newhead...aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --jq .merge_base_commit.sha' '$STUB_LOG'"
      ok "github $state behind: sends the review request" "grep -q '^orca orchestration send ' '$STUB_LOG'"
      ok "github $state behind: records the bot route" "[ \"\$(field $key reviewRoute)\" = bot ]"
      ok "github $state behind: releases the claim lock" "[ ! -d '$SFT/state/locks/claim-test-app-$key' ]";;
    *)
      rc=0; GH_TRY_FAST=1 STUB_MERGE_STATE="$state" STUB_BRANCH_TIP_SHA=basetip000 STUB_MERGE_BASE_SHA=basetip000 "$SFT/bin/review-stage.sh" start "$key" 42 > "$T/log/r$1" 2>&1 || rc=$?
      ok "github $state up to date: start exits 0" "[ $rc = 0 ]"
      ok "github $state up to date: ancestry is checked" "grep -q 'repos/acme/test-app/branches/main --jq .commit.sha' '$STUB_LOG' && grep -q 'repos/acme/test-app/compare/basetip000...aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa --jq .merge_base_commit.sha' '$STUB_LOG'"
      ok "github $state up to date: request is sent" "grep -q '^orca orchestration send ' '$STUB_LOG' && ! grep -q 'refusing' '$T/log/r$1'"
      ok "github $state up to date: records the bot route" "[ \"\$(field $key reviewRoute)\" = bot ]";;
  esac
done

echo "--- DEV-582: finish accepts bare Claude 5.6 model names for claude/ policy ids"
jq '.models["code-reviewer"]=["claude/claude-sonnet-5-6","claude/claude-opus-5-6"]' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
for spec in "50 claude-sonnet-5-6 claude/claude-sonnet-5-6" "51 claude-opus-5-6 claude/claude-opus-5-6"; do
  set -- $spec; n=$1; bare=$2; canon=$3
  fresh_claim "ENG-$n"
  "$SFT/bin/claimctl.sh" set-field "ENG-$n" reviewRoute bot
  printf 'REVIEW: APPROVED\nHEAD: aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\nMODEL: %s\nNo findings.\n' "$bare" > "$T/reply$n"
  printf 'QA: PASS\nQA evidence\n' > "$T/qa$n"
  : > "$STUB_LOG"
  rc=0; "$SFT/bin/review-stage.sh" finish "ENG-$n" 12 "$T/reply$n" "$T/qa$n" stub/qa-model > "$T/log/r$n" 2>&1 || rc=$?
  ok "claude finish $bare: exits 0 and posts one comment" "[ $rc = 0 ] && [ \$(grep -c '^gh pr comment ' '$STUB_LOG') = 1 ]"
  ok "claude finish $bare: records the canonical policy id $canon" "[ \"\$(field ENG-$n botModel)\" = '$canon' ] && [ \"\$(field ENG-$n botVerdict)\" = APPROVED ]"
done

echo "--- DEV-673: bot route request, file checklist and send-back"
jq '.models["code-reviewer"]=["stub/reviewer-model","stub/other-model"]' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
prep_bot_repo() { # KEY -> prints worktree path with script.sh and notes.txt committed on top of origin/main
  local k=$1 w
  w="$HOME/orca/workspaces/test-app/$(echo "$k" | tr A-Z a-z)-wt"
  rm -rf "$w"
  git clone -q "$T/origin.git" "$w"
  git -C "$w" config user.email factory@example.com
  git -C "$w" config user.name "Software Factory"
  printf '#!/bin/bash\necho one\n' > "$w/script.sh"
  printf 'note\n' > "$w/notes.txt"
  git -C "$w" add script.sh notes.txt
  git -C "$w" commit -q -m "add script and note"
  printf '%s\n' "$w"
}

fresh_claim ENG-60
W60=$(prep_bot_repo ENG-60); H60=$(git -C "$W60" rev-parse HEAD)
: > "$STUB_LOG"; rm -f "$STUB_BODY"
rc=0; STUB_PR_HEAD="$H60" "$SFT/bin/review-stage.sh" start ENG-60 12 > "$T/log/r60" 2>&1 || rc=$?
ok "DEV-673 start: exits 0 and sends the request" "[ $rc = 0 ] && grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "DEV-673 request body: shows the FILE reply shapes" "grep -qx 'FILE <path>: reviewed' '$STUB_BODY' && grep -qx 'FILE <path>: skipped - <reason>' '$STUB_BODY'"
ok "DEV-673 request body: lists one checklist line per changed file" "grep -qxF -- '- script.sh' '$STUB_BODY' && grep -qxF -- '- notes.txt' '$STUB_BODY'"
ok "DEV-673 request body: shell-only diff gets the shell rules and no other language rules" "grep -q '^### Shell review rules$' '$STUB_BODY' && ! grep -q '^### Python review rules$' '$STUB_BODY' && ! grep -q '^### TypeScript and JavaScript review rules$' '$STUB_BODY'"

fresh_claim ENG-61
W61=$(prep_bot_repo ENG-61); H61=$(git -C "$W61" rev-parse HEAD)
"$SFT/bin/claimctl.sh" set-field ENG-61 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-61 botChatId chat-1
"$SFT/bin/claimctl.sh" set-field ENG-61 botSentAt "$(date -u +%FT%TZ)"
"$SFT/bin/review-rules.sh" list ENG-61 "$H61" >/dev/null
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE script.sh: reviewed\nFILE notes.txt: reviewed\nNo findings.\n' "$H61" > "$T/reply61"
printf 'QA: PASS\nQA evidence\n' > "$T/qa61"
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD="$H61" "$SFT/bin/review-stage.sh" finish ENG-61 12 "$T/reply61" "$T/qa61" stub/qa-model > "$T/log/r61" 2>&1 || rc=$?
BODY61="$SFT/tmp/review-comment-ENG-61-12.md"
ok "DEV-673 complete reply: finishes 0, posts one comment and sends no follow-up" "[ $rc = 0 ] && [ \$(grep -c '^gh pr comment ' '$STUB_LOG') = 1 ] && ! grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "DEV-673 complete reply: comment holds the summary line and no FILE lines" "grep -q '^Files: 2 of 2 accounted for, 0 skipped.$' '$BODY61' && ! grep -q '^FILE ' '$BODY61'"
ok "DEV-673 complete reply: records no file checklist send-back markers" "[ -z \"\$(field ENG-61 fileCheckSentBotHead)\" ] && [ -z \"\$(field ENG-61 fileCheckSentWorkerHead)\" ]"

fresh_claim ENG-62
W62=$(prep_bot_repo ENG-62); H62=$(git -C "$W62" rev-parse HEAD)
"$SFT/bin/claimctl.sh" set-field ENG-62 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-62 botChatId chat-1
"$SFT/bin/claimctl.sh" set-field ENG-62 botSentAt "2026-12-14T09:00:00Z"
jq '.reviewRounds={"pr":12,"stop":false,"ownerQuestionAt":null,"findings":[],"rounds":[]}' "$SFT/state/claims/test-app/ENG-62/state.json" > "$T/eng62.tmp" && mv "$T/eng62.tmp" "$SFT/state/claims/test-app/ENG-62/state.json"
"$SFT/bin/review-rules.sh" list ENG-62 "$H62" >/dev/null
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE script.sh: reviewed\nNo findings.\n' "$H62" > "$T/reply62"
: > "$STUB_LOG"; rm -f "$T/sendback62"
rc=0; STUB_PR_HEAD="$H62" STUB_BODY="$T/sendback62" "$SFT/bin/review-stage.sh" finish ENG-62 12 "$T/reply62" "$T/qa61" stub/qa-model > "$T/log/r62a" 2>&1 || rc=$?
ok "DEV-673 first incomplete reply: exits 7 and prints RESENT" "[ $rc = 7 ] && grep -q '^RESENT:' '$T/log/r62a'"
ok "DEV-673 first incomplete reply: posts no comment" "! grep -q '^gh pr comment ' '$STUB_LOG'"
ok "DEV-673 first incomplete reply: sends one follow-up to the same bot chat with a subject" "[ \$(grep -c '^orca orchestration send --to bot:' '$STUB_LOG') = 1 ] && grep -q -- '^orca orchestration send --to bot:.* --chat chat-1 --type question --subject .* --body-file ' '$STUB_LOG'"
ok "DEV-673 first incomplete reply: subject names the key, PR, head and the reason" "grep -qF -- '--subject Code review for ENG-62 PR 12 head ${H62:0:7}: file checklist incomplete --body-file' '$STUB_LOG'"
ok "DEV-673 first incomplete reply: follow-up body explains what is missing and what to do" "grep -qF \"The reply for head \$H62 does not account for every changed file.\" '$T/sendback62' && grep -qx 'No FILE line:' '$T/sendback62' && grep -qx 'FILE <path>: reviewed' '$T/sendback62' && grep -qx 'FILE <path>: skipped - <reason>' '$T/sendback62' && grep -qx 'Write only the path in the FILE line, without the note in brackets.' '$T/sendback62' && grep -q 'Send the complete review again' '$T/sendback62' && grep -q 'Read the missing files before marking them reviewed.' '$T/sendback62'"
ok "DEV-673 first incomplete reply: follow-up body names the missing path" "grep -qxF 'notes.txt' '$T/sendback62'"
ok "DEV-673 first incomplete reply: records fileCheckSentBotHead only" "[ \"\$(field ENG-62 fileCheckSentBotHead)\" = '$H62' ] && [ -z \"\$(field ENG-62 fileCheckSentWorkerHead)\" ]"
ok "DEV-673 first incomplete reply: prints the next step to replace the one-off check" "grep -q '^Next step: replace the one-off check with a new one that runs bin/review-stage.sh check ENG-62 in 10 minutes from now$' '$T/log/r62a'"
ok "DEV-673 first incomplete reply: refreshes botSentAt" "[ \"\$(field ENG-62 botSentAt)\" != '2026-12-14T09:00:00Z' ]"
ok "DEV-673 first incomplete reply: records no review round and leaves stop false" "jq -e '.reviewRounds.stop==false and (.reviewRounds.rounds|length)==0' '$SFT/state/claims/test-app/ENG-62/state.json' >/dev/null"
ok "DEV-673 first incomplete reply: logs the send-back" "grep -q 'missing FILE lines sent back' '$SFT/logs/factory.jsonl'"
printf 'REVIEW: CHANGES REQUESTED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE script.sh: reviewed\nFINDING 1 [blocking]: Missing note check\n' "$H62" > "$T/reply62b"
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD="$H62" "$SFT/bin/review-stage.sh" finish ENG-62 12 "$T/reply62b" "$T/qa61" stub/qa-model > "$T/log/r62b" 2>&1 || rc=$?
BODY62="$SFT/tmp/review-comment-ENG-62-12.md"
ok "DEV-673 second incomplete reply: posts and exits 3 as the verdict says" "[ $rc = 3 ] && [ \$(grep -c '^gh pr comment ' '$STUB_LOG') = 1 ] && ! grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "DEV-673 second incomplete reply: summary names the missing file and not the full list" "grep -q '^Files: 1 of 2 accounted for, 0 skipped, 1 not accounted for: notes.txt.$' '$BODY62' && ! grep -q '^FILE ' '$BODY62'"
ok "DEV-673 second incomplete reply: records one round with the verdict as today" "jq -e '(.reviewRounds.rounds|length)==1 and .reviewRounds.rounds[0].verdict==\"CHANGES_REQUESTED\" and .reviewRounds.rounds[0].count==1' '$SFT/state/claims/test-app/ENG-62/state.json' >/dev/null"

fresh_claim ENG-63
W63=$(prep_bot_repo ENG-63); H63=$(git -C "$W63" rev-parse HEAD)
"$SFT/bin/claimctl.sh" set-field ENG-63 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-63 botChatId chat-1
"$SFT/bin/claimctl.sh" set-field ENG-63 botSentAt "$(date -u +%FT%TZ)"
"$SFT/bin/review-rules.sh" list ENG-63 "$H63" >/dev/null
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE script.sh: skipped - \nFILE ghost.sh: reviewed\nNo findings.\n' "$H63" > "$T/reply63"
: > "$STUB_LOG"; rm -f "$SFT/tmp/review-filecheck-ENG-63-12.md"
rc=0; STUB_PR_HEAD="$H63" "$SFT/bin/review-stage.sh" finish ENG-63 12 "$T/reply63" "$T/qa61" stub/qa-model > "$T/log/r63a" 2>&1 || rc=$?
ok "DEV-673 no-reason and extra reply: first reply exits 7 and posts nothing" "[ $rc = 7 ] && ! grep -q '^gh pr comment ' '$STUB_LOG'"
ok "DEV-673 no-reason and extra reply: follow-up body names missing, no-reason and extra paths" "grep -qxF 'notes.txt' '$SFT/tmp/review-filecheck-ENG-63-12.md' && grep -qxF 'script.sh' '$SFT/tmp/review-filecheck-ENG-63-12.md' && grep -qxF 'ghost.sh' '$SFT/tmp/review-filecheck-ENG-63-12.md'"
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD="$H63" "$SFT/bin/review-stage.sh" finish ENG-63 12 "$T/reply63" "$T/qa61" stub/qa-model > "$T/log/r63b" 2>&1 || rc=$?
BODY63="$SFT/tmp/review-comment-ENG-63-12.md"
ok "DEV-673 no-reason and extra reply: second reply posts and names the bad paths" "[ $rc = 0 ] && [ \$(grep -c '^gh pr comment ' '$STUB_LOG') = 1 ] && grep -q '^Files: 0 of 2 accounted for, 0 skipped, 2 not accounted for: notes.txt, script.sh, 1 not in the diff: ghost.sh.$' '$BODY63'"

fresh_claim ENG-65
W65=$(prep_bot_repo ENG-65); H65=$(git -C "$W65" rev-parse HEAD)
"$SFT/bin/claimctl.sh" set-field ENG-65 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-65 botChatId chat-1
"$SFT/bin/claimctl.sh" set-field ENG-65 botSentAt "$(date -u +%FT%TZ)"
"$SFT/bin/review-rules.sh" list ENG-65 "$H65" >/dev/null
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE script.sh: reviewed\nNo findings.\n' "$H65" > "$T/reply65"
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD="$H65" REVIEW_SEND_FAIL=1 "$SFT/bin/review-stage.sh" finish ENG-65 12 "$T/reply65" "$T/qa61" stub/qa-model > "$T/log/r65" 2>&1 || rc=$?
BODY65="$SFT/tmp/review-comment-ENG-65-12.md"
ok "DEV-673 failed send-back: posts the first reply at once and exits 0" "[ $rc = 0 ] && [ \$(grep -c '^gh pr comment ' '$STUB_LOG') = 1 ]"
ok "DEV-673 failed send-back: summary names the missing file" "grep -q '^Files: 1 of 2 accounted for, 0 skipped, 1 not accounted for: notes.txt.$' '$BODY65'"
ok "DEV-673 failed send-back: does not record fileCheckSentBotHead and records the reply" "[ -z \"\$(field ENG-65 fileCheckSentBotHead)\" ] && [ -n \"\$(field ENG-65 botReplyAt)\" ] && [ \"\$(field ENG-65 reviewPostedHead)\" = '$H65' ]"
ok "DEV-673 failed send-back: logs the failed follow-up send" "grep -q 'file checklist follow-up FAILED to send' '$SFT/logs/factory.jsonl'"

fresh_claim ENG-66
W66=$(prep_bot_repo ENG-66); H66=$(git -C "$W66" rev-parse HEAD)
: > "$STUB_LOG"; rm -f "$STUB_BODY"
rc=0; STUB_PR_HEAD="$H66" REVIEW_SEND_NO_CHATID=1 "$SFT/bin/review-stage.sh" start ENG-66 12 > "$T/log/r66" 2>&1 || rc=$?
ok "DEV-673 send response with no chat id: start still exits 0" "[ $rc = 0 ]"
ok "DEV-673 send response with no chat id: does not store the sentinel unknown as botChatId" "[ -z \"\$(field ENG-66 botChatId)\" ]"
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE script.sh: reviewed\nNo findings.\n' "$H66" > "$T/reply66"
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD="$H66" "$SFT/bin/review-stage.sh" finish ENG-66 12 "$T/reply66" "$T/qa61" stub/qa-model > "$T/log/r66b" 2>&1 || rc=$?
ok "DEV-673 reply after a missing chat id: send-back falls back to a new chat and exits 7" "[ $rc = 7 ] && grep -q -- '--chat new --type question' '$STUB_LOG' && ! grep -q -- '--chat unknown' '$STUB_LOG'"

echo "--- DEV-673: the send-back looks the bot chat up when the stored chat id is missing"
chats_json() { # writes $1 as a chats JSON file: each following arg is ID|TITLE|LASTACTIVITY|CLOSED
  local out=$1; shift
  {
    printf '{"ok":true,"result":{"chats":['
    local first=1 row id title ts closed
    for row in "$@"; do
      IFS='|' read -r id title ts closed <<< "$row"
      [ "$first" = 1 ] || printf ','
      first=0
      jq -nc --arg id "$id" --arg title "$title" --argjson ts "$ts" --argjson closed "$closed" '{id:$id,title:$title,lastActivityAt:$ts,closed:$closed}'
    done
    printf ']}}'
  } > "$out"
}
clear_chat_id() { jq 'del(.botChatId)' "$SFT/state/claims/test-app/$1/state.json" > "$T/clear-$1.tmp" && mv "$T/clear-$1.tmp" "$SFT/state/claims/test-app/$1/state.json"; }

fresh_claim ENG-67
W67=$(prep_bot_repo ENG-67); H67=$(git -C "$W67" rev-parse HEAD)
"$SFT/bin/claimctl.sh" set-field ENG-67 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-67 botSentAt "$(date -u +%FT%TZ)"
clear_chat_id ENG-67
"$SFT/bin/review-rules.sh" list ENG-67 "$H67" >/dev/null
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE script.sh: reviewed\nNo findings.\n' "$H67" > "$T/reply67"
chats_json "$T/chats67.json" "c-67|Factory Lead: Code review for ENG-67 PR 12 head ${H67:0:7}|1798239648566|false"
: > "$STUB_LOG"; rm -f "$T/fcbody67"
rc=0; STUB_PR_HEAD="$H67" REVIEW_CHATS_JSON="$T/chats67.json" STUB_BODY="$T/fcbody67" "$SFT/bin/review-stage.sh" finish ENG-67 12 "$T/reply67" "$T/qa61" stub/qa-model > "$T/log/r67" 2>&1 || rc=$?
ok "chat found by title: looks the chat up and sends back to that chat, exits 7" "[ $rc = 7 ] && grep -q -- '^orca bot chats --bot ' '$STUB_LOG' && grep -q -- '--chat c-67 --type question' '$STUB_LOG'"
ok "chat found by title: a chat that already saw the request gets only the follow-up, not the full request again" "[ -s '$T/fcbody67' ] && ! grep -q 'Code review request from Factory Lead' '$T/fcbody67'"

fresh_claim ENG-68
W68=$(prep_bot_repo ENG-68); H68=$(git -C "$W68" rev-parse HEAD)
"$SFT/bin/claimctl.sh" set-field ENG-68 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-68 botChatId unknown
"$SFT/bin/claimctl.sh" set-field ENG-68 botSentAt "$(date -u +%FT%TZ)"
"$SFT/bin/review-rules.sh" list ENG-68 "$H68" >/dev/null
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE script.sh: reviewed\nNo findings.\n' "$H68" > "$T/reply68"
chats_json "$T/chats68.json" "c-68|Factory Lead: Code review for ENG-68 PR 12 head ${H68:0:7}|1798239648566|false"
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD="$H68" REVIEW_CHATS_JSON="$T/chats68.json" "$SFT/bin/review-stage.sh" finish ENG-68 12 "$T/reply68" "$T/qa61" stub/qa-model > "$T/log/r68" 2>&1 || rc=$?
ok "unknown placeholder: looked up and sent to the real chat, exits 7" "[ $rc = 7 ] && grep -q -- '--chat c-68 --type question' '$STUB_LOG'"

fresh_claim ENG-69
W69=$(prep_bot_repo ENG-69); H69=$(git -C "$W69" rev-parse HEAD)
: > "$STUB_LOG"; rm -f "$STUB_BODY"
rc=0; STUB_PR_HEAD="$H69" "$SFT/bin/review-stage.sh" start ENG-69 12 > "$T/log/r69start" 2>&1 || rc=$?
clear_chat_id ENG-69
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE script.sh: reviewed\nNo findings.\n' "$H69" > "$T/reply69"
chats_json "$T/chats69.json" "c-other-key|Factory Lead: Code review for ENG-999 PR 12 head ${H69:0:7}|1798239648566|false" "c-other-pr|Factory Lead: Code review for ENG-69 PR 99 head ${H69:0:7}|1798239648566|false" "c-other-head|Factory Lead: Code review for ENG-69 PR 12 head aaaaaaa|1798239648566|false"
: > "$STUB_LOG"; rm -f "$T/fcbody69"
rc=0; STUB_PR_HEAD="$H69" REVIEW_CHATS_JSON="$T/chats69.json" STUB_BODY="$T/fcbody69" "$SFT/bin/review-stage.sh" finish ENG-69 12 "$T/reply69" "$T/qa61" stub/qa-model > "$T/log/r69" 2>&1 || rc=$?
ok "another ticket, pull request or head does not match: falls back to a new chat" "[ $rc = 7 ] && grep -q -- '--chat new --type question' '$STUB_LOG'"
ok "no match: the new chat body carries the full original request and the follow-up" "[ -s '$T/fcbody69' ] && grep -q 'Code review request from Factory Lead' '$T/fcbody69' && grep -q -- '- Pull request: #12' '$T/fcbody69' && grep -qF \"The reply for head \$H69 does not account for every changed file.\" '$T/fcbody69'"

fresh_claim ENG-70
W70=$(prep_bot_repo ENG-70); H70=$(git -C "$W70" rev-parse HEAD)
: > "$STUB_LOG"; rm -f "$STUB_BODY"
rc=0; STUB_PR_HEAD="$H70" "$SFT/bin/review-stage.sh" start ENG-70 12 > "$T/log/r70start" 2>&1 || rc=$?
clear_chat_id ENG-70
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE script.sh: reviewed\nNo findings.\n' "$H70" > "$T/reply70"
chats_json "$T/chats70.json" "c-closed|Factory Lead: Code review for ENG-70 PR 12 head ${H70:0:7}|1798239648566|true"
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD="$H70" REVIEW_CHATS_JSON="$T/chats70.json" "$SFT/bin/review-stage.sh" finish ENG-70 12 "$T/reply70" "$T/qa61" stub/qa-model > "$T/log/r70" 2>&1 || rc=$?
ok "a closed chat is ignored: does not send to it and falls back to a new chat" "[ $rc = 7 ] && ! grep -q -- '--chat c-closed' '$STUB_LOG' && grep -q -- '--chat new --type question' '$STUB_LOG'"

fresh_claim ENG-71
W71=$(prep_bot_repo ENG-71); H71=$(git -C "$W71" rev-parse HEAD)
"$SFT/bin/claimctl.sh" set-field ENG-71 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-71 botSentAt "$(date -u +%FT%TZ)"
clear_chat_id ENG-71
"$SFT/bin/review-rules.sh" list ENG-71 "$H71" >/dev/null
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE script.sh: reviewed\nNo findings.\n' "$H71" > "$T/reply71"
chats_json "$T/chats71.json" "c-71-older|Factory Lead: Code review for ENG-71 PR 12 head ${H71:0:7}|1798239600000|false" "c-71-newer|Factory Lead: Code review for ENG-71 PR 12 head ${H71:0:7}|1798239700000|false"
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD="$H71" REVIEW_CHATS_JSON="$T/chats71.json" "$SFT/bin/review-stage.sh" finish ENG-71 12 "$T/reply71" "$T/qa61" stub/qa-model > "$T/log/r71" 2>&1 || rc=$?
ok "newest of two matching chats: sends to the chat with the newer lastActivityAt" "[ $rc = 7 ] && grep -q -- '--chat c-71-newer --type question' '$STUB_LOG' && ! grep -q -- '--chat c-71-older' '$STUB_LOG'"

fresh_claim ENG-72
W72=$(prep_bot_repo ENG-72); H72=$(git -C "$W72" rev-parse HEAD)
"$SFT/bin/claimctl.sh" set-field ENG-72 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-72 botSentAt "$(date -u +%FT%TZ)"
clear_chat_id ENG-72
"$SFT/bin/review-rules.sh" list ENG-72 "$H72" >/dev/null
: > "$STUB_LOG"; rm -f "$STUB_BODY"
rc=0; STUB_PR_HEAD="$H72" "$SFT/bin/review-stage.sh" start ENG-72 12 > "$T/log/r72start" 2>&1 || rc=$?
clear_chat_id ENG-72
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE script.sh: reviewed\nNo findings.\n' "$H72" > "$T/reply72"
: > "$STUB_LOG"; rm -f "$T/fcbody72"
rc=0; STUB_PR_HEAD="$H72" REVIEW_CHATS_FAIL=1 STUB_BODY="$T/fcbody72" "$SFT/bin/review-stage.sh" finish ENG-72 12 "$T/reply72" "$T/qa61" stub/qa-model > "$T/log/r72" 2>&1 || rc=$?
ok "lookup error: a failed chat lookup never blocks and falls back to a new chat with the full request" "[ $rc = 7 ] && grep -q -- '--chat new --type question' '$STUB_LOG' && [ -s '$T/fcbody72' ] && grep -q 'Code review request from Factory Lead' '$T/fcbody72'"

fresh_claim ENG-73
W73=$(prep_bot_repo ENG-73); H73=$(git -C "$W73" rev-parse HEAD)
"$SFT/bin/claimctl.sh" set-field ENG-73 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-73 botSentAt "$(date -u +%FT%TZ)"
clear_chat_id ENG-73
"$SFT/bin/review-rules.sh" list ENG-73 "$H73" >/dev/null
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE script.sh: reviewed\nNo findings.\n' "$H73" > "$T/reply73"
rm -f "$SFT/tmp/review-request-ENG-73-12.md"
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD="$H73" "$SFT/bin/review-stage.sh" finish ENG-73 12 "$T/reply73" "$T/qa61" stub/qa-model > "$T/log/r73" 2>&1 || rc=$?
BODY73="$SFT/tmp/review-comment-ENG-73-12.md"
ok "missing request file: treated as a failed send-back and posts the first reply" "[ $rc = 0 ] && ! grep -q -- '^orca orchestration send --to bot:' '$STUB_LOG' && [ \$(grep -c '^gh pr comment ' '$STUB_LOG') = 1 ] && grep -q '^Files: 1 of 2 accounted for, 0 skipped, 1 not accounted for: notes.txt.$' '$BODY73'"

fresh_claim ENG-74
W74=$(prep_bot_repo ENG-74); H74=$(git -C "$W74" rev-parse HEAD)
"$SFT/bin/claimctl.sh" set-field ENG-74 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-74 botSentAt "$(date -u +%FT%TZ)"
clear_chat_id ENG-74
"$SFT/bin/review-rules.sh" list ENG-74 "$H74" >/dev/null
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE script.sh: reviewed\nNo findings.\n' "$H74" > "$T/reply74"
printf -- '- Head commit to review: deadbeefdeadbeefdeadbeefdeadbeefdeadbeef\n' > "$SFT/tmp/review-request-ENG-74-12.md"
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD="$H74" "$SFT/bin/review-stage.sh" finish ENG-74 12 "$T/reply74" "$T/qa61" stub/qa-model > "$T/log/r74" 2>&1 || rc=$?
BODY74="$SFT/tmp/review-comment-ENG-74-12.md"
ok "request file for another head: treated as a failed send-back and posts the first reply" "[ $rc = 0 ] && ! grep -q -- '^orca orchestration send --to bot:' '$STUB_LOG' && [ \$(grep -c '^gh pr comment ' '$STUB_LOG') = 1 ] && grep -q '^Files: 1 of 2 accounted for, 0 skipped, 1 not accounted for: notes.txt.$' '$BODY74'"

echo "--- DEV-673: start clears the file check send-back markers and restores them on a failed send"
fresh_claim ENG-75
"$SFT/bin/claimctl.sh" set-field ENG-75 fileCheckSentBotHead bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
"$SFT/bin/claimctl.sh" set-field ENG-75 fileCheckSentWorkerHead cccccccccccccccccccccccccccccccccccccccc
: > "$STUB_LOG"; rm -f "$STUB_BODY"
rc=0; STUB_PR_HEAD="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" "$SFT/bin/review-stage.sh" start ENG-75 12 > "$T/log/r75" 2>&1 || rc=$?
ok "DEV-673 start clears fileCheckSentBotHead and fileCheckSentWorkerHead" "[ $rc = 0 ] && [ -z \"\$(field ENG-75 fileCheckSentBotHead)\" ] && [ -z \"\$(field ENG-75 fileCheckSentWorkerHead)\" ]"

fresh_claim ENG-76
"$SFT/bin/claimctl.sh" set-field ENG-76 fileCheckSentBotHead bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
"$SFT/bin/claimctl.sh" set-field ENG-76 fileCheckSentWorkerHead cccccccccccccccccccccccccccccccccccccccc
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD="bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" REVIEW_SEND_FAIL=1 "$SFT/bin/review-stage.sh" start ENG-76 12 > "$T/log/r76" 2>&1 || rc=$?
ok "DEV-673 failed start send restores fileCheckSentBotHead and fileCheckSentWorkerHead" "[ $rc = 1 ] && [ \"\$(field ENG-76 fileCheckSentBotHead)\" = bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb ] && [ \"\$(field ENG-76 fileCheckSentWorkerHead)\" = cccccccccccccccccccccccccccccccccccccccc ]"

echo "--- DEV-673: a fallback worker after a bot send-back gets its own single send-back and no more"
fresh_claim ENG-77
W77=$(prep_bot_repo ENG-77); H77=$(git -C "$W77" rev-parse HEAD)
"$SFT/bin/claimctl.sh" set-field ENG-77 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-77 botChatId chat-1
"$SFT/bin/claimctl.sh" set-field ENG-77 botSentAt "$(date -u +%FT%TZ)"
"$SFT/bin/review-rules.sh" list ENG-77 "$H77" >/dev/null
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE script.sh: reviewed\nNo findings.\n' "$H77" > "$T/reply77"
printf 'QA: PASS\nQA evidence\n' > "$T/qa77"
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD="$H77" "$SFT/bin/review-stage.sh" finish ENG-77 12 "$T/reply77" "$T/qa77" stub/qa-model > "$T/log/r77bot" 2>&1 || rc=$?
ok "DEV-673 bot send-back then fallback: bot route sends back once and records fileCheckSentBotHead" "[ $rc = 7 ] && [ \"\$(field ENG-77 fileCheckSentBotHead)\" = '$H77' ] && [ -z \"\$(field ENG-77 fileCheckSentWorkerHead)\" ]"
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD="$H77" "$SFT/bin/review-stage.sh" worker-finish ENG-77 12 "$T/reply77" "$T/qa77" worker-reviewer qa-model > "$T/log/r77worker1" 2>&1 || rc=$?
ok "DEV-673 bot send-back then fallback: worker route gets its own single send-back" "[ $rc = 7 ] && ! grep -q '^orca orchestration send ' '$STUB_LOG' && [ \"\$(field ENG-77 fileCheckSentWorkerHead)\" = '$H77' ] && [ \"\$(field ENG-77 fileCheckSentBotHead)\" = '$H77' ] && [ -s '$SFT/tmp/ENG-77-filecheck.md' ]"
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD="$H77" "$SFT/bin/review-stage.sh" worker-finish ENG-77 12 "$T/reply77" "$T/qa77" worker-reviewer qa-model > "$T/log/r77worker2" 2>&1 || rc=$?
ok "DEV-673 bot send-back then fallback: the second worker reply posts and no route sends back again" "[ $rc = 0 ] && [ \$(grep -c '^gh pr comment ' '$STUB_LOG') = 1 ] && ! grep -q '^orca orchestration send ' '$STUB_LOG' && [ \"\$(field ENG-77 fileCheckSentWorkerHead)\" = '$H77' ] && [ \"\$(field ENG-77 fileCheckSentBotHead)\" = '$H77' ] && grep -q '^Files: 1 of 2 accounted for, 0 skipped, 1 not accounted for: notes.txt.$' '$SFT/tmp/review-comment-ENG-77-12.md'"

echo "--- DEV-673: a late incomplete bot reply stops the fallback worker first, then sends back"
fresh_claim ENG-78
W78=$(prep_bot_repo ENG-78); H78=$(git -C "$W78" rev-parse HEAD)
"$SFT/bin/claimctl.sh" set-field ENG-78 reviewRoute worker-fallback
"$SFT/bin/claimctl.sh" set-field ENG-78 dispatchId disp-1
"$SFT/bin/claimctl.sh" set-field ENG-78 botChatId chat-1
"$SFT/bin/claimctl.sh" set-field ENG-78 botSentAt "$(utc_ago 20 M)"
"$SFT/bin/review-rules.sh" list ENG-78 "$H78" >/dev/null
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE script.sh: reviewed\nNo findings.\n' "$H78" > "$T/reply78"
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD="$H78" REVIEW_STOP_FAIL=1 "$SFT/bin/review-stage.sh" finish ENG-78 12 "$T/reply78" "$T/qa77" stub/qa-model > "$T/log/r78busy" 2>&1 || rc=$?
ok "late incomplete reply, failed stop: exits 5 busy, sends nothing and posts nothing" "[ $rc = 5 ] && [ \$(grep -c '^orca orchestration worker-stop ' '$STUB_LOG') = 1 ] && ! grep -q '^orca orchestration send ' '$STUB_LOG' && ! grep -q '^gh pr comment ' '$STUB_LOG'"
ok "late incomplete reply, failed stop: keeps worker-fallback and records no send-back or acceptance" "[ \"\$(field ENG-78 reviewRoute)\" = worker-fallback ] && [ -z \"\$(field ENG-78 fileCheckSentBotHead)\" ] && [ -z \"\$(field ENG-78 fileCheckSentWorkerHead)\" ] && [ -z \"\$(field ENG-78 botLateAccepted)\" ]"

fresh_claim ENG-79
W79=$(prep_bot_repo ENG-79); H79=$(git -C "$W79" rev-parse HEAD)
"$SFT/bin/claimctl.sh" set-field ENG-79 reviewRoute worker-fallback
"$SFT/bin/claimctl.sh" set-field ENG-79 dispatchId disp-1
"$SFT/bin/claimctl.sh" set-field ENG-79 botChatId chat-1
"$SFT/bin/claimctl.sh" set-field ENG-79 botSentAt "$(utc_ago 20 M)"
"$SFT/bin/review-rules.sh" list ENG-79 "$H79" >/dev/null
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE script.sh: reviewed\nNo findings.\n' "$H79" > "$T/reply79"
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD="$H79" REVIEW_SEND_FAIL=1 "$SFT/bin/review-stage.sh" finish ENG-79 12 "$T/reply79" "$T/qa77" stub/qa-model > "$T/log/r79" 2>&1 || rc=$?
ok "late incomplete reply, failed send-back: stops the worker once, posts the reply and exits 0" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-stop ' '$STUB_LOG') = 1 ] && [ \$(grep -c '^orca orchestration send ' '$STUB_LOG') = 1 ] && [ \$(grep -c '^gh pr comment ' '$STUB_LOG') = 1 ]"
ok "late incomplete reply, failed send-back: sets route bot, keeps no marker and names the missing file" "[ \"\$(field ENG-79 reviewRoute)\" = bot ] && [ -n \"\$(field ENG-79 botLateAccepted)\" ] && [ -z \"\$(field ENG-79 fileCheckSentBotHead)\" ] && [ -z \"\$(field ENG-79 fileCheckSentWorkerHead)\" ] && grep -q '^Files: 1 of 2 accounted for, 0 skipped, 1 not accounted for: notes.txt.$' '$SFT/tmp/review-comment-ENG-79-12.md'"

fresh_claim ENG-80
W80=$(prep_bot_repo ENG-80); H80=$(git -C "$W80" rev-parse HEAD)
"$SFT/bin/claimctl.sh" set-field ENG-80 reviewRoute worker-fallback
"$SFT/bin/claimctl.sh" set-field ENG-80 dispatchId disp-1
"$SFT/bin/claimctl.sh" set-field ENG-80 botChatId chat-1
OLD80=$(utc_ago 20 M)
"$SFT/bin/claimctl.sh" set-field ENG-80 botSentAt "$OLD80"
"$SFT/bin/review-rules.sh" list ENG-80 "$H80" >/dev/null
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE script.sh: reviewed\nNo findings.\n' "$H80" > "$T/reply80"
: > "$STUB_LOG"; rm -f "$T/sendback80"
rc=0; STUB_PR_HEAD="$H80" STUB_BODY="$T/sendback80" "$SFT/bin/review-stage.sh" finish ENG-80 12 "$T/reply80" "$T/qa77" stub/qa-model > "$T/log/r80a" 2>&1 || rc=$?
STOP_LINE=$(grep -n '^orca orchestration worker-stop ' "$STUB_LOG" | head -1 | cut -d: -f1)
SEND_LINE=$(grep -n '^orca orchestration send ' "$STUB_LOG" | head -1 | cut -d: -f1)
ok "late incomplete reply accepted: exits 7 RESENT and posts nothing" "[ $rc = 7 ] && grep -q '^RESENT:' '$T/log/r80a' && grep -q '^Next step: replace the one-off check with a new one that runs bin/review-stage.sh check ENG-80 in 10 minutes from now$' '$T/log/r80a' && ! grep -q '^gh pr comment ' '$STUB_LOG'"
ok "late incomplete reply accepted: stops the worker once before setting route bot and sending back" "[ -n '$STOP_LINE' ] && [ -n '$SEND_LINE' ] && [ '$STOP_LINE' -lt '$SEND_LINE' ] && [ \$(grep -c '^orca orchestration worker-stop ' '$STUB_LOG') = 1 ] && [ \"\$(field ENG-80 reviewRoute)\" = bot ] && [ -n \"\$(field ENG-80 botLateAccepted)\" ]"
ok "late incomplete reply accepted: records fileCheckSentBotHead, refreshes botSentAt and sends the follow-up" "[ \"\$(field ENG-80 fileCheckSentBotHead)\" = '$H80' ] && [ -z \"\$(field ENG-80 fileCheckSentWorkerHead)\" ] && [ \"\$(field ENG-80 botSentAt)\" != '$OLD80' ] && [ -s '$T/sendback80' ] && grep -qxF 'notes.txt' '$T/sendback80'"
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE script.sh: reviewed\nFILE notes.txt: reviewed\nNo findings.\n' "$H80" > "$T/reply80b"
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD="$H80" "$SFT/bin/review-stage.sh" finish ENG-80 12 "$T/reply80b" "$T/qa77" stub/qa-model > "$T/log/r80b" 2>&1 || rc=$?
ok "late incomplete reply accepted: the second reply is accepted, posts and records no second stop" "[ $rc = 0 ] && [ \$(grep -c '^gh pr comment ' '$STUB_LOG') = 1 ] && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && ! grep -q '^orca orchestration send ' '$STUB_LOG' && [ -n \"\$(field ENG-80 botReplyAt)\" ] && grep -q '^Files: 2 of 2 accounted for, 0 skipped.$' '$SFT/tmp/review-comment-ENG-80-12.md'"

fresh_claim ENG-81
W81=$(prep_bot_repo ENG-81); H81=$(git -C "$W81" rev-parse HEAD)
"$SFT/bin/claimctl.sh" set-field ENG-81 reviewRoute worker-fallback
"$SFT/bin/claimctl.sh" set-field ENG-81 dispatchId disp-1
"$SFT/bin/claimctl.sh" set-field ENG-81 botChatId chat-1
"$SFT/bin/claimctl.sh" set-field ENG-81 botSentAt "$(utc_ago 20 M)"
"$SFT/bin/review-rules.sh" list ENG-81 "$H81" >/dev/null
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE script.sh: reviewed\nNo findings.\n' "$H81" > "$T/reply81"
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD="$H81" "$SFT/bin/review-stage.sh" finish ENG-81 12 "$T/reply81" "$T/qa77" stub/qa-model > "$T/log/r81a" 2>&1 || rc=$?
"$SFT/bin/claimctl.sh" set-field ENG-81 botSentAt "$(utc_ago 11 M)"
rc=0; "$SFT/bin/review-stage.sh" check ENG-81 > "$T/log/r81check" 2>&1 || rc=$?
ok "late incomplete reply accepted: a silent bot reaches the normal timeout and falls back again" "[ $rc = 0 ] && grep -q 'FALLBACK' '$T/log/r81check' && [ \"\$(field ENG-81 reviewRoute)\" = worker-fallback ]"

fresh_claim ENG-82
W82=$(prep_bot_repo ENG-82); H82=$(git -C "$W82" rev-parse HEAD)
"$SFT/bin/claimctl.sh" set-field ENG-82 reviewRoute worker-fallback
"$SFT/bin/claimctl.sh" set-field ENG-82 dispatchId disp-1
"$SFT/bin/claimctl.sh" set-field ENG-82 botChatId chat-1
"$SFT/bin/claimctl.sh" set-field ENG-82 botSentAt "$(utc_ago 20 M)"
"$SFT/bin/review-rules.sh" list ENG-82 "$H82" >/dev/null
printf 'REVIEW: CHANGES REQUESTED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE script.sh: reviewed\nFILE notes.txt: reviewed\nFINDING 1 [blocking]: Fix it\n' "$H82" > "$T/reply82"
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD="$H82" "$SFT/bin/review-stage.sh" finish ENG-82 12 "$T/reply82" "$T/qa77" stub/qa-model > "$T/log/r82" 2>&1 || rc=$?
ok "complete late reply accepted: stops the worker once, posts and exits 3 as today" "[ $rc = 3 ] && [ \$(grep -c '^orca orchestration worker-stop ' '$STUB_LOG') = 1 ] && [ \$(grep -c '^gh pr comment ' '$STUB_LOG') = 1 ] && ! grep -q '^orca orchestration send ' '$STUB_LOG' && [ \"\$(field ENG-82 reviewRoute)\" = bot ] && [ \"\$(field ENG-82 botVerdict)\" = CHANGES_REQUESTED ]"

echo "--- DEV-673: per route send-back markers do not let the two routes reset each other"
fresh_claim ENG-83
W83=$(prep_bot_repo ENG-83); H83=$(git -C "$W83" rev-parse HEAD)
"$SFT/bin/claimctl.sh" set-field ENG-83 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-83 botChatId chat-1
"$SFT/bin/claimctl.sh" set-field ENG-83 botSentAt "$(date -u +%FT%TZ)"
"$SFT/bin/claimctl.sh" set-field ENG-83 dispatchId disp-1
"$SFT/bin/review-rules.sh" list ENG-83 "$H83" >/dev/null
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE script.sh: reviewed\nNo findings.\n' "$H83" > "$T/reply83"
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD="$H83" "$SFT/bin/review-stage.sh" finish ENG-83 12 "$T/reply83" "$T/qa77" stub/qa-model > "$T/log/r83a" 2>&1 || rc=$?
ok "route markers sequence: bot first incomplete reply is sent back and records fileCheckSentBotHead" "[ $rc = 7 ] && [ \"\$(field ENG-83 fileCheckSentBotHead)\" = '$H83' ] && [ -z \"\$(field ENG-83 fileCheckSentWorkerHead)\" ]"
"$SFT/bin/claimctl.sh" set-field ENG-83 botSentAt "$(utc_ago 11 M)"
"$SFT/bin/review-stage.sh" check ENG-83 > "$T/log/r83check" 2>&1; rc=$?
ok "route markers sequence: silent bot falls back to worker route" "[ $rc = 0 ] && grep -q 'FALLBACK' '$T/log/r83check' && [ \"\$(field ENG-83 reviewRoute)\" = worker-fallback ]"
: > "$STUB_LOG"
rc=0; out=$(STUB_PR_HEAD="$H83" "$SFT/bin/review-stage.sh" worker-finish ENG-83 12 "$T/reply83" "$T/qa77" worker-reviewer qa-model 2>&1) || rc=$?
ok "route markers sequence: fallback worker incomplete reply gets its own send-back and leaves bot marker intact" "[ $rc = 7 ] && [ \"\$(field ENG-83 fileCheckSentWorkerHead)\" = '$H83' ] && [ \"\$(field ENG-83 fileCheckSentBotHead)\" = '$H83' ]"
: > "$STUB_LOG"; rm -f "$T/sendback83"
rc=0; STUB_PR_HEAD="$H83" STUB_BODY="$T/sendback83" "$SFT/bin/review-stage.sh" finish ENG-83 12 "$T/reply83" "$T/qa77" stub/qa-model > "$T/log/r83c" 2>&1 || rc=$?
BODY83="$SFT/tmp/review-comment-ENG-83-12.md"
ok "route markers sequence: second bot incomplete reply posts instead of sending back again" "[ $rc = 0 ] && ! grep -q '^orca orchestration send ' '$STUB_LOG' && [ \$(grep -c '^gh pr comment ' '$STUB_LOG') = 1 ] && [ \$(grep -c '^orca orchestration worker-stop ' '$STUB_LOG') = 1 ] && grep -q '^Files: 1 of 2 accounted for, 0 skipped, 1 not accounted for: notes.txt.$' '$BODY83'"
ok "route markers sequence: second bot incomplete reply records exactly one review round" "jq -e '(.reviewRounds.rounds|length)==1 and .reviewRounds.rounds[0].verdict==\"APPROVED\" and .reviewRounds.rounds[0].count==0' '$SFT/state/claims/test-app/ENG-83/state.json' >/dev/null"

fresh_claim ENG-84
W84=$(prep_bot_repo ENG-84); H84=$(git -C "$W84" rev-parse HEAD)
"$SFT/bin/review-rules.sh" list ENG-84 "$H84" >/dev/null
printf 'REVIEW: APPROVED\nHEAD: %s\nMODEL: stub/reviewer-model\nFILE script.sh: reviewed\nNo findings.\n' "$H84" > "$T/reply84"
: > "$STUB_LOG"
rc=0; out=$(STUB_PR_HEAD="$H84" "$SFT/bin/review-stage.sh" worker-finish ENG-84 12 "$T/reply84" "$T/qa77" worker-reviewer qa-model 2>&1) || rc=$?
ok "route markers mirrored worker case: worker first incomplete reply records fileCheckSentWorkerHead" "[ $rc = 7 ] && [ \"\$(field ENG-84 fileCheckSentWorkerHead)\" = '$H84' ] && [ -z \"\$(field ENG-84 fileCheckSentBotHead)\" ]"
"$SFT/bin/claimctl.sh" set-field ENG-84 reviewRoute bot
"$SFT/bin/claimctl.sh" set-field ENG-84 botChatId chat-1
"$SFT/bin/claimctl.sh" set-field ENG-84 botSentAt "$(date -u +%FT%TZ)"
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD="$H84" "$SFT/bin/review-stage.sh" finish ENG-84 12 "$T/reply84" "$T/qa77" stub/qa-model > "$T/log/r84b" 2>&1 || rc=$?
ok "route markers mirrored worker case: bot incomplete reply records its own marker and keeps the worker marker" "[ $rc = 7 ] && [ \"\$(field ENG-84 fileCheckSentBotHead)\" = '$H84' ] && [ \"\$(field ENG-84 fileCheckSentWorkerHead)\" = '$H84' ]"
: > "$STUB_LOG"
rc=0; out=$(STUB_PR_HEAD="$H84" "$SFT/bin/review-stage.sh" worker-finish ENG-84 12 "$T/reply84" "$T/qa77" worker-reviewer qa-model 2>&1) || rc=$?
BODY84="$SFT/tmp/review-comment-ENG-84-12.md"
ok "route markers mirrored worker case: second worker incomplete reply posts instead of sending back again" "[ $rc = 0 ] && ! printf '%s\n' \"\$out\" | grep -q '^INCOMPLETE-FILES:' && [ \$(grep -c '^gh pr comment ' '$STUB_LOG') = 1 ] && [ \"\$(field ENG-84 fileCheckSentWorkerHead)\" = '$H84' ] && [ \"\$(field ENG-84 fileCheckSentBotHead)\" = '$H84' ] && grep -q '^Files: 1 of 2 accounted for, 0 skipped, 1 not accounted for: notes.txt.$' '$BODY84'"
ok "route markers mirrored worker case: second worker incomplete reply records exactly one review round" "jq -e '(.reviewRounds.rounds|length)==1 and .reviewRounds.rounds[0].verdict==\"APPROVED\"' '$SFT/state/claims/test-app/ENG-84/state.json' >/dev/null"

echo "--- DEV-864: one reviewer per review"
chats_running() { # FILE [TITLE] -> one open working chat with id chat-1
  local title=${2:-Code review for ENG-1 PR 12 head aaaaaaa}
  printf '{"ok":true,"result":{"chats":[{"id":"chat-1","closed":false,"title":"%s","lastActivityAt":1767139200000,"lastTurn":{"state":"open","at":1767139200000}}]}}\n' "$title" > "$1"
}
chats_state() { # FILE STATE CLOSED
  printf '{"ok":true,"result":{"chats":[{"id":"chat-1","closed":%s,"title":"Code review for ENG-1 PR 12 head aaaaaaa","lastActivityAt":1767139200000,"lastTurn":%s}]}}\n' "$3" "$2" > "$1"
}
prep_bot_wait() { # KEY AGE_MIN [CHAT_ID] [HEAD]
  fresh_claim "$1"
  "$SFT/bin/claimctl.sh" set-field "$1" reviewRoute bot
  "$SFT/bin/claimctl.sh" set-field "$1" botSentAt "$(utc_ago "$2" M)"
  if [ -n "${3:-}" ]; then "$SFT/bin/claimctl.sh" set-field "$1" botChatId "$3"; fi
  if [ -n "${4:-}" ]; then "$SFT/bin/claimctl.sh" set-field "$1" botHead "$4"; fi
}

# Request text states the bot must do the review in this chat and must not start a worker.
fresh_claim ENG-85
: > "$STUB_BODY"
STUB_BODY="$T/log/body85" "$SFT/bin/review-stage.sh" start ENG-85 12 > "$T/log/r85" 2>&1; rc=$?
ok "DEV-864 request: start exits 0" "[ $rc = 0 ]"
ok "DEV-864 request: body says in this chat" "grep -q 'in this chat' '$T/log/body85'"
ok "DEV-864 request: body says must not start a worker" "grep -q 'must not start a worker' '$T/log/body85'"

# check past the reply limit with a running chat waits and records botWorkingAt.
chats_running "$T/chats85"
prep_bot_wait ENG-85 11 chat-1 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
: > "$STUB_LOG"
REVIEW_CHATS_JSON="$T/chats85" "$SFT/bin/review-stage.sh" check ENG-85 > "$T/log/r85check" 2>&1; rc=$?
ok "DEV-864 check running: exits 0 and prints no FALLBACK" "[ $rc = 0 ] && ! grep -q 'FALLBACK' '$T/log/r85check'"
ok "DEV-864 check running: reports still working and prints the next step" "grep -q 'waiting: the bot chat is still working after 11 minutes (hard limit 180)' '$T/log/r85check' && grep -q 'Next step: replace the one-off check with a new one that runs bin/review-stage.sh check ENG-85 in 10 minutes from now' '$T/log/r85check'"
ok "DEV-864 check running: keeps the bot route and sets botWorkingAt" "[ \"\$(field ENG-85 reviewRoute)\" = bot ] && [ -n \"\$(field ENG-85 botWorkingAt)\" ]"
ok "DEV-864 check running: logs that the chat is still working" "grep -q 'still working after 11 minutes' '$SFT/logs/factory.jsonl'"

# A chat whose lastTurn.state is running (the owner answer wording) also waits.
prep_bot_wait ENG-85 11 chat-1 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
printf '{"ok":true,"result":{"chats":[{"id":"chat-1","closed":false,"title":"Code review for ENG-85 PR 12 head aaaaaaa","lastActivityAt":1767139200000,"lastTurn":{"state":"running","at":1767139200000}}]}}\n' > "$T/chats85running"
REVIEW_CHATS_JSON="$T/chats85running" "$SFT/bin/review-stage.sh" check ENG-85 > "$T/log/r85running" 2>&1; rc=$?
ok "DEV-864 check running value: a lastTurn.state of running waits and keeps the bot route" "[ $rc = 0 ] && ! grep -q 'FALLBACK' '$T/log/r85running' && grep -q 'still working after 11 minutes (hard limit 180)' '$T/log/r85running' && [ \"\$(field ENG-85 reviewRoute)\" = bot ]"

# check falls back for a closed chat, a missing chat, a settled chat and a null lastTurn.
for name in closed missing settled nullturn; do
  case "$name" in closed) key=ENG-86;; missing) key=ENG-87;; settled) key=ENG-88;; nullturn) key=ENG-89;; esac
  prep_bot_wait "$key" 11 chat-1 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  case "$name" in
    closed) chats_state "$T/chats-$name" '{"state":"open","at":1767139200000}' true;;
    missing) printf '{"ok":true,"result":{"chats":[{"id":"other","closed":false,"lastActivityAt":1767139200000,"lastTurn":{"state":"open","at":1767139200000}}]}}\n' > "$T/chats-$name";;
    settled) chats_state "$T/chats-$name" '{"state":"settled","at":1767139200000,"outcome":"success"}' false;;
    nullturn) chats_state "$T/chats-$name" null false;;
  esac
  : > "$STUB_LOG"
  REVIEW_CHATS_JSON="$T/chats-$name" "$SFT/bin/review-stage.sh" check "$key" > "$T/log/r-$name" 2>&1; rc=$?
  ok "DEV-864 check $name: prints FALLBACK and records worker-fallback" "[ $rc = 0 ] && grep -q 'FALLBACK' '$T/log/r-$name' && [ \"\$(field $key reviewRoute)\" = worker-fallback ]"
  case "$name" in
    closed|missing) ok "DEV-864 check $name: FALLBACK names chat stopped" "grep -q 'chat stopped' '$T/log/r-$name'";;
    settled|nullturn) ok "DEV-864 check $name: FALLBACK names chat silent" "grep -q 'chat silent' '$T/log/r-$name'";;
  esac
done

# Hard limit: 179 minutes waits, 180 falls back; a custom cap is respected.
chats_running "$T/chats90"
prep_bot_wait ENG-90 179 chat-1 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
: > "$STUB_LOG"
REVIEW_CHATS_JSON="$T/chats90" "$SFT/bin/review-stage.sh" check ENG-90 > "$T/log/r90a" 2>&1; rc=$?
ok "DEV-864 hard limit: 179 minutes with a running chat waits" "[ $rc = 0 ] && ! grep -q 'FALLBACK' '$T/log/r90a' && grep -q 'still working after 179 minutes (hard limit 180)' '$T/log/r90a' && [ \"\$(field ENG-90 reviewRoute)\" = bot ]"
prep_bot_wait ENG-90 180 chat-1 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
: > "$STUB_LOG"
REVIEW_CHATS_JSON="$T/chats90" "$SFT/bin/review-stage.sh" check ENG-90 > "$T/log/r90b" 2>&1; rc=$?
ok "DEV-864 hard limit: 180 minutes falls back with the hard limit reason and no Orca call" "[ $rc = 0 ] && grep -q 'FALLBACK' '$T/log/r90b' && grep -q 'hard limit' '$T/log/r90b' && [ \"\$(field ENG-90 reviewRoute)\" = worker-fallback ] && ! grep -q '^orca bot chats ' '$STUB_LOG'"
cp "$SFT/intake-policy.json" "$T/pol90.bak"
jq '.limits.workerHardCapMinutes=30' "$SFT/intake-policy.json" > "$T/pol90" && mv "$T/pol90" "$SFT/intake-policy.json"
prep_bot_wait ENG-90 29 chat-1 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
REVIEW_CHATS_JSON="$T/chats90" "$SFT/bin/review-stage.sh" check ENG-90 > "$T/log/r90c" 2>&1; rc=$?
ok "DEV-864 custom cap: 29 minutes waits under a 30 minute cap" "[ $rc = 0 ] && ! grep -q 'FALLBACK' '$T/log/r90c' && grep -q 'hard limit 30' '$T/log/r90c'"
prep_bot_wait ENG-90 30 chat-1 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
REVIEW_CHATS_JSON="$T/chats90" "$SFT/bin/review-stage.sh" check ENG-90 > "$T/log/r90d" 2>&1; rc=$?
ok "DEV-864 custom cap: 30 minutes falls back under a 30 minute cap" "[ $rc = 0 ] && grep -q 'FALLBACK' '$T/log/r90d' && grep -q 'hard limit' '$T/log/r90d'"
cp "$T/pol90.bak" "$SFT/intake-policy.json"

# Hard cap below the reply timeout stays an upper bound: checked before the initial reply window.
cp "$SFT/intake-policy.json" "$T/pol98.bak"
jq '.limits.workerHardCapMinutes=5' "$SFT/intake-policy.json" > "$T/pol98" && mv "$T/pol98" "$SFT/intake-policy.json"
prep_bot_wait ENG-98 6 chat-1 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
: > "$STUB_LOG"
REVIEW_CHATS_JSON="$T/chats90" "$SFT/bin/review-stage.sh" check ENG-98 > "$T/log/r98a" 2>&1; rc=$?
ok "DEV-864 cap below reply timeout: 6 minutes falls back at the 5 minute hard limit with no Orca call" "[ $rc = 0 ] && grep -q 'FALLBACK' '$T/log/r98a' && grep -q 'hard limit' '$T/log/r98a' && [ \"\$(field ENG-98 reviewRoute)\" = worker-fallback ] && ! grep -q '^orca bot chats ' '$STUB_LOG'"
prep_bot_wait ENG-98 4 chat-1 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
: > "$STUB_LOG"
REVIEW_CHATS_JSON="$T/chats90" "$SFT/bin/review-stage.sh" check ENG-98 > "$T/log/r98b" 2>&1; rc=$?
ok "DEV-864 cap below reply timeout: 4 minutes inside both limits stays in the reply window" "[ $rc = 0 ] && ! grep -q 'FALLBACK' '$T/log/r98b' && grep -q 'waiting: 4 of 10 minutes' '$T/log/r98b' && ! grep -q '^orca bot chats ' '$STUB_LOG'"
cp "$T/pol98.bak" "$SFT/intake-policy.json"

# Failed read and invalid JSON wait before the hard limit and fall back at it.
prep_bot_wait ENG-91 20 chat-1 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
: > "$STUB_LOG"
REVIEW_CHATS_FAIL=1 "$SFT/bin/review-stage.sh" check ENG-91 > "$T/log/r91a" 2>&1; rc=$?
ok "DEV-864 failed read: waits before the hard limit without botWorkingAt" "[ $rc = 0 ] && ! grep -q 'FALLBACK' '$T/log/r91a' && grep -q 'could not be read after 20 minutes (hard limit 180)' '$T/log/r91a' && grep -q 'Next step:' '$T/log/r91a' && [ \"\$(field ENG-91 reviewRoute)\" = bot ] && [ -z \"\$(field ENG-91 botWorkingAt)\" ]"
printf 'not-json\n' > "$T/chats91bad"
REVIEW_CHATS_JSON="$T/chats91bad" "$SFT/bin/review-stage.sh" check ENG-91 > "$T/log/r91b" 2>&1; rc=$?
ok "DEV-864 invalid JSON: waits before the hard limit" "[ $rc = 0 ] && ! grep -q 'FALLBACK' '$T/log/r91b' && grep -q 'could not be read' '$T/log/r91b' && [ \"\$(field ENG-91 reviewRoute)\" = bot ]"
prep_bot_wait ENG-91 180 chat-1 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
REVIEW_CHATS_FAIL=1 "$SFT/bin/review-stage.sh" check ENG-91 > "$T/log/r91c" 2>&1; rc=$?
ok "DEV-864 failed read: falls back at the hard limit" "[ $rc = 0 ] && grep -q 'FALLBACK' '$T/log/r91c' && [ \"\$(field ENG-91 reviewRoute)\" = worker-fallback ]"
prep_bot_wait ENG-91 180 chat-1 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
REVIEW_CHATS_JSON="$T/chats91bad" "$SFT/bin/review-stage.sh" check ENG-91 > "$T/log/r91d" 2>&1; rc=$?
ok "DEV-864 invalid JSON: falls back at the hard limit" "[ $rc = 0 ] && grep -q 'FALLBACK' '$T/log/r91d' && [ \"\$(field ENG-91 reviewRoute)\" = worker-fallback ]"

# Title lookup when botChatId is missing: finds the newest matching open chat, never another head.
prep_bot_wait ENG-92 11 '' abcdef1234567890abcdef1234567890abcdef12
printf '{"ok":true,"result":{"chats":[{"id":"c92","closed":false,"title":"Code review for ENG-92 PR 12 head abcdef1","lastActivityAt":1767139200000,"lastTurn":{"state":"open","at":1767139200000}}]}}\n' > "$T/chats92"
REVIEW_CHATS_JSON="$T/chats92" "$SFT/bin/review-stage.sh" check ENG-92 > "$T/log/r92a" 2>&1; rc=$?
ok "DEV-864 title lookup: finds the running chat when botChatId is missing" "[ $rc = 0 ] && ! grep -q 'FALLBACK' '$T/log/r92a' && [ \"\$(field ENG-92 reviewRoute)\" = bot ]"
prep_bot_wait ENG-92 11 '' abcdef1234567890abcdef1234567890abcdef12
printf '{"ok":true,"result":{"chats":[{"id":"c92other","closed":false,"title":"Code review for ENG-92 PR 12 head 9999999","lastActivityAt":1767139200000,"lastTurn":{"state":"open","at":1767139200000}}]}}\n' > "$T/chats92other"
REVIEW_CHATS_JSON="$T/chats92other" "$SFT/bin/review-stage.sh" check ENG-92 > "$T/log/r92b" 2>&1; rc=$?
ok "DEV-864 title lookup: another head does not match and falls back" "[ $rc = 0 ] && grep -q 'FALLBACK' '$T/log/r92b' && [ \"\$(field ENG-92 reviewRoute)\" = worker-fallback ]"
prep_bot_wait ENG-92 11 '' abcdef1234567890abcdef1234567890abcdef12
printf '{"ok":true,"result":{"chats":[{"id":"c92follow","closed":false,"title":"Code review for ENG-92 PR 12 head abcdef1: file checklist incomplete","lastActivityAt":1767139200000,"lastTurn":{"state":"open","at":1767139200000}}]}}\n' > "$T/chats92follow"
REVIEW_CHATS_JSON="$T/chats92follow" "$SFT/bin/review-stage.sh" check ENG-92 > "$T/log/r92c" 2>&1; rc=$?
ok "DEV-864 title lookup: finds a working checklist follow-up chat when botChatId is missing" "[ $rc = 0 ] && ! grep -q 'FALLBACK' '$T/log/r92c' && grep -q 'still working after 11 minutes' '$T/log/r92c' && [ \"\$(field ENG-92 reviewRoute)\" = bot ]"
prep_bot_wait ENG-92 11 '' abcdef1234567890abcdef1234567890abcdef12
printf '{"ok":true,"result":{"chats":[{"id":"c92followother","closed":false,"title":"Code review for ENG-92 PR 12 head 9999999: file checklist incomplete","lastActivityAt":1767139200000,"lastTurn":{"state":"open","at":1767139200000}}]}}\n' > "$T/chats92followother"
REVIEW_CHATS_JSON="$T/chats92followother" "$SFT/bin/review-stage.sh" check ENG-92 > "$T/log/r92d" 2>&1; rc=$?
ok "DEV-864 title lookup: a checklist follow-up chat for another head does not match and falls back" "[ $rc = 0 ] && grep -q 'FALLBACK' '$T/log/r92d' && [ \"\$(field ENG-92 reviewRoute)\" = worker-fallback ]"

# No Orca bot chats call inside the reply window.
prep_bot_wait ENG-93 5 chat-1 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
: > "$STUB_LOG"
REVIEW_CHATS_JSON="$T/chats90" "$SFT/bin/review-stage.sh" check ENG-93 > "$T/log/r93" 2>&1; rc=$?
ok "DEV-864 reply window: check waits without calling orca bot chats" "[ $rc = 0 ] && grep -q 'waiting: 5 of 10 minutes' '$T/log/r93' && ! grep -q '^orca bot chats ' '$STUB_LOG'"

# recover.sh: running chat starts no worker and uses no attempt; stopped and silent start one; --dry writes nothing.
prep_bot_wait ENG-94 11 chat-1 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
chats_running "$T/chats94"
: > "$STUB_LOG"
REVIEW_CHATS_JSON="$T/chats94" "$SFT/bin/recover.sh" > "$T/log/r94" 2>&1; rc=$?
ok "DEV-864 recover running: starts no worker and uses no attempt" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && [ \"\$(field ENG-94 attempts)\" = 0 ] && [ \"\$(field ENG-94 reviewRoute)\" = bot ] && [ -n \"\$(field ENG-94 botWorkingAt)\" ]"
ok "DEV-864 recover running: prints a still-working skip line" "grep -q 'bot review chat still working' '$T/log/r94'"
prep_bot_wait ENG-95 11 chat-1 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
cp "$SFT/state/claims/test-app/ENG-95/state.json" "$T/r95.before"
: > "$STUB_LOG"
REVIEW_CHATS_JSON="$T/chats94" "$SFT/bin/recover.sh" --dry > "$T/log/r95" 2>&1; rc=$?
ok "DEV-864 recover --dry running: writes nothing and starts no worker" "[ $rc = 0 ] && cmp -s '$T/r95.before' '$SFT/state/claims/test-app/ENG-95/state.json' && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
prep_bot_wait ENG-96 11 chat-1 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
chats_state "$T/chats96stopped" '{"state":"settled"}' true
: > "$STUB_LOG"
REVIEW_CHATS_JSON="$T/chats96stopped" "$SFT/bin/recover.sh" > "$T/log/r96" 2>&1; rc=$?
ok "DEV-864 recover stopped: starts exactly one worker and records fallback" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && [ \"\$(field ENG-96 reviewRoute)\" = worker-fallback ] && [ \"\$(field ENG-96 attempts)\" = 1 ]"
prep_bot_wait ENG-97 11 chat-1 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
chats_state "$T/chats97silent" null false
: > "$STUB_LOG"
REVIEW_CHATS_JSON="$T/chats97silent" "$SFT/bin/recover.sh" > "$T/log/r97" 2>&1; rc=$?
ok "DEV-864 recover silent: starts exactly one worker and records fallback" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && [ \"\$(field ENG-97 reviewRoute)\" = worker-fallback ] && [ \"\$(field ENG-97 attempts)\" = 1 ]"

# A bot review past the ordinary stage timeout is still handled by recover.sh instead of being left to watchdog.sh.
prep_bot_wait ENG-98 60 chat-1 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
OLD60=$(utc_ago 60 M)
jq --arg t "$OLD60" '.stageStartedAt=$t | .updatedAt=$t | .startedAt=$t' "$SFT/state/claims/test-app/ENG-98/state.json" > "$SFT/state/claims/test-app/ENG-98/state.json.tmp" && mv "$SFT/state/claims/test-app/ENG-98/state.json.tmp" "$SFT/state/claims/test-app/ENG-98/state.json"
: > "$STUB_LOG"
REVIEW_CHATS_JSON="$T/chats94" "$SFT/bin/recover.sh" > "$T/log/r98idle" 2>&1; rc=$?
ok "DEV-864 recover past 45m running chat: stays waiting instead of idle deferral" "[ $rc = 0 ] && grep -q 'bot review chat still working (60 minutes, hard limit 180)' '$T/log/r98idle' && ! grep -q 'idle [0-9]*m, the watchdog handles it' '$T/log/r98idle' && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && [ \"\$(field ENG-98 attempts)\" = 0 ] && [ \"\$(field ENG-98 reviewRoute)\" = bot ]"

prep_bot_wait ENG-98 180 chat-1 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
OLD180=$(utc_ago 180 M)
jq --arg t "$OLD180" '.stageStartedAt=$t | .updatedAt=$t | .startedAt=$t' "$SFT/state/claims/test-app/ENG-98/state.json" > "$SFT/state/claims/test-app/ENG-98/state.json.tmp" && mv "$SFT/state/claims/test-app/ENG-98/state.json.tmp" "$SFT/state/claims/test-app/ENG-98/state.json"
: > "$STUB_LOG"
REVIEW_CHATS_JSON="$T/chats94" "$SFT/bin/recover.sh" > "$T/log/r98cap" 2>&1; rc=$?
ok "DEV-864 recover past 45m at the hard cap: falls back instead of idle deferral" "[ $rc = 0 ] && grep -q 'falling back to the worker route' '$SFT/logs/factory.jsonl' && grep -q 'reason: hard limit' '$SFT/logs/factory.jsonl' && ! grep -q 'idle [0-9]*m, the watchdog handles it' '$T/log/r98cap' && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && [ \"\$(field ENG-98 reviewRoute)\" = worker-fallback ] && [ \"\$(field ENG-98 attempts)\" = 1 ]"

# F1: a fallback that becomes due after the ordinary stage timeout keeps a fresh bounded progress time,
# so watchdog.sh does not release the claim and recover.sh starts the backup worker instead of deferring.
for spec in 60:ENG-100:silent 180:ENG-101:working; do
  mins=${spec%%:*}; rest=${spec#*:}; key=${rest%%:*}; kind=${rest#*:}
  prep_bot_wait "$key" "$mins" chat-1 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
  OLD_F1=$(utc_ago "$mins" M)
  jq --arg t "$OLD_F1" '.stageStartedAt=$t | .updatedAt=$t | .startedAt=$t' "$SFT/state/claims/test-app/$key/state.json" > "$SFT/state/claims/test-app/$key/state.json.tmp" && mv "$SFT/state/claims/test-app/$key/state.json.tmp" "$SFT/state/claims/test-app/$key/state.json"
  if [ "$kind" = silent ]; then
    chats_state "$T/chats-f1-$mins" '{"state":"settled","at":1767139200000,"outcome":"success"}' false
  else
    chats_running "$T/chats-f1-$mins"
  fi
  : > "$STUB_LOG"
  REVIEW_CHATS_JSON="$T/chats-f1-$mins" "$SFT/bin/review-stage.sh" check "$key" > "$T/log/f1-check-$mins" 2>&1; rc=$?
  ok "DEV-864 F1 check at $mins minutes: prints FALLBACK and records worker-fallback with a fresh reviewRouteAt" "[ $rc = 0 ] && grep -q 'FALLBACK' '$T/log/f1-check-$mins' && [ \"\$(field $key reviewRoute)\" = worker-fallback ] && [ -n \"\$(field $key reviewRouteAt)\" ]"
  : > "$STUB_LOG"
  "$SFT/bin/watchdog.sh" --dry > "$T/log/f1-wd-$mins" 2>&1; rc=$?
  ok "DEV-864 F1 at $mins minutes: watchdog keeps the fresh fallback instead of releasing it" "[ $rc = 0 ] && ! grep -q 'WOULD release' '$T/log/f1-wd-$mins' && grep -q 'ok $key:' '$T/log/f1-wd-$mins'"
  : > "$STUB_LOG"
  "$SFT/bin/recover.sh" > "$T/log/f1-rec-$mins" 2>&1; rc=$?
  ok "DEV-864 F1 at $mins minutes: recover starts the backup worker instead of idle deferral" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && ! grep -q 'idle [0-9]*m, the watchdog handles it' '$T/log/f1-rec-$mins' && [ \"\$(field $key reviewRoute)\" = worker-fallback ] && [ \"\$(field $key attempts)\" = 1 ]"
done

# F1 failure B: recover records worker-fallback but starts no worker (over the global cap); the next sweep
# keeps the claim on the fresh reviewRouteAt and retries the backup worker instead of releasing it.
prep_bot_wait ENG-102 11 chat-1 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
chats_state "$T/chats-f1-cap" null false
cp "$SFT/intake-policy.json" "$T/pol-f1-cap.bak"
jq '.limits.maxConcurrentImplementations=0' "$SFT/intake-policy.json" > "$T/pol-f1-cap" && mv "$T/pol-f1-cap" "$SFT/intake-policy.json"
: > "$STUB_LOG"
REVIEW_CHATS_JSON="$T/chats-f1-cap" "$SFT/bin/recover.sh" > "$T/log/f1-cap1" 2>&1; rc=$?
ok "DEV-864 F1 over cap: recover records worker-fallback and starts no worker" "[ $rc = 0 ] && [ \"\$(field ENG-102 reviewRoute)\" = worker-fallback ] && [ -n \"\$(field ENG-102 reviewRouteAt)\" ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && grep -q 'over global implementation cap' '$T/log/f1-cap1'"
: > "$STUB_LOG"
"$SFT/bin/watchdog.sh" --dry > "$T/log/f1-cap-wd" 2>&1; rc=$?
ok "DEV-864 F1 over cap: watchdog keeps the claim instead of releasing it" "[ $rc = 0 ] && ! grep -q 'WOULD release' '$T/log/f1-cap-wd' && grep -q 'ok ENG-102:' '$T/log/f1-cap-wd'"
cp "$T/pol-f1-cap.bak" "$SFT/intake-policy.json"
: > "$STUB_LOG"
"$SFT/bin/recover.sh" > "$T/log/f1-cap2" 2>&1; rc=$?
ok "DEV-864 F1 over cap: next recover sweep retries and starts the backup worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && ! grep -q 'idle [0-9]*m, the watchdog handles it' '$T/log/f1-cap2' && [ \"\$(field ENG-102 attempts)\" = 1 ]"
echo "--- review-stage.sh start refuses a draft pull request only when draftDuringQa is on"
fresh_claim ENG-64
: > "$STUB_LOG"
rc=0; STUB_IS_DRAFT=true "$SFT/bin/review-stage.sh" start ENG-64 42 > "$T/log/r64-off" 2>&1 || rc=$?
ok "draft off: start proceeds as before without a draft refusal" "[ $rc = 0 ] && ! grep -q 'still a draft' '$T/log/r64-off' && grep -q '^orca orchestration send ' '$STUB_LOG'"
jq '.repositories["Test App"].draftDuringQa=true' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
fresh_claim ENG-65
cp "$SFT/state/claims/test-app/ENG-65/state.json" "$T/eng65.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_IS_DRAFT=true "$SFT/bin/review-stage.sh" start ENG-65 42 > "$T/log/r65" 2>&1 || rc=$?
ok "draft PR: start exits 2 and reports the draft refusal" "[ $rc = 2 ] && grep -q 'refusing to request a review for ENG-65: PR 42 is still a draft' '$T/log/r65'"
ok "draft PR: no review request is sent and the claim is unchanged" "! grep -q '^orca orchestration send ' '$STUB_LOG' && cmp -s '$SFT/state/claims/test-app/ENG-65/state.json' '$T/eng65.before'"
ok "draft PR: the refusal is logged" "grep -q 'refused: PR 42 is still a draft' '$SFT/logs/factory.jsonl'"
fresh_claim ENG-66
cp "$SFT/state/claims/test-app/ENG-66/state.json" "$T/eng66.before"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; GH_TRY_FAST=1 STUB_IS_DRAFT_FAIL=1 "$SFT/bin/review-stage.sh" start ENG-66 42 > "$T/log/r66" 2>&1 || rc=$?
ok "unreadable draft status: start exits 2, requests no review and says it could not tell" "[ $rc = 2 ] && grep -q 'cannot tell whether PR 42 is a draft for ENG-66' '$T/log/r66' && ! grep -q '^orca orchestration send ' '$STUB_LOG'"
ok "unreadable draft status: the claim is unchanged and the failure is logged" "cmp -s '$SFT/state/claims/test-app/ENG-66/state.json' '$T/eng66.before' && grep -q 'could not read whether PR 42 is a draft' '$SFT/logs/factory.jsonl'"
jq 'del(.repositories["Test App"].draftDuringQa)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
