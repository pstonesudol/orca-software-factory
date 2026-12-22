#!/bin/bash
# tests/findings-suite.sh [REPO_DIR]
# Self contained stub test for bin/findings.sh, the review round loop in bin/stage.sh,
# bin/review-stage.sh, bin/review-comment.sh and the STOP exit 6 in bin/run.sh. Uses a fake
# HOME, stub gh and orca on PATH and a temp checkout; never touches real gh, orca, Linear or
# the network.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-findings.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$*" in
  "pr view"*) echo '{"headSha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}'; exit 0;;
  "pr diff"*) echo "diff --git a/file b/file"; exit 0;;
  "pr comment"*) exit 0;;
esac
exit 0
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear issue")
    echo '{"result":{"issue":{"identifier":"ENG-1","title":"Review rounds converge","description":"A description long enough for the stage prompt stub to accept it."},"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}'
    exit 0;;
  "orchestration send")
    if [ -n "${STUB_BODY:-}" ]; then
      prev=""
      for a in "$@"; do
        if [ "$prev" = "--body-file" ]; then cp "$a" "$STUB_BODY"; fi
        prev=$a
      done
    fi
    echo '{"ok":true,"result":{"messageId":"msg-review-1","chatId":"chat-review-1"}}'
    exit 0;;
  "orchestration worker-start")
    echo '{"ok":true,"result":{"dispatchId":"disp-findings-1"}}'
    exit 0;;
  "orchestration worker-show")
    echo '{"ok":true,"result":{"stage":"settled"}}'
    exit 0;;
esac
exit 0
EOS
cat > "$T/stub/docker" <<'EOS'
#!/bin/bash
if [ "$1" = info ]; then echo "Server Version: stub"; exit 0; fi
exit 0
EOS
chmod +x "$T/stub/"*
export STUB_LOG="$T/calls"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
git init -q -b main "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null >/dev/null 2>&1
SF="$HOME/.orca/software-factory"
jq '.enabled=true' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
mkdir -p "$SF/state/claims/test-app"
claim() { # KEY [STAGE]
  mkdir -p "$SF/state/claims/test-app/$1"
  echo "{\"issue\":\"$1\",\"stage\":\"${2:-review}\",\"reviewApproved\":false}" > "$SF/state/claims/test-app/$1/state.json"
}
field() { jq -r "$2" "$SF/state/claims/test-app/$1/state.json"; }
printf 'QA: PASS\nAC1: review rounds converge\n' > "$T/qa.md"

echo "--- 1. record stores round 1 with the right count, blocking count and ids"
claim ENG-1
cat > "$T/f1.md" <<'EOF'
Review prose before the findings.
FINDING 1 [blocking]: Login button has no accessible name
FINDING 2 [blocking]: Missing test for empty input
FINDING 3 [non-blocking]: Prefer clearer variable name
EOF
rc=0; out=$("$SF/bin/findings.sh" record ENG-1 73 CHANGES_REQUESTED "$T/f1.md" abc1234 2>&1) || rc=$?
: "$out"
ok "round 1 record: exit 0" "[ $rc = 0 ]"
ok "round 1 record: prints the summary line" "printf '%s\n' \"\$out\" | grep -qx 'round=1 findings=3 blocking=2 new=3 repeated=0 changesRequested=1'"
ok "round 1 record: stores pr, stop false and no owner question" "jq -e '.reviewRounds.pr==73 and .reviewRounds.stop==false and .reviewRounds.ownerQuestionAt==null' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"
ok "round 1 record: stores three open findings with ids F1 F2 F3 and blocking flags" "jq -e '(.reviewRounds.findings|length)==3 and ([.reviewRounds.findings[].id]|join(\",\"))==\"F1,F2,F3\" and (.reviewRounds.findings|all(.status==\"open\" and .firstRound==1 and .lastRound==1)) and .reviewRounds.findings[0].blocking==true and .reviewRounds.findings[1].blocking==true and .reviewRounds.findings[2].blocking==false' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"
ok "round 1 record: stores one round with head, counts and ids" "jq -e '(.reviewRounds.rounds|length)==1 and (.reviewRounds.rounds[0] | .round==1 and .verdict==\"CHANGES_REQUESTED\" and .head==\"abc1234\" and .count==3 and .blocking==2 and .new==3 and .repeated==0 and (.ids|join(\",\"))==\"F1,F2,F3\")' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"

