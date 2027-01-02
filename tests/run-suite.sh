#!/bin/bash
# tests/run-suite.sh [REPO_DIR]
# Stub test for bin/run.sh: two concurrent starts for one ticket start exactly one worker,
# and a run.sh whose per-ticket claim lock is already held exits 5 and starts no worker.
# This is the sweep-against-wake-up case. Uses a fake HOME, a local bare remote and stub gh and orca.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-run-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/log" "$T/hold"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
export FACTORY_DOCKER_TIMEOUT=1
SFT="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
case "$*" in
  "auth status") echo "Logged in"; exit 0;;
  "pr list "*)
    [ "${STUB_PR_LIST_FAIL:-0}" = 1 ] && { echo "gh: simulated pull request list failure" >&2; exit 1; }
    if [ -n "${STUB_PR_LIST_JSON:-}" ]; then printf '%s\n' "$STUB_PR_LIST_JSON"; exit 0; fi
    [ -n "${STUB_PR_LIST_NUMBER:-}" ] && { printf '[{"number":%s,"state":"open"}]\n' "$STUB_PR_LIST_NUMBER"; exit 0; }
    printf '[]\n'; exit 0;;
  "api user "*) echo "${STUB_WHOAMI:-factory-bot}"; exit 0;;
  "api graphql"*)
    [ "${STUB_THREADS_FAIL:-0}" = 1 ] && exit 1
    case "$*" in
      *"pageInfo{hasNextPage"*)
        JQEXPR=""; prev=""
        for a in "$@"; do [ "$prev" = "--jq" ] && JQEXPR="$a"; prev="$a"; done
        RAW='{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":'"${STUB_THREADS_JSON:-[]}"'}}}}}'
        if [ -n "$JQEXPR" ]; then printf '%s' "$RAW" | jq -c "$JQEXPR"; else printf '%s' "$RAW"; fi
        exit 0;;
    esac
    echo "${STUB_UNRESOLVED_THREADS:-0}"; exit 0;;
  "api "*"/pulls/"*"/reviews "*)
    [ "${STUB_REVIEWS_FAIL:-0}" = 1 ] && exit 1
    if [ -n "${STUB_LATEST_REVIEWS_JSON:-}" ]; then
      printf '%s' "$STUB_LATEST_REVIEWS_JSON" | jq -c '.[] | {login, state, at: (.at // "2026-01-01T00:00:00Z")}'
    fi
    exit 0;;
  *"--json mergeStateStatus,mergeable"*)
    [ "${STUB_MERGEABLE_FAIL:-0}" = 1 ] && exit 1
    printf '{"mergeable":"%s"}\n' "${STUB_MERGEABLE:-clean}"; exit 0;;
  *"--json statusCheckRollup"*)
    [ "${STUB_CHECKS_FAIL:-0}" = 1 ] && exit 1
    if [ -n "${STUB_CHECKS_JSON:-}" ]; then printf '%s\n' "$STUB_CHECKS_JSON"
    else printf '[{"name":"build","state":"pass"}]\n'; fi
    exit 0;;
  *"--json isDraft"*)
    [ "${STUB_IS_DRAFT_FAIL:-0}" = 1 ] && { echo "gh: simulated draft status read failure" >&2; exit 1; }
    printf '{"isDraft":%s}\n' "${STUB_IS_DRAFT:-false}"; exit 0;;
  *"--json headRefOid"*)
    [ "${STUB_PR_HEAD_FAIL:-0}" = 1 ] && { echo "gh: simulated head read failure" >&2; exit 1; }
    printf '{"headSha":"%s"}\n' "${STUB_PR_HEAD:-${STUB_HEAD_SHA:-def456}}"; exit 0;;
  *"--json labels "*) printf '{"labels":[]}\n'; exit 0;;
  "pr diff"*) echo "${STUB_DIFF_TEXT:-diff --git a b}"; exit 0;;
esac
exit 0
EOF
cat > "$T/stub/orca" <<'EOF'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear issue") echo '{"result":{"issue":{"identifier":"ENG-1","title":"Run one stage worker","description":"A description long enough for the run stage stub to accept."},"relations":[],"meta":{"partial":false,"includeErrors":[],"sections":{"relations":{"returned":0,"cap":100,"capReached":false,"hasMore":false}}}}}';;
  "orchestration worker-start")
    FROM=""
    PREV=""
    for a in "$@"; do
      [ "$PREV" = "--from" ] && FROM=$a
      PREV=$a
    done
    if [ -n "${ORCA_AGENT_SESSION_ID:-}" ] && [ -n "$FROM" ] && [ "$FROM" != "$ORCA_AGENT_SESSION_ID" ] && [[ "$FROM" != orca_session_id:* ]]; then
      echo "{\"ok\":false,\"error\":{\"code\":\"consumer_fenced\",\"message\":\"This command runs as agent session $ORCA_AGENT_SESSION_ID, so --from $FROM would act as a different caller. Drop --from: this session's orchestration commands already act as this session. No request was sent.\"}}"
      echo "error: consumer_fenced: This command runs as agent session $ORCA_AGENT_SESSION_ID, so --from $FROM would act as a different caller. Drop --from: this session's orchestration commands already act as this session. No request was sent." >&2
      exit 1
    fi
    echo "worker-start-env ${ORCA_AGENT_SESSION_ID:-unset}" >> "$STUB_LOG"
    if [ -n "${MARK_LOG:-}" ] && [ -n "${MARK_STATE:-}" ]; then
      jq -c '.startInProgress // null' "$MARK_STATE" >> "$MARK_LOG" 2>/dev/null || true
    fi
    if [ -n "${WORKER_HOLD_DIR:-}" ]; then
      touch "$WORKER_HOLD_DIR/started"
      i=0
      while [ ! -f "$WORKER_HOLD_DIR/release" ] && [ "$i" -lt 100 ]; do sleep 0.05; i=$((i+1)); done
    fi
    if [ -n "${WORKER_ASYNC:-}" ]; then
      touch "$WORKER_ASYNC/worker-started"
      ( while [ ! -f "$WORKER_ASYNC/release-worker" ]; do sleep 0.05; done; touch "$WORKER_ASYNC/worker-done" ) >/dev/null 2>&1 &
    fi
    MODEL=""
    PREV=""
    for a in "$@"; do
      [ "$PREV" = "--model" ] && MODEL=$a
      PREV=$a
    done
    FAIL_ID=""
    case " ${WORKER_FAIL_MODELS:-} " in *" $MODEL "*) FAIL_ID=$MODEL;; esac
    case " ${WORKER_FAIL_MODELS:-} " in *" claude/$MODEL "*) FAIL_ID="claude/$MODEL";; esac
    if [ -n "$FAIL_ID" ]; then
      echo "{\"ok\":false,\"error\":{\"code\":\"model_unavailable\",\"message\":\"clear start error for $FAIL_ID\"}}"
      echo "error: model_unavailable: clear start error for $FAIL_ID" >&2
      exit 1
    fi
    UNKNOWN_ID=""
    case " ${WORKER_UNKNOWN_MODELS:-} " in *" $MODEL "*) UNKNOWN_ID=$MODEL;; esac
    case " ${WORKER_UNKNOWN_MODELS:-} " in *" claude/$MODEL "*) UNKNOWN_ID="claude/$MODEL";; esac
    if [ -n "$UNKNOWN_ID" ]; then echo '{"ok":false,"error":{"message":"timed out waiting for worker"}}'; exit 0; fi
    OUTCOME_UNKNOWN_ID=""
    case " ${WORKER_OUTCOME_UNKNOWN_MODELS:-} " in *" $MODEL "*) OUTCOME_UNKNOWN_ID=$MODEL;; esac
    case " ${WORKER_OUTCOME_UNKNOWN_MODELS:-} " in *" claude/$MODEL "*) OUTCOME_UNKNOWN_ID="claude/$MODEL";; esac
    if [ -n "$OUTCOME_UNKNOWN_ID" ]; then
      echo '{"ok":false,"error":{"code":"outcome_unknown","message":"worker start outcome unknown"}}'
      echo 'error: outcome_unknown: worker start outcome unknown' >&2
      exit 1
    fi
    EMPTY_EXIT_ID=""
    case " ${WORKER_EMPTY_EXIT_MODELS:-} " in *" $MODEL "*) EMPTY_EXIT_ID=$MODEL;; esac
    case " ${WORKER_EMPTY_EXIT_MODELS:-} " in *" claude/$MODEL "*) EMPTY_EXIT_ID="claude/$MODEL";; esac
    if [ -n "$EMPTY_EXIT_ID" ]; then exit 137; fi
    NONJSON_ID=""
    case " ${WORKER_NONJSON_MODELS:-} " in *" $MODEL "*) NONJSON_ID=$MODEL;; esac
    case " ${WORKER_NONJSON_MODELS:-} " in *" claude/$MODEL "*) NONJSON_ID="claude/$MODEL";; esac
    if [ -n "$NONJSON_ID" ]; then echo 'not json at all'; echo 'error: internal: something went wrong' >&2; exit 1; fi
    LOST_ID=""
    case " ${WORKER_LOST_CONNECTION_MODELS:-} " in *" $MODEL "*) LOST_ID=$MODEL;; esac
    case " ${WORKER_LOST_CONNECTION_MODELS:-} " in *" claude/$MODEL "*) LOST_ID="claude/$MODEL";; esac
    if [ -n "$LOST_ID" ]; then
      echo '{"ok":false,"error":{"code":"runtime_unavailable","message":"Orca closed the connection before responding."}}'
      echo 'error: runtime_unavailable: Orca closed the connection before responding.' >&2
      exit 1
    fi
    INVALID_ARGUMENT_ID=""
    case " ${WORKER_INVALID_ARGUMENT_MODELS:-} " in *" $MODEL "*) INVALID_ARGUMENT_ID=$MODEL;; esac
    case " ${WORKER_INVALID_ARGUMENT_MODELS:-} " in *" claude/$MODEL "*) INVALID_ARGUMENT_ID="claude/$MODEL";; esac
    if [ -n "$INVALID_ARGUMENT_ID" ]; then
      echo '{"ok":false,"error":{"code":"invalid_argument","message":"Unknown model claude-sonnet-5-6"}}'
      echo 'error: invalid_argument: Unknown model claude-sonnet-5-6' >&2
      exit 1
    fi
    UNKNOWN_MESSAGE_ID=""
    case " ${WORKER_UNKNOWN_MESSAGE_MODELS:-} " in *" $MODEL "*) UNKNOWN_MESSAGE_ID=$MODEL;; esac
    case " ${WORKER_UNKNOWN_MESSAGE_MODELS:-} " in *" claude/$MODEL "*) UNKNOWN_MESSAGE_ID="claude/$MODEL";; esac
    if [ -n "$UNKNOWN_MESSAGE_ID" ]; then
      echo "{\"ok\":false,\"error\":{\"message\":\"unknown model: $UNKNOWN_MESSAGE_ID\"}}"
      echo "error: unknown_model: unknown model: $UNKNOWN_MESSAGE_ID" >&2
      exit 1
    fi
    UNKNOWN_AGENT_ID=""
    case " ${WORKER_UNKNOWN_AGENT_MODELS:-} " in *" $MODEL "*) UNKNOWN_AGENT_ID=$MODEL;; esac
    case " ${WORKER_UNKNOWN_AGENT_MODELS:-} " in *" claude/$MODEL "*) UNKNOWN_AGENT_ID="claude/$MODEL";; esac
    if [ -n "$UNKNOWN_AGENT_ID" ]; then
      echo '{"ok":false,"error":{"message":"Unknown agent: claude"}}'
      echo 'error: unknown_agent: Unknown agent: claude' >&2
      exit 1
    fi
    FAILED_RECEIPT_ID=""
    case " ${WORKER_FAILED_RECEIPT_MODELS:-} " in *" $MODEL "*) FAILED_RECEIPT_ID=$MODEL;; esac
    case " ${WORKER_FAILED_RECEIPT_MODELS:-} " in *" claude/$MODEL "*) FAILED_RECEIPT_ID="claude/$MODEL";; esac
    if [ -n "$FAILED_RECEIPT_ID" ]; then
      echo "{\"ok\":false,\"result\":{\"dispatchId\":\"disp-failed-1\",\"taskId\":\"task-1\",\"state\":\"failed\",\"failedStage\":\"launch\",\"lastError\":\"agent launch failed for $FAILED_RECEIPT_ID\",\"residualResources\":[\"terminal term-failed-1\"]}}"
      echo "error: start_failed: launch: agent launch failed for $FAILED_RECEIPT_ID" >&2
      exit 1
    fi
    FAILED_TIMEOUT_ID=""
    case " ${WORKER_FAILED_TIMEOUT_RECEIPT_MODELS:-} " in *" $MODEL "*) FAILED_TIMEOUT_ID=$MODEL;; esac
    case " ${WORKER_FAILED_TIMEOUT_RECEIPT_MODELS:-} " in *" claude/$MODEL "*) FAILED_TIMEOUT_ID="claude/$MODEL";; esac
    if [ -n "$FAILED_TIMEOUT_ID" ]; then
      echo '{"ok":false,"result":{"dispatchId":"disp-timeout-1","taskId":"task-1","state":"failed","failedStage":"ready","lastError":"timed out waiting for worker to become ready","recovery":"orca orchestration worker-show --dispatch disp-timeout-1 --json","residualResources":["terminal term-timeout-1"]}}'
      echo 'error: start_failed: ready: timed out waiting for worker to become ready' >&2
      exit 1
    fi
    OUTCOME_UNKNOWN_RECEIPT_ID=""
    case " ${WORKER_OUTCOME_UNKNOWN_RECEIPT_MODELS:-} " in *" $MODEL "*) OUTCOME_UNKNOWN_RECEIPT_ID=$MODEL;; esac
    case " ${WORKER_OUTCOME_UNKNOWN_RECEIPT_MODELS:-} " in *" claude/$MODEL "*) OUTCOME_UNKNOWN_RECEIPT_ID="claude/$MODEL";; esac
    if [ -n "$OUTCOME_UNKNOWN_RECEIPT_ID" ]; then
      echo '{"ok":false,"result":{"dispatchId":"disp-unknown-1","taskId":"task-1","state":"outcome_unknown","failedStage":"turn_start","lastError":"start outcome not observed","recovery":{"disposition":"outcome_unknown","queryCommand":"orca orchestration worker-show --dispatch disp-unknown-1 --json"},"residualResources":["terminal term-unknown-1"]}}'
      echo 'error: start_outcome_unknown: turn_start: start outcome not observed' >&2
      exit 1
    fi
    UNOBSERVED_ID=""
    case " ${WORKER_UNOBSERVED_TURN_MODELS:-} " in *" $MODEL "*) UNOBSERVED_ID=$MODEL;; esac
    case " ${WORKER_UNOBSERVED_TURN_MODELS:-} " in *" claude/$MODEL "*) UNOBSERVED_ID="claude/$MODEL";; esac
    if [ -n "$UNOBSERVED_ID" ]; then
      echo '{"ok":true,"result":{"dispatchId":"disp-unobserved-1","taskId":"task-1","state":"outcome_unknown","stage":"turn_start_unobserved","next":"Task typed in but the worker has not been seen starting; do not resend or abandon it."}}'
      echo 'error: turn_start_unobserved: task typed in; the worker may still be starting' >&2
      exit 0
    fi
    STARTING_ID=""
    case " ${WORKER_STARTING_MODELS:-} " in *" $MODEL "*) STARTING_ID=$MODEL;; esac
    case " ${WORKER_STARTING_MODELS:-} " in *" claude/$MODEL "*) STARTING_ID="claude/$MODEL";; esac
    if [ -n "$STARTING_ID" ]; then
      echo '{"ok":true,"result":{"dispatchId":"disp-starting-1","taskId":"task-1","state":"starting"}}'
      exit 0
    fi
    DISP_ID="${WORKER_DISPATCH_ID:-disp-run-1}"
    if [ -n "${WORKER_COST:-}" ]; then echo "{\"ok\":true,\"result\":{\"dispatchId\":\"$DISP_ID\",\"usage\":{\"cost\":$WORKER_COST}}}"
    else echo "{\"ok\":true,\"result\":{\"dispatchId\":\"$DISP_ID\"}}"; fi;;
  "orchestration worker-show")
    d=""; shift 2
    while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
    case " ${WORKER_SHOW_FAIL_IDS:-} " in *" $d "*) echo "simulated worker-show failure for $d" >&2; exit 1;; esac
    case " ${WORKER_SHOW_GONE_IDS:-} " in *" $d "*) echo '{"ok":false,"error":{"code":"dispatch_not_found","message":"dispatch not found"}}'; exit 1;; esac
    if [ "${WORKER_SHOW_STATE:-running}" = "settled" ]; then
      if [ -n "${WORKER_SHOW_WORKER_STATE:-}" ]; then
        printf '{"ok":true,"result":{"stage":"settled","agent":"claude","worker":{"state":"%s","stage":"settled"}}}\n' "$WORKER_SHOW_WORKER_STATE"
      else
        echo '{"ok":true,"result":{"stage":"settled","agent":"claude"}}'
      fi
    else echo '{"ok":true,"result":{"stage":"running","agent":"claude"}}'; fi;;
  "orchestration worker-list")
    [ "${STUB_WORKER_LIST_FAIL:-0}" = 1 ] && exit 1
    [ "${STUB_WORKER_LIST_EMPTY:-0}" = 1 ] && exit 0
    if [ "${STUB_WORKER_LIST_RAW+set}" = set ]; then printf '%s\n' "$STUB_WORKER_LIST_RAW"; exit 0; fi
    if [ -n "${STUB_WORKER_LIST:-}" ]; then printf '%s\n' "$STUB_WORKER_LIST"; exit 0; fi
    printf '{"ok":true,"result":{"workers":[],"scope":{"source":"all"},"nextCursor":null}}\n';;
esac
exit 0
EOF
chmod +x "$T/stub/"*
export STUB_LOG="$T/log/calls" DOCKER_CALL_LOG="$T/log/docker-calls"

# A real checkout with a local bare origin so init and worktree lookups need no network.
git init -q -b main "$T/co"
git -C "$T/co" -c user.email=factory@example.com -c user.name="Software Factory" commit -q --allow-empty -m init
git init -q --bare -b main "$T/origin.git"
git -C "$T/co" remote add origin "$T/origin.git"
git -C "$T/co" push -q origin main

env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/log/init" 2>&1; rc=$?
ok "install exits 0" "[ $rc = 0 ]"
jq '.enabled=true | .models |= with_entries(.value=["stub/a","stub/b"]) | .models["code-reviewer"]=["claude/claude-sonnet-5-6","claude/claude-opus-5-6"]' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
"$SFT/bin/claimctl.sh" claim ENG-1 || exit 1
mkdir -p "$HOME/orca/workspaces/test-app/eng-1-wt"
F="$SFT/state/claims/test-app/ENG-1/state.json"
LOCK="$SFT/state/locks/claim-test-app-ENG-1"

: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
WORKER_HOLD_DIR="$T/hold" "$SFT/bin/run.sh" ENG-1 dev stub/model > "$T/run1.out" 2>&1 &
p1=$!
i=0
until [ -f "$T/hold/started" ] || [ "$i" -ge 100 ]; do sleep 0.1; i=$((i+1)); done
rc2=0
WORKER_HOLD_DIR="$T/hold" "$SFT/bin/run.sh" ENG-1 dev stub/model > "$T/run2.out" 2>&1 || rc2=$?
touch "$T/hold/release"
rc1=0; wait "$p1" || rc1=$?
ok "the first concurrent run.sh succeeds" "[ $rc1 = 0 ]"
ok "the second concurrent run.sh exits 5 without starting a worker" "[ $rc2 = 5 ] && grep -q 'claim busy' '$T/run2.out'"
ok "two concurrent run.sh calls make exactly one worker-start" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ]"
ok "the stage worker start records one dispatch on the claim" "jq -e '.dispatchId==\"disp-run-1\"' '$F' >/dev/null"
ok "the concurrent attempts log one worker start" "[ \$(grep -c 'worker started' '$SFT/logs/factory.jsonl') = 1 ]"
ok "the worker start line has event, ticket, stage and model and no cost key" "jq -se 'map(select(.event==\"worker_start\")) | length==1 and (.[0] | .issue==\"ENG-1\" and .stage==\"dev\" and .model==\"stub/model\" and .dispatch==\"disp-run-1\" and (has(\"cost\")|not))' '$SFT/logs/factory.jsonl' >/dev/null"
ok "the per-ticket claim lock is released after the worker start" "[ ! -d '$LOCK' ]"

