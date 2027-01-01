#!/bin/bash
# shellcheck disable=SC2034,SC2154
# tests/remediate-finish-suite.sh [REPO_DIR]
# Checks at stage fix and finished fixes.
# Stubbed suite for bin/remediate.sh; uses the shared stubs and fixture in tests/remediate-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/remediate-lib.sh"

echo "--- DEV-658 (F2b): failing required checks are a fixable blocker only at stage fix"
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"fail"},{"name":"test","state":"pass"}]' run)
ok "F2b: failing checks start one fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
ok "F2b: the blocker file names the failed check" "grep -q 'failing required checks: build' '$SFT/tmp/ENG-1-fix.md'"
ok "F2b: the attempt is charged" "jq -e '.attempts==1' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 PR 153 (GitHub review thread PRRT_kwDOWSLb787JQqb4): three failing check names, one with a space, are joined with a real \", \", not paste's cycling delimiters"
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"fail"},{"name":"test suite 1","state":"fail"},{"name":"test2","state":"fail"}]' run)
ok "FIXED-THREAD PRRT_kwDOWSLb787JQqb4: the blocker file names all three failed checks joined with a real comma-space, not paste -sd cycling between a comma and a space" "[ $rc = 0 ] && grep -qF 'failing required checks: build, test suite 1, test2' '$SFT/tmp/ENG-1-fix.md'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 (F2): failing checks stay ignored at every other stage"
claim ci-wait 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' run)
ok "F2 other stage: failing checks start no worker and are not reported as a blocker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'report ENG-1 PR 5: no fixable blocker' '$T/log/out'"

echo "--- DEV-658 (F2c): checks still running at stage fix wait and say so"
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$F" "$T/f2c.before"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' run)
ok "F2c: waits on CI and says so, changes nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'waiting on CI' '$T/log/out' && cmp -s '$F' '$T/f2c.before'"

echo "--- DEV-658 (F2e): checks that cannot be read are skipped with a reason, changing nothing"
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$F" "$T/f2e.before"
rc=$(STUB_CHECKS_FAIL=1 run)
ok "F2e: checks unreadable: skip with a reason and change nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'skip ENG-1 PR 5: could not read the required checks' '$T/log/out' && cmp -s '$F' '$T/f2e.before'"

echo "--- DEV-658 PR 153 (F20): checks are judged through checks_by_name/checks_ok, the same per-name newest-run-wins rule bin/merge.sh and bin/merge-queue.sh already use"
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"fail","at":"2020-01-01T00:00:00Z"},{"name":"build","state":"pass","at":"2020-01-02T00:00:00Z"}]' run)
ok "F20: fail then pass for one name (a rerun recovered) is not a blocker, starts no fix worker" "[ $rc = 0 ] && ! grep -q 'failing required checks' '$T/log/out' && jq -e '.stage==\"review\" and .attempts==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass","at":"2020-01-01T00:00:00Z"},{"name":"build","state":"fail","at":"2020-01-02T00:00:00Z"}]' run)
ok "F20: pass then fail for one name (a rerun regressed) is a fixable blocker, starts one fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'failing required checks: build' '$SFT/tmp/ENG-1-fix.md' && jq -e '.attempts==1' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"lint","state":"fail"}]' run)
ok "F20: a failed check that is not required (does not match checksRe) is not a blocker, starts no fix worker" "[ $rc = 0 ] && ! grep -q 'failing required checks' '$T/log/out' && jq -e '.stage==\"review\" and .attempts==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$F" "$T/f20-queued.before"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pending","queued":true}]' run)
ok "F20: queued waits on CI and says so, changes nothing, starts no fix worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'waiting on CI' '$T/log/out' && cmp -s '$F' '$T/f20-queued.before'"

claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$F" "$T/f20-other-pass.before"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"other"}]' run)
ok "FINDING 1 PR 153: a SKIPPED/NEUTRAL/ACTION_REQUIRED/STALE result (state other) beside a pass is not a fixable blocker, starts no fix worker and changes nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'required checks for PR 5 ended without a pass or a failure (test)' '$SFT/logs/factory.jsonl' && cmp -s '$F' '$T/f20-other-pass.before'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"fail"},{"name":"test","state":"other"}]' run)
ok "FINDING 1 PR 153: other beside a fail still starts the fix, naming only the failed check" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -qF 'failing required checks: build.' '$SFT/tmp/ENG-1-fix.md' && jq -e '.attempts==1' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_CHECKS_JSON='[{"name":"build","state":"other"}]' run)
ok "FINDING 1 PR 153: other beside another blocker (an unresolved thread) still starts the fix for that blocker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'unresolved review thread' '$SFT/tmp/ENG-1-fix.md' && jq -e '.attempts==1' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$F" "$T/f20-conflicting.before"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"build","state":"other"}]' run)
ok "FINDING 1 PR 153: conflicting runs with no failure (checks_by_name itself resolves to other) waits, is not a fixable blocker, changes nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'required checks for PR 5 ended without a pass or a failure (build)' '$SFT/logs/factory.jsonl' && cmp -s '$F' '$T/f20-conflicting.before'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$F" "$T/f20-none.before"
rc=$(STUB_CHECKS_JSON='[]' run)
ok "F20: no matching check yet waits on CI and says so, starts no fix worker, no review and no merge" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'waiting on CI' '$T/log/out' && cmp -s '$F' '$T/f20-none.before'"

jq '.repositories["Test App"].requiredCheckCount=2' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$F" "$T/f20-tooFew.before"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' run)
ok "F20: fewer check names than required (right after a push) waits on CI and says so, starts no fix worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'waiting on CI' '$T/log/out' && cmp -s '$F' '$T/f20-tooFew.before'"
jq '.repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"

claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
jq 'del(.repositories["Test App"].checksRe)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
cp "$F" "$T/f20-noconfig.before"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' run)
ok "F20: a missing or invalid repository CI configuration fails closed, skips with a reason and changes nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'skip ENG-1 PR 5: could not read the required checks' '$T/log/out' && cmp -s '$F' '$T/f20-noconfig.before'"
jq '.repositories["Test App"].checksRe="^(build|test)"' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 (F2d): no blocker, checks passed, approved for the current head: continues the merge queue"
claim fix 0
H40=$(printf 'a%.0s' {1..40})
jq --arg h "$H40" '.reviewApproved=true | .reviewPostedHead=$h' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA="$H40" run)
ok "F2d approved: continues the merge queue and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'continued merge queue for ENG-1 PR 5' '$T/log/out'"
ok "F2d approved: charges an attempt the way bin/recover.sh does for an approved review" "jq -e '.attempts==1 and .stage==\"fix\"' '$F' >/dev/null"
# F2d approved backgrounds a real bin/merge.sh with nohup; wait for it to finish and release both the
# claim lock and the pr-5 lock it takes itself (the claim lock alone can release first, with pr-5 held
# longer while merge.sh works), so a later test's own pr-5 busy check is never seen busy by a race with it.
for _i in $(seq 1 50); do
  "$SFT/bin/claimctl.sh" lock ENG-1 >/dev/null 2>&1 && { "$SFT/bin/claimctl.sh" unlock ENG-1 >/dev/null 2>&1; "$SFT/bin/lock.sh" show pr-5 >/dev/null 2>&1 || break; }
  sleep 0.02
done

echo "--- DEV-658 PR 153 (F13): the pull request title is read from the PR row and passed to bin/merge.sh exactly"
claim fix 0
jq --arg h "$H40" '.reviewApproved=true | .reviewPostedHead=$h' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(jq -nc --argjson n 5 --arg b factory/ENG-1 --argjson l '[]' --arg m clean --arg t 'fix: the actual pull request title' '{number:$n,headBranch:$b,labels:$l,mergeable:$m,title:$t}')]"
cp "$SFT/bin/merge.sh" "$T/merge.sh.real"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge.sh args: $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA="$H40" run)
for _i in $(seq 1 50); do grep -qF "merge.sh args: ENG-1 5" "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
cp "$T/merge.sh.real" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
ok "F13: merge.sh is started with the exact PR row title as the squash subject" "[ $rc = 0 ] && grep -qF \"merge.sh args: ENG-1 5 fix: the actual pull request title (#5)\" '$STUB_LOG' && jq -e '.attempts==1 and .stage==\"fix\"' '$F' >/dev/null"

