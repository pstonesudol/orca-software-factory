#!/bin/bash
# tests/review-trial-suite.sh [REPO_DIR]
# Tests for bin/review-trial.sh: gate, hold, discard, complete, count, record-off-cycle and
# resume, the factory-wide state file, the first-ten trial and stop rules. Uses a fake HOME,
# stub gh/orca and a temporary git repository; never touches the network.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-review-trial.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$*" in
  "pr view "*) echo '{"headSha":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}'; exit 0;;
  "pr diff"*) echo "diff --git a/file b/file"; exit 0;;
  "pr comment"*)
    if [ -n "${STUB_COMMENT_LOCK_LOG:-}" ]; then
      if [ -d "$HOME/.orca/software-factory/state/short-review.lock" ]; then
        echo held >> "$STUB_COMMENT_LOCK_LOG"
      else
        echo free >> "$STUB_COMMENT_LOCK_LOG"
      fi
    fi
    if [ -n "${STUB_COMMENT_SLEEP:-}" ]; then sleep "$STUB_COMMENT_SLEEP"; fi
    exit 0;;
esac
exit 0
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
if [ -n "${STUB_LINEAR_MARK:-}" ] && [ "$1 $2" = "linear comment" ]; then : > "$STUB_LINEAR_MARK"; fi
if [ -n "${STUB_LINEAR_LOCK_LOG:-}" ] && [ "$1 $2" = "linear comment" ]; then
  if [ -d "$HOME/.orca/software-factory/state/short-review.lock" ]; then
    echo held >> "$STUB_LINEAR_LOCK_LOG"
  else
    echo free >> "$STUB_LINEAR_LOCK_LOG"
  fi
fi
if [ -n "${STUB_LINEAR_SLEEP:-}" ] && [ "$1 $2" = "linear comment" ]; then sleep "$STUB_LINEAR_SLEEP"; fi
[ "${STUB_LINEAR_FAIL:-0}" = 1 ] && exit 1
exit 0
EOS
REAL_MV=$(command -v mv) || REAL_MV=/bin/mv
cat > "$T/stub/mv" <<EOS
#!/bin/bash
if [ -n "\${STUB_MV_FAIL_TARGET:-}" ]; then
  last=""
  for a in "\$@"; do last=\$a; done
  case "\$last" in *"\$STUB_MV_FAIL_TARGET") exit 1;; esac
fi
exec "$REAL_MV" "\$@"
EOS
chmod +x "$T/stub/"*
export STUB_LOG="$T/calls"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
git init -q -b main "$T/co"
git -C "$T/co" -c user.email=factory@example.com -c user.name="Software Factory" commit -q --allow-empty -m init
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null >/dev/null 2>&1
SF="$HOME/.orca/software-factory"
jq '.enabled=true | .review.shortReview.enabled=true | .review.shortReview.maxChangedLines=100 | .review.shortReview.trialCount=10' "$SF/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SF/intake-policy.json"
mkdir -p "$SF/state" "$SF/state/claims/test-app" "$SF/tmp"
STATE="$SF/state/short-review.json"
printf 'QA: PASS\nAC1: tests pass\n' > "$T/qa.md"
printf 'FINDING 1 [non-blocking]: minor note\n' > "$T/f-short-ok.md"
printf 'FINDING 1 [blocking]: companion blocking finding\n' > "$T/f-blocking.md"
printf 'FINDING 1 [blocking]: short blocking finding\n' > "$T/f-short-cr.md"
CLAIM_HEAD=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
CLAIM_BASE=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
new_claim() { # KEY [EXTRA_JQ]
  local k=$1 extra=${2:-}
  mkdir -p "$SF/state/claims/test-app/$k"
  jq -n --arg k "$k" --arg h "$CLAIM_HEAD" --arg b "$CLAIM_BASE" '
    {issue:$k,stage:"review",reviewApproved:false,reviewMode:"short",reviewScopeHead:$h,reviewShortBase:$b,
     reviewRounds:{pr:9,rounds:[{round:1,verdict:"APPROVED",head:$b}],findings:[]}}' > "$SF/state/claims/test-app/$k/state.json"
  if [ -n "$extra" ]; then
    jq "$extra" "$SF/state/claims/test-app/$k/state.json" > "$T/c.tmp" && mv "$T/c.tmp" "$SF/state/claims/test-app/$k/state.json"
  fi
}
cf() { printf '%s\n' "$SF/state/claims/test-app/$1/state.json"; }
reset_state() { rm -f "$STATE"; }
write_state() { printf '%s\n' "$1" > "$STATE"; }
state_field() { jq -r "$1" "$STATE" 2>/dev/null; }
comment_count() { grep -c '^gh pr comment ' "$STUB_LOG" 2>/dev/null || true; }

echo "--- gate: hold, alone, discard"
jq '.review.shortReview.trialCount=2' "$SF/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SF/intake-policy.json"
reset_state
out=$("$SF/bin/review-trial.sh" gate G1 "$CLAIM_HEAD" 2>&1)
ok "gate with no state file is hold from fresh zero state" "[ \"\$out\" = hold ] && [ ! -e '$STATE' ]"
write_state '{"shortReviewsUsed":1,"missesTotal":0,"sameMisses":{},"stopped":false,"stoppedReason":null,"stoppedAt":null,"scopes":[]}'
out=$("$SF/bin/review-trial.sh" gate G1 "$CLAIM_HEAD" 2>&1)
ok "gate below the trial count is hold" "[ \"\$out\" = hold ]"
write_state '{"shortReviewsUsed":2,"missesTotal":0,"sameMisses":{},"stopped":false,"stoppedReason":null,"stoppedAt":null,"scopes":[]}'
out=$("$SF/bin/review-trial.sh" gate G1 "$CLAIM_HEAD" 2>&1)
ok "gate at the trial count is alone" "[ \"\$out\" = alone ]"
write_state '{"shortReviewsUsed":0,"missesTotal":0,"sameMisses":{},"stopped":true,"stoppedReason":"two-misses","stoppedAt":"2026-01-01T00:00:00Z","scopes":[]}'
out=$("$SF/bin/review-trial.sh" gate G1 "$CLAIM_HEAD" 2>&1)
ok "gate while stopped is discard" "[ \"\$out\" = discard ]"
write_state 'not json'
out=$("$SF/bin/review-trial.sh" gate G1 "$CLAIM_HEAD" 2>&1)
ok "gate on a malformed state file is discard and leaves it unchanged" "[ \"\$out\" = discard ] && [ \"\$(cat '$STATE')\" = 'not json' ]"
write_state '{"shortReviewsUsed":0,"missesTotal":0,"sameMisses":{},"stopped":false,"stoppedReason":null,"stoppedAt":null,"scopes":[]}'
out=$("$SF/bin/review-trial.sh" gate G1 "$CLAIM_HEAD" "NEEDS-FULL" 2>&1)
ok "gate with SCOPE NEEDS-FULL is discard" "[ \"\$out\" = discard ]"
jq '.review.shortReview.enabled=false' "$SF/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SF/intake-policy.json"
out=$("$SF/bin/review-trial.sh" gate G1 "$CLAIM_HEAD" 2>&1)
ok "gate with the feature switched off is discard" "[ \"\$out\" = discard ]"
jq '.review.shortReview.enabled=true | .review.shortReview.trialCount=10' "$SF/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SF/intake-policy.json"
reset_state

echo "--- hold writes a held verdict without posting and without a round"
new_claim H1
: > "$STUB_LOG"
rc=0; out=$("$SF/bin/review-trial.sh" hold H1 9 "$CLAIM_HEAD" APPROVED "$T/f-short-ok.md" 2>&1) || rc=$?
ok "hold exits 8 and prints SHORT-HELD with the next step" "[ $rc = 8 ] && printf '%s\n' \"\$out\" | grep -q '^SHORT-HELD' && printf '%s\n' \"\$out\" | grep -q 'companion full review'"
ok "hold writes the verdict and findings to the short verdict file" "[ -s '$SF/tmp/H1-short-verdict.md' ] && grep -q 'APPROVED' '$SF/tmp/H1-short-verdict.md' && grep -q 'minor note' '$SF/tmp/H1-short-verdict.md'"
ok "hold records shortReviewPending on the claim" "jq -e --arg h '$CLAIM_HEAD' --arg b '$CLAIM_BASE' '.shortReviewPending.head==\$h and .shortReviewPending.shortBase==\$b and .shortReviewPending.verdict==\"APPROVED\" and .shortReviewPending.findingsFile==\"'$SF'/tmp/H1-short-verdict.md\"' \"\$(cf H1)\" >/dev/null"
ok "hold posts nothing, sets no approval or posted head and records no round" "[ \"\$(comment_count)\" = 0 ] && jq -e '(.reviewApproved // false)==false and (.reviewPostedHead // null)==null and ((.reviewRounds.rounds|length)==1)' \"\$(cf H1)\" >/dev/null"

