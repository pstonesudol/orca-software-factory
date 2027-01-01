#!/bin/bash
# shellcheck disable=SC2034,SC2154
# tests/merge-scoring-suite.sh [REPO_DIR]
# Scoring and interruption cases.
# Stubbed suite for bin/merge.sh; uses the shared stubs and fixture in tests/merge-lib.sh.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/merge-lib.sh"

set_repo_pol '.merge.allowBotMerge=true | .merge.mode="onApproval"'
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$SF/state/claims/test-app/ENG-1/state.json"
score() { FACTORY_POLICY="$T/scoring" "$SF/bin/score-pr.sh" 5 --dry --only scope-adherence --builder-model "$1"; }
# Acceptance 1: a Claude-built stage is judged by DeepSeek even when models.spec-validator lists only Claude models.
jq '.scoring={families:{claude:["claude-"], deepseek:["deepseek-"]}, judgeFor:{claude:"opencode-go/deepseek-v4.1-flash", deepseek:"claude-agent/claude-sonnet-5"}} |
    .models["spec-validator"]=["claude-agent/claude-sonnet-5"]' "$SF/intake-policy.json" > "$T/scoring"
ok "a Claude-built stage with only Claude in models.spec-validator is judged by DeepSeek" "score claude-agent/claude-sonnet-5 | grep -q 'judge=opencode-go/deepseek-v4.1-flash'"
jq '.scoring={families:{alpha:["alpha-"], beta:["beta-"]}, judgeFor:{alpha:"vendor/beta-2"}} |
    .models["spec-validator"]=["vendor/beta-2"]' "$SF/intake-policy.json" > "$T/scoring"
ok "scoring selects the configured cross-family judge" "score vendor/alpha-1 | grep -q 'judge=vendor/beta-2'"
ok "the dry plan starts no worker" "score vendor/alpha-1 | grep -q 'no worker started'"
: > "$SF/logs/factory.jsonl"
jq '.scoring={families:{alpha:["alpha-"], beta:["beta-"]}, judgeFor:{alpha:"vendor/beta-2"}, judgeModels:["vendor/gamma-1"]}' "$SF/intake-policy.json" > "$T/scoring"
rc=0; score vendor/alpha-1 > "$T/out" 2>&1 || rc=$?
ok "a judge missing from explicit scoring.judgeModels is refused with its reason and the run still exits 0" "[ $rc = 0 ] && grep -q 'judge vendor/beta-2 is not in policy scoring.judgeModels for scope-adherence' '$T/out' && ! grep -q 'DRY scope-adherence' '$T/out'"
jq '.scoring={families:{alpha:["alpha-"], beta:["beta-"]}, judgeFor:{alpha:"vendor/beta-2"}, judgeModels:["vendor/beta-2"]} | .forbiddenProviders=["vendor"]' "$SF/intake-policy.json" > "$T/scoring"
rc=0; score vendor/alpha-1 > "$T/out" 2>&1 || rc=$?
ok "a judge from a forbidden provider is refused with its reason" "[ $rc = 0 ] && grep -q 'judge vendor/beta-2 is from forbidden provider vendor for scope-adherence' '$T/out' && ! grep -q 'DRY scope-adherence' '$T/out'"
jq '.scoring={families:{alpha:["alpha-"], beta:["beta-"]}, judgeFor:{alpha:"vendor/alpha-2"}, judgeModels:["vendor/alpha-2"]}' "$SF/intake-policy.json" > "$T/scoring"
rc=0; score vendor/alpha-1 > "$T/out" 2>&1 || rc=$?
ok "a judge from the builder's own family is refused with the different-family reason" "[ $rc = 0 ] && grep -q 'judge vendor/alpha-2 must belong to a different known family from alpha for scope-adherence' '$T/out' && ! grep -q 'DRY scope-adherence' '$T/out'"
jq '.scoring={families:{alpha:["alpha-"], beta:["beta-"]}, judgeFor:{alpha:"vendor/beta-2"}}' "$SF/intake-policy.json" > "$T/scoring"
rc=0; score vendor/unknown-1 > "$T/out" 2>&1 || rc=$?
ok "an unknown builder family is refused with its reason" "[ $rc = 0 ] && grep -q \"unknown or ambiguous builder family for 'vendor/unknown-1' for scope-adherence\" '$T/out' && ! grep -q 'DRY scope-adherence' '$T/out'"
jq '.scoring={families:{alpha:["alpha-"], beta:["beta-"]}, judgeFor:{beta:"vendor/alpha-2"}, judgeModels:["vendor/alpha-2"]}' "$SF/intake-policy.json" > "$T/scoring"
rc=0; score vendor/alpha-1 > "$T/out" 2>&1 || rc=$?
ok "a builder family with no judgeFor entry is refused with its reason" "[ $rc = 0 ] && grep -q 'no judge configured for builder family alpha for scope-adherence' '$T/out'"
ok "refused --dry runs record no score_failed event in logs/factory.jsonl" "! grep -q 'score_failed' '$SF/logs/factory.jsonl'"
ok "refused --dry runs leave logs/factory.jsonl empty" "[ ! -s '$SF/logs/factory.jsonl' ]"
jq 'del(.scoring) | .models["spec-validator"]=["claude-agent/claude-sonnet-5"]' "$T/scoring" > "$T/p" && mv "$T/p" "$T/scoring"
ok "legacy policy uses the default judge" "score deepseek-test | grep -q 'judge=claude-agent/claude-sonnet-5'"