echo "--- DEV-658 PR 153 (F13): an unreadable pull request title skips instead of starting bin/merge.sh with a blank subject"
claim fix 0
jq --arg h "$H40" '.reviewApproved=true | .reviewPostedHead=$h' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(jq -nc --argjson n 5 --arg b factory/ENG-1 --argjson l '[]' --arg m clean '{number:$n,headBranch:$b,labels:$l,mergeable:$m,title:null}')]"
cp "$F" "$T/f13-title.before"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA="$H40" run)
ok "F13: an unreadable title skips, starts no merge.sh and changes nothing" "[ $rc = 0 ] && grep -q 'skip ENG-1 PR 5: could not read the pull request title, not continuing the merge queue' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && cmp -s '$F' '$T/f13-title.before'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 (F2d): no blocker, checks passed, no approval for the current head: starts a review worker"
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' run)
ok "F2d no approval: starts a review worker and moves the claim to stage review" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"review\"' '$F' >/dev/null"
ok "F2d no approval: the fix attempt is not charged" "jq -e '.attempts==0' '$F' >/dev/null"

echo "--- DEV-658 PR 153 (F14): the finished-fix review start uses stageRouting.codeReviewer, bot route"
jq '.stageRouting.codeReviewer="bot"' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
cp "$SFT/bin/review-stage.sh" "$T/review-stage.sh.real"
rs_stub() { # EXIT_CODE
  cat > "$SFT/bin/review-stage.sh" <<EOS
#!/bin/bash
printf '%s\n' "review-stage.sh args: \$*" >> "\$STUB_LOG"
exit $1
EOS
  chmod +x "$SFT/bin/review-stage.sh"
}
rs_stub 0
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' run)
ok "F14 bot route exit 0: requests a bot review via review-stage.sh start, starts no worker and charges no attempt" "[ $rc = 0 ] && grep -qF 'review-stage.sh args: start ENG-1 5' '$STUB_LOG' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'requested bot review for ENG-1 PR 5' '$T/log/out' && jq -e '.attempts==0 and .stage==\"fix\"' '$F' >/dev/null"
rs_stub 2
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' run)
ok "F14 bot route exit 2 (conflict): skips, retries next sweep, charges no attempt" "[ $rc = 0 ] && grep -q 'skip ENG-1 PR 5: bot review refused, PR conflicts with' '$T/log/out' && jq -e '.attempts==0 and .stage==\"fix\"' '$F' >/dev/null"
rs_stub 5
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' run)
ok "F14 bot route exit 5 (busy): skips, retries next sweep, charges no attempt" "[ $rc = 0 ] && grep -q 'skip ENG-1 PR 5: bot review busy' '$T/log/out' && jq -e '.attempts==0 and .stage==\"fix\"' '$F' >/dev/null"
rs_stub 6
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' run)
ok "F14 bot route exit 6 (review round limit): parks onHold, like the worker route, charges no attempt" "[ $rc = 0 ] && grep -q 'bot review at the review round limit' '$T/log/out' && jq -e '.onHold==true and .attempts==0 and .stage==\"fix\"' '$F' >/dev/null"
rs_stub 7
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' run)
ok "F14 bot route exit 7 (start mark in progress): leaves the claim active, charges no attempt" "[ $rc = 0 ] && grep -q 'bot review start result unknown' '$T/log/out' && jq -e '.attempts==0 and .stage==\"fix\"' '$F' >/dev/null"
rs_stub 1
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' run)
ok "F14 bot route exit 1 (clear failure): charges one attempt, the same as a failed worker review start" "[ $rc = 0 ] && grep -q 'failed to request a bot review for ENG-1 PR 5' '$T/log/out' && jq -e '.attempts==1 and .stage==\"fix\"' '$F' >/dev/null"
rs_stub 0
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(FACTORY_SCRIPT_START=1 STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 run)
ok "bot route script start: leaves the bot review request to a session instead of starting it from the health sweep" "[ $rc = 0 ] && ! grep -q 'review-stage.sh args' '$STUB_LOG' && grep -q '^bot-review ENG-1 PR 5 project=Test App: ' '$T/log/out' && grep -q 'bot review left to a session because a script-started request would lose its reply' '$SFT/logs/factory.jsonl' && jq -e '.attempts==0 and .stage==\"fix\"' '$F' >/dev/null"
cp "$T/review-stage.sh.real" "$SFT/bin/review-stage.sh"; chmod +x "$SFT/bin/review-stage.sh"