echo "--- complete the four verdict pairs with one comment and one round each"
pair_case() { # NAME SHORT_VERDICT SHORT_FINDINGS COMPANION_VERDICT COMPANION_FINDINGS EXPECTED EXPECTED_MODE
  local name=$1 sv=$2 sf=$3 cv=$4 cf=$5 exp=$6 mode=$7 key="P-$1"
  reset_state
  new_claim "$key"
  : > "$STUB_LOG"
  rc=0; "$SF/bin/review-trial.sh" hold "$key" 9 "$CLAIM_HEAD" "$sv" "$sf" >/dev/null 2>&1 || rc=$?
  rc=0; out=$("$SF/bin/review-trial.sh" complete "$key" 9 "$CLAIM_HEAD" "$cv" "$cf" "$T/qa.md" reviewer qa 2>&1) || rc=$?
  printf '%s\n' "$out" > "$T/complete-$1.out"
  local want_rc=0; [ "$exp" = APPROVED ] && want_rc=0 || want_rc=3
  ok "complete $name: effective $exp exits $want_rc" "[ $rc = $want_rc ]"
  ok "complete $name: posts exactly one comment with mode $mode" "[ \"\$(comment_count)\" = 1 ] && grep -q 'mode=$mode' '$SF/tmp/review-comment-$key-9.md'"
  ok "complete $name: records one round with effective verdict and both verdicts" "jq -e --arg v '$exp' --arg sv '$sv' --arg cv '$cv' '(.reviewRounds.rounds|length)==2 and .reviewRounds.rounds[-1].verdict==\$v and .reviewRounds.rounds[-1].shortVerdict==\$sv and .reviewRounds.rounds[-1].fullVerdict==\$cv' \"\$(cf $key)\" >/dev/null"
  ok "complete $name: cleans shortReviewPending and reviewShortBase" "jq -e '(has(\"shortReviewPending\")|not) and (has(\"reviewShortBase\")|not)' \"\$(cf $key)\" >/dev/null"
  ok "complete $name: increments shortReviewsUsed once" "[ \"\$(state_field '.shortReviewsUsed')\" = 1 ]"
}
pair_case ok1 APPROVED "$T/f-short-ok.md" APPROVED "$T/f-short-ok.md" APPROVED short
pair_case apcr APPROVED "$T/f-short-ok.md" CHANGES_REQUESTED "$T/f-blocking.md" CHANGES_REQUESTED short
ok "short APPROVED plus companion CHANGES_REQUESTED records a miss and writes the owner report" "[ \"\$(state_field '.missesTotal')\" = 1 ] && ls '$SF/tmp'/P-apcr-short-review-miss-*.md >/dev/null 2>&1 && grep -q 'companion blocking finding' '$SF/tmp'/P-apcr-short-review-miss-*.md && grep -q '^Authored by AI$' '$SF/tmp'/P-apcr-short-review-miss-*.md"
ok "the companion miss report is delivered to the owner as a Linear comment" "grep -q '^orca linear comment add P-apcr --body-file ' '$STUB_LOG'"
ok "the companion miss is named in the PR comment and command output" "grep -q '^Short review miss: the short review approved' '$SF/tmp/review-comment-P-apcr-9.md' && grep -q '^MISS: short review approved' '$T/complete-apcr.out' && grep -q 'owner report delivered' '$T/complete-apcr.out'"
pair_case crap CHANGES_REQUESTED "$T/f-short-cr.md" APPROVED "$T/f-short-ok.md" CHANGES_REQUESTED short
ok "short CHANGES_REQUESTED plus companion APPROVED records one CHANGES_REQUESTED round" "jq -e '[.reviewRounds.rounds[]|select(.verdict==\"CHANGES_REQUESTED\")]|length==1' \"\$(cf P-crap)\" >/dev/null"
pair_case crcr CHANGES_REQUESTED "$T/f-short-cr.md" CHANGES_REQUESTED "$T/f-blocking.md" CHANGES_REQUESTED short

echo "--- a companion with only minor findings is not a miss"
reset_state
new_claim MINOR1
printf 'FINDING 1 [non-blocking]: Companion minor note\n' > "$T/f-companion-minor.md"
: > "$STUB_LOG"
"$SF/bin/review-trial.sh" hold MINOR1 9 "$CLAIM_HEAD" APPROVED "$T/f-short-ok.md" >/dev/null 2>&1 || true
rc=0; "$SF/bin/review-trial.sh" complete MINOR1 9 "$CLAIM_HEAD" CHANGES_REQUESTED "$T/f-companion-minor.md" "$T/qa.md" reviewer qa > "$T/complete-minor1.out" 2>&1 || rc=$?
ok "companion CHANGES_REQUESTED with only non-blocking findings exits 3 without a miss" "[ $rc = 3 ] && [ \"\$(comment_count)\" = 1 ] && grep -q 'verdict=CHANGES_REQUESTED mode=short' '$SF/tmp/review-comment-MINOR1-9.md' && ! grep -q '^Short review miss:' '$SF/tmp/review-comment-MINOR1-9.md' && [ \"\$(state_field '.missesTotal')\" = 0 ] && [ \"\$(state_field '.shortReviewsUsed')\" = 1 ] && ! ls '$SF/tmp'/MINOR1-short-review-miss-*.md >/dev/null 2>&1 && ! grep -q '^orca linear comment add MINOR1 ' '$STUB_LOG' && ! grep -q '^MISS:' '$T/complete-minor1.out'"
new_claim MINOR2
printf 'FINDING 1 [non-blocking]: Second companion minor note\n' > "$T/f-companion-minor2.md"
: > "$STUB_LOG"
"$SF/bin/review-trial.sh" hold MINOR2 9 "$CLAIM_HEAD" APPROVED "$T/f-short-ok.md" >/dev/null 2>&1 || true
rc=0; "$SF/bin/review-trial.sh" complete MINOR2 9 "$CLAIM_HEAD" CHANGES_REQUESTED "$T/f-companion-minor2.md" "$T/qa.md" reviewer qa > "$T/complete-minor2.out" 2>&1 || rc=$?
ok "a second minor-only companion leaves short reviews running" "[ $rc = 3 ] && [ \"\$(state_field '.missesTotal')\" = 0 ] && [ \"\$(state_field '.stopped')\" = false ] && [ \"\$(state_field '.shortReviewsUsed')\" = 2 ] && ! ls '$SF/tmp'/MINOR2-short-review-miss-*.md >/dev/null 2>&1"

echo "--- a companion with one blocking and one minor finding reports only the blocking text"
reset_state
new_claim MIX1
printf 'FINDING 1 [blocking]: Companion blocking finding\nFINDING 2 [non-blocking]: Companion minor beside blocking\n' > "$T/f-mix.md"
: > "$STUB_LOG"
"$SF/bin/review-trial.sh" hold MIX1 9 "$CLAIM_HEAD" APPROVED "$T/f-short-ok.md" >/dev/null 2>&1 || true
rc=0; "$SF/bin/review-trial.sh" complete MIX1 9 "$CLAIM_HEAD" CHANGES_REQUESTED "$T/f-mix.md" "$T/qa.md" reviewer qa > "$T/complete-mix1.out" 2>&1 || rc=$?
ok "one blocking plus one minor finding records one miss and reports only the blocking text" "[ $rc = 3 ] && [ \"\$(state_field '.missesTotal')\" = 1 ] && ls '$SF/tmp'/MIX1-short-review-miss-*.md >/dev/null 2>&1 && grep -qi 'Companion blocking finding' '$SF/tmp'/MIX1-short-review-miss-*.md && ! grep -qi 'Companion minor beside blocking' '$SF/tmp'/MIX1-short-review-miss-*.md && grep -q '^Short review miss:' '$SF/tmp/review-comment-MIX1-9.md'"

echo "--- unreadable companion findings count as one miss without hashing a placeholder"
reset_state
new_claim NOPARSE1
printf 'No findings reported.\n' > "$T/f-no-parse.md"
: > "$STUB_LOG"
"$SF/bin/review-trial.sh" hold NOPARSE1 9 "$CLAIM_HEAD" APPROVED "$T/f-short-ok.md" >/dev/null 2>&1 || true
rc=0; "$SF/bin/review-trial.sh" complete NOPARSE1 9 "$CLAIM_HEAD" CHANGES_REQUESTED "$T/f-no-parse.md" "$T/qa.md" reviewer qa > "$T/complete-noparse1.out" 2>&1 || rc=$?
ok "a companion with no parseable finding records one miss and reports unreadable findings" "[ $rc = 3 ] && [ \"\$(state_field '.missesTotal')\" = 1 ] && [ \"\$(state_field '.sameMisses|length')\" = 0 ] && ls '$SF/tmp'/NOPARSE1-short-review-miss-*.md >/dev/null 2>&1 && grep -q 'The findings could not be read as blocking or non-blocking.' '$SF/tmp'/NOPARSE1-short-review-miss-*.md && grep -q '^MISS:' '$T/complete-noparse1.out'"
reset_state
new_claim MALFORM1
printf 'FINDING 1 [non-blocking]: Minor beside malformed\nFINDING not shaped\n' > "$T/f-malformed.md"
: > "$STUB_LOG"
"$SF/bin/review-trial.sh" hold MALFORM1 9 "$CLAIM_HEAD" APPROVED "$T/f-short-ok.md" >/dev/null 2>&1 || true
rc=0; "$SF/bin/review-trial.sh" complete MALFORM1 9 "$CLAIM_HEAD" CHANGES_REQUESTED "$T/f-malformed.md" "$T/qa.md" reviewer qa > "$T/complete-malform1.out" 2>&1 || rc=$?
ok "a malformed FINDING line beside a minor finding records one miss" "[ $rc = 3 ] && [ \"\$(state_field '.missesTotal')\" = 1 ] && [ \"\$(state_field '.sameMisses|length')\" = 0 ] && ls '$SF/tmp'/MALFORM1-short-review-miss-*.md >/dev/null 2>&1 && grep -q 'The findings could not be read as blocking or non-blocking.' '$SF/tmp'/MALFORM1-short-review-miss-*.md"

echo "--- a minor-only companion whose state write fails journals without a miss"
reset_state
rm -rf "$SF/state/short-review-journal"
new_claim MINORFAIL
printf 'FINDING 1 [non-blocking]: Minorfail companion note\n' > "$T/f-minor-fail.md"
: > "$STUB_LOG"
"$SF/bin/review-trial.sh" hold MINORFAIL 9 "$CLAIM_HEAD" APPROVED "$T/f-short-ok.md" >/dev/null 2>&1 || true
rc=0; STUB_MV_FAIL_TARGET="short-review.json" "$SF/bin/review-trial.sh" complete MINORFAIL 9 "$CLAIM_HEAD" CHANGES_REQUESTED "$T/f-minor-fail.md" "$T/qa.md" reviewer qa > "$T/complete-minorfail.out" 2>&1 || rc=$?
ok "a minor-only companion whose state write fails journals the completion" "[ $rc = 3 ] && [ \"\$(find '$SF/state/short-review-journal' -name '*.json' | wc -l | tr -d ' ')\" = 1 ] && [ ! -e '$STATE' ] && grep -q 'state write failed' '$T/complete-minorfail.out'"
drc=0; "$SF/bin/review-trial.sh" drain >/dev/null 2>&1 || drc=$?
ok "draining the journaled minor-only completion adds no miss and counts the short review" "[ $drc = 0 ] && [ \"\$(state_field '.missesTotal')\" = 0 ] && [ \"\$(state_field '.stopped')\" = false ] && [ \"\$(state_field '.shortReviewsUsed')\" = 1 ] && ! ls '$SF/tmp'/MINORFAIL-short-review-miss-*.md >/dev/null 2>&1"