echo "--- real scoring: repository name, duplicate skip and lock"
jq '.scoring={families:{alpha:["alpha-"], beta:["beta-"]}, judgeFor:{alpha:"vendor/beta-2"}} |
    .models["spec-validator"]=["vendor/beta-2"]' "$SF/intake-policy.json" > "$T/scoring"
jq '.scoring={families:{claude:["claude-"], deepseek:["deepseek-"]}, judgeFor:{claude:"opencode-go/deepseek-v4.1-flash", deepseek:"claude-agent/claude-sonnet-5"}} |
    .models["spec-validator"]=["claude-agent/claude-sonnet-5"]' "$SF/intake-policy.json" > "$T/scoring-claude"
rm -f "$SF/logs/scores.jsonl"
FACTORY_POLICY="$T/scoring-claude" "$SF/bin/score-pr.sh" 5 --only scope-adherence --builder-model claude-agent/claude-sonnet-5 > "$T/score-out" 2>&1; rc=$?
ok "a Claude-built stage with only Claude in models.spec-validator is judged by DeepSeek and gets a score" "[ $rc = 0 ] && jq -e '.scorer==\"scope-adherence\" and .judge_model==\"opencode-go/deepseek-v4.1-flash\" and .score!=null' '$SF/logs/scores.jsonl' >/dev/null"
rm -f "$SF/logs/scores.jsonl"; : > "$SF/logs/factory.jsonl"
real_score() { : > "$STUB_LOG"; FACTORY_POLICY="$T/scoring" "$SF/bin/score-pr.sh" 5 --only scope-adherence --builder-model vendor/alpha-1; }
real_score > "$T/score-out" 2>&1; rc=$?
ok "real scoring appends one score line naming the repository" "[ $rc = 0 ] && [ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 1 ] && jq -e '.repo==\"acme/test-app\" and .pr==5' '$SF/logs/scores.jsonl' >/dev/null"
ok "the lock is released after a successful run" "[ ! -d '$SF/state/locks/score-test-app-5' ]"
ok "the judge start records a structured worker_start line with ticket, stage and model and no cost key" "jq -se 'map(select(.event==\"worker_start\" and .stage==\"score\")) | length==1 and (.[0] | .issue==\"ENG-1\" and .model==\"vendor/beta-2\" and .dispatch==\"stub-dispatch-1\" and (has(\"cost\")|not))' '$SF/logs/factory.jsonl' >/dev/null"
jwpath=$(sed -n 's/^orca orchestration worker-start --worktree path:\([^ ]*\) .*/\1/p' "$STUB_LOG" | head -1)
ok "the judge runs in a throwaway worktree, never the main checkout" "[ -n '$jwpath' ] && [ '$jwpath' != '$T/co' ] && printf '%s' '$jwpath' | grep -q '/orca/workspaces/test-app/score-test-app-5-' && grep -q '^orca orchestration worker-start --worktree path:$jwpath ' '$STUB_LOG' && ! grep -q '^orca orchestration worker-start --worktree path:$T/co ' '$STUB_LOG'"
ok "the throwaway worktree is cleared of bot lineage with --no-parent" "grep -qx 'orca worktree set --worktree path:$jwpath --no-parent' '$STUB_LOG'"
ok "the throwaway worktree is removed after a successful run" "[ ! -e '$jwpath' ] && grep -q '^orca worktree rm --worktree path:$jwpath --force --delete-branch' '$STUB_LOG'"
real_score > "$T/score-out" 2>&1; rc=$?
ok "a second run after one completes skips without a duplicate score" "[ $rc = 0 ] && grep -q 'already scored' '$T/score-out' && [ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 1 ]"
real_score_tm() { : > "$STUB_LOG"; FACTORY_POLICY="$T/scoring" "$SF/bin/score-pr.sh" 5 --only test-and-migration-quality --builder-model vendor/alpha-1; }
real_score_tm > "$T/score-out" 2>&1; rc=$?
ok "a missing rubric is still scored when another rubric is already on file" "[ $rc = 0 ] && [ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 2 ] && jq -es 'map(.scorer)|sort==[\"scope-adherence\",\"test-and-migration-quality\"]' '$SF/logs/scores.jsonl' >/dev/null"
real_score_tm > "$T/score-out" 2>&1; rc=$?
ok "a rerun skips only the already scored rubric and adds no duplicate line for it" "[ $rc = 0 ] && grep -q 'already scored' '$T/score-out' && [ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 2 ] && [ \"\$(jq -rs '[.[]|select(.scorer==\"test-and-migration-quality\")]|length' '$SF/logs/scores.jsonl' | tr -d ' ')\" = 1 ]"
rm -f "$SF/logs/scores.jsonl"
printf '%s\n' '{"ts":"2026-01-01T00:00:00Z","repo":"acme/test-app","pr":5,"ticket":"ENG-1","scorer":"scope-adherence","score":null,"scale3":null,"label":"invalid","evidence":"judge output missing a valid SCORE_JSON line"}' > "$SF/logs/scores.jsonl"
real_score > "$T/score-out" 2>&1; rc=$?
ok "an invalid rubric line is not a completed score and the rubric is retried" "[ $rc = 0 ] && ! grep -q 'already scored' '$T/score-out' && [ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 2 ] && [ \"\$(jq -rs '[.[]|select(.scorer==\"scope-adherence\" and .label!=\"invalid\")]|length' '$SF/logs/scores.jsonl' | tr -d ' ')\" = 1 ]"
rm -f "$SF/logs/scores.jsonl"
STUB_BAD_JUDGE=1 real_score > "$T/score-out" 2>&1; rc=$?
jwpath=$(sed -n 's/^orca orchestration worker-start --worktree path:\([^ ]*\) .*/\1/p' "$STUB_LOG" | head -1)
ok "a judge with no valid SCORE_JSON logs invalid and still removes the throwaway worktree" "[ $rc = 0 ] && grep -q 'judge output missing a valid SCORE_JSON line' '$T/score-out' && jq -e '.label==\"invalid\"' '$SF/logs/scores.jsonl' >/dev/null && [ -n '$jwpath' ] && [ ! -e '$jwpath' ]"
rm -f "$SF/logs/scores.jsonl"
mkdir -p "$SF/state/locks/score-test-app-5"
echo "{\"owner\":\"other\",\"since\":\"$(date -u +%FT%TZ)\"}" > "$SF/state/locks/score-test-app-5/owner.json"
real_score > "$T/score-out" 2>&1; rc=$?
ok "a pre-created lock makes a concurrent run skip without writing" "[ $rc = 0 ] && grep -q 'holds the lock' '$T/score-out' && [ ! -s '$SF/logs/scores.jsonl' ]"
ok "a skipped run leaves the other scorer's lock in place" "[ -d '$SF/state/locks/score-test-app-5' ]"
rm -rf "$SF/state/locks/score-test-app-5"

