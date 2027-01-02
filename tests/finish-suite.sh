#!/bin/bash
# tests/finish-suite.sh [REPO_DIR]
# Runs bin/finish.sh against stub gh, orca and score-pr.sh in a fake HOME (deleted at the end).
# Checks the scoring switch, the background trigger, failure logging, the real scorer through finish.sh
# (per-rubric duplicate guard, lock, SIGTERM) and that no merge or approval script reads scores.jsonl.
# Real tools and the real HOME untouched.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-finish-suite.XXXXXX") || exit 2
. "$(dirname "$0")/portable.sh" || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co"; export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SF="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$*" in
  *"--json state "*) echo '{"state":"merged"}'; exit 0;;
  *"--json headRefOid "*) echo '{"headSha":"'"${STUB_PR_HEAD:-abc123}"'"}'; exit 0;;
  *"--json labels "*) echo '{"labels":[]}'; exit 0;;
  *"--json url,mergedAt,additions,deletions "*)
    if [ "${STUB_FACTS_FAIL:-0}" = 1 ]; then echo "simulated facts read failure" >&2; exit 1; fi
    if [ -n "${STUB_FACTS_RAW:-}" ]; then printf '%s\n' "$STUB_FACTS_RAW"; exit 0; fi
    echo '{"url":"'"${STUB_FACTS_URL:-https://github.com/acme/test-app/pull/5}"'","mergedAt":"'"${STUB_FACTS_MERGED_AT:-2026-01-01T00:10:00Z}"'","additions":'"${STUB_FACTS_ADDITIONS:-12}"',"deletions":'"${STUB_FACTS_DELETIONS:-3}"'}'
    exit 0;;
  *"--json number,title,"*) echo '{"headBranch":"factory/ENG-1","headSha":"abc123","title":"Test","body":"Body","state":"merged","baseBranch":"main","mergedAt":"2026-01-01T00:00:00Z","files":[]}'; exit 0;;
  *"--json statusCheckRollup"*) echo '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'; exit 0;;
  "pr list "*)
    if [ "${STUB_CR_LIST_FAIL:-0}" = 1 ]; then echo "simulated gh pr list failure" >&2; exit 1; fi
    echo "${STUB_CR_LIST:-[]}"
    exit 0;;
  "pr diff"*) echo "diff --git a b"; exit 0;;
  "api repos/"*"/comments"*)
    echo '{"id":1,"author":"owner","authorIsBot":false,"body":"<!-- factory-review:v1 head=abc123 verdict=APPROVED -->","createdAt":"2026-01-01T00:00:00Z"}'
    exit 0;;
esac
exit 0
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear status") echo "Set ENG-1 to Done";;
  "linear issue")
    case "$*" in
      *"--comments"*)
        if [ -n "${STUB_COMMENTS_JSON:-}" ] && [ -f "$STUB_COMMENTS_JSON" ]; then
          cat "$STUB_COMMENTS_JSON"
        elif [ -s "${STUB_COMMENTS:-/dev/null}" ]; then
          jq -Rs '{result:{issue:{identifier:"ENG-1"},comments:(split("\n")|map(select(length>0))|map({body:.})),meta:{partial:false,includeErrors:[],sections:{comments:{hasMore:false,capReached:false}}}}}' "$STUB_COMMENTS"
        else
          echo '{"result":{"issue":{"identifier":"ENG-1","title":"Test","state":{"name":"Done"},"labels":[],"description":"Test ticket"},"comments":[],"meta":{"partial":false,"includeErrors":[],"sections":{"comments":{"hasMore":false,"capReached":false}}}}}'
        fi;;
      *) echo '{"result":{"issue":{"identifier":"ENG-1","title":"Test","state":{"name":"Done"},"labels":[],"description":"Test ticket"},"comments":[]}}';;
    esac;;
  "linear comment")
    [ "${STUB_COMMENT_FAIL:-0}" = 1 ] && exit 1
    _body=""; shift 2
    while [ $# -gt 0 ]; do case "$1" in --body) _body=$2; shift;; esac; shift; done
    [ -z "$_body" ] || printf '%s\n' "$_body" >> "$STUB_COMMENTS";;
  "linear label")
    [ "${STUB_LABEL_FAIL:-0}" = 1 ] && exit 1;;
  "worktree create")
    shift 2; _repo=""; _name=""
    while [ $# -gt 0 ]; do case "$1" in --repo) _repo=${2#name:};; --name) _name=$2;; esac; shift; done
    _p="$HOME/orca/workspaces/$_repo/$_name"; mkdir -p "$_p"
    printf '{"ok":true,"result":{"path":"%s"}}\n' "$_p";;
  "worktree set") :;;
  "worktree rm")
    shift 2
    [ "${STUB_RM_FAIL:-0}" = 1 ] && exit 1
    _p=""
    while [ $# -gt 0 ]; do case "$1" in --worktree) _p=${2#path:};; esac; shift; done
    if [ -n "$_p" ]; then
      _common=$(git -C "$_p" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || _common=""
      if [ -n "$_common" ]; then
        git -C "${_common%/.git}" worktree remove --force "$_p" >/dev/null 2>&1 || rm -rf "$_p"
      else
        rm -rf "$_p"
      fi
    fi;;
  "orchestration worker-start") echo '{"result":{"dispatchId":"stub-dispatch-1"}}';;
  "orchestration worker-read")
    if [ "${SCORE_BLOCK:-0}" = 1 ]; then
      echo '{"result":{"transcript":{"messages":[]}}}'
    else
      echo '{"result":{"transcript":{"messages":[{"role":"assistant","blocks":[{"type":"text","text":"SCORE_JSON: {\"label\":\"good\",\"evidence\":\"diff --git a b shows a small change.\"}\nReasoning line."}]}]}}}'
    fi;;
  "orchestration worker-show")
    case "$*" in
      *--full*)
        if [ "${STUB_WORKER_SHOW_FAIL:-0}" = 1 ]; then exit 1; fi
        d=""; shift 2
        while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
        case " ${STUB_WORKER_SHOW_FAIL_IDS:-} " in
          *" $d "*) echo "simulated worker-show failure for $d" >&2; exit 1;;
        esac
        for pair in ${STUB_HANDOVER_MAP:-}; do
          if [ "${pair%%=*}" = "$d" ]; then
            to=${pair#*=}
            printf '{"ok":true,"result":{"dispatch":{"id":"%s","status":"completed","completedAt":"2026-01-01T00:00:00Z","progressUpdatedAt":null},"worker":{"dispatchId":"%s","state":"succeeded","stage":"settled","updatedAt":"2026-01-01T00:00:00Z"},"projection":{"stage":{"worker":"succeeded","dispatch":"completed","detail":"settled","activity":"unknown"},"liveness":{"verdict":"exited","source":"execution_host"},"resource":{"releaseState":"not_requested","terminalState":"reclaimable"},"nextAction":{"kind":"release","argv":["orchestration","worker-release","--dispatch","%s"]}},"handedOnTo":"%s","terminalResource":{"releaseState":"not_requested"}}}' "$d" "$d" "$d" "$to"
            exit 0
          fi
        done
        case " ${STUB_HANDOVER_LIVE:-} " in
          *" $d "*)
            printf '{"ok":true,"result":{"dispatch":{"id":"%s","status":"dispatched","completedAt":null,"progressUpdatedAt":null},"worker":{"dispatchId":"%s","state":"ready","stage":"input_accepted","updatedAt":"2026-01-01T00:00:00Z"},"projection":{"stage":{"worker":"ready","dispatch":"dispatched","detail":"input_accepted","activity":"working"},"liveness":{"verdict":"live","source":"execution_host"},"resource":{"releaseState":"not_requested","terminalState":"active"},"nextAction":{"kind":"none","argv":[]}}}}' "$d" "$d"
            exit 0;;
        esac
        if [ "${STUB_WORKER_WORKING:-0}" = 1 ]; then
          printf '{"ok":true,"result":{"dispatch":{"id":"%s","status":"dispatched","completedAt":null,"progressUpdatedAt":null},"worker":{"dispatchId":"%s","state":"ready","stage":"input_accepted","updatedAt":"2026-01-01T00:00:00Z"},"projection":{"stage":{"worker":"ready","dispatch":"dispatched","detail":"input_accepted","activity":"working"},"liveness":{"verdict":"live","source":"execution_host"},"resource":{"releaseState":"not_requested","terminalState":"active"},"nextAction":{"kind":"none","argv":[]}}}}' "$d" "$d"
        else
          printf '{"ok":true,"result":{"dispatch":{"id":"%s","status":"completed","completedAt":"2026-01-01T00:00:00Z","progressUpdatedAt":null},"worker":{"dispatchId":"%s","state":"succeeded","stage":"settled","updatedAt":"2026-01-01T00:00:00Z"},"projection":{"stage":{"worker":"succeeded","dispatch":"completed","detail":"settled","activity":"unknown"},"liveness":{"verdict":"exited","source":"execution_host"},"resource":{"releaseState":"not_requested","terminalState":"reclaimable"},"nextAction":{"kind":"release","argv":["orchestration","worker-release","--dispatch","%s"]}},"terminalResource":{"releaseState":"not_requested"}}}' "$d" "$d" "$d"
        fi;;
      *) if [ "${SCORE_BLOCK:-0}" = 1 ]; then echo '{"result":{"state":"running"}}'; else echo '{"result":{"state":"succeeded"}}'; fi;;
    esac;;
  "orchestration worker-stop")
    d=""; shift 2
    while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
    if [ "${STUB_STOP_FAIL:-0}" = 1 ] && [ -z "${STUB_STOP_FAIL_DISP:-}" ]; then echo '{"ok":false,"error":"stub worker-stop failure"}'; exit 1; fi
    printf '{"ok":true,"result":{"dispatchId":"%s","state":"stopped","alreadySettled":false,"processAction":"closed_agent_terminal"}}' "$d";;
  "orchestration worker-release")
    d=""; shift 2
    while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
    if [ "${STUB_RELEASE_FAIL:-0}" = 1 ]; then echo '{"ok":false,"error":"stub worker-release failure"}'; exit 1; fi
    printf '{"ok":true,"result":{"dispatchId":"%s","state":"released","processAction":"none"}}' "$d";;
