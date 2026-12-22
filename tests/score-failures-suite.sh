#!/bin/bash
# tests/score-failures-suite.sh [REPO_DIR]
# Stub suite for bin/score-failures.sh: reports each merged pull request whose scoring failed once, with its
# reason, wakes the pending gate for a new failure, stays quiet after the report, ignores legacy lines without
# the score_failed event, writes state atomically and rejects bad arguments and unreadable inputs.
# Uses temp dirs only; no network, forge or real HOME.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-score-failures.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
SF="$T/sf"; LOG="$SF/logs/factory.jsonl"; STATE="$SF/state/score-failures-reported.json"
mkdir -p "$SF/logs" "$SF/state"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
run() { FACTORY_SF="$SF" "$D/bin/score-failures.sh" "$@" > "$T/out" 2> "$T/err"; }
reset() { rm -f "$LOG" "$STATE"; mkdir -p "$SF/logs" "$SF/state"; }
event() { # TS PROJECT PR SCORER REASON
  jq -nc --arg t "$1" --arg p "$2" --argjson pr "$3" --arg s "$4" --arg r "$5" \
    '{time:$t,project:$p,issue:null,stage:"score",result:("FAILED: "+$r),event:"score_failed",pr:$pr,scorer:$s,reason:$r}' >> "$LOG"
}

echo "--- one logged score_failed event is reported once"
reset
event "2026-12-21T10:00:00Z" "Test App" 57 "scope-adherence" "judge vendor/x is not in policy scoring.judgeModels for scope-adherence"
run; rc=$?
ok "a new failure is reported with project, pull request, scorer and reason" "[ $rc = 0 ] && grep -q 'project Test App' '$T/out' && grep -q 'PR #57' '$T/out' && grep -q 'scope-adherence' '$T/out' && grep -q 'not in policy scoring.judgeModels' '$T/out'"
ok "the state file records the reported pull request" "[ -f '$STATE' ] && jq -e '.[\"Test App#57\"].ts == \"2026-12-21T10:00:00Z\" and (.[\"Test App#57\"].reason|contains(\"not in policy\"))' '$STATE' >/dev/null"
ok "the report is appended to logs/factory.jsonl" "grep -q 'score failure reported for PR 57' '$LOG'"

echo "--- a second run after the report stays quiet"
run; rc=$?
ok "second run prints no new scoring failures and exits 0" "[ $rc = 0 ] && grep -qx 'no new scoring failures' '$T/out' && ! grep -q 'not in policy scoring.judgeModels' '$T/out'"
ok "the second run appends no duplicate report line" "[ \"\$(grep -c 'score failure reported for PR 57' '$LOG')\" = 1 ]"

echo "--- a newer failure on the same pull request is reported again"
event "2026-12-21T11:00:00Z" "Test App" 57 "scope-adherence" "judge start failed for scope-adherence"
run; rc=$?
ok "a newer failure on the same pull request is reported again with the new reason" "[ $rc = 0 ] && grep -q 'PR #57' '$T/out' && grep -q 'judge start failed' '$T/out'"
ok "a repeat report lists only events newer than the recorded timestamp" "! grep -q 'not in policy scoring.judgeModels' '$T/out'"
ok "the state file moves to the newest timestamp" "jq -e '.[\"Test App#57\"].ts == \"2026-12-21T11:00:00Z\"' '$STATE' >/dev/null"

echo "--- two failures in the same second are reported separately when the reporter runs between them"
reset
event "2026-12-21T15:00:00Z" "Test App" 63 "scope-adherence" "judge start failed for scope-adherence"
run; rc=$?
ok "the first failure in the second is reported" "[ $rc = 0 ] && grep -q 'PR #63' '$T/out' && grep -q 'judge start failed for scope-adherence' '$T/out'"
event "2026-12-21T15:00:00Z" "Test App" 63 "review-quality" "judge worktree create failed for review-quality"
run --pending; rc=$?
ok "a second failure in the same second wakes the pending gate" "[ $rc = 0 ] && [ ! -s '$T/out' ]"
run; rc=$?
ok "the second failure in the same second is reported with its own reason" "[ $rc = 0 ] && grep -q 'PR #63' '$T/out' && grep -q 'review-quality' '$T/out' && grep -q 'judge worktree create failed' '$T/out'"
ok "the state file records both consumed events" "jq -e '.[\"Test App#63\"].count == 2 and .[\"Test App#63\"].ts == \"2026-12-21T15:00:00Z\"' '$STATE' >/dev/null"
run; rc=$?
ok "a later run after both same-second failures stays quiet" "[ $rc = 0 ] && grep -qx 'no new scoring failures' '$T/out'"