echo "--- DEV-816 F36: a script-started bot review request applies the round start record when the session starts the review"
claim fix 3
jq '.clashRounds=1 | .dispatchId="disp-hand" | .dispatchStage="fix" | .reviewApproved=false |
    .clashCountedHead="oldhead" | .staleReviewPending=true | .pendingStaleReviewHead="def456" |
    .pendingStaleReviewPr="5"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(FACTORY_SCRIPT_START=1 STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F36 setup: script-started hand clash bot review request reaches a session with a pending round start record" "[ $rc = 0 ] && grep -q '^bot-review ENG-1 PR 5 project=Test App: ' '$T/log/out' && jq -e '.stage==\"fix\" and .roundStartPending.head==\"def456\" and .roundStartPending.pr==\"5\" and .roundStartPending.writeClash==true and .roundStartPending.clashDispatch==\"disp-hand\" and .clashCountedHead==\"oldhead\" and .staleReviewPending==true' '$F' >/dev/null"
reset_env
GH_TRY_FAST=1 FACTORY_PROJECT="Test App" "$SFT/bin/review-stage.sh" start ENG-1 5 > "$T/log/f36-review-start" 2>&1; rrc=$?
ok "F36: the session's real review-stage.sh start applies the round start record and spends clashCountedHead" "[ $rrc = 0 ] && jq -e '.stage==\"review\" and .reviewRoute==\"bot\" and .botHead==\"def456\" and .staleReviewStartedHead==\"def456\" and .staleReviewStartedPr==\"5\" and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-hand\" and (has(\"clashCountedHead\")|not) and (has(\"roundStartPending\")|not)' '$F' >/dev/null"
jq '.botSentAt="2020-01-01T00:00:00Z"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F36: a later sweep past botReplyTimeoutMinutes sees the review for this head running, asks no owner and adds no needs-human" "[ $rc = 0 ] && grep -q 'review for head def456 is running' '$T/log/out' && ! grep -q 'orca linear comment add' '$STUB_LOG' && ! grep -q 'orca linear label add ENG-1 --label needs-human' '$STUB_LOG' && jq -e '.attempts==3 and (.ownerAskedAt // null)==null and .needsHuman != true' '$F' >/dev/null"

# A later hand-started fix on the same head must not be counted as another clash round now that the proof is spent.
jq '.stage="fix" | .dispatchStage="fix" | .dispatchId="disp-later" | .reviewApproved=false |
    del(.reviewRoute, .botSentAt, .botHead, .reviewPostedHead, .reviewPostedAt, .lastFixRoundKind, .lastFixRoundDispatch,
        .staleReviewPending, .staleReviewStartedHead, .staleReviewStartedPr, .roundStartPending)' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F36: a later hand fix is not counted as a clash round once the proof was spent by the started bot review" "[ $rc = 0 ] && grep -q 'orca linear comment add ENG-1' '$STUB_LOG' && grep -q 'orca linear label add ENG-1 --label needs-human' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashRounds==1 and (has(\"clashCountedHead\")|not)' '$F' >/dev/null && ! grep -q 'moved ENG-1 to stage review' '$T/log/out'"
cp "$T/review-stage.sh.real" "$SFT/bin/review-stage.sh"; chmod +x "$SFT/bin/review-stage.sh"
jq 'del(.stageRouting.codeReviewer)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 PR 153 (F15): a fix that died before pushing restarts the fix instead of a new review of the unchanged head"
claim review 0
jq '.reviewApproved=false | .reviewPostedHead="def456"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "F15: unaddressed factory review findings for the unchanged head is a fixable blocker, starts a fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1' '$F' >/dev/null && grep -q 'unaddressed factory review findings for the current head' '$T/log/out'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 PR 153 (F15): a reviewPostedHead left over from before a later push is not treated as unaddressed"
claim review 0
jq '.reviewApproved=false | .reviewPostedHead="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "F15: a reviewPostedHead for an earlier head is not a blocker, since the PR moved on since" "[ $rc = 0 ] && ! grep -q 'unaddressed factory review findings' '$T/log/out' && grep -q 'no fixable blocker' '$T/log/out'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1


echo "--- DEV-658 PR 153 (F17): a finished fix on an unchanged head goes to review with no fix start and no attempt charged (bot route, two sweeps)"
jq '.stageRouting.codeReviewer="bot"' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
rs_stub 0
claim fix 0
jq --argjson rr "$(f17_rounds "[$F17_FINDING_ANSWERED]" "[$F17_ROUND_1]")" \
  '.dispatchId="disp-f17-bot" | .dispatchStage="fix" | .reviewApproved=false | .reviewPostedHead="def456" | .reviewRounds=$rr' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
ok "F17 bot route sweep 1: a finished fix (every open finding answered) requests a bot review instead of restarting it" "[ $rc = 0 ] && grep -qF 'review-stage.sh args: start ENG-1 5' '$STUB_LOG' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'requested bot review for ENG-1 PR 5' '$T/log/out' && jq -e '.attempts==0 and .stage==\"fix\" and .dispatchId==\"disp-f17-bot\"' '$F' >/dev/null"
jq --arg n "$(date -u +%FT%TZ)" '.stage="review" | .reviewRoute="bot" | .botSentAt=$n | del(.reviewPostedHead, .reviewPostedAt) | .reviewApproved=false' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
cp "$F" "$T/f17-bot-sweep2.before"
rc=$(STUB_WORKER_SHOW_STATE=succeeded run)
ok "F17 bot route sweep 2: the bot review already in flight is left running, no fix restart and no attempt charged" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'bot review running' '$T/log/out' && cmp -s '$F' '$T/f17-bot-sweep2.before'"
cp "$T/review-stage.sh.real" "$SFT/bin/review-stage.sh"; chmod +x "$SFT/bin/review-stage.sh"
jq 'del(.stageRouting.codeReviewer)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 PR 153 (F17): a finished fix on an unchanged head goes to review with no fix start and no attempt charged (worker route, two sweeps)"
claim fix 0
jq --argjson rr "$(f17_rounds "[$F17_FINDING_ANSWERED]" "[$F17_ROUND_1]")" \
  '.dispatchId="disp-f17-worker" | .dispatchStage="fix" | .reviewApproved=false | .reviewPostedHead="def456" | .reviewRounds=$rr' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
ok "F17 worker route sweep 1: a finished fix starts a review worker instead of restarting it, no attempt charged" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"review\" and .attempts==0' '$F' >/dev/null"
rc=$(STUB_WORKER_SHOW_STATE=succeeded STUB_WORKER_LIVE=1 run)
ok "F17 worker route sweep 2: the review worker already in flight is left running, no fix restart and no attempt charged" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'is live or its status could not be confirmed' '$T/log/out' && jq -e '.attempts==0 and .stage==\"review\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 PR 153 (F17): a dead fix at stage fix (not only at stage review) starts again"
claim fix 0
jq --argjson rr "$(f17_rounds "[$F17_UNANSWERED]" "[$F17_ROUND_1]")" \
  '.dispatchId="disp-f17-dead" | .dispatchStage="fix" | .reviewApproved=false | .reviewPostedHead="def456" | .reviewRounds=$rr' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_WORKER_SHOW_STATE=failed run)
ok "F17: a fix dispatch that settled failed is a dead fix, restarts it" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1' '$F' >/dev/null && grep -q 'unaddressed factory review findings for the current head' '$T/log/out'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 PR 153 (F17): a stale answer left on a finding this round never touched does not make a dead fix look finished"
claim fix 0
jq --argjson rr "$(f17_rounds "[$F17_STALE, $F17_FRESH_UNANSWERED]" "[$F17_ROUND_1, $F17_ROUND_2]")" \
  '.dispatchId="disp-f17-stale" | .dispatchStage="fix" | .reviewApproved=false | .reviewPostedHead="def456" | .reviewPostedAt="2020-01-03T00:00:00Z" | .reviewRounds=$rr' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_WORKER_SHOW_STATE=succeeded STUB_WORKER_SHOW_COMPLETED="2020-01-02T12:00:00Z" run)