esac
exit 0
EOS
chmod +x "$T/stub/"*
export STUB_LOG="$T/calls" SCORE_STUB_LOG="$T/score-calls" SCORE_STUB_STARTED="$T/score-started" SCORE_SIGINT_FILE="$T/score-sigint" STUB_COMMENTS="$T/linear-comments"
: > "$STUB_COMMENTS"

git_init_fast "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=w CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null >/dev/null 2>&1
mkdir -p "$SF/state/claims/test-app/ENG-1"
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true,"botModel":"vendor/alpha-1"}' > "$SF/state/claims/test-app/ENG-1/state.json"

echo "--- finish exits 5 when the per-ticket claim lock is busy"
"$SF/bin/claimctl.sh" lock ENG-1 || exit 1
CLOCK="$SF/state/locks/claim-test-app-ENG-1"
: > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"
rc=0; "$SF/bin/finish.sh" ENG-1 5 > "$T/busy.out" 2>&1 || rc=$?
ok "finish.sh with the claim lock held exits 5" "[ $rc = 5 ]"
ok "finish.sh with the claim lock held reports claim busy" "grep -q 'claim busy' '$T/busy.out'"
ok "finish.sh with the claim lock held does not mark Done" "! grep -q 'ENG-1 done' '$T/busy.out' && ! grep -q 'Set ENG-1 to Done' '$STUB_LOG'"
ok "finish.sh leaves the held claim lock in place" "[ -d '$CLOCK' ]"
"$SF/bin/claimctl.sh" unlock ENG-1

# Keep the installed real scorer for the real-scorer cases, then replace it with a stub that records its
# arguments and simulates success, failure or SIGKILL.
cp "$SF/bin/score-pr.sh" "$T/real-score-pr.sh"
cat > "$SF/bin/score-pr.sh" <<'EOS'
#!/bin/bash
trap 'exit 42' INT
trap -p INT > "$SCORE_SIGINT_FILE"
echo "score-pr $*" >> "$SCORE_STUB_LOG"
echo "$$" >> "$SCORE_STUB_STARTED"
if [ -n "${SCORE_STUB_ERR:-}" ]; then echo "score-pr: $SCORE_STUB_ERR" >&2; fi
if [ -n "${SCORE_STUB_NOISE:-}" ]; then sleep 0.2; printf '%s\n' "$SCORE_STUB_NOISE" >> "$SF/logs/score-pr.log"; fi
if [ "${SCORE_STUB_KILL:-0}" = 1 ]; then kill -9 $$; fi
exit "${SCORE_STUB_RC:-0}"
EOS
chmod +x "$SF/bin/score-pr.sh"

set_policy() { jq "$1" "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"; }
wait_for() { local i=0 max=${2:-50}; while [ "$i" -lt "$max" ]; do eval "$1" && return 0; i=$((i+1)); sleep 0.2; done; return 1; }
run_finish_to() { # OUT ENV...
  local out="$1"; shift
  : > "$STUB_LOG"; : > "$SCORE_STUB_LOG"; rm -f "$SCORE_STUB_STARTED" "$SCORE_SIGINT_FILE"; : > "$SF/logs/factory.jsonl"
  env "$@" "$SF/bin/finish.sh" ENG-1 5 > "$out" 2>&1
}
run_finish() { run_finish_to "$T/out" "$@"; }

echo "--- switch off: a merge starts no judge"
set_policy '.scoring.enabled=false | .scoring.repositories=["Test App"]'
run_finish_to "$T/off1.out" SCORE_STUB_LOG="$T/off1.score"; rc1=$?
cp "$SF/logs/factory.jsonl" "$T/off1.factory"
set_policy '.scoring.enabled=true | .scoring.repositories=[]'
run_finish_to "$T/off2.out" SCORE_STUB_LOG="$T/off2.score"; rc2=$?
cp "$SF/logs/factory.jsonl" "$T/off2.factory"
set_policy '.scoring.enabled=true | .scoring.repositories=["Other App"]'
run_finish_to "$T/off3.out" SCORE_STUB_LOG="$T/off3.score"; rc3=$?
cp "$SF/logs/factory.jsonl" "$T/off3.factory"
wait_for "test -s '$T/off1.score' || test -s '$T/off2.score' || test -s '$T/off3.score'" 15; w=$?
ok "enabled false, repo listed: finish succeeds and never invokes the scorer" "[ $rc1 = 0 ] && grep -q 'ENG-1 done' '$T/off1.out' && ! grep -q 'scorer started' '$T/off1.factory' && [ ! -s '$T/off1.score' ]"
ok "enabled true, repositories empty: finish succeeds and never invokes the scorer" "[ $rc2 = 0 ] && grep -q 'ENG-1 done' '$T/off2.out' && ! grep -q 'scorer started' '$T/off2.factory' && [ ! -s '$T/off2.score' ]"
ok "enabled true, repository not listed: finish succeeds and never invokes the scorer" "[ $rc3 = 0 ] && grep -q 'ENG-1 done' '$T/off3.out' && ! grep -q 'scorer started' '$T/off3.factory' && [ ! -s '$T/off3.score' ]"
ok "no scorer log file is created while the switch is off" "[ $w = 1 ] && [ ! -e '$SF/logs/score-pr.log' ]"

echo "--- switch on: background scorer once with the PR number"
set_policy '.scoring.enabled=true | .scoring.repositories=["Test App"]'
run_finish; rc=$?
wait_for "grep -q '^score-pr 5\$' '$SCORE_STUB_LOG'"; w=$?
ok "enabled and listed: finish starts the scorer once with PR 5" "[ $rc = 0 ] && [ $w = 0 ] && grep -q 'ENG-1 done' '$T/out' && [ \"\$(cat '$SCORE_STUB_LOG')\" = 'score-pr 5' ]"
ok "finish logs that the scorer started in the background" "grep -q 'scorer started in background for PR 5' '$SF/logs/factory.jsonl'"
ok "the scorer finish.sh starts does not have SIGINT ignored" "[ -f '$SCORE_SIGINT_FILE' ] && grep -qF \"trap -- 'exit 42' SIGINT\" '$SCORE_SIGINT_FILE'"

echo "--- running finish twice"
: > "$STUB_LOG"; : > "$SCORE_STUB_LOG"; rm -f "$SCORE_STUB_STARTED"; : > "$SF/logs/factory.jsonl"; rm -f "$SF/logs/scores.jsonl"
"$SF/bin/finish.sh" ENG-1 5 > "$T/out1" 2>&1; rc1=$?
wait_for "[ \"\$(wc -l < '$SCORE_STUB_LOG' | tr -d ' ')\" -ge 1 ]"
"$SF/bin/finish.sh" ENG-1 5 > "$T/out2" 2>&1; rc2=$?
wait_for "[ \"\$(wc -l < '$SCORE_STUB_LOG' | tr -d ' ')\" -ge 2 ]"
ok "finish twice stays idempotent (both done) and only launches; it writes no score" "[ $rc1 = 0 ] && [ $rc2 = 0 ] && grep -q 'ENG-1 done' '$T/out1' && grep -q 'ENG-1 done' '$T/out2' && [ \"\$(wc -l < '$SCORE_STUB_LOG' | tr -d ' ')\" = 2 ] && [ ! -s '$SF/logs/scores.jsonl' ]"
ok "finish makes no label or pull request write call" "! grep -qE '^gh (pr (edit|comment|create|merge)|label )' '$STUB_LOG' && ! grep -qE '^orca (orchestration|linear label)' '$STUB_LOG'"