echo "--- a legacy timestamp-only state file still suppresses already reported events"
reset
event "2026-12-21T16:00:00Z" "Test App" 64 "scope-adherence" "old reason"
printf '%s\n' '{"Test App#64":{"ts":"2026-12-21T16:00:00Z","reason":"old reason"}}' > "$STATE"
run; rc=$?
ok "a legacy state file does not re-report an event at its recorded timestamp" "[ $rc = 0 ] && grep -qx 'no new scoring failures' '$T/out'"
event "2026-12-21T16:00:01Z" "Test App" 64 "review-quality" "new reason"
run; rc=$?
ok "a later event after a legacy state file is reported and migrated to a count" "[ $rc = 0 ] && grep -q 'PR #64' '$T/out' && grep -q 'new reason' '$T/out' && jq -e '.[\"Test App#64\"].count == 2' '$STATE' >/dev/null"

echo "--- two scorers failing on one pull request give one line"
reset
event "2026-12-21T12:00:00Z" "Test App" 60 "scope-adherence" "judge worktree create failed for scope-adherence"
event "2026-12-21T12:00:01Z" "Test App" 60 "review-quality" "judge worktree create failed for review-quality"
run; rc=$?
ok "two failed scorers on one pull request print one report line naming both" "[ $rc = 0 ] && [ \"\$(grep -c 'PR #60' '$T/out')\" = 1 ] && grep -q 'scope-adherence' '$T/out' && grep -q 'review-quality' '$T/out' && grep -q 'worktree create failed' '$T/out'"

echo "--- legacy lines with no event field are ignored"
reset
printf '%s\n' '{"time":"2026-12-21T12:00:00Z","project":"Test App","issue":"DEV-1","stage":"score","result":"FAILED: judge vendor/x is not in policy models.spec-validator"}' > "$LOG"
run; rc=$?
ok "a legacy FAILED line with no event field is ignored" "[ $rc = 0 ] && grep -qx 'no new scoring failures' '$T/out' && [ ! -e '$STATE' ]"

echo "--- --dry writes nothing and the state write is atomic"
reset
event "2026-12-21T13:00:00Z" "Test App" 61 "scope-adherence" "judge vendor/x is not in policy scoring.judgeModels for scope-adherence"
lines_before=$(wc -l < "$LOG" | tr -d ' ')
run --dry; rc=$?
ok "--dry prints the same report" "[ $rc = 0 ] && grep -q 'PR #61' '$T/out' && grep -q 'not in policy scoring.judgeModels' '$T/out'"
ok "--dry writes no state file and appends no report line" "[ ! -e '$STATE' ] && [ \"\$(wc -l < '$LOG' | tr -d ' ')\" = '$lines_before' ]"
run; rc=$?
ok "the default run writes the state file atomically and leaves no temp file behind" "[ $rc = 0 ] && [ -f '$STATE' ] && [ -z \"\$(find '$SF/state' -maxdepth 1 -name '*.tmp*' -print)\" ] && jq -e '.[\"Test App#61\"] != null' '$STATE' >/dev/null"

echo "--- --pending gate"
reset
event "2026-12-21T14:00:00Z" "Test App" 62 "scope-adherence" "judge vendor/x is not in policy scoring.judgeModels for scope-adherence"
lines_before=$(wc -l < "$LOG" | tr -d ' ')
run --pending; rc=$?
ok "--pending exits 0 with a new failure and prints nothing" "[ $rc = 0 ] && [ ! -s '$T/out' ]"
ok "--pending writes no state file and appends nothing" "[ ! -e '$STATE' ] && [ \"\$(wc -l < '$LOG' | tr -d ' ')\" = '$lines_before' ]"
run; rc=$?
run --pending; rc=$?
ok "--pending exits 1 with no new failure" "[ $rc = 1 ] && [ ! -s '$T/out' ]"
mv "$LOG" "$T/log.saved"; mkdir -p "$LOG"
run --pending; rc=$?
ok "--pending exits 2 on an unreadable log" "[ $rc = 2 ] && [ -s '$T/err' ]"
rmdir "$LOG"; mv "$T/log.saved" "$LOG"
mv "$STATE" "$T/state.saved"; mkdir -p "$STATE"
run --pending; rc=$?
ok "--pending exits 2 on an unreadable state file" "[ $rc = 2 ] && [ -s '$T/err' ]"
rmdir "$STATE"; mv "$T/state.saved" "$STATE"

echo "--- unknown argument"
run --bogus; rc=$?
ok "an unknown argument exits 2" "[ $rc = 2 ] && grep -q 'unknown argument' '$T/err'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
