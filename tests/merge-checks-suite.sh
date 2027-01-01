#!/bin/bash
# shellcheck disable=SC2034,SC2154
# tests/merge-checks-suite.sh [REPO_DIR]
# Check names, queued jobs and the verified commit cases.
# Stubbed suite for bin/merge.sh; uses the shared stubs and fixture in tests/merge-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/merge-lib.sh"

set_repo_pol '.merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait)'
echo "--- DEV-591: distinct check names, newest run per name"
set_check_policy() { jq --arg re "$1" --argjson n "$2" '.repositories["Test App"].checksRe=$re | .repositories["Test App"].requiredCheckCount=$n' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"; }
checks_lines() { FACTORY_CHECKS_RE="$1" bash -c '. "$1/bin/lib.sh"; checks_by_name' _ "$SF" <<< "$2"; }
checks_green() { FACTORY_CHECKS_RE="$1" bash -c '. "$1/bin/lib.sh"; lines=$(checks_by_name); checks_ok "$lines"' _ "$SF" <<< "$2"; }
checks_brief_for() { FACTORY_CHECKS_RE="$1" bash -c '. "$1/bin/lib.sh"; checks_brief "$(checks_by_name)"' _ "$SF" <<< "$2"; }
checks_re_names_for() { FACTORY_CHECKS_RE="$1" bash -c '. "$1/bin/lib.sh"; checks_re_names' _ "$SF"; }
LIT_RE='^(lint|tests|PR title|PR description)$'
PR92_JSON='[{"name":"lint","state":"pass"},{"name":"PR title","state":"pass"},{"name":"PR title","state":"pass"},{"name":"PR description","state":"pass"},{"name":"PR description","state":"pass"}]'
PR92_PASS_JSON='[{"name":"lint","state":"pass"},{"name":"PR title","state":"pass"},{"name":"PR title","state":"pass"},{"name":"PR description","state":"pass"},{"name":"PR description","state":"pass"},{"name":"tests","state":"pass"}]'
set_check_policy "$LIT_RE" 4
rc=0; checks_green "$LIT_RE" "$PR92_JSON" || rc=$?
ok "unit: duplicate passes with a required check absent is not green" "[ $rc -ne 0 ]"
rc=0; checks_green "$LIT_RE" "$PR92_PASS_JSON" || rc=$?
ok "unit: the same shape with tests present and passing is green" "[ $rc = 0 ]"
lines=$(checks_lines "$LIT_RE" "$PR92_JSON")
ok "unit: checks_by_name prints one line per distinct check name, sorted" "[ \"\$(printf '%s\\n' \"\$lines\" | wc -l | tr -d ' ')\" = 3 ] && printf '%s\\n' \"\$lines\" | grep -qxF \$'pass\tPR title' && ! printf '%s\\n' \"\$lines\" | grep -q 'tests'"
brief=$(checks_brief_for "$LIT_RE" "$PR92_JSON")
ok "unit: checks_brief names the required check still missing" "printf '%s\\n' \"\$brief\" | grep -q 'missing: tests'"
OLD_FAIL_JSON='[{"name":"lint","state":"fail","at":"2026-12-22T10:00:00Z"},{"name":"lint","state":"pass","at":"2026-12-22T11:00:00Z"},{"name":"tests","state":"pass","at":"2026-12-22T11:00:00Z"},{"name":"PR title","state":"pass","at":"2026-12-22T11:00:00Z"},{"name":"PR description","state":"pass","at":"2026-12-22T11:00:00Z"}]'
set_check_policy '^(lint|tests)$' 2
rc=0; checks_green '^(lint|tests)$' "$OLD_FAIL_JSON" || rc=$?
ok "unit: an older fail followed by a newer pass is green" "[ $rc = 0 ]"
OLD_PASS_PENDING_JSON='[{"name":"lint","state":"pass","at":"2026-12-22T10:00:00Z"},{"name":"lint","state":"pending","at":"2026-12-22T11:00:00Z"},{"name":"tests","state":"pass","at":"2026-12-22T11:00:00Z"}]'
rc=0; checks_green '^(lint|tests)$' "$OLD_PASS_PENDING_JSON" || rc=$?
# shellcheck disable=SC2034 # referenced by the ok assertion below
lines=$(checks_lines '^(lint|tests)$' "$OLD_PASS_PENDING_JSON")
ok "unit: an older pass with a newer pending run is not green and reports that name as pending" "[ $rc -ne 0 ] && printf '%s\\n' \"\$lines\" | grep -qxF \$'pending\tlint'"
NO_AT_LAST_PASS='[{"name":"lint","state":"fail"},{"name":"lint","state":"pass"},{"name":"tests","state":"pass"}]'
rc=0; checks_green '^(lint|tests)$' "$NO_AT_LAST_PASS" || rc=$?
# shellcheck disable=SC2034 # referenced by the ok assertion below
lines=$(checks_lines '^(lint|tests)$' "$NO_AT_LAST_PASS")
ok "unit: conflicting terminal runs with no at fail closed instead of taking the last pass" "[ $rc -ne 0 ] && printf '%s\\n' \"\$lines\" | grep -qxF \$'fail\tlint'"
NO_AT_LAST_FAIL='[{"name":"lint","state":"pass"},{"name":"lint","state":"fail"},{"name":"tests","state":"pass"}]'
rc=0; checks_green '^(lint|tests)$' "$NO_AT_LAST_FAIL" || rc=$?
ok "unit: conflicting terminal runs with no at fail closed when the fail is last too" "[ $rc -ne 0 ]"
NO_AT_SAME_PASS='[{"name":"lint","state":"pass"},{"name":"lint","state":"pass"},{"name":"tests","state":"pass"}]'
rc=0; checks_green '^(lint|tests)$' "$NO_AT_SAME_PASS" || rc=$?
ok "unit: duplicate passes with no at still agree on pass" "[ $rc = 0 ]"
NO_AT_PASS_AFTER_TIMESTAMP='[{"name":"lint","state":"pass","at":"2026-12-22T11:00:00Z"},{"name":"lint","state":"fail"},{"name":"tests","state":"pass"}]'
rc=0; checks_green '^(lint|tests)$' "$NO_AT_PASS_AFTER_TIMESTAMP" || rc=$?
# shellcheck disable=SC2034 # referenced by the ok assertion below
lines=$(checks_lines '^(lint|tests)$' "$NO_AT_PASS_AFTER_TIMESTAMP")
ok "unit: a terminal run without at cannot be ordered before or after a conflicting timestamped run" "[ $rc -ne 0 ] && printf '%s\\n' \"\$lines\" | grep -qxF \$'fail\tlint'"
NO_AT_OTHER_CONFLICT='[{"name":"lint","state":"pass","at":"2026-12-22T11:00:00Z"},{"name":"lint","state":"other"},{"name":"tests","state":"pass"}]'
rc=0; checks_green '^(lint|tests)$' "$NO_AT_OTHER_CONFLICT" || rc=$?
# shellcheck disable=SC2034 # referenced by the ok assertion below
lines=$(checks_lines '^(lint|tests)$' "$NO_AT_OTHER_CONFLICT")
ok "unit: a terminal run without at mixed with other states fails closed as other, not pass" "[ $rc -ne 0 ] && printf '%s\\n' \"\$lines\" | grep -qxF \$'other\tlint'"
EQUAL_AT_CONFLICT='[{"name":"lint","state":"pass","at":"2026-12-22T11:00:00Z"},{"name":"lint","state":"fail","at":"2026-12-22T11:00:00Z"},{"name":"tests","state":"pass"}]'
rc=0; checks_green '^(lint|tests)$' "$EQUAL_AT_CONFLICT" || rc=$?
# shellcheck disable=SC2034 # referenced by the ok assertion below
lines=$(checks_lines '^(lint|tests)$' "$EQUAL_AT_CONFLICT")
ok "unit: equal timestamps with conflicting terminal states fail closed" "[ $rc -ne 0 ] && printf '%s\\n' \"\$lines\" | grep -qxF \$'fail\tlint'"
# Start order and finish order differ: run A starts at 10:00 and passes at 10:05 on finish time but is older by start
# time than run B, which starts at 10:01 and fails at 10:02. Ordering by start time must keep the newer failure, so an
# older run that finished late can never turn it into a false green.
START_FINISH_DIFFER_FAIL='[{"name":"lint","state":"pass","at":"2026-12-22T10:00:00Z"},{"name":"lint","state":"fail","at":"2026-12-22T10:01:00Z"},{"name":"tests","state":"pass","at":"2026-12-22T10:00:00Z"}]'
rc=0; checks_green '^(lint|tests)$' "$START_FINISH_DIFFER_FAIL" || rc=$?
# shellcheck disable=SC2034 # referenced by the ok assertion below
lines=$(checks_lines '^(lint|tests)$' "$START_FINISH_DIFFER_FAIL")
ok "unit: start order beats finish order, older pass finishing late does not override newer fail" "[ $rc -ne 0 ] && printf '%s\\n' \"\$lines\" | grep -qxF \$'fail\tlint'"
# The mirror: an older fail starts at 10:00 and finishes at 10:05, a newer pass starts at 10:01 and finishes at 10:02.
START_FINISH_DIFFER_PASS='[{"name":"lint","state":"pass","at":"2026-12-22T10:01:00Z"},{"name":"lint","state":"fail","at":"2026-12-22T10:00:00Z"},{"name":"tests","state":"pass","at":"2026-12-22T10:01:00Z"}]'
rc=0; checks_green '^(lint|tests)$' "$START_FINISH_DIFFER_PASS" || rc=$?
ok "unit: start order beats finish order, newer pass started after an older fail is green" "[ $rc = 0 ]"
ZERO_AT_JSON='[{"name":"lint","state":"fail","at":"0001-01-01T00:00:00Z"},{"name":"lint","state":"pass"},{"name":"tests","state":"pass"}]'
rc=0; checks_green '^(lint|tests)$' "$ZERO_AT_JSON" || rc=$?
# shellcheck disable=SC2034 # referenced by the ok assertion below
lines=$(checks_lines '^(lint|tests)$' "$ZERO_AT_JSON")
ok "unit: the zero timestamp is ignored like a missing at and conflicting runs fail closed" "[ $rc -ne 0 ] && printf '%s\\n' \"\$lines\" | grep -qxF \$'fail\tlint'"
names=$(checks_re_names_for "$LIT_RE")
ok "unit: checks_re_names returns the literal required names for an anchored alternation" "[ \"\$names\" = \$'lint\\ntests\\nPR title\\nPR description' ]"
# shellcheck disable=SC2034 # referenced by the ok assertion below
names=$(checks_re_names_for '^(build|test)')
ok "unit: checks_re_names returns nothing for an unanchored regex" "[ -z \"\$names\" ]"
# A mixed literal/metacharacter alternation must print nothing, never the literal parts before the metacharacter,
# and checks_brief must fall back to the shortfall count rather than naming a partial required list.
# shellcheck disable=SC2034 # referenced by the ok assertion below
names=$(checks_re_names_for '^(lint|tests-.*)$')
ok "unit: checks_re_names returns nothing for a mixed literal and metacharacter alternation" "[ -z \"\$names\" ]"
set_check_policy '^(lint|tests-.*)$' 2
# shellcheck disable=SC2034 # referenced by the ok assertion below
brief=$(checks_brief_for '^(lint|tests-.*)$' '[{"name":"lint","state":"pass"}]')
ok "unit: checks_brief reports the shortfall count for a mixed pattern, not a partial required list" "printf '%s\\n' \"\$brief\" | grep -q '1 of 2 required checks reported' && ! printf '%s\\n' \"\$brief\" | grep -q 'missing:'"
set_check_policy '^(build|test)' 4
# shellcheck disable=SC2034 # referenced by the ok assertion below
brief=$(checks_brief_for '^(build|test)' '[{"name":"build","state":"pass"}]')
ok "unit: checks_brief reports the shortfall count when names are not literal" "printf '%s\\n' \"\$brief\" | grep -q '1 of 4 required checks reported'"

echo "--- DEV-606: queued runs, checks_queued_wait and ci_total_wait_minutes"
set_check_policy '^(lint|tests)$' 2
QUEUED_ONLY='[{"name":"lint","state":"pending","queued":true},{"name":"tests","state":"pass"}]'
# shellcheck disable=SC2034 # referenced by the ok assertion below
lines=$(checks_lines '^(lint|tests)$' "$QUEUED_ONLY")
ok "unit: a name whose only run is queued prints queued" "printf '%s\\n' \"\$lines\" | grep -qxF \$'queued\tlint'"
rc=0; checks_green '^(lint|tests)$' "$QUEUED_ONLY" || rc=$?
ok "unit: a queued required check is not green" "[ $rc -ne 0 ]"
QUEUED_AND_RUNNING='[{"name":"lint","state":"pending","queued":true},{"name":"lint","state":"pending"},{"name":"tests","state":"pass"}]'
# shellcheck disable=SC2034 # referenced by the ok assertion below
lines=$(checks_lines '^(lint|tests)$' "$QUEUED_AND_RUNNING")
ok "unit: a name with a queued run and a running run prints pending" "printf '%s\\n' \"\$lines\" | grep -qxF \$'pending\tlint'"
rc=0; checks_green '^(lint|tests)$' "$QUEUED_AND_RUNNING" || rc=$?
ok "unit: a queued run next to a running run is not green" "[ $rc -ne 0 ]"
NO_QUEUED_FIELD='[{"name":"lint","state":"pending"},{"name":"tests","state":"pass"}]'
# shellcheck disable=SC2034 # referenced by the ok assertion below
lines=$(checks_lines '^(lint|tests)$' "$NO_QUEUED_FIELD")
ok "unit: a fixture with no queued field keeps printing pending" "printf '%s\\n' \"\$lines\" | grep -qxF \$'pending\tlint'"
rc=0; checks_green '^(lint|tests)$' "$NO_QUEUED_FIELD" || rc=$?
ok "unit: a pending run without a queued field is not green" "[ $rc -ne 0 ]"
queued_wait() { bash -c '. "$1/bin/lib.sh"; checks_queued_wait "$2"' _ "$SF" "$1"; }
rc=0; queued_wait $'queued\tlint\nqueued\ttests' || rc=$?
ok "unit: checks_queued_wait is true when every unfinished check is queued" "[ $rc = 0 ]"
rc=0; queued_wait $'queued\tlint\npending\ttests' || rc=$?
ok "unit: checks_queued_wait is false for queued plus pending" "[ $rc = 1 ]"
rc=0; queued_wait $'queued\tlint\nother\ttests' || rc=$?
ok "unit: checks_queued_wait is false for queued plus other" "[ $rc = 1 ]"
rc=0; queued_wait $'pass\tlint\npass\ttests' || rc=$?
ok "unit: checks_queued_wait is false when all checks pass" "[ $rc = 1 ]"
rc=0; queued_wait '' || rc=$?
ok "unit: checks_queued_wait is false for empty input" "[ $rc = 1 ]"
ci_total_for() { jq "$1" "$SF/intake-policy.json" > "$T/ctp.json" && FACTORY_POLICY="$T/ctp.json" bash -c '. "$1/bin/lib.sh"; ci_total_wait_minutes' _ "$SF"; }
ok "unit: ci_total_wait_minutes falls back to 60 when the setting is missing" "[ \"\$(ci_total_for 'del(.merge.ciTotalWaitMaxMinutes)')\" = 60 ]"
for bad in 0 12.5 '"x"' null; do
  ok "unit: ci_total_wait_minutes falls back to 60 for $bad" "[ \"\$(ci_total_for \".merge.ciTotalWaitMaxMinutes=\$bad\")\" = 60 ]"
done
ok "unit: ci_total_wait_minutes returns a valid value" "[ \"\$(ci_total_for '.merge.ciTotalWaitMaxMinutes=90')\" = 90 ]"
ok "unit: ci_total_wait_minutes normalizes a decimal whole number to a plain integer" "[ \"\$(ci_total_for '.merge.ciTotalWaitMaxMinutes=90.0')\" = 90 ]"
ok "unit: ci_total_wait_minutes normalizes scientific notation to a plain integer" "[ \"\$(ci_total_for '.merge.ciTotalWaitMaxMinutes=1e2')\" = 100 ]"

# End to end through bin/merge.sh: PR 92 shape with the required tests check absent must not park.
set_check_policy "$LIT_RE" 4
fresh_claim
rc=$(GH_TRY_FAST=1 STUB_CHECKS_JSON="$PR92_JSON" run)
ok "e2e: duplicate passes with tests absent does not exit 5 or park awaiting approval" "[ $rc != 5 ] && jq -e '.stage!=\"awaiting-approval\"' '$ST' >/dev/null && ! grep -q 'awaiting-merge-approval' '$STUB_LOG'"
ok "e2e: no This PR is green comment is posted" "! grep -q 'This PR is green' '$STUB_LOG'"
ok "e2e: output names tests as still missing" "grep -q 'tests' '$T/out' && grep -q 'missing: tests' '$T/out'"

# End to end with tests present and passing parks as before.
fresh_claim
rc=$(GH_TRY_FAST=1 STUB_CHECKS_JSON="$PR92_PASS_JSON" run)
ok "e2e: the same policy with a passing tests run parks as awaiting-approval (exit 5)" "[ $rc = 5 ] && jq -e '.stage==\"awaiting-approval\"' '$ST' >/dev/null && grep -q 'pr edit 5 -R acme/test-app --add-label awaiting-merge-approval' '$STUB_LOG'"

# End to end older fail plus newer pass does not stop the sweep with CI failed.
fresh_claim
rc=$(GH_TRY_FAST=1 STUB_CHECKS_JSON="$OLD_FAIL_JSON" run)
ok "e2e: older fail plus newer pass does not stop with CI failed and parks" "[ $rc = 5 ] && ! grep -q 'CI failed' '$T/out' && jq -e '.stage==\"awaiting-approval\"' '$ST' >/dev/null"

# End to end start order and finish order differ: run A starts earlier and passes later (finish 10:05), run B starts
# later and fails earlier (finish 10:02). Newest by start is the failure, so the gate must not pass it.
fresh_claim
set_check_policy '^(lint|tests)$' 2
START_FINISH_E2E='[{"name":"lint","state":"pass","at":"2026-12-22T10:00:00Z"},{"name":"lint","state":"fail","at":"2026-12-22T10:01:00Z"},{"name":"tests","state":"pass","at":"2026-12-22T10:00:00Z"}]'
rc=$(GH_TRY_FAST=1 STUB_CHECKS_JSON="$START_FINISH_E2E" run)
ok "e2e: a newer failure whose predecessor passed later stops with CI failed" "[ $rc != 5 ] && grep -q 'CI failed' '$T/out' && jq -e '.stage!=\"awaiting-approval\"' '$ST' >/dev/null"

echo "--- DEV-606: queued required jobs do not count toward the 40 minute CI timeout"
set_check_policy '^(build|test)' 2
jq '.merge.allowBotMerge=false | del(.merge.ciTotalWaitMaxMinutes)' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
fresh_claim
rc=$(GH_TRY_FAST=1 FACTORY_CI_POLL_SECONDS=300 STUB_CHECKS_QUEUED_POLLS=10 run)
ok "e2e: a required job queued past the active budget then passing still parks without CI timeout or NEEDS HUMAN" "[ $rc = 5 ] && ! grep -q 'CI timeout' '$T/out' && ! grep -q 'NEEDS HUMAN' '$T/out' && grep -q 'awaiting approval' '$T/out'"
fresh_claim
rc=$(GH_TRY_FAST=1 FACTORY_CI_POLL_SECONDS=300 STUB_CHECKS_JSON='[{"name":"build","state":"pending"},{"name":"test","state":"pass"}]' run)
ok "e2e: a running required job past the active budget still fails with CI timeout and exit 2" "[ $rc = 2 ] && grep -q 'CI timeout' '$T/out' && grep -q 'build=pending' '$T/out'"
jq '.merge.ciTotalWaitMaxMinutes=90' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
fresh_claim
rc=$(GH_TRY_FAST=1 FACTORY_CI_POLL_SECONDS=300 STUB_CHECKS_QUEUED_POLLS=100 run)
ok "e2e: a job queued for the whole wait ends at the total limit with the queue timeout message and exit 2" "[ $rc = 2 ] && grep -q 'CI queue timeout after 90 minutes: required jobs never got a machine' '$T/out' && grep -q 'build=queued' '$T/out' && ! grep -q 'CI timeout:' '$T/out'"
ok "e2e: the queued whole-wait case polled exactly the 90 minute total budget" "[ \"\$(cat '$STUB_CHECKS_COUNTER')\" = 18 ]"
fresh_claim
rc=$(GH_TRY_FAST=1 FACTORY_CI_POLL_SECONDS=300 STUB_CHECKS_QUEUED_POLLS=12 STUB_CHECKS_AFTER_QUEUED_JSON='[{"name":"build","state":"pending"},{"name":"test","state":"pass"}]' run)
ok "e2e: queued then running past the total limit fails with CI timeout, not the queue message" "[ $rc = 2 ] && grep -q 'CI timeout:.*build=pending' '$T/out' && ! grep -q 'queue timeout' '$T/out' && [ \"\$(cat '$STUB_CHECKS_COUNTER')\" = 18 ]"
fresh_claim
rc=$(GH_TRY_FAST=1 FACTORY_CI_POLL_SECONDS=300 STUB_CHECKS_QUEUED_POLLS=12 STUB_CHECKS_FAIL_AFTER=12 run)
ok "e2e: queued polls then a failed read past the total limit do not claim the jobs never got a machine" "[ $rc = 2 ] && grep -q 'CI timeout, last error:' '$T/out' && ! grep -q 'queue timeout' '$T/out'"
jq 'del(.merge.ciTotalWaitMaxMinutes)' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
fresh_claim
rc=$(GH_TRY_FAST=1 FACTORY_CI_POLL_SECONDS=300 STUB_CHECKS_JSON='[{"name":"build","state":"pending","queued":true},{"name":"test","state":"pending","queued":false}]' run)
ok "e2e: a running job is not sheltered by a queued sibling and hits CI timeout" "[ $rc = 2 ] && grep -q 'CI timeout' '$T/out' && ! grep -q 'queue timeout' '$T/out'"
fresh_claim
rc=$(GH_TRY_FAST=1 FACTORY_CI_POLL_SECONDS=300 STUB_CHECKS_QUEUED_POLLS=100 run)
ok "e2e: with merge.ciTotalWaitMaxMinutes missing the wait ends at the 60 minute default with the new message" "[ $rc = 2 ] && grep -q 'CI queue timeout after 60 minutes: required jobs never got a machine' '$T/out' && [ \"\$(cat '$STUB_CHECKS_COUNTER')\" = 12 ]"

echo "--- DEV-592: merge only the verified commit on GitHub"
jq '.merge.allowBotMerge=true | .merge.mode="onApproval" | del(.merge.reviewWait) | del(.repositories["Test App"].preMergeStatus, .repositories["Test App"].preMergeStatusLabel) | .repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=2' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
dev592_fresh() { echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$ST592"; rm -f "$STUB_HEAD_FILE"; : > "$SF/logs/factory.jsonl"; }
export STUB_APPROVED=1
dev592_fresh
rc=$(GH_TRY_FAST=1 run)
ok "approved GitHub merge pins the verified head as --match-head-commit" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && grep -qF 'pr merge 5 -R acme/test-app --squash --subject Test (#5) --body Authored by AI --match-head-commit abc123' '$STUB_LOG'"
dev592_fresh
rc=$(GH_TRY_FAST=1 STUB_MERGE_RC=1 STUB_MERGE_OUT='Head branch was modified. Review and try the merge again.' STUB_HEAD_MOVE_AFTER=5 STUB_HEAD_MOVED_TO=def456 run)
ok "a refused merge call after a push (head moved during the merge call) exits 6, logs the reason and never merges" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'NEEDS HUMAN' '$T/out' && grep -q 'api error, will retry on next sweep: squash merge of PR 5 failed (exit 1): Head branch was modified. Review and try the merge again.; PR head moved from abc123 to def456, will re-verify on next sweep' '$T/out' && jq -e '.stage==\"merging\"' '$ST592' >/dev/null"
ok "the refused merge reason and exit code are logged" "grep -q 'api error, will retry on next sweep: squash merge of PR 5 failed (exit 1): Head branch was modified. Review and try the merge again.; PR head moved from abc123 to def456' '$SF/logs/factory.jsonl' && ! grep -q 'NEEDS HUMAN' '$SF/logs/factory.jsonl'"
ok "the refused merge call still carried the verified head pin" "grep -qF 'pr merge 5 -R acme/test-app --squash --subject Test (#5) --body Authored by AI --match-head-commit abc123' '$STUB_LOG'"
dev592_fresh
rc=$(GH_TRY_FAST=1 STUB_MERGE_RC=1 STUB_MERGE_OUT='Protected branch update failed: approvals required.' run)
ok "a refused GitHub merge call on an unchanged head exits 2 as needs human, not an API error retry" "[ $rc = 2 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'merge did not complete: open.* (merge call exit 1: Protected branch update failed: approvals required.)' '$T/out' && ! grep -q 'api error' '$T/out'"
ok "the refused GitHub merge reason and exit code are logged as needs human" "grep -q 'NEEDS HUMAN: merge did not complete: open.* (merge call exit 1: Protected branch update failed: approvals required.)' '$SF/logs/factory.jsonl' && ! grep -q 'api error' '$SF/logs/factory.jsonl'"
ok "the refused GitHub merge call still carried the verified head pin" "grep -qF 'pr merge 5 -R acme/test-app --squash --subject Test (#5) --body Authored by AI --match-head-commit abc123' '$STUB_LOG'"
dev592_fresh
rc=$(GH_TRY_FAST=1 STUB_MERGE_RC=1 STUB_MERGE_OUT='Head branch was modified. Review and try the merge again.' STUB_HEAD_MOVE_AFTER=5 STUB_HEAD_MOVED_TO='' run)
ok "an unreadable head after a refused GitHub merge call exits 6 and never retries a permanent refusal as unchanged" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'could not read the PR head to check whether it moved' '$T/out'"
dev592_fresh
rc=$(GH_TRY_FAST=1 STUB_HEAD_MOVE_AFTER=4 STUB_HEAD_MOVED_TO=def456 run)
ok "a head that moves between verify_common and the final recheck exits 6 and never merges" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'head moved after the last check' '$T/out'"
ok "the moved head reason is logged" "grep -q 'head moved after the last check (was abc123, now def456)' '$SF/logs/factory.jsonl'"
dev592_fresh
rc=$(GH_TRY_FAST=1 STUB_CHECKS_RED_AFTER=3 run)
ok "CI no longer green at the final recheck exits 6 and never merges" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'CI is no longer green on PR 5 before merging' '$T/out'"
dev592_fresh
rc=$(GH_TRY_FAST=1 STUB_HEAD_MOVE_AFTER=4 STUB_HEAD_MOVED_TO='' run)
ok "an unreadable head at the final recheck exits 6, says the read was empty and never merges" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q \"could not read PR 5's head before the final check: the answer was empty\" '$T/out' && ! grep -q 'head moved after the last check' '$T/out'"
dev592_fresh
rc=$(GH_TRY_FAST=1 STUB_UPDATE_RC=1 STUB_UPDATE_OUT='HTTP 500' run)
ok "a non-conflict update-branch failure exits 6 and never merges" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'could not update PR 5 from main' '$T/out' && grep -q 'HTTP 500' '$T/out'"
ok "the non-conflict update failure keeps the owner approval and leaves the claim stage at merging" "'$SF/bin/approval.sh' ENG-1 5 | grep -q 'label merge-approved' && jq -e '.stage==\"merging\"' '$ST592' >/dev/null && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG'"
dev592_fresh
rc=$(GH_TRY_FAST=1 STUB_UPDATE_RC=1 STUB_UPDATE_OUT='Rebase conflict' run)
ok "a conflict reported by update-branch still ends as exit 4" "[ $rc = 4 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'merge conflicts with main' '$T/out'"
dev592_fresh
cp "$SF/bin/merge.sh" "$T/merge.real"
sed '/^\[ -n "\$VERIFIED_HEAD" \]/s/^/VERIFIED_HEAD=""; /' "$T/merge.real" > "$SF/bin/merge.sh"; chmod +x "$SF/bin/merge.sh"
rc=$(GH_TRY_FAST=1 run)
mv "$T/merge.real" "$SF/bin/merge.sh"; chmod +x "$SF/bin/merge.sh"
ok "the no verified head guard exits 6 with its reason and never calls merge" "[ $rc = 6 ] && [ ! -e '$STUB_LOG.merge' ] && grep -q 'no verified head sha was recorded before merging PR 5' '$T/out' && ! grep -q '^gh pr merge' '$STUB_LOG'"

echo "--- DEV-593: merge time update from base only when behind, skipped when already up to date"
dev593_fresh() { echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$ST592"; rm -f "$STUB_HEAD_FILE"; : > "$SF/logs/factory.jsonl"; }
dev593_fresh
rc=$(GH_TRY_FAST=1 run)
ok "(a) behind at merge time calls pr update-branch, waits 60 seconds, re-reads checks and merges" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && grep -q 'pr update-branch' '$STUB_LOG' && grep -qx 'sleep 60' '$STUB_LOG' && grep -q '^update from base: updated$' '$T/out' && [ \$(grep -c 'statusCheckRollup' '$STUB_LOG') -ge 3 ]"
dev593_fresh
rc=$(GH_TRY_FAST=1 STUB_MERGE_STATE_PR=clean STUB_BRANCH_TIP=basetip000 STUB_OLD_MB=basetip000 run)
ok "(b) already up to date never calls pr update-branch, never sleeps 60, re-reads checks and still merges" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && ! grep -q 'pr update-branch' '$STUB_LOG' && ! grep -q '^sleep 60' '$STUB_LOG' && [ \$(grep -c 'statusCheckRollup' '$STUB_LOG') -ge 3 ]"
ok "(b) prints and logs the skip line" "grep -q '^update from base: skipped, PR 5 is already up to date with main$' '$T/out' && grep -q 'update from base: skipped, PR 5 is already up to date with main' '$SF/logs/factory.jsonl'"
dev593_fresh
rc=$(GH_TRY_FAST=1 STUB_MERGE_STATE_PR=conflict run)
ok "(c) a conflict reported before the update exits 4 with no update call and no merge" "[ $rc = 4 ] && [ ! -e '$STUB_LOG.merge' ] && ! grep -q 'pr update-branch' '$STUB_LOG' && grep -q 'merge conflicts with main, remediation needed' '$T/out'"
dev593_fresh
rc=$(GH_TRY_FAST=1 STUB_MERGE_STATE_PR=unknown run)
ok "(d) unknown at merge time still updates the branch, waits 60 seconds and merges" "[ $rc = 0 ] && [ -e '$STUB_LOG.merge' ] && grep -q 'pr update-branch' '$STUB_LOG' && grep -qx 'sleep 60' '$STUB_LOG'"

echo "--- DEV-741: checksGreenHead and checksGreenAt are recorded after the pre-update green CI wait"
dev593_fresh
rc=$(GH_TRY_FAST=1 STUB_UPDATE_RC=1 STUB_UPDATE_OUT='HTTP 500' run)
ok "checksGreenHead and checksGreenAt are recorded before a branch update" "[ $rc = 6 ] && jq -e \".checksGreenHead==\\\"abc123\\\" and (.checksGreenAt | type) == \\\"string\\\" and (.checksGreenAt | length) == 20\" '$ST592' >/dev/null"
dev593_fresh
rc=$(GH_TRY_FAST=1 STUB_CHECKS_RED_AFTER=1 run)
ok "checksGreenHead and checksGreenAt are not written when the pre-update CI wait fails" "[ $rc = 2 ] && ! grep -q 'pr update-branch' '$STUB_LOG' && jq -e \"(has(\\\"checksGreenHead\\\")|not) and (has(\\\"checksGreenAt\\\")|not)\" '$ST592' >/dev/null"
dev593_fresh
rc=$(GH_TRY_FAST=1 STUB_UPDATE_RC=1 STUB_UPDATE_OUT='HTTP 500' STUB_HEAD_MOVE_AFTER=2 STUB_HEAD_MOVED_TO=def456 run)
ok "checksGreenHead and checksGreenAt are cleared when the head moved around the pre-update CI wait" "[ $rc = 6 ] && jq -e \"(.checksGreenHead // null) == null and (.checksGreenAt // null) == null\" '$ST592' >/dev/null"
dev593_fresh
rc=$(GH_TRY_FAST=1 STUB_UPDATE_RC=1 STUB_UPDATE_OUT='HTTP 500' STUB_HEAD_FAIL_N=3 run)
ok "a failed head read around the pre-update CI wait clears the green head and does not stop the update" "[ $rc = 6 ] && grep -q 'could not update PR 5 from main' '$T/out' && jq -e \"(.checksGreenHead // null) == null and (.checksGreenAt // null) == null\" '$ST592' >/dev/null"
unset STUB_APPROVED


echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