echo "--- fail safe: no judge runs in the main checkout when the throwaway worktree cannot be created"
rm -f "$SF/logs/scores.jsonl"; : > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"
STUB_WORKTREE_NO_PATH=1 FACTORY_POLICY="$T/scoring" "$SF/bin/score-pr.sh" 5 --only scope-adherence --builder-model vendor/alpha-1 > "$T/score-out" 2>&1; rc=$?
ok "worktree create with no path logs a failure and starts no judge in the main checkout" "[ $rc = 0 ] && grep -q 'judge worktree create failed for scope-adherence' '$T/score-out' && grep -q 'FAILED: judge worktree create failed for scope-adherence' '$SF/logs/factory.jsonl' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q -- '--worktree path:$T/co' '$STUB_LOG' && [ ! -s '$SF/logs/scores.jsonl' ]"
ok "the lock is released after a failed worktree create" "[ ! -d '$SF/state/locks/score-test-app-5' ]"

echo "--- half-created worktree: create makes the directory and branch, then fails"
rm -f "$SF/logs/scores.jsonl"; : > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"; rm -f "$T/partial"
rm -rf "$T/jw-repo"; git_init_fast "$T/jw-repo"; git -C "$T/jw-repo" -c user.name=t -c user.email=t@example.com commit -q --allow-empty -m init
STUB_WORKTREE_PARTIAL_FAIL=1 STUB_REPO_DIR="$T/jw-repo" STUB_PARTIAL_MARK="$T/partial" FACTORY_POLICY="$T/scoring" "$SF/bin/score-pr.sh" 5 --only scope-adherence --builder-model vendor/alpha-1 > "$T/score-out" 2>&1; rc=$?
hp=$(sed -n '1p' "$T/partial"); hb=$(sed -n '2p' "$T/partial")
ok "worktree create made the directory and branch before failing" "[ -s '$T/partial' ] && [ -n '$hp' ] && [ -n '$hb' ]"
ok "the half-created worktree directory is removed after create fails" "[ -n '$hp' ] && [ ! -e '$hp' ] && grep -q '^orca worktree rm --worktree path:$hp --force --delete-branch' '$STUB_LOG'"
ok "the half-created branch is removed after create fails" "[ -n '$hb' ] && ! git -C '$T/jw-repo' show-ref --verify --quiet refs/heads/$hb"
ok "a failed partial worktree create still logs a failure and starts no judge" "[ $rc = 0 ] && grep -q 'judge worktree create failed for scope-adherence' '$T/score-out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ ! -s '$SF/logs/scores.jsonl' ]"