echo "--- 2. a repeated finding reuses its id and counts as repeated"
cat > "$T/f2.md" <<'EOF'
FINDING 1 [blocking]: Login button has no accessible-name!
FINDING 2 [non-blocking]: README needs a setup section
EOF
rc=0; out=$("$SF/bin/findings.sh" record ENG-1 73 CHANGES_REQUESTED "$T/f2.md" bbb2222 2>&1) || rc=$?
: "$out"
ok "round 2 record: exit 0" "[ $rc = 0 ]"
ok "round 2 record: prints new 1 and repeated 1" "printf '%s\n' \"\$out\" | grep -qx 'round=2 findings=2 blocking=1 new=1 repeated=1 changesRequested=2'"
ok "round 2 record: reuses F1 and adds only one finding F4" "jq -e '(.reviewRounds.findings|length)==4 and .reviewRounds.findings[0].id==\"F1\" and .reviewRounds.findings[0].lastRound==2 and .reviewRounds.findings[0].rounds==[1,2] and .reviewRounds.findings[3].id==\"F4\" and .reviewRounds.findings[3].firstRound==2' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"
ok "round 2 record: round counts and ids match" "jq -e '.reviewRounds.rounds[1] | .round==2 and .count==2 and .blocking==1 and .new==1 and .repeated==1 and (.ids|join(\",\"))==\"F1,F4\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"

echo "--- 3. a fix prompt contains all open findings and the answer shape"
printf 'Extra instructions for the fix.\n' > "$T/extra.md"
rc=0; SPEC=$("$SF/bin/stage.sh" ENG-1 fix "$T/extra.md" 2>"$T/stage-err") || rc=$?
ok "stage.sh fix: exit 0 and prints a spec file" "[ $rc = 0 ] && [ -n '$SPEC' ] && [ -s '$SPEC' ]"
ok "stage.sh fix: keeps the extra instructions and self-check" "grep -q 'Extra instructions for the fix.' '$SPEC' && grep -q 'git diff origin/main...HEAD' '$SPEC' && grep -q 'FACTORY_PLAN.md' '$SPEC'"
ok "stage.sh fix: carries every open finding id from both rounds" "grep -q 'F1 ' '$SPEC' && grep -q 'F2 ' '$SPEC' && grep -q 'F3 ' '$SPEC' && grep -q 'F4 ' '$SPEC'"
ok "stage.sh fix: carries the finding text from round 1 and round 2" "grep -q 'Login button has no accessible-name!' '$SPEC' && grep -q 'Missing test for empty input' '$SPEC' && grep -q 'README needs a setup section' '$SPEC'"
ok "stage.sh fix: requires the answer shape for every finding" "grep -q 'F<id>: fixed - <what changed>' '$SPEC' && grep -q 'F<id>: not fixed - <why>' '$SPEC' && grep -q 'answer every listed finding id' '$SPEC'"

echo "--- 4. a report with an unanswered finding is rejected"
cat > "$T/report-missing.md" <<'EOF'
F1: fixed - added aria-label
F2: fixed - added the empty input test
F3: not fixed - leaving the name for now
EOF
rc=0; out=$("$SF/bin/findings.sh" check ENG-1 "$T/report-missing.md" 2>&1) || rc=$?
: "$out"
ok "check missing answer: exits 3" "[ $rc = 3 ]"
ok "check missing answer: names the unanswered id" "printf '%s\n' \"\$out\" | grep -q '^UNANSWERED: F4$'"
ok "check missing answer: closes nothing" "[ \"\$(field ENG-1 '.reviewRounds.findings|map(select(.status!=\"open\"))|length')\" = 0 ]"
cat > "$T/report-full.md" <<'EOF'
F1: fixed - added aria-label
F2: fixed - added the empty input test
F3: not fixed - leaving the name for now
F4: fixed - added a setup section
EOF
rc=0; out=$("$SF/bin/findings.sh" check ENG-1 "$T/report-full.md" 2>&1) || rc=$?
: "$out"
ok "check full report: exits 0" "[ $rc = 0 ]"
ok "check full report: closes the fixed findings and keeps F3 open with its reason" "jq -e '(.reviewRounds.findings[0] | .status==\"closed\" and .answer==\"fixed - added aria-label\") and (.reviewRounds.findings[2] | .status==\"open\" and .answer==\"not fixed - leaving the name for now\") and (.reviewRounds.findings[3].status==\"closed\")' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"
rc=0; out=$("$SF/bin/findings.sh" open ENG-1 73 2>&1) || rc=$?
: "$out"
ok "open after check: lists only the still open F3 with its text" "printf '%s\n' \"\$out\" | grep -q '^F3 \[non-blocking\]' && printf '%s\n' \"\$out\" | grep -q 'Prefer clearer variable name' && ! printf '%s\n' \"\$out\" | grep -q '^F1 ' && ! printf '%s\n' \"\$out\" | grep -q '^F4 '"
rc=0; "$SF/bin/findings.sh" check ENG-1 "$T/no-such-report.md" >/dev/null 2>&1 || rc=$?
ok "check missing report file: exits 2" "[ $rc = 2 ]"