echo "--- score failure and kill are logged without changing finish"
set_policy '.scoring.enabled=true | .scoring.repositories=["Test App"]'
run_finish SCORE_STUB_RC=3; rc=$?
wait_for "grep -q 'FAILED: scorer exited 3 for PR 5' '$SF/logs/factory.jsonl'"; w=$?
sleep 0.5
ok "nonzero scorer logs exactly one FAILED line with the exit code" "[ $rc = 0 ] && [ $w = 0 ] && grep -q 'ENG-1 done' '$T/out' && [ \"\$(grep -c 'FAILED: scorer exited 3 for PR 5' '$SF/logs/factory.jsonl')\" = 1 ] && jq -es '[.[]|select(.stage==\"score\" and (.result|contains(\"FAILED: scorer exited 3 for PR 5\")))]|length==1' '$SF/logs/factory.jsonl' >/dev/null"
ok "a whole-run scorer failure records a score_failed event with a null scorer" "jq -es 'map(select(.event==\"score_failed\" and .pr==5 and .scorer==null and (.reason|contains(\"scorer exited 3\"))))|length==1' '$SF/logs/factory.jsonl' >/dev/null"
ok "failed scorer changes no label or pull request and finish still succeeds" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && ! grep -qE '^gh (pr (edit|comment|create|merge)|label )' '$STUB_LOG'"
run_finish SCORE_STUB_KILL=1; rc=$?
wait_for "grep -q 'FAILED: scorer exited 137 for PR 5' '$SF/logs/factory.jsonl'"; w=$?
sleep 0.5
ok "a killed scorer logs exactly one FAILED line with exit code 137 and finish still succeeds" "[ $rc = 0 ] && [ $w = 0 ] && grep -q 'ENG-1 done' '$T/out' && [ \"\$(grep -c 'FAILED: scorer exited 137 for PR 5' '$SF/logs/factory.jsonl')\" = 1 ] && ! grep -qE '^gh (pr (edit|comment|create|merge)|label )' '$STUB_LOG'"
run_finish SCORE_STUB_RC=4 SCORE_STUB_ERR="cannot read PR 5"; rc=$?
wait_for "grep -q 'FAILED: scorer exited 4 for PR 5' '$SF/logs/factory.jsonl'"; w=$?
sleep 0.5
ok "a whole-run scorer failure records the scorer's own last log line as its reason" "[ $rc = 0 ] && [ $w = 0 ] && jq -es 'map(select(.event==\"score_failed\" and .pr==5 and .scorer==null and (.reason|contains(\"scorer exited 4\") and contains(\"cannot read PR 5\"))))|length==1' '$SF/logs/factory.jsonl' >/dev/null"
: > "$SF/logs/score-pr.log"
run_finish SCORE_STUB_RC=4 SCORE_STUB_ERR="own diagnostic for PR 5" SCORE_STUB_NOISE="other scorer line for PR 99"; rc=$?
wait_for "grep -q 'FAILED: scorer exited 4 for PR 5' '$SF/logs/factory.jsonl'"; w=$?
sleep 0.5
ok "overlapping scorer output in the shared log is not attributed to this failed run" "[ $rc = 0 ] && [ $w = 0 ] && jq -es 'map(select(.event==\"score_failed\" and .pr==5 and .scorer==null and (.reason|contains(\"own diagnostic for PR 5\")) and ((.reason|contains(\"other scorer line\"))|not)))|length==1' '$SF/logs/factory.jsonl' >/dev/null"
ok "the shared score-pr log still receives both runs' output" "grep -q 'own diagnostic for PR 5' '$SF/logs/score-pr.log' && grep -q 'other scorer line for PR 99' '$SF/logs/score-pr.log'"
run_finish SCORE_STUB_RC=143; rc=$?
wait_for "grep -q 'FAILED: scorer interrupted with exit 143 for PR 5' '$SF/logs/factory.jsonl'"; w=$?
sleep 0.5
ok "a scorer that exits 143 without logging an event gets a fallback score_failed record" "[ $rc = 0 ] && [ $w = 0 ] && jq -es 'map(select(.event==\"score_failed\" and .pr==5 and .scorer==null and (.reason|contains(\"interrupted with exit 143\"))))|length==1' '$SF/logs/factory.jsonl' >/dev/null"

mkdir -p "$SF/state/locks/score-test-app-5"
echo "{\"owner\":\"other\",\"since\":\"$(date -u +%FT%TZ)\"}" > "$SF/state/locks/score-test-app-5/owner.json"
run_finish SCORE_STUB_RC=3; rc=$?
wait_for "grep -q 'FAILED: scorer exited 3 for PR 5' '$SF/logs/factory.jsonl'"; w=$?
sleep 0.5
ok "a failed scorer leaves a lock held by a different still-running scorer untouched" "[ $rc = 0 ] && [ $w = 0 ] && grep -q 'ENG-1 done' '$T/out' && [ -d '$SF/state/locks/score-test-app-5' ] && [ \"\$(jq -r .owner '$SF/state/locks/score-test-app-5/owner.json')\" = other ]"
rm -rf "$SF/state/locks/score-test-app-5"

echo "--- real scorer through finish: per-rubric duplicate guard, held lock, SIGTERM"
cp "$T/real-score-pr.sh" "$SF/bin/score-pr.sh"; chmod +x "$SF/bin/score-pr.sh"
set_policy '.scoring={enabled:true,repositories:["Test App"],families:{alpha:["alpha-"],beta:["beta-"]},judgeFor:{alpha:"vendor/beta-2"}} | .models["spec-validator"]=["vendor/beta-2"]'
run_finish_real() {
  : > "$STUB_LOG"; : > "$SF/logs/score-pr.log"; : > "$SF/logs/factory.jsonl"
  echo '{"issue":"ENG-1","stage":"dev","result":"worker started vendor/alpha-1"}' > "$SF/logs/factory.jsonl"
  env "$@" "$SF/bin/finish.sh" ENG-1 5 > "$T/out" 2>&1
}

rm -f "$SF/logs/scores.jsonl"
printf '%s\n' '{"ts":"2026-01-01T00:00:00Z","repo":"acme/test-app","pr":5,"ticket":"ENG-1","scorer":"scope-adherence","score":0.67,"scale3":2,"label":"good","evidence":"existing line"}' > "$SF/logs/scores.jsonl"
run_finish_real; rc=$?
wait_for "[ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 3 ] && [ ! -d '$SF/state/locks/score-test-app-5' ]"; w=$?
ok "real scorer through finish fills missing rubrics when one rubric is already on file" "[ $rc = 0 ] && [ $w = 0 ] && grep -q 'ENG-1 done' '$T/out' && [ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 3 ] && jq -es 'map(select(.repo==\"acme/test-app\" and .pr==5))|length==3 and (map(.scorer)|sort==[\"review-quality\",\"scope-adherence\",\"test-and-migration-quality\"])' '$SF/logs/scores.jsonl' >/dev/null && jq -es '[.[]|select(.scorer==\"scope-adherence\")]|length==1 and .[0].evidence==\"existing line\"' '$SF/logs/scores.jsonl' >/dev/null && grep -q 'scorer scope-adherence already scored' '$SF/logs/score-pr.log'"
ok "real scorer through finish makes no label or pull request write call" "! grep -qE '^gh (pr (edit|comment|create|merge)|label )' '$STUB_LOG'"
ok "real scorer through finish runs each judge in the throwaway worktree and removes it" "grep -q '^orca orchestration worker-start --worktree path:$HOME/orca/workspaces/test-app/score-test-app-5-' '$STUB_LOG' && ! grep -q '^orca orchestration worker-start --worktree path:$T/co ' '$STUB_LOG' && ! grep -q -- '--worktree path:$T/co' '$STUB_LOG' && grep -q '^orca worktree rm --worktree path:$HOME/orca/workspaces/test-app/score-test-app-5-' '$STUB_LOG' && [ -z \"\$(find '$HOME/orca/workspaces/test-app' -maxdepth 1 -name 'score-test-app-5-*' 2>/dev/null)\" ]"

: > "$SF/logs/score-pr.log"
run_finish_real; rc=$?
wait_for "[ \"\$(grep -c 'already scored' '$SF/logs/score-pr.log')\" = 3 ] && [ ! -d '$SF/state/locks/score-test-app-5' ]"; w=$?
ok "finish twice with the real scorer keeps exactly one score per rubric" "[ $rc = 0 ] && [ $w = 0 ] && grep -q 'ENG-1 done' '$T/out' && [ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 3 ] && jq -es 'map(.scorer)|sort==[\"review-quality\",\"scope-adherence\",\"test-and-migration-quality\"]' '$SF/logs/scores.jsonl' >/dev/null"

echo "--- one scorer with no usable judge does not stop the others"
rm -f "$SF/logs/scores.jsonl"
set_policy '.scoring={enabled:true,repositories:["Test App"],families:{alpha:["alpha-"],beta:["beta-"],gamma:["gamma-"]},judgeFor:{alpha:"vendor/beta-2"}}'
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true,"botModel":"vendor/gamma-1"}' > "$SF/state/claims/test-app/ENG-1/state.json"
run_finish_real; rc=$?
wait_for "[ \"\$(wc -l < '$SF/logs/scores.jsonl' | tr -d ' ')\" = 2 ] && [ ! -d '$SF/state/locks/score-test-app-5' ]"; w=$?
ok "with one scorer's judge unusable the other scorers still write their scores and no invented score is written for it" "[ $rc = 0 ] && [ $w = 0 ] && grep -q 'ENG-1 done' '$T/out' && jq -es 'map(.scorer)|sort==[\"scope-adherence\",\"test-and-migration-quality\"]' '$SF/logs/scores.jsonl' >/dev/null"
ok "the failed scorer has a FAILED line with its reason and a score_failed event" "grep -q 'FAILED: no judge configured for builder family gamma for review-quality' '$SF/logs/factory.jsonl' && jq -es 'map(select(.event==\"score_failed\" and .pr==5 and .scorer==\"review-quality\" and (.reason|contains(\"no judge configured for builder family gamma\"))))|length==1' '$SF/logs/factory.jsonl' >/dev/null"
ok "a scoring failure leaves the ticket Done, finish succeeds and no forge write call is made" "grep -q '^orca linear status set ENG-1 --to Done' '$STUB_LOG' && grep -q 'ENG-1 done' '$T/out' && ! grep -qE '^gh (pr (edit|comment|create|merge)|label )' '$STUB_LOG'"
set_policy '.scoring={enabled:true,repositories:["Test App"],families:{alpha:["alpha-"],beta:["beta-"]},judgeFor:{alpha:"vendor/beta-2"}}'
echo '{"issue":"ENG-1","stage":"review","reviewApproved":true,"botModel":"vendor/alpha-1"}' > "$SF/state/claims/test-app/ENG-1/state.json"
rm -f "$SF/logs/scores.jsonl"