# own_pgid PID: the process group id of PID, trimmed for BSD and GNU ps.
own_pgid() { ps -o pgid= -p "$1" 2>/dev/null | tr -d '[:space:]'; }
# sigint_can_be_trapped: succeeds when a subshell can install its own INT trap, which proves this suite did not inherit
# SIGINT ignored (a signal ignored at shell startup cannot be trapped, and trap -p prints nothing on bash 3.2).
sigint_can_be_trapped() {
  local seen
  seen=$( ( trap ':' INT 2>/dev/null; trap -p INT 2>/dev/null ) )
  case "$seen" in
    *"trap -- ':' SIGINT"*) return 0;;
    *) return 1;;
  esac
}
# wait_signalled PID LABEL [MAX_ROUNDS]: wait up to MAX_ROUNDS tenths of a second (default 600, 60 seconds) for PID to stop,
# print its exit status through wait, or fail one case clearly, kill its process group when it leads one, reap it and
# return non-zero so no process is left behind.
wait_signalled() {
  local pid=$1 label=$2 max=${3:-600} i=0 rc pgid limit
  limit=$((max / 10))
  while [ "$i" -lt "$max" ] && kill -0 "$pid" 2>/dev/null; do i=$((i+1)); /bin/sleep 0.1; done
  if kill -0 "$pid" 2>/dev/null; then
    echo "FAIL  $label: the scorer was still running ${limit}s after the signal"
    fail=$((fail+1))
    pgid=$(own_pgid "$pid")
    kill -KILL "$pid" 2>/dev/null
    if [ -n "$pgid" ] && [ "$pgid" = "$pid" ]; then kill -KILL -- "-$pid" 2>/dev/null; fi
    wait "$pid" 2>/dev/null
    return 124
  fi
  wait "$pid"; rc=$?
  return "$rc"
}