echo "--- 5. a third CHANGES_REQUESTED raises one owner question and starts no worker"
claim ENG-5 fix
mkdir -p "$HOME/orca/workspaces/test-app/eng-5-wt"
: > "$SF/logs/factory.jsonl"
printf 'FINDING 1 [blocking]: Alpha finding from round one\n' > "$T/r1.md"
printf 'FINDING 1 [blocking]: Beta finding from round two\n' > "$T/r2.md"
printf 'FINDING 1 [blocking]: Gamma finding from round three\n' > "$T/r3.md"
"$SF/bin/findings.sh" record ENG-5 80 CHANGES_REQUESTED "$T/r1.md" aaaa111 >/dev/null 2>&1
"$SF/bin/findings.sh" record ENG-5 80 CHANGES_REQUESTED "$T/r2.md" bbbb222 >/dev/null 2>&1
ok "after two rounds: stop is still false and no question file exists" "jq -e '.reviewRounds.stop==false and .reviewRounds.ownerQuestionAt==null' '$SF/state/claims/test-app/ENG-5/state.json' >/dev/null && [ ! -f '$SF/tmp/ENG-5-review-rounds-question.md' ]"
rc=0; out=$("$SF/bin/findings.sh" record ENG-5 80 CHANGES_REQUESTED "$T/r3.md" cccc333 2>&1) || rc=$?
: "$out"
ok "third record: exits 0 and prints the summary and STOP line" "[ $rc = 0 ] && printf '%s\n' \"\$out\" | grep -qx 'round=3 findings=1 blocking=1 new=1 repeated=0 changesRequested=3' && printf '%s\n' \"\$out\" | grep -q '^STOP: '"
ok "third record: sets stop and ownerQuestionAt" "jq -e '.reviewRounds.stop==true and (.reviewRounds.ownerQuestionAt|type)==\"string\"' '$SF/state/claims/test-app/ENG-5/state.json' >/dev/null"
ok "third record: writes the question file with the findings of all three rounds" "[ -s '$SF/tmp/ENG-5-review-rounds-question.md' ] && grep -q 'Alpha finding from round one' '$SF/tmp/ENG-5-review-rounds-question.md' && grep -q 'Beta finding from round two' '$SF/tmp/ENG-5-review-rounds-question.md' && grep -q 'Gamma finding from round three' '$SF/tmp/ENG-5-review-rounds-question.md'"
ok "third record: logs review_rounds_stop exactly once" "jq -se '[.[] | select(.event==\"review_rounds_stop\")] | length==1' '$SF/logs/factory.jsonl' >/dev/null"
OQ3=$(field ENG-5 '.reviewRounds.ownerQuestionAt')
: > "$STUB_LOG"
rc=0; out=$("$SF/bin/run.sh" ENG-5 fix stub/model "$T/extra.md" 2>&1) || rc=$?
: "$out"
ok "run.sh fix at the limit: exits 6" "[ $rc = 6 ]"
ok "run.sh fix at the limit: prints STOP and the question file path" "printf '%s\n' \"\$out\" | grep -q 'STOP: ENG-5 is at the review round limit, no fix worker started' && printf '%s\n' \"\$out\" | grep -q 'ENG-5-review-rounds-question.md'"
ok "run.sh fix at the limit: starts no worker" "! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
printf 'FINDING 1 [blocking]: Delta finding from round four\n' > "$T/r4.md"
rc=0; out=$("$SF/bin/findings.sh" record ENG-5 80 CHANGES_REQUESTED "$T/r4.md" dddd444 2>&1) || rc=$?
: "$out"
ok "fourth record: exits 0 and does not raise a second question" "[ $rc = 0 ] && ! printf '%s\n' \"\$out\" | grep -q '^STOP: ' && [ \"\$(field ENG-5 '.reviewRounds.ownerQuestionAt')\" = '$OQ3' ]"
ok "fourth record: review_rounds_stop is still logged once" "jq -se '[.[] | select(.event==\"review_rounds_stop\")] | length==1' '$SF/logs/factory.jsonl' >/dev/null"
ok "fourth record: the question file is not rewritten" "! grep -q 'Delta finding from round four' '$SF/tmp/ENG-5-review-rounds-question.md'"
rc=0; "$SF/bin/findings.sh" resume ENG-5 > "$T/resume.out" 2>&1 || rc=$?
ok "resume: exits 0, prints resumed and clears stop and ownerQuestionAt" "[ $rc = 0 ] && grep -q 'resumed ENG-5' '$T/resume.out' && jq -e '.reviewRounds.stop==false and .reviewRounds.ownerQuestionAt==null' '$SF/state/claims/test-app/ENG-5/state.json' >/dev/null"
ok "resume: logs the resume" "grep -q 'review rounds resumed' '$SF/logs/factory.jsonl'"
: > "$STUB_LOG"
rc=0; "$SF/bin/run.sh" ENG-5 fix stub/model "$T/extra.md" > "$T/run-resume.out" 2>&1 || rc=$?
ok "run.sh fix after resume: starts one worker and exits 0" "[ $rc = 0 ] && grep -q '\"s\":\"fix\"' '$T/run-resume.out' && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ]"