echo "--- complete keeps prose, the Files summary and deduplicates findings by text"
reset_state
new_claim MERGE1
printf 'Files: 2 of 2 accounted for, 0 skipped, 1 not accounted for: missed.sh.\n\nThe change breaks the login flow.\n' > "$T/comp-prose.md"
printf 'No findings reported.\n' > "$T/short-empty.md"
: > "$STUB_LOG"
"$SF/bin/review-trial.sh" hold MERGE1 9 "$CLAIM_HEAD" APPROVED "$T/short-empty.md" >/dev/null 2>&1 || true
rc=0; "$SF/bin/review-trial.sh" complete MERGE1 9 "$CLAIM_HEAD" CHANGES_REQUESTED "$T/comp-prose.md" "$T/qa.md" reviewer qa >/dev/null 2>&1 || rc=$?
BODY_M1="$SF/tmp/review-comment-MERGE1-9.md"
ok "complete keeps companion prose when no FINDING block exists" "[ $rc = 3 ] && grep -q 'change breaks the login flow' '$BODY_M1' && ! grep -q 'No findings reported' '$BODY_M1'"
ok "complete keeps the Files checklist summary and the unreviewed file name" "grep -q '^Files: 2 of 2 accounted for, 0 skipped, 1 not accounted for: missed.sh.$' '$BODY_M1'"

reset_state
new_claim MERGE2
printf 'Files: 1 of 1 accounted for, 0 skipped.\n\nFINDING 1 [blocking]: Duplicate finding text\n' > "$T/comp-dup.md"
printf 'FINDING 2 [non-blocking]: Duplicate finding text\nFINDING 3 [blocking]: Short only finding\n' > "$T/short-dup.md"
: > "$STUB_LOG"
"$SF/bin/review-trial.sh" hold MERGE2 9 "$CLAIM_HEAD" APPROVED "$T/short-dup.md" >/dev/null 2>&1 || true
rc=0; "$SF/bin/review-trial.sh" complete MERGE2 9 "$CLAIM_HEAD" APPROVED "$T/comp-dup.md" "$T/qa.md" reviewer qa >/dev/null 2>&1 || rc=$?
BODY_M2="$SF/tmp/review-comment-MERGE2-9.md"
DUP_M2=$(grep -c 'Duplicate finding text' "$BODY_M2" || true)
ok "complete deduplicates the same finding with a different number and severity prefix" "[ $rc = 0 ] && [ '$DUP_M2' = 1 ] && grep -qxF 'FINDING 1 [blocking]: Duplicate finding text' '$BODY_M2'"
ok "complete adds a short-only finding to the companion findings" "grep -qxF 'FINDING 3 [blocking]: Short only finding' '$BODY_M2'"

reset_state
new_claim MERGE3
printf 'Files: 1 of 1 accounted for, 0 skipped.\n\nFINDING 1 [non-blocking]: Shared bug\n' > "$T/comp-m3.md"
printf 'Files: 1 of 1 accounted for, 0 skipped.\n\nFINDING 2 [blocking]: Shared bug\n  owner-choice: pick one\n' > "$T/short-m3.md"
: > "$STUB_LOG"
"$SF/bin/review-trial.sh" hold MERGE3 9 "$CLAIM_HEAD" CHANGES_REQUESTED "$T/short-m3.md" >/dev/null 2>&1 || true
rc=0; "$SF/bin/review-trial.sh" complete MERGE3 9 "$CLAIM_HEAD" CHANGES_REQUESTED "$T/comp-m3.md" "$T/qa.md" reviewer qa >/dev/null 2>&1 || rc=$?
BODY_M3="$SF/tmp/review-comment-MERGE3-9.md"
DUP_M3=$(grep -c 'Shared bug' "$BODY_M3" || true)
ok "complete keeps the blocking severity and owner choice when a duplicate finding is non-blocking on the other side" "[ $rc = 3 ] && [ '$DUP_M3' = 1 ] && grep -qxF 'FINDING 2 [blocking]: Shared bug' '$BODY_M3' && grep -qxF '  owner-choice: pick one' '$BODY_M3'"

reset_state
new_claim MERGE4
printf 'Files: 1 of 1 accounted for, 0 skipped.\n\n```sh\nif true; then\n  echo comp\n}\n```\n' > "$T/comp-m4.md"
printf 'Files: 1 of 1 accounted for, 0 skipped.\n\nShort intro line.\n\n```sh\nif true; then\n  echo short\n}\n```\n\nTail after block.\n' > "$T/short-m4.md"
: > "$STUB_LOG"
"$SF/bin/review-trial.sh" hold MERGE4 9 "$CLAIM_HEAD" CHANGES_REQUESTED "$T/short-m4.md" >/dev/null 2>&1 || true
rc=0; "$SF/bin/review-trial.sh" complete MERGE4 9 "$CLAIM_HEAD" CHANGES_REQUESTED "$T/comp-m4.md" "$T/qa.md" reviewer qa >/dev/null 2>&1 || rc=$?
BODY_M4="$SF/tmp/review-comment-MERGE4-9.md"
FENCES_M4=$(grep -c '^```sh$' "$BODY_M4" || true)
BLANK_M4=$(awk '/^Short intro line\.$/{getline; print; exit}' "$BODY_M4")
ok "complete preserves the short reply prose, its blank lines and repeated fence lines" "[ $rc = 3 ] && [ '$FENCES_M4' = 2 ] && [ -z '$BLANK_M4' ] && grep -qxF 'Tail after block.' '$BODY_M4' && grep -qxF '  echo short' '$BODY_M4'"


echo "--- complete releases the state lock while posting and records concurrent misses"
reset_state
new_claim LOCKC1
: > "$STUB_LOG"; : > "$T/comment-lock.log"
rc=0; STUB_COMMENT_LOCK_LOG="$T/comment-lock.log" "$SF/bin/review-trial.sh" complete LOCKC1 9 "$CLAIM_HEAD" APPROVED "$T/f-short-ok.md" "$T/qa.md" reviewer qa >/dev/null 2>&1 || rc=$?
ok "complete does not hold the short review state lock while posting the PR comment" "[ $rc = 0 ] && [ \"\$(cat '$T/comment-lock.log')\" = free ]"

reset_state
new_claim CONC1
new_claim CONC2
"$SF/bin/review-trial.sh" hold CONC1 9 "$CLAIM_HEAD" APPROVED "$T/f-short-ok.md" >/dev/null 2>&1 || true
"$SF/bin/review-trial.sh" hold CONC2 9 "$CLAIM_HEAD" APPROVED "$T/f-short-ok.md" >/dev/null 2>&1 || true
printf 'FINDING 1 [blocking]: Concurrent miss one\n' > "$T/f-conc1.md"
printf 'FINDING 1 [blocking]: Concurrent miss two\n' > "$T/f-conc2.md"
: > "$STUB_LOG"
( STUB_COMMENT_SLEEP=1.5 "$SF/bin/review-trial.sh" complete CONC1 9 "$CLAIM_HEAD" CHANGES_REQUESTED "$T/f-conc1.md" "$T/qa.md" reviewer qa >/dev/null 2>&1 || true ) &
BG_CONC=$!
sleep 0.3
rc=0; "$SF/bin/review-trial.sh" complete CONC2 9 "$CLAIM_HEAD" CHANGES_REQUESTED "$T/f-conc2.md" "$T/qa.md" reviewer qa >/dev/null 2>&1 || rc=$?
wait "$BG_CONC" 2>/dev/null || true
ok "a miss from a second complete during a slow post is recorded and stops short reviews" "[ $rc = 3 ] && [ \"\$(state_field '.missesTotal')\" = 2 ] && [ \"\$(state_field '.stopped')\" = true ]"

echo "--- complete while stopped posts full, does not count and records no scope"
reset_state
write_state '{"shortReviewsUsed":5,"missesTotal":0,"sameMisses":{},"stopped":true,"stoppedReason":"two-misses","stoppedAt":"2026-01-01T00:00:00Z","scopes":[]}'
new_claim STOP1
: > "$STUB_LOG"
"$SF/bin/review-trial.sh" hold STOP1 9 "$CLAIM_HEAD" APPROVED "$T/f-short-ok.md" >/dev/null 2>&1 || true
rc=0; out=$("$SF/bin/review-trial.sh" complete STOP1 9 "$CLAIM_HEAD" APPROVED "$T/f-short-ok.md" "$T/qa.md" reviewer qa 2>&1) || rc=$?
ok "complete while stopped posts mode full and exits 0 for an effective approval" "[ $rc = 0 ] && [ \"\$(comment_count)\" = 1 ] && grep -q 'mode=full' '$SF/tmp/review-comment-STOP1-9.md' && grep -q '^Review scope: Full$' '$SF/tmp/review-comment-STOP1-9.md'"
ok "complete while stopped does not increment shortReviewsUsed and records no scope" "[ \"\$(state_field '.shortReviewsUsed')\" = 5 ] && [ \"\$(state_field '.scopes|length')\" = 0 ]"
ok "complete while stopped records the round mode full and cleans pending" "jq -e '.reviewRounds.rounds[-1].mode==\"full\" and (has(\"shortReviewPending\")|not) and (has(\"reviewShortBase\")|not)' \"\$(cf STOP1)\" >/dev/null"