rm -f "$SF/logs/scores.jsonl"
mkdir -p "$SF/state/locks/score-test-app-5"
echo "{\"owner\":\"other\",\"since\":\"$(date -u +%FT%TZ)\"}" > "$SF/state/locks/score-test-app-5/owner.json"
run_finish_real; rc=$?
wait_for "grep -q 'holds the lock' '$SF/logs/score-pr.log'"; w=$?
sleep 0.3
ok "real scorer through finish skips when a held lock exists and leaves no score" "[ $rc = 0 ] && [ $w = 0 ] && grep -q 'ENG-1 done' '$T/out' && [ ! -e '$SF/logs/scores.jsonl' ] && [ -d '$SF/state/locks/score-test-app-5' ]"
rm -rf "$SF/state/locks/score-test-app-5"

run_finish_real SCORE_BLOCK=1; rc=$?
wait_for "[ -d '$SF/state/locks/score-test-app-5' ] && grep -q 'started, dispatch' '$SF/logs/score-pr.log'"; w=$?
pid=$(pgrep -f "$SF/bin/score-pr.sh 5" | head -1)
ok "real scorer is running and holds the lock before SIGTERM" "[ $rc = 0 ] && [ $w = 0 ] && [ -n '$pid' ] && [ -d '$SF/state/locks/score-test-app-5' ]"
[ -n "$pid" ] && kill -TERM "$pid" 2>/dev/null
wait_for "[ ! -d '$SF/state/locks/score-test-app-5' ] && grep -q 'STOPPED: scorer killed by SIGTERM for PR 5' '$SF/logs/factory.jsonl'" 150; w=$?
sleep 0.5
ok "SIGTERM to the real scorer logs exactly one STOPPED/FAILED record and releases the lock" "[ $rc = 0 ] && [ $w = 0 ] && grep -q 'ENG-1 done' '$T/out' && [ \"\$(jq -s '[.[]|select(.stage==\"score\" and (.result|test(\"^(STOPPED|FAILED)\")))]|length' '$SF/logs/factory.jsonl')\" = 1 ] && grep -q 'STOPPED: scorer killed by SIGTERM for PR 5' '$SF/logs/factory.jsonl' && [ ! -d '$SF/state/locks/score-test-app-5' ] && [ ! -e '$SF/logs/scores.jsonl' ]"
ok "SIGTERM to the real scorer records exactly one structured score_failed event" "jq -es 'map(select(.event==\"score_failed\" and .pr==5 and .scorer==null and (.reason|contains(\"killed by SIGTERM\"))))|length==1' '$SF/logs/factory.jsonl' >/dev/null"
FACTORY_SF="$SF" FACTORY_SCORE_FAILURES_STATE="$T/real-score-failures-state.json" "$SF/bin/score-failures.sh" --dry > "$T/report.out" 2>&1; rrc=$?
ok "the interrupted real scorer is reported by score-failures.sh" "[ $rrc = 0 ] && grep -q 'PR #5' '$T/report.out' && grep -q 'killed by SIGTERM' '$T/report.out'"

run_finish_real SCORE_BLOCK=1; rc=$?
wait_for "[ -d '$SF/state/locks/score-test-app-5' ] && grep -q 'started, dispatch' '$SF/logs/score-pr.log'"; w=$?
pid=$(pgrep -f "$SF/bin/score-pr.sh 5" | head -1)
ok "real scorer is running and holds the lock before SIGKILL" "[ $rc = 0 ] && [ $w = 0 ] && [ -n '$pid' ] && [ -d '$SF/state/locks/score-test-app-5' ]"
[ -n "$pid" ] && kill -KILL "$pid" 2>/dev/null
wait_for "[ ! -d '$SF/state/locks/score-test-app-5' ] && grep -q 'FAILED: scorer exited 137 for PR 5' '$SF/logs/factory.jsonl'" 150; w=$?
sleep 0.5
ok "SIGKILL to the real scorer logs exactly one FAILED record and releases the lock" "[ $rc = 0 ] && [ $w = 0 ] && grep -q 'ENG-1 done' '$T/out' && [ \"\$(jq -s '[.[]|select(.stage==\"score\" and (.result|test(\"^(STOPPED|FAILED)\")))]|length' '$SF/logs/factory.jsonl')\" = 1 ] && grep -q 'FAILED: scorer exited 137 for PR 5' '$SF/logs/factory.jsonl' && [ ! -d '$SF/state/locks/score-test-app-5' ] && [ ! -e '$SF/logs/scores.jsonl' ]"

echo "--- finish backs up uncommitted worktree files before removing the worktree"
set_policy '.scoring.enabled=false'
git -C "$T/co" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git init -q --bare "$T/origin.git"; git -C "$T/co" remote add origin "$T/origin.git"
STUB_PR_HEAD=$(git -C "$T/co" rev-parse main); export STUB_PR_HEAD
WT="$HOME/orca/workspaces/test-app/eng-1-wt"
rm -rf "$WT" "$SF"/backups/workspace-*
git -C "$T/co" worktree prune >/dev/null 2>&1
git -C "$T/co" worktree add -q --detach "$WT" main
printf 'precious work\n' > "$WT/uncommitted.txt"
run_finish; rc=$?
BK=$(find "$SF/backups" -mindepth 1 -maxdepth 1 -type d -name 'workspace-*' 2>/dev/null | sort | tail -1)
ok "finish backs up uncommitted files before removing the worktree and still prints ENG-1 done" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && [ -n '$BK' ] && grep -qx 'precious work' '$BK/uncommitted.txt'"
ok "finish removes the worktree after the backup" "[ ! -e '$WT' ] && grep -q '^orca worktree rm --worktree path:$WT' '$STUB_LOG'"

echo "--- finish keeps the worktree when the backup fails"
set_policy '.scoring.enabled=false'
WT2="$HOME/orca/workspaces/test-app/eng-1-wt2"
rm -rf "$WT2"
git -C "$T/co" worktree add -q --detach "$WT2" main
printf 'must survive\n' > "$WT2/uncommitted2.txt"
cp "$SF/bin/backup-worktree.sh" "$T/real-backup-worktree.sh"
cat > "$SF/bin/backup-worktree.sh" <<'EOS'
#!/bin/bash
echo "backup-worktree: simulated failure" >&2
exit 1
EOS
chmod +x "$SF/bin/backup-worktree.sh"
run_finish; rc=$?
ok "finish exits 0 and still reports done when the backup fails" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out'"
ok "a failed backup keeps the worktree and its uncommitted file" "[ -d '$WT2' ] && grep -qx 'must survive' '$WT2/uncommitted2.txt'"
ok "finish does not remove the worktree when the backup failed" "! grep -q '^orca worktree rm --worktree path:$WT2' '$STUB_LOG'"
ok "finish logs that the backup failed and the worktree was kept" "grep -qF 'backup failed; worktree kept at $WT2' '$SF/logs/factory.jsonl'"
ok "finish's own summary log reports the worktree was kept, not removed" "grep -qF 'claim released; backup failed; worktree kept' '$SF/logs/factory.jsonl'"
labelled() { grep -q '^orca linear label add ENG-1 --label needs-human' "$STUB_LOG"; }
ok "a failed backup logs REMOVAL FAILED and flags needs-human" "grep -q 'REMOVAL FAILED' '$SF/logs/factory.jsonl' && labelled"
cp "$T/real-backup-worktree.sh" "$SF/bin/backup-worktree.sh"; chmod +x "$SF/bin/backup-worktree.sh"
git -C "$T/co" worktree remove --force "$WT2" >/dev/null 2>&1 || rm -rf "$WT2"

echo "--- finish removes the branches and reports failed removal"
WS="$HOME/orca/workspaces/test-app/eng-1-cleanup"
mk_ws() {
  git -C "$T/co" worktree remove --force "$WS" >/dev/null 2>&1 || rm -rf "$WS"
  git -C "$T/co" worktree prune >/dev/null 2>&1
  git -C "$T/co" branch -D factory/ENG-1 >/dev/null 2>&1 || true
  git -C "$T/co" worktree add -q -b factory/ENG-1 "$WS" main || return 1
  echo code > "$WS/a.txt"
  git -C "$T/co" push -q origin factory/ENG-1 2>/dev/null
  STUB_PR_HEAD=$(git -C "$T/co" rev-parse factory/ENG-1); export STUB_PR_HEAD
}
mk_ws
run_finish; rc=$?
ok "finish removes the worktree with --force" "[ $rc = 0 ] && [ ! -d '$WS' ] && grep -q '^orca worktree rm --worktree path:$WS --force' '$STUB_LOG'"
ok "finish deletes the local and remote branch" "! git -C '$T/co' show-ref --verify --quiet refs/heads/factory/ENG-1 && ! git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/ENG-1"
ok "clean finish logs removal and does not flag needs-human" "grep -q 'worktree removed; branch removed' '$SF/logs/factory.jsonl' && ! labelled && ! grep -q 'REMOVAL FAILED' '$SF/logs/factory.jsonl'"
run_finish; rc=$?
ok "second finish with no worktree and no branch is idempotent and adds no needs-human" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && ! labelled && ! grep -q 'REMOVAL FAILED' '$SF/logs/factory.jsonl'"
mk_ws
run_finish STUB_RM_FAIL=1; rc=$?
ok "failed workspace removal logs REMOVAL FAILED, flags needs-human, exits 0 with the ticket Done" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && grep -q 'REMOVAL FAILED: workspace removal failed' '$SF/logs/factory.jsonl' && labelled && grep -q 'Authored by AI' '$STUB_LOG'"
git -C "$T/co" worktree remove --force "$WS" >/dev/null 2>&1 || rm -rf "$WS"
git -C "$T/co" worktree prune >/dev/null 2>&1
git -C "$T/co" branch -D factory/ENG-1 >/dev/null 2>&1; git -C "$T/origin.git" branch -D factory/ENG-1 >/dev/null 2>&1