echo "--- interruption: SIGTERM removes the throwaway worktree"
rm -f "$SF/logs/scores.jsonl"; : > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"
term_case_fail=$fail
STUB_JUDGE_BLOCK=1 FACTORY_POLICY="$T/scoring" "$SF/bin/score-pr.sh" 5 --only scope-adherence --builder-model vendor/alpha-1 > "$T/score-out" 2>&1 &
spid=$!
i=0; while [ "$i" -lt 100 ] && ! grep -q '^orca orchestration worker-start ' "$STUB_LOG"; do i=$((i+1)); /bin/sleep 0.05; done
jwpath=$(sed -n 's/^orca orchestration worker-start --worktree path:\([^ ]*\) .*/\1/p' "$STUB_LOG" | head -1)
kill -TERM "$spid" 2>/dev/null
wait_signalled "$spid" "SIGTERM"; termrc=$?
ok "SIGTERM interrupts the scorer and logs STOPPED" "[ $termrc = 143 ] && grep -q 'STOPPED: scorer killed by SIGTERM for PR 5' '$SF/logs/factory.jsonl'"
ok "SIGTERM logs a structured score_failed event for the interrupted run" "jq -es 'map(select(.event==\"score_failed\" and .pr==5 and .scorer==null and (.reason|contains(\"killed by SIGTERM\"))))|length==1' '$SF/logs/factory.jsonl' >/dev/null"
FACTORY_SF="$SF" FACTORY_SCORE_FAILURES_STATE="$T/score-failures-state.json" "$D/bin/score-failures.sh" --dry > "$T/report.out" 2>&1; rrc=$?
ok "the interrupted run is reported by score-failures.sh" "[ $rrc = 0 ] && grep -q 'PR #5' '$T/report.out' && grep -q 'killed by SIGTERM' '$T/report.out'"
ok "the throwaway worktree is removed after SIGTERM" "[ -n '$jwpath' ] && [ ! -e '$jwpath' ] && grep -q '^orca worktree rm --worktree path:$jwpath --force --delete-branch' '$STUB_LOG'"
ok "the lock is released after SIGTERM" "[ ! -d '$SF/state/locks/score-test-app-5' ]"
if [ "$fail" -ne "$term_case_fail" ]; then rm -rf "$SF/state/locks/score-test-app-5"; rm -rf "$SF/tmp"/score-5.*; fi
rm -f "$SF/logs/scores.jsonl"