echo "--- discard drops a short verdict without posting"
reset_state
new_claim DISC1
: > "$STUB_LOG"
rc=0; out=$("$SF/bin/review-trial.sh" discard DISC1 9 "$CLAIM_HEAD" "scope-needs-full" "$T/f-short-ok.md" 2>&1) || rc=$?
ok "discard exits 9, posts nothing and prints SHORT-DISCARDED" "[ $rc = 9 ] && [ \"\$(comment_count)\" = 0 ] && printf '%s\n' \"\$out\" | grep -q '^SHORT-DISCARDED'"
ok "discard keeps the reply for the log, sets full mode and the one-head needs full marker" "[ -f '$SF/tmp/DISC1-short-discarded.md' ] && jq -e --arg h '$CLAIM_HEAD' '.reviewMode==\"full\" and .reviewNeedsFullHead==\$h and (has(\"shortReviewPending\")|not) and (has(\"reviewShortBase\")|not) and (.reviewApproved // false)==false' \"\$(cf DISC1)\" >/dev/null"
reset_state
new_claim DISC2
rc=0; "$SF/bin/review-trial.sh" discard DISC2 9 "$CLAIM_HEAD" stopped >/dev/null 2>&1 || rc=$?
ok "discard while stopped leaves the state count untouched and records no round" "[ $rc = 9 ] && [ ! -e '$STATE' ] && jq -e '.reviewRounds.rounds|length==1' \"\$(cf DISC2)\" >/dev/null"

echo "--- count increments across repositories and records an approved scope"
reset_state
new_claim CNT1
"$SF/bin/review-trial.sh" count CNT1 9 "$CLAIM_HEAD" >/dev/null 2>&1
new_claim CNT2
jq '.reviewApproved=true | .reviewRounds.shortScopes=[{repo:"acme/test-app",pr:9,head:$h,approvedBase:$b,paths:["a.sh"],at:"2026-01-01T00:00:00Z"}]' --arg h "$CLAIM_HEAD" --arg b "$CLAIM_BASE" "$(cf CNT2)" > "$T/c.tmp" && mv "$T/c.tmp" "$(cf CNT2)"
"$SF/bin/review-trial.sh" count CNT2 9 "$CLAIM_HEAD" >/dev/null 2>&1
ok "count increments across two claims and keeps one global count" "[ \"\$(state_field '.shortReviewsUsed')\" = 2 ]"
ok "count records the approved scope in the state file" "[ \"\$(state_field '.scopes|length')\" = 1 ] && [ \"\$(state_field '.scopes[0].paths|join(\",\")')\" = 'a.sh' ] && [ \"\$(state_field '.scopes[0].repo')\" = 'acme/test-app' ]"

echo "--- record-off-cycle counts misses from later full reviews and prunes on approval"
mk_full_round() { # KEY IN_SCOPE_LINE|NONE VERDICT
  local key=$1 line=$2 verdict=$3 f="$T/off-$1.md"
  new_claim "$key" '.reviewMode="full" | del(.reviewShortBase)'
  if [ "$line" = NONE ]; then
    printf 'FINDING 1 [blocking]: Off cycle finding\n' > "$f"
  else
    printf 'FINDING 1 [blocking]: Off cycle finding\n  in-short-scope: %s\n' "$line" > "$f"
  fi
  "$SF/bin/findings.sh" record "$key" 9 "$verdict" "$f" "$CLAIM_HEAD" >/dev/null 2>&1
}
set_scope_state() { write_state '{"shortReviewsUsed":1,"missesTotal":0,"sameMisses":{},"stopped":false,"stoppedReason":null,"stoppedAt":null,"scopes":[{"repo":"acme/test-app","pr":9,"head":"cccccccccccccccccccccccccccccccccccccccc","approvedBase":"dddddddddddddddddddddddddddddddddddddddd","paths":["a.sh"],"at":"2026-01-01T00:00:00Z"}]}'; }
set_scope_state
mk_full_round OFF1 yes CHANGES_REQUESTED
"$SF/bin/review-trial.sh" record-off-cycle OFF1 9 >/dev/null 2>&1
ok "in-short-scope yes blocking finding records one miss" "[ \"\$(state_field '.missesTotal')\" = 1 ] && [ \"\$(state_field '.sameMisses|length')\" = 1 ]"
set_scope_state
mk_full_round OFF2 NONE CHANGES_REQUESTED
"$SF/bin/review-trial.sh" record-off-cycle OFF2 9 >/dev/null 2>&1
ok "an unmarked blocking finding fails closed and records one miss" "[ \"\$(state_field '.missesTotal')\" = 1 ]"
set_scope_state
mk_full_round OFF3 no CHANGES_REQUESTED
"$SF/bin/review-trial.sh" record-off-cycle OFF3 9 >/dev/null 2>&1
ok "in-short-scope no blocking finding records no miss" "[ \"\$(state_field '.missesTotal')\" = 0 ]"
set_scope_state
new_claim OFF4 '.reviewMode="full" | del(.reviewShortBase)'
printf 'No findings.\n' > "$T/off-OK.md"
"$SF/bin/findings.sh" record OFF4 9 APPROVED "$T/off-OK.md" "$CLAIM_HEAD" >/dev/null 2>&1
"$SF/bin/review-trial.sh" record-off-cycle OFF4 9 >/dev/null 2>&1
ok "a full approval prunes the state scope" "[ \"\$(state_field '.scopes|length')\" = 0 ]"

set_scope_state
write_state '{"shortReviewsUsed":1,"missesTotal":1,"sameMisses":{},"stopped":false,"stoppedReason":null,"stoppedAt":null,"scopes":[{"repo":"acme/test-app","pr":9,"head":"cccccccccccccccccccccccccccccccccccccccc","approvedBase":"dddddddddddddddddddddddddddddddddddddddd","paths":["a.sh"],"at":"2026-01-01T00:00:00Z"}]}'
mk_full_round OFF5 yes CHANGES_REQUESTED
: > "$STUB_LOG"
out=$("$SF/bin/review-trial.sh" record-off-cycle OFF5 9 2>&1)
ok "the second miss total stops short reviews and writes the owner stop report" "[ \"\$(state_field '.stopped')\" = true ] && [ \"\$(state_field '.stoppedReason')\" = two-misses ] && [ -s '$SF/tmp/OFF5-short-review-stop.md' ] && grep -q '^Authored by AI$' '$SF/tmp/OFF5-short-review-stop.md'"
ok "the stop question is delivered to the owner on the ticket and named in the output" "grep -q '^orca linear comment add OFF5 --body-file ' '$STUB_LOG' && printf '%s\\n' \"\$out\" | grep -q '^STOP: short reviews stopped factory wide (two-misses); owner question delivered' && printf '%s\\n' \"\$out\" | grep -q '^MISS: later full review'"
set_scope_state
mk_full_round OFF6 yes CHANGES_REQUESTED
"$SF/bin/review-trial.sh" record-off-cycle OFF6 9 >/dev/null 2>&1
mk_full_round OFF7 yes CHANGES_REQUESTED
"$SF/bin/review-trial.sh" record-off-cycle OFF7 9 >/dev/null 2>&1
ok "the same finding missed twice stops short reviews" "[ \"\$(state_field '.stopped')\" = true ] && [ \"\$(state_field '.stoppedReason')\" = same-finding-twice ]"

echo "--- complete runs the earlier-scope miss check on a companion full review"
reset_state
write_state '{"shortReviewsUsed":1,"missesTotal":0,"sameMisses":{},"stopped":false,"stoppedReason":null,"stoppedAt":null,"scopes":[{"repo":"acme/test-app","pr":9,"head":"cccccccccccccccccccccccccccccccccccccccc","approvedBase":"dddddddddddddddddddddddddddddddddddddddd","paths":["old.sh"],"at":"2026-01-01T00:00:00Z"}]}'
new_claim EARLY1
"$SF/bin/review-trial.sh" hold EARLY1 9 "$CLAIM_HEAD" CHANGES_REQUESTED "$T/f-short-cr.md" >/dev/null 2>&1 || true
printf 'FINDING 1 [blocking]: Earlier short scope blocker\n  in-short-scope: yes\n' > "$T/f-earlier.md"
: > "$STUB_LOG"
rc=0; "$SF/bin/review-trial.sh" complete EARLY1 9 "$CLAIM_HEAD" CHANGES_REQUESTED "$T/f-earlier.md" "$T/qa.md" reviewer qa > "$T/complete-early.out" 2>&1 || rc=$?
ok "a companion full review finding a blocker in an earlier short scope records one miss" "[ $rc = 3 ] && [ \"\$(state_field '.missesTotal')\" = 1 ] && [ \"\$(state_field '.stopped')\" = false ] && grep -qi 'Earlier short scope blocker' '$SF/tmp'/EARLY1-short-review-miss-*.md"
ok "the earlier-scope companion miss is reported to the owner and named in the output" "grep -q '^orca linear comment add EARLY1 --body-file ' '$STUB_LOG' && grep -q '^MISS: later full review' '$T/complete-early.out' && grep -q '^MISS:' '$T/complete-early.out'"

echo "--- an APPROVED companion does not count the short reviewer's own blocker as an earlier-scope miss"
rm -f "$SF/tmp"/COMPAPP-short-review-miss*.md
reset_state
write_state '{"shortReviewsUsed":1,"missesTotal":0,"sameMisses":{},"stopped":false,"stoppedReason":null,"stoppedAt":null,"scopes":[{"repo":"acme/test-app","pr":9,"head":"cccccccccccccccccccccccccccccccccccccccc","approvedBase":"dddddddddddddddddddddddddddddddddddddddd","paths":["old.sh"],"at":"2026-01-01T00:00:00Z"}]}'
new_claim COMPAPP
"$SF/bin/review-trial.sh" hold COMPAPP 9 "$CLAIM_HEAD" CHANGES_REQUESTED "$T/f-short-cr.md" >/dev/null 2>&1 || true
printf 'No findings.\n' > "$T/comp-clean.md"
: > "$STUB_LOG"
rc=0; "$SF/bin/review-trial.sh" complete COMPAPP 9 "$CLAIM_HEAD" APPROVED "$T/comp-clean.md" "$T/qa.md" reviewer qa > "$T/complete-compapp.out" 2>&1 || rc=$?
ok "an APPROVED companion with no findings counts no earlier-scope miss for the short reviewer's blocker" "[ $rc = 3 ] && [ \"\$(state_field '.missesTotal')\" = 0 ] && [ \"\$(state_field '.stopped')\" = false ] && ! ls '$SF/tmp'/COMPAPP-short-review-miss-*.md >/dev/null 2>&1 && ! grep -q '^MISS:' '$T/complete-compapp.out'"