echo "--- finish deletes a branch whose tip is an ancestor of the merged PR head"
git -C "$T/co" branch -f factory/ENG-1 main
git -C "$T/co" push -q origin factory/ENG-1 2>/dev/null
git -C "$T/co" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "merged head after branch tip"
STUB_PR_HEAD=$(git -C "$T/co" rev-parse main); export STUB_PR_HEAD
run_finish; rc=$?
ok "finish deletes an ancestor local and remote branch without flagging needs-human" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && ! git -C '$T/co' show-ref --verify --quiet refs/heads/factory/ENG-1 && ! git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/ENG-1 && ! labelled && ! grep -q 'REMOVAL FAILED' '$SF/logs/factory.jsonl'"

echo "--- finish keeps a branch with commits not in the merged PR"
WS_U="$HOME/orca/workspaces/test-app/eng-1-unpushed"
rm -rf "$WS_U"; git -C "$T/co" worktree prune >/dev/null 2>&1
git -C "$T/co" branch -f factory/ENG-1 main
git -C "$T/co" push -q origin factory/ENG-1 2>/dev/null
MERGED_HEAD=$(git -C "$T/co" rev-parse factory/ENG-1)
git -C "$T/co" -c user.name=t -c user.email=t@t checkout -q factory/ENG-1
echo "unpushed change" > "$T/co/unpushed.txt"
git -C "$T/co" add unpushed.txt
git -C "$T/co" -c user.name=t -c user.email=t@t commit -q -m "unpushed commit after merge"
UNPUSHED_HEAD=$(git -C "$T/co" rev-parse factory/ENG-1)
git -C "$T/co" checkout -q main
git -C "$T/co" worktree add -q --detach "$WS_U" main
echo code > "$WS_U/a.txt"
export STUB_PR_HEAD="$MERGED_HEAD"
: > "$STUB_COMMENTS"
run_finish; rc=$?
ok "finish with an unpushed commit keeps the worktree and local branch" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && [ -d '$WS_U' ] && [ \"\$(git -C '$T/co' rev-parse factory/ENG-1)\" = '$UNPUSHED_HEAD' ]"
ok "finish with an unpushed commit keeps the remote branch" "git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/ENG-1 && [ \"\$(git -C '$T/origin.git' rev-parse refs/heads/factory/ENG-1)\" = '$MERGED_HEAD' ]"
ok "the merged line carries event merged and the PR number" "jq -se 'map(select(.event==\"merged\")) | length>=1 and (.[0].issue==\"ENG-1\") and (.[0].pr|type)==\"number\"' '$SF/logs/factory.jsonl' >/dev/null"
ok "finish with an unpushed commit logs REMOVAL FAILED and flags needs-human" "grep -q 'REMOVAL FAILED: factory/ENG-1 has commits not in the merged PR' '$SF/logs/factory.jsonl' && labelled && grep -q '^orca linear comment add ENG-1' '$STUB_LOG'"
ok "finish with an unpushed commit does not force-remove the worktree" "! grep -q '^orca worktree rm ' '$STUB_LOG'"
git -C "$T/co" worktree remove --force "$WS_U" >/dev/null 2>&1 || rm -rf "$WS_U"
git -C "$T/co" worktree prune >/dev/null 2>&1
git -C "$T/co" branch -D factory/ENG-1 >/dev/null 2>&1; git -C "$T/origin.git" branch -D factory/ENG-1 >/dev/null 2>&1

echo "--- finish removes a branch whose tip is content-identical to the merged PR head"
set_policy '.scoring.enabled=false'
WS_C="$HOME/orca/workspaces/test-app/eng-1-content"
rm -rf "$WS_C"
git -C "$T/co" worktree prune >/dev/null 2>&1
git -C "$T/co" branch -D factory/ENG-1 >/dev/null 2>&1 || true
MERGED_C=$(git -C "$T/co" rev-parse main)
TREE_C=$(git -C "$T/co" rev-parse "$MERGED_C^{tree}")
EXTRA_C=$(printf 'extra after merge\n' | git -C "$T/co" -c user.name=t -c user.email=t@t commit-tree "$TREE_C" -p "$MERGED_C")
git -C "$T/co" branch -f factory/ENG-1 "$EXTRA_C"
git -C "$T/co" push -q origin factory/ENG-1 2>/dev/null
git -C "$T/co" worktree add -q "$WS_C" factory/ENG-1
export STUB_PR_HEAD="$MERGED_C"
: > "$STUB_COMMENTS"
run_finish; rc=$?
ok "finish removes a worktree and both branches whose tip is content-identical to the merged PR head" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && [ ! -d '$WS_C' ] && ! git -C '$T/co' show-ref --verify --quiet refs/heads/factory/ENG-1 && ! git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/ENG-1"
ok "content-identical finish logs the content-identity acceptance and adds no needs-human label" "! labelled && ! grep -q 'REMOVAL FAILED' '$SF/logs/factory.jsonl' && jq -es 'map(select(.stage==\"finish\" and .issue==\"ENG-1\" and (.result|test(\"content identity\"))))|length==1' '$SF/logs/factory.jsonl' >/dev/null"

echo "--- finish checks the worktree HEAD with the same merged or identical-tree proof"
set_policy '.scoring.enabled=false'
WS_WI="$HOME/orca/workspaces/test-app/eng-1-wsident"
rm -rf "$WS_WI"; git -C "$T/co" worktree prune >/dev/null 2>&1
git -C "$T/co" branch -D factory/ENG-1 >/dev/null 2>&1 || true
MERGED_WI=$(git -C "$T/co" rev-parse main)
TREE_WI=$(git -C "$T/co" rev-parse "$MERGED_WI^{tree}")
EXTRA_WI=$(printf 'same tree\n' | git -C "$T/co" -c user.name=t -c user.email=t@t commit-tree "$TREE_WI" -p "$MERGED_WI")
git -C "$T/co" branch -f factory/ENG-1 "$MERGED_WI"
git -C "$T/co" push -q origin factory/ENG-1 2>/dev/null
git -C "$T/co" worktree add -q --detach "$WS_WI" "$EXTRA_WI"
export STUB_PR_HEAD="$MERGED_WI"
: > "$STUB_COMMENTS"
run_finish; rc=$?
ok "finish removes a worktree whose HEAD tree is identical to the merged PR head" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && [ ! -d '$WS_WI' ] && ! git -C '$T/co' show-ref --verify --quiet refs/heads/factory/ENG-1 && ! git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/ENG-1 && ! labelled && ! grep -q 'REMOVAL FAILED' '$SF/logs/factory.jsonl'"
ok "identical-tree worktree finish logs the workspace HEAD acceptance" "jq -es 'map(select(.stage==\"finish\" and .issue==\"ENG-1\" and (.result|test(\"workspace HEAD accepted\"))))|length==1' '$SF/logs/factory.jsonl' >/dev/null"

echo "--- DEV-646: identical-tree finish checks for a running worker or an open change request right before removal"
set_policy '.scoring.enabled=false'
CLAIM_F="$SF/state/claims/test-app/ENG-1/state.json"
WS_ID="$HOME/orca/workspaces/test-app/eng-1-identity"
mk_identity_fixture() {
  git -C "$T/co" worktree remove --force "$WS_ID" >/dev/null 2>&1 || rm -rf "$WS_ID"
  git -C "$T/co" worktree prune >/dev/null 2>&1
  git -C "$T/co" branch -D factory/ENG-1 >/dev/null 2>&1 || true
  git -C "$T/origin.git" branch -D factory/ENG-1 >/dev/null 2>&1 || true
  MERGED_ID=$(git -C "$T/co" rev-parse main)
  TREE_ID=$(git -C "$T/co" rev-parse "$MERGED_ID^{tree}")
  EXTRA_ID=$(printf 'identity gate fixture\n' | git -C "$T/co" -c user.name=t -c user.email=t@t commit-tree "$TREE_ID" -p "$MERGED_ID")
  git -C "$T/co" branch -f factory/ENG-1 "$EXTRA_ID"
  git -C "$T/co" push -q origin factory/ENG-1 2>/dev/null
  git -C "$T/co" worktree add -q "$WS_ID" factory/ENG-1
  export STUB_PR_HEAD="$MERGED_ID"
}
reset_claim_worker_fields() {
  jq 'del(.dispatchId, .staleDispatchId, .staleDispatchIds, .stoppedDispatchId, .workerStoppedAt)' "$CLAIM_F" > "$T/claim-tmp.$$" && mv "$T/claim-tmp.$$" "$CLAIM_F"
}
kept_identity_asserts() { # LABEL REASON
  ok "$1: finish still reaches Done" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out'"
  ok "$1: keeps the worktree" "[ -d '$WS_ID' ]"
  ok "$1: keeps the local branch" "git -C '$T/co' show-ref --verify --quiet refs/heads/factory/ENG-1"
  ok "$1: keeps the remote branch" "git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/ENG-1"
  ok "$1: adds no needs-human label and logs no REMOVAL FAILED" "! labelled && ! grep -q 'REMOVAL FAILED' '$SF/logs/factory.jsonl'"
  ok "$1: logs a clear kept reason" "grep -qF \"worktree kept at $WS_ID because $2\" '$SF/logs/factory.jsonl'"
}

mk_identity_fixture
reset_claim_worker_fields
jq '.dispatchId="dev646-current"' "$CLAIM_F" > "$T/claim-tmp.$$" && mv "$T/claim-tmp.$$" "$CLAIM_F"
run_finish STUB_WORKER_WORKING=1; rc=$?
kept_identity_asserts "identical-tree finish with a running current worker" "a worker is still running for ENG-1"

mk_identity_fixture
reset_claim_worker_fields
jq '.staleDispatchIds=["dev646-stale"]' "$CLAIM_F" > "$T/claim-tmp.$$" && mv "$T/claim-tmp.$$" "$CLAIM_F"
run_finish STUB_WORKER_WORKING=1; rc=$?
kept_identity_asserts "identical-tree finish with a running stale worker" "a worker is still running for ENG-1"

mk_identity_fixture
reset_claim_worker_fields
jq '.dispatchId="dev646-unreadable"' "$CLAIM_F" > "$T/claim-tmp.$$" && mv "$T/claim-tmp.$$" "$CLAIM_F"
run_finish STUB_WORKER_SHOW_FAIL=1; rc=$?
kept_identity_asserts "identical-tree finish with an unreadable worker status" "worker status for ENG-1 could not be read"

mk_identity_fixture
reset_claim_worker_fields
run_finish STUB_CR_LIST='[{"number":9,"state":"open"}]'; rc=$?
kept_identity_asserts "identical-tree finish with an open change request" "an open change request on factory/ENG-1"

mk_identity_fixture
reset_claim_worker_fields
run_finish STUB_CR_LIST_FAIL=1; rc=$?
kept_identity_asserts "identical-tree finish with an unreadable change request list" "change requests for factory/ENG-1 could not be read"

mk_identity_fixture
reset_claim_worker_fields
cat > "$SF/bin/backup-worktree.sh" <<'EOS'
#!/bin/bash
echo "backup-worktree: simulated failure" >&2
exit 1
EOS
chmod +x "$SF/bin/backup-worktree.sh"
run_finish; rc=$?
ok "identical-tree finish with a failed backup still reaches Done" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out'"
ok "identical-tree finish with a failed backup keeps the worktree and both branches" "[ -d '$WS_ID' ] && git -C '$T/co' show-ref --verify --quiet refs/heads/factory/ENG-1 && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/ENG-1"
BK_MSG="backup failed; worktree kept at $WS_ID"
ok "identical-tree finish with a failed backup logs REMOVAL FAILED and flags needs-human" "grep -q 'REMOVAL FAILED' '$SF/logs/factory.jsonl' && labelled && grep -qF '$BK_MSG' '$SF/logs/factory.jsonl'"
cp "$T/real-backup-worktree.sh" "$SF/bin/backup-worktree.sh"; chmod +x "$SF/bin/backup-worktree.sh"

mk_identity_fixture
cp "$CLAIM_F" "$T/claim-backup-identity.json"
printf 'not valid json\n' > "$CLAIM_F"
run_finish; rc=$?
kept_identity_asserts "identical-tree finish with an unreadable claim state" "worker status for ENG-1 could not be read"
cp "$T/claim-backup-identity.json" "$CLAIM_F"

mk_identity_fixture
reset_claim_worker_fields
run_finish; rc=$?
ok "identical tree with no running worker and no open change request is still removed" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && [ ! -d '$WS_ID' ] && ! git -C '$T/co' show-ref --verify --quiet refs/heads/factory/ENG-1 && ! git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/ENG-1 && ! labelled && ! grep -q 'REMOVAL FAILED' '$SF/logs/factory.jsonl'"

echo "--- DEV-646: identical-tree branch-only removal (no worktree) is gated the same way"
set_policy '.scoring.enabled=false'
mk_branch_only_identity_fixture() {
  git -C "$T/co" worktree prune >/dev/null 2>&1
  git -C "$T/co" branch -D factory/ENG-1 >/dev/null 2>&1 || true
  git -C "$T/origin.git" branch -D factory/ENG-1 >/dev/null 2>&1 || true
  MERGED_BO=$(git -C "$T/co" rev-parse main)
  TREE_BO=$(git -C "$T/co" rev-parse "$MERGED_BO^{tree}")
  EXTRA_BO=$(printf 'branch only identity fixture\n' | git -C "$T/co" -c user.name=t -c user.email=t@t commit-tree "$TREE_BO" -p "$MERGED_BO")
  git -C "$T/co" branch -f factory/ENG-1 "$EXTRA_BO"
  git -C "$T/co" push -q origin factory/ENG-1 2>/dev/null
  export STUB_PR_HEAD="$MERGED_BO"
}
mk_branch_only_identity_fixture
reset_claim_worker_fields
jq '.dispatchId="dev646-branch-only"' "$CLAIM_F" > "$T/claim-tmp.$$" && mv "$T/claim-tmp.$$" "$CLAIM_F"
run_finish STUB_WORKER_WORKING=1; rc=$?
ok "branch-only identical tree keeps both branches for a running worker" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && git -C '$T/co' show-ref --verify --quiet refs/heads/factory/ENG-1 && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/ENG-1 && ! labelled && ! grep -q 'REMOVAL FAILED' '$SF/logs/factory.jsonl'"
ok "branch-only identical tree logs a clear kept reason" "grep -qF 'branch factory/ENG-1 kept because a worker is still running for ENG-1' '$SF/logs/factory.jsonl'"
reset_claim_worker_fields
run_finish; rc=$?
ok "branch-only identical tree removes both branches with no running worker and no open change request" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && ! git -C '$T/co' show-ref --verify --quiet refs/heads/factory/ENG-1 && ! git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/ENG-1"
git -C "$T/co" branch -D factory/ENG-1 >/dev/null 2>&1; git -C "$T/origin.git" branch -D factory/ENG-1 >/dev/null 2>&1

echo "--- DEV-791: finish follows a worker whose dispatch handed on to a later one"
mk_identity_fixture
reset_claim_worker_fields
jq '.dispatchId="dev791-current"' "$CLAIM_F" > "$T/claim-tmp.$$" && mv "$T/claim-tmp.$$" "$CLAIM_F"
run_finish STUB_HANDOVER_MAP="dev791-current=dev791-next" STUB_HANDOVER_LIVE="dev791-next"; rc=$?
kept_identity_asserts "identical-tree finish with a live handed-on worker" "a worker is still running for ENG-1"

mk_identity_fixture
reset_claim_worker_fields
jq '.dispatchId="dev791-current"' "$CLAIM_F" > "$T/claim-tmp.$$" && mv "$T/claim-tmp.$$" "$CLAIM_F"
run_finish STUB_HANDOVER_MAP="dev791-current=dev791-next"; rc=$?
ok "identical-tree finish with a settled handed-on chain removes the worktree and both branches" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && [ ! -d '$WS_ID' ] && ! git -C '$T/co' show-ref --verify --quiet refs/heads/factory/ENG-1 && ! git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/ENG-1 && ! labelled && ! grep -q 'REMOVAL FAILED' '$SF/logs/factory.jsonl'"

mk_identity_fixture
reset_claim_worker_fields
jq '.dispatchId="dev791-current"' "$CLAIM_F" > "$T/claim-tmp.$$" && mv "$T/claim-tmp.$$" "$CLAIM_F"
run_finish STUB_HANDOVER_MAP="dev791-current=dev791-next" STUB_WORKER_SHOW_FAIL_IDS="dev791-next"; rc=$?
kept_identity_asserts "identical-tree finish with an unreadable handed-on chain" "worker status for ENG-1 could not be read (worker dev791-current chain could not be read)"

mk_identity_fixture
reset_claim_worker_fields
jq '.staleDispatchIds=["dev791-stale"]' "$CLAIM_F" > "$T/claim-tmp.$$" && mv "$T/claim-tmp.$$" "$CLAIM_F"
run_finish STUB_HANDOVER_MAP="dev791-stale=dev791-stale-next" STUB_HANDOVER_LIVE="dev791-stale-next"; rc=$?
kept_identity_asserts "identical-tree finish with a live handed-on stale id" "a worker is still running for ENG-1"

mk_identity_fixture
reset_claim_worker_fields
jq '.dispatchId="dev791-stopped" | .stoppedDispatchId="dev791-stopped"' "$CLAIM_F" > "$T/claim-tmp.$$" && mv "$T/claim-tmp.$$" "$CLAIM_F"
run_finish STUB_WORKER_SHOW_FAIL_IDS="dev791-stopped"; rc=$?
kept_identity_asserts "identical-tree finish with a failed read of the stopped dispatch" "worker status for ENG-1 could not be read"

mk_identity_fixture
reset_claim_worker_fields
jq '.dispatchId="dev791-stopped-live" | .stoppedDispatchId="dev791-stopped-live"' "$CLAIM_F" > "$T/claim-tmp.$$" && mv "$T/claim-tmp.$$" "$CLAIM_F"
run_finish STUB_HANDOVER_MAP="dev791-stopped-live=dev791-stopped-next" STUB_HANDOVER_LIVE="dev791-stopped-next"; rc=$?
kept_identity_asserts "identical-tree finish with a stopped dispatch that handed on to a live dispatch" "a worker is still running for ENG-1"

git -C "$T/co" worktree remove --force "$WS_ID" >/dev/null 2>&1 || rm -rf "$WS_ID"
git -C "$T/co" worktree prune >/dev/null 2>&1
mk_branch_only_identity_fixture
reset_claim_worker_fields
jq '.dispatchId="dev791-current"' "$CLAIM_F" > "$T/claim-tmp.$$" && mv "$T/claim-tmp.$$" "$CLAIM_F"
run_finish STUB_HANDOVER_MAP="dev791-current=dev791-next" STUB_HANDOVER_LIVE="dev791-next"; rc=$?
ok "branch-only identical tree keeps both branches for a live handed-on worker" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && [ ! -d '$WS_ID' ] && git -C '$T/co' show-ref --verify --quiet refs/heads/factory/ENG-1 && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/ENG-1 && ! labelled && ! grep -q 'REMOVAL FAILED' '$SF/logs/factory.jsonl'"
ok "branch-only identical tree logs a clear kept reason for a live handed-on worker" "grep -qF 'branch factory/ENG-1 kept because a worker is still running for ENG-1' '$SF/logs/factory.jsonl'"
git -C "$T/co" branch -D factory/ENG-1 >/dev/null 2>&1; git -C "$T/origin.git" branch -D factory/ENG-1 >/dev/null 2>&1

WS_WB="$HOME/orca/workspaces/test-app/eng-1-wschanged"
rm -rf "$WS_WB"; git -C "$T/co" worktree prune >/dev/null 2>&1
git -C "$T/co" branch -D factory/ENG-1 >/dev/null 2>&1 || true
MERGED_WB=$(git -C "$T/co" rev-parse main)
BLOB_WB=$(printf 'changed content\n' | git -C "$T/co" hash-object -w --stdin)
TREE_WB=$(printf '100644 blob %s\ta.txt\n' "$BLOB_WB" | git -C "$T/co" mktree)
EXTRA_WB=$(printf 'changed after merge\n' | git -C "$T/co" -c user.name=t -c user.email=t@t commit-tree "$TREE_WB" -p "$MERGED_WB")
git -C "$T/co" branch -f factory/ENG-1 "$MERGED_WB"
git -C "$T/co" push -q origin factory/ENG-1 2>/dev/null
git -C "$T/co" worktree add -q --detach "$WS_WB" "$EXTRA_WB"
export STUB_PR_HEAD="$MERGED_WB"
: > "$STUB_COMMENTS"
run_finish; rc=$?
ok "finish keeps a worktree whose HEAD changes content after the merge" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && [ -d '$WS_WB' ] && git -C '$T/co' show-ref --verify --quiet refs/heads/factory/ENG-1 && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/ENG-1 && labelled && grep -q 'REMOVAL FAILED: workspace HEAD has commits not in the merged PR' '$SF/logs/factory.jsonl'"
ok "finish does not remove a worktree whose HEAD changed content" "! grep -q '^orca worktree rm ' '$STUB_LOG'"
git -C "$T/co" worktree remove --force "$WS_WB" >/dev/null 2>&1 || rm -rf "$WS_WB"
git -C "$T/co" worktree prune >/dev/null 2>&1
git -C "$T/co" branch -D factory/ENG-1 >/dev/null 2>&1; git -C "$T/origin.git" branch -D factory/ENG-1 >/dev/null 2>&1

echo "--- finish keeps the remote branch if its tip moves after the check"
WS_R="$HOME/orca/workspaces/test-app/eng-1-race"
rm -rf "$WS_R"; git -C "$T/co" worktree prune >/dev/null 2>&1
git -C "$T/co" branch -D factory/ENG-1 >/dev/null 2>&1 || true
git -C "$T/co" branch -f factory/ENG-1 main
git -C "$T/co" push -q origin factory/ENG-1 2>/dev/null
git -C "$T/co" worktree add -q "$WS_R" factory/ENG-1
RACE_OLD=$(git -C "$T/co" rev-parse factory/ENG-1)
RACE_NEW=$(git -C "$T/co" -c user.name=t -c user.email=t@t commit-tree 'HEAD^{tree}' -p "$RACE_OLD" -m "pushed after the tip check")
git -C "$T/co" push -q origin "$RACE_NEW:refs/heads/race-hold" 2>/dev/null
git -C "$T/co" push -q origin :refs/heads/race-hold 2>/dev/null
REAL_GIT=$(command -v git)
cat > "$T/stub/git" <<'EOS'
#!/bin/bash
if [ -n "$RACE_NEW_SHA" ] && [ "$1" = "-C" ] && [ "$2" = "$RACE_CHECKOUT" ] && [ "$3" = "ls-remote" ]; then
  out=$("$REAL_GIT" "$@"); rc=$?
  "$REAL_GIT" --git-dir="$RACE_ORIGIN" update-ref refs/heads/factory/ENG-1 "$RACE_NEW_SHA"
  printf '%s\n' "$out"
  exit $rc
fi
exec "$REAL_GIT" "$@"
EOS
chmod +x "$T/stub/git"
: > "$STUB_COMMENTS"
run_finish STUB_PR_HEAD="$RACE_OLD" RACE_CHECKOUT="$T/co" RACE_ORIGIN="$T/origin.git" RACE_NEW_SHA="$RACE_NEW" REAL_GIT="$REAL_GIT"; rc=$?
rm -f "$T/stub/git"
ok "finish keeps the remote branch when its tip moves after the check" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && git -C '$T/origin.git' show-ref --verify --quiet refs/heads/factory/ENG-1 && [ \"\$(git -C '$T/origin.git' rev-parse refs/heads/factory/ENG-1)\" = '$RACE_NEW' ]"
ok "a moved remote tip logs REMOVAL FAILED and flags needs-human" "grep -q 'REMOVAL FAILED: remote branch factory/ENG-1 deletion failed' '$SF/logs/factory.jsonl' && labelled && grep -q 'remote branch factory/ENG-1 deletion failed' '$STUB_COMMENTS'"
git -C "$T/co" worktree remove --force "$WS_R" >/dev/null 2>&1 || rm -rf "$WS_R"
git -C "$T/co" worktree prune >/dev/null 2>&1
git -C "$T/co" branch -D factory/ENG-1 >/dev/null 2>&1; git -C "$T/origin.git" branch -D factory/ENG-1 >/dev/null 2>&1

echo "--- finish_fail comment is idempotent and warns when Linear writes fail"
WS_F="$HOME/orca/workspaces/test-app/eng-1-fail"
rm -rf "$WS_F"; git -C "$T/co" worktree prune >/dev/null 2>&1
git -C "$T/co" worktree add -q --detach "$WS_F" main
STUB_PR_HEAD=$(git -C "$T/co" rev-parse main); export STUB_PR_HEAD
: > "$STUB_COMMENTS"
run_finish STUB_RM_FAIL=1; rc1=$?
run_finish STUB_RM_FAIL=1; rc2=$?
ok "repeated finish failures add only one needs-human comment" "[ $rc1 = 0 ] && [ $rc2 = 0 ] && [ \"\$(grep -c '^Factory finish:' '$STUB_COMMENTS')\" = 1 ] && grep -q 'cleanup needs a human' '$STUB_COMMENTS'"
ok "a repeated failure still logs REMOVAL FAILED and does not add a second comment" "grep -q 'REMOVAL FAILED: workspace removal failed' '$SF/logs/factory.jsonl' && [ \"\$(grep -c '^Factory finish:' '$STUB_COMMENTS')\" = 1 ]"
: > "$STUB_COMMENTS"; : > "$SF/logs/factory.jsonl"
env GH_TRY_FAST=1 STUB_RM_FAIL=1 STUB_LABEL_FAIL=1 STUB_COMMENT_FAIL=1 "$SF/bin/finish.sh" ENG-1 5 > "$T/out" 2>&1; rc=$?
ok "finish_fail logs a warning when the needs-human label and comment still fail" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && grep -q 'WARNING: could not add needs-human label' '$SF/logs/factory.jsonl' && grep -q 'WARNING: could not add needs-human comment' '$SF/logs/factory.jsonl'"
git -C "$T/co" worktree remove --force "$WS_F" >/dev/null 2>&1 || rm -rf "$WS_F"
git -C "$T/co" worktree prune >/dev/null 2>&1

echo "--- an unrelated truncated comment does not block but a truncated prefix of the posted text does"
WS_TR="$HOME/orca/workspaces/test-app/eng-1-trunc"
rm -rf "$WS_TR"; git -C "$T/co" worktree prune >/dev/null 2>&1
git -C "$T/co" worktree add -q --detach "$WS_TR" main
STUB_PR_HEAD=$(git -C "$T/co" rev-parse main); export STUB_PR_HEAD
trunc_json() { # BODY
  jq -n --arg b "$1" '{result:{issue:{identifier:"ENG-1"},comments:[{body:$b,bodyTruncated:true}],meta:{partial:false,includeErrors:[],sections:{comments:{hasMore:false,capReached:false}}}}}'
}
trunc_json 'A long unrelated comment that Linear cut short before the end...' > "$T/trunc-unrelated.json"
: > "$STUB_COMMENTS"; : > "$SF/logs/factory.jsonl"
run_finish STUB_RM_FAIL=1 STUB_COMMENTS_JSON="$T/trunc-unrelated.json"; rc1=$?
unrelated_ok=0
if [ "$rc1" = 0 ] && [ "$(grep -c '^Factory finish:' "$STUB_COMMENTS")" = 1 ] && ! grep -q 'WARNING: could not add needs-human comment' "$SF/logs/factory.jsonl"; then unrelated_ok=1; fi
trunc_json 'Factory finish: workspace removal failed...' > "$T/trunc-prefix.json"
: > "$STUB_COMMENTS"; : > "$SF/logs/factory.jsonl"
run_finish STUB_RM_FAIL=1 STUB_COMMENTS_JSON="$T/trunc-prefix.json"; rc2=$?
ok "an unrelated truncated comment does not block but a truncated prefix of the posted text does" "[ $unrelated_ok = 1 ] && [ $rc2 = 0 ] && [ \$(grep -c '^Factory finish:' '$STUB_COMMENTS') = 0 ] && grep -q 'WARNING: could not add needs-human comment' '$SF/logs/factory.jsonl'"
git -C "$T/co" worktree remove --force "$WS_TR" >/dev/null 2>&1 || rm -rf "$WS_TR"
git -C "$T/co" worktree prune >/dev/null 2>&1

echo "--- no merge rule or approval step reads a score"
for f in bin/merge.sh bin/approval.sh bin/approvals.sh; do
  ok "$f does not read scores.jsonl" "! grep -q 'scores\\.jsonl' '$D/$f'"
done

echo "--- DEV-571: finish closes the stage worker recorded on the claim"
set_policy '.scoring.enabled=false'
CLAIM_F="$SF/state/claims/test-app/ENG-1/state.json"
jq '.dispatchId="stub-dispatch-1"' "$CLAIM_F" > "$T/claim-stop" && mv "$T/claim-stop" "$CLAIM_F"
: > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"
"$SF/bin/finish.sh" ENG-1 1 > "$T/out" 2>&1; rc=$?
ok "finish releases the recorded settled stage worker terminal and still reaches Done" "[ $rc = 0 ] && grep -q '^orca orchestration worker-release --dispatch stub-dispatch-1 ' '$STUB_LOG' && ! grep -q '^orca orchestration worker-stop ' '$STUB_LOG' && grep -q 'ENG-1 done' '$T/out'"
ok "finish records the stopped dispatch on the released claim" "jq -e '.stage==\"done\" and .stoppedDispatchId==\"stub-dispatch-1\"' '$CLAIM_F' >/dev/null"
jq '.dispatchId="stub-dispatch-1" | del(.stoppedDispatchId, .workerStoppedAt)' "$CLAIM_F" > "$T/claim-stop" && mv "$T/claim-stop" "$CLAIM_F"
: > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"
env STUB_RELEASE_FAIL=1 "$SF/bin/finish.sh" ENG-1 1 > "$T/out" 2>&1; rc=$?
ok "finish still reaches Done when the worker release fails" "[ $rc = 0 ] && grep -q '^orca orchestration worker-release --dispatch stub-dispatch-1 ' '$STUB_LOG' && grep -q 'ENG-1 done' '$T/out' && grep -q 'WARNING: worker stop failed for stub-dispatch-1' '$SF/logs/factory.jsonl'"
ok "finish records nothing after a failed worker release" "jq -e '.stage==\"done\" and (has(\"stoppedDispatchId\")|not)' '$CLAIM_F' >/dev/null"
jq '.dispatchId="stub-dispatch-2" | del(.stoppedDispatchId, .workerStoppedAt)' "$CLAIM_F" > "$T/claim-stop" && mv "$T/claim-stop" "$CLAIM_F"
: > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"
env STUB_WORKER_WORKING=1 "$SF/bin/finish.sh" ENG-1 1 > "$T/out" 2>&1; rc=$?
ok "finish leaves an unreported live worker alone and still reaches Done" "[ $rc = 0 ] && ! grep -qE '^orca orchestration worker-(stop|release) ' '$STUB_LOG' && grep -q 'ENG-1 done' '$T/out' && jq -e '.stage==\"done\" and .dispatchId==\"stub-dispatch-2\" and (has(\"stoppedDispatchId\")|not)' '$CLAIM_F' >/dev/null"

echo "--- DEV-882: finish records merged event facts once"
: > "$STUB_LOG"; : > "$SF/logs/factory.jsonl"
"$SF/bin/finish.sh" ENG-1 5 > "$T/out" 2>&1; rc=$?
ok "merged event has title, repository, url, mergedAt, additions and deletions" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && jq -se 'map(select(.event==\"merged\")) | length==1 and .[0].issue==\"ENG-1\" and (.[0].pr|type)==\"number\" and .[0].pr==5 and .[0].title==\"Test\" and .[0].repository==\"test-app\" and .[0].url==\"https://github.com/acme/test-app/pull/5\" and .[0].mergedAt==\"2026-01-01T00:10:00Z\" and .[0].additions==12 and .[0].deletions==3' '$SF/logs/factory.jsonl' >/dev/null"
ok "finish makes exactly one best-effort facts read" "[ \$(grep -c -- '--json url,mergedAt,additions,deletions ' '$STUB_LOG') = 1 ]"
ok "finish keeps the same Linear calls, no label calls and the final done claim" "[ \$(grep -c '^orca linear issue ENG-1 --json\$' '$STUB_LOG') = 1 ] && [ \$(grep -c '^orca linear issue ENG-1 --comments --json\$' '$STUB_LOG') = 0 ] && ! grep -qE '^orca linear label (add|remove)' '$STUB_LOG' && jq -e '.stage==\"done\"' '$SF/state/claims/test-app/ENG-1/state.json' >/dev/null"

run_finish STUB_FACTS_ADDITIONS=0 STUB_FACTS_DELETIONS=0; rc=$?
ok "a real 0 additions and 0 deletions stays 0 on the merged event" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && jq -se 'map(select(.event==\"merged\")) | length==1 and .[0].additions==0 and .[0].deletions==0' '$SF/logs/factory.jsonl' >/dev/null"

run_finish STUB_FACTS_MERGED_AT="2026-01-01T00:10:00.123456Z"; rc=$?
ok "fractional seconds are removed from mergedAt" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && jq -se 'map(select(.event==\"merged\")) | length==1 and .[0].mergedAt==\"2026-01-01T00:10:00Z\"' '$SF/logs/factory.jsonl' >/dev/null"

run_finish STUB_FACTS_FAIL=1; rc=$?
ok "a failed facts read still exits 0 and logs merged with numeric pr and null facts" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && jq -se 'map(select(.event==\"merged\")) | length==1 and .[0].issue==\"ENG-1\" and (.[0].pr|type)==\"number\" and .[0].pr==5 and .[0].title==\"Test\" and .[0].repository==\"test-app\" and .[0].url==null and .[0].mergedAt==null and .[0].additions==null and .[0].deletions==null' '$SF/logs/factory.jsonl' >/dev/null && [ \$(grep -c -- '--json url,mergedAt,additions,deletions ' '$STUB_LOG') = 1 ]"

run_finish STUB_FACTS_RAW='{ not json'; rc=$?
ok "a malformed facts response still exits 0 and logs merged with null facts" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && jq -se 'map(select(.event==\"merged\")) | length==1 and (.[0].pr|type)==\"number\" and .[0].pr==5 and .[0].url==null and .[0].mergedAt==null and .[0].additions==null and .[0].deletions==null' '$SF/logs/factory.jsonl' >/dev/null && [ \$(grep -c -- '--json url,mergedAt,additions,deletions ' '$STUB_LOG') = 1 ]"

run_finish STUB_FACTS_RAW='{"url":"ftp://bad","mergedAt":"not-a-time","additions":-1,"deletions":4}'; rc=$?
ok "unusable values and a negative count are logged as null without failing" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && jq -se 'map(select(.event==\"merged\")) | length==1 and .[0].url==null and .[0].mergedAt==null and .[0].additions==null and .[0].deletions==null' '$SF/logs/factory.jsonl' >/dev/null"

run_finish STUB_FACTS_RAW='{"url":"https://github.com/acme/test-app/pull/5","mergedAt":"2026-01-01T00:10:00Z","additions":-1,"deletions":4}'; rc=$?
ok "one invalid count makes both counts null while keeping usable url and mergedAt" "[ $rc = 0 ] && grep -q 'ENG-1 done' '$T/out' && jq -se 'map(select(.event==\"merged\")) | length==1 and .[0].url==\"https://github.com/acme/test-app/pull/5\" and .[0].mergedAt==\"2026-01-01T00:10:00Z\" and .[0].additions==null and .[0].deletions==null' '$SF/logs/factory.jsonl' >/dev/null"

echo "--- DEV-866: finish prunes short review scopes for the merged pull request"
printf '%s\n' '{"shortReviewsUsed":1,"missesTotal":0,"sameMisses":{},"stopped":false,"stoppedReason":null,"stoppedAt":null,"scopes":[{"repo":"acme/test-app","pr":5,"head":"a","approvedBase":"b","paths":["a.sh"],"at":"x"},{"repo":"acme/test-app","pr":6,"head":"c","approvedBase":"d","paths":["b.sh"],"at":"x"}]}' > "$SF/state/short-review.json"
run_finish STUB_FACTS_FAIL=1; rc=$?
ok "finish prunes the merged pull request scope and keeps other scopes" "[ $rc = 0 ] && [ \"\$(jq -r '.scopes|length' '$SF/state/short-review.json')\" = 1 ] && [ \"\$(jq -r '.scopes[0].pr' '$SF/state/short-review.json')\" = 6 ]"
rm -f "$SF/state/short-review.json"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