echo "--- 6. the round and finding count are logged per verdict"
claim ENG-6 review
: > "$SF/logs/factory.jsonl"
: > "$STUB_LOG"
cat > "$T/rv1.md" <<'EOF'
FINDING 1 [blocking]: First blocking finding
FINDING 2 [non-blocking]: First non-blocking finding
EOF
cat > "$T/rv2.md" <<'EOF'
FINDING 1 [blocking]: First blocking finding
FINDING 2 [non-blocking]: Brand new second round finding
EOF
rc=0; "$SF/bin/review-comment.sh" ENG-6 90 CHANGES_REQUESTED "$T/rv1.md" "$T/qa.md" reviewer-model qa-model > "$T/rv-out1" 2>&1 || rc=$?
ok "review-comment first verdict: exits 0" "[ $rc = 0 ]"
rc=0; "$SF/bin/review-comment.sh" ENG-6 90 CHANGES_REQUESTED "$T/rv2.md" "$T/qa.md" reviewer-model qa-model > "$T/rv-out2" 2>&1 || rc=$?
ok "review-comment second verdict: exits 0 and echoed the summary" "[ $rc = 0 ] && grep -q '^round=2 findings=2 blocking=1 new=1 repeated=1 changesRequested=2$' '$T/rv-out2'"
ok "review-comment: posts both review comments" "[ \$(grep -c '^gh pr comment ' '$STUB_LOG') = 2 ]"
ok "review-comment: logs one review_verdict line per call" "jq -se '[.[] | select(.event==\"review_verdict\")] | length==2' '$SF/logs/factory.jsonl' >/dev/null"
ok "review-comment: first verdict line has round and finding counts" "jq -se '[.[] | select(.event==\"review_verdict\")][0] | .pr==90 and .verdict==\"CHANGES_REQUESTED\" and .round==1 and .findings==2 and .blocking==1 and .new==2 and .repeated==0 and .changesRequested==1' '$SF/logs/factory.jsonl' >/dev/null"
ok "review-comment: second verdict line has round and finding counts" "jq -se '[.[] | select(.event==\"review_verdict\")][1] | .pr==90 and .verdict==\"CHANGES_REQUESTED\" and .round==2 and .findings==2 and .blocking==1 and .new==1 and .repeated==1 and .changesRequested==2' '$SF/logs/factory.jsonl' >/dev/null"
ok "review-comment: human readable result keeps its prefix and gains the round counts" "jq -r 'select(.event==\"review_verdict\") | .result' '$SF/logs/factory.jsonl' | tail -1 | grep -q 'review and QA comment posted on PR 90, verdict CHANGES_REQUESTED, head aaaaaaa, round 2, findings 2 (1 blocking, 1 new, 1 repeated)'"