ok "F17: a succeeded fix dispatch with one still-unanswered finding this round is not finished, restarts the fix" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1' '$F' >/dev/null && grep -q 'unaddressed factory review findings for the current head' '$T/log/out'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 PR 153 (F17): a succeeded fix dispatch that completed after the posted review is finished even with null answers (the Factory Lead chat never ran bin/findings.sh check)"
claim fix 0
jq --argjson rr "$(f17_rounds "[$F17_UNANSWERED]" "[$F17_ROUND_1]")" \
  '.dispatchId="disp-f17-after" | .dispatchStage="fix" | .reviewApproved=false | .reviewPostedHead="def456" | .reviewPostedAt="2020-02-01T00:00:00Z" | .reviewRounds=$rr' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded STUB_WORKER_SHOW_COMPLETED="2020-02-02T00:00:00Z" run)
ok "F17: completed after the review, null answers: finished, goes to review with no fix start and no attempt charged" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"review\" and .attempts==0' '$F' >/dev/null && ! grep -q 'unaddressed factory review findings for the current head' '$T/log/out'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 PR 153 (F17): a succeeded fix dispatch that completed before the posted review is an earlier, unrelated run with null answers, restarts the fix"
claim fix 0
jq --argjson rr "$(f17_rounds "[$F17_UNANSWERED]" "[$F17_ROUND_1]")" \
  '.dispatchId="disp-f17-before" | .dispatchStage="fix" | .reviewApproved=false | .reviewPostedHead="def456" | .reviewPostedAt="2020-02-01T00:00:00Z" | .reviewRounds=$rr' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_WORKER_SHOW_STATE=succeeded STUB_WORKER_SHOW_COMPLETED="2020-01-15T00:00:00Z" run)