echo "--- a repeated still open finding in a later full review counts one miss"
set_scope_state
new_claim REP1 '.reviewMode="full" | del(.reviewShortBase)'
printf 'FINDING 1 [blocking]: Repeated missed finding\n  in-short-scope: yes\n' > "$T/rep-f.md"
"$SF/bin/findings.sh" record REP1 9 CHANGES_REQUESTED "$T/rep-f.md" "$CLAIM_HEAD" >/dev/null 2>&1
: > "$STUB_LOG"
"$SF/bin/review-trial.sh" record-off-cycle REP1 9 >/dev/null 2>&1
"$SF/bin/findings.sh" record REP1 9 CHANGES_REQUESTED "$T/rep-f.md" "$CLAIM_HEAD" >/dev/null 2>&1
"$SF/bin/review-trial.sh" record-off-cycle REP1 9 >/dev/null 2>&1
ok "the same still open finding in two full reviews of one scope counts one miss and does not stop" "[ \"\$(state_field '.missesTotal')\" = 1 ] && [ \"\$(state_field '.stopped')\" = false ] && [ \"\$(grep -c 'orca linear comment add REP1 ' '$STUB_LOG')\" = 1 ]"

echo "--- a miss that cannot get the state lock is journaled and applied later"
reset_state
write_state '{"shortReviewsUsed":1,"missesTotal":1,"sameMisses":{},"stopped":false,"stoppedReason":null,"stoppedAt":null,"scopes":[]}'
new_claim DEV-41
"$SF/bin/review-trial.sh" hold DEV-41 9 "$CLAIM_HEAD" APPROVED "$T/f-short-ok.md" >/dev/null 2>&1 || true
mkdir -p "$SF/state/short-review.lock"
printf '{"owner":"live-test","since":"%s","pid":%s}\n' "$(date -u +%FT%TZ)" "$$" > "$SF/state/short-review.lock/owner.json"
: > "$STUB_LOG"
rc=0; SHORT_REVIEW_LOCK_TRIES=2 "$SF/bin/review-trial.sh" complete DEV-41 9 "$CLAIM_HEAD" CHANGES_REQUESTED "$T/f-blocking.md" "$T/qa.md" reviewer qa > "$T/complete-jcomp.out" 2>&1 || rc=$?
ok "complete with the state lock busy posts full and journals the miss instead of losing it" "[ $rc = 3 ] && [ \"\$(comment_count)\" = 1 ] && grep -q 'mode=full' '$SF/tmp/review-comment-DEV-41-9.md' && [ \"\$(state_field '.missesTotal')\" = 1 ] && [ \"\$(find '$SF/state/short-review-journal' -name '*.json' | wc -l | tr -d ' ')\" = 1 ] && grep -q 'journaled' '$T/complete-jcomp.out'"
ok "the journaled completion still keeps pending reports from blocking short reviews only until applied" "grep -q '^review-trial: short review state lock unavailable; completion' '$T/complete-jcomp.out' && jq -e '(has(\"shortReviewPending\")|not)' \"\$(cf DEV-41)\" >/dev/null"
rm -rf "$SF/state/short-review.lock"
drc=0; "$SF/bin/review-trial.sh" drain >/dev/null 2>&1 || drc=$?
ok "draining the journal records the second miss, stops short reviews and queues the owner reports" "[ $drc = 0 ] && [ \"\$(state_field '.missesTotal')\" = 2 ] && [ \"\$(state_field '.stopped')\" = true ] && [ \"\$(state_field '.pendingReports|length')\" = 2 ] && [ \"\$(find '$SF/state/short-review-journal' -name '*.json' | wc -l | tr -d ' ')\" = 0 ] && ls '$SF/tmp'/DEV-41-short-review-miss-*.md >/dev/null 2>&1 && [ -s '$SF/tmp/DEV-41-short-review-stop.md' ]"
out=$("$SF/bin/review-trial.sh" gate DEV-41 "$CLAIM_HEAD" 2>&1)
ok "gate then delivers the journaled owner report and still discards short reviews" "[ \"\$out\" = discard ] && grep -q '^orca linear comment add DEV-41 --body-file ' '$STUB_LOG' && [ \"\$(state_field '.pendingReports // [] | length')\" = 0 ]"

reset_state
new_claim DEV-42
jq '.reviewApproved=true' "$(cf DEV-42)" > "$T/c.tmp" && mv "$T/c.tmp" "$(cf DEV-42)"
mkdir -p "$SF/state/short-review.lock"
printf '{"owner":"live-test","since":"%s","pid":%s}\n' "$(date -u +%FT%TZ)" "$$" > "$SF/state/short-review.lock/owner.json"
rc=0; out=$(SHORT_REVIEW_LOCK_TRIES=2 "$SF/bin/review-trial.sh" count DEV-42 9 "$CLAIM_HEAD" 2>&1) || rc=$?
ok "count with the state lock busy journals the count and scope" "[ $rc = 0 ] && printf '%s\n' \"\$out\" | grep -q 'journaled' && [ \"\$(find '$SF/state/short-review-journal' -name '*.json' | wc -l | tr -d ' ')\" = 1 ]"
rm -rf "$SF/state/short-review.lock"
"$SF/bin/review-trial.sh" drain >/dev/null 2>&1
ok "draining the count journal increments the count and records the scope" "[ \"\$(state_field '.shortReviewsUsed')\" = 1 ] && [ \"\$(state_field '.scopes|length')\" = 1 ] && [ \"\$(state_field '.scopes[0].repo')\" = 'acme/test-app' ]"

reset_state
set_scope_state
new_claim DEV-43 '.reviewMode="full" | del(.reviewShortBase)'
printf 'FINDING 1 [blocking]: Journaled off cycle finding\n  in-short-scope: yes\n' > "$T/joff-f.md"
"$SF/bin/findings.sh" record DEV-43 9 CHANGES_REQUESTED "$T/joff-f.md" "$CLAIM_HEAD" >/dev/null 2>&1
mkdir -p "$SF/state/short-review.lock"
printf '{"owner":"live-test","since":"%s","pid":%s}\n' "$(date -u +%FT%TZ)" "$$" > "$SF/state/short-review.lock/owner.json"
rc=0; SHORT_REVIEW_LOCK_TRIES=2 "$SF/bin/review-trial.sh" record-off-cycle DEV-43 9 > "$T/off-journal.out" 2>&1 || rc=$?
ok "record-off-cycle with the state lock busy journals the miss and exits 0" "[ $rc = 0 ] && grep -q 'journaled' '$T/off-journal.out' && [ \"\$(state_field '.missesTotal')\" = 0 ] && [ \"\$(find '$SF/state/short-review-journal' -name '*.json' | wc -l | tr -d ' ')\" = 1 ]"
rm -rf "$SF/state/short-review.lock"
drc=0; "$SF/bin/review-trial.sh" drain >/dev/null 2>&1 || drc=$?
ok "draining the off-cycle journal records the miss and queues the owner report" "[ $drc = 0 ] && [ \"\$(state_field '.missesTotal')\" = 1 ] && [ \"\$(state_field '.pendingReports|length')\" = 1 ] && grep -qi 'Journaled off cycle finding' '$SF/tmp'/DEV-43-short-review-miss-*.md"

echo "--- an off-cycle miss journaled at round N is kept when round N+1 is recorded before the drain"
reset_state
set_scope_state
new_claim DEV-71 '.reviewMode="full" | del(.reviewShortBase)'
printf 'FINDING 1 [blocking]: Journaled round N missed finding\n  in-short-scope: yes\n' > "$T/joffn-f.md"
"$SF/bin/findings.sh" record DEV-71 9 CHANGES_REQUESTED "$T/joffn-f.md" "$CLAIM_HEAD" >/dev/null 2>&1
mkdir -p "$SF/state/short-review.lock"
printf '{"owner":"live-test","since":"%s","pid":%s}\n' "$(date -u +%FT%TZ)" "$$" > "$SF/state/short-review.lock/owner.json"
rc=0; SHORT_REVIEW_LOCK_TRIES=2 "$SF/bin/review-trial.sh" record-off-cycle DEV-71 9 > "$T/offn.out" 2>&1 || rc=$?
ok "off-cycle miss for round N is journaled while the state lock is busy" "[ $rc = 0 ] && grep -q 'journaled' '$T/offn.out' && [ \"\$(state_field '.missesTotal')\" = 0 ]"
rm -rf "$SF/state/short-review.lock"
printf 'No findings.\n' > "$T/offn-clean.md"
"$SF/bin/findings.sh" record DEV-71 9 APPROVED "$T/offn-clean.md" "$CLAIM_HEAD" >/dev/null 2>&1
drc=0; "$SF/bin/review-trial.sh" drain >/dev/null 2>&1 || drc=$?
ok "draining after the next round still counts the round N miss and writes its report" "[ $drc = 0 ] && [ \"\$(state_field '.missesTotal')\" = 1 ] && grep -qi 'Journaled round N missed finding' '$SF/tmp'/DEV-71-short-review-miss-*.md"

echo "--- a companion miss on an earlier scope lists the finding once under one hash"
reset_state
set_scope_state
new_claim DUP16
"$SF/bin/review-trial.sh" hold DUP16 9 "$CLAIM_HEAD" APPROVED "$T/f-short-ok.md" >/dev/null 2>&1 || true
printf 'FINDING 1 [blocking]: Same missed finding text\n  in-short-scope: yes\n' > "$T/f-dup16.md"
: > "$STUB_LOG"
rc=0; "$SF/bin/review-trial.sh" complete DUP16 9 "$CLAIM_HEAD" CHANGES_REQUESTED "$T/f-dup16.md" "$T/qa.md" reviewer qa >/dev/null 2>&1 || rc=$?
ok "a companion miss on an earlier scope records one hash and lists the finding once" "[ $rc = 3 ] && [ \"\$(state_field '.sameMisses|length')\" = 1 ] && [ \"\$(grep -ci 'Same missed finding text' '$SF/tmp'/DUP16-short-review-miss-*.md)\" = 1 ]"

