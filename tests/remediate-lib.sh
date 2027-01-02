#!/bin/bash
# shellcheck disable=SC2034
# tests/remediate-lib.sh [not a suite; sourced by tests/remediate-*-suite.sh]
# Shared stubs, fixture, assertions and helpers for the remediate suite files. Each suite sets D to the repository root
# and sources this file, so every tests/remediate-*-suite.sh file can run on its own.
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-remediate-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
. "$(dirname "$0")/portable.sh" || exit 2
mkdir -p "$T/home" "$T/stub" "$T/log"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SFT="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
JQEXPR=""; _prev=""
for _a in "$@"; do [ "$_prev" = "--jq" ] && JQEXPR="$_a"; _prev="$_a"; done
lbl_init() { [ -f "$STUB_LABELS_FILE" ] || : > "$STUB_LABELS_FILE"; }
case "$*" in
  "auth status") exit 0;;
  "api user "*) echo "${STUB_WHOAMI:-factory-bot}"; exit 0;;
  "api repos/acme/test-app/actions/runs?head_sha="*" --paginate --jq "*)
    sha=${2#*head_sha=}; sha=${sha%%&*}
    if [ -n "${STUB_ACTIONS_DIR:-}" ]; then
      [ -f "$STUB_ACTIONS_DIR/runs-$sha.fail" ] && { echo "gh: stub commit runs failure" >&2; exit 1; }
      if [ -f "$STUB_ACTIONS_DIR/runs-$sha.raw" ]; then
        if [ -n "$JQEXPR" ]; then jq -c "$JQEXPR" < "$STUB_ACTIONS_DIR/runs-$sha.raw"; else cat "$STUB_ACTIONS_DIR/runs-$sha.raw"; fi
        exit $?
      fi
    fi
    exit 0;;
  "api repos/acme/test-app/actions/runs/"*"/jobs?per_page=100 --paginate --jq "*)
    rest=${2#repos/acme/test-app/actions/runs/}; rid=${rest%%/jobs*}
    if [ -n "${STUB_ACTIONS_DIR:-}" ]; then
      [ -f "$STUB_ACTIONS_DIR/run-jobs-$rid.fail" ] && { echo "gh: stub run jobs failure" >&2; exit 1; }
      if [ -f "$STUB_ACTIONS_DIR/run-jobs-$rid.raw" ]; then
        if [ -n "$JQEXPR" ]; then jq -c "$JQEXPR" < "$STUB_ACTIONS_DIR/run-jobs-$rid.raw"; else cat "$STUB_ACTIONS_DIR/run-jobs-$rid.raw"; fi
        exit $?
      fi
    fi
    exit 0;;
  "api --allow-escape-sequences repos/acme/test-app/actions/jobs/"*"/logs")
    ep=""; for _arg in "$@"; do case "$_arg" in repos/acme/test-app/actions/jobs/*/logs) ep=$_arg;; esac; done
    rest=${ep#repos/acme/test-app/actions/jobs/}; jid=${rest%/logs}
    if [ -n "${STUB_ACTIONS_DIR:-}" ] && [ -f "$STUB_ACTIONS_DIR/job-log-$jid.txt" ]; then cat "$STUB_ACTIONS_DIR/job-log-$jid.txt"; exit 0; fi
    exit 0;;
  "api repos/acme/test-app/actions/jobs/"*"/logs")
    ep=""; for _arg in "$@"; do case "$_arg" in repos/acme/test-app/actions/jobs/*/logs) ep=$_arg;; esac; done
    rest=${ep#repos/acme/test-app/actions/jobs/}; jid=${rest%/logs}
    if [ -n "${STUB_ACTIONS_DIR:-}" ] && [ -f "$STUB_ACTIONS_DIR/job-log-$jid.txt" ]; then cat "$STUB_ACTIONS_DIR/job-log-$jid.txt"; exit 0; fi
    exit 0;;
  "api -X POST repos/acme/test-app/actions/runs/"*"/rerun-failed-jobs")
    rest=${4#repos/acme/test-app/actions/runs/}; rid=${rest%/rerun-failed-jobs}
    echo "$rid" >> "$STUB_RERUN_LOG"
    echo '{}'; exit 0;;
  "api repos/acme/test-app/actions/runs/"*)
    rid=${2#repos/acme/test-app/actions/runs/}; rid=${rid%%/*}
    if [ -n "${STUB_ACTIONS_DIR:-}" ] && [ -n "$rid" ]; then
      if [ -f "$STUB_ACTIONS_DIR/run-detail-$rid.fail" ]; then echo "gh: stub run detail failure" >&2; exit 1; fi
      if compgen -G "$STUB_ACTIONS_DIR/run-detail-$rid*.json" >/dev/null 2>&1; then
        n=$(cat "$STUB_ACTIONS_DIR/run-detail-$rid.count" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$STUB_ACTIONS_DIR/run-detail-$rid.count"
        f="$STUB_ACTIONS_DIR/run-detail-$rid-$n.json"; [ -f "$f" ] || f="$STUB_ACTIONS_DIR/run-detail-$rid.json"
        if [ -f "$f" ]; then cat "$f"; exit 0; fi
      fi
    fi
    exit 0;;
  "api repos/acme/test-app/commits/"*"/status")
    [ -n "${STUB_COMMIT_STATUS_JSON:-}" ] && printf '%s\n' "$STUB_COMMIT_STATUS_JSON"
    exit 0;;
  "pr list --repo "*)
    [ "${STUB_PRLIST_NOISE:-0}" = 1 ] && echo "hint: gh detected an AI agent" >&2
    [ "${STUB_PRLIST_FAIL:-0}" = 1 ] && { echo "gh: simulated pull request list failure" >&2; exit 1; }
    cat "${STUB_PRLIST_FILE:-/dev/null}" 2>/dev/null || echo '[]'
    exit 0;;
  "api graphql"*)
    if [ -n "${STUB_THREADS_FAIL_NTH:-}" ]; then
      cnt_file="$STUB_FAIL_ONCE_DIR/threads-calls"
      n=$(( $(cat "$cnt_file" 2>/dev/null || echo 0) + 1 ))
      echo "$n" > "$cnt_file"
      if [ "$n" = "$STUB_THREADS_FAIL_NTH" ]; then echo "gh: simulated graphql failure on call $n" >&2; exit 1; fi
    fi
    [ "${STUB_THREADS_FAIL:-0}" = 1 ] && { echo "gh: simulated graphql failure" >&2; exit 1; }
    echo "${STUB_UNRESOLVED_THREADS:-0}"; exit 0;;
  "api "*"/pulls/"*"/reviews "*)
    [ "${STUB_REVIEWS_FAIL:-0}" = 1 ] && { echo "gh: simulated reviews failure" >&2; exit 1; }
    # Mirrors the real gh --jq filter: one JSON object per line per review, nothing at all when there are none.
    if [ -n "$STUB_LATEST_REVIEWS_JSON" ]; then
      printf '%s' "$STUB_LATEST_REVIEWS_JSON" | jq -c '.[] | {login, state, at: (.at // "2026-01-01T00:00:00Z")}'
    fi
    exit 0;;
  *"--json labels "*)
    [ "${STUB_PR_LABELS_FAIL:-0}" = 1 ] && exit 1
    lbl_init
    lf="$STUB_LABELS_FILE"
    case "$*" in
      "pr view 5 "*) [ -n "${STUB_PR_5_LABELS_FILE:-}" ] && lf="$STUB_PR_5_LABELS_FILE";;
      "pr view 6 "*) [ -n "${STUB_PR_6_LABELS_FILE:-}" ] && lf="$STUB_PR_6_LABELS_FILE";;
    esac
    if [ -s "$lf" ]; then printf '{"labels":%s}\n' "$(jq -Rn '[inputs]' < "$lf")"; else printf '{"labels":[]}\n'; fi
    exit 0;;
  *"--json headRefOid"*) printf '{"headSha":"%s"}\n' "${STUB_HEAD_SHA:-def456}"; exit 0;;
  *"--json isDraft"*)
    [ "${STUB_IS_DRAFT_FAIL:-0}" = 1 ] && { echo "gh: simulated draft status read failure" >&2; exit 1; }
    printf '{"isDraft":%s}\n' "${STUB_IS_DRAFT:-false}"; exit 0;;
  *"--json state "*) printf '{"state":"%s"}\n' "${STUB_PR_STATE:-open}"; exit 0;;
  *"--json statusCheckRollup"*)
    [ "${STUB_CHECKS_FAIL:-0}" = 1 ] && { echo "gh: simulated checks read failure" >&2; exit 1; }
    if [ -n "${STUB_CHECKS_JSON:-}" ]; then printf '%s\n' "$STUB_CHECKS_JSON"
    else printf '[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]\n'; fi
    exit 0;;
  *"--json mergeStateStatus,mergeable"*)
    [ "${STUB_MERGEABLE_FAIL:-0}" = 1 ] && { echo "gh: simulated mergeable read failure" >&2; exit 1; }
    printf '{"mergeable":"%s"}\n' "${STUB_MERGEABLE:-clean}"
    exit 0;;
  "pr diff"*) echo "${STUB_DIFF_TEXT:-diff --git a b}"; exit 0;;
  "api -H"*"compare/"*)
    [ "${STUB_COMPARE_OK:-0}" = 1 ] || exit 1
    case "$*" in
      *"compare/main...${STUB_GREEN_HEAD:-greenhead}"*) printf '%s\n' "${STUB_OLD_DIFF:-diff --git a b}";;
      *"compare/main...${STUB_NEW_HEAD:-def456}"*) printf '%s\n' "${STUB_NEW_DIFF:-diff --git a b}";;
      *) printf '%s\n' "${STUB_BASE_DIFF:-diff --git a b}";;
    esac
    exit 0;;
  "api repos/"*"/compare/"*"--jq .merge_base_commit.sha"*)
    [ "${STUB_COMPARE_OK:-0}" = 1 ] || exit 1
    case "$*" in
      *"compare/main...${STUB_GREEN_HEAD:-greenhead}"*) printf '%s\n' "${STUB_GREEN_MB:-greenmb}";;
      *"compare/main...${STUB_NEW_HEAD:-def456}"*) printf '%s\n' "${STUB_NEW_MB:-newmb}";;
      *) printf '%s\n' "${STUB_MERGE_BASE:-mb}";;
    esac
    exit 0;;
  "api repos/"*"/compare/"*"--jq .files"*)
    [ "${STUB_COMPARE_OK:-0}" = 1 ] || exit 1
    exit 0;;
  "api repos/"*"/compare/"*) exit 1;;
  "api repos/"*"/issues/"*"/comments"*)
    [ -n "${STUB_COMMENTS_FILE:-}" ] && [ -f "$STUB_COMMENTS_FILE" ] && cat "$STUB_COMMENTS_FILE"
    exit 0;;
  "label list "*) exit 0;;
  "label create"*) exit 0;;
  "pr comment"*)
    prev=""; mode=""; body=""
    for a in "$@"; do
      case "$prev" in
        --body-file) mode=file; body=$a;;
        --body) mode=text; body=$a;;
      esac
      prev=$a
    done
    if [ -n "$body" ] && [ -n "${STUB_COMMENTS_FILE:-}" ]; then
      if [ "$mode" = file ]; then txt=$(cat "$body" 2>/dev/null); else txt=$body; fi
      jq -cn --arg b "$txt" '{id:1, author:"factory-bot", authorIsBot:true, body:$b, createdAt:"2026-01-01T00:00:00Z"}' >> "$STUB_COMMENTS_FILE"
    fi
    exit 0;;
  "pr edit"*)
    lbl_init
    args="$*"
    has_add=0; has_remove=0
    case "$args" in *"--add-label "*) has_add=1;; esac
    case "$args" in *"--remove-label "*) has_remove=1;; esac
    [ "$has_remove" = 1 ] && [ "${STUB_PR_LABEL_REMOVE_FAIL:-0}" = 1 ] && exit 1
    if [ "$has_remove" = 1 ] && [ -n "${STUB_PR_LABEL_REMOVE_FAIL_PR:-}" ]; then
      case "$args" in *"pr edit ${STUB_PR_LABEL_REMOVE_FAIL_PR} "*) exit 1;; esac
    fi
    if [ "$has_remove" = 1 ] && [ -n "${STUB_PR_LABEL_REMOVE_FAIL_COUNT_PR:-}" ] && [ -n "${STUB_PR_LABEL_REMOVE_FAIL_COUNT:-}" ]; then
      case "$args" in
        *"pr edit ${STUB_PR_LABEL_REMOVE_FAIL_COUNT_PR} "*)
          count_file="$STUB_FAIL_ONCE_DIR/count-${STUB_PR_LABEL_REMOVE_FAIL_COUNT_PR}"
          count_now=$(cat "$count_file" 2>/dev/null || echo 0)
          if [ "$count_now" -lt "$STUB_PR_LABEL_REMOVE_FAIL_COUNT" ]; then
            echo $((count_now + 1)) > "$count_file"
            exit 1
          fi;;
      esac
    fi
    if [ "$has_add" = 1 ] && [ "$has_remove" = 1 ]; then
      add_name=$(expr "$args" : '.*--add-label \([^ ]*\)')
      rm_name=$(expr "$args" : '.*--remove-label \([^ ]*\)')
      grep -vx -- "$rm_name" "$STUB_LABELS_FILE" > "$STUB_LABELS_FILE.tmp" || true
      mv "$STUB_LABELS_FILE.tmp" "$STUB_LABELS_FILE"
      grep -qx -- "$add_name" "$STUB_LABELS_FILE" || printf '%s\n' "$add_name" >> "$STUB_LABELS_FILE"
    elif [ "$has_remove" = 1 ]; then
      name=${args##*--remove-label }
      grep -vx -- "$name" "$STUB_LABELS_FILE" > "$STUB_LABELS_FILE.tmp" || true
      mv "$STUB_LABELS_FILE.tmp" "$STUB_LABELS_FILE"
    elif [ "$has_add" = 1 ]; then
      name=${args##*--add-label }
      grep -qx -- "$name" "$STUB_LABELS_FILE" || printf '%s\n' "$name" >> "$STUB_LABELS_FILE"
    fi
    exit 0;;
esac
exit 0
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear label")
    [ "${STUB_LINEAR_LABEL_FAIL:-0}" = 1 ] && exit 1
    exit 0;;
  "linear comment")
    [ "${STUB_LINEAR_COMMENT_FAIL:-0}" = 1 ] && exit 1
    exit 0;;
  "linear issue")
    [ "${STUB_LINEAR_FAIL:-0}" = 1 ] && exit 1
    if [ -n "${STUB_LINEAR_RAW:-}" ]; then printf '%s\n' "$STUB_LINEAR_RAW"; exit 0; fi
    ST="${STUB_LINEAR_STATE-In Progress}"
    STATE_JSON="\"state\":{\"name\":\"$ST\"}"
    [ "${STUB_LINEAR_STATE_MISSING:-0}" = 1 ] && STATE_JSON='"state":null'
    echo "{\"result\":{\"issue\":{\"identifier\":\"ENG-1\",\"title\":\"Fix the thing that needs fixing\",\"description\":\"A description long enough to pass bin/stage.sh's own text length check for the fix stage spec.\",\"labels\":$(cat "${STUB_LINEAR_LABELS_FILE:-/dev/null}" 2>/dev/null || echo '[]'),$STATE_JSON}}}"
    exit 0;;
  "terminal show") echo '{"ok":true,"result":{"terminal":{"handle":"term_r","connected":true,"writable":true}}}'; exit 0;;
  "terminal create") echo '{"ok":true,"result":{"terminal":{"handle":"term_r"}}}'; exit 0;;
  "worktree create") mkdir -p "$HOME/orca/workspaces/test-app/eng-1-work"; exit 0;;
  "orchestration send") echo '{"ok":true,"result":{"messageId":"msg-1","chatId":"chat-1"}}'; exit 0;;
  "bot chats") echo '{"ok":true,"result":{"chats":[]}}'; exit 0;;
  "orchestration worker-start")
    if [ -n "${STUB_WORKER_START_RAW:-}" ]; then printf '%s\n' "$STUB_WORKER_START_RAW"; exit "${STUB_WORKER_START_RC:-1}"; fi
    [ -n "$STUB_WORKER_STARTED_FILE" ] && touch "$STUB_WORKER_STARTED_FILE"
    echo "{\"ok\":true,\"result\":{\"dispatchId\":\"${STUB_WORKER_DISPATCH_ID:-disp-1}\"}}"; exit 0;;
  "orchestration worker-list")
    echo "worker-list-env ${ORCA_AGENT_SESSION_ID:-unset}" >> "$STUB_LOG"
    [ "${STUB_WORKER_LIST_FAIL:-0}" = 1 ] && exit 1
    [ "${STUB_WORKER_LIST_EMPTY:-0}" = 1 ] && exit 0
    if [ "${STUB_WORKER_LIST_RAW+set}" = set ]; then printf '%s\n' "$STUB_WORKER_LIST_RAW"; exit 0; fi
    if [ -n "${STUB_WORKER_LIST:-}" ]; then printf '%s\n' "$STUB_WORKER_LIST"; exit 0; fi
    printf '{"ok":true,"result":{"workers":[],"scope":{"source":"all"},"nextCursor":null}}\n';;
  "orchestration worker-show")
    # A dispatch this run just started has not settled yet, the same as the real worker: it is still
    # running in the background, which is what stops a second pull request on the same ticket from
    # also starting a worker in the same sweep.
    d=""; shift 2
    while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
    case " ${STUB_WORKER_SHOW_FAIL_IDS:-} " in *" $d "*) echo "simulated worker-show failure for $d" >&2; exit 1;; esac
    case " ${STUB_WORKER_GONE_IDS:-} " in *" $d "*) printf '{"ok":false,"error":{"code":"dispatch_not_found","message":"dispatch not found"}}\n'; exit 1;; esac
    [ "${STUB_WORKER_SHOW_FAIL:-0}" = 1 ] && exit 1
    if [ -n "${STUB_WORKER_SHOW_FAIL_AFTER:-}" ]; then
      cnt_file="$STUB_FAIL_ONCE_DIR/worker-show-calls"
      n=$(( $(cat "$cnt_file" 2>/dev/null || echo 0) + 1 ))
      echo "$n" > "$cnt_file"
      [ "$n" -gt "$STUB_WORKER_SHOW_FAIL_AFTER" ] && exit 1
    fi
    for pair in ${STUB_HANDOVER_MAP:-}; do
      if [ "${pair%%=*}" = "$d" ]; then
        to=${pair#*=}
        comp=""
        for cp in ${STUB_HANDOVER_COMPLETED:-}; do
          if [ "${cp%%=*}" = "$d" ]; then comp=${cp#*=}; fi
        done
        if [ -n "$comp" ]; then
          printf '{"ok":true,"result":{"stage":"settled","state":"succeeded","worker":{"state":"succeeded","stage":"settled"},"dispatch":{"status":"completed","completedAt":"%s"},"projection":{"stage":{"detail":"settled"},"liveness":{"verdict":"exited"}},"handedOnTo":"%s"}}\n' "$comp" "$to"
        else
          printf '{"ok":true,"result":{"stage":"settled","state":"succeeded","worker":{"state":"succeeded","stage":"settled"},"projection":{"stage":{"detail":"settled"},"liveness":{"verdict":"exited"}},"handedOnTo":"%s"}}\n' "$to"
        fi
        exit 0
      fi
    done
    case " ${STUB_HANDOVER_LIVE:-} " in
      *" $d "*)
        now_ms=$(( $(date +%s) * 1000 ))
        printf '{"ok":true,"result":{"stage":"running","dispatch":{"status":"dispatched"},"worker":{"state":"running","stage":"running"},"projection":{"stage":{"detail":"running","activity":"working"},"liveness":{"verdict":"live"},"evidence":{"lastObservedAt":%s}}}}\n' "$now_ms"
        exit 0;;
    esac
    if [ "${STUB_WORKER_LIVE:-0}" = 1 ] || { [ -n "$STUB_WORKER_STARTED_FILE" ] && [ -f "$STUB_WORKER_STARTED_FILE" ]; }; then
      echo '{"ok":true,"result":{"stage":"running"}}'
    elif [ -n "${STUB_WORKER_SHOW_STATE:-}" ]; then
      if [ -n "${STUB_WORKER_SHOW_COMPLETED:-}" ]; then
        printf '{"ok":true,"result":{"stage":"settled","state":"%s","dispatch":{"completedAt":"%s"}}}\n' "$STUB_WORKER_SHOW_STATE" "$STUB_WORKER_SHOW_COMPLETED"
      else
        printf '{"ok":true,"result":{"stage":"settled","state":"%s"}}\n' "$STUB_WORKER_SHOW_STATE"
      fi
    else
      echo '{"ok":true,"result":{"stage":"settled"}}'
    fi
    exit 0;;
esac
exit 0
EOS
chmod +x "$T/stub/"*
export STUB_LOG="$T/log/calls" STUB_LABELS_FILE="$T/labels" STUB_PRLIST_FILE="$T/prlist.json" STUB_LINEAR_LABELS_FILE="$T/linear-labels.json" STUB_WORKER_STARTED_FILE="$T/worker-started" STUB_COMMENTS_FILE="$T/comments" STUB_FAIL_ONCE_DIR="$T/once" STUB_ACTIONS_DIR="$T/actions" STUB_RERUN_LOG="$T/log/rerun"
mkdir -p "$STUB_FAIL_ONCE_DIR"

git_init_fast "$T/co"
git -C "$T/co" -c user.email=factory@example.com -c user.name="Software Factory" commit -q --allow-empty -m init
git init -q --bare -b main "$T/origin.git"
git -C "$T/co" remote add origin "$T/origin.git"
git -C "$T/co" push -q origin main

env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=acme-ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/log/init" 2>&1; rc=$?
jq '.enabled=true | .models |= with_entries(.value=["stub/a","stub/b"]) | .limits.maxRemediationAttempts=2 | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
F="$SFT/state/claims/test-app/ENG-1/state.json"
mkdir -p "$HOME/orca/workspaces/test-app/eng-1-work"

claim() { # STAGE [ATTEMPTS]
  mkdir -p "$(dirname "$F")"
  jq -n --arg s "$1" --arg a "${2:-0}" --arg n "2020-01-01T00:00:00Z" \
    '{issue:"ENG-1",repo:"acme/test-app",owner:"factory-lead",startedAt:$n,attempts:($a|tonumber),stage:$s,stageStartedAt:$n,updatedAt:$n}' > "$F"
  "$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
  "$SFT/bin/lock.sh" release pr-6 >/dev/null 2>&1
}
prlist() { # JSON (array of entries)
  printf '%s\n' "$1" > "$T/prlist.json"
}
entry() { # NUMBER BRANCH LABELS_JSON MERGEABLE [HEAD]
  local h=""
  [ -n "${5:-}" ] && h=",\"headSha\":\"$5\""
  printf '{"number":%s,"headBranch":"%s","labels":%s,"mergeable":"%s","title":"t"%s}\n' "$1" "$2" "$3" "$4" "$h"
}
reset_env() {
  : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"; : > "$STUB_COMMENTS_FILE"
  rm -f "$STUB_WORKER_STARTED_FILE"
  rm -rf "$STUB_FAIL_ONCE_DIR"; mkdir -p "$STUB_FAIL_ONCE_DIR"
}
run() { reset_env; GH_TRY_FAST=1 "$SFT/bin/remediate.sh" > "$T/log/out" 2>&1 </dev/null; echo $?; }
run_dry() { reset_env; GH_TRY_FAST=1 "$SFT/bin/remediate.sh" --dry > "$T/log/out" 2>&1 </dev/null; echo $?; }
run_keep_comments() { : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"; rm -f "$STUB_WORKER_STARTED_FILE"; GH_TRY_FAST=1 "$SFT/bin/remediate.sh" > "$T/log/out" 2>&1 </dev/null; echo $?; }

f17_rounds() { # FINDINGS_JSON_ARRAY ROUNDS_JSON_ARRAY -> the reviewRounds object
  jq -nc --argjson f "$1" --argjson r "$2" '{pr:5,stop:false,ownerQuestionAt:null,findings:$f,rounds:$r}'
}
mkdir -p "$T/recstub"
cat > "$T/recstub/gh" <<'EOS'
#!/bin/bash
echo "recgh $*" >> "$STUB_LOG"
case "$*" in
  "auth status") echo "Logged in"; exit 0;;
  "pr list "*) printf '[{"number":5,"state":"open","title":"fix: recover","headSha":"deadbeef"}]\n'; exit 0;;