ok "F17: completed before the review, null answers: an earlier dispatch, restarts the fix" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1' '$F' >/dev/null && grep -q 'unaddressed factory review findings for the current head' '$T/log/out'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 PR 153 (F17): a missing completion time with null answers changes nothing and charges nothing, retried next sweep"
claim fix 0
jq --argjson rr "$(f17_rounds "[$F17_UNANSWERED]" "[$F17_ROUND_1]")" \
  '.dispatchId="disp-f17-notime" | .dispatchStage="fix" | .reviewApproved=false | .reviewPostedHead="def456" | .reviewPostedAt="2020-02-01T00:00:00Z" | .reviewRounds=$rr' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$F" "$T/f17-notime.before"
rc=$(STUB_WORKER_SHOW_STATE=succeeded run)
ok "F17: a succeeded dispatch with no readable completion time and null answers skips, starts no worker and changes nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'skip ENG-1 PR 5: could not confirm whether fix dispatch disp-f17-notime finished before or after the posted review' '$T/log/out' && cmp -s '$F' '$T/f17-notime.before'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 PR 153 (F17): an unreadable fix dispatch outcome changes nothing and charges nothing, retried next sweep"
claim fix 0
jq --argjson rr "$(f17_rounds "[$F17_FINDING_ANSWERED]" "[$F17_ROUND_1]")" \
  '.dispatchId="disp-f17-unreadable" | .dispatchStage="fix" | .reviewApproved=false | .reviewPostedHead="def456" | .reviewRounds=$rr' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$F" "$T/f17-unreadable.before"