: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/claimctl.sh" lock ENG-1 || exit 1
rc=0; "$SFT/bin/run.sh" ENG-1 dev stub/model > "$T/run3.out" 2>&1 || rc=$?
ok "run.sh with the claim lock already held exits 5" "[ $rc = 5 ]"
ok "run.sh with the claim lock already held reports claim busy" "grep -q 'claim busy' '$T/run3.out'"
ok "run.sh with the claim lock already held starts no worker" "! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
ok "run.sh leaves the held claim lock in place" "[ -d '$LOCK' ]"
ok "run.sh with the claim lock already held keeps the claim state" "jq -e '.stage==\"dev\" and .dispatchId==\"disp-run-1\"' '$F' >/dev/null"
"$SFT/bin/claimctl.sh" unlock ENG-1

echo "--- handover: run.sh verifies the held claim lock owner and releases it"
"$SFT/bin/claimctl.sh" lock ENG-1 || exit 1
LOCK_OWNER=$(jq -r .owner "$LOCK/owner.json")
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; RUN_SH_LOCK_OWNER="not-the-owner" "$SFT/bin/run.sh" ENG-1 dev stub/model > "$T/run-handover-wrong.out" 2>&1 || rc=$?
ok "run.sh with a mismatched handed-over owner exits 5" "[ $rc = 5 ] && grep -q 'claim busy' '$T/run-handover-wrong.out'"
ok "run.sh with a mismatched handed-over owner starts no worker and leaves the lock" "! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && [ -d '$LOCK' ] && [ \"\$(jq -r .owner '$LOCK/owner.json')\" = \"$LOCK_OWNER\" ]"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; RUN_SH_LOCK_OWNER="$LOCK_OWNER" "$SFT/bin/run.sh" ENG-1 dev stub/model > "$T/run-handover-ok.out" 2>&1 || rc=$?
ok "run.sh with a matching handed-over owner starts one worker and releases the lock" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && [ ! -d '$LOCK' ]"
"$SFT/bin/claimctl.sh" lock ENG-1 || exit 1
LOCK_OWNER=$(jq -r .owner "$LOCK/owner.json")
mv "$HOME/orca/workspaces/test-app/eng-1-wt" "$T/eng-1-wt.away"
rc=0; RUN_SH_LOCK_OWNER="$LOCK_OWNER" "$SFT/bin/run.sh" ENG-1 dev stub/model > "$T/run-handover-fail.out" 2>&1 || rc=$?
mv "$T/eng-1-wt.away" "$HOME/orca/workspaces/test-app/eng-1-wt"
ok "a handed-over run.sh releases the lock on a failure exit path" "[ $rc = 1 ] && [ ! -d '$LOCK' ]"

# worker-start returns at once ("ready"), so the claim lock is released before the worker's task finishes:
# prove the lock is not held for the whole worker lifetime. The stub worker-start returns a dispatch id
# immediately and simulates the still-running worker with a background marker gated on a release file.
"$SFT/bin/claimctl.sh" claim ENG-2 || exit 1
mkdir -p "$HOME/orca/workspaces/test-app/eng-2-wt"
LOCK2="$SFT/state/locks/claim-test-app-ENG-2"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
mkdir -p "$T/async"
rc=0; WORKER_ASYNC="$T/async" "$SFT/bin/run.sh" ENG-2 dev stub/model > "$T/run4.out" 2>&1 || rc=$?
ok "worker-start returns at once: run.sh exits 0" "[ $rc = 0 ]"
ok "worker-start returns at once: releases the claim lock immediately" "[ ! -d '$LOCK2' ]"
ok "worker-start returns at once: records the dispatch on the claim" "jq -e '.dispatchId==\"disp-run-1\"' '$SFT/state/claims/test-app/ENG-2/state.json' >/dev/null"
ok "worker-start returns at once: the worker is still running after run.sh returned" "[ -f '$T/async/worker-started' ] && [ ! -f '$T/async/worker-done' ]"
touch "$T/async/release-worker"
i=0; while [ ! -f "$T/async/worker-done" ] && [ "$i" -lt 40 ]; do sleep 0.05; i=$((i+1)); done
ok "worker-start returns at once: the worker finishes on its own afterwards" "[ -f '$T/async/worker-done' ]"

# A provider-reported cost lands in the worker_start line.
"$SFT/bin/claimctl.sh" claim ENG-3 || exit 1
mkdir -p "$HOME/orca/workspaces/test-app/eng-3-wt"
: > "$SFT/logs/factory.jsonl"
WORKER_COST=0.42 "$SFT/bin/run.sh" ENG-3 dev stub/model > "$T/run5.out" 2>&1
ok "a reported cost is recorded on the worker_start line" "jq -se 'map(select(.event==\"worker_start\")) | length==1 and .[0].cost==0.42 and .[0].issue==\"ENG-3\"' '$SFT/logs/factory.jsonl' >/dev/null"

# DEV-550: a hung or unusable docker adds one skip-docker line to the qa and fix specs only.
SKIP_LINE="Docker is not usable on this machine right now (the daemon is missing, stopped or hung), so do not run any docker command: it can hang and burn the whole stage. Use the local shellcheck and actionlint binaries instead, and note the docker-based checks as not run in your report."
hung_docker() {
  cat > "$T/stub/docker" <<'EOF'
#!/bin/bash
echo "docker $*" >> "${DOCKER_CALL_LOG:-/dev/null}"
sleep 120
EOF
  chmod +x "$T/stub/docker"
}
usable_docker() {
  cat > "$T/stub/docker" <<'EOF'
#!/bin/bash
echo "docker $*" >> "${DOCKER_CALL_LOG:-/dev/null}"
echo "Server Version: stub"
exit 0
EOF
  chmod +x "$T/stub/docker"
}

echo "--- DEV-550: qa with a hung docker gets the skip-docker line"
hung_docker
"$SFT/bin/claimctl.sh" claim ENG-4 || exit 1
mkdir -p "$HOME/orca/workspaces/test-app/eng-4-wt"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"; : > "$DOCKER_CALL_LOG"
rc=0; FACTORY_DOCKER_TIMEOUT=1 "$SFT/bin/run.sh" ENG-4 qa stub/model > "$T/run6.out" 2>&1 || rc=$?
S="$SFT/tmp/ENG-4-qa.md"
ok "qa hung: run.sh exits 0" "[ $rc = 0 ]"
ok "qa hung: the spec ends with the skip-docker line" "tail -n 1 '$S' | grep -qxF '$SKIP_LINE'"
ok "qa hung: the skip-docker line appears exactly once" "[ \$(grep -cxF '$SKIP_LINE' '$S') = 1 ]"
ok "qa hung: the line names the local shellcheck and actionlint binaries and not run" "grep -q 'local shellcheck and actionlint binaries' '$S' && grep -q 'not run' '$S'"
ok "qa hung: logs/factory.jsonl has the docker not usable line" "jq -se 'map(select(.issue==\"ENG-4\" and .result==\"docker not usable, spec says skip docker\")) | length==1' '$SFT/logs/factory.jsonl' >/dev/null"

echo "--- DEV-550: fix with a hung docker gets the same line"
hung_docker
printf 'Extra instructions for the fix.\n' > "$T/fix-extra.md"
"$SFT/bin/claimctl.sh" claim ENG-5 || exit 1
mkdir -p "$HOME/orca/workspaces/test-app/eng-5-wt"
: > "$SFT/logs/factory.jsonl"; : > "$DOCKER_CALL_LOG"
rc=0; FACTORY_DOCKER_TIMEOUT=1 "$SFT/bin/run.sh" ENG-5 fix stub/model "$T/fix-extra.md" > "$T/run7.out" 2>&1 || rc=$?
S="$SFT/tmp/ENG-5-fix.md"
ok "fix hung: run.sh exits 0 and the spec ends with the skip-docker line" "[ $rc = 0 ] && tail -n 1 '$S' | grep -qxF '$SKIP_LINE'"

echo "--- DEV-550: qa with a usable docker gets no skip-docker line"
usable_docker
"$SFT/bin/claimctl.sh" claim ENG-6 || exit 1
mkdir -p "$HOME/orca/workspaces/test-app/eng-6-wt"
: > "$SFT/logs/factory.jsonl"; : > "$DOCKER_CALL_LOG"
rc=0; "$SFT/bin/run.sh" ENG-6 qa stub/model > "$T/run8.out" 2>&1 || rc=$?
S="$SFT/tmp/ENG-6-qa.md"
ok "qa usable: run.sh exits 0 and the spec has no skip-docker line" "[ $rc = 0 ] && ! grep -qF 'Docker is not usable' '$S'"

echo "--- DEV-550: dev with a hung docker gets no skip-docker line"
hung_docker
"$SFT/bin/claimctl.sh" claim ENG-7 || exit 1
mkdir -p "$HOME/orca/workspaces/test-app/eng-7-wt"
: > "$SFT/logs/factory.jsonl"; : > "$DOCKER_CALL_LOG"
rc=0; FACTORY_DOCKER_TIMEOUT=1 "$SFT/bin/run.sh" ENG-7 dev stub/model > "$T/run9.out" 2>&1 || rc=$?
S="$SFT/tmp/ENG-7-dev.md"
ok "dev hung: run.sh exits 0 and the spec has no skip-docker line" "[ $rc = 0 ] && ! grep -qF 'Docker is not usable' '$S'"
ok "dev hung: run.sh did not probe docker at all" "[ ! -s '$DOCKER_CALL_LOG' ]"

echo "--- DEV-845: run.sh passes the extra file to the dev stage spec"
"$SFT/bin/claimctl.sh" claim ENG-850 || exit 1
mkdir -p "$HOME/orca/workspaces/test-app/eng-850-wt"
printf 'ENG850_FINDINGS: the retry test fails after a timeout.\n' > "$T/eng850-findings.md"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; "$SFT/bin/run.sh" ENG-850 dev stub/model "$T/eng850-findings.md" > "$T/run850.out" 2>&1 || rc=$?
ok "run.sh dev with findings file: exit 0" "[ $rc = 0 ]"
ok "run.sh dev with findings file: starts one worker" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ]"
ok "run.sh dev with findings file: the spec carries the findings" "grep -q 'ENG850_FINDINGS: the retry test fails after a timeout.' '$SFT/tmp/ENG-850-dev.md'"

echo "--- DEV-845: a missing extra file makes run.sh refuse the dev start and release the lock"
"$SFT/bin/claimctl.sh" claim ENG-851 || exit 1
mkdir -p "$HOME/orca/workspaces/test-app/eng-851-wt"
F851="$SFT/state/claims/test-app/ENG-851/state.json"
LOCK851="$SFT/state/locks/claim-test-app-ENG-851"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; "$SFT/bin/run.sh" ENG-851 dev stub/model "$T/eng851-missing.md" > "$T/run851.out" 2>&1 || rc=$?
ok "run.sh dev with missing findings file: exit 1" "[ $rc = 1 ]"
ok "run.sh dev with missing findings file: the error is in the output" "grep -qF -- 'extra file for stage dev of ENG-851 is missing, unreadable or empty: $T/eng851-missing.md' '$T/run851.out'"
ok "run.sh dev with missing findings file: starts no worker" "! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
ok "run.sh dev with missing findings file: records no startInProgress on the claim" "jq -e '(.startInProgress // null)==null' '$F851' >/dev/null"
ok "run.sh dev with missing findings file: releases the claim lock" "[ ! -d '$LOCK851' ]"

echo "--- DEV-550: qa with a hung docker still starts one worker and records the dispatch"
hung_docker
"$SFT/bin/claimctl.sh" claim ENG-8 || exit 1
mkdir -p "$HOME/orca/workspaces/test-app/eng-8-wt"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"; : > "$DOCKER_CALL_LOG"
rc=0; FACTORY_DOCKER_TIMEOUT=1 "$SFT/bin/run.sh" ENG-8 qa stub/model > "$T/run10.out" 2>&1 || rc=$?
ok "qa hung: still starts exactly one worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ]"
ok "qa hung: still records the dispatch on the claim" "jq -e '.dispatchId==\"disp-run-1\"' '$SFT/state/claims/test-app/ENG-8/state.json' >/dev/null"

echo "--- DEV-550: a missing docker-ok helper does not read as an unusable docker"
mv "$SFT/bin/docker-ok.sh" "$T/docker-ok.sh.keep"
"$SFT/bin/claimctl.sh" claim ENG-9 || exit 1
mkdir -p "$HOME/orca/workspaces/test-app/eng-9-wt"
: > "$SFT/logs/factory.jsonl"
rc=0; "$SFT/bin/run.sh" ENG-9 qa stub/model > "$T/run11.out" 2>&1 || rc=$?
S="$SFT/tmp/ENG-9-qa.md"
ok "missing helper: run.sh exits 0 and adds no skip-docker line" "[ $rc = 0 ] && ! grep -qF 'Docker is not usable' '$S'"
ok "missing helper: logs the probe failure rather than docker not usable" "jq -se 'map(select(.issue==\"ENG-9\" and (.result | test(\"docker-ok probe failed\")) and (.result | test(\"docker not usable\") | not))) | length==1' '$SFT/logs/factory.jsonl' >/dev/null"
mv "$T/docker-ok.sh.keep" "$SFT/bin/docker-ok.sh"

echo "--- DEV-550: a broken docker-ok helper (exit 2, no status) does not read as an unusable docker"
printf '#!/bin/bash\nexit 2\n' > "$SFT/bin/docker-ok.sh"
"$SFT/bin/claimctl.sh" claim ENG-10 || exit 1
mkdir -p "$HOME/orca/workspaces/test-app/eng-10-wt"
: > "$SFT/logs/factory.jsonl"
rc=0; "$SFT/bin/run.sh" ENG-10 qa stub/model > "$T/run12.out" 2>&1 || rc=$?
S="$SFT/tmp/ENG-10-qa.md"
ok "broken helper: run.sh exits 0 and adds no skip-docker line" "[ $rc = 0 ] && ! grep -qF 'Docker is not usable' '$S'"
ok "broken helper: logs the probe failure rather than docker not usable" "jq -se 'map(select(.issue==\"ENG-10\" and (.result | test(\"docker-ok probe failed\")) and (.result | test(\"docker not usable\") | not))) | length==1' '$SFT/logs/factory.jsonl' >/dev/null"

echo "--- DEV-582: claude/ model starts in Claude Code and model fallback"
new_claim() { # KEY
  "$SFT/bin/claimctl.sh" claim "$1" || exit 1
  mkdir -p "$HOME/orca/workspaces/test-app/$(echo "$1" | tr A-Z a-z)-wt"
}

# 1. claude/<model> starts in Claude Code with the prefix stripped.
new_claim ENG-101
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; "$SFT/bin/run.sh" ENG-101 review claude/claude-sonnet-5-6 > "$T/run101.out" 2>&1 || rc=$?
ok "claude start: run.sh exits 0" "[ $rc = 0 ]"
ok "claude start: exactly one worker-start" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ]"
ok "claude start: sends --agent claude --model claude-sonnet-5-6" "grep -q '^orca orchestration worker-start .* --agent claude --model claude-sonnet-5-6 ' '$STUB_LOG'"
ok "claude start: never sends --agent opencode" "! grep -q '^orca orchestration worker-start .*--agent opencode' '$STUB_LOG'"
ok "claude start: never sends the claude/ prefix as the model" "! grep -q -- '--model claude/claude-sonnet-5-6' '$STUB_LOG'"
ok "claude start: records the dispatch on the claim" "jq -e '.dispatchId==\"disp-run-1\" and .stage==\"review\"' '$SFT/state/claims/test-app/ENG-101/state.json' >/dev/null"

# 2. Regression: an OpenCode id still starts through OpenCode.
new_claim ENG-102
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; "$SFT/bin/run.sh" ENG-102 dev stub/a > "$T/run102.out" 2>&1 || rc=$?
ok "opencode start: run.sh exits 0" "[ $rc = 0 ]"
ok "opencode start: sends --agent opencode --model stub/a" "grep -q '^orca orchestration worker-start .* --agent opencode --model stub/a ' '$STUB_LOG'"
ok "opencode start: never sends --agent claude" "! grep -q -- '--agent claude' '$STUB_LOG'"

echo "--- DEV-816: only script starts pass --from, native chat starts keep the default caller"
new_claim ENG-180
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; env -u FACTORY_SCRIPT_START ORCA_TERMINAL_HANDLE=term_chat "$SFT/bin/run.sh" ENG-180 dev stub/a > "$T/run180.out" 2>&1 || rc=$?
ok "chat start: run.sh exits 0 and sends no --from" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && ! grep -q -- '--from' '$STUB_LOG'"
new_claim ENG-181
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; env FACTORY_SCRIPT_START=1 ORCA_TERMINAL_HANDLE=term_runner "$SFT/bin/run.sh" ENG-181 dev stub/a > "$T/run181.out" 2>&1 || rc=$?
ok "script start: run.sh exits 0 and passes --from the script runner handle" "[ $rc = 0 ] && grep -q '^orca orchestration worker-start .* --from term_runner ' '$STUB_LOG'"

# 3. First model fails with a clear error; the second policy entry is used.
new_claim ENG-103
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_FAIL_MODELS="claude/claude-sonnet-5-6" "$SFT/bin/run.sh" ENG-103 review claude/claude-sonnet-5-6 > "$T/run103.out" 2>&1 || rc=$?
ok "fallback: run.sh exits 0 after the first model fails" "[ $rc = 0 ]"
ok "fallback: makes exactly two worker-start calls" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 2 ]"
ok "fallback: the second call uses --model claude-opus-5-6" "grep '^orca orchestration worker-start ' '$STUB_LOG' | sed -n 2p | grep -q -- '--agent claude --model claude-opus-5-6 '"
ok "fallback: records the dispatch on the claim" "jq -e '.dispatchId==\"disp-run-1\"' '$SFT/state/claims/test-app/ENG-103/state.json' >/dev/null"
ok "fallback: logs the failed model and its reason once" "jq -se 'map(select(.issue==\"ENG-103\" and (.result | contains(\"model claude/claude-sonnet-5-6 failed to start: clear start error for claude/claude-sonnet-5-6\")))) | length==1' '$SFT/logs/factory.jsonl' >/dev/null"
ok "fallback: logs the started second model" "jq -se 'map(select(.issue==\"ENG-103\" and (.result | contains(\"worker started claude/claude-opus-5-6 dispatch disp-run-1\")))) | length==1 and (.[0].model==\"claude/claude-opus-5-6\")' '$SFT/logs/factory.jsonl' >/dev/null"
ok "fallback: prints the clear error message as a diagnostic" "grep -q 'clear start error for claude/claude-sonnet-5-6' '$T/run103.out'"
ok "fallback: stderr error line does not turn the clear error into unknown" "! grep -q 'result unknown' '$SFT/logs/factory.jsonl'"