echo "--- 7. the reviewer prompts on both routes require the marked finding shape"
claim ENG-7 review
printf 'FINDING 1 [blocking]: Digest context finding from earlier review\n' > "$T/r7.md"
"$SF/bin/findings.sh" record ENG-7 77 CHANGES_REQUESTED "$T/r7.md" eeee555 >/dev/null 2>&1
rc=0; SPEC=$("$SF/bin/stage.sh" ENG-7 review 2>"$T/stage-err7") || rc=$?
ok "worker reviewer prompt: exits 0" "[ $rc = 0 ] && [ -s '$SPEC' ]"
ok "worker reviewer prompt: requires FINDING, [blocking], [non-blocking] and why-missed" "grep -q 'FINDING' '$SPEC' && grep -q '\[blocking\]' '$SPEC' && grep -q '\[non-blocking\]' '$SPEC' && grep -q 'why-missed' '$SPEC'"
ok "worker reviewer prompt: appends the digest of earlier rounds" "grep -q 'Digest context finding from earlier review' '$SPEC'"
export STUB_BODY="$T/review-request-body.md"
rc=0; "$SF/bin/review-stage.sh" start ENG-7 77 > "$T/r7-start.out" 2>&1 || rc=$?
ok "bot reviewer request: start exits 0 and writes a body" "[ $rc = 0 ] && [ -s '$STUB_BODY' ]"
ok "bot reviewer request: requires FINDING, [blocking], [non-blocking] and why-missed" "grep -q 'FINDING' '$STUB_BODY' && grep -q '\[blocking\]' '$STUB_BODY' && grep -q '\[non-blocking\]' '$STUB_BODY' && grep -q 'why-missed' '$STUB_BODY'"
ok "bot reviewer request: appends the digest of earlier rounds" "grep -q 'Digest context finding from earlier review' '$STUB_BODY'"
unset STUB_BODY

echo "--- 8. an unmarked findings file still records count 0 and posts"
claim ENG-8 review
: > "$SF/logs/factory.jsonl"
: > "$STUB_LOG"
printf 'Review prose with no marked finding lines.\n' > "$T/unmarked.md"
rc=0; "$SF/bin/review-comment.sh" ENG-8 88 APPROVED "$T/unmarked.md" "$T/qa.md" reviewer-model qa-model > "$T/rv8.out" 2>&1 || rc=$?
ok "unmarked reply: review-comment exits 0 and posts the comment" "[ $rc = 0 ] && grep -q '^gh pr comment ' '$STUB_LOG'"
ok "unmarked reply: records round 1 with count 0 and no findings" "jq -e '(.reviewRounds.rounds|length)==1 and .reviewRounds.rounds[0].count==0 and (.reviewRounds.findings|length)==0' '$SF/state/claims/test-app/ENG-8/state.json' >/dev/null"
ok "unmarked reply: logs the no marked findings note" "jq -se 'map(select(.issue==\"ENG-8\" and (.result | test(\"reviewer reply has no marked findings\")))) | length==1' '$SF/logs/factory.jsonl' >/dev/null"
ok "unmarked reply: still logs a review_verdict line with findings 0" "jq -se '[.[] | select(.event==\"review_verdict\" and .pr==88)] | length==1 and .[0].findings==0 and .[0].round==1' '$SF/logs/factory.jsonl' >/dev/null"

echo "--- 9. no em dash or en dash in the new script, suite or changed docs"
DASH=$(LC_ALL=C grep -nE $'\xe2\x80\x94|\xe2\x80\x93' "$D/bin/findings.sh" "$D/tests/findings-suite.sh" "$D/docs/PLAYBOOK.md" "$D/docs/GUIDE.md" "$D/ofs/stages/code-review.md" "$D/ofs/stages/remediate.md" "$D/bots/code-reviewer/SOUL.md" "$D/changelog.d/DEV-572.md" 2>/dev/null || true)
if [ -z "$DASH" ]; then
  ok "no added script, test or documentation text contains an em dash or en dash" "[ 1 = 1 ]"
else
  printf '%s\n' "$DASH"
  ok "no added script, test or documentation text contains an em dash or en dash" "[ 1 = 2 ]"
fi

echo; echo "RESULT: $pass passed, $fail failed"; [ "$fail" = 0 ]