rc=$(STUB_WORKER_SHOW_FAIL_AFTER=1 run)
ok "F17: an unreadable dispatch outcome skips, starts no worker and changes nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'skip ENG-1 PR 5: could not confirm the outcome of fix dispatch disp-f17-unreadable' '$T/log/out' && cmp -s '$F' '$T/f17-unreadable.before'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 PR 153 (F17): the claim at stage review with a review just posted still starts a fix as normal"
claim review 0
jq --argjson rr "$(f17_rounds "[$F17_UNANSWERED]" "[$F17_ROUND_1]")" '.reviewApproved=false | .reviewPostedHead="def456" | .reviewRounds=$rr' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "F17: a review just posted for the current head (no fix attempted yet) is unaffected, still starts a fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 PR 153 (F17): the blocker has no business at any other stage, so it is limited to stage fix and review"
claim awaiting-approval 0
jq --argjson rr "$(f17_rounds "[$F17_FINDING_ANSWERED]" "[$F17_ROUND_1]")" '.reviewApproved=false | .reviewPostedHead="def456" | .reviewRounds=$rr' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$F" "$T/f17-other-stage.before"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "F17: stage awaiting-approval with the same reviewApproved/reviewPostedHead pattern is not read as this blocker, no fix start, claim unchanged" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'unaddressed factory review findings' '$T/log/out' && grep -q 'no fixable blocker' '$T/log/out' && cmp -s '$F' '$T/f17-other-stage.before'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 (F9): a finished fix at the attempts cap approved for the current head asks the owner instead of continuing the merge queue"
claim fix 2
H40=$(printf 'a%.0s' {1..40})
jq --arg h "$H40" '.reviewApproved=true | .reviewPostedHead=$h' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA="$H40" run)
ok "exits 0 and starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'continued merge queue' '$T/log/out'"
ok "the owner is asked once instead" "[ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ]"
ok "ownerAskedAt is recorded and attempts stay at the cap" "jq -e '.ownerAskedAt != null and .attempts==2 and .stage==\"fix\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 (F9): a finished fix at the attempts cap with no approval asks the owner instead of starting a review worker"
claim fix 2
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' run)
ok "exits 0 and starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the owner is asked once and the claim stays at stage fix" "[ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\"' '$F' >/dev/null"
ok "ownerAskedAt is recorded and attempts stay at the cap" "jq -e '.ownerAskedAt != null and .attempts==2' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 (F9): a review start that fails clearly charges one attempt, so repeated failures reach the owner"
claim fix 1
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
printf '#!/bin/bash\nexit 1\n' > "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "exits 0 and reports the failed review start" "[ $rc = 0 ] && grep -q 'failed to start a review worker for ENG-1 PR 5 after a finished fix' '$T/log/out'"
ok "the clear failure charges one attempt, reaching the cap" "jq -e '.attempts==2 and .stage==\"fix\"' '$F' >/dev/null"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' run)
ok "exits 0 and starts nothing on the next sweep" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the owner is asked once attempts reach the cap" "[ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && jq -e '.ownerAskedAt != null and .attempts==2' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 (F12): the finished-fix review start at the review round limit is parked onHold, like the fix path and release-holds.sh"
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
printf '#!/bin/bash\nexit 6\n' > "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "exits 0 and reports the review round limit" "[ $rc = 0 ] && grep -q 'stage review at the review round limit' '$T/log/out'"
ok "the claim is parked onHold, like the fix path and release-holds.sh" "jq -e '.onHold==true and .stage==\"fix\" and .attempts==0' '$F' >/dev/null"
ok "the park is logged" "grep -q 'stage review at the review round limit after a finished fix; no worker started (owner question open)' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 (F10): a finished fix waiting for automated reviews is skipped, not rerun, before the attempts cap"
claim fix 0
H40=$(printf 'a%.0s' {1..40})
jq --arg h "$H40" '.reviewApproved=true | .reviewPostedHead=$h' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/merge.sh" "$T/merge.sh.real"
cat > "$SFT/bin/merge.sh" <<EOS
#!/bin/bash
"$SFT/bin/claimctl.sh" set-field "\$1" reviewWaitUntil "\$(( \$(date -u +%s) + 600 ))"
exit 7
EOS
chmod +x "$SFT/bin/merge.sh"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA="$H40" run)
for _i in $(seq 1 50); do jq -e '(.reviewWaitUntil|type)=="number"' "$F" >/dev/null 2>&1 && break; sleep 0.02; done
ok "sweep 1: continues the merge queue and the stand-in merge.sh sets reviewWaitUntil" "[ $rc = 0 ] && grep -q 'continued merge queue for ENG-1 PR 5' '$T/log/out' && jq -e '(.reviewWaitUntil|type)==\"number\" and .attempts==1' '$F' >/dev/null"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA="$H40" run)
ok "sweep 2: reviewWaitUntil skips the claim before the cap, charges no attempt, reruns no merge" "[ $rc = 0 ] && grep -q 'skip ENG-1 PR 5: waiting for automated reviews' '$T/log/out' && ! grep -q 'continued merge queue' '$T/log/out' && jq -e '.attempts==1' '$F' >/dev/null"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA="$H40" run)
ok "sweep 3: still skipped, one merge run total across all three sweeps, no owner question" "[ $rc = 0 ] && grep -q 'skip ENG-1 PR 5: waiting for automated reviews' '$T/log/out' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 0 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 0 ] && jq -e '.attempts==1 and ((.ownerAskedAt//null)==null)' '$F' >/dev/null"
cp "$T/merge.sh.real" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1


echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