esac
exit 0
EOS
cat > "$T/recstub/orca" <<'EOS'
#!/bin/bash
echo "recorca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear issue") echo '{"result":{"issue":{"identifier":"ENG-1","title":"Fix the thing that needs fixing","labels":[],"state":{"name":"In Progress"}}}}';;
  "orchestration worker-show")
    d=""; shift 2
    while [ $# -gt 0 ]; do case "$1" in --dispatch) d=$2; shift;; esac; shift; done
    echo '{"ok":true,"result":{"stage":"settled"}}';;
  "orchestration worker-list")
    if [ -n "${STUB_WORKER_LIST:-}" ]; then printf '%s\n' "$STUB_WORKER_LIST"; exit 0; fi
    if [ "${STUB_WORKER_LIST_RAW+set}" = set ]; then printf '%s\n' "$STUB_WORKER_LIST_RAW"; exit 0; fi
    printf '{"ok":true,"result":{"workers":[],"scope":{"source":"all"},"nextCursor":null}}\n';;
esac
exit 0
EOS
chmod +x "$T/recstub/gh" "$T/recstub/orca"
F17_FINDING_ANSWERED=$(jq -nc '{id:"F1",blocking:true,text:"f one",note:null,whyMissed:null,firstRound:1,lastRound:1,status:"open",answer:"not fixed - out of scope",rounds:[1]}')
F17_ROUND_1=$(jq -nc '{round:1,verdict:"CHANGES_REQUESTED",head:"def456",at:"2020-01-01T00:00:00Z",count:1,blocking:1,new:1,repeated:0,ids:["F1"]}')
F17_UNANSWERED=$(jq -nc '{id:"F1",blocking:true,text:"f one",note:null,whyMissed:null,firstRound:1,lastRound:1,status:"open",answer:null,rounds:[1]}')
F17_STALE=$(jq -nc '{id:"F1",blocking:false,text:"an older finding not restated this round",note:null,whyMissed:null,firstRound:1,lastRound:1,status:"open",answer:"not fixed - deferred",rounds:[1]}')
F17_FRESH_UNANSWERED=$(jq -nc '{id:"F2",blocking:true,text:"a new finding this round",note:null,whyMissed:null,firstRound:2,lastRound:2,status:"open",answer:null,rounds:[2]}')
F17_ROUND_2=$(jq -nc '{round:2,verdict:"CHANGES_REQUESTED",head:"def456",at:"2020-01-02T00:00:00Z",count:1,blocking:1,new:1,repeated:0,ids:["F2"]}')
CR_TOKEN=$(jq -cn '{login:"alice",state:"CHANGES_REQUESTED",at:"2026-01-01T00:00:00Z",id:""}' | shasum -a 256 | cut -c1-16)
rem_row() { # WORKSPACE LIVENESS DISPATCH
  jq -nc --arg w "$1" --arg l "$2" --arg d "$3" '{workspace:$w,liveness:$l,dispatchId:$d,terminalState:"active"}'
}
rem_list() { # ROWS_JSON [SCOPE] [NEXTCURSOR_JSON]
  jq -nc --argjson rows "$1" --arg scope "${2:-all}" --argjson next "${3:-null}" \
    '{ok:true,result:{workers:$rows,scope:{source:$scope},nextCursor:$next}}'
}
finish_clash_claim() { # REVIEW_APPROVED [HEAD]
  claim fix 3
  jq --argjson ap "${1:-false}" --arg h "${2:-}" '
    .clashRounds=1 | .dispatchId="disp-clash-done" | .dispatchStage="fix" |
    .lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-clash-done" |
    .reviewApproved=$ap |
    (if $h != "" then .reviewPostedHead=$h else del(.reviewPostedHead) end)
  ' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  rm -f "$STUB_LINEAR_LABELS_FILE"
}
stale_clash_claim() { # EXTRA_JQ
  finish_clash_claim false
  jq '.prNumber=5 | .awaitingDiffSha="oldsha0000000000"'"${1:+ | }${1:-}" "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  printf 'merge-approved\n' > "$STUB_LABELS_FILE"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
}
post_review_verdict() { # ROUTE: post the real factory review verdict for head def456
  local route=$1 pfx="verdict-$1"
  printf 'No findings.\n' > "$T/$pfx-review.md"
  printf 'QA: PASS\nAC1: verified\n' > "$T/$pfx-qa.md"
  STUB_HEAD_SHA=def456 STUB_DIFF_TEXT='diff --git a b' "$SFT/bin/review-comment.sh" ENG-1 5 APPROVED "$T/$pfx-review.md" "$T/$pfx-qa.md" stub/a qa-model > "$T/log/$pfx.out" 2>&1
  if [ "$route" = bot ]; then
    "$SFT/bin/claimctl.sh" set-field ENG-1 botReplyAt "$(date -u +%FT%TZ)"
    "$SFT/bin/claimctl.sh" set-field ENG-1 botVerdict APPROVED
  fi
}
hand_clash_claim() { # EXTRA_JQ
  claim fix 3
  jq '.clashRounds=1 | .dispatchId="disp-hand" | .dispatchStage="fix" |
      .reviewApproved=false | .clashCountedHead="oldhead"'"${1:+ | }${1:-}" "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  : > "$STUB_LABELS_FILE"
  rm -f "$STUB_LINEAR_LABELS_FILE"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
}