# 4. An explicit model that is not the list's first entry is tried once.
new_claim ENG-104
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_FAIL_MODELS="claude/claude-opus-5-6" "$SFT/bin/run.sh" ENG-104 review claude/claude-opus-5-6 > "$T/run104.out" 2>&1 || rc=$?
ok "explicit model: exits 1 after one clear failure" "[ $rc = 1 ]"
ok "explicit model: makes exactly one worker-start and never tries the first entry" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && ! grep -q 'claude-sonnet-5-6' '$STUB_LOG'"
ok "explicit model: logs the failed model and worker start FAILED" "jq -se 'map(select(.issue==\"ENG-104\" and (.result | contains(\"model claude/claude-opus-5-6 failed to start: clear start error for claude/claude-opus-5-6\")))) | length==1' '$SFT/logs/factory.jsonl' >/dev/null && grep -q '\"issue\":\"ENG-104\".*\"result\":\"worker start FAILED\"' '$SFT/logs/factory.jsonl'"
ok "explicit model: records no dispatch on the claim" "jq -e 'has(\"dispatchId\")|not' '$SFT/state/claims/test-app/ENG-104/state.json' >/dev/null"

# 5. An unknown or timed out start logs it and starts no other model.
new_claim ENG-105
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_UNKNOWN_MODELS="claude/claude-sonnet-5-6" "$SFT/bin/run.sh" ENG-105 review claude/claude-sonnet-5-6 > "$T/run105.out" 2>&1 || rc=$?
ok "unknown start: exits 7" "[ $rc = 7 ]"
ok "unknown start: makes exactly one worker-start and starts no second model" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && ! grep -q 'claude-opus-5-6' '$STUB_LOG'"
ok "unknown start: logs that the result is unknown and starts no other model" "jq -se 'map(select(.issue==\"ENG-105\" and (.result | contains(\"worker start result unknown for model claude/claude-sonnet-5-6: timed out waiting for worker; starting no other model\")))) | length==1' '$SFT/logs/factory.jsonl' >/dev/null"
ok "unknown start: records no dispatch on the claim" "jq -e 'has(\"dispatchId\")|not' '$SFT/state/claims/test-app/ENG-105/state.json' >/dev/null"

# 5b. A nonzero exit with empty output (rc 137) is unknown and starts no other model.
new_claim ENG-110
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_EMPTY_EXIT_MODELS="claude/claude-sonnet-5-6" "$SFT/bin/run.sh" ENG-110 review claude/claude-sonnet-5-6 > "$T/run110.out" 2>&1 || rc=$?
ok "empty exit 137: exits 7" "[ $rc = 7 ]"
ok "empty exit 137: makes exactly one worker-start and starts no second model" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && ! grep -q 'claude-opus-5-6' '$STUB_LOG'"
ok "empty exit 137: logs unknown and starts no other model" "jq -se 'map(select(.issue==\"ENG-110\" and (.result | contains(\"worker start result unknown for model claude/claude-sonnet-5-6\")) and (.result | contains(\"starting no other model\")))) | length==1' '$SFT/logs/factory.jsonl' >/dev/null"
ok "empty exit 137: records no dispatch on the claim" "jq -e 'has(\"dispatchId\")|not' '$SFT/state/claims/test-app/ENG-110/state.json' >/dev/null"

# 5c. A lost connection (runtime_unavailable) is unknown and starts no other model.
new_claim ENG-111
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_LOST_CONNECTION_MODELS="claude/claude-sonnet-5-6" "$SFT/bin/run.sh" ENG-111 review claude/claude-sonnet-5-6 > "$T/run111.out" 2>&1 || rc=$?
ok "lost connection: exits 7" "[ $rc = 7 ]"
ok "lost connection: makes exactly one worker-start and starts no second model" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && ! grep -q 'claude-opus-5-6' '$STUB_LOG'"
ok "lost connection: logs unknown with the lost-connection reason and starts no other model" "jq -se 'map(select(.issue==\"ENG-111\" and (.result | contains(\"worker start result unknown for model claude/claude-sonnet-5-6: Orca closed the connection before responding.; starting no other model\")))) | length==1' '$SFT/logs/factory.jsonl' >/dev/null"
ok "lost connection: records no dispatch on the claim" "jq -e 'has(\"dispatchId\")|not' '$SFT/state/claims/test-app/ENG-111/state.json' >/dev/null"

# 5d. A clear invalid_argument error whose message says "Unknown model" still falls back.
new_claim ENG-112
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_INVALID_ARGUMENT_MODELS="claude/claude-sonnet-5-6" "$SFT/bin/run.sh" ENG-112 review claude/claude-sonnet-5-6 > "$T/run112.out" 2>&1 || rc=$?
ok "unknown word: exits 0 after falling back to the second model" "[ $rc = 0 ]"
ok "unknown word: makes exactly two worker-start calls" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 2 ]"
ok "unknown word: the second call uses --agent claude --model claude-opus-5-6" "grep '^orca orchestration worker-start ' '$STUB_LOG' | sed -n 2p | grep -q -- '--agent claude --model claude-opus-5-6 '"
ok "unknown word: records the second model's dispatch on the claim" "jq -e '.dispatchId==\"disp-run-1\"' '$SFT/state/claims/test-app/ENG-112/state.json' >/dev/null"
ok "unknown word: logs the invalid_argument clear error and the started second model" "jq -se 'map(select(.issue==\"ENG-112\" and (.result | contains(\"model claude/claude-sonnet-5-6 failed to start: Unknown model claude-sonnet-5-6\")))) | length==1' '$SFT/logs/factory.jsonl' >/dev/null && jq -se 'map(select(.issue==\"ENG-112\" and (.result | contains(\"worker started claude/claude-opus-5-6 dispatch disp-run-1\")))) | length==1 and (.[0].model==\"claude/claude-opus-5-6\")' '$SFT/logs/factory.jsonl' >/dev/null"

# 5e. A nonzero exit with non-JSON output is unknown and starts no other model.
new_claim ENG-113
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_NONJSON_MODELS="claude/claude-sonnet-5-6" "$SFT/bin/run.sh" ENG-113 review claude/claude-sonnet-5-6 > "$T/run113.out" 2>&1 || rc=$?
ok "non-JSON exit 1: exits 7" "[ $rc = 7 ]"
ok "non-JSON exit 1: makes exactly one worker-start and starts no second model" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && ! grep -q 'claude-opus-5-6' '$STUB_LOG'"
ok "non-JSON exit 1: logs unknown and starts no other model" "jq -se 'map(select(.issue==\"ENG-113\" and (.result | contains(\"worker start result unknown for model claude/claude-sonnet-5-6\")) and (.result | contains(\"starting no other model\")))) | length==1' '$SFT/logs/factory.jsonl' >/dev/null"
ok "non-JSON exit 1: records no dispatch on the claim" "jq -e 'has(\"dispatchId\")|not' '$SFT/state/claims/test-app/ENG-113/state.json' >/dev/null"

# 5f. outcome_unknown with a nonzero exit stays unknown and starts no other model.
new_claim ENG-114
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_OUTCOME_UNKNOWN_MODELS="claude/claude-sonnet-5-6" "$SFT/bin/run.sh" ENG-114 review claude/claude-sonnet-5-6 > "$T/run114.out" 2>&1 || rc=$?
ok "outcome_unknown: exits 7" "[ $rc = 7 ]"
ok "outcome_unknown: makes exactly one worker-start and starts no second model" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && ! grep -q 'claude-opus-5-6' '$STUB_LOG'"
ok "outcome_unknown: logs unknown and starts no other model" "jq -se 'map(select(.issue==\"ENG-114\" and (.result | contains(\"worker start result unknown for model claude/claude-sonnet-5-6\")) and (.result | contains(\"starting no other model\")))) | length==1' '$SFT/logs/factory.jsonl' >/dev/null"
ok "outcome_unknown: records no dispatch on the claim" "jq -e 'has(\"dispatchId\")|not' '$SFT/state/claims/test-app/ENG-114/state.json' >/dev/null"

# 5g. start_failure_kind parses stdout JSON only and classifies nonzero exits by response.
classify() { # JSON RC
  ( cd "$SFT/bin" && bash -c '. ./lib.sh; start_failure_kind "$1" "$2"' _ "$1" "$2" )
}
k=$(classify '{"ok":false,"error":{"code":"invalid_argument","message":"Unknown model x"}}' 1)
ok "classify: stdout-only JSON ok:false with exit 1 is a clear error" "[ \"$k\" = error ]"
k=$(classify '{"ok":false,"error":{"code":"invalid_argument","message":"Unknown model x"}}' 137)
ok "classify: signal exit with stdout JSON is unknown" "[ \"$k\" = unknown ]"
k=$(classify 'not json' 1)
ok "classify: non-JSON with exit 1 is unknown" "[ \"$k\" = unknown ]"
k=$(classify '' 1)
ok "classify: empty output with exit 1 is unknown" "[ \"$k\" = unknown ]"
k=$(classify '{"ok":false,"error":{"code":"runtime_unavailable","message":"connection closed"}}' 1)
ok "classify: runtime_unavailable with exit 1 is unknown" "[ \"$k\" = unknown ]"
k=$(classify '{"ok":false,"error":{"code":"outcome_unknown","message":"worker start outcome unknown"}}' 1)
ok "classify: outcome_unknown with exit 1 is unknown" "[ \"$k\" = unknown ]"
k=$(classify '{"ok":false,"error":{"message":"timed out waiting for worker"}}' 1)
ok "classify: timeout message with exit 1 is unknown" "[ \"$k\" = unknown ]"
k=$(classify '' 137)
ok "classify: empty output with signal exit 137 is unknown" "[ \"$k\" = unknown ]"
k=$(classify '{"ok":false,"error":{"message":"unknown model: claude-sonnet-5-6"}}' 1)
ok "classify: explicit unknown model error message is a clear error" "[ \"$k\" = error ]"
k=$(classify '{"ok":false,"error":{"message":"Unknown agent: claude"}}' 1)
ok "classify: explicit Unknown agent error message is a clear error" "[ \"$k\" = error ]"
k=$(classify '{"ok":false,"result":{"dispatchId":"disp-failed-1","state":"failed","failedStage":"launch","lastError":"agent launch failed"}}' 1)
ok "classify: real failed receipt with a dispatch id is a clear error" "[ \"$k\" = error ]"
k=$(classify '{"ok":false,"result":{"dispatchId":"disp-failed-1","state":"failed","failedStage":"ready","lastError":"timed out waiting for worker"}}' 1)
ok "classify: failed receipt whose lastError timed out is unknown" "[ \"$k\" = unknown ]"
k=$(classify '{"ok":false,"result":{"dispatchId":"disp-unknown-1","state":"outcome_unknown","lastError":"not observed"}}' 1)
ok "classify: outcome_unknown receipt is unknown" "[ \"$k\" = unknown ]"
k=$(classify '{"ok":true,"result":{"dispatchId":"disp-unknown-1","state":"outcome_unknown","stage":"turn_start_unobserved"}}' 0)
ok "classify: unobserved turn outcome_unknown with exit 0 is still unknown" "[ \"$k\" = unknown ]"
k=$(classify '{"ok":false,"result":{"dispatchId":"disp-failed-1","state":"failed","lastError":"agent launch failed"}}' 137)
ok "classify: signal exit with a failed receipt is unknown" "[ \"$k\" = unknown ]"
kind() { # JSON RC
  ( cd "$SFT/bin" && bash -c '. ./lib.sh; worker_start_kind "$1" "$2"' _ "$1" "$2" )
}
k=$(kind '{"ok":true,"result":{"dispatchId":"disp-run-1"}}' 0)
ok "classify: ok:true with a dispatch id and no state is started" "[ \"$k\" = started ]"
k=$(kind '{"ok":true,"result":{"dispatchId":"disp-ready-1","state":"ready"}}' 0)
ok "classify: ready receipt is started" "[ \"$k\" = started ]"
k=$(kind '{"ok":true,"result":{"dispatchId":"disp-starting-1","state":"starting"}}' 0)
ok "classify: starting receipt is a live worker and is started" "[ \"$k\" = started ]"
k=$(kind '{"ok":false,"result":{"dispatchId":"disp-failed-1","state":"failed","lastError":"agent launch failed"}}' 1)
ok "classify: failed receipt is an error for worker_start_kind" "[ \"$k\" = error ]"

# 5h. A real failed receipt with a dispatch id falls back, does not record the dead dispatch and reports residual resources.
new_claim ENG-115
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_FAILED_RECEIPT_MODELS="claude/claude-sonnet-5-6" "$SFT/bin/run.sh" ENG-115 review claude/claude-sonnet-5-6 > "$T/run115.out" 2>&1 || rc=$?
ok "failed receipt: exits 0 after falling back to the second model" "[ $rc = 0 ]"
ok "failed receipt: makes exactly two worker-start calls" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 2 ]"
ok "failed receipt: the second call uses --agent claude --model claude-opus-5-6" "grep '^orca orchestration worker-start ' '$STUB_LOG' | sed -n 2p | grep -q -- '--agent claude --model claude-opus-5-6 '"
ok "failed receipt: records the live dispatch on the claim, never the failed receipt dispatch" "jq -e '.dispatchId==\"disp-run-1\" and .stage==\"review\"' '$SFT/state/claims/test-app/ENG-115/state.json' >/dev/null && ! grep -q 'disp-failed-1' '$SFT/logs/factory.jsonl'"
ok "failed receipt: logs lastError and residual resources as the reason once" "jq -se 'map(select(.issue==\"ENG-115\" and (.result | contains(\"model claude/claude-sonnet-5-6 failed to start: agent launch failed for claude/claude-sonnet-5-6; residual resources: terminal term-failed-1\")))) | length==1' '$SFT/logs/factory.jsonl' >/dev/null"
ok "failed receipt: logs the started second model" "jq -se 'map(select(.issue==\"ENG-115\" and (.result | contains(\"worker started claude/claude-opus-5-6 dispatch disp-run-1\")))) | length==1 and (.[0].model==\"claude/claude-opus-5-6\")' '$SFT/logs/factory.jsonl' >/dev/null"

# 5i. A failed receipt whose lastError timed out is unknown: no second model, dispatch recorded, recovery reported.
new_claim ENG-116
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_FAILED_TIMEOUT_RECEIPT_MODELS="claude/claude-sonnet-5-6" "$SFT/bin/run.sh" ENG-116 review claude/claude-sonnet-5-6 > "$T/run116.out" 2>&1 || rc=$?
ok "failed timeout receipt: exits 7 and starts no second model" "[ $rc = 7 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && ! grep -q 'claude-opus-5-6' '$STUB_LOG'"
ok "failed timeout receipt: records the possible live dispatch on the claim" "jq -e '.dispatchId==\"disp-timeout-1\" and .stage==\"review\"' '$SFT/state/claims/test-app/ENG-116/state.json' >/dev/null"
ok "failed timeout receipt: logs unknown, dispatch, recovery and residual resources" "jq -se 'map(select(.issue==\"ENG-116\" and (.result | contains(\"worker start result unknown for model claude/claude-sonnet-5-6: timed out waiting for worker to become ready\")) and (.result | contains(\"dispatch disp-timeout-1 recorded on the claim\")) and (.result | contains(\"recovery: orca orchestration worker-show --dispatch disp-timeout-1 --json\")) and (.result | contains(\"residual resources: terminal term-timeout-1\")) and (.result | contains(\"starting no other model\")))) | length==1' '$SFT/logs/factory.jsonl' >/dev/null"

# 5j. A real outcome_unknown receipt is unknown: no second model, dispatch recorded, recovery and residual resources reported.
new_claim ENG-117
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_OUTCOME_UNKNOWN_RECEIPT_MODELS="claude/claude-sonnet-5-6" "$SFT/bin/run.sh" ENG-117 review claude/claude-sonnet-5-6 > "$T/run117.out" 2>&1 || rc=$?
ok "outcome_unknown receipt: exits 7 and starts no second model" "[ $rc = 7 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && ! grep -q 'claude-opus-5-6' '$STUB_LOG'"
ok "outcome_unknown receipt: records the possible live dispatch on the claim" "jq -e '.dispatchId==\"disp-unknown-1\" and .stage==\"review\"' '$SFT/state/claims/test-app/ENG-117/state.json' >/dev/null"
ok "outcome_unknown receipt: logs unknown, dispatch, recovery and residual resources" "jq -se 'map(select(.issue==\"ENG-117\" and (.result | contains(\"worker start result unknown for model claude/claude-sonnet-5-6: start outcome not observed\")) and (.result | contains(\"dispatch disp-unknown-1 recorded on the claim\")) and (.result | contains(\"recovery:\")) and (.result | contains(\"disposition\")) and (.result | contains(\"residual resources: terminal term-unknown-1\")) and (.result | contains(\"starting no other model\")))) | length==1' '$SFT/logs/factory.jsonl' >/dev/null"
ok "outcome_unknown receipt: logs no worker_start event" "jq -se 'map(select(.issue==\"ENG-117\" and .event==\"worker_start\")) | length==0' '$SFT/logs/factory.jsonl' >/dev/null"

# 5k. An unobserved turn start returns ok:true exit 0 with state outcome_unknown: still unknown, no second model.
new_claim ENG-118
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_UNOBSERVED_TURN_MODELS="claude/claude-sonnet-5-6" "$SFT/bin/run.sh" ENG-118 review claude/claude-sonnet-5-6 > "$T/run118.out" 2>&1 || rc=$?
ok "unobserved turn: exits 7 and starts no second model" "[ $rc = 7 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && ! grep -q 'claude-opus-5-6' '$STUB_LOG'"
ok "unobserved turn: records the possible live dispatch on the claim" "jq -e '.dispatchId==\"disp-unobserved-1\" and .stage==\"review\"' '$SFT/state/claims/test-app/ENG-118/state.json' >/dev/null"
ok "unobserved turn: logs unknown, dispatch and next-step recovery guidance" "jq -se 'map(select(.issue==\"ENG-118\" and (.result | contains(\"worker start result unknown for model claude/claude-sonnet-5-6: outcome_unknown\")) and (.result | contains(\"dispatch disp-unobserved-1 recorded on the claim\")) and (.result | contains(\"recovery: Task typed in but the worker has not been seen starting\")) and (.result | contains(\"starting no other model\")))) | length==1' '$SFT/logs/factory.jsonl' >/dev/null"
ok "unobserved turn: logs no worker_start event" "jq -se 'map(select(.issue==\"ENG-118\" and .event==\"worker_start\")) | length==0' '$SFT/logs/factory.jsonl' >/dev/null"

# 5l. A starting receipt is a live worker: record it as started and do not try another model.
new_claim ENG-119
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_STARTING_MODELS="claude/claude-sonnet-5-6" "$SFT/bin/run.sh" ENG-119 review claude/claude-sonnet-5-6 > "$T/run119.out" 2>&1 || rc=$?
ok "starting receipt: exits 0 with one worker-start and no fallback" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && ! grep -q 'claude-opus-5-6' '$STUB_LOG'"
ok "starting receipt: records the dispatch and logs the worker as started" "jq -e '.dispatchId==\"disp-starting-1\" and .stage==\"review\"' '$SFT/state/claims/test-app/ENG-119/state.json' >/dev/null && jq -se 'map(select(.issue==\"ENG-119\" and (.result | contains(\"worker started claude/claude-sonnet-5-6 dispatch disp-starting-1\")))) | length==1' '$SFT/logs/factory.jsonl' >/dev/null"