echo "--- interruption during create: SIGTERM while worktree create is still running"
rm -f "$SF/logs/scores.jsonl"; : > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"; rm -f "$T/slow"
slow_case_fail=$fail
STUB_WORKTREE_SLOW=1 STUB_REPO_DIR="$T/jw-repo" STUB_SLOW_MARK="$T/slow" FACTORY_POLICY="$T/scoring" "$SF/bin/score-pr.sh" 5 --only scope-adherence --builder-model vendor/alpha-1 > "$T/score-out" 2>&1 &
spid=$!
i=0; while [ "$i" -lt 100 ] && [ ! -s "$T/slow" ]; do i=$((i+1)); /bin/sleep 0.05; done
kill -TERM "$spid" 2>/dev/null
wait_signalled "$spid" "SIGTERM during worktree create"; termrc=$?
slowp=$(sed -n '1p' "$T/slow"); slowb=$(sed -n '2p' "$T/slow")
ok "slow worktree create made the worktree and branch before SIGTERM" "[ -s '$T/slow' ] && [ -n '$slowp' ] && [ -n '$slowb' ]"
ok "SIGTERM during worktree create interrupts the scorer and logs STOPPED" "[ $termrc = 143 ] && grep -q 'STOPPED: scorer killed by SIGTERM for PR 5' '$SF/logs/factory.jsonl'"
ok "SIGTERM during worktree create logs a structured score_failed event" "jq -es 'map(select(.event==\"score_failed\" and .pr==5 and (.reason|contains(\"killed by SIGTERM\"))))|length==1' '$SF/logs/factory.jsonl' >/dev/null"
ok "the worktree being created is removed after SIGTERM during create" "[ -n '$slowp' ] && [ ! -e '$slowp' ] && grep -q '^orca worktree rm --worktree path:$slowp --force --delete-branch' '$STUB_LOG'"
ok "the branch being created is removed after SIGTERM during create" "[ -n '$slowb' ] && ! git -C '$T/jw-repo' show-ref --verify --quiet refs/heads/$slowb"
ok "the lock is released after SIGTERM during create" "[ ! -d '$SF/state/locks/score-test-app-5' ]"
if [ "$fail" -ne "$slow_case_fail" ]; then rm -rf "$SF/state/locks/score-test-app-5"; rm -rf "$SF/tmp"/score-5.*; fi
rm -f "$SF/logs/scores.jsonl"

echo "--- scoring temp folder: removed on a normal exit and on SIGINT"
rm -f "$SF/logs/scores.jsonl"; rm -rf "$SF/tmp"/score-5.*
real_score > "$T/score-out" 2>&1; rc=$?
scoretmp=$(find "$SF/tmp" -maxdepth 1 -name 'score-5.*' -print)
ok "the scoring temp folder is removed after a normal exit" "[ $rc = 0 ] && [ -z '$scoretmp' ]"

rm -f "$SF/logs/scores.jsonl"; : > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"; rm -rf "$SF/tmp"/score-5.*
int_case_fail=$fail
# Background jobs in a non-interactive shell ignore SIGINT, so enable job control for the scorer to receive it.
set -m
STUB_JUDGE_BLOCK=1 FACTORY_POLICY="$T/scoring" "$SF/bin/score-pr.sh" 5 --only scope-adherence --builder-model vendor/alpha-1 > "$T/score-out" 2>&1 &
spid=$!
set +m
int_case_jc=1
if ! sigint_can_be_trapped; then
  echo "FAIL  SIGINT: this suite inherited SIGINT ignored, so the scorer cannot receive it"
  fail=$((fail+1))
  int_case_jc=0
  kill -KILL "$spid" 2>/dev/null
  wait "$spid" 2>/dev/null
elif [ "$(own_pgid "$spid")" = "$(own_pgid "$$")" ]; then
  echo "FAIL  SIGINT: the scorer would ignore SIGINT because job control did not take effect"
  fail=$((fail+1))
  int_case_jc=0
  kill -KILL "$spid" 2>/dev/null
  wait "$spid" 2>/dev/null