echo "--- journaled updates replay in creation order"
reset_state
rm -rf "$SF/state/short-review-journal"
new_claim JORD
jq '.reviewApproved=true | .reviewMode="short" | .reviewScopeHead="'"$CLAIM_HEAD"'" | .reviewShortBase="'"$CLAIM_BASE"'"' "$(cf JORD)" > "$T/c.tmp" && mv "$T/c.tmp" "$(cf JORD)"
printf 'FINDING 1 [blocking]: Ordered journal finding\n  in-short-scope: yes\n' > "$T/jord-f.md"
"$SF/bin/findings.sh" record JORD 9 CHANGES_REQUESTED "$T/jord-f.md" "$CLAIM_HEAD" >/dev/null 2>&1
mkdir -p "$SF/state/short-review.lock"
printf '{"owner":"live-test","since":"%s","pid":%s}\n' "$(date -u +%FT%TZ)" "$$" > "$SF/state/short-review.lock/owner.json"
SHORT_REVIEW_LOCK_TRIES=2 "$SF/bin/review-trial.sh" count JORD 9 "$CLAIM_HEAD" >/dev/null 2>&1
SHORT_REVIEW_LOCK_TRIES=2 "$SF/bin/review-trial.sh" record-off-cycle JORD 9 >/dev/null 2>&1
rm -rf "$SF/state/short-review.lock"
JF_FIRST=$(ls "$SF/state/short-review-journal"/*.json 2>/dev/null | head -1)
JF_SECOND=$(ls "$SF/state/short-review-journal"/*.json 2>/dev/null | tail -1)
ok "journal entries persist their creation sequence in order" "[ -n '$JF_FIRST' ] && [ -n '$JF_SECOND' ] && [ '$JF_FIRST' != '$JF_SECOND' ] && [ \"\$(jq -r '.seq' '$JF_FIRST')\" = 1 ] && [ \"\$(jq -r '.kind' '$JF_FIRST')\" = count ] && [ \"\$(jq -r '.seq' '$JF_SECOND')\" = 2 ] && [ \"\$(jq -r '.kind' '$JF_SECOND')\" = off-cycle ]"
drc=0; "$SF/bin/review-trial.sh" drain >/dev/null 2>&1 || drc=$?
ok "draining replays count before off-cycle so the scoped miss is recorded" "[ $drc = 0 ] && [ \"\$(state_field '.shortReviewsUsed')\" = 1 ] && [ \"\$(state_field '.scopes|length')\" = 1 ] && [ \"\$(state_field '.missesTotal')\" = 1 ] && [ \"\$(state_field '.pendingReports|length')\" = 1 ]"

echo "--- a failed state write on a miss journals the completion instead of losing the owner report"
reset_state
new_claim F19A
"$SF/bin/review-trial.sh" hold F19A 9 "$CLAIM_HEAD" APPROVED "$T/f-short-ok.md" >/dev/null 2>&1 || true
: > "$STUB_LOG"
rc=0; STUB_MV_FAIL_TARGET="short-review.json" "$SF/bin/review-trial.sh" complete F19A 9 "$CLAIM_HEAD" CHANGES_REQUESTED "$T/f-blocking.md" "$T/qa.md" reviewer qa > "$T/f19.out" 2>&1 || rc=$?
ok "a miss whose state write fails still journals the completion and keeps the owner report queued for later" "[ $rc = 3 ] && [ \"\$(comment_count)\" = 1 ] && grep -q 'state write failed' '$T/f19.out' && [ \"\$(find '$SF/state/short-review-journal' -name '*.json' | wc -l | tr -d ' ')\" = 1 ] && jq -e '(has(\"shortReviewPending\")|not)' \"\$(cf F19A)\" >/dev/null && [ ! -e '$STATE' ]"
drc=0; "$SF/bin/review-trial.sh" drain >/dev/null 2>&1 || drc=$?
ok "draining the journaled miss records it and queues its owner report" "[ $drc = 0 ] && [ \"\$(state_field '.missesTotal')\" = 1 ] && [ \"\$(state_field '.pendingReports|length')\" = 1 ] && [ \"\$(state_field '.pendingReports[0].kind')\" = miss ] && ls '$SF/tmp'/F19A-short-review-miss-*.md >/dev/null 2>&1 && [ \"\$(find '$SF/state/short-review-journal' -name '*.json' | wc -l | tr -d ' ')\" = 0 ]"

echo "--- a failed state write on an earlier-scope companion miss journals it and leaves the claim unmarked"
reset_state
set_scope_state
new_claim F19B
"$SF/bin/review-trial.sh" hold F19B 9 "$CLAIM_HEAD" CHANGES_REQUESTED "$T/f-short-cr.md" >/dev/null 2>&1 || true
printf 'FINDING 1 [blocking]: Earlier scope write failure finding\n  in-short-scope: yes\n' > "$T/f-f19b.md"
: > "$STUB_LOG"
rc=0; STUB_MV_FAIL_TARGET="short-review.json" "$SF/bin/review-trial.sh" complete F19B 9 "$CLAIM_HEAD" CHANGES_REQUESTED "$T/f-f19b.md" "$T/qa.md" reviewer qa > "$T/f19b.out" 2>&1 || rc=$?
ok "a companion miss on an earlier scope whose state write fails is journaled without marking the claim" "[ $rc = 3 ] && [ \"\$(find '$SF/state/short-review-journal' -name '*.json' | wc -l | tr -d ' ')\" = 1 ] && [ \"\$(state_field '.missesTotal // 0')\" = 0 ] && ! jq -e '.reviewRounds.shortMissCounted | length > 0' \"\$(cf F19B)\" >/dev/null"
drc=0; "$SF/bin/review-trial.sh" drain >/dev/null 2>&1 || drc=$?
ok "draining the journaled earlier-scope miss counts it once and queues one owner report" "[ $drc = 0 ] && [ \"\$(state_field '.missesTotal')\" = 1 ] && [ \"\$(state_field '.pendingReports|length')\" = 1 ] && [ \"\$(state_field '.pendingReports[0].kind')\" = miss ] && jq -e '.reviewRounds.shortMissCounted | length == 1' \"\$(cf F19B)\" >/dev/null && grep -qi 'Earlier scope write failure finding' '$SF/tmp'/F19B-short-review-miss-*.md"

echo "--- a failed state write on record-off-cycle journals the miss and leaves the claim unmarked"
reset_state
set_scope_state
mk_full_round F21A yes CHANGES_REQUESTED
: > "$STUB_LOG"
rc=0; out=$(STUB_MV_FAIL_TARGET="short-review.json" "$SF/bin/review-trial.sh" record-off-cycle F21A 9 2>&1) || rc=$?
ok "an off-cycle miss whose state write fails is journaled without marking the claim" "[ $rc = 0 ] && printf '%s\n' \"\$out\" | grep -q 'journaled' && [ \"\$(state_field '.missesTotal // 0')\" = 0 ] && [ \"\$(find '$SF/state/short-review-journal' -name '*.json' | wc -l | tr -d ' ')\" = 1 ] && ! jq -e '.reviewRounds.shortMissCounted | length > 0' \"\$(cf F21A)\" >/dev/null"
drc=0; "$SF/bin/review-trial.sh" drain >/dev/null 2>&1 || drc=$?
ok "draining the journaled off-cycle miss counts it once and queues one owner report" "[ $drc = 0 ] && [ \"\$(state_field '.missesTotal')\" = 1 ] && [ \"\$(state_field '.pendingReports|length')\" = 1 ] && jq -e '.reviewRounds.shortMissCounted | length == 1' \"\$(cf F21A)\" >/dev/null && grep -qi 'Off cycle finding' '$SF/tmp'/F21A-short-review-miss-*.md"

echo "--- record-off-cycle reports a lost miss when it can neither record nor journal"
reset_state
set_scope_state
mk_full_round F21B yes CHANGES_REQUESTED
: > "$STUB_LOG"
rm -rf "$SF/state/short-review-journal"
printf 'not a directory\n' > "$SF/state/short-review-journal"
rc=0; out=$(STUB_MV_FAIL_TARGET="short-review.json" "$SF/bin/review-trial.sh" record-off-cycle F21B 9 2>&1) || rc=$?
ok "record-off-cycle whose miss is neither recorded nor journaled exits 1 without claiming a pending report" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'not recorded' && ! printf '%s\n' \"\$out\" | grep -q 'owner report pending' && ! printf '%s\n' \"\$out\" | grep -q 'short-review-miss' && [ \"\$(state_field '.missesTotal // 0')\" = 0 ] && ! jq -e '.reviewRounds.shortMissCounted | length > 0' \"\$(cf F21B)\" >/dev/null && [ ! -d '$SF/state/short-review.lock' ]"
rm -f "$SF/state/short-review-journal"

echo "--- a failed state write on count journals the count and exits 0"
reset_state
new_claim F21C
jq '.reviewApproved=true' "$(cf F21C)" > "$T/c.tmp" && mv "$T/c.tmp" "$(cf F21C)"
rc=0; out=$(STUB_MV_FAIL_TARGET="short-review.json" "$SF/bin/review-trial.sh" count F21C 9 "$CLAIM_HEAD" 2>&1) || rc=$?
ok "count whose state write fails journals the count and exits 0" "[ $rc = 0 ] && printf '%s\n' \"\$out\" | grep -q 'journaled' && [ \"\$(find '$SF/state/short-review-journal' -name '*.json' | wc -l | tr -d ' ')\" = 1 ] && [ ! -e '$STATE' ]"
drc=0; "$SF/bin/review-trial.sh" drain >/dev/null 2>&1 || drc=$?
ok "draining the journaled count increments the count and records the scope" "[ $drc = 0 ] && [ \"\$(state_field '.shortReviewsUsed')\" = 1 ] && [ \"\$(state_field '.scopes|length')\" = 1 ] && [ \"\$(state_field '.scopes[0].repo')\" = 'acme/test-app' ]"

echo "--- two misses on one ticket with failed delivery keep two pending miss reports with different files"
reset_state
set_scope_state
new_claim MISS2 '.reviewMode="full" | del(.reviewShortBase)'
printf 'FINDING 1 [blocking]: First ticket miss\n  in-short-scope: yes\n' > "$T/m2-f1.md"
"$SF/bin/findings.sh" record MISS2 9 CHANGES_REQUESTED "$T/m2-f1.md" "$CLAIM_HEAD" >/dev/null 2>&1
: > "$STUB_LOG"
STUB_LINEAR_FAIL=1 GH_TRY_FAST=1 "$SF/bin/review-trial.sh" record-off-cycle MISS2 9 >/dev/null 2>&1
jq '.reviewRounds.rounds += [{round:2,verdict:"CHANGES_REQUESTED",head:"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee",ids:["F2"]}] | .reviewRounds.findings += [{id:"F2",blocking:true,text:"Second ticket miss",status:"open",inShortScope:true}]' "$(cf MISS2)" > "$T/c.tmp" && mv "$T/c.tmp" "$(cf MISS2)"
STUB_LINEAR_FAIL=1 GH_TRY_FAST=1 "$SF/bin/review-trial.sh" record-off-cycle MISS2 9 >/dev/null 2>&1
MISS_FILES=$(jq -r '[.pendingReports[] | select(.kind=="miss") | .file] | unique[]' "$STATE" 2>/dev/null)
MISS_FILE_COUNT=0; FIRST_COUNT=0; SECOND_COUNT=0
while IFS= read -r mf; do
  [ -n "$mf" ] && [ -s "$mf" ] && MISS_FILE_COUNT=$((MISS_FILE_COUNT+1))
  grep -qi 'First ticket miss' "$mf" 2>/dev/null && FIRST_COUNT=$((FIRST_COUNT+1))
  grep -qi 'Second ticket miss' "$mf" 2>/dev/null && SECOND_COUNT=$((SECOND_COUNT+1))
done <<< "$MISS_FILES"
ok "two misses on one ticket with failed delivery leave two pending miss reports with distinct files" "jq -e '([.pendingReports[]|select(.kind==\"miss\")]|length)==2 and (([.pendingReports[]|select(.kind==\"miss\")|.file]|unique|length)==2)' '$STATE' >/dev/null && [ '$MISS_FILE_COUNT' = 2 ]"
ok "each pending miss report on the ticket keeps its own finding" "[ '$FIRST_COUNT' = 1 ] && [ '$SECOND_COUNT' = 1 ] && printf '%s\n' \"\$MISS_FILES\" | grep -q -- '-short-review-miss-'"

echo "--- a journal drain leaves another ticket claim alone while its claim lock is held"
reset_state
set_scope_state
new_claim DEV-15
jq '.reviewMode="short" | .reviewScopeHead="'"$CLAIM_HEAD"'" | .reviewShortBase="'"$CLAIM_BASE"'"' "$(cf DEV-15)" > "$T/c.tmp" && mv "$T/c.tmp" "$(cf DEV-15)"
printf 'FINDING 1 [blocking]: Drain lock race finding\n  in-short-scope: yes\n' > "$T/dr-f.md"
"$SF/bin/findings.sh" record DEV-15 9 CHANGES_REQUESTED "$T/dr-f.md" "$CLAIM_HEAD" >/dev/null 2>&1
mkdir -p "$SF/state/short-review.lock"
printf '{"owner":"live-test","since":"%s","pid":%s}\n' "$(date -u +%FT%TZ)" "$$" > "$SF/state/short-review.lock/owner.json"
rc=0; SHORT_REVIEW_LOCK_TRIES=2 "$SF/bin/review-trial.sh" record-off-cycle DEV-15 9 > "$T/dr-j.out" 2>&1 || rc=$?
rm -rf "$SF/state/short-review.lock"
CLAIM_LOCK_OWNER="test-holder" "$SF/bin/claimctl.sh" lock DEV-15
jq '.reviewMode="short" | .reviewScopeHead="'"$CLAIM_HEAD"'" | .reviewShortBase="'"$CLAIM_BASE"'"' "$(cf DEV-15)" > "$T/c.tmp" && mv "$T/c.tmp" "$(cf DEV-15)"
drc=0; "$SF/bin/review-trial.sh" drain >/dev/null 2>&1 || drc=$?
ok "a journal drain does not touch a claim whose claim lock is held" "[ \"\$(jq -r '.reviewMode // \"\"' \"\$(cf DEV-15)\")\" = short ] && [ -z \"\$(jq -r '.reviewRounds.shortMissCounted // empty' \"\$(cf DEV-15)\")\" ] && [ \"\$(find '$SF/state/short-review-journal' -name '*.json' | wc -l | tr -d ' ')\" = 1 ]"
"$SF/bin/claimctl.sh" unlock DEV-15 test-holder
drc2=0; "$SF/bin/review-trial.sh" drain >/dev/null 2>&1 || drc2=$?
ok "after the claim lock is released the drain applies the marks and keeps the scope fields" "[ $drc2 = 0 ] && [ \"\$(jq -r '.reviewMode // \"\"' \"\$(cf DEV-15)\")\" = short ] && jq -e '.reviewRounds.shortMissCounted | length == 1' \"\$(cf DEV-15)\" >/dev/null && [ \"\$(find '$SF/state/short-review-journal' -name '*.json' | wc -l | tr -d ' ')\" = 0 ]"

echo "--- a journal entry locks its owning project claim even when drained from another project"
reset_state
cp "$SF/intake-policy.json" "$T/policy.before-multi"
jq '.repositories["Second App"] = (.repositories["Test App"] | .github="acme/second-app" | .slug="second-app") | .linear.projects += ["Second App"]' "$SF/intake-policy.json" > "$T/policy.multi" && mv "$T/policy.multi" "$SF/intake-policy.json"
write_state '{"shortReviewsUsed":1,"missesTotal":0,"sameMisses":{},"stopped":false,"stoppedReason":null,"stoppedAt":null,"scopes":[{"repo":"acme/second-app","pr":9,"head":"cccccccccccccccccccccccccccccccccccccccc","approvedBase":"dddddddddddddddddddddddddddddddddddddddd","paths":["b.sh"],"at":"2026-01-01T00:00:00Z"}]}'
mkdir -p "$SF/state/claims/second-app/SEC-2"
jq -n --arg h "$CLAIM_HEAD" '{issue:"SEC-2",stage:"review",reviewApproved:false,reviewMode:"full",reviewRounds:{pr:9,rounds:[{round:1,verdict:"CHANGES_REQUESTED",head:$h,ids:["F1"]}],findings:[{id:"F1",blocking:true,text:"Cross project finding",status:"open",inShortScope:true}]}}' > "$SF/state/claims/second-app/SEC-2/state.json"
mkdir -p "$SF/state/short-review.lock"
printf '{"owner":"live-test","since":"%s","pid":%s}\n' "$(date -u +%FT%TZ)" "$$" > "$SF/state/short-review.lock/owner.json"
rc=0; FACTORY_PROJECT="Second App" SHORT_REVIEW_LOCK_TRIES=2 "$SF/bin/review-trial.sh" record-off-cycle SEC-2 9 > "$T/xproj-j.out" 2>&1 || rc=$?
rm -rf "$SF/state/short-review.lock"
ok "an off-cycle miss from another project is journaled with its owning project" "[ $rc = 0 ] && grep -q 'journaled' '$T/xproj-j.out' && [ \"\$(find '$SF/state/short-review-journal' -name '*.json' | wc -l | tr -d ' ')\" = 1 ] && [ \"\$(jq -r '.projectSlug' \"\$(ls '$SF/state/short-review-journal'/*.json | head -1)\")\" = second-app ]"
FACTORY_PROJECT="Second App" CLAIM_LOCK_OWNER="test-holder" "$SF/bin/claimctl.sh" lock SEC-2
drc=0; FACTORY_PROJECT="Test App" "$SF/bin/review-trial.sh" drain >/dev/null 2>&1 || drc=$?
ok "a drain in another project defers while the owning project's claim lock is held" "[ $drc = 2 ] && [ \"\$(state_field '.missesTotal')\" = 0 ] && [ -z \"\$(jq -r '.reviewRounds.shortMissCounted // empty' '$SF/state/claims/second-app/SEC-2/state.json')\" ] && [ \"\$(find '$SF/state/short-review-journal' -name '*.json' | wc -l | tr -d ' ')\" = 1 ]"
FACTORY_PROJECT="Second App" "$SF/bin/claimctl.sh" unlock SEC-2 test-holder
drc=0; FACTORY_PROJECT="Test App" "$SF/bin/review-trial.sh" drain >/dev/null 2>&1 || drc=$?
ok "after the owning claim lock is released another project's drain applies the miss" "[ $drc = 0 ] && [ \"\$(state_field '.missesTotal')\" = 1 ] && jq -e '.reviewRounds.shortMissCounted | length == 1' '$SF/state/claims/second-app/SEC-2/state.json' >/dev/null && [ \"\$(find '$SF/state/short-review-journal' -name '*.json' | wc -l | tr -d ' ')\" = 0 ]"
rm -rf "$SF/state/claims/second-app"
mv "$T/policy.before-multi" "$SF/intake-policy.json"

echo "--- an undelivered owner report is queued and keeps reviews full"
set_scope_state
new_claim FAIL1 '.reviewMode="full" | del(.reviewShortBase)'
printf 'FINDING 1 [blocking]: Undelivered finding\n' > "$T/fail-f.md"
"$SF/bin/findings.sh" record FAIL1 9 CHANGES_REQUESTED "$T/fail-f.md" "$CLAIM_HEAD" >/dev/null 2>&1
: > "$STUB_LOG"
STUB_LINEAR_FAIL=1 GH_TRY_FAST=1 "$SF/bin/review-trial.sh" record-off-cycle FAIL1 9 > "$T/fail1.out" 2>&1
ok "a failed owner report delivery is queued and named pending in the output" "grep -q 'owner report pending' '$T/fail1.out' && [ \"\$(state_field '.pendingReports|length')\" = 1 ] && [ \"\$(state_field '.missesTotal')\" = 1 ]"
jq '.shortReviewsUsed=10' "$STATE" > "$T/st.tmp" && mv "$T/st.tmp" "$STATE"
out=$(STUB_LINEAR_FAIL=1 GH_TRY_FAST=1 "$SF/bin/review-trial.sh" gate FAIL1 "$CLAIM_HEAD" 2>&1)
ok "gate discards short reviews while an owner report is pending" "[ \"\$out\" = discard ] && [ \"\$(state_field '.pendingReports|length')\" = 1 ]"
: > "$T/linear-lock.log"
out=$(STUB_LINEAR_LOCK_LOG="$T/linear-lock.log" "$SF/bin/review-trial.sh" gate FAIL1 "$CLAIM_HEAD" 2>&1)
ok "gate retries and delivers the pending owner report before allowing short reviews" "[ \"\$out\" = alone ] && [ \"\$(state_field '.pendingReports // [] | length')\" = 0 ] && grep -q 'orca linear comment add FAIL1 --body-file ' '$STUB_LOG'"
ok "gate does not hold the short review state lock during the Linear retry" "[ \"\$(cat '$T/linear-lock.log')\" = free ]"

echo "--- a pending owner report with one entry delivered stays valid"
reset_state
printf 'miss one\n' > "$T/pend1.md"
write_state '{"shortReviewsUsed":10,"missesTotal":1,"sameMisses":{},"stopped":false,"stoppedReason":null,"stoppedAt":null,"scopes":[],"pendingReports":[{"key":"PEND1","kind":"miss","file":"'"$T/pend1.md"'","pr":"9","head":"a","at":"2026-01-01T00:00:00Z"},{"key":"PEND2","kind":"miss","file":"'"$T/missing-pend2.md"'","pr":"9","head":"b","at":"2026-01-01T00:00:00Z"}]}'
: > "$STUB_LOG"
out=$("$SF/bin/review-trial.sh" gate PEND1 "$CLAIM_HEAD" 2>&1)
ok "one delivered pending report leaves a valid state with only the undelivered entry" "[ \"\$out\" = discard ] && jq -e '.pendingReports|length==1' '$STATE' >/dev/null && [ \"\$(state_field '.pendingReports[0].key')\" = PEND2 ] && FACTORY_SF='$SF' HOME='$HOME' bash -c '. \"\$1/bin/lib.sh\"; short_review_state_read >/dev/null' _ '$SF'"

echo "--- a miss queues its owner report under the state lock before delivery starts"
set_scope_state
mk_full_round OFF8 yes CHANGES_REQUESTED
: > "$STUB_LOG"; rm -f "$T/lin8.mark"
( STUB_LINEAR_MARK="$T/lin8.mark" STUB_LINEAR_SLEEP=5 "$SF/bin/review-trial.sh" record-off-cycle OFF8 9 >/dev/null 2>&1 ) &
BG8=$!
i=0; while [ ! -e "$T/lin8.mark" ] && [ "$i" -lt 60 ]; do sleep 0.1; i=$((i+1)); done
ok "the off-cycle miss queues its owner report before delivery starts" "[ -e '$T/lin8.mark' ] && [ \"\$(state_field '.pendingReports|length')\" = 1 ] && [ \"\$(state_field '.pendingReports[0].kind')\" = miss ] && [ \"\$(state_field '.missesTotal')\" = 1 ]"
kill -9 "$BG8" 2>/dev/null; wait "$BG8" 2>/dev/null || true
out=$(STUB_LINEAR_FAIL=1 GH_TRY_FAST=1 "$SF/bin/review-trial.sh" gate OFF8 "$CLAIM_HEAD" 2>&1)
ok "gate discards short reviews after a killed owner report delivery instead of returning alone" "[ \"\$out\" = discard ] && [ \"\$(state_field '.pendingReports|length')\" = 1 ]"

reset_state
new_claim COMPQ
"$SF/bin/review-trial.sh" hold COMPQ 9 "$CLAIM_HEAD" APPROVED "$T/f-short-ok.md" >/dev/null 2>&1 || true
: > "$STUB_LOG"; rm -f "$T/linq.mark"
( STUB_LINEAR_MARK="$T/linq.mark" STUB_LINEAR_SLEEP=5 "$SF/bin/review-trial.sh" complete COMPQ 9 "$CLAIM_HEAD" CHANGES_REQUESTED "$T/f-blocking.md" "$T/qa.md" reviewer qa >/dev/null 2>&1 || true ) &
BGQ=$!
i=0; while [ ! -e "$T/linq.mark" ] && [ "$i" -lt 60 ]; do sleep 0.1; i=$((i+1)); done
ok "a companion miss queues its owner report before delivery starts" "[ -e '$T/linq.mark' ] && [ \"\$(state_field '.pendingReports|length')\" = 1 ] && [ \"\$(state_field '.pendingReports[0].key')\" = COMPQ ] && [ \"\$(state_field '.missesTotal')\" = 1 ]"
kill -9 "$BGQ" 2>/dev/null; wait "$BGQ" 2>/dev/null || true
out=$(STUB_LINEAR_FAIL=1 GH_TRY_FAST=1 "$SF/bin/review-trial.sh" gate COMPQ "$CLAIM_HEAD" 2>&1)
ok "gate discards short reviews after a killed companion owner report instead of returning alone" "[ \"\$out\" = discard ] && [ \"\$(state_field '.pendingReports|length')\" = 1 ]"

echo "--- prune scopes removes merged or closed pull request scopes"
write_state '{"shortReviewsUsed":3,"missesTotal":0,"sameMisses":{},"stopped":false,"stoppedReason":null,"stoppedAt":null,"scopes":[{"repo":"acme/test-app","pr":9,"head":"c","approvedBase":"d","paths":["a.sh"],"at":"2026-01-01T00:00:00Z"},{"repo":"acme/test-app","pr":10,"head":"e","approvedBase":"f","paths":["b.sh"],"at":"2026-01-01T00:00:00Z"}]}'
FACTORY_SF="$SF" HOME="$HOME" bash -c '. "$1/bin/lib.sh"; short_review_prune_scopes 9' _ "$SF" >/dev/null 2>&1
ok "prune scopes removes only the given pull request" "[ \"\$(state_field '.scopes|length')\" = 1 ] && [ \"\$(state_field '.scopes[0].pr')\" = 10 ]"
write_state '{"shortReviewsUsed":1,"missesTotal":0,"sameMisses":{},"stopped":false,"stoppedReason":null,"stoppedAt":null,"scopes":[{"repo":"acme/test-app","pr":9,"head":"a","approvedBase":"b","paths":["a.sh"],"at":"x"},{"repo":"acme/other","pr":9,"head":"c","approvedBase":"d","paths":["b.sh"],"at":"x"}]}'
FACTORY_SF="$SF" HOME="$HOME" bash -c '. "$1/bin/lib.sh"; short_review_prune_scopes 9' _ "$SF" >/dev/null 2>&1
ok "prune scopes leaves the same pull request number in another repository" "[ \"\$(state_field '.scopes|length')\" = 1 ] && [ \"\$(state_field '.scopes[0].repo')\" = 'acme/other' ]"
write_state '{"shortReviewsUsed":1,"missesTotal":0,"sameMisses":{},"stopped":false,"stoppedReason":null,"stoppedAt":null,"scopes":[{"repo":"acme/test-app","pr":9,"head":"a","approvedBase":"b","paths":["a.sh"],"at":"x"},{"repo":"acme/other","pr":9,"head":"c","approvedBase":"d","paths":["b.sh"],"at":"x"}]}'
FACTORY_SF="$SF" HOME="$HOME" FACTORY_REPO_GH=acme/test-app bash -c '. "$1/bin/lib.sh"; short_review_prune_scopes 9' _ "$SF" >/dev/null 2>&1
ok "prune scopes removes only the matching repository and pull request" "[ \"\$(state_field '.scopes|length')\" = 1 ] && [ \"\$(state_field '.scopes[0].repo')\" = 'acme/other' ]"
rm -f "$STATE"
FACTORY_SF="$SF" HOME="$HOME" bash -c '. "$1/bin/lib.sh"; short_review_prune_scopes 9' _ "$SF" >/dev/null 2>&1
ok "prune scopes does not create a missing state file" "[ ! -e '$STATE' ]"

echo "--- resume refuses malformed state and clears misses while keeping the count"
printf 'not json' > "$STATE"; cp "$STATE" "$T/resume.before"
rc=0; out=$("$SF/bin/review-trial.sh" resume 2>&1) || rc=$?
: "$out"
ok "resume refuses a malformed state file, prints the problem and leaves the file unchanged" "[ $rc = 1 ] && printf '%s\n' \"\$out\" | grep -q 'refusing to resume: state file malformed' && cmp -s '$STATE' '$T/resume.before'"
write_state '{"shortReviewsUsed":7,"missesTotal":2,"sameMisses":{"abc":2},"stopped":true,"stoppedReason":"same-finding-twice","stoppedAt":"2026-01-01T00:00:00Z","scopes":[{"repo":"acme/test-app","pr":9,"head":"cccccccccccccccccccccccccccccccccccccccc","approvedBase":"dddddddddddddddddddddddddddddddddddddddd","paths":["a.sh"],"at":"2026-01-01T00:00:00Z"}]}'
rc=0; "$SF/bin/review-trial.sh" resume >/dev/null 2>&1 || rc=$?
ok "resume clears stopped, reason, misses and sameMisses while keeping count and scopes" "[ $rc = 0 ] && jq -e '.stopped==false and .stoppedReason==null and .stoppedAt==null and .missesTotal==0 and .sameMisses=={} and .shortReviewsUsed==7 and (.scopes|length)==1' '$STATE' >/dev/null"

echo "--- first hold plus complete creates the state file with shortReviewsUsed 1"
reset_state
new_claim FIRST1
ok "first hold plus complete setup: state file absent before complete" "[ ! -e '$STATE' ]"
"$SF/bin/review-trial.sh" hold FIRST1 9 "$CLAIM_HEAD" APPROVED "$T/f-short-ok.md" >/dev/null 2>&1 || true
rc=0; "$SF/bin/review-trial.sh" complete FIRST1 9 "$CLAIM_HEAD" APPROVED "$T/f-short-ok.md" "$T/qa.md" reviewer qa >/dev/null 2>&1 || rc=$?
ok "complete creates the state file with shortReviewsUsed 1" "[ $rc = 0 ] && [ -f '$STATE' ] && jq -e '.shortReviewsUsed==1' '$STATE' >/dev/null"

echo "passed: $pass, failed: $fail"
[ "$fail" = 0 ]