# 5m. An explicit unknown model message (no error code) or Unknown agent is a clear error and falls back.
new_claim ENG-120
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_UNKNOWN_MESSAGE_MODELS="claude/claude-sonnet-5-6" "$SFT/bin/run.sh" ENG-120 review claude/claude-sonnet-5-6 > "$T/run120.out" 2>&1 || rc=$?
ok "unknown model message: exits 0 after falling back to the second model" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 2 ] && grep '^orca orchestration worker-start ' '$STUB_LOG' | sed -n 2p | grep -q -- '--agent claude --model claude-opus-5-6 '"
ok "unknown model message: logs the clear error reason and no unknown outcome" "jq -se 'map(select(.issue==\"ENG-120\" and (.result | contains(\"model claude/claude-sonnet-5-6 failed to start: unknown model: claude/claude-sonnet-5-6\")))) | length==1' '$SFT/logs/factory.jsonl' >/dev/null && ! grep -q 'result unknown' '$SFT/logs/factory.jsonl'"
new_claim ENG-121
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_UNKNOWN_AGENT_MODELS="claude/claude-sonnet-5-6" "$SFT/bin/run.sh" ENG-121 review claude/claude-sonnet-5-6 > "$T/run121.out" 2>&1 || rc=$?
ok "Unknown agent message: exits 0 after falling back to the second model" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 2 ]"
ok "Unknown agent message: logs the clear error reason and no unknown outcome" "jq -se 'map(select(.issue==\"ENG-121\" and (.result | contains(\"model claude/claude-sonnet-5-6 failed to start: Unknown agent: claude\")))) | length==1' '$SFT/logs/factory.jsonl' >/dev/null && ! grep -q 'result unknown' '$SFT/logs/factory.jsonl'"

# 6. Every candidate fails with a clear error.
new_claim ENG-106
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_FAIL_MODELS="claude/claude-sonnet-5-6 claude/claude-opus-5-6" "$SFT/bin/run.sh" ENG-106 review claude/claude-sonnet-5-6 > "$T/run106.out" 2>&1 || rc=$?
ok "all fail: exits 1 and makes two worker-start calls" "[ $rc = 1 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 2 ]"
ok "all fail: logs both failed models and one worker start FAILED" "jq -se 'map(select(.issue==\"ENG-106\" and (.result | contains(\"model claude/claude-sonnet-5-6 failed to start:\")))) | length==1' '$SFT/logs/factory.jsonl' >/dev/null && jq -se 'map(select(.issue==\"ENG-106\" and (.result | contains(\"model claude/claude-opus-5-6 failed to start:\")))) | length==1' '$SFT/logs/factory.jsonl' >/dev/null && jq -se 'map(select(.issue==\"ENG-106\" and .result==\"worker start FAILED\")) | length==1' '$SFT/logs/factory.jsonl' >/dev/null"
ok "all fail: records no dispatch on the claim" "jq -e 'has(\"dispatchId\")|not' '$SFT/state/claims/test-app/ENG-106/state.json' >/dev/null"

# 7. Worker logging for a claude/ start, with and without a reported cost.
new_claim ENG-107
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; "$SFT/bin/run.sh" ENG-107 review claude/claude-sonnet-5-6 > "$T/run107.out" 2>&1 || rc=$?
ok "claude logging: one worker_start line names the policy model with no cost key" "[ $rc = 0 ] && jq -se 'map(select(.event==\"worker_start\" and .issue==\"ENG-107\")) | length==1 and (.[0] | .model==\"claude/claude-sonnet-5-6\" and .dispatch==\"disp-run-1\" and (has(\"cost\")|not))' '$SFT/logs/factory.jsonl' >/dev/null"
new_claim ENG-108
: > "$SFT/logs/factory.jsonl"
rc=0; WORKER_COST=0.42 "$SFT/bin/run.sh" ENG-108 review claude/claude-sonnet-5-6 > "$T/run108.out" 2>&1 || rc=$?
ok "claude logging: a reported cost lands on the worker_start line" "[ $rc = 0 ] && jq -se 'map(select(.event==\"worker_start\" and .issue==\"ENG-108\")) | length==1 and (.[0] | .model==\"claude/claude-sonnet-5-6\" and .cost==0.42)' '$SFT/logs/factory.jsonl' >/dev/null"

# 8. Liveness helpers work for a claude worker reported by worker-show.
: > "$STUB_LOG"
rc=0; ( cd "$SFT/bin" && WORKER_SHOW_STATE=running bash -c '. ./lib.sh; worker_live disp-live-1' ) || rc=$?
ok "liveness: running claude worker is live" "[ $rc = 0 ]"
rc=0; ( cd "$SFT/bin" && WORKER_SHOW_STATE=running bash -c '. ./lib.sh; worker_settled disp-live-1' ) || rc=$?
ok "liveness: running claude worker is not settled" "[ $rc != 0 ]"
rc=0; ( cd "$SFT/bin" && WORKER_SHOW_STATE=settled bash -c '. ./lib.sh; worker_settled disp-live-1' ) || rc=$?
ok "liveness: settled claude worker is settled" "[ $rc = 0 ]"
rc=0; ( cd "$SFT/bin" && WORKER_SHOW_STATE=settled bash -c '. ./lib.sh; worker_live disp-live-1' ) || rc=$?
ok "liveness: settled claude worker is not live" "[ $rc != 0 ]"
ok "liveness: worker-show was queried" "grep -q '^orca orchestration worker-show --dispatch disp-live-1 --json' '$STUB_LOG'"

# 9. Prompt parity: claude/ and OpenCode review starts get the same read-only spec.
new_claim ENG-109
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc1=0; "$SFT/bin/run.sh" ENG-109 review claude/claude-sonnet-5-6 > "$T/run109a.out" 2>&1 || rc1=$?
cp "$SFT/tmp/ENG-109-review.md" "$T/review-claude.md"
rc2=0; "$SFT/bin/run.sh" ENG-109 review stub/opencode-reviewer > "$T/run109b.out" 2>&1 || rc2=$?
cp "$SFT/tmp/ENG-109-review.md" "$T/review-opencode.md"
ok "prompt parity: both review starts exit 0" "[ $rc1 = 0 ] && [ $rc2 = 0 ]"
ok "prompt parity: claude/ and OpenCode review specs are byte identical" "cmp -s '$T/review-claude.md' '$T/review-opencode.md'"
ok "prompt parity: the review spec carries the read-only instruction" "grep -q 'read only: change no files, no commits' '$T/review-claude.md'"
ok "prompt parity: one claude and one opencode worker-start were recorded" "grep -q '^orca orchestration worker-start .* --agent claude --model claude-sonnet-5-6 ' '$STUB_LOG' && grep -q '^orca orchestration worker-start .* --agent opencode --model stub/opencode-reviewer ' '$STUB_LOG'"

# 10. validate-policy accepts claude/<model> and rejects a model id with no provider prefix.
V="$D/setup/validate-policy.sh"
"$V" "$SFT/intake-policy.json" > "$T/log/val582" 2>&1; rc=$?
ok "validate-policy: accepts claude/<model> with no FAIL for the model lists" "[ $rc = 0 ] && ! grep -q '^FAIL  models' '$T/log/val582'"
ok "validate-policy: the model check names the claude/<model> form" "grep -q '^PASS  models: every entry is <provider>/<model-id>, and claude/<model>' '$T/log/val582'"
jq '.models["code-reviewer"]=["openrouter/acme/claude-sonnet-5-6"]' "$SFT/intake-policy.json" > "$T/slash-model-policy.json"
"$V" "$T/slash-model-policy.json" > "$T/log/val582slash" 2>&1; rc=$?
ok "validate-policy: accepts model ids with extra slashes after the provider" "[ $rc = 0 ] && ! grep -q '^FAIL  models' '$T/log/val582slash'"
jq '.models["code-reviewer"]=["openrouter/vendor/model@2026","opencode-go/model+v2"]' "$SFT/intake-policy.json" > "$T/at-plus-model-policy.json"
"$V" "$T/at-plus-model-policy.json" > "$T/log/val582at" 2>&1; rc=$?
ok "validate-policy: accepts model ids containing @ or +" "[ $rc = 0 ] && ! grep -q '^FAIL  models' '$T/log/val582at'"
jq '.models["code-reviewer"]=["no-provider-prefix"]' "$SFT/intake-policy.json" > "$T/bad-model-policy.json"
"$V" "$T/bad-model-policy.json" > "$T/log/val582bad" 2>&1; rc=$?
ok "validate-policy: rejects a model id with no provider prefix" "[ $rc = 1 ] && grep -q '^FAIL  models: every entry is <provider>/<model-id>, and claude/<model>' '$T/log/val582bad'"

# 11. DEV-241: a new review clears an earlier approval on success, and an unknown start clears it too.
new_claim ENG-230
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/claimctl.sh" set-stage ENG-230 review
"$SFT/bin/claimctl.sh" set-field ENG-230 reviewApproved true
"$SFT/bin/claimctl.sh" set-field ENG-230 reviewPostedHead aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
F230="$SFT/state/claims/test-app/ENG-230/state.json"
rc=0; "$SFT/bin/run.sh" ENG-230 review claude/claude-sonnet-5-6 > "$T/run230.out" 2>&1 || rc=$?
ok "DEV-241 successful review start: exits 0 and clears the earlier approval" "[ $rc = 0 ] && jq -e '.stage==\"review\" and .reviewApproved==false and .dispatchId==\"disp-run-1\"' '$F230' >/dev/null"

# A definite failure to start preserves the earlier approval because no new reviewer is running.
new_claim ENG-231
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/claimctl.sh" set-stage ENG-231 review
"$SFT/bin/claimctl.sh" set-field ENG-231 reviewApproved true
"$SFT/bin/claimctl.sh" set-field ENG-231 reviewPostedHead aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
F231="$SFT/state/claims/test-app/ENG-231/state.json"
rc=0; WORKER_FAIL_MODELS="claude/claude-opus-5-6" "$SFT/bin/run.sh" ENG-231 review claude/claude-opus-5-6 > "$T/run231.out" 2>&1 || rc=$?
ok "DEV-241 clear start failure: exits 1 and preserves the earlier approval" "[ $rc = 1 ] && jq -e '.stage==\"review\" and .reviewApproved==true and .reviewPostedHead==\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\" and (has(\"dispatchId\")|not)' '$F231' >/dev/null"

# An unknown start without a dispatch id may still have started a reviewer, so it clears the approval too.
new_claim ENG-232
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/claimctl.sh" set-stage ENG-232 review
"$SFT/bin/claimctl.sh" set-field ENG-232 reviewApproved true
"$SFT/bin/claimctl.sh" set-field ENG-232 reviewPostedHead aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
F232="$SFT/state/claims/test-app/ENG-232/state.json"
rc=0; WORKER_UNKNOWN_MODELS="claude/claude-sonnet-5-6" "$SFT/bin/run.sh" ENG-232 review claude/claude-sonnet-5-6 > "$T/run232.out" 2>&1 || rc=$?
ok "DEV-241 unknown start without dispatch: exits 7 and clears the earlier approval" "[ $rc = 7 ] && jq -e '.stage==\"review\" and .reviewApproved==false and (has(\"dispatchId\")|not)' '$F232' >/dev/null"

# An unknown start with a possible live dispatch clears the approval and records the dispatch.
new_claim ENG-233
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
"$SFT/bin/claimctl.sh" set-stage ENG-233 review
"$SFT/bin/claimctl.sh" set-field ENG-233 reviewApproved true
"$SFT/bin/claimctl.sh" set-field ENG-233 reviewPostedHead aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
F233="$SFT/state/claims/test-app/ENG-233/state.json"
rc=0; WORKER_OUTCOME_UNKNOWN_RECEIPT_MODELS="claude/claude-sonnet-5-6" "$SFT/bin/run.sh" ENG-233 review claude/claude-sonnet-5-6 > "$T/run233.out" 2>&1 || rc=$?
ok "DEV-241 unknown start with dispatch: exits 7, records the dispatch and clears the earlier approval" "[ $rc = 7 ] && jq -e '.stage==\"review\" and .reviewApproved==false and .dispatchId==\"disp-unknown-1\"' '$F233' >/dev/null"

echo "--- DEV-658: the startInProgress mark is written before worker-start and cleared on known results"
new_claim ENG-300
F300="$SFT/state/claims/test-app/ENG-300/state.json"
WT300="$HOME/orca/workspaces/test-app/eng-300-wt"
: > "$T/mark300.log"; : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; MARK_LOG="$T/mark300.log" MARK_STATE="$F300" "$SFT/bin/run.sh" ENG-300 dev stub/a > "$T/run300.out" 2>&1 || rc=$?
ok "clean start: exits 0 and worker-start saw the mark before starting" "[ $rc = 0 ] && [ \$(wc -l < '$T/mark300.log' | tr -d ' ') = 1 ] && jq -e --arg w '$WT300' '.stage==\"dev\" and .worktree==\$w and (.at|type)==\"string\" and (.by|test(\"^run-ENG-300-[0-9]+$\"))' '$T/mark300.log' >/dev/null"
ok "clean start: the mark is cleared and the dispatch is recorded" "jq -e '(.startInProgress // null)==null and .dispatchId==\"disp-run-1\"' '$F300' >/dev/null"

new_claim ENG-301
F301="$SFT/state/claims/test-app/ENG-301/state.json"
: > "$T/mark301.log"; : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; MARK_LOG="$T/mark301.log" MARK_STATE="$F301" WORKER_FAIL_MODELS="stub/a stub/b" "$SFT/bin/run.sh" ENG-301 dev stub/a > "$T/run301.out" 2>&1 || rc=$?
ok "clear failure: exits 1 and worker-start saw the mark" "[ $rc = 1 ] && [ \$(wc -l < '$T/mark301.log' | tr -d ' ') -ge 1 ] && jq -e '.stage==\"dev\" and .worktree!=null' '$T/mark301.log' >/dev/null"
ok "clear failure: the mark is cleared" "jq -e 'has(\"startInProgress\") | not' '$F301' >/dev/null"

new_claim ENG-302
F302="$SFT/state/claims/test-app/ENG-302/state.json"
: > "$T/mark302.log"; : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; MARK_LOG="$T/mark302.log" MARK_STATE="$F302" WORKER_OUTCOME_UNKNOWN_RECEIPT_MODELS="stub/a" "$SFT/bin/run.sh" ENG-302 dev stub/a > "$T/run302.out" 2>&1 || rc=$?
ok "unknown with dispatch: exits 7, saw the mark and recorded the dispatch" "[ $rc = 7 ] && [ -s '$T/mark302.log' ] && jq -e '.dispatchId==\"disp-unknown-1\" and .stage==\"dev\"' '$F302' >/dev/null"
ok "unknown with dispatch: the mark is cleared" "jq -e 'has(\"startInProgress\") | not' '$F302' >/dev/null"

new_claim ENG-303
F303="$SFT/state/claims/test-app/ENG-303/state.json"
: > "$T/mark303.log"; : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; MARK_LOG="$T/mark303.log" MARK_STATE="$F303" WORKER_UNKNOWN_MODELS="stub/a" "$SFT/bin/run.sh" ENG-303 dev stub/a > "$T/run303.out" 2>&1 || rc=$?
ok "unknown without dispatch: exits 7, saw the mark and kept it naming stage and worktree" "[ $rc = 7 ] && jq -e --arg w '$HOME/orca/workspaces/test-app/eng-303-wt' '.startInProgress.stage==\"dev\" and .startInProgress.worktree==\$w and (has(\"dispatchId\")|not)' '$F303' >/dev/null"
ok "unknown without dispatch: the mark names the caller as run-ENG-303-pid" "jq -e '.startInProgress.by | test(\"^run-ENG-303-[0-9]+$\")' '$F303' >/dev/null"

new_claim ENG-304
F304="$SFT/state/claims/test-app/ENG-304/state.json"
"$SFT/bin/claimctl.sh" lock ENG-304 || exit 1
: > "$T/mark304.log"; : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; MARK_LOG="$T/mark304.log" MARK_STATE="$F304" "$SFT/bin/run.sh" ENG-304 dev stub/a > "$T/run304.out" 2>&1 || rc=$?
"$SFT/bin/claimctl.sh" unlock ENG-304
ok "busy exit 5 never writes the mark and starts no worker" "[ $rc = 5 ] && jq -e 'has(\"startInProgress\") | not' '$F304' >/dev/null && [ ! -s '$T/mark304.log' ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"

new_claim ENG-305
F305="$SFT/state/claims/test-app/ENG-305/state.json"
"$SFT/bin/claimctl.sh" set-stage ENG-305 review
"$SFT/bin/claimctl.sh" set-json ENG-305 reviewRounds '{"stop":true}'
: > "$T/mark305.log"; : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; MARK_LOG="$T/mark305.log" MARK_STATE="$F305" "$SFT/bin/run.sh" ENG-305 review stub/a > "$T/run305.out" 2>&1 || rc=$?
ok "review round stop exit 6 never writes the mark and starts no worker" "[ $rc = 6 ] && jq -e 'has(\"startInProgress\") | not' '$F305' >/dev/null && [ ! -s '$T/mark305.log' ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
echo "--- DEV-658 (F4): run.sh probes an existing mark before writing its own"
new_claim ENG-306
F306="$SFT/state/claims/test-app/ENG-306/state.json"
WT306="$HOME/orca/workspaces/test-app/eng-306-wt"
"$SFT/bin/claimctl.sh" set-json ENG-306 startInProgress "$(jq -nc --arg s qa --arg w "$WT306" --arg at "2026-12-25T17:00:00Z" --arg by run-ENG-306-1 '{stage:$s,worktree:$w,at:$at,by:$by}')"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(jq -nc --arg w "repo-id::${WT306}" '{ok:true,result:{workers:[{workspace:$w,liveness:"live",dispatchId:"disp-existing-live",terminalState:"active"}],scope:{source:"all"},nextCursor:null}}')"
rc=0; STUB_WORKER_LIST="$STUB_WORKER_LIST" "$SFT/bin/run.sh" ENG-306 dev stub/a > "$T/run306.out" 2>&1 || rc=$?
ok "an existing live mark: exits 5, starts no worker and prints the running dispatch" "[ $rc = 5 ] && grep -q 'disp-existing-live' '$T/run306.out' && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
ok "an existing live mark: records the dispatch under the marked stage, not the argument, and drops the mark" "jq -e '.stage==\"qa\" and .dispatchId==\"disp-existing-live\" and (has(\"startInProgress\")|not)' '$F306' >/dev/null"

new_claim ENG-307
F307="$SFT/state/claims/test-app/ENG-307/state.json"
"$SFT/bin/claimctl.sh" set-json ENG-307 startInProgress "$(jq -nc --arg s qa --arg w "$HOME/orca/workspaces/test-app/eng-307-wt" --arg at "2026-12-25T17:00:00Z" --arg by run-ENG-307-1 '{stage:$s,worktree:$w,at:$at,by:$by}')"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_WORKER_LIST_RAW='not json' "$SFT/bin/run.sh" ENG-307 dev stub/a > "$T/run307.out" 2>&1 || rc=$?
ok "an existing unreadable mark: exits 5 and starts no worker" "[ $rc = 5 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
ok "an existing unreadable mark: the claim keeps the mark, unchanged" "jq -e '.stage==\"claimed\" and .startInProgress.stage==\"qa\" and (has(\"dispatchId\")|not)' '$F307' >/dev/null"

echo "--- DEV-658 PR 153: the two-row gap through bin/run.sh itself"
new_claim ENG-310
F310="$SFT/state/claims/test-app/ENG-310/state.json"
WT310="$HOME/orca/workspaces/test-app/eng-310-wt"
"$SFT/bin/claimctl.sh" set-json ENG-310 startInProgress "$(jq -nc --arg s qa --arg w "$WT310" --arg at "2026-12-25T17:00:00Z" --arg by run-ENG-310-1 '{stage:$s,worktree:$w,at:$at,by:$by}')"
"$SFT/bin/claimctl.sh" set-field ENG-310 dispatchId disp-run-known
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(jq -nc --arg w "repo-id::${WT310}" '{ok:true,result:{workers:[{workspace:$w,liveness:"live",dispatchId:"disp-run-known",terminalState:"active"},{workspace:$w,liveness:"live",dispatchId:"disp-run-new",terminalState:"active"}],scope:{source:"all"},nextCursor:null}}')"
rc=0; STUB_WORKER_LIST="$STUB_WORKER_LIST" "$SFT/bin/run.sh" ENG-310 dev stub/a > "$T/run310.out" 2>&1 || rc=$?
ok "run.sh: the recorded dispatchId is excluded from the mark's search even though it reads live, exits 5 and starts no worker" "[ $rc = 5 ] && grep -q 'disp-run-new' '$T/run310.out' && ! grep -q 'disp-run-known' '$T/run310.out' && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
ok "run.sh: the other live row is adopted under the marked stage, dropping the mark, not the excluded recorded dispatch" "jq -e '.stage==\"qa\" and .dispatchId==\"disp-run-new\" and (has(\"startInProgress\")|not)' '$F310' >/dev/null"