fi
if [ "$int_case_jc" = 1 ]; then
  i=0; while [ "$i" -lt 100 ] && ! grep -q '^orca orchestration worker-start ' "$STUB_LOG"; do i=$((i+1)); /bin/sleep 0.05; done
  scoretmp=$(find "$SF/tmp" -maxdepth 1 -name 'score-5.*' -print | head -1)
  kill -INT "$spid" 2>/dev/null
  wait_signalled "$spid" "SIGINT"; intrc=$?
  ok "SIGINT interrupts the scorer and logs STOPPED" "[ $intrc = 130 ] && grep -q 'STOPPED: scorer interrupted for PR 5' '$SF/logs/factory.jsonl'"
  ok "SIGINT logs a structured score_failed event for the interrupted run" "jq -es 'map(select(.event==\"score_failed\" and .pr==5 and .scorer==null and (.reason|contains(\"interrupted\"))))|length==1' '$SF/logs/factory.jsonl' >/dev/null"
  FACTORY_SF="$SF" FACTORY_SCORE_FAILURES_STATE="$T/score-failures-state-int.json" "$D/bin/score-failures.sh" --dry > "$T/report.out" 2>&1; rrc=$?
  ok "the SIGINT-interrupted run is reported by score-failures.sh" "[ $rrc = 0 ] && grep -q 'PR #5' '$T/report.out' && grep -q 'interrupted' '$T/report.out'"
  ok "the scoring temp folder is removed after SIGINT" "[ -n '$scoretmp' ] && [ ! -e '$scoretmp' ]"
  ok "the lock is released after SIGINT" "[ ! -d '$SF/state/locks/score-test-app-5' ]"
fi
if [ "$fail" -ne "$int_case_fail" ]; then rm -rf "$SF/state/locks/score-test-app-5"; rm -rf "$SF/tmp"/score-5.*; fi
rm -f "$SF/logs/scores.jsonl"

echo "--- a scorer that inherits an ignored SIGINT says so and still stops on SIGTERM"
rm -f "$SF/logs/scores.jsonl"; : > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"; rm -rf "$SF/tmp"/score-5.*
ign_case_fail=$fail
# A plain background job of a shell without job control inherits SIGINT ignored, so the scorer cannot trap it.
STUB_JUDGE_BLOCK=1 FACTORY_POLICY="$T/scoring" "$SF/bin/score-pr.sh" 5 --only scope-adherence --builder-model vendor/alpha-1 > "$T/score-out" 2>&1 &
spid=$!
i=0; while [ "$i" -lt 100 ] && ! grep -q '^orca orchestration worker-start ' "$STUB_LOG"; do i=$((i+1)); /bin/sleep 0.05; done
ok "a scorer started with SIGINT ignored says so on stderr" "grep -q 'started with SIGINT ignored' '$T/score-out' && grep -q 'SIGTERM is the stop signal' '$T/score-out'"
# Give this case a 15 second inner bound so it cannot become the next hang.
kill -INT "$spid" 2>/dev/null
i=0; while [ "$i" -lt 10 ]; do i=$((i+1)); /bin/sleep 0.1; done
ok "a scorer that inherited SIGINT ignored is still running after SIGINT" "kill -0 '$spid' 2>/dev/null"
kill -TERM "$spid" 2>/dev/null
wait_signalled "$spid" "ignored-SIGINT scorer SIGTERM" 150; termrc=$?
ok "SIGTERM still stops a scorer that inherited SIGINT ignored" "[ $termrc = 143 ] && grep -q 'STOPPED: scorer killed by SIGTERM for PR 5' '$SF/logs/factory.jsonl'"
ok "the lock is released after SIGTERM stops the ignored-SIGINT scorer" "[ ! -d '$SF/state/locks/score-test-app-5' ]"
if [ "$fail" -ne "$ign_case_fail" ]; then rm -rf "$SF/state/locks/score-test-app-5"; rm -rf "$SF/tmp"/score-5.*; fi
rm -f "$SF/logs/scores.jsonl"


echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