echo "--- DEV-658 (F4, PRRT_kwDOWSLb787I_Vwb): a failed mark write starts nothing and exits 1"
new_claim ENG-308
F308="$SFT/state/claims/test-app/ENG-308/state.json"
cp "$SFT/bin/claimctl.sh" "$SFT/bin/claimctl.sh.real"
cat > "$SFT/bin/claimctl.sh" <<'EOS'
#!/bin/bash
if [ "$1" = set-json ] && [ "$2" = ENG-308 ] && [ "$3" = startInProgress ]; then
  exit 1
fi
exec "$(dirname "$0")/claimctl.sh.real" "$@"
EOS
chmod +x "$SFT/bin/claimctl.sh"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; "$SFT/bin/run.sh" ENG-308 dev stub/a > "$T/run308.out" 2>&1 || rc=$?
cp "$SFT/bin/claimctl.sh.real" "$SFT/bin/claimctl.sh"; chmod +x "$SFT/bin/claimctl.sh"; rm -f "$SFT/bin/claimctl.sh.real"
ok "a failed mark write: exits 1 and starts no worker" "[ $rc = 1 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
ok "a failed mark write: the claim is left with no mark at all" "jq -e 'has(\"startInProgress\") | not' '$F308' >/dev/null"

echo "--- DEV-658: a real bin/run.sh killed by TERM while worker-start hangs keeps the mark"
new_claim ENG-309
F309="$SFT/state/claims/test-app/ENG-309/state.json"
WT309="$HOME/orca/workspaces/test-app/eng-309-wt"
mkdir -p "$T/hold2"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
# Job control (set -m) gives run.sh its own process group, so TERM sent to that group reaches both
# run.sh and the orca child it is blocked on; without it bash defers the signal until that foreground
# child returns, which the hang never lets happen.
set -m
WORKER_HOLD_DIR="$T/hold2" "$SFT/bin/run.sh" ENG-309 dev stub/a > "$T/run309.out" 2>&1 &
p309=$!
set +m
i=0
until [ -f "$T/hold2/started" ] || [ "$i" -ge 100 ]; do sleep 0.05; i=$((i+1)); done
ok "run309 setup: worker-start is hanging and the mark is already written" "[ -f '$T/hold2/started' ] && jq -e --arg w \"$WT309\" '.startInProgress.stage==\"dev\" and .startInProgress.worktree==\$w and (has(\"dispatchId\")|not)' '$F309' >/dev/null"
kill -TERM "-$p309" 2>/dev/null
i=0
while kill -0 "$p309" 2>/dev/null && [ "$i" -lt 50 ]; do sleep 0.1; i=$((i+1)); done
DIED=1; kill -0 "$p309" 2>/dev/null && DIED=0
touch "$T/hold2/release"
wait "$p309" 2>/dev/null
ok "a TERM-killed real run.sh process dies" "[ $DIED = 1 ]"
ok "a TERM-killed real run.sh keeps the start mark and records no dispatch" "jq -e --arg w \"$WT309\" '.startInProgress.stage==\"dev\" and .startInProgress.worktree==\$w and (has(\"dispatchId\")|not)' '$F309' >/dev/null"
ok "a TERM-killed real run.sh releases the per-ticket claim lock" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-309' ]"

echo "--- DEV-658 PR 153 (RUN-MARKER): reviewPostedHead/reviewPostedAt are not cleared on an exit that starts no worker"
new_claim ENG-320
F320="$SFT/state/claims/test-app/ENG-320/state.json"
WT320="$HOME/orca/workspaces/test-app/eng-320-wt"
"$SFT/bin/claimctl.sh" set-stage ENG-320 review
"$SFT/bin/claimctl.sh" set-field ENG-320 reviewApproved true
"$SFT/bin/claimctl.sh" set-field ENG-320 reviewPostedHead aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
"$SFT/bin/claimctl.sh" set-field ENG-320 reviewPostedAt 2026-01-01T00:00:00Z
"$SFT/bin/claimctl.sh" set-json ENG-320 startInProgress "$(jq -nc --arg s review --arg w "$WT320" --arg at "2026-12-25T17:00:00Z" --arg by run-ENG-320-1 '{stage:$s,worktree:$w,at:$at,by:$by}')"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(jq -nc --arg w "repo-id::${WT320}" '{ok:true,result:{workers:[{workspace:$w,liveness:"live",dispatchId:"disp-eng320-live",terminalState:"active"}],scope:{source:"all"},nextCursor:null}}')"
rc=0; STUB_WORKER_LIST="$STUB_WORKER_LIST" "$SFT/bin/run.sh" ENG-320 review claude/claude-sonnet-5-6 > "$T/run320.out" 2>&1 || rc=$?
ok "RUN-MARKER: a live existing mark exits 5 and starts no worker" "[ $rc = 5 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
ok "RUN-MARKER: a live existing mark leaves reviewPostedHead and reviewPostedAt unchanged" "jq -e '.reviewPostedHead==\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\" and .reviewPostedAt==\"2026-01-01T00:00:00Z\" and .reviewApproved==true' '$F320' >/dev/null"

new_claim ENG-321
F321="$SFT/state/claims/test-app/ENG-321/state.json"
"$SFT/bin/claimctl.sh" set-stage ENG-321 review
"$SFT/bin/claimctl.sh" set-field ENG-321 reviewApproved true
"$SFT/bin/claimctl.sh" set-field ENG-321 reviewPostedHead aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
"$SFT/bin/claimctl.sh" set-field ENG-321 reviewPostedAt 2026-01-01T00:00:00Z
"$SFT/bin/claimctl.sh" set-json ENG-321 startInProgress "$(jq -nc --arg s review --arg w "$HOME/orca/workspaces/test-app/eng-321-wt" --arg at "2026-12-25T17:00:00Z" --arg by run-ENG-321-1 '{stage:$s,worktree:$w,at:$at,by:$by}')"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_WORKER_LIST_RAW='not json' "$SFT/bin/run.sh" ENG-321 review claude/claude-sonnet-5-6 > "$T/run321.out" 2>&1 || rc=$?
ok "RUN-MARKER: an unreadable worker list exits 5 and starts no worker" "[ $rc = 5 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
ok "RUN-MARKER: an unreadable worker list leaves reviewPostedHead and reviewPostedAt unchanged" "jq -e '.reviewPostedHead==\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\" and .reviewPostedAt==\"2026-01-01T00:00:00Z\" and .reviewApproved==true' '$F321' >/dev/null"

new_claim ENG-322
F322="$SFT/state/claims/test-app/ENG-322/state.json"
"$SFT/bin/claimctl.sh" set-stage ENG-322 review
"$SFT/bin/claimctl.sh" set-field ENG-322 reviewApproved true
"$SFT/bin/claimctl.sh" set-field ENG-322 reviewPostedHead aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
"$SFT/bin/claimctl.sh" set-field ENG-322 reviewPostedAt 2026-01-01T00:00:00Z
cp "$SFT/bin/claimctl.sh" "$SFT/bin/claimctl.sh.real"
cat > "$SFT/bin/claimctl.sh" <<'EOS'
#!/bin/bash
if [ "$1" = set-json ] && [ "$2" = ENG-322 ] && [ "$3" = startInProgress ]; then
  exit 1
fi
exec "$(dirname "$0")/claimctl.sh.real" "$@"
EOS
chmod +x "$SFT/bin/claimctl.sh"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; "$SFT/bin/run.sh" ENG-322 review claude/claude-sonnet-5-6 > "$T/run322.out" 2>&1 || rc=$?
cp "$SFT/bin/claimctl.sh.real" "$SFT/bin/claimctl.sh"; chmod +x "$SFT/bin/claimctl.sh"; rm -f "$SFT/bin/claimctl.sh.real"
ok "RUN-MARKER: a failed mark write exits 1 and starts no worker" "[ $rc = 1 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
ok "RUN-MARKER: a failed mark write leaves reviewPostedHead and reviewPostedAt unchanged" "jq -e '.reviewPostedHead==\"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\" and .reviewPostedAt==\"2026-01-01T00:00:00Z\" and .reviewApproved==true' '$F322' >/dev/null"

new_claim ENG-323
F323="$SFT/state/claims/test-app/ENG-323/state.json"
"$SFT/bin/claimctl.sh" set-stage ENG-323 review
"$SFT/bin/claimctl.sh" set-field ENG-323 reviewApproved true
"$SFT/bin/claimctl.sh" set-field ENG-323 reviewPostedHead aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
"$SFT/bin/claimctl.sh" set-field ENG-323 reviewPostedAt 2026-01-01T00:00:00Z
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; "$SFT/bin/run.sh" ENG-323 review claude/claude-sonnet-5-6 > "$T/run323.out" 2>&1 || rc=$?
ok "RUN-MARKER: a successful start exits 0" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ]"
ok "RUN-MARKER: a successful start clears reviewPostedHead and reviewPostedAt" "jq -e '(has(\"reviewPostedHead\")|not) and (has(\"reviewPostedAt\")|not) and .reviewApproved==false' '$F323' >/dev/null"

# 12. DEV-669: starting a stage worker records the model that actually started on the claim.
new_claim ENG-240
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; "$SFT/bin/run.sh" ENG-240 dev stub/a > "$T/run240.out" 2>&1 || rc=$?
ok "stage model: a dev start exits 0 and records devModel with the started model" "[ $rc = 0 ] && jq -e '.devModel==\"stub/a\"' '$SFT/state/claims/test-app/ENG-240/state.json' >/dev/null"
new_claim ENG-241
rc=0; "$SFT/bin/run.sh" ENG-241 qa stub/a > "$T/run241.out" 2>&1 || rc=$?
ok "stage model: a qa start exits 0 and records qaModel with the started model" "[ $rc = 0 ] && jq -e '.qaModel==\"stub/a\"' '$SFT/state/claims/test-app/ENG-241/state.json' >/dev/null"
new_claim ENG-242
rc=0; "$SFT/bin/run.sh" ENG-242 architect stub/a > "$T/run242.out" 2>&1 || rc=$?
ok "stage model: an architect start exits 0 and records architectModel with the started model" "[ $rc = 0 ] && jq -e '.architectModel==\"stub/a\"' '$SFT/state/claims/test-app/ENG-242/state.json' >/dev/null"
new_claim ENG-243
rc=0; WORKER_FAIL_MODELS="stub/a" "$SFT/bin/run.sh" ENG-243 dev stub/a > "$T/run243.out" 2>&1 || rc=$?
ok "stage model: a dev fallback records the second model that started, not the failed first one" "[ $rc = 0 ] && jq -e '.devModel==\"stub/b\"' '$SFT/state/claims/test-app/ENG-243/state.json' >/dev/null"
new_claim ENG-244
rc=0; WORKER_FAIL_MODELS="stub/a stub/b" "$SFT/bin/run.sh" ENG-244 dev stub/a > "$T/run244.out" 2>&1 || rc=$?
ok "stage model: a failed dev start records no stage model field" "[ $rc = 1 ] && jq -e 'has(\"devModel\")|not' '$SFT/state/claims/test-app/ENG-244/state.json' >/dev/null"
new_claim ENG-245
rc=0; WORKER_UNKNOWN_MODELS="stub/a" "$SFT/bin/run.sh" ENG-245 dev stub/a > "$T/run245.out" 2>&1 || rc=$?
ok "stage model: an unknown dev start records no stage model field" "[ $rc = 7 ] && jq -e 'has(\"devModel\")|not' '$SFT/state/claims/test-app/ENG-245/state.json' >/dev/null"
ok "stage model: a review start records no devModel (that route keeps botModel)" "jq -e 'has(\"devModel\")|not' '$F230' >/dev/null"

echo "--- DEV-741: a hand-started fix clears the record of an earlier fix round kind"
new_claim ENG-246
F246="$SFT/state/claims/test-app/ENG-246/state.json"
"$SFT/bin/claimctl.sh" set-stage ENG-246 fix
"$SFT/bin/claimctl.sh" set-field ENG-246 lastFixRoundKind clash
"$SFT/bin/claimctl.sh" set-field ENG-246 lastFixRoundDispatch disp-old-clash
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; "$SFT/bin/run.sh" ENG-246 fix stub/a > "$T/run246.out" 2>&1 || rc=$?
ok "run.sh fix exits 0 and starts one worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ]"
ok "a new fix start clears any earlier lastFixRoundKind and lastFixRoundDispatch record" "jq -e '.stage==\"fix\" and .dispatchId==\"disp-run-1\" and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F246' >/dev/null"

echo "--- DEV-757 review round 2 F3: a hand-started fix keeps clashCountedHead only on the recorded head"
hand_fix_claim() { # KEY HEAD_PRESENT [EXTRA_JQ]
  local key=$1 proof=$2 extra=${3:-}
  new_claim "$key"
  "$SFT/bin/claimctl.sh" set-stage "$key" fix
  local cf="$SFT/state/claims/test-app/$key/state.json"
  jq --arg h "$proof" '.clashCountedHead=$h | .lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-old"' "$cf" > "$cf.tmp" && mv "$cf.tmp" "$cf"
  if [ -n "$extra" ]; then
    jq "$extra" "$cf" > "$cf.tmp" && mv "$cf.tmp" "$cf"
  fi
}
hand_fix_claim ENG-265 oldhead
F247="$SFT/state/claims/test-app/ENG-265/state.json"
rc=0; STUB_PR_HEAD=oldhead STUB_PR_LIST_NUMBER=5 "$SFT/bin/run.sh" ENG-265 fix stub/a > "$T/run247.out" 2>&1 || rc=$?
ok "F3: a hand-started fix on the recorded head keeps clashCountedHead and clears the fix round record in the same write" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and .clashCountedHead==\"oldhead\" and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F247' >/dev/null"
hand_fix_claim ENG-266 oldhead
F248="$SFT/state/claims/test-app/ENG-266/state.json"
rc=0; STUB_PR_HEAD=newhead STUB_PR_LIST_NUMBER=5 "$SFT/bin/run.sh" ENG-266 fix stub/a > "$T/run248.out" 2>&1 || rc=$?
ok "F3: a hand-started fix on a different head removes clashCountedHead and the fix round record" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and (has(\"clashCountedHead\")|not) and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F248' >/dev/null"
hand_fix_claim ENG-267 oldhead
F249="$SFT/state/claims/test-app/ENG-267/state.json"
rc=0; STUB_PR_HEAD_FAIL=1 STUB_PR_LIST_NUMBER=5 GH_TRY_FAST=1 "$SFT/bin/run.sh" ENG-267 fix stub/a > "$T/run249.out" 2>&1 || rc=$?
ok "F3: a hand-started fix whose pull request head cannot be read removes clashCountedHead" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and (has(\"clashCountedHead\")|not)' '$F249' >/dev/null"
hand_fix_claim ENG-268 oldhead
F250="$SFT/state/claims/test-app/ENG-268/state.json"
rc=0; STUB_PR_HEAD=newhead STUB_PR_LIST_NUMBER=5 WORKER_FAIL_MODELS="stub/a stub/b" "$SFT/bin/run.sh" ENG-268 fix stub/a > "$T/run250.out" 2>&1 || rc=$?
ok "F3: a failed hand-started fix start leaves clashCountedHead as it was" "[ $rc = 1 ] && jq -e '.clashCountedHead==\"oldhead\"' '$F250' >/dev/null"
hand_fix_claim ENG-269 oldhead '.fixStartPending={roundKind:"clash",attemptsDelta:1,staleReviewPending:false}'
F251="$SFT/state/claims/test-app/ENG-269/state.json"
rc=0; STUB_PR_HEAD=newhead "$SFT/bin/run.sh" ENG-269 fix stub/a > "$T/run251.out" 2>&1 || rc=$?
ok "F3: a fix start by bin/remediate.sh keeps its own rule and leaves clashCountedHead for its pending bookkeeping" "[ $rc = 0 ] && jq -e '.clashCountedHead==\"oldhead\" and (.fixStartPending | type)==\"object\"' '$F251' >/dev/null"
hand_fix_claim ENG-270 oldhead
F252="$SFT/state/claims/test-app/ENG-270/state.json"
rc=0; STUB_PR_HEAD=newhead STUB_PR_LIST_NUMBER=5 WORKER_UNKNOWN_MODELS="stub/a" "$SFT/bin/run.sh" ENG-270 fix stub/a > "$T/run252.out" 2>&1 || rc=$?
ok "F3 A3: an unknown hand-started fix start with no dispatch keeps the removed clashCountedHead removed" "[ $rc = 7 ] && jq -e '.stage==\"fix\" and (has(\"clashCountedHead\")|not) and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F252' >/dev/null"
hand_fix_claim ENG-271 oldhead
F253="$SFT/state/claims/test-app/ENG-271/state.json"
rc=0; STUB_PR_HEAD=newhead STUB_PR_LIST_NUMBER=5 WORKER_FAIL_MODELS="stub/a stub/b" "$SFT/bin/run.sh" ENG-271 fix stub/a > "$T/run253.out" 2>&1 || rc=$?
ok "F3 A3: a proven failed hand-started fix start still restores the removed clashCountedHead" "[ $rc = 1 ] && jq -e '.stage==\"fix\" and .clashCountedHead==\"oldhead\"' '$F253' >/dev/null"
hand_fix_claim ENG-272 oldhead
F254="$SFT/state/claims/test-app/ENG-272/state.json"
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD=oldhead STUB_PR_LIST_NUMBER=5 "$SFT/bin/run.sh" ENG-272 fix stub/a > "$T/run254.out" 2>&1 || rc=$?
ok "F12: a hand-started fix with no prNumber finds the PR by branch factory/ENG-272 and keeps the proof" "[ $rc = 0 ] && grep -q '^gh pr list .*--json number,state .*--head factory/ENG-272 ' '$STUB_LOG' && grep -q '^gh pr view 5 .*--json headRefOid' '$STUB_LOG' && jq -e '.stage==\"fix\" and .clashCountedHead==\"oldhead\"' '$F254' >/dev/null"
hand_fix_claim ENG-273 oldhead '.reviewRounds={pr:7,stop:false,ownerQuestionAt:null,findings:[],rounds:[]}'
F255="$SFT/state/claims/test-app/ENG-273/state.json"
: > "$STUB_LOG"
rc=0; STUB_PR_HEAD=oldhead STUB_PR_LIST_EMPTY=1 "$SFT/bin/run.sh" ENG-273 fix stub/a > "$T/run255.out" 2>&1 || rc=$?
ok "F12: a hand-started fix with neither prNumber nor branch list takes the first recorded review PR and keeps the proof" "[ $rc = 0 ] && grep -q '^gh pr view 7 .*--json headRefOid' '$STUB_LOG' && ! grep -q '^gh pr view 5 ' '$STUB_LOG' && ! grep -q '^gh pr list .*--json number,state' '$STUB_LOG' && jq -e '.stage==\"fix\" and .clashCountedHead==\"oldhead\"' '$F255' >/dev/null"
hand_fix_claim ENG-274 oldhead
F256="$SFT/state/claims/test-app/ENG-274/state.json"
rc=0; STUB_PR_HEAD=oldhead STUB_PR_LIST_EMPTY=1 "$SFT/bin/run.sh" ENG-274 fix stub/a > "$T/run256.out" 2>&1 || rc=$?
ok "F12: a hand-started fix with no PR number from any source removes clashCountedHead" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and (has(\"clashCountedHead\")|not)' '$F256' >/dev/null"
hand_fix_claim ENG-275 oldhead
F257="$SFT/state/claims/test-app/ENG-275/state.json"
rc=0; STUB_PR_HEAD=oldhead STUB_PR_LIST_FAIL=1 GH_TRY_FAST=1 "$SFT/bin/run.sh" ENG-275 fix stub/a > "$T/run257.out" 2>&1 || rc=$?
ok "F12: a hand-started fix whose branch list cannot be read removes clashCountedHead" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and (has(\"clashCountedHead\")|not)' '$F257' >/dev/null"
echo "--- DEV-757 F15: a hand-started fix folds journaled post-start updates before clearing the round record"
new_claim ENG-276
F276="$SFT/state/claims/test-app/ENG-276/state.json"
jq '.stage="review" | .dispatchId="disp-clash-done" | .dispatchStage="fix" |
    .clashRounds=1 | .reviewApproved=false | .clashCountedHead="oldhead"' "$F276" > "$F276.tmp" && mv "$F276.tmp" "$F276"
mkdir -p "$(dirname "$F276")/pending-updates"
printf '{"set":{"lastFixRoundKind":"clash","lastFixRoundDispatch":"disp-clash-review","staleReviewStartedHead":"oldhead"},"del":["clashCountedHead"]}\n' > "$(dirname "$F276")/pending-updates/update-clash-review.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_PR_HEAD=oldhead "$SFT/bin/run.sh" ENG-276 fix stub/a > "$T/run276.out" 2>&1 || rc=$?
ok "F15: run.sh fix folds the journal, clears the folded clash record and leaves no journal to restore it" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && ! find '$(dirname "$F276")/pending-updates' -name '*.json' 2>/dev/null | grep -q . && jq -e '.stage==\"fix\" and .dispatchId==\"disp-run-1\" and .clashRounds==1 and .staleReviewStartedHead==\"oldhead\" and (has(\"clashCountedHead\")|not) and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F276' >/dev/null"
echo "--- DEV-759 F2: a hand-started fix records the review kind for an eligible extra round"
cp "$SFT/intake-policy.json" "$T/pol.before-f2"
jq '.limits.autoExtraReviewRounds=6 | .limits.maxReviewRounds=3' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
eligible_review_record() { # STATE_FILE ROUNDS
  jq --argjson n "$2" '
    .reviewRounds={
      pr:5, stop:false, stopReason:null, ownerQuestionAt:null, resumedAtRound:0,
      findings:[{id:"F1",blocking:true,text:"open finding",note:null,whyMissed:null,ownerChoice:null,firstRound:1,lastRound:$n,status:"open",answer:null,rounds:([range(1; $n+1)])}],
      rounds:([range(1; $n+1) | {round:.,verdict:"CHANGES_REQUESTED",head:"h",at:"2020-01-01T00:00:00Z",count:1,blocking:1,new:1,repeated:0,ids:["F1"]}])
    }
  ' "$1" > "$1.tmp.$$" && mv "$1.tmp.$$" "$1"
}
echo "--- DEV-757: a journaled fixStartPending null is folded before the extra review round is judged"
new_claim ENG-277
F277="$SFT/state/claims/test-app/ENG-277/state.json"
eligible_review_record "$F277" 4
jq '.fixStartPending={roundKind:"real",attemptsDelta:1,priorDispatchId:"disp-earlier",staleReviewPending:false}' "$F277" > "$F277.tmp" && mv "$F277.tmp" "$F277"
mkdir -p "$(dirname "$F277")/pending-updates"
printf '{"attemptsDelta":1,"roundKind":"real","set":{"fixStartPending":null,"lastFixRoundKind":"real","lastFixRoundDispatch":"disp-earlier"}}\n' > "$(dirname "$F277")/pending-updates/update-pending-start.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; "$SFT/bin/run.sh" ENG-277 fix stub/a > "$T/run277.out" 2>&1 || rc=$?
ok "DEV-757: a journaled fixStartPending null is folded before eligibility, so the new review round charges extraReviewRounds" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && ! find '$(dirname "$F277")/pending-updates' -name '*.json' 2>/dev/null | grep -q . && jq -e '.stage==\"fix\" and .dispatchId==\"disp-run-1\" and .lastFixRoundKind==\"review\" and .lastFixRoundDispatch==\"disp-run-1\" and .extraReviewRounds==1 and .attempts==1 and (has(\"fixStartPending\")|not)' '$F277' >/dev/null"
new_claim ENG-247
F247="$SFT/state/claims/test-app/ENG-247/state.json"
eligible_review_record "$F247" 4
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; "$SFT/bin/run.sh" ENG-247 fix stub/a > "$T/run247.out" 2>&1 || rc=$?
ok "DEV-759 F2: an eligible run.sh fix start records lastFixRoundKind review with its dispatch and charges extraReviewRounds" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .dispatchId==\"disp-run-1\" and .lastFixRoundKind==\"review\" and .lastFixRoundDispatch==\"disp-run-1\" and .extraReviewRounds==1 and .extraReviewRetries==0 and ((.attempts // 0)==0)' '$F247' >/dev/null"
new_claim ENG-248
F248="$SFT/state/claims/test-app/ENG-248/state.json"
eligible_review_record "$F248" 2
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; "$SFT/bin/run.sh" ENG-248 fix stub/a > "$T/run248.out" 2>&1 || rc=$?
ok "DEV-759 F2: an ineligible run.sh fix start stays real and charges no extraReviewRounds" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and (has(\"lastFixRoundKind\")|not) and (.extraReviewRounds // 0)==0' '$F248' >/dev/null"
jq '.limits.autoExtraReviewRounds=0' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
new_claim ENG-249
F249="$SFT/state/claims/test-app/ENG-249/state.json"
eligible_review_record "$F249" 4
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; "$SFT/bin/run.sh" ENG-249 fix stub/a > "$T/run249.out" 2>&1 || rc=$?
ok "DEV-759 F2: with the key missing or 0 a run.sh fix start stays real and nothing changes" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and (has(\"lastFixRoundKind\")|not) and (.extraReviewRounds // 0)==0' '$F249' >/dev/null"
ok "DEV-759 F1: with the key missing or 0 run.sh reads the fix-open snapshot for the cause and starts no extra review round" "[ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && jq -e '.fixRounds[-1].cause==\"review_finding\" and (.extraReviewRounds // 0)==0' '$F249' >/dev/null && ! grep -q 'pr diff' '$STUB_LOG'"

echo "--- DEV-759 F1: a hand-started fix is an extra review round only when the review is the only blocker"
jq '.limits.autoExtraReviewRounds=6 | .limits.maxReviewRounds=3' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
run_fix_not_review() { # KEY ENV...
  local k=$1 f; shift
  new_claim "$k"
  f="$SFT/state/claims/test-app/$k/state.json"
  eligible_review_record "$f" 4
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  rc=0; env "$@" "$SFT/bin/run.sh" "$k" fix stub/a > "$T/run-$k.out" 2>&1 || rc=$?
  ok "DEV-759 F1 $k: a normal round starts one worker, charges attempts and no extraReviewRounds" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .lastFixRoundKind==\"real\" and .lastFixRoundDispatch==\"disp-run-1\" and .attempts==1 and (.extraReviewRounds // 0)==0' '$f' >/dev/null"
}
run_fix_not_review ENG-250 STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]'
run_fix_not_review ENG-251 STUB_MERGEABLE=conflict
run_fix_not_review ENG-252 STUB_CHECKS_FAIL=1
run_fix_not_review ENG-253 STUB_MERGEABLE_FAIL=1
run_fix_not_review ENG-254 STUB_UNRESOLVED_THREADS=1
new_claim ENG-324
F324="$SFT/state/claims/test-app/ENG-324/state.json"
eligible_review_record "$F324" 4
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot "$SFT/bin/run.sh" ENG-324 fix stub/a > "$T/run324.out" 2>&1 || rc=$?
ok "DEV-759 F16: a person's change request next to open findings keeps a hand-started fix real and charges attempts, not extraReviewRounds" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .lastFixRoundKind==\"real\" and .attempts==1 and (.extraReviewRounds // 0)==0' '$F324' >/dev/null"

new_claim ENG-255
F255="$SFT/state/claims/test-app/ENG-255/state.json"
eligible_review_record "$F255" 4
jq '.staleReviewPending=true' "$F255" > "$F255.tmp.$$" && mv "$F255.tmp.$$" "$F255"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; "$SFT/bin/run.sh" ENG-255 fix stub/a > "$T/run255.out" 2>&1 || rc=$?
ok "DEV-759 F1 ENG-255: a stale review marker next to the findings keeps the round normal" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .lastFixRoundKind==\"real\" and .attempts==1 and (.extraReviewRounds // 0)==0' '$F255' >/dev/null"

new_claim ENG-259
F259="$SFT/state/claims/test-app/ENG-259/state.json"
eligible_review_record "$F259" 4
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' WORKER_UNKNOWN_MODELS="stub/a" "$SFT/bin/run.sh" ENG-259 fix stub/a > "$T/run259.out" 2>&1 || rc=$?
ok "DEV-759 F1/F3 ENG-259: unknown direct real round leaves a real fixStartPending and charges nothing yet" "[ $rc = 7 ] && jq -e '.fixStartPending.roundKind==\"real\" and (.attempts // 0)==0 and (.extraReviewRounds // 0)==0' '$F259' >/dev/null"
WT259="$HOME/orca/workspaces/test-app/eng-259-wt"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_WORKER_LIST="$(jq -nc --arg w "repo-id::${WT259}" '{ok:true,result:{workers:[{workspace:$w,liveness:"live",dispatchId:"disp-real-adopt"}],scope:{source:"all"},nextCursor:null}}')" "$SFT/bin/run.sh" ENG-259 fix stub/a > "$T/run259-adopt.out" 2>&1 || rc=$?
ok "DEV-759 F1/F3 ENG-259: adoption charges attempts once, not extraReviewRounds, like remediate" "[ $rc = 5 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && jq -e '.dispatchId==\"disp-real-adopt\" and .lastFixRoundKind==\"real\" and .attempts==1 and (.extraReviewRounds // 0)==0 and (has(\"fixStartPending\")|not)' '$F259' >/dev/null"

new_claim ENG-260
F260="$SFT/state/claims/test-app/ENG-260/state.json"
eligible_review_record "$F260" 4
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_MERGEABLE=conflict WORKER_FAIL_MODELS="stub/a stub/b" "$SFT/bin/run.sh" ENG-260 fix stub/a > "$T/run260.out" 2>&1 || rc=$?
ok "DEV-759 F1/F3 ENG-260: a proven failed normal round clears pending and charges nothing" "[ $rc = 1 ] && jq -e '(.attempts // 0)==0 and (.extraReviewRounds // 0)==0 and (has(\"fixStartPending\")|not) and (has(\"lastFixRoundKind\")|not)' '$F260' >/dev/null"

echo "--- DEV-759 F3: an unknown direct extra review start records pending so adoption counts it once"
new_claim ENG-256
F256="$SFT/state/claims/test-app/ENG-256/state.json"
eligible_review_record "$F256" 4
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_UNKNOWN_MODELS="stub/a" "$SFT/bin/run.sh" ENG-256 fix stub/a > "$T/run256.out" 2>&1 || rc=$?
ok "DEV-759 F3 ENG-256: unknown start without a dispatch exits 7 and leaves a review fixStartPending, charging nothing yet" "[ $rc = 7 ] && jq -e '.fixStartPending.roundKind==\"review\" and .fixStartPending.attemptsDelta==1 and (.extraReviewRounds // 0)==0 and .startInProgress.stage==\"fix\"' '$F256' >/dev/null"
WT256="$HOME/orca/workspaces/test-app/eng-256-wt"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_WORKER_LIST="$(jq -nc --arg w "repo-id::${WT256}" '{ok:true,result:{workers:[{workspace:$w,liveness:"live",dispatchId:"disp-direct-adopt"}],scope:{source:"all"},nextCursor:null}}')" "$SFT/bin/run.sh" ENG-256 fix stub/a > "$T/run256-adopt.out" 2>&1 || rc=$?
ok "DEV-759 F3 ENG-256: a later adoption applies the pending review bookkeeping once and starts no second worker" "[ $rc = 5 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && jq -e '.stage==\"fix\" and .dispatchId==\"disp-direct-adopt\" and .lastFixRoundKind==\"review\" and .lastFixRoundDispatch==\"disp-direct-adopt\" and .extraReviewRounds==1 and ((.attempts // 0)==0) and (has(\"fixStartPending\")|not) and (has(\"startInProgress\")|not)' '$F256' >/dev/null"

new_claim ENG-257
F257="$SFT/state/claims/test-app/ENG-257/state.json"
eligible_review_record "$F257" 4
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_FAIL_MODELS="stub/a stub/b" "$SFT/bin/run.sh" ENG-257 fix stub/a > "$T/run257.out" 2>&1 || rc=$?
ok "DEV-759 F3 ENG-257: a proven failed direct extra review start clears its pending record and counts nothing" "[ $rc = 1 ] && jq -e '(has(\"fixStartPending\")|not) and (.extraReviewRounds // 0)==0 and (has(\"lastFixRoundKind\")|not)' '$F257' >/dev/null"

new_claim ENG-258
F258="$SFT/state/claims/test-app/ENG-258/state.json"
eligible_review_record "$F258" 4
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_OUTCOME_UNKNOWN_RECEIPT_MODELS="stub/a" "$SFT/bin/run.sh" ENG-258 fix stub/a > "$T/run258.out" 2>&1 || rc=$?
ok "DEV-759 F3 ENG-258: unknown start with a dispatch keeps the review pending record and charges nothing until adoption" "[ $rc = 7 ] && jq -e '.stage==\"fix\" and .dispatchId==\"disp-unknown-1\" and .fixStartPending.roundKind==\"review\" and (.extraReviewRounds // 0)==0' '$F258' >/dev/null"

echo "--- DEV-759 budget: a direct extra review round starts only under limits.autoExtraReviewRounds"
new_claim ENG-261
F261="$SFT/state/claims/test-app/ENG-261/state.json"
eligible_review_record "$F261" 4
jq '.extraReviewRounds=5' "$F261" > "$F261.tmp.$$" && mv "$F261.tmp.$$" "$F261"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; "$SFT/bin/run.sh" ENG-261 fix stub/a > "$T/run261.out" 2>&1 || rc=$?
ok "DEV-759 budget ENG-261: 5 of 6 used starts one worker and gives 6" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .dispatchId==\"disp-run-1\" and .lastFixRoundKind==\"review\" and .extraReviewRounds==6 and ((.attempts // 0)==0)' '$F261' >/dev/null"

new_claim ENG-262
F262="$SFT/state/claims/test-app/ENG-262/state.json"
eligible_review_record "$F262" 4
jq '.extraReviewRounds=6' "$F262" > "$F262.tmp.$$" && mv "$F262.tmp.$$" "$F262"
rm -f "$SFT/tmp/ENG-262-review-rounds-question.md"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; "$SFT/bin/run.sh" ENG-262 fix stub/a > "$T/run262.out" 2>&1 || rc=$?
ok "DEV-759 budget ENG-262: 6 of 6 starts nothing, changes no counter and exits 6" "[ $rc = 6 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && jq -e '.stage==\"claimed\" and .extraReviewRounds==6 and ((.attempts // 0)==0) and (has(\"fixStartPending\")|not) and (has(\"startInProgress\")|not)' '$F262' >/dev/null"
ok "DEV-759 budget ENG-262: 6 of 6 stops the claim the same way as other review stops and writes the question" "jq -e '.reviewRounds.stop==true and .reviewRounds.stopReason==\"budget\" and (.reviewRounds.ownerQuestionAt|type)==\"string\" and .onHold==true' '$F262' >/dev/null && [ -s '$SFT/tmp/ENG-262-review-rounds-question.md' ] && grep -q '^Reason: the extra review round budget is used up (limits.autoExtraReviewRounds)' '$SFT/tmp/ENG-262-review-rounds-question.md'"
ok "DEV-759 budget ENG-262: 6 of 6 logs one review_rounds_stop with reason budget and extraUsed 6" "jq -se '[.[] | select(.event==\"review_rounds_stop\" and .issue==\"ENG-262\" and .reason==\"budget\" and .autoExtraRounds==6 and .extraUsed==6)] | length==1' '$SFT/logs/factory.jsonl' >/dev/null"
rc=0; "$SFT/bin/findings.sh" resume ENG-262 > "$T/run262-resume.out" 2>&1 || rc=$?
ok "DEV-759 budget ENG-262: findings.sh resume clears the stop and resets the extra review counter" "[ $rc = 0 ] && jq -e '.reviewRounds.stop==false and .reviewRounds.stopReason==null and (.reviewRounds.ownerQuestionAt // null)==null and .extraReviewRounds==0 and (.onHold // false)==false' '$F262' >/dev/null"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; "$SFT/bin/run.sh" ENG-262 fix stub/a > "$T/run262-after.out" 2>&1 || rc=$?
ok "DEV-759 budget ENG-262: after resume the next start is allowed and charges one extra review round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .extraReviewRounds==1 and .lastFixRoundKind==\"review\" and ((.attempts // 0)==0)' '$F262' >/dev/null"

new_claim ENG-263
F263="$SFT/state/claims/test-app/ENG-263/state.json"
eligible_review_record "$F263" 4
jq '.extraReviewRounds=5' "$F263" > "$F263.tmp.$$" && mv "$F263.tmp.$$" "$F263"
rm -f "$SFT/tmp/ENG-263-review-rounds-question.md"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_FAIL_MODELS="stub/a stub/b" "$SFT/bin/run.sh" ENG-263 fix stub/a > "$T/run263-fail1.out" 2>&1 || rc=$?
ok "DEV-759 budget ENG-263: a fix worker that fails clearly at 5 of 6 charges nothing and writes no question" "[ $rc = 1 ] && jq -e '.extraReviewRounds==5 and (has(\"fixStartPending\")|not) and (.reviewRounds.stop // false)==false and (.reviewRounds.rounds|length)==4' '$F263' >/dev/null && [ ! -e '$SFT/tmp/ENG-263-review-rounds-question.md' ]"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_FAIL_MODELS="stub/a stub/b" "$SFT/bin/run.sh" ENG-263 fix stub/a > "$T/run263-fail2.out" 2>&1 || rc=$?
ok "DEV-759 budget ENG-263: another fix worker failing after it still charges nothing without a new review" "[ $rc = 1 ] && jq -e '.extraReviewRounds==5 and (has(\"fixStartPending\")|not) and (.reviewRounds.stop // false)==false and (.reviewRounds.rounds|length)==4' '$F263' >/dev/null && [ ! -e '$SFT/tmp/ENG-263-review-rounds-question.md' ]"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; "$SFT/bin/run.sh" ENG-263 fix stub/a > "$T/run263-ok.out" 2>&1 || rc=$?
ok "DEV-759 budget ENG-263: after the failed starts the next start is allowed and gives 6" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .extraReviewRounds==6 and .lastFixRoundKind==\"review\" and ((.attempts // 0)==0)' '$F263' >/dev/null"

new_claim ENG-264
F264="$SFT/state/claims/test-app/ENG-264/state.json"
eligible_review_record "$F264" 4
jq '.extraReviewRounds=6' "$F264" > "$F264.tmp.$$" && mv "$F264.tmp.$$" "$F264"
rm -f "$SFT/tmp/ENG-264-review-rounds-question.md"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' "$SFT/bin/run.sh" ENG-264 fix stub/a > "$T/run264.out" 2>&1 || rc=$?
ok "DEV-759 budget ENG-264: another real blocker at 6 of 6 keeps its normal real counting" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .lastFixRoundKind==\"real\" and .attempts==1 and .extraReviewRounds==6 and (.reviewRounds.stop // false)==false' '$F264' >/dev/null && [ ! -e '$SFT/tmp/ENG-264-review-rounds-question.md' ]"
cp "$T/pol.before-f2" "$SFT/intake-policy.json"

echo "--- DEV-818: fix round causes, all open items in the spec, and the root-cause step"
cp "$SFT/intake-policy.json" "$T/pol.before-818"
jq '.models.escalation=["esc/a","esc/b"]' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
set_pr() { "$SFT/bin/claimctl.sh" set-field "$1" prNumber "$2"; }
run_cause_case() { # KEY EXPECTED ENV...
  local k=$1 want=$2 f; shift 2
  new_claim "$k"
  f="$SFT/state/claims/test-app/$k/state.json"
  set_pr "$k" 5
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
  local rc=0
  env "$@" "$SFT/bin/run.sh" "$k" fix stub/a > "$T/run-$k.out" 2>&1 || rc=$?
  ok "$k cause $want: exits 0 and records one round with cause, pr, head and dispatch" "[ $rc = 0 ] && jq -e --arg c '$want' --argjson pr 5 '.stage==\"fix\" and (.fixRounds|length)==1 and .fixRounds[0].cause==\$c and .fixRounds[0].pr==\$pr and .fixRounds[0].head==\"def456\" and .fixRounds[0].dispatch==\"disp-run-1\"' '$f' >/dev/null"
  ok "$k cause $want: logs one neutral fix_round line with cause, pr and dispatch" "jq -se --arg c '$want' 'map(select(.event==\"fix_round\")) as \$l | (\$l|length)==1 and \$l[0].cause==\$c and \$l[0].pr==5 and \$l[0].dispatch==\"disp-run-1\" and \$l[0].result==\"fix round recorded for PR 5\"' '$SFT/logs/factory.jsonl' >/dev/null"
}
run_cause_case ENG-401 failed_check STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]'
run_cause_case ENG-402 review_finding STUB_UNRESOLVED_THREADS=1
run_cause_case ENG-403 conflict STUB_MERGEABLE=conflict
run_cause_case ENG-404 unknown STUB_MERGEABLE_FAIL=1
run_cause_case ENG-420 unknown STUB_MERGEABLE=unknown
run_cause_case ENG-405 restart
run_cause_case ENG-406 failed_check STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' STUB_MERGEABLE=conflict STUB_UNRESOLVED_THREADS=1
run_cause_case ENG-407 review_finding STUB_MERGEABLE=conflict STUB_UNRESOLVED_THREADS=1

new_claim ENG-408
F408="$SFT/state/claims/test-app/ENG-408/state.json"
set_pr ENG-408 5
"$SFT/bin/claimctl.sh" set-json ENG-408 fixStartPending '{"roundKind":"clash","attemptsDelta":1}'
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' STUB_MERGEABLE=conflict STUB_UNRESOLVED_THREADS=1 "$SFT/bin/run.sh" ENG-408 fix stub/a > "$T/run408.out" 2>&1 || rc=$?
ok "clash precedence: a clash fixStartPending records cause conflict over failed_check, review_finding and conflict" "[ $rc = 0 ] && [ \$(jq '[.fixRounds[] | select(.cause==\"conflict\")] | length' '$F408') = 1 ] && jq -e '(.fixRounds|length)==1 and .fixRounds[0].cause==\"conflict\"' '$F408' >/dev/null && jq -se 'map(select(.event==\"fix_round\" and .cause==\"conflict\")) | length==1' '$SFT/logs/factory.jsonl' >/dev/null"

new_claim ENG-409
F409="$SFT/state/claims/test-app/ENG-409/state.json"
set_pr ENG-409 5
"$SFT/bin/claimctl.sh" set-json ENG-409 fixRounds '[{"pr":5,"cause":"failed_check","head":"def456","dispatch":"old-disp-818","at":"2026-01-01T00:00:00Z"}]'
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_SHOW_STATE=settled WORKER_SHOW_WORKER_STATE=failed STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' "$SFT/bin/run.sh" ENG-409 fix stub/a > "$T/run409.out" 2>&1 || rc=$?
ok "restart precedence: a settled-without-success last round on the same head records cause restart over failed_check" "[ $rc = 0 ] && jq -e '(.fixRounds|length)==2 and .fixRounds[1].cause==\"restart\" and .fixRounds[1].dispatch==\"disp-run-1\"' '$F409' >/dev/null && jq -se 'map(select(.event==\"fix_round\" and .cause==\"restart\")) | length==1' '$SFT/logs/factory.jsonl' >/dev/null"

new_claim ENG-410
F410="$SFT/state/claims/test-app/ENG-410/state.json"
set_pr ENG-410 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' WORKER_OUTCOME_UNKNOWN_RECEIPT_MODELS="stub/a" "$SFT/bin/run.sh" ENG-410 fix stub/a > "$T/run410.out" 2>&1 || rc=$?
ok "an unknown start with a dispatch exits 7 and records one fix round once" "[ $rc = 7 ] && jq -e '.stage==\"fix\" and .dispatchId==\"disp-unknown-1\" and (.fixRounds|length)==1 and .fixRounds[0].cause==\"failed_check\" and .fixRounds[0].dispatch==\"disp-unknown-1\"' '$F410' >/dev/null && jq -se 'map(select(.event==\"fix_round\" and .dispatch==\"disp-unknown-1\")) | length==1' '$SFT/logs/factory.jsonl' >/dev/null"

new_claim ENG-411
F411="$SFT/state/claims/test-app/ENG-411/state.json"
set_pr ENG-411 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' WORKER_UNKNOWN_MODELS="stub/a" "$SFT/bin/run.sh" ENG-411 fix stub/a > "$T/run411.out" 2>&1 || rc=$?
ok "an unknown start without a dispatch exits 7, keeps the mark and records no round yet" "[ $rc = 7 ] && jq -e '.startInProgress.stage==\"fix\" and .startInProgress.cause==\"failed_check\" and .startInProgress.pr==5 and (has(\"fixRounds\")|not)' '$F411' >/dev/null && ! grep -q '\"event\":\"fix_round\"' '$SFT/logs/factory.jsonl'"
WT411="$HOME/orca/workspaces/test-app/eng-411-wt"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(jq -nc --arg w "repo-id::${WT411}" '{ok:true,result:{workers:[{workspace:$w,liveness:"live",dispatchId:"disp-adopt-818"}],scope:{source:"all"},nextCursor:null}}')"
rc=0; STUB_WORKER_LIST="$STUB_WORKER_LIST" "$SFT/bin/run.sh" ENG-411 fix stub/a > "$T/run411-adopt.out" 2>&1 || rc=$?
ok "a later adoption records the fix round once from the mark and starts no worker" "[ $rc = 5 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && jq -e '.stage==\"fix\" and .dispatchId==\"disp-adopt-818\" and (.fixRounds|length)==1 and .fixRounds[0].dispatch==\"disp-adopt-818\" and .fixRounds[0].cause==\"failed_check\" and .fixRounds[0].pr==5' '$F411' >/dev/null && jq -se 'map(select(.event==\"fix_round\" and .dispatch==\"disp-adopt-818\")) | length==1' '$SFT/logs/factory.jsonl' >/dev/null"

new_claim ENG-423
F423="$SFT/state/claims/test-app/ENG-423/state.json"
WT423="$HOME/orca/workspaces/test-app/eng-423-wt"
"$SFT/bin/claimctl.sh" set-json ENG-423 startInProgress "$(jq -nc --arg w "$WT423" --arg at "2026-12-25T17:00:00Z" '{stage:"root-cause",worktree:$w,at:$at,by:"run-ENG-423-1",pr:5,cause:"failed_check",head:"def456"}')"
"$SFT/bin/claimctl.sh" set-field ENG-423 factoryReleaseReason "stage fix made no progress"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
STUB_WORKER_LIST="$(jq -nc --arg w "repo-id::${WT423}" '{ok:true,result:{workers:[{workspace:$w,liveness:"live",dispatchId:"disp-rc-adopt-f11"}],scope:{source:"all"},nextCursor:null}}')"
rc=0; STUB_WORKER_LIST="$STUB_WORKER_LIST" "$SFT/bin/run.sh" ENG-423 fix stub/a > "$T/run423-adopt.out" 2>&1 || rc=$?
ok "DEV-818 F11: a live root-cause adoption in run.sh keeps factoryReleaseReason and records the root-cause try" "[ $rc = 5 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && jq -e '.stage==\"fix\" and .dispatchStage==\"root-cause\" and .dispatchId==\"disp-rc-adopt-f11\" and .factoryReleaseReason==\"stage fix made no progress\" and .rootCause.dispatch==\"disp-rc-adopt-f11\" and (has(\"startInProgress\")|not)' '$F423' >/dev/null"

new_claim ENG-412
F412="$SFT/state/claims/test-app/ENG-412/state.json"
set_pr ENG-412 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_FAIL_MODELS="stub/a stub/b" "$SFT/bin/run.sh" ENG-412 fix stub/a > "$T/run412.out" 2>&1 || rc=$?
ok "a failed start records no fix round and no fix_round line" "[ $rc = 1 ] && jq -e '((.fixRounds // []) | length)==0' '$F412' >/dev/null && ! grep -q '\"event\":\"fix_round\"' '$SFT/logs/factory.jsonl'"

new_claim ENG-413
F413="$SFT/state/claims/test-app/ENG-413/state.json"
set_pr ENG-413 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_DISPATCH_ID=disp-fix-1 "$SFT/bin/run.sh" ENG-413 fix stub/a > "$T/run413-1.out" 2>&1 || rc=$?
ok "DEV-818 rounds: round 1 starts a fix worker and records one round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && jq -e '(.fixRounds|length)==1 and .fixRounds[0].dispatch==\"disp-fix-1\"' '$F413' >/dev/null"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_DISPATCH_ID=disp-fix-2 "$SFT/bin/run.sh" ENG-413 fix stub/a > "$T/run413-2.out" 2>&1 || rc=$?
ok "DEV-818 rounds: round 2 starts a fix worker and records a second round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && jq -e '(.fixRounds|length)==2 and .fixRounds[1].dispatch==\"disp-fix-2\"' '$F413' >/dev/null"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_DISPATCH_ID=disp-rc-1 "$SFT/bin/run.sh" ENG-413 fix stub/a > "$T/run413-3.out" 2>&1 || rc=$?
ok "DEV-818 rounds: the next start uses the first models.escalation model, starts stage root-cause and exits 8" "[ $rc = 8 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && grep -q '^orca orchestration worker-start .* --model esc/a ' '$STUB_LOG' && jq -se 'map(select(.event==\"worker_start\" and .stage==\"root-cause\" and .model==\"esc/a\" and .dispatch==\"disp-rc-1\")) | length==1' '$SFT/logs/factory.jsonl' >/dev/null"
ok "DEV-818 rounds: the root-cause start writes stage fix and dispatchStage root-cause, sets rootCause and records no fix round" "jq -e '.stage==\"fix\" and .dispatchStage==\"root-cause\" and .dispatchId==\"disp-rc-1\" and .rootCause.pr==5 and .rootCause.tries==1 and .rootCause.dispatch==\"disp-rc-1\" and (.fixRounds|length)==2 and (has(\"startInProgress\")|not)' '$F413' >/dev/null && jq -se 'map(select(.event==\"root_cause\" and .dispatch==\"disp-rc-1\" and .pr==5)) | length==1' '$SFT/logs/factory.jsonl' >/dev/null"

printf '## Root cause\n\nThe retry flag was wrong.\n\n## Changed approach\n\nFix the retry flag before the loop.\n' > "$SFT/tmp/ENG-413-root-cause.md"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_SHOW_STATE=settled WORKER_SHOW_WORKER_STATE=succeeded WORKER_DISPATCH_ID=disp-fix-3 "$SFT/bin/run.sh" ENG-413 fix stub/a > "$T/run413-4.out" 2>&1 || rc=$?
ok "DEV-818 note: with a valid note the next start is a fix worker, not root-cause" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && grep -q '^orca orchestration worker-start .* --model stub/a ' '$STUB_LOG' && jq -e '.stage==\"fix\" and .dispatchStage==\"fix\" and .dispatchId==\"disp-fix-3\" and (.fixRounds|length)==3 and .fixRounds[2].dispatch==\"disp-fix-3\"' '$F413' >/dev/null"
ok "DEV-818 note: the accepted note is copied to the claim directory and the fix spec carries it" "[ -f '$SFT/state/claims/test-app/ENG-413/root-cause.md' ] && cmp -s '$SFT/state/claims/test-app/ENG-413/root-cause.md' '$SFT/tmp/ENG-413-root-cause.md' && grep -q 'Fix the retry flag before the loop.' '$SFT/tmp/ENG-413-fix.md' && grep -q 'Follow the changed approach in this note or say why not.' '$SFT/tmp/ENG-413-fix.md'"

new_claim ENG-414
F414="$SFT/state/claims/test-app/ENG-414/state.json"
set_pr ENG-414 5
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_MERGEABLE=conflict WORKER_DISPATCH_ID=disp-c1 "$SFT/bin/run.sh" ENG-414 fix stub/a > "$T/run414-1.out" 2>&1 || rc=$?
rc2=0; STUB_MERGEABLE=conflict WORKER_DISPATCH_ID=disp-c2 "$SFT/bin/run.sh" ENG-414 fix stub/a > "$T/run414-2.out" 2>&1 || rc2=$?
ok "DEV-818 conflict rounds: two conflict rounds start fix workers and record cause conflict" "[ $rc = 0 ] && [ $rc2 = 0 ] && jq -e '(.fixRounds|length)==2 and .fixRounds[0].cause==\"conflict\" and .fixRounds[1].cause==\"conflict\"' '$F414' >/dev/null"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' WORKER_DISPATCH_ID=disp-r1 "$SFT/bin/run.sh" ENG-414 fix stub/a > "$T/run414-3.out" 2>&1 || rc=$?
ok "DEV-818 conflict rounds: one real round after two conflict rounds still starts a fix worker" "[ $rc = 0 ] && jq -e '(.fixRounds|length)==3 and .fixRounds[2].cause==\"failed_check\"' '$F414' >/dev/null"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' WORKER_DISPATCH_ID=disp-r2 "$SFT/bin/run.sh" ENG-414 fix stub/a > "$T/run414-4.out" 2>&1 || rc=$?
ok "DEV-818 conflict rounds: conflict rounds do not count toward the two, so the next non-conflict start is a fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && grep -q '^orca orchestration worker-start .* --model stub/a ' '$STUB_LOG' && jq -e '(has(\"rootCause\")|not) and (.fixRounds|length)==4' '$F414' >/dev/null && ! grep -q '\"event\":\"root_cause\"' '$SFT/logs/factory.jsonl'"

new_claim ENG-415
F415="$SFT/state/claims/test-app/ENG-415/state.json"
set_pr ENG-415 5
"$SFT/bin/claimctl.sh" set-json ENG-415 fixRounds '[{"pr":5,"cause":"failed_check","head":"def456","dispatch":"d1","at":"2026-01-01T00:00:00Z"},{"pr":5,"cause":"review_finding","head":"def456","dispatch":"d2","at":"2026-01-02T00:00:00Z"}]'
printf '## Root cause\n\nStale root cause.\n\n## Changed approach\n\nStale approach.\n' > "$SFT/state/claims/test-app/ENG-415/root-cause.md"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_DISPATCH_ID=disp-rc-a "$SFT/bin/run.sh" ENG-415 fix stub/a > "$T/run415-1.out" 2>&1 || rc=$?
ok "DEV-818 retry: the first root-cause start exits 8 with rootCause tries 1" "[ $rc = 8 ] && jq -e '.rootCause.tries==1 and .rootCause.dispatch==\"disp-rc-a\"' '$F415' >/dev/null"
ok "DEV-818 due: the first root-cause start deletes a stale accepted root-cause note" "[ ! -e '$SFT/state/claims/test-app/ENG-415/root-cause.md' ]"
printf '## Root cause\n\nSomething broke.\n\n## Changed approach\n\n   \n' > "$SFT/tmp/ENG-415-root-cause.md"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_SHOW_STATE=settled WORKER_SHOW_WORKER_STATE=succeeded WORKER_DISPATCH_ID=disp-rc-b "$SFT/bin/run.sh" ENG-415 fix stub/a > "$T/run415-2.out" 2>&1 || rc=$?
ok "DEV-818 retry: a half-empty note retries the root-cause step once and deletes the old note" "[ $rc = 8 ] && jq -e '.rootCause.tries==2 and .rootCause.dispatch==\"disp-rc-b\" and (.fixRounds|length)==2' '$F415' >/dev/null && [ ! -e '$SFT/tmp/ENG-415-root-cause.md' ]"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_SHOW_STATE=settled WORKER_SHOW_WORKER_STATE=succeeded WORKER_DISPATCH_ID=disp-fix-never "$SFT/bin/run.sh" ENG-415 fix stub/a > "$T/run415-3.out" 2>&1 || rc=$?
ok "DEV-818 retry: a missing note on the second try exits 9, starts no worker and gives the reason" "[ $rc = 9 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && grep -q 'ended twice without a written note' '$T/run415-3.out' && jq -e '.rootCause.tries==2 and (.fixRounds|length)==2' '$F415' >/dev/null"

new_claim ENG-416
F416="$SFT/state/claims/test-app/ENG-416/state.json"
set_pr ENG-416 5
"$SFT/bin/claimctl.sh" set-json ENG-416 fixRounds '[{"pr":5,"cause":"failed_check","head":"def456","dispatch":"d1","at":"2026-01-01T00:00:00Z"},{"pr":5,"cause":"failed_check","head":"def456","dispatch":"d2","at":"2026-01-02T00:00:00Z"}]'
"$SFT/bin/claimctl.sh" set-json ENG-416 rootCause '{"pr":5,"tries":1,"dispatch":"disp-rc-live","startedAt":"2026-01-01T00:00:00Z"}'
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_SHOW_STATE=running "$SFT/bin/run.sh" ENG-416 fix stub/a > "$T/run416.out" 2>&1 || rc=$?
ok "DEV-818 busy: a running root-cause worker gives exit 5 and starts nothing" "[ $rc = 5 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && grep -q 'claim busy' '$T/run416.out' && jq -e '(.fixRounds|length)==2 and .rootCause.tries==1' '$F416' >/dev/null"

new_claim ENG-417
F417="$SFT/state/claims/test-app/ENG-417/state.json"
set_pr ENG-417 5
"$SFT/bin/claimctl.sh" set-json ENG-417 fixRounds '[{"pr":5,"cause":"failed_check","head":"def456","dispatch":"d1","at":"2026-01-01T00:00:00Z"},{"pr":5,"cause":"failed_check","head":"def456","dispatch":"d2","at":"2026-01-02T00:00:00Z"}]'
"$SFT/bin/claimctl.sh" set-json ENG-417 rootCause '{"pr":5,"tries":1,"dispatch":"disp-rc-bad","startedAt":"2026-01-01T00:00:00Z"}'
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_SHOW_FAIL_IDS="disp-rc-bad" "$SFT/bin/run.sh" ENG-417 fix stub/a > "$T/run417.out" 2>&1 || rc=$?
ok "DEV-818 busy: an unreadable root-cause worker gives exit 5 and starts nothing" "[ $rc = 5 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && grep -q 'claim busy' '$T/run417.out' && jq -e '(.fixRounds|length)==2 and .rootCause.tries==1' '$F417' >/dev/null"

new_claim ENG-418
F418="$SFT/state/claims/test-app/ENG-418/state.json"
set_pr ENG-418 5
"$SFT/bin/claimctl.sh" set-json ENG-418 fixRounds '[{"pr":5,"cause":"failed_check","head":"def456","dispatch":"d1","at":"2026-01-01T00:00:00Z"},{"pr":5,"cause":"review_finding","head":"def456","dispatch":"d2","at":"2026-01-02T00:00:00Z"}]'
"$SFT/bin/claimctl.sh" set-json ENG-418 rootCause '{"pr":4,"tries":1,"dispatch":"disp-old-rc","startedAt":"2026-01-01T00:00:00Z"}'
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_DISPATCH_ID=disp-rc-new "$SFT/bin/run.sh" ENG-418 fix stub/a > "$T/run418-1.out" 2>&1 || rc=$?
ok "DEV-818 F3: a root-cause try for another pull request resets tries to 1 for the new one" "[ $rc = 8 ] && jq -e '.rootCause.pr==5 and .rootCause.tries==1 and .rootCause.dispatch==\"disp-rc-new\"' '$F418' >/dev/null"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_SHOW_STATE=settled WORKER_SHOW_WORKER_STATE=succeeded WORKER_DISPATCH_ID=disp-rc-new-2 "$SFT/bin/run.sh" ENG-418 fix stub/a > "$T/run418-2.out" 2>&1 || rc=$?
ok "DEV-818 F3: a missing note after one try on the new pull request still starts the second try instead of failing" "[ $rc = 8 ] && jq -e '.rootCause.pr==5 and .rootCause.tries==2 and .rootCause.dispatch==\"disp-rc-new-2\"' '$F418' >/dev/null"

new_claim ENG-419
F419="$SFT/state/claims/test-app/ENG-419/state.json"
set_pr ENG-419 5
"$SFT/bin/claimctl.sh" set-json ENG-419 reviewRounds '{"pr":4,"findings":[{"id":"F9","status":"open","blocking":true}]}'
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; "$SFT/bin/run.sh" ENG-419 fix stub/a > "$T/run419.out" 2>&1 || rc=$?
ok "DEV-818 F4: open findings recorded for another pull request do not make this round a review_finding" "[ $rc = 0 ] && jq -e '.fixRounds[0].cause==\"restart\"' '$F419' >/dev/null"

new_claim ENG-421
F421="$SFT/state/claims/test-app/ENG-421/state.json"
"$SFT/bin/claimctl.sh" set-json ENG-421 reviewRounds '{"pr":4,"findings":[{"id":"F9","status":"open","blocking":true}]}'
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_PR_LIST_JSON='[{"number":5}]' STUB_UNRESOLVED_THREADS=1 "$SFT/bin/run.sh" ENG-421 fix stub/a > "$T/run421.out" 2>&1 || rc=$?
ok "DEV-818 F8: run.sh uses the open pull request, not reviewRounds.pr, and records the round under it" "[ $rc = 0 ] && jq -e '.fixRounds[0].pr==5 and .fixRounds[0].cause==\"review_finding\" and .startInProgress==null' '$F421' >/dev/null && grep -q '^gh pr view 5 ' '$STUB_LOG' && ! grep -q '^gh pr view 4 ' '$STUB_LOG'"

new_claim ENG-422
F422="$SFT/state/claims/test-app/ENG-422/state.json"
"$SFT/bin/claimctl.sh" set-json ENG-422 reviewRounds '{"pr":4,"findings":[]}'
"$SFT/bin/claimctl.sh" set-json ENG-422 fixRounds '[{"pr":5,"cause":"failed_check","head":"def456","dispatch":"d1","at":"2026-01-01T00:00:00Z"},{"pr":5,"cause":"review_finding","head":"def456","dispatch":"d2","at":"2026-01-02T00:00:00Z"}]'
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_PR_LIST_JSON='[{"number":5}]' STUB_UNRESOLVED_THREADS=1 WORKER_DISPATCH_ID=disp-rc-5 "$SFT/bin/run.sh" ENG-422 fix stub/a > "$T/run422.out" 2>&1 || rc=$?
ok "DEV-818 F8: with two rounds recorded for the open pull request, run.sh starts root-cause for it instead of the earlier PR" "[ $rc = 8 ] && jq -e '.rootCause.pr==5 and .rootCause.tries==1 and .rootCause.dispatch==\"disp-rc-5\" and .dispatchStage==\"root-cause\"' '$F422' >/dev/null"

echo "--- DEV-757 F18: a root-cause start clears the fix round record of the earlier round"
new_claim ENG-424
F424="$SFT/state/claims/test-app/ENG-424/state.json"
set_pr ENG-424 5
"$SFT/bin/claimctl.sh" set-json ENG-424 fixRounds '[{"pr":5,"cause":"failed_check","head":"def456","dispatch":"d1","at":"2026-01-01T00:00:00Z"},{"pr":5,"cause":"failed_check","head":"def456","dispatch":"d2","at":"2026-01-02T00:00:00Z"}]'
"$SFT/bin/claimctl.sh" set-field ENG-424 lastFixRoundKind clash
"$SFT/bin/claimctl.sh" set-field ENG-424 lastFixRoundDispatch disp-old-clash
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' WORKER_DISPATCH_ID=disp-rc-f18 "$SFT/bin/run.sh" ENG-424 fix stub/a > "$T/run424.out" 2>&1 || rc=$?
ok "DEV-757 F18: a root-cause start exits 8 and starts the root-cause step" "[ $rc = 8 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .dispatchStage==\"root-cause\" and .dispatchId==\"disp-rc-f18\"' '$F424' >/dev/null"
ok "DEV-757 F18: a root-cause start clears the earlier lastFixRoundKind and lastFixRoundDispatch record" "jq -e '(has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F424' >/dev/null"

cp "$T/pol.before-818" "$SFT/intake-policy.json"

echo "--- DEV-866: review starts decide the scope and restore it on a failed start"
jq '.review.shortReview.enabled=true | .review.shortReview.trialCount=10' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
new_claim ENG-500
W500="$HOME/orca/workspaces/test-app/eng-500-wt"
rm -rf "$W500"; git init -q -b main "$W500"; git -C "$W500" config user.email factory@example.com; git -C "$W500" config user.name "Software Factory"
printf 'base\n' > "$W500/base.sh"; git -C "$W500" add base.sh; git -C "$W500" commit -q -m base
BASE500=$(git -C "$W500" rev-parse HEAD)
printf 'fix\n' >> "$W500/base.sh"; git -C "$W500" add base.sh; git -C "$W500" commit -q -m fix
F500="$SFT/state/claims/test-app/ENG-500/state.json"
"$SFT/bin/claimctl.sh" set-json ENG-500 reviewRounds "$(jq -nc --arg b "$BASE500" '{pr:5,stop:false,findings:[],rounds:[{round:1,verdict:"APPROVED",head:$b}]}')"
"$SFT/bin/claimctl.sh" set-field ENG-500 reviewMode full
"$SFT/bin/claimctl.sh" set-field ENG-500 reviewScopeHead 1111111111111111111111111111111111111111
"$SFT/bin/claimctl.sh" set-field ENG-500 reviewShortBase 2222222222222222222222222222222222222222
"$SFT/bin/claimctl.sh" set-json ENG-500 shortReviewPending '{"head":"3333333333333333333333333333333333333333","shortBase":"2222222222222222222222222222222222222222","verdict":"APPROVED","findingsFile":"/dev/null","at":"2026-01-01T00:00:00Z"}'
BEFORE500=$(jq -c '{reviewMode,reviewScopeHead,reviewShortBase,shortReviewPending}' "$F500")
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_FAIL_MODELS="stub/two" "$SFT/bin/run.sh" ENG-500 review stub/two > "$T/run500.out" 2>&1 || rc=$?
AFTER500=$(jq -c '{reviewMode,reviewScopeHead,reviewShortBase,shortReviewPending}' "$F500")
ok "run.sh review failure: exits 1 and restores the prior review scope fields" "[ $rc = 1 ] && [ '$BEFORE500' = '$AFTER500' ]"

new_claim ENG-501
W501="$HOME/orca/workspaces/test-app/eng-501-wt"
rm -rf "$W501"; git init -q -b main "$W501"; git -C "$W501" config user.email factory@example.com; git -C "$W501" config user.name "Software Factory"
printf 'base\n' > "$W501/base.sh"; git -C "$W501" add base.sh; git -C "$W501" commit -q -m base
BASE501=$(git -C "$W501" rev-parse HEAD)
printf 'fix\n' >> "$W501/base.sh"; git -C "$W501" add base.sh; git -C "$W501" commit -q -m fix
HEAD501=$(git -C "$W501" rev-parse HEAD)
F501="$SFT/state/claims/test-app/ENG-501/state.json"
printf 'short verdict findings\n' > "$T/pending501.md"
"$SFT/bin/claimctl.sh" set-json ENG-501 reviewRounds "$(jq -nc --arg b "$BASE501" '{pr:5,stop:false,findings:[],rounds:[{round:1,verdict:"APPROVED",head:$b}]}')"
"$SFT/bin/claimctl.sh" set-field ENG-501 reviewMode short
"$SFT/bin/claimctl.sh" set-field ENG-501 reviewScopeHead "$BASE501"
"$SFT/bin/claimctl.sh" set-field ENG-501 reviewShortBase "$BASE501"
"$SFT/bin/claimctl.sh" set-json ENG-501 shortReviewPending "$(jq -nc --arg h "$HEAD501" --arg b "$BASE501" --arg f "$T/pending501.md" '{head:$h,shortBase:$b,verdict:"APPROVED",findingsFile:$f,at:"2026-01-01T00:00:00Z"}')"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; "$SFT/bin/run.sh" ENG-501 review stub/a > "$T/run501.out" 2>&1 || rc=$?
WORKERS501=$(grep -c '^orca orchestration worker-start ' "$STUB_LOG")
ok "run.sh review success: calls the scope decision and keeps shortReviewPending for the same head" "[ $rc = 0 ] && jq -e --arg h '$HEAD501' '.reviewMode==\"full\" and .reviewScopeHead==\$h and (has(\"reviewShortBase\")|not) and .shortReviewPending.head==\$h' '$F501' >/dev/null && [ '$WORKERS501' = 1 ]"

new_claim ENG-502
W502="$HOME/orca/workspaces/test-app/eng-502-wt"
rm -rf "$W502"; git init -q -b main "$W502"; git -C "$W502" config user.email factory@example.com; git -C "$W502" config user.name "Software Factory"
printf 'base\n' > "$W502/base.sh"; git -C "$W502" add base.sh; git -C "$W502" commit -q -m base
BASE502=$(git -C "$W502" rev-parse HEAD)
printf 'fix\n' >> "$W502/base.sh"; git -C "$W502" add base.sh; git -C "$W502" commit -q -m fix
HEAD502=$(git -C "$W502" rev-parse HEAD)
F502="$SFT/state/claims/test-app/ENG-502/state.json"
"$SFT/bin/claimctl.sh" set-json ENG-502 reviewRounds "$(jq -nc --arg b "$BASE502" '{pr:5,stop:false,findings:[],rounds:[{round:1,verdict:"APPROVED",head:$b}]}')"
"$SFT/bin/claimctl.sh" set-field ENG-502 reviewMode full
"$SFT/bin/claimctl.sh" set-field ENG-502 reviewScopeHead 1111111111111111111111111111111111111111
"$SFT/bin/claimctl.sh" set-field ENG-502 reviewShortBase 2222222222222222222222222222222222222222
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; WORKER_OUTCOME_UNKNOWN_RECEIPT_MODELS="stub/a" "$SFT/bin/run.sh" ENG-502 review stub/a > "$T/run502.out" 2>&1 || rc=$?
ok "run.sh review uncertain start: exits 7 with the possible dispatch recorded" "[ $rc = 7 ] && jq -e --arg h '$HEAD502' --arg b '$BASE502' '.dispatchId==\"disp-unknown-1\" and .reviewMode==\"short\" and .reviewScopeHead==\$h and .reviewShortBase==\$b' '$F502' >/dev/null"


echo "--- review worker refuses to start while the claim's pull request is a draft, only when draftDuringQa is on"
new_claim ENG-425
set_pr ENG-425 5
"$SFT/bin/claimctl.sh" set-stage ENG-425 review
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_IS_DRAFT=true "$SFT/bin/run.sh" ENG-425 review claude/claude-sonnet-5-6 > "$T/run425-off.out" 2>&1 || rc=$?
ok "review draft guard off: a draft pull request still starts the review worker as before" "[ $rc = 0 ] && ! grep -q 'still a draft' '$T/run425-off.out' && [ \"\$(grep -c '^orca orchestration worker-start ' '$STUB_LOG')\" = 1 ]"
"$SFT/bin/claimctl.sh" set-stage ENG-425 "done" >/dev/null 2>&1 || true
jq '.repositories["Test App"].draftDuringQa=true' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
new_claim ENG-426
F426="$SFT/state/claims/test-app/ENG-426/state.json"
set_pr ENG-426 5
"$SFT/bin/claimctl.sh" set-stage ENG-426 review
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; STUB_IS_DRAFT=true "$SFT/bin/run.sh" ENG-426 review claude/claude-sonnet-5-6 > "$T/run426.out" 2>&1 || rc=$?
ok "review draft guard: run.sh exits 2 with a clear message and starts no worker" "[ $rc = 2 ] && grep -q 'refusing to start a review worker for ENG-426: PR 5 is still a draft' '$T/run426.out' && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
ok "review draft guard: the claim keeps its stage and records no dispatch" "jq -e '.stage==\"review\" and (has(\"dispatchId\")|not) and (has(\"startInProgress\")|not)' '$F426' >/dev/null"
: > "$STUB_LOG"
rc=0; STUB_IS_DRAFT=false "$SFT/bin/run.sh" ENG-426 review claude/claude-sonnet-5-6 > "$T/run426b.out" 2>&1 || rc=$?
ok "review draft guard: a ready pull request starts the review worker as before" "[ $rc = 0 ] && [ \"\$(grep -c '^orca orchestration worker-start ' '$STUB_LOG')\" = 1 ]"
new_claim ENG-427
F427="$SFT/state/claims/test-app/ENG-427/state.json"
set_pr ENG-427 5
"$SFT/bin/claimctl.sh" set-stage ENG-427 review
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; GH_TRY_FAST=1 STUB_IS_DRAFT_FAIL=1 "$SFT/bin/run.sh" ENG-427 review claude/claude-sonnet-5-6 > "$T/run427.out" 2>&1 || rc=$?
ok "unreadable draft status: run.sh exits 5, says it could not tell and starts no worker" "[ $rc = 5 ] && grep -q 'cannot tell whether PR 5 is a draft for ENG-427' '$T/run427.out' && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
ok "unreadable draft status: the claim keeps its stage and records no dispatch" "jq -e '.stage==\"review\" and (has(\"dispatchId\")|not) and (has(\"startInProgress\")|not)' '$F427' >/dev/null"
jq 'del(.repositories["Test App"].draftDuringQa)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"

echo "--- DEV-904: script starts clear the inherited session id and failed starts are recorded"
new_claim ENG-901
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; env ORCA_AGENT_SESSION_ID=session-1 ORCA_TERMINAL_HANDLE=term_runner FACTORY_SCRIPT_START=1 "$SFT/bin/run.sh" ENG-901 dev stub/model > "$T/run901.out" 2>&1 || rc=$?
ok "DEV-904 script start: run.sh exits 0 with ORCA_AGENT_SESSION_ID set" "[ $rc = 0 ]"
ok "DEV-904 script start: sends --from term_runner and the stub saw the session id unset" "grep -q '^orca orchestration worker-start .* --from term_runner ' '$STUB_LOG' && grep -qx 'worker-start-env unset' '$STUB_LOG' && ! grep -q 'consumer_fenced' '$T/run901.out'"
ok "DEV-904 script start: records the new dispatch on the claim" "jq -e '.dispatchId==\"disp-run-1\"' '$SFT/state/claims/test-app/ENG-901/state.json' >/dev/null"

new_claim ENG-902
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; env -u ORCA_TERMINAL_HANDLE -u FACTORY_SCRIPT_START ORCA_AGENT_SESSION_ID=session-1 "$SFT/bin/run.sh" ENG-902 dev stub/model > "$T/run902.out" 2>&1 || rc=$?
ok "DEV-904 chat start: run.sh exits 0 with the session id kept" "[ $rc = 0 ]"
ok "DEV-904 chat start: sends no --from and the stub saw session-1" "grep -q '^orca orchestration worker-start ' '$STUB_LOG' && ! grep -q '^orca orchestration worker-start .*--from' '$STUB_LOG' && grep -qx 'worker-start-env session-1' '$STUB_LOG'"

new_claim ENG-903
FF3="$T/start-failures-903"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
rc=0; FACTORY_START_FAILURES="$FF3" WORKER_FAIL_MODELS="stub/model" "$SFT/bin/run.sh" ENG-903 dev stub/model > "$T/run903.out" 2>&1 || rc=$?
ok "DEV-904 failed start: run.sh exits 1 and records one line with key, stage, exit code and reason" "[ $rc = 1 ] && [ \$(wc -l < '$FF3' | tr -d ' ') = 1 ] && grep -qxF 'ENG-903 dev: worker did not start (run.sh exit 1): clear start error for stub/model' '$FF3'"

"$SFT/bin/claimctl.sh" claim ENG-904 || exit 1
FF4="$T/start-failures-904"
rc=0; FACTORY_START_FAILURES="$FF4" "$SFT/bin/run.sh" ENG-904 dev stub/model > "$T/run904.out" 2>&1 || rc=$?
ok "DEV-904 missing worktree: run.sh exits 1 and records one line" "[ $rc = 1 ] && [ \$(wc -l < '$FF4' | tr -d ' ') = 1 ] && grep -qxF 'ENG-904 dev: worker did not start (run.sh exit 1)' '$FF4' && [ ! -d '$SFT/state/locks/claim-test-app-ENG-904' ]"

new_claim ENG-905
FF5="$T/start-failures-905"
rc=0; FACTORY_START_FAILURES="$FF5" "$SFT/bin/run.sh" ENG-905 dev stub/model > "$T/run905.out" 2>&1 || rc=$?
ok "DEV-904 started result: no failure line" "[ $rc = 0 ] && [ ! -s '$FF5' ]"

new_claim ENG-906
FF6="$T/start-failures-906"
"$SFT/bin/claimctl.sh" lock ENG-906 || exit 1
rc=0; FACTORY_START_FAILURES="$FF6" "$SFT/bin/run.sh" ENG-906 dev stub/model > "$T/run906.out" 2>&1 || rc=$?
"$SFT/bin/claimctl.sh" unlock ENG-906 >/dev/null 2>&1 || true
ok "DEV-904 busy result (5): no failure line" "[ $rc = 5 ] && [ ! -s '$FF6' ]"

new_claim ENG-907
FF7="$T/start-failures-907"
rc=0; FACTORY_START_FAILURES="$FF7" WORKER_UNKNOWN_MODELS="stub/model" "$SFT/bin/run.sh" ENG-907 dev stub/model > "$T/run907.out" 2>&1 || rc=$?
ok "DEV-904 unknown result (7): no failure line" "[ $rc = 7 ] && [ ! -s '$FF7' ]"

new_claim ENG-908
rc=0; env -u FACTORY_START_FAILURES WORKER_FAIL_MODELS="stub/model" "$SFT/bin/run.sh" ENG-908 dev stub/model > "$T/run908.out" 2>&1 || rc=$?
ok "DEV-904 unset FACTORY_START_FAILURES: same exit 1 and the claim lock is released" "[ $rc = 1 ] && [ ! -d '$SFT/state/locks/claim-test-app-ENG-908' ]"

new_claim ENG-909
rc=0; FACTORY_START_FAILURES="$T/no-such-dir/start-failures" WORKER_FAIL_MODELS="stub/model" "$SFT/bin/run.sh" ENG-909 dev stub/model > "$T/run909.out" 2>&1 || rc=$?
ok "DEV-904 unwritable FACTORY_START_FAILURES: same exit 1 and the claim lock is released" "[ $rc = 1 ] && [ ! -d '$SFT/state/locks/claim-test-app-ENG-909' ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
