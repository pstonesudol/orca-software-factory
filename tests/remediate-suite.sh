#!/bin/bash
# tests/remediate-suite.sh [REPO_DIR]
# Stub test for bin/remediate.sh. Fake HOME, a local bare git remote, setup/init.sh into the fake home, stub gh and
# orca that log every call, no network. Covers the acceptance cases: a released claim with one fixable blocker gets
# one fix worker; a live lock or worker blocks a second start; an exhausted claim raises one owner question and is
# never restarted; a voided approval ends with the awaiting label and no merge-approved; owner-only holds and
# pipeline-owned stages start nothing; the sweep never starts a second worker for the same pull request in one run.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-remediate-suite.XXXXXX") || exit 2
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
ok "install exits 0" "[ $rc = 0 ]"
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
actions_run_obj() { # RID ATTEMPT STATUS CONCLUSION [HEAD]
  jq -cn --argjson id "$1" --argjson a "$2" --arg st "$3" --arg c "$4" --arg h "${5:-def456}" '{id:$id,name:"CI",run_attempt:$a,status:$st,conclusion:(if $c=="" then null else $c end),head_sha:$h,created_at:"2026-01-01T00:00:00Z"}'
}
actions_set_runs() { # SHA RUN_OBJ...
  local sha=$1; shift
  printf '%s\n' "$@" | jq -s '{total_count:length, workflow_runs:.}' > "$STUB_ACTIONS_DIR/runs-$sha.raw"
}
actions_detail() { # RID ATTEMPT STATUS CONCLUSION [SEQ] [HEAD]
  local rid=$1 a=$2 st=$3 c=$4 n=${5:-} h=${6:-def456}
  actions_run_obj "$rid" "$a" "$st" "$c" "$h" > "$STUB_ACTIONS_DIR/run-detail-$rid${n:+-$n}.json"
}
actions_job_obj() { # ID NAME STATUS CONCLUSION
  jq -cn --argjson id "$1" --arg name "$2" --arg st "$3" --arg c "$4" '{id:$id,name:$name,status:$st,conclusion:(if $c=="" then null else $c end)}'
}
actions_jobs() { # RID JOB_OBJ...
  local rid=$1; shift
  printf '%s\n' "$@" | jq -s '{total_count:length, jobs:.}' > "$STUB_ACTIONS_DIR/run-jobs-$rid.raw"
}
actions_log() { printf '%s\n' "$2" > "$STUB_ACTIONS_DIR/job-log-$1.txt"; }
run() { reset_env; GH_TRY_FAST=1 "$SFT/bin/remediate.sh" > "$T/log/out" 2>&1 </dev/null; echo $?; }
run_dry() { reset_env; GH_TRY_FAST=1 "$SFT/bin/remediate.sh" --dry > "$T/log/out" 2>&1 </dev/null; echo $?; }
run_keep_comments() { : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"; rm -f "$STUB_WORKER_STARTED_FILE"; GH_TRY_FAST=1 "$SFT/bin/remediate.sh" > "$T/log/out" 2>&1 </dev/null; echo $?; }

echo "--- 1: a released claim whose PR has one unresolved thread gets exactly one fix worker"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "starts exactly one worker" "[ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
ok "the pr-5 lock is held by fix-ENG-1" "[ \"\$('$SFT/bin/lock.sh' show pr-5)\" = fix-ENG-1 ]"
ok "attempts is now 1 and the stage is fix" "jq -e '.attempts==1 and .stage==\"fix\"' '$F' >/dev/null"
ok "one factory.jsonl line names the ticket, PR, blocker and round" "grep -q 'fix worker started for PR 5: blocker 1 unresolved review thread(s), round 1 of 2' '$SFT/logs/factory.jsonl'"

echo "--- 2: the same pull request with a live pr-5 lock gets no worker and no claim change"
claim released 0
"$SFT/bin/lock.sh" acquire pr-5 "fix-OTHER" 90
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "no worker is started" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "attempts is unchanged" "jq -e '.attempts==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5

echo "--- 3: the same pull request with a live dispatch gets no worker"
jq '.stage="review" | .dispatchId="disp-live"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_WORKER_LIVE=1 STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "no worker is started while the recorded dispatch is live" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- 4: an exhausted claim is not restarted and raises exactly one owner question"
claim released 2
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "no worker is started" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "one needs-human label and one comment are posted" "[ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ]"
ok "ownerAskedAt is recorded" "jq -e '.ownerAskedAt != null' '$F' >/dev/null"
ok "attempts is not bumped" "jq -e '.attempts==2' '$F' >/dev/null"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a second sweep asks no second question and starts no worker" "[ $rc = 0 ] && ! grep -q 'linear comment add ENG-1' '$STUB_LOG' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- 5: a voided approval ends with the awaiting label and no merge-approved"
jq -n --arg n "2020-01-01T00:00:00Z" '{issue:"ENG-1",repo:"acme/test-app",owner:"factory-lead",startedAt:$n,attempts:0,stage:"review",stageStartedAt:$n,updatedAt:$n,awaitingDiffSha:"oldsha0000000000"}' > "$F"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_DIFF_TEXT='diff --git a c' run)
ok "exits 0" "[ $rc = 0 ]"
ok "the swap call carries both labels in one call" "grep -q -- 'pr edit 5 -R acme/test-app --add-label awaiting-merge-approval --remove-label merge-approved' '$STUB_LOG'"
ok "merge-approved is gone and awaiting-merge-approval is present" "! grep -qx merge-approved '$STUB_LABELS_FILE' && grep -qx awaiting-merge-approval '$STUB_LABELS_FILE'"
ok "a fix worker is started for the stale-approval blocker" "grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'stale factory review or owner approval' '$SFT/logs/factory.jsonl'"
ok "the voided approval round counts as a real-problem attempt and leaves clashRounds at 0" "jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null"

echo "--- 6: two open pull requests on the same branch, and a repeat visit to the same pull request, start no second worker"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean), $(entry 6 factory/ENG-1 '[]' clean), $(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "exactly one worker is started across all three list entries" "[ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
"$SFT/bin/lock.sh" release pr-6 >/dev/null 2>&1

echo "--- 7: a conflict starts one fix worker"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "exits 0" "[ $rc = 0 ]"
ok "a fix worker starts for a conflict blocker" "grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'a conflict with the base branch' '$SFT/logs/factory.jsonl'"

echo "--- 7b: a standing CHANGES_REQUESTED review from another login starts one fix worker"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "exits 0" "[ $rc = 0 ]"
ok "a fix worker starts for a changes-requested blocker" "grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'changes requested by alice' '$SFT/logs/factory.jsonl'"

echo "--- 7c: a CHANGES_REQUESTED review from the factory account itself starts none"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_LATEST_REVIEWS_JSON='[{"login":"factory-bot","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "exits 0" "[ $rc = 0 ]"
ok "no fix worker starts for the factory account's own review" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- 8: owner-hold cases start nothing"
claim released 0
jq '.onHold=true' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "onHold true starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- 8b: a recorded wait is named in the sweep output, not called an owner decision"
claim released 0
jq '.onHold=true | .waitingForPr=144' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "recorded wait sweep exits 0 and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "recorded wait sweep names PR 144 and is not called an owner decision" "grep -q 'report ENG-1 PR 5: parked waiting for PR 144 (no automatic release)' '$T/log/out' && ! grep -q 'parked on an owner decision' '$T/log/out'"

claim released 0
jq '.onHold=true' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "bare owner hold is still reported as parked on an owner decision" "[ $rc = 0 ] && grep -q 'report ENG-1 PR 5: parked on an owner decision' '$T/log/out'"

claim released 0
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a needs-human Linear ticket label starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"

claim released 0
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a needs-human pull request label starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

claim dev 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a claim in stage dev starts nothing (the normal pipeline owns it)" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

claim "done" 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a claim in stage done starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

rm -rf "$SFT/state/claims/test-app/ENG-1"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a pull request with no claim directory starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- 9: no fixable blocker starts nothing"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "exits 0 and reports no fixable blocker" "[ $rc = 0 ] && grep -q 'no fixable blocker' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- 10: --dry starts nothing, takes no lock, writes no claim field and posts no comment"
claim released 2
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
reset_env
GH_TRY_FAST=1 STUB_UNRESOLVED_THREADS=1 "$SFT/bin/remediate.sh" --dry > "$T/log/dry-out" 2>&1 </dev/null; rc=$?
ok "exits 0" "[ $rc = 0 ]"
ok "no worker is started and no lock is held" "! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
ok "no claim field is written" "jq -e '.attempts==2 and (.ownerAskedAt//null)==null' '$F' >/dev/null"
ok "no comment or label is posted" "! grep -q 'linear comment add' '$STUB_LOG' && ! grep -q 'linear label add' '$STUB_LOG'"
ok "WOULD ask the owner is printed" "grep -q 'WOULD ask the owner' '$T/log/dry-out'"
claim released 0
rc=$(STUB_UNRESOLVED_THREADS=1 run_dry)
ok "a fresh claim prints WOULD start" "[ $rc = 0 ] && grep -q 'WOULD start a fix worker' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- 11: a failed cr_unresolved_threads read and a failed pull request list skip with a logged reason, never a start"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_THREADS_FAIL=1 run)
ok "a failed thread read exits 0, never a start" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the reason is logged" "grep -q 'could not read the unresolved review threads' '$SFT/logs/factory.jsonl'"
rc=$(STUB_PRLIST_FAIL=1 run)
ok "a failed pull request list exits 0, never a start" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the reason is logged" "grep -q 'could not list open pull requests' '$SFT/logs/factory.jsonl'"
ok "the failed list reason names the stderr error text" "grep -q 'could not list open pull requests.*simulated pull request list failure' '$SFT/logs/factory.jsonl'"
claim released 0
rc=$(STUB_PRLIST_NOISE=1 STUB_UNRESOLVED_THREADS=1 run)
ok "stderr noise with a valid list still processes the pull request" "[ $rc = 0 ] && grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'could not list open pull requests' '$SFT/logs/factory.jsonl'"
claim released 0
printf 'not json\n' > "$STUB_PRLIST_FILE"
rc=$(STUB_PRLIST_NOISE=1 run)
ok "a non-array list names the first characters of stdout in the skip reason" "[ $rc = 0 ] && grep -q 'is not an array: not json' '$SFT/logs/factory.jsonl'"

echo "--- 12: bin/run.sh exit 5 (busy) burns no attempt, starts nothing, and leaves no pr-N lock"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
printf '#!/bin/bash\necho "claim busy: $1"\nexit 5\n' > "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "exits 0" "[ $rc = 0 ]"
ok "attempts is not bumped" "jq -e '.attempts==0' '$F' >/dev/null"
ok "DEV-658 (review round 3): the pending fix start bookkeeping is dropped, since no mark is left to claim it" "jq -e 'has(\"fixStartPending\") | not' '$F' >/dev/null"
ok "the busy start restores stage released with no release reason" "jq -e '.stage==\"released\" and (.factoryReleaseReason // \"\") == \"\"' '$F' >/dev/null"
ok "the busy start keeps the Linear status at the released state and never sets In Progress" "grep -q 'orca linear status set ENG-1 --to Todo' '$STUB_LOG' && ! grep -q 'orca linear status set ENG-1 --to In Progress' '$STUB_LOG'"
ok "no pr-5 lock is left behind" "! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
ok "the busy skip is reported" "grep -q 'stage fix busy' '$T/log/out'"

echo "--- DEV-658 (review round 3): bin/run.sh exit 5 with a mark still on the claim keeps the pending bookkeeping"
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
cat > "$SFT/bin/run.sh" <<EOS
#!/bin/bash
"$SFT/bin/claimctl.sh" set-json "\$1" startInProgress '{"stage":"fix","worktree":"/tmp/wt","at":"2026-12-25T17:00:00Z","by":"run-ENG-1-1"}'
echo "claim busy: \$1"
exit 5
EOS
chmod +x "$SFT/bin/run.sh"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "a mark left by the busy run.sh keeps the pending bookkeeping for that start to resolve" "[ $rc = 0 ] && jq -e '(.fixStartPending|type)==\"object\" and .startInProgress.stage==\"fix\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 (F6): bin/run.sh exit 5 with a mark left by a concurrent start is never restored to released"
claim released 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
cat > "$SFT/bin/run.sh" <<EOS
#!/bin/bash
"$SFT/bin/claimctl.sh" set-json "\$1" startInProgress '{"stage":"fix","worktree":"/tmp/wt","at":"2026-12-25T17:00:00Z","by":"run-ENG-1-1"}'
echo "claim busy: \$1"
exit 5
EOS
chmod +x "$SFT/bin/run.sh"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "exits 0" "[ $rc = 0 ]"
ok "the claim is left at stage fix with the mark kept, not restored to released" "jq -e '.stage==\"fix\" and .attempts==0 and .startInProgress.stage==\"fix\" and (has(\"releasedAt\")|not)' '$F' >/dev/null"
ok "the Linear status is never set, since no restore happened" "! grep -q 'orca linear status set ENG-1' '$STUB_LOG'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 13: forge_gitlab_label_swap sends one PUT carrying both add_labels and remove_labels"
mkdir -p "$T/glabstub"
cat > "$T/glabstub/glab" <<'EOS'
#!/bin/bash
echo "glab $*" >> "$STUB_GLAB_LOG"
prevarg=""; METHOD=""; INPUTFILE=""
for a in "$@"; do
  case "$prevarg" in -X) METHOD="$a";; --input) INPUTFILE="$a";; esac
  prevarg="$a"
done
if [ -n "$INPUTFILE" ] && [ -f "$INPUTFILE" ]; then cat "$INPUTFILE" >> "$STUB_GLAB_LOG.body"; echo >> "$STUB_GLAB_LOG.body"; fi
case "$2 $METHOD" in
  "projects/acme%2Fstorefront/merge_requests/5 PUT") echo '{"iid":5}'; exit 0;;
esac
exit 0
EOS
chmod +x "$T/glabstub/glab"
STUB_GLAB_LOG="$T/log/glab-calls"; export STUB_GLAB_LOG
: > "$STUB_GLAB_LOG"; rm -f "$STUB_GLAB_LOG.body"
PATH="$T/glabstub:$PATH" bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_label_swap https://gitlab.example.com/acme/storefront 5 awaiting approved" >/dev/null 2>&1
ok "exactly one glab call was made" "[ \$(wc -l < '$STUB_GLAB_LOG' | tr -d ' ') = 1 ]"
ok "it was a single PUT carrying both add_labels and remove_labels" "[ \"\$(sed -n 1p "$STUB_GLAB_LOG.body" | jq -r .add_labels)\" = awaiting ] && [ \"\$(sed -n 1p "$STUB_GLAB_LOG.body" | jq -r .remove_labels)\" = approved ]"

echo "--- 14: a stale approval already cleared by approvals.sh earlier in the sweep is still remediated"
jq -n --arg n "2020-01-01T00:00:00Z" '{issue:"ENG-1",repo:"acme/test-app",owner:"factory-lead",startedAt:$n,attempts:0,stage:"review",stageStartedAt:$n,updatedAt:$n,awaitingDiffSha:"oldsha0000000000"}' > "$F"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
reset_env
GH_TRY_FAST=1 STUB_DIFF_TEXT='diff --git a c' "$SFT/bin/clear-approval.sh" ENG-1 5 >/dev/null 2>&1
ok "the approval is already cleared before remediate.sh runs" "! grep -qx merge-approved '$STUB_LABELS_FILE' && grep -qx awaiting-merge-approval '$STUB_LABELS_FILE'"
ok "staleReviewPending is persisted on the claim" "jq -e '.staleReviewPending==true' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_DIFF_TEXT='diff --git a c' run)
ok "exits 0" "[ $rc = 0 ]"
ok "remediate.sh still starts a fix worker for the already-cleared stale approval" "grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'stale factory review or owner approval' '$SFT/logs/factory.jsonl'"
ok "staleReviewPending stays true and the start head and PR are recorded" "jq -e '.staleReviewPending==true and .pendingStaleReviewHead==\"def456\" and (.pendingStaleReviewPr|tostring)==\"5\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 15: ownerAskedAt is recorded only after both Linear notifications succeed"
claim released 2
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_LABEL_FAIL=1 STUB_LINEAR_COMMENT_FAIL=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "ownerAskedAt is not recorded when both notifications fail" "jq -e '(.ownerAskedAt//null)==null' '$F' >/dev/null"
ok "both pending flags stay true" "jq -e '.ownerAskLabelPending==true and .ownerAskCommentPending==true' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_LABEL_FAIL=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "the label delivery still fails while the comment now succeeds" "jq -e '.ownerAskLabelPending==true and .ownerAskCommentPending==false' '$F' >/dev/null"
ok "ownerAskedAt is still not recorded while the label delivery is outstanding" "jq -e '(.ownerAskedAt//null)==null' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "once both notifications succeed ownerAskedAt is recorded" "jq -e '(.ownerAskedAt//null)!=null' '$F' >/dev/null"
ok "no worker is ever started for the exhausted claim" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a later sweep does not notify the owner again" "! grep -q 'linear comment add ENG-1' '$STUB_LOG' && ! grep -q 'linear label add ENG-1' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- 16: blocker detection never voids the approval when the pr-N lock cannot be acquired"
jq -n --arg n "2020-01-01T00:00:00Z" '{issue:"ENG-1",repo:"acme/test-app",owner:"factory-lead",startedAt:$n,attempts:2,stage:"review",stageStartedAt:$n,updatedAt:$n,awaitingDiffSha:"oldsha0000000000"}' > "$F"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
# lock.sh show pr-5 reports free (no directory for pr-5), but lock.sh acquire pr-5 fails because acquiring any
# pr-<N> lock yields to a live install lock: this is the race the finding warns about, not a lock already shown held.
"$SFT/bin/lock.sh" acquire install suite-owner 90
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_DIFF_TEXT='diff --git a c' run)
"$SFT/bin/lock.sh" release install suite-owner
ok "exits 0" "[ $rc = 0 ]"
ok "the owner is still asked" "grep -q 'linear comment add ENG-1' '$STUB_LOG'"
ok "the approval is never cleared when the pr-5 lock cannot be acquired" "grep -qx merge-approved '$STUB_LABELS_FILE' && ! grep -q -- '--remove-label merge-approved' '$STUB_LOG'"

echo "--- 17: a changes-requested review is marked handled only once the PR head moves past the head seen at worker start"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "exits 0" "[ $rc = 0 ]"
ok "the first sweep starts exactly one fix worker for the changes-requested blocker" "[ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
ok "handledChangesRequested is not written before the head moves" "jq -e '(.handledChangesRequested // \"\") == \"\"' '$F' >/dev/null"
ok "the pending review and the head seen at start are recorded" "jq -e '(.pendingChangesRequested // \"\") != \"\" and .pendingChangesRequestedHead==\"aaa111\"' '$F' >/dev/null"
jq '.stage="released" | .dispatchId=null' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=bbb222 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "exits 0" "[ $rc = 0 ]"
ok "after the head moved the standing review is marked handled" "jq -e '(.handledChangesRequested // \"\") != \"\" and (.pendingChangesRequested // null)==null and (.pendingChangesRequestedHead // null)==null' '$F' >/dev/null"
ok "a second sweep for the same standing review after the head moved starts no second worker" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "attempts is not bumped again" "jq -e '.attempts==1' '$F' >/dev/null"

echo "--- 18: the attempts write after a successful start is made under the per-ticket claim lock; a busy claim lock journals the attempt for reconciliation"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
. "$(dirname "$0")/lib.sh"
"$SF/bin/claimctl.sh" lock "$1" || exit $?
orca orchestration worker-start --worktree test --agent opencode --model test --spec-file /dev/null --for exit --timeout-ms 1 --json >/dev/null 2>&1
exit 0
EOS
chmod +x "$SFT/bin/run.sh"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
"$SFT/bin/lock.sh" release "claim-test-app-ENG-1"
ok "exits 0" "[ $rc = 0 ]"
ok "a worker is still started" "grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the claim state is not rewritten while the claim lock is held" "jq -e '.attempts==0 and .stage==\"fix\"' '$F' >/dev/null"
ok "the attempt is journaled outside state.json" "find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' 2>/dev/null | grep -q ."
ok "the counted attempt is not reported as a failed write" "! grep -q 'failed to record the fix attempt' '$T/log/out'"
# The pr-5 lock is still held from the first run, so this sweep only reconciles the pending update under the claim lock.
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "the next sweep reconciles the pending attempt under the claim lock" "[ $rc = 0 ] && jq -e '.attempts==1' '$F' >/dev/null"
ok "the reconciled journal is cleared" "! find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' 2>/dev/null | grep -q ."
ok "the reconciliation sweep starts no second worker while the pr-5 lock is held" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 19: a pending owner comment left over after the needs-human label already succeeded is retried before the Linear label read, and starts no worker"
claim released 2
jq '.ownerAskLabelPending=false | .ownerAskCommentPending=true | .ownerAskBlocker="1 unresolved review thread(s)"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "the pending comment is retried instead of being blocked by the needs-human label" "grep -q 'linear comment add ENG-1' '$STUB_LOG'"
ok "no second label add is attempted since the label already succeeded" "! grep -q 'linear label add ENG-1' '$STUB_LOG'"
ok "ownerAskedAt is recorded once the retried comment succeeds" "jq -e '(.ownerAskedAt//null)!=null' '$F' >/dev/null"
ok "no worker is started for a held ticket even though the notification retry just ran" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- 20: a recorded dispatch whose live status cannot be confirmed is treated like a live worker, not like a settled one"
claim released 0
jq '.stage="review" | .dispatchId="disp-unknown"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_WORKER_SHOW_FAIL=1 STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "no worker starts while the recorded dispatch's status is unconfirmed" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- 21: a stale-review blocker cleared while the claim is already in stage fix keeps staleReviewPending true when the worker then fails to start"
jq -n --arg n "2020-01-01T00:00:00Z" '{issue:"ENG-1",repo:"acme/test-app",owner:"factory-lead",startedAt:$n,attempts:0,stage:"fix",stageStartedAt:$n,updatedAt:$n,awaitingDiffSha:"oldsha0000000000"}' > "$F"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
printf '#!/bin/bash\nexit 1\n' > "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_DIFF_TEXT='diff --git a c' run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "exits 0" "[ $rc = 0 ]"
ok "the approval is cleared on the forge even though the worker failed to start" "! grep -qx merge-approved '$STUB_LABELS_FILE'"
ok "staleReviewPending stays true so a later sweep still sees the stale blocker" "jq -e '.staleReviewPending==true' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 22: a changes-requested fix worker that finishes without moving the PR head is retried, then the owner is asked"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "exits 0" "[ $rc = 0 ]"
ok "the first sweep starts one fix worker for the changes-requested blocker" "[ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
ok "handledChangesRequested is not written before the head moves" "jq -e '(.handledChangesRequested // \"\") == \"\"' '$F' >/dev/null"
# The worker dies or finishes without pushing: release the PR lock and settle its dispatch.
jq '.stage="released" | .dispatchId=null' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "exits 0" "[ $rc = 0 ]"
ok "an unchanged head retries the review with a second fix worker" "[ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==2' '$F' >/dev/null"
ok "the review is still not marked handled" "jq -e '(.handledChangesRequested // \"\") == \"\"' '$F' >/dev/null"
jq '.stage="released" | .dispatchId=null' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "exits 0" "[ $rc = 0 ]"
ok "the exhausted claim raises one owner question and starts no worker" "! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ]"
ok "ownerAskedAt is recorded and attempts stay at 2" "jq -e '.ownerAskedAt != null and .attempts==2' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 23: reviving a released claim waits for a free global implementation slot"
claim released 0
mkdir -p "$SFT/state/claims/test-app/ENG-2"
jq -n --arg n "2020-01-01T00:00:00Z" '{issue:"ENG-2",repo:"acme/test-app",owner:"factory-lead",startedAt:$n,attempts:0,stage:"review",stageStartedAt:$n,updatedAt:$n}' > "$SFT/state/claims/test-app/ENG-2/state.json"
cp "$SFT/intake-policy.json" "$T/pol.bak"
jq '.limits.maxConcurrentImplementations=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "no worker starts while a released claim would exceed the global implementation cap" "! grep -q '^orca orchestration worker-start' '$STUB_LOG' && jq -e '.attempts==0 and .stage==\"released\"' '$F' >/dev/null"
ok "the sweep reports waiting for a free implementation slot" "grep -q 'waiting for a free implementation slot (1 active, limit 1)' '$T/log/out'"
ok "no pr-5 lock is left behind" "! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
rm -rf "$SFT/state/claims/test-app/ENG-2"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a free slot revives the claim and starts one fix worker" "[ $rc = 0 ] && grep -q '^orca orchestration worker-start' '$STUB_LOG' && jq -e '.attempts==1 and .stage==\"fix\"' '$F' >/dev/null"
mv "$T/pol.bak" "$SFT/intake-policy.json"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 24: a busy claim lock after run.sh never overwrites another writer's stage and dispatch, and the pending attempt reconciles before the next start"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
. "$(dirname "$0")/lib.sh"
"$SF/bin/claimctl.sh" lock "$1" || exit $?
orca orchestration worker-start --worktree test --agent opencode --model test --spec-file /dev/null --for exit --timeout-ms 1 --json >/dev/null 2>&1
F2="$(claim_dir "$1")/state.json"
jq '.stage="review" | .dispatchId="disp-other"' "$F2" > "$F2.tmp.$$" && mv "$F2.tmp.$$" "$F2"
exit 0
EOS
chmod +x "$SFT/bin/run.sh"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "exits 0" "[ $rc = 0 ]"
ok "a worker is still started" "grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the concurrent writer's stage and dispatch are preserved" "jq -e '.stage==\"review\" and .dispatchId==\"disp-other\" and .attempts==0' '$F' >/dev/null"
ok "the attempt is journaled in a separate place" "find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' 2>/dev/null | grep -q ."
ok "the counted attempt is not reported as a failed write" "! grep -q 'failed to record the fix attempt' '$T/log/out'"
"$SFT/bin/lock.sh" release "claim-test-app-ENG-1"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "the pending attempt is reconciled under the claim lock without losing stage or dispatch" "jq -e '.attempts==1 and .stage==\"review\" and .dispatchId==\"disp-other\"' '$F' >/dev/null"
ok "the journal is cleared after reconciliation" "! find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' 2>/dev/null | grep -q ."
ok "no second worker starts during reconciliation while the pr-5 lock is held" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 25: --dry reconciles a pending changes-requested review locally and writes nothing to the claim"
TOKEN_DRY=$(jq -cn '{login:"alice",state:"CHANGES_REQUESTED",at:"2026-01-01T00:00:00Z",id:""}' | shasum -a 256 | cut -c1-16)
claim released 0
jq --arg t "$TOKEN_DRY" '.pendingChangesRequested=$t | .pendingChangesRequestedHead="aaa111" | .pendingChangesRequestedPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
cp "$F" "$T/claim.before"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=bbb222 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run_dry)
ok "exits 0" "[ $rc = 0 ]"
ok "the dry run uses the locally reconciled handled set and reports no fixable blocker" "grep -q 'no fixable blocker' '$T/log/out' && ! grep -q 'WOULD start a fix worker' '$T/log/out'"
ok "the dry run leaves the claim byte-for-byte unchanged" "cmp -s '$F' '$T/claim.before'"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HEAD_SHA=bbb222 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run_dry)
ok "exits 0" "[ $rc = 0 ]"
ok "the dry run still reports the other blocker without the reconciled review" "grep -q 'WOULD start a fix worker for ENG-1: PR 5 blocked by 1 unresolved review thread(s)' '$T/log/out' && ! grep -q 'changes requested by alice' '$T/log/out'"
ok "the dry run leaves the claim unchanged even when a fix worker would start" "cmp -s '$F' '$T/claim.before'"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=bbb222 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "a real sweep persists the reconciliation" "[ $rc = 0 ] && jq -e '(.handledChangesRequested // \"\") != \"\" and (.pendingChangesRequested // null)==null and (.pendingChangesRequestedHead // null)==null and (.pendingChangesRequestedPr // null)==null' '$F' >/dev/null"
ok "the reconciled standing review starts no fix worker" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- 26: a fix worker is skipped while a bot code review is still inside its reply window"
claim review 0
BOT_NOW=$(date -u +%FT%TZ)
jq --arg n "$BOT_NOW" '.reviewRoute="bot" | .botSentAt=$n | del(.botReplyAt)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "no fix worker starts while the bot review is in flight" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the bot review running skip is reported" "grep -q 'bot review running' '$T/log/out'"
ok "the claim is unchanged while the bot review is in flight" "jq -e '.stage==\"review\" and .attempts==0' '$F' >/dev/null"
jq '.botSentAt="2020-01-01T00:00:00Z"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "past the reply timeout the fix worker starts" "[ $rc = 0 ] && grep -q '^orca orchestration worker-start' '$STUB_LOG' && jq -e '.attempts==1' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 27: a watchdog release then remediate restarts the factory-parked claim and removes the factory-added needs-human label"
claim review 0
prlist "[]"
reset_env
rm -f "$STUB_LINEAR_LABELS_FILE"
GH_TRY_FAST=1 "$SFT/bin/watchdog.sh" > "$T/log/watchdog" 2>&1; wdrc=$?
ok "watchdog releases the stalled claim and records the factory release reason" "[ $wdrc = 0 ] && jq -e '.stage==\"released\" and (.factoryReleaseReason // \"\") != \"\"' '$F' >/dev/null"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "the factory-parked claim restarts with one fix worker" "[ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and .stage==\"fix\"' '$F' >/dev/null"
ok "the factory-added needs-human Linear label is removed" "grep -q '^orca linear label remove ENG-1 --label needs-human' '$STUB_LOG'"
ok "the factory release marker is cleared after the restart" "jq -e '(.factoryReleaseReason // \"\") == \"\"' '$F' >/dev/null"
rm -f "$STUB_LINEAR_LABELS_FILE"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 27b: a factory marker lets a needs-human pull request label restart and removes that label"
claim released 0
jq '.factoryReleaseReason="stage fix made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0 and starts one fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
ok "the factory-added needs-human pull request label is removed" "grep -q -- 'pr edit 5 -R acme/test-app --remove-label needs-human' '$STUB_LOG'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 27c: a failed factory Linear label removal is recorded and retried on later sweeps"
claim released 0
jq '.factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_LABEL_FAIL=1 run)
ok "exits 0 and starts one fix worker despite the failed label removal" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
ok "the failed Linear label removal is warned about" "grep -q 'warning: failed to remove factory-added needs-human label from ENG-1' '$T/log/out'"
ok "the pending Linear label removal is recorded on the claim" "jq -e '.factoryLabelRemovalTicketPending==true' '$F' >/dev/null"
ok "the factory release marker is still cleared" "jq -e '(.factoryReleaseReason // \"\") == \"\"' '$F' >/dev/null"
# The pr-5 lock is held from the start above, so the later sweeps only exercise the early retry.
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_LABEL_FAIL=1 run)
ok "a later sweep retries a still failing Linear label removal and keeps the record" "[ $rc = 0 ] && grep -q '^orca linear label remove ENG-1 --label needs-human' '$STUB_LOG' && jq -e '.factoryLabelRemovalTicketPending==true' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a later sweep retries and clears the pending Linear label removal on success" "[ $rc = 0 ] && [ \$(grep -c '^orca linear label remove ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && jq -e '(.factoryLabelRemovalTicketPending // false) == false' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "once the pending record is cleared no further Linear label removal is attempted" "[ $rc = 0 ] && ! grep -q 'linear label remove' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 27d: a pending factory label removal is never read as an owner hold"
claim released 0
jq '.factoryLabelRemovalTicketPending=true' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_LABEL_FAIL=1 run)
ok "a needs-human ticket label with a pending record still starts one fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
ok "the ticket label is not reported as an owner-only hold" "! grep -q 'owner-only hold' '$T/log/out'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

claim released 0
jq '.factoryLabelRemovalTicketPending=true' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a successful retry clears the pending record and still restarts despite the stale label read" "[ $rc = 0 ] && [ \$(grep -c '^orca linear label remove ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && jq -e '(.factoryLabelRemovalTicketPending // false) == false' '$F' >/dev/null && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

claim released 0
jq '.factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_PR_LABEL_REMOVE_FAIL=1 run)
ok "a needs-human pull request label with a pending record still starts one fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
ok "the pull request label is not reported as an owner hold" "! grep -q 'no factory release marker' '$T/log/out'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 27e: a failed factory pull request label removal is recorded and retried on a later sweep"
claim released 0
jq '.factoryReleaseReason="stage fix made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_PR_LABEL_REMOVE_FAIL=1 run)
ok "exits 0 and starts one fix worker despite the failed pull request label removal" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
ok "the failed pull request label removal is warned about" "grep -q 'warning: failed to remove factory-added needs-human label from PR 5' '$T/log/out'"
ok "the pending pull request label removal and its pull request are recorded" "jq -e '.factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==5' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a later sweep retries the pull request label removal and clears the record on success" "[ $rc = 0 ] && grep -q '^gh pr edit 5 -R acme/test-app --remove-label needs-human' '$STUB_LOG' && jq -e '(.factoryLabelRemovalPrPending // false) == false and (.factoryLabelRemovalPr // null) == null' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 27f: --dry with a pending label removal writes nothing, retries nothing and removes no label"
claim released 0
jq '.factoryLabelRemovalTicketPending=true | .factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
cp "$F" "$T/claim.before"
rc=$(STUB_UNRESOLVED_THREADS=1 run_dry)
ok "exits 0" "[ $rc = 0 ]"
ok "the dry run leaves the claim byte-for-byte unchanged" "cmp -s '$F' '$T/claim.before'"
ok "the dry run calls no Linear or pull request label removal" "! grep -q 'linear label remove' '$STUB_LOG' && ! grep -q -- '--remove-label needs-human' '$STUB_LOG'"
ok "the dry run reports the pending retry and a fix worker would start" "grep -q 'WOULD retry the factory-added needs-human label removal' '$T/log/out' && grep -q 'WOULD start a fix worker' '$T/log/out'"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- 27g: a ticket pending label removal does not vouch for an owner-added pull request needs-human label"
claim released 0
jq '.factoryLabelRemovalTicketPending=true' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_LABEL_FAIL=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "no fix worker is started for the owner pull request label" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the owner pull request label is not removed" "! grep -q -- '--remove-label needs-human' '$STUB_LOG'"
ok "the pull request label is reported as an owner hold" "grep -q 'labeled needs-human (no factory release marker)' '$T/log/out'"
ok "the pending ticket record is kept" "jq -e '.factoryLabelRemovalTicketPending==true' '$F' >/dev/null"

echo "--- 27h: a pull request pending label removal does not vouch for an owner-added ticket needs-human label"
claim released 0
jq '.factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_PR_LABEL_REMOVE_FAIL=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "no fix worker is started for the owner ticket label" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the owner ticket label is reported as an owner-only hold" "grep -q 'owner-only hold (Linear ticket label)' '$T/log/out'"
ok "the owner ticket label is not removed" "! grep -q '^orca linear label remove' '$STUB_LOG'"
ok "the pending pull request record is kept" "jq -e '.factoryLabelRemovalPrPending==true' '$F' >/dev/null"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- 27i: a pending label removal is not retried once an owner ask has started, and the record is cleared"
claim released 2
jq '.factoryLabelRemovalTicketPending=true | .ownerAskLabelPending=false | .ownerAskCommentPending=true | .ownerAskBlocker="1 unresolved review thread(s)"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "the escalation needs-human label is not removed" "! grep -q 'linear label remove' '$STUB_LOG'"
ok "the pending label removal record is cleared once the owner ask starts" "jq -e '(.factoryLabelRemovalTicketPending // false) == false' '$F' >/dev/null"
ok "the pending owner comment is retried and ownerAskedAt is recorded" "grep -q 'linear comment add ENG-1' '$STUB_LOG' && jq -e '.ownerAskedAt != null' '$F' >/dev/null"
ok "no worker is started" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- 27m: an owner ask clears only the ticket pending label removal and keeps retrying the pull request label"
claim released 2
jq '.factoryLabelRemovalTicketPending=true | .factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_PR_LABEL_REMOVE_FAIL=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "the failed pull request label removal keeps its pending record" "jq -e '.factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==5' '$F' >/dev/null"
ok "the owner ask clears only the ticket pending label removal" "jq -e '(.factoryLabelRemovalTicketPending // false) == false' '$F' >/dev/null"
ok "the owner is asked once and no worker starts" "[ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && jq -e '.ownerAskedAt != null' '$F' >/dev/null"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a later sweep retries and removes the pull request label despite the owner ask" "[ $rc = 0 ] && grep -q '^gh pr edit 5 -R acme/test-app --remove-label needs-human' '$STUB_LOG' && jq -e '(.factoryLabelRemovalPrPending // false) == false and (.factoryLabelRemovalPr // null) == null' '$F' >/dev/null"
ok "the retry does not ask the owner again or start a worker" "! grep -q 'linear comment add ENG-1' '$STUB_LOG' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- 27j: the security ticket label keeps precedence over a pending factory label removal retry"
claim released 0
jq '.factoryLabelRemovalTicketPending=true | .factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"security"},{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "no factory label removal is attempted on a security ticket" "! grep -q 'linear label remove' '$STUB_LOG' && ! grep -q -- '--remove-label needs-human' '$STUB_LOG'"
ok "no fix worker is started for a security ticket" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the security hold is reported" "grep -q 'owner-only hold (Linear ticket label security)' '$T/log/out'"
ok "the pending label removal records are kept" "jq -e '.factoryLabelRemovalTicketPending==true and .factoryLabelRemovalPrPending==true' '$F' >/dev/null"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- 27l: a pull request pending label removal applies only to the pull request it names"
claim released 0
jq '.factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 6 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "a pending removal for another pull request does not start a worker for owner-labelled PR 6" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "PR 6 keeps its owner needs-human label" "! grep -q -- 'pr edit 6 -R acme/test-app --remove-label needs-human' '$STUB_LOG'"
ok "PR 6 is reported as an owner hold" "grep -q 'report ENG-1 PR 6: labeled needs-human (no factory release marker)' '$T/log/out'"
ok "the pending removal still retries for PR 5 and clears its record" "grep -q -- 'pr edit 5 -R acme/test-app --remove-label needs-human' '$STUB_LOG' && jq -e '(.factoryLabelRemovalPrPending // false) == false and (.factoryLabelRemovalPr // null) == null' '$F' >/dev/null"

claim released 0
jq '.factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 6 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_PR_LABEL_REMOVE_FAIL=1 run)
ok "a failing pending removal for PR 5 still does not vouch for owner-labelled PR 6" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'report ENG-1 PR 6: labeled needs-human (no factory release marker)' '$T/log/out' && jq -e '.factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==5' '$F' >/dev/null"

claim released 0
jq '.factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE"
prlist "[$(entry 6 factory/ENG-1 '["needs-human"]' clean), $(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "only the matching PR 5 restarts after its label removal succeeds, never owner-labelled PR 6" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'fix worker started for PR 5:' '$SFT/logs/factory.jsonl' && ! grep -q 'fix worker started for PR 6:' '$SFT/logs/factory.jsonl' && ! grep -q -- 'pr edit 6 -R acme/test-app --remove-label needs-human' '$STUB_LOG'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
"$SFT/bin/lock.sh" release pr-6 >/dev/null 2>&1

echo "--- 27r: a pending pull request label removal for another PR on the branch does not skip or clear the current PR"
claim released 0
jq '.factoryReleaseReason="stage fix made no progress" | .factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 6 factory/ENG-1 '["needs-human"]' clean), $(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_PR_LABEL_REMOVE_FAIL_PR=5 run)
ok "exits 0" "[ $rc = 0 ]"
ok "the current PR 6 label is still removed when the retry for PR 5 failed" "grep -q -- 'pr edit 6 -R acme/test-app --remove-label needs-human' '$STUB_LOG' && grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the successful removal for PR 6 keeps the pending record for PR 5" "jq -e '.factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==5' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-6 >/dev/null 2>&1
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

claim released 0
jq '.factoryReleaseReason="stage fix made no progress" | .factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 6 factory/ENG-1 '["needs-human"]' clean), $(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_PR_LABEL_REMOVE_FAIL_PR=6 run)
ok "exits 0" "[ $rc = 0 ]"
ok "a successful retry for PR 5 does not skip removing the current PR 6 label" "grep -q -- 'pr edit 6 -R acme/test-app --remove-label needs-human' '$STUB_LOG'"
ok "a failed restart removal records PR 6 after PR 5's record was cleared" "jq -e '.factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==6' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-6 >/dev/null 2>&1
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 27s: DEV-617: a failed label removal on the current PR keeps both pull request records on one branch"
claim released 0
jq '.factoryReleaseReason="stage fix made no progress" | .factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 6 factory/ENG-1 '["needs-human"]' clean), $(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_PR_LABEL_REMOVE_FAIL=1 run)
ok "exits 0 when both the retry for PR 5 and the restart removal for PR 6 fail" "[ $rc = 0 ]"
ok "both failed removals keep one pending record naming PR 5 and PR 6" "jq -e '.factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==5 and ((.factoryLabelRemovalPrs | sort) == [5,6])' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-6 >/dev/null 2>&1
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a following sweep attempts both pending pull requests" "[ $rc = 0 ] && grep -q -- 'pr edit 5 -R acme/test-app --remove-label needs-human' '$STUB_LOG' && grep -q -- 'pr edit 6 -R acme/test-app --remove-label needs-human' '$STUB_LOG'"
ok "a following sweep clears the pending flag, primary and set after both removals succeed" "jq -e '(.factoryLabelRemovalPrPending // false) == false and (.factoryLabelRemovalPr // null) == null and (.factoryLabelRemovalPrs // null) == null' '$F' >/dev/null"

claim released 0
jq '.factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5 | .factoryLabelRemovalPrs=[5,6]' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_PR_LABEL_REMOVE_FAIL_PR=6 run)
ok "exits 0 when only PR 5 succeeds" "[ $rc = 0 ]"
ok "a sweep where only PR 5 succeeds leaves PR 6 as primary and alone in the pending set" "jq -e '.factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==6 and (.factoryLabelRemovalPrs == [6])' '$F' >/dev/null"

echo "--- 27s2: DEV-617: a successful restart removal for the primary PR drops only that PR from the pending set"
claim released 0
jq '.factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5 | .factoryLabelRemovalPrs=[5,6]' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
printf 'needs-human\n' > "$STUB_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_PR_LABEL_REMOVE_FAIL_PR=6 STUB_PR_LABEL_REMOVE_FAIL_COUNT_PR=5 STUB_PR_LABEL_REMOVE_FAIL_COUNT=4 run)
ok "exits 0 when the second try for PR 5 succeeds after both retries failed" "[ $rc = 0 ]"
ok "the early retry for PR 5 failed all four tries and the restart removed PR 5 on the next try" "[ \$(grep -c -- 'pr edit 5 -R acme/test-app --remove-label needs-human' '$STUB_LOG') = 5 ]"
ok "the early retry for PR 6 failed all four tries" "[ \$(grep -c -- 'pr edit 6 -R acme/test-app --remove-label needs-human' '$STUB_LOG') = 4 ]"
ok "PR 5 is dropped from the pending set and PR 6 is promoted" "jq -e '.factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==6 and (.factoryLabelRemovalPrs == [6])' '$F' >/dev/null"

echo "--- 27n: a pull request pending label removal checks the target pull request's own labels"
claim released 0
jq '.factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
printf 'security\nneeds-human\n' > "$T/target-5-labels.json"
: > "$T/target-6-labels.json"
prlist "[$(entry 6 factory/ENG-1 '[]' clean), $(entry 5 factory/ENG-1 '["security","needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_PR_5_LABELS_FILE="$T/target-5-labels.json" STUB_PR_6_LABELS_FILE="$T/target-6-labels.json" run)
ok "exits 0" "[ $rc = 0 ]"
ok "the target pull request's security hold is reported while another pull request on the branch is processed" "grep -q 'report ENG-1 PR 6: owner-only hold (PR 5 label security)' '$T/log/out'"
ok "no label is removed from the security-held target pull request" "! grep -q -- '--remove-label needs-human' '$STUB_LOG'"
ok "no worker is started for the security-held target pull request" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the pending pull request label removal record is kept" "jq -e '.factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==5' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
"$SFT/bin/lock.sh" release pr-6 >/dev/null 2>&1

claim released 0
jq '.factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 6 factory/ENG-1 '[]' clean), $(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_PR_LABELS_FAIL=1 run)
ok "exits 0 when the target pull request's labels cannot be read" "[ $rc = 0 ]"
ok "an unreadable target pull request is skipped without removing its label" "grep -q 'skip ENG-1 PR 6: could not read the labels of PR 5' '$T/log/out' && ! grep -q -- '--remove-label needs-human' '$STUB_LOG'"
ok "no worker is started and the pending record is kept when the target labels cannot be read" "! grep -q '^orca orchestration worker-start' '$STUB_LOG' && jq -e '.factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==5' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
"$SFT/bin/lock.sh" release pr-6 >/dev/null 2>&1

echo "--- 27o: the early retry skips a ticket whose labels field is missing instead of treating it as empty"
claim released 0
jq '.factoryLabelRemovalTicketPending=true' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_RAW='{"result":{"issue":{"identifier":"ENG-1","title":"Fix","state":{"name":"In Progress"}}}}' run)
ok "exits 0" "[ $rc = 0 ]"
ok "no needs-human label removal is attempted when the labels field is missing" "! grep -q '^orca linear label remove' '$STUB_LOG'"
ok "the unreadable label skip is reported" "grep -q 'skip ENG-1 PR 5: could not read the Linear labels of ENG-1' '$T/log/out'"
ok "the pending ticket label removal record is kept" "jq -e '.factoryLabelRemovalTicketPending==true' '$F' >/dev/null"
ok "no fix worker is started" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- 27p: the early retry treats string labels with security as a security hold"
claim released 0
jq '.factoryLabelRemovalTicketPending=true' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_RAW='{"result":{"issue":{"identifier":"ENG-1","title":"Fix","labels":["security","needs-human"],"state":{"name":"In Progress"}}}}' run)
ok "exits 0" "[ $rc = 0 ]"
ok "no needs-human label removal is attempted on a security ticket with string labels" "! grep -q '^orca linear label remove' '$STUB_LOG'"
ok "the security hold is reported" "grep -q 'owner-only hold (Linear ticket label security)' '$T/log/out'"
ok "the pending ticket label removal record is kept" "jq -e '.factoryLabelRemovalTicketPending==true' '$F' >/dev/null"
ok "no fix worker is started" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

echo "--- 27q: --dry with unreadable Linear labels writes nothing"
claim released 0
jq '.factoryLabelRemovalTicketPending=true' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LABELS_FILE" "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$F" "$T/claim.before"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_FAIL=1 run_dry)
ok "exits 0" "[ $rc = 0 ]"
ok "the dry run leaves the claim byte-for-byte unchanged" "cmp -s '$F' '$T/claim.before'"
ok "the dry run writes nothing to the factory log" "[ ! -s '$SFT/logs/factory.jsonl' ]"
ok "the dry run reports the unreadable Linear labels skip" "grep -q 'skip ENG-1 PR 5: could not read the Linear labels of ENG-1' '$T/log/out'"
ok "the dry run calls no Linear label removal" "! grep -q 'linear label remove' '$STUB_LOG'"

echo "--- 27k: a pending label removal is journaled when the claim lock is busy and reconciles on a later sweep"
claim released 0
jq '.factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
. "$(dirname "$0")/lib.sh"
"$SF/bin/claimctl.sh" lock "$1" || exit $?
orca orchestration worker-start --worktree test --agent opencode --model test --spec-file /dev/null --for exit --timeout-ms 1 --json >/dev/null 2>&1
exit 0
EOS
chmod +x "$SFT/bin/run.sh"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_LABEL_FAIL=1 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
"$SFT/bin/lock.sh" release "claim-test-app-ENG-1"
ok "exits 0" "[ $rc = 0 ]"
ok "a worker is still started" "grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the pending Linear label removal is journaled while the claim lock is held" "find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' -exec grep -l 'factoryLabelRemovalTicketPending' {} + 2>/dev/null | grep -q ."
ok "the pending record is only journaled and not written to state.json" "jq -e '(.factoryLabelRemovalTicketPending // false) == false' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "the next sweep reconciles the journaled pending record and retries the removal" "jq -e '(.factoryLabelRemovalTicketPending // false) == false' '$F' >/dev/null && grep -q '^orca linear label remove ENG-1 --label needs-human' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 28: owner holds are not restarted, even with a factory release marker"
claim released 0
jq '.factoryReleaseReason="stage review made no progress" | .onHold=true' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "marker followed by an owner hold starts nothing and removes no label" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear label remove' '$STUB_LOG' && ! grep -q -- '--remove-label needs-human' '$STUB_LOG'"

claim released 0
jq '.factoryReleaseReason="stage review made no progress" | .ownerAskedAt="2020-01-01T00:00:00Z"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "marker followed by an owner question already asked starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear label remove' '$STUB_LOG' && ! grep -q -- '--remove-label needs-human' '$STUB_LOG'"

claim released 0
jq '.factoryReleaseReason="stage review made no progress" | .heldQuestions=["Which billing plan should apply?"]' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "marker with an unanswered owner question starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear label remove' '$STUB_LOG' && ! grep -q -- '--remove-label needs-human' '$STUB_LOG'"

claim released 0
jq '.factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"security"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "marker with a security label starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear label remove' '$STUB_LOG' && ! grep -q -- '--remove-label needs-human' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"

claim released 0
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "needs-human without a marker still starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear label remove' '$STUB_LOG' && ! grep -q -- '--remove-label needs-human' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"

claim released 0
jq '.onHold=true | .factoryLabelRemovalTicketPending=true | .factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a pending record with an owner hold starts nothing, removes no label and keeps the records" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear label remove' '$STUB_LOG' && ! grep -q -- '--remove-label needs-human' '$STUB_LOG' && jq -e '.factoryLabelRemovalTicketPending==true and .factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==5' '$F' >/dev/null"
rm -f "$STUB_LINEAR_LABELS_FILE"

claim released 0
jq '.heldQuestions=["Which billing plan should apply?"] | .factoryLabelRemovalPrPending=true | .factoryLabelRemovalPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a pending pull request label removal with an unanswered owner question starts nothing, removes no label and keeps the record" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q -- '--remove-label needs-human' '$STUB_LOG' && jq -e '.factoryLabelRemovalPrPending==true and .factoryLabelRemovalPr==5' '$F' >/dev/null"

echo "--- 29: a factory-parked claim whose attempts are used up asks the owner and starts no worker"
claim released 2
jq '.factoryReleaseReason="no live worker after 2 recovery attempts"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "no worker is started" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the owner is asked with one comment and ownerAskedAt" "[ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && jq -e '.ownerAskedAt != null and .attempts==2' '$F' >/dev/null"
ok "no factory label removal is attempted" "! grep -q 'linear label remove' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- 30: a Done or Canceled ticket starts no worker and changes no status, label, attempt or claim field"
claim released 0
cp "$F" "$T/claim.before"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_STATE=Done run)
ok "a Done ticket exits 0" "[ $rc = 0 ]"
ok "a Done ticket starts no worker and makes no Linear write" "! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'orca linear status set' '$STUB_LOG' && ! grep -q 'orca linear label' '$STUB_LOG' && ! grep -q 'orca linear comment' '$STUB_LOG'"
ok "a Done ticket bumps no attempt and writes no claim field" "cmp -s '$F' '$T/claim.before'"
ok "a Done ticket takes no pr-5 lock" "! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
ok "the sweep reports the Done ticket" "grep -q 'ticket is Done, leaving the claim for cleanup/finish' '$T/log/out' && grep -q 'ticket is Done, leaving the claim for cleanup/finish' '$SFT/logs/factory.jsonl'"

claim released 0
cp "$F" "$T/claim.before"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_STATE=Canceled run)
ok "a Canceled ticket exits 0" "[ $rc = 0 ]"
ok "a Canceled ticket starts no worker, takes no lock and makes no Linear write" "! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'orca linear status set' '$STUB_LOG' && ! grep -q 'orca linear label' '$STUB_LOG' && ! grep -q 'orca linear comment' '$STUB_LOG' && ! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
ok "a Canceled ticket bumps no attempt and writes no claim field" "cmp -s '$F' '$T/claim.before'"
ok "the sweep reports the Canceled ticket" "grep -q 'ticket is Canceled, leaving the claim for cleanup/finish' '$T/log/out'"

claim released 0
cp "$F" "$T/claim.before"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_STATE_MISSING=1 run)
ok "a missing Linear state exits 0, starts no worker and writes nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'orca linear status set' '$STUB_LOG' && cmp -s '$F' '$T/claim.before'"
ok "the missing-state skip is printed and logged" "grep -q 'skip ENG-1 PR 5: could not read the Linear state of ENG-1' '$T/log/out' && grep -q 'could not read the Linear state of ENG-1' '$SFT/logs/factory.jsonl'"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_STATE='' run)
ok "an empty Linear state exits 0, starts no worker and writes nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'orca linear status set' '$STUB_LOG' && cmp -s '$F' '$T/claim.before'"
ok "the empty-state skip is printed and logged" "grep -q 'skip ENG-1 PR 5: could not read the Linear state of ENG-1' '$T/log/out' && grep -q 'could not read the Linear state of ENG-1' '$SFT/logs/factory.jsonl'"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_FAIL=1 run)
ok "a failed Linear read exits 0, starts no worker and writes nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'orca linear status set' '$STUB_LOG' && cmp -s '$F' '$T/claim.before'"
ok "the failed Linear read skip is printed and logged" "grep -q 'could not read the Linear labels of ENG-1' '$T/log/out' && grep -q 'could not read the Linear labels of ENG-1' '$SFT/logs/factory.jsonl'"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_STATE="In Progress" run)
ok "an In Progress ticket still starts exactly one worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and .stage==\"fix\"' '$F' >/dev/null"
ok "the released claim is returned to In Progress" "grep -q 'orca linear status set ENG-1 --to In Progress' '$STUB_LOG'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 31: an unfinished stale-review fix is retried on a later sweep and then raised to the owner"
claim review 0
jq '.awaitingDiffSha="oldsha0000000000"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 run)
ok "exits 0" "[ $rc = 0 ]"
ok "the first sweep clears the approval and starts one fix worker" "[ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && ! grep -qx merge-approved '$STUB_LABELS_FILE'"
ok "the first sweep records attempts 1 with the pending head and PR" "jq -e '.attempts==1 and .staleReviewPending==true and .pendingStaleReviewHead==\"aaa111\" and (.pendingStaleReviewPr|tostring)==\"5\"' '$F' >/dev/null"
# The worker dies or finishes without pushing: settle its dispatch, release the PR lock, same head.
jq '.stage="released" | .dispatchId=null' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
GH_TRY_FAST=1 "$SFT/bin/clear-approval.sh" --dry ENG-1 5 > "$T/log/dry-clear" 2>&1; dryrc=$?
ok "clear-approval --dry now reports nothing for the already-cleared approval" "[ $dryrc = 0 ] && ! grep -q '^WOULD ' '$T/log/dry-clear'"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 run)
ok "exits 0" "[ $rc = 0 ]"
ok "the second sweep starts one more fix worker although merge-approved is already gone" "[ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && ! grep -qx merge-approved '$STUB_LABELS_FILE' && grep -q 'stale factory review or owner approval' '$SFT/logs/factory.jsonl'"
ok "attempts is 2 and the marker still records the unchanged head" "jq -e '.attempts==2 and .staleReviewPending==true and .pendingStaleReviewHead==\"aaa111\"' '$F' >/dev/null"
jq '.stage="released" | .dispatchId=null' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 run)
ok "exits 0" "[ $rc = 0 ]"
ok "the exhausted sweep starts no third worker" "! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the owner is raised exactly once with one label add and one comment" "[ \$(grep -c 'orca linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ]"
ok "ownerAskedAt is recorded and attempts stay 2" "jq -e '.ownerAskedAt != null and .attempts==2' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 31b: a stale-review fix is verified once the PR head moves, and --dry leaves the claim unchanged"
claim review 0
jq '.awaitingDiffSha="oldsha0000000000"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 run)
ok "the first sweep starts one fix worker and records the pending head" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and .staleReviewPending==true and .pendingStaleReviewHead==\"aaa111\"' '$F' >/dev/null"
jq '.stage="released" | .dispatchId=null' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
cp "$F" "$T/claim.before"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=bbb222 run_dry)
ok "the dry sweep reports no fixable blocker and starts no worker" "[ $rc = 0 ] && grep -q 'no fixable blocker' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'WOULD start' '$T/log/out'"
ok "the dry sweep leaves the claim byte-for-byte unchanged" "cmp -s '$F' '$T/claim.before'"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=bbb222 run)
ok "the real sweep reports no fixable blocker and starts no second worker" "[ $rc = 0 ] && grep -q 'no fixable blocker' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the moved head clears the marker and both pending fields" "jq -e '.staleReviewPending==false and (.pendingStaleReviewHead // null)==null and (.pendingStaleReviewPr // null)==null' '$F' >/dev/null"
ok "the verification is logged and attempts is not bumped again" "grep -q 'stale review fix for PR 5 verified after head moved' '$SFT/logs/factory.jsonl' && jq -e '.attempts==1' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 32: a leftover start head cannot erase a newer stale blocker after a fresh review and a new stale event"
# Start a stale fix at head aaa111.
claim review 0
jq '.awaitingDiffSha="oldsha0000000000"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 STUB_DIFF_TEXT='diff --git a c' run)
ok "the first sweep starts one fix worker and records the pending head" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and .staleReviewPending==true and .pendingStaleReviewHead==\"aaa111\" and (.pendingStaleReviewPr|tostring)==\"5\"' '$F' >/dev/null"
jq '.stage="released" | .dispatchId=null' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
# The head moves to bbb222 and a fresh factory review is posted, then the code moves to ccc222 and the review is voided.
printf 'findings\n' > "$T/review.md"
printf 'QA: PASS\nAC1: fresh review posted\n' > "$T/qa-valid.md"
: > "$STUB_LOG"
rc=0; STUB_HEAD_SHA=bbb222 STUB_DIFF_TEXT='diff --git a c' "$SFT/bin/review-comment.sh" ENG-1 5 APPROVED "$T/review.md" "$T/qa-valid.md" reviewer-model qa-model > "$T/rc32.out" 2>&1 || rc=$?
ok "the fresh review posts and clears the stale marker and both leftover pending fields" "[ $rc = 0 ] && jq -e '.reviewApproved==true and .staleReviewPending==false and (.pendingStaleReviewHead // null)==null and (.pendingStaleReviewPr // null)==null' '$F' >/dev/null"
# A leftover marker recorded before a new stale event must also be dropped by clear-approval.sh itself.
jq '.pendingStaleReviewHead="aaa111" | .pendingStaleReviewPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
GH_TRY_FAST=1 STUB_HEAD_SHA=ccc222 STUB_DIFF_TEXT='diff --git a d' "$SFT/bin/clear-approval.sh" ENG-1 5 > "$T/log/clear32" 2>&1; rc=$?
ok "clear-approval.sh voids the review, records a new stale event and drops the old pending head and PR" "[ $rc = 0 ] && jq -e '.reviewApproved==false and .staleReviewPending==true and (.pendingStaleReviewHead // null)==null and (.pendingStaleReviewPr // null)==null' '$F' >/dev/null"
# The next sweep sees the new stale blocker at head ccc222 and must start a worker, not verify the old aaa111 fix.
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=ccc222 STUB_DIFF_TEXT='diff --git a d' run)
ok "the next sweep starts a worker for the new stale blocker instead of reporting no fixable blocker" "[ $rc = 0 ] && grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'no fixable blocker' '$T/log/out' && jq -e '.attempts==2 and .staleReviewPending==true and .pendingStaleReviewHead==\"ccc222\"' '$F' >/dev/null"
ok "the old start head is not logged as verified" "! grep -q 'stale review fix for PR 5 verified after head moved' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 33: a handed-back ticket resumes with its owner ask fields cleared, attempts reset, and one fix worker as round 1"
claim released 2
jq '.ownerAskedAt="2020-01-01T00:00:00Z" | .ownerAskBlocker="1 unresolved review thread(s)" | .ownerAskLabelPending=false | .ownerAskCommentPending=false | .factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "one fix worker starts as round 1 of 2" "[ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'fix worker started for PR 5: blocker 1 unresolved review thread(s), round 1 of 2' '$SFT/logs/factory.jsonl'"
ok "the five owner ask fields are gone and attempts is 1" "jq -e '.attempts==1 and (has(\"ownerAskedAt\")|not) and (has(\"ownerAskBlocker\")|not) and (has(\"ownerAskLabelPending\")|not) and (has(\"ownerAskCommentPending\")|not) and (has(\"factoryReleaseReason\")|not)' '$F' >/dev/null"

echo "--- 34: a ticket still carrying needs-human stays with the owner and changes nothing"
claim released 2
jq '.ownerAskedAt="2020-01-01T00:00:00Z" | .ownerAskBlocker="1 unresolved review thread(s)" | .ownerAskLabelPending=false | .ownerAskCommentPending=false | .factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
cp "$F" "$T/claim.before"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0 and starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the sweep reports the ticket is already with the owner" "grep -q 'already with the owner' '$T/log/out'"
ok "the claim is byte-for-byte unchanged" "cmp -s '$F' '$T/claim.before'"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- 35: unreadable Linear labels are not a hand-back and leave the claim unchanged"
claim released 2
jq '.ownerAskedAt="2020-01-01T00:00:00Z" | .ownerAskBlocker="1 unresolved review thread(s)" | .ownerAskLabelPending=false | .ownerAskCommentPending=false | .factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
cp "$F" "$T/claim.before"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_FAIL=1 run)
ok "exits 0 and starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the unreadable labels skip is reported" "grep -q 'skip ENG-1 PR 5: could not read the Linear labels or state of ENG-1' '$T/log/out'"
ok "the claim is byte-for-byte unchanged" "cmp -s '$F' '$T/claim.before'"

echo "--- 36: a pending owner comment with the label removed is a hand-back: fields clear and no late comment is sent"
claim released 2
jq '.ownerAskLabelPending=false | .ownerAskCommentPending=true | .ownerAskBlocker="1 unresolved review thread(s)"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "no late owner comment is sent" "! grep -q 'linear comment add ENG-1' '$STUB_LOG'"
ok "the owner ask fields clear and the sweep continues to start one fix worker as round 1" "[ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (has(\"ownerAskLabelPending\")|not) and (has(\"ownerAskCommentPending\")|not) and (has(\"ownerAskBlocker\")|not)' '$F' >/dev/null"

echo "--- 37: a pending needs-human label is still retried and its fields are kept"
claim released 2
jq '.ownerAskLabelPending=true | .ownerAskCommentPending=false | .ownerAskBlocker="1 unresolved review thread(s)"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_LABEL_FAIL=1 run)
ok "exits 0 and starts nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the label notification is retried" "grep -q 'linear label add ENG-1 --label needs-human' '$STUB_LOG'"
ok "the owner ask fields stay pending and ownerAskedAt is not recorded" "jq -e '.ownerAskLabelPending==true and .ownerAskCommentPending==false and .ownerAskBlocker==\"1 unresolved review thread(s)\" and (.ownerAskedAt//null)==null and .attempts==2' '$F' >/dev/null"

echo "--- 38: needs-human added again after a hand-back is respected because the factory marker was cleared"
claim released 2
jq '.ownerAskedAt="2020-01-01T00:00:00Z" | .ownerAskLabelPending=false | .ownerAskCommentPending=false | .factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "the hand-back sweep with no blocker clears the factory marker and resets attempts" "[ $rc = 0 ] && jq -e '.attempts==0 and (has(\"factoryReleaseReason\")|not) and (has(\"ownerAskedAt\")|not)' '$F' >/dev/null"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "the re-added needs-human label starts nothing on the next sweep" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'owner-only hold (Linear ticket label)' '$T/log/out'"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- 39: --dry on a handed-back claim prints WOULD resume and leaves the claim unchanged"
claim released 2
jq '.ownerAskedAt="2020-01-01T00:00:00Z" | .ownerAskLabelPending=false | .ownerAskCommentPending=false | .factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
cp "$F" "$T/claim.before"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run_dry)
ok "exits 0" "[ $rc = 0 ]"
ok "prints WOULD resume for the hand-back" "grep -q 'WOULD resume ENG-1: handed back by the owner (needs-human removed)' '$T/log/out'"
ok "the dry run leaves the claim byte-for-byte unchanged" "cmp -s '$F' '$T/claim.before'"
ok "the dry run starts no worker and posts no notification" "! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear comment add' '$STUB_LOG' && ! grep -q 'linear label add' '$STUB_LOG'"

echo "--- 40: a released claim counts as active before its capacity reservation is released so a second sweep waits"
claim released 0
mkdir -p "$SFT/state/claims/test-app/ENG-2"
jq -n --arg n "2020-01-01T00:00:00Z" '{issue:"ENG-2",repo:"acme/test-app",owner:"factory-lead",startedAt:$n,attempts:0,stage:"released",stageStartedAt:$n,updatedAt:$n}' > "$SFT/state/claims/test-app/ENG-2/state.json"
cp "$SFT/intake-policy.json" "$T/pol.bak"
jq '.limits.maxConcurrentImplementations=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
prlist "[$(entry 5 factory/ENG-1 '[]' clean), $(entry 6 factory/ENG-2 '[]' clean)]"
mkdir -p "$T/slot"
: > "$T/slot/summary"; : > "$T/slot/runs"
SLOT_NESTED_PRLIST="[$(entry 6 factory/ENG-2 '[]' clean)]"
export SLOT_SUMMARY_FILE="$T/slot/summary" SLOT_SENTINEL="$T/slot/sentinel" SLOT_NESTED_OUT="$T/slot/nested-out" SLOT_RUN_LOG="$T/slot/runs" SLOT_NESTED_PRLIST
cp "$SFT/bin/run.sh" "$T/run.sh.real"
cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
. "$(dirname "$0")/lib.sh"
echo "run $*" >> "$SLOT_RUN_LOG"
"$SF/bin/claimctl.sh" active --summary > "$SLOT_SUMMARY_FILE" 2>&1
if [ ! -e "$SLOT_SENTINEL" ]; then
  : > "$SLOT_SENTINEL"
  printf '%s\n' "$SLOT_NESTED_PRLIST" > "$STUB_PRLIST_FILE"
  GH_TRY_FAST=1 "$SF/bin/remediate.sh" > "$SLOT_NESTED_OUT" 2>&1
fi
exit 0
EOS
chmod +x "$SFT/bin/run.sh"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "exits 0" "[ $rc = 0 ]"
ok "the claim counts as active before the capacity reservation is released" "[ \"\$(cat '$T/slot/summary')\" = '1 active, 0 held' ]"
ok "the nested sweep reports waiting for a free implementation slot" "grep -q 'waiting for a free implementation slot (1 active, limit 1)' '$T/slot/nested-out'"
ok "only the first sweep invokes run.sh" "[ \$(wc -l < '$T/slot/runs' | tr -d ' ') = 1 ]"
ok "the nested sweep starts no second worker" "! grep -q 'fix worker started' '$T/slot/nested-out'"
ok "the main sweep does not start ENG-2 either" "! grep -q 'fix worker started for ENG-2' '$T/log/out'"
mv "$T/pol.bak" "$SFT/intake-policy.json"
rm -rf "$SFT/state/claims/test-app/ENG-2"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
"$SFT/bin/lock.sh" release pr-6 >/dev/null 2>&1
unset SLOT_SUMMARY_FILE SLOT_SENTINEL SLOT_NESTED_OUT SLOT_RUN_LOG SLOT_NESTED_PRLIST

echo "--- 41: a factory-parked claim with needs-human keeps its marker after a failed start and restarts on the next sweep"
claim released 0
jq '.factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
printf '#!/bin/bash\nexit 1\n' > "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "the first sweep exits 0" "[ $rc = 0 ]"
ok "the first failed start restores stage released and keeps the factory release marker" "jq -e '.stage==\"released\" and .factoryReleaseReason==\"stage review made no progress\" and .attempts==0' '$F' >/dev/null"
ok "the first failed start keeps the Linear status at the released state and never sets In Progress" "grep -q 'orca linear status set ENG-1 --to Todo' '$STUB_LOG' && ! grep -q 'orca linear status set ENG-1 --to In Progress' '$STUB_LOG'"
ok "no pr-5 lock is left behind by the failed start" "! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "the second sweep exits 0 and starts one fix worker despite the needs-human ticket label" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and .stage==\"fix\"' '$F' >/dev/null"
ok "the second sweep removes the factory-added needs-human label and clears the marker" "grep -q '^orca linear label remove ENG-1 --label needs-human' '$STUB_LOG' && jq -e '(.factoryReleaseReason // \"\") == \"\"' '$F' >/dev/null"
rm -f "$STUB_LINEAR_LABELS_FILE"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 42: a pending owner notification is retried only after the live worker and pr lock checks"
claim released 2
jq '.ownerAskLabelPending=false | .ownerAskCommentPending=true | .ownerAskBlocker="1 unresolved review thread(s)"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
"$SFT/bin/lock.sh" acquire pr-5 "fix-OTHER" 90
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a held pr-5 lock skips before retrying the pending owner notification" "[ $rc = 0 ] && ! grep -q 'linear comment add ENG-1' '$STUB_LOG' && grep -q 'the pr-5 lock is held' '$T/log/out' && jq -e '.ownerAskCommentPending==true' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5
jq '.stage="review" | .dispatchId="disp-live"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rc=$(STUB_WORKER_LIVE=1 STUB_UNRESOLVED_THREADS=1 run)
ok "a live worker skips before retrying the pending owner notification" "[ $rc = 0 ] && ! grep -q 'linear comment add ENG-1' '$STUB_LOG' && grep -q 'worker disp-live is live' '$T/log/out'"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- 43: a hand-back folds a pending attemptsDelta, clears the journal directory, and attempts stays reset after reconciliation"
claim released 2
jq '.ownerAskedAt="2020-01-01T00:00:00Z" | .ownerAskBlocker="1 unresolved review thread(s)" | .ownerAskLabelPending=false | .ownerAskCommentPending=false | .factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
mkdir -p "$SFT/state/claims/test-app/ENG-1/pending-updates"
printf '{"attemptsDelta":1,"set":{"handbackProbe":"folded"}}\n' > "$SFT/state/claims/test-app/ENG-1/pending-updates/update-old.json"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "exits 0" "[ $rc = 0 ]"
ok "the hand-back folds the pending update before resetting attempts" "jq -e '.attempts==0 and .handbackProbe==\"folded\" and (has(\"ownerAskedAt\")|not)' '$F' >/dev/null"
ok "the hand-back clears the pending-updates directory" "[ ! -d '$SFT/state/claims/test-app/ENG-1/pending-updates' ]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "the next sweep reconciles nothing and attempts stays reset" "[ $rc = 0 ] && jq -e '.attempts==0' '$F' >/dev/null"

echo "--- 44: an unknown start result with a dispatch keeps the claim at stage fix with its recorded dispatch"
claim released 0
jq '.factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_START_RAW='{"ok":false,"result":{"dispatchId":"disp-unknown-1","state":"outcome_unknown","failedStage":"turn_start","lastError":"start outcome not observed"}}' STUB_WORKER_START_RC=1 run)
ok "exits 0" "[ $rc = 0 ]"
ok "unknown with a dispatch is not restored to released" "jq -e '.stage==\"fix\" and .dispatchId==\"disp-unknown-1\" and .attempts==0 and .factoryReleaseReason==\"stage review made no progress\"' '$F' >/dev/null"
ok "the unknown start is reported distinctly and keeps the Linear status out of In Progress" "grep -q 'stage fix start result unknown' '$T/log/out' && ! grep -q 'orca linear status set ENG-1 --to In Progress' '$STUB_LOG' && ! grep -q 'orca linear status set ENG-1 --to Todo' '$STUB_LOG'"
ok "the unknown start releases the pr-5 lock and logs no worker_start event" "! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1 && ! grep -q '\"event\":\"worker_start\"' '$SFT/logs/factory.jsonl'"

echo "--- 45: an unknown start result without a dispatch keeps the claim at stage fix with no dispatch"
claim released 0
jq '.factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_START_RAW='{"ok":false,"error":{"message":"timed out waiting for worker"}}' STUB_WORKER_START_RC=0 run)
ok "exits 0" "[ $rc = 0 ]"
ok "unknown without a dispatch stays at stage fix and is not restored to released" "jq -e '.stage==\"fix\" and (has(\"dispatchId\")|not) and .attempts==0 and .factoryReleaseReason==\"stage review made no progress\"' '$F' >/dev/null"
ok "the unknown start without a dispatch is reported distinctly" "grep -q 'stage fix start result unknown' '$T/log/out'"

echo "--- 45b: a fix start killed by a signal keeps the claim at stage fix as an unknown start result"
claim released 0
jq '.factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
cat > "$SFT/bin/run.sh" <<EOS
#!/bin/bash
exit 143
EOS
chmod +x "$SFT/bin/run.sh"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "signal exits 0" "[ $rc = 0 ]"
ok "a signal-killed fix start is not restored to released and keeps the factory release reason" "jq -e '.stage==\"fix\" and (has(\"releasedAt\")|not) and .attempts==0 and .factoryReleaseReason==\"stage review made no progress\"' '$F' >/dev/null"
ok "the signal-killed fix start prints and logs the unknown-start line naming the signal and a possibly running worker" "grep -q 'skip ENG-1 PR 5: stage fix start result unknown (killed by signal, exit 143; worker may be running)' '$T/log/out' && grep -q 'fix start result unknown for PR 5 (killed by signal, exit 143; worker may be running)' '$SFT/logs/factory.jsonl'"
ok "the signal-killed fix start releases the pr-5 lock and logs no worker_start event" "! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1 && ! grep -q '\"event\":\"worker_start\"' '$SFT/logs/factory.jsonl'"

echo "--- 46: restore skips a claim another process changed while the restore lock was busy"
claim released 0
jq '.factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/claimctl.sh" "$SFT/bin/claimctl.real"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
cat > "$SFT/bin/run.sh" <<EOS
#!/bin/bash
: > "$T/restore-trigger"
exit 1
EOS
cat > "$SFT/bin/claimctl.sh" <<EOS
#!/bin/bash
if [ "\$1" = lock ] && [ -f "$T/restore-trigger" ] && [ ! -f "$T/restore-first" ]; then
  : > "$T/restore-first"
  F="$SFT/state/claims/test-app/ENG-1/state.json"
  jq '.stage="review" | .dispatchId="disp-other" | del(.factoryReleaseReason)' "\$F" > "\$F.tmp.\$\$" && mv "\$F.tmp.\$\$" "\$F"
  exit 1
fi
exec "$SFT/bin/claimctl.real" "\$@"
EOS
chmod +x "$SFT/bin/run.sh" "$SFT/bin/claimctl.sh"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
cp "$SFT/bin/claimctl.real" "$SFT/bin/claimctl.sh"; chmod +x "$SFT/bin/claimctl.sh"; rm -f "$SFT/bin/claimctl.real"
rm -f "$T/restore-trigger" "$T/restore-first"
ok "exits 0" "[ $rc = 0 ]"
ok "the changed claim is left at stage review with the other process dispatch" "jq -e '.stage==\"review\" and .dispatchId==\"disp-other\" and (has(\"releasedAt\")|not)' '$F' >/dev/null"
ok "the skipped restore is logged" "grep -q 'claim changed while restoring the released stage' '$SFT/logs/factory.jsonl'"
ok "the skipped restore does not write the Linear status" "! grep -q 'orca linear status set ENG-1' '$STUB_LOG'"

echo "--- 47: a ticket response with missing or non-array labels or invalid JSON is unreadable, never a hand-back"
for shape in missing null string object parse; do
  case "$shape" in
    missing) RAW_JSON='{"result":{"issue":{"identifier":"ENG-1","title":"Fix"}}}';;
    null) RAW_JSON='{"result":{"issue":{"identifier":"ENG-1","title":"Fix","labels":null}}}';;
    string) RAW_JSON='{"result":{"issue":{"identifier":"ENG-1","title":"Fix","labels":"needs-human"}}}';;
    object) RAW_JSON='{"result":{"issue":{"identifier":"ENG-1","title":"Fix","labels":{"nodes":[{"name":"needs-human"}]}}}}';;
    parse) RAW_JSON='{not valid json';;
  esac
  claim released 2
  jq '.ownerAskedAt="2020-01-01T00:00:00Z" | .ownerAskBlocker="1 unresolved review thread(s)" | .ownerAskLabelPending=false | .ownerAskCommentPending=false | .factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
  cp "$F" "$T/claim.before"
  rm -f "$STUB_LINEAR_LABELS_FILE"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
  rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_RAW="$RAW_JSON" run)
  ok "unreadable labels ($shape): skip without starting or notifying" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear comment add' '$STUB_LOG' && ! grep -q 'linear label add' '$STUB_LOG'"
  ok "unreadable labels ($shape): reported as unreadable and claim unchanged" "grep -q 'could not read the Linear labels or state of ENG-1' '$T/log/out' && cmp -s '$F' '$T/claim.before'"
done

echo "--- 48: a fresh review, a cleared stale approval and the owner approving the current head complete the stale record"
claim awaiting-approval 0
jq '.prNumber=5 | .awaitingDiffSha="oldsha0000000000"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
printf 'findings\n' > "$T/review48.md"
printf 'QA: PASS\nAC1: review for head B\n' > "$T/qa48.md"
: > "$STUB_COMMENTS_FILE"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
rc=0; STUB_HEAD_SHA=bbb222 STUB_DIFF_TEXT='diff --git a b' "$SFT/bin/review-comment.sh" ENG-1 5 APPROVED "$T/review48.md" "$T/qa48.md" reviewer-model qa-model > "$T/rc48-review" 2>&1 || rc=$?
ok "the fresh review posts for head B" "[ $rc = 0 ] && jq -e '.reviewApproved==true and .reviewPostedHead==\"bbb222\"' '$F' >/dev/null"
: > "$SFT/logs/factory.jsonl"
GH_TRY_FAST=1 STUB_HEAD_SHA=bbb222 STUB_DIFF_TEXT='diff --git a b' "$SFT/bin/clear-approval.sh" ENG-1 5 > "$T/rc48-clear" 2>&1
ok "the stale merge-approved label is cleared and the pending flag set" "! grep -qx merge-approved '$STUB_LABELS_FILE' && jq -e '.reviewApproved==true and .staleReviewPending==true and (.pendingStaleReviewHead//null)==null and (.pendingStaleReviewPr//null)==null and .awaitingHead==\"bbb222\"' '$F' >/dev/null"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_HEAD_SHA=bbb222 STUB_DIFF_TEXT='diff --git a b' STUB_UNRESOLVED_THREADS=0 run_keep_comments)
ok "the sweep exits 0 and starts no worker for the completed stale record" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "the stale record is cleared, attempts stays 0 and the current owner approval label stays" "jq -e '.staleReviewPending==false and (.pendingStaleReviewHead//null)==null and (.pendingStaleReviewPr//null)==null and .attempts==0' '$F' >/dev/null && grep -qx merge-approved '$STUB_LABELS_FILE'"
ok "the sweep reports no fixable blocker and logs the completed record" "grep -q 'no fixable blocker' '$T/log/out' && grep -q 'stale review record complete for PR 5' '$SFT/logs/factory.jsonl'"
rc=$(STUB_HEAD_SHA=bbb222 STUB_DIFF_TEXT='diff --git a b' STUB_UNRESOLVED_THREADS=0 run_keep_comments)
ok "a later sweep still starts no worker and changes no attempts" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && jq -e '.attempts==0 and .staleReviewPending==false' '$F' >/dev/null"

echo "--- 49: a stale owner approval does not clear the stale review record"
claim review 0
printf 'findings\n' > "$T/review49.md"
printf 'QA: PASS\nAC1: review for head B\n' > "$T/qa49.md"
: > "$STUB_COMMENTS_FILE"
STUB_HEAD_SHA=bbb222 STUB_DIFF_TEXT='diff --git a b' "$SFT/bin/review-comment.sh" ENG-1 5 APPROVED "$T/review49.md" "$T/qa49.md" reviewer-model qa-model > "$T/rc49-review" 2>&1
jq '.awaitingDiffSha="oldsha0000000000" | .staleReviewPending=true | .pendingStaleReviewHead="bbb222" | .pendingStaleReviewPr=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_HEAD_SHA=bbb222 STUB_DIFF_TEXT='diff --git a b' STUB_UNRESOLVED_THREADS=0 run_keep_comments)
ok "the stale approval leaves the stale record intact and still starts one fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.staleReviewPending==true and .pendingStaleReviewHead==\"bbb222\" and (.pendingStaleReviewPr|tostring)==\"5\"' '$F' >/dev/null"
ok "the stale record is not logged as complete and the stale approval label is cleared" "! grep -q 'stale review record complete' '$SFT/logs/factory.jsonl' && ! grep -qx merge-approved '$STUB_LABELS_FILE'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 50: a Done or Canceled handed-back ticket never has its owner fields, attempts or claim reset"
for st in Done Canceled; do
  claim released 2
  jq '.ownerAskedAt="2020-01-01T00:00:00Z" | .ownerAskBlocker="1 unresolved review thread(s)" | .ownerAskLabelPending=false | .ownerAskCommentPending=false | .factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
  cp "$F" "$T/claim.before"
  rm -f "$STUB_LINEAR_LABELS_FILE"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
  rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_STATE="$st" run)
  ok "$st handed-back ticket exits 0, starts no worker and changes no claim field" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && cmp -s '$F' '$T/claim.before'"
  ok "$st handed-back ticket reports the finished ticket and writes no Linear status or owner notification" "grep -q 'ticket is $st, leaving the claim for cleanup/finish' '$T/log/out' && ! grep -q 'orca linear status set' '$STUB_LOG' && ! grep -q 'orca linear label' '$STUB_LOG' && ! grep -q 'orca linear comment' '$STUB_LOG'"
done

echo "--- 50b: handback_check fails closed when an owner ask's ticket state is missing or null"
claim released 2
jq '.ownerAskedAt="2020-01-01T00:00:00Z" | .ownerAskBlocker="1 unresolved review thread(s)" | .ownerAskLabelPending=false | .ownerAskCommentPending=false | .factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
cp "$F" "$T/claim.before"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_STATE_MISSING=1 run)
ok "a null ticket state exits 0, starts no worker and leaves the claim unchanged" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && cmp -s '$F' '$T/claim.before'"
ok "the null-state skip is reported with a true message, not labels alone" "grep -q 'skip ENG-1 PR 5: could not read the Linear labels or state of ENG-1' '$T/log/out'"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_LINEAR_STATE_MISSING=1 run_dry)
ok "the same null-state skip holds under --dry and changes nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && cmp -s '$F' '$T/claim.before'"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "once the ticket state is readable again the hand-back starts one fix worker as round 1" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (has(\"ownerAskedAt\")|not)' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- 51: a fix start at the review round limit exits 6, parks the claim and charges no attempt"
claim released 0
jq '.factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
rm -f "$T/run-called"
cat > "$SFT/bin/run.sh" <<EOS
#!/bin/bash
: > "$T/run-called"
exit 6
EOS
chmod +x "$SFT/bin/run.sh"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "fix start exit 6: exits 0" "[ $rc = 0 ]"
ok "fix start exit 6: calls run.sh and starts no worker" "[ -f '$T/run-called' ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "fix start exit 6: releases the pr-5 lock" "! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
ok "fix start exit 6: charges no attempt" "jq -e '.attempts==0' '$F' >/dev/null"
ok "fix start exit 6: parks the released claim at stage fix with onHold true and keeps the release reason" "jq -e '.stage==\"fix\" and .onHold==true and .factoryReleaseReason==\"stage review made no progress\"' '$F' >/dev/null"
ok "fix start exit 6: reports the review round limit and logs no failure" "grep -q 'review round limit reached for PR 5' '$SFT/logs/factory.jsonl' && ! grep -qi 'failed' '$T/log/out' && ! grep -qi 'failed' '$SFT/logs/factory.jsonl'"

echo "--- 52: DEV-741 clash-only rounds use limits.maxClashRounds and leave real-problem attempts unchanged"
cp "$SFT/intake-policy.json" "$T/pol.before-741"
jq '.limits.maxRemediationAttempts=3 | .limits.maxClashRounds=10' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"

# AC 1 and AC 2, and AC 6 on a claim without the new field.
claim released 3
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "three used attempts plus a conflict-only blocker starts one fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
ok "the conflict-only round asks no owner question" "! grep -q 'linear comment add' '$STUB_LOG' && ! grep -q 'linear label add' '$STUB_LOG'"
ok "the conflict-only round leaves attempts at 3 and writes clashRounds 1" "jq -e '.attempts==3 and .clashRounds==1 and .stage==\"fix\"' '$F' >/dev/null"
ok "the start log names the clash round kind and limits.maxClashRounds" "grep -q 'fix worker started for PR 5: blocker a conflict with the base branch, round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
ok "the conflict-only round does not add a journaled attempt" "! find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' 2>/dev/null | grep -q ."
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# Dry run also names the clash kind and limit.
claim released 3
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run_dry)
ok "the dry run names the clash round kind and limits.maxClashRounds" "[ $rc = 0 ] && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$T/log/out'"

# AC 3: three used attempts plus a real blocker still asks the owner once and starts no worker.
claim released 3
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "three used attempts plus an unresolved review thread asks the owner once and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ]"
claim released 3
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "three used attempts plus a changes-requested review asks the owner once and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && jq -e '.ownerAskedAt != null and .attempts==3' '$F' >/dev/null"

# AC 4: a mixed round is a real-problem round.
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a conflict together with an unresolved review thread starts one worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
ok "the mixed round increments attempts only and leaves clashRounds at 0" "jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# AC 5: the clash limit asks the owner once, names the limit and starts no worker.
claim released 1
jq '.clashRounds=10' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "reaching the clash limit starts no worker and asks once" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && jq -e '.ownerAskedAt != null' '$F' >/dev/null"
ok "the clash owner comment names limits.maxClashRounds and the used count" "grep -q 'limits.maxClashRounds (10 of 10 base branch repair rounds used)' '$STUB_LOG' && grep -q 'linear comment add ENG-1.*limits.maxClashRounds (10 of 10 base branch repair rounds used)' '$STUB_LOG'"
ok "the clash owner log line names limits.maxClashRounds and the used count" "grep -q 'left with the owner: limits.maxClashRounds (10 of 10 base branch repair rounds used)' '$SFT/logs/factory.jsonl'"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a second sweep at the clash limit asks no second question" "[ $rc = 0 ] && ! grep -q 'linear comment add ENG-1' '$STUB_LOG' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"
claim released 1
jq '.clashRounds=10' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run_dry)
ok "the dry run would ask the owner naming limits.maxClashRounds" "[ $rc = 0 ] && grep -q 'WOULD ask the owner for ENG-1: limits.maxClashRounds (10 of 10 base branch repair rounds used)' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

# Wording guard for the real-problem limit question.
claim released 3
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "the attempts limit question names limits.maxRemediationAttempts and the used count" "grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && grep -q 'linear comment add ENG-1.*limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && grep -q 'left with the owner: limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$SFT/logs/factory.jsonl'"

# Clash journal rescued after a busy claim lock.
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
. "$(dirname "$0")/lib.sh"
"$SF/bin/claimctl.sh" lock "$1" || exit $?
orca orchestration worker-start --worktree test --agent opencode --model test --spec-file /dev/null --for exit --timeout-ms 1 --json >/dev/null 2>&1
exit 0
EOS
chmod +x "$SFT/bin/run.sh"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
"$SFT/bin/lock.sh" release "claim-test-app-ENG-1"
ok "a busy claim lock journals clashRoundsDelta without touching attempts" "[ $rc = 0 ] && grep -rq '\"clashRoundsDelta\":1' '$SFT/state/claims/test-app/ENG-1/pending-updates' && jq -e '(.attempts // 0)==0 and (.clashRounds // 0)==0' '$F' >/dev/null"
ok "a busy claim lock journal also carries lastFixRoundKind for the clash round" "grep -rq '\"lastFixRoundKind\":\"clash\"' '$SFT/state/claims/test-app/ENG-1/pending-updates'"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "the next sweep folds the journaled clash round into clashRounds" "[ $rc = 0 ] && jq -e '.clashRounds==1 and (.attempts // 0)==0' '$F' >/dev/null"
ok "the reconciled clash journal is cleared" "! find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' 2>/dev/null | grep -q ."
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# Hand back resets both counters.
claim released 3
jq '.clashRounds=4 | .clashCountedHead="oldhead" | .lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-old" | .ownerAskedAt="2020-01-01T00:00:00Z" | .ownerAskBlocker="a conflict with the base branch" | .ownerAskLabelPending=false | .ownerAskCommentPending=false | .factoryReleaseReason="stage review made no progress"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "an owner hand back resets both attempts and clashRounds to 0 and clears clashCountedHead" "[ $rc = 0 ] && jq -e '.attempts==0 and .clashRounds==0 and (has(\"clashCountedHead\")|not) and (has(\"ownerAskedAt\")|not)' '$F' >/dev/null"
ok "an owner hand back clears the last fix round record" "jq -e '(has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null"

# Custom policy value and fallback for a bad value.
jq '.limits.maxClashRounds=5' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
claim released 0
jq '.clashRounds=5' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a custom limits.maxClashRounds=5 is honoured at its limit" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'limits.maxClashRounds (5 of 5 base branch repair rounds used)' '$STUB_LOG'"
jq '.limits.maxClashRounds="many"' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
claim released 0
jq '.clashRounds=9' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a bad limits.maxClashRounds value falls back to 10 and still allows round 10" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.clashRounds==10 and (.attempts // 0)==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
jq '.clashRounds=10' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a bad limits.maxClashRounds value reaches the default clash limit at 10" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'limits.maxClashRounds (10 of 10 base branch repair rounds used)' '$STUB_LOG'"
# A conflict as the only blocker reads the required checks for classification only.
claim released 3
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_JSON='[{"name":"build","state":"fail"},{"name":"test","state":"pass"}]' run)
ok "a conflict plus a failed required check with attempts 3 asks the owner and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && jq -e '.ownerAskedAt != null and .attempts==3 and (.clashRounds // 0)==0' '$F' >/dev/null"
ok "the failed check is classified as real without becoming a blocker" "grep -q 'left with the owner: limits.maxRemediationAttempts (3 of 3 fix rounds used), blocker: a conflict with the base branch' '$SFT/logs/factory.jsonl' && ! grep -q 'failed check' '$SFT/logs/factory.jsonl'"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_FAIL=1 run)
ok "a conflict plus an unreadable checks read counts as a real-problem round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null && grep -q 'round 1 of 3, real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]' run)
ok "a conflict with green required checks counts as a clash round" "[ $rc = 0 ] && jq -e '.attempts==0 and .clashRounds==1' '$F' >/dev/null && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_JSON='[{"name":"build","state":"pending"},{"name":"test","state":"pass"}]' run)
ok "a conflict with pending required checks counts as a clash round" "[ $rc = 0 ] && jq -e '.attempts==0 and .clashRounds==1' '$F' >/dev/null && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# Conflict plus review findings: findings affect classification only and never trigger a round alone.
set_review_rounds() { # PR FINDINGS_JSON [ROUNDS_JSON]
  local r=$3
  [ -n "$r" ] || r='[{"round":1,"verdict":"CHANGES_REQUESTED"}]'
  jq --argjson pr "$1" --argjson f "$2" --argjson r "$r" \
    '.reviewRounds={pr:$pr,stop:false,ownerQuestionAt:null,findings:$f,rounds:$r}' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
}
claim released 3
set_review_rounds 5 '[{"id":"F1","blocking":true,"status":"open"}]'
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a conflict plus an open blocking finding at attempts 3 asks the owner and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && jq -e '.ownerAskedAt != null and .attempts==3 and (.clashRounds // 0)==0' '$F' >/dev/null"
ok "the open finding stays out of the owner question and names limits.maxRemediationAttempts" "grep -q 'blocked by a conflict with the base branch and limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && grep -q 'left with the owner: limits.maxRemediationAttempts (3 of 3 fix rounds used), blocker: a conflict with the base branch' '$SFT/logs/factory.jsonl' && ! grep -q 'review finding' '$STUB_LOG' '$T/log/out' '$SFT/logs/factory.jsonl'"
claim released 0
set_review_rounds 5 '[{"id":"F1","blocking":true,"status":"open"}]'
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a conflict plus an open blocking finding below attempts 3 starts a worker and raises attempts only" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null && grep -q 'round 1 of 3, real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
set_review_rounds 5 '[{"id":"F1","blocking":true,"status":"closed"}]'
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a conflict plus only closed findings counts as a clash round" "[ $rc = 0 ] && jq -e '.attempts==0 and .clashRounds==1' '$F' >/dev/null && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
set_review_rounds 5 '[{"id":"F1","blocking":false,"status":"open"}]'
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a conflict plus only open non-blocking findings counts as a clash round" "[ $rc = 0 ] && jq -e '.attempts==0 and .clashRounds==1' '$F' >/dev/null && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
set_review_rounds 6 '[{"id":"F1","blocking":true,"status":"open"}]'
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "open blocking findings of another pull request are ignored and the round counts as clash" "[ $rc = 0 ] && jq -e '.attempts==0 and .clashRounds==1' '$F' >/dev/null && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
jq '.reviewRounds="not an object"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "malformed reviewRounds counts as a real-problem round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null && grep -q 'round 1 of 3, real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
set_review_rounds 5 '[]' '"bad rounds"'
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "reviewRounds with a malformed rounds list counts as a real-problem round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
set_review_rounds 5 '[]' '[{"round":1,"verdict":"CHANGES_REQUESTED"}]'
jq 'del(.reviewRounds.findings) | .reviewApproved=false | .reviewPostedHead="oldhead"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict oldhead)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a changes-requested last round whose findings cannot be read counts as a real-problem round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
jq '.reviewApproved=false | .reviewPostedHead="oldhead"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict oldhead)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "an older claim without reviewRounds counts a factory CHANGES_REQUESTED verdict on the current head as real" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null && grep -q 'round 1 of 3, real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
jq '.reviewApproved=false | .reviewPostedHead="oldhead"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict otherhead)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "an older claim factory verdict for another head still counts as a clash round" "[ $rc = 0 ] && jq -e '.attempts==0 and .clashRounds==1' '$F' >/dev/null && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 0
set_review_rounds 5 '[{"id":"F1","blocking":true,"status":"open"}]'
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "an open blocking finding alone starts no worker and asks no owner question" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear comment add' '$STUB_LOG' && jq -e '.attempts==0 and (.clashRounds // 0)==0' '$F' >/dev/null && grep -q 'report ENG-1 PR 5: no fixable blocker' '$T/log/out'"
claim review 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a stage review claim with a conflict and no worker starts a fix worker as a clash round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==0 and .clashRounds==1 and .stage==\"fix\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# Review round history built with the real findings.sh record and check commands, so the fixture has the real shape.
printf 'FINDING 1 [blocking]: Keep the public API stable\n' > "$T/f-family.md"
printf 'F1: not fixed - left for a follow-up\n' > "$T/f-family-report.md"
: > "$T/f-approved.md"

claim released 3
rc=0; "$SFT/bin/findings.sh" record ENG-1 5 CHANGES_REQUESTED "$T/f-family.md" oldhead >/dev/null 2>&1 || rc=$?
ok "findings fixture: all three review commands record changes requested, answer not fixed and approve" "[ $rc = 0 ] && jq -e '.reviewRounds.rounds[0].verdict==\"CHANGES_REQUESTED\" and .reviewRounds.findings[0].status==\"open\" and .reviewRounds.findings[0].blocking==true' '$F' >/dev/null"
rc=0; "$SFT/bin/findings.sh" check ENG-1 "$T/f-family-report.md" >/dev/null 2>&1 || rc=$?
ok "findings fixture: not fixed keeps the blocking finding open" "[ $rc = 0 ] && jq -e '.reviewRounds.findings[0].status==\"open\" and (.reviewRounds.findings[0].answer|startswith(\"not fixed -\"))' '$F' >/dev/null"
rc=0; "$SFT/bin/findings.sh" record ENG-1 5 APPROVED "$T/f-approved.md" newhead >/dev/null 2>&1 || rc=$?
ok "findings fixture: APPROVED appends a latest approved round without closing the open finding" "[ $rc = 0 ] && jq -e '.reviewRounds.rounds[-1].verdict==\"APPROVED\" and .reviewRounds.findings[0].status==\"open\"' '$F' >/dev/null"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a conflict after changes requested, not fixed and APPROVED at attempts 3 starts a fix worker and raises clashRounds only" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==3 and .clashRounds==1' '$F' >/dev/null"
ok "the approved-round conflict asks no owner question" "! grep -q 'linear comment add ENG-1' '$STUB_LOG' && ! grep -q 'linear label add ENG-1 --label needs-human' '$STUB_LOG'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

claim released 3
"$SFT/bin/findings.sh" record ENG-1 5 CHANGES_REQUESTED "$T/f-family.md" oldhead >/dev/null 2>&1
"$SFT/bin/findings.sh" check ENG-1 "$T/f-family-report.md" >/dev/null 2>&1
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "without the APPROVED round the same conflict at attempts 3 asks the owner and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && jq -e '.ownerAskedAt != null and .attempts==3 and (.clashRounds // 0)==0' '$F' >/dev/null"
ok "the outstanding finding conflict asks under limits.maxRemediationAttempts" "grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG'"

claim released 0
set_review_rounds 5 '[{"id":"F1","blocking":true,"status":"open"}]' '[{"round":1,"verdict":"APPROVED"}]'
jq '.reviewRounds.findings="unreadable"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a malformed review record whose last round is APPROVED counts as a real-problem round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and (.clashRounds // 0)==0' '$F' >/dev/null && grep -q 'round 1 of 3, real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

matrix_bad=0; matrix_cases=0
for verdict in APPROVED CHANGES_REQUESTED none; do
  for status in open closed; do
    for blocking in true false; do
      case "$verdict" in
        APPROVED) rounds='[{"round":1,"verdict":"CHANGES_REQUESTED"},{"round":2,"verdict":"APPROVED"}]';;
        CHANGES_REQUESTED) rounds='[{"round":1,"verdict":"CHANGES_REQUESTED"}]';;
        none) rounds='[]';;
      esac
      jq -n --argjson rounds "$rounds" --arg status "$status" --argjson blocking "$blocking" \
        '{reviewRounds:{pr:5,stop:false,ownerQuestionAt:null,findings:[{id:"F1",blocking:$blocking,status:$status}],rounds:$rounds}}' > "$T/matrix.json"
      expect=clash
      [ "$verdict" = APPROVED ] || { [ "$status" = open ] && [ "$blocking" = true ] && expect=real; }
      got=clash
      ( export FACTORY_DEFER_PROJECT=1; . "$SFT/bin/lib.sh"; review_rounds_real "$T/matrix.json" 5 ) && got=real
      matrix_cases=$((matrix_cases+1))
      if [ "$got" != "$expect" ]; then
        matrix_bad=$((matrix_bad+1))
        echo "  matrix mismatch: verdict=$verdict status=$status blocking=$blocking expected=$expect got=$got"
      fi
    done
  done
done
ok "all 12 last verdict, finding status and blocking combinations follow the review round rule" "[ $matrix_cases = 12 ] && [ $matrix_bad = 0 ]"

cp "$T/pol.before-741" "$SFT/intake-policy.json"

echo "--- 53: DEV-741 F12 forge review blockers keep a conflict round real and read failures skip"
# A conflict plus an unresolved thread at one used attempt (limit 2) starts a worker and charges attempts only.
claim released 1
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a conflict plus an unresolved thread at one used attempt starts a worker and charges attempts only" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==2 and (.clashRounds // 0)==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# The same at the attempts limit asks the owner once and leaves clashRounds unchanged.
claim released 2
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "a conflict plus an unresolved thread at the attempts limit asks the owner once and leaves clashRounds unchanged" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && jq -e '(.clashRounds // 0)==0 and .attempts==2 and .ownerAskedAt != null' '$F' >/dev/null"

# A conflict plus a changes-requested review at one used attempt starts a worker and charges attempts only.
claim released 1
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "a conflict plus a changes-requested review at one used attempt starts a worker and charges attempts only" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==2 and (.clashRounds // 0)==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim released 2
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "a conflict plus a changes-requested review at the attempts limit asks the owner once and leaves clashRounds unchanged" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && jq -e '(.clashRounds // 0)==0 and .attempts==2 and .ownerAskedAt != null' '$F' >/dev/null"

# A failed read of either forge blocker skips the claim and changes nothing.
claim released 1
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
cp "$F" "$T/reviews-fail-before"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_REVIEWS_FAIL=1 run)
ok "a failed latest reviews read skips the claim and changes nothing" "[ $rc = 0 ] && grep -q 'could not read the changes-requested reviews' '$T/log/out' && grep -q 'could not read the changes-requested reviews of PR 5, skipping' '$SFT/logs/factory.jsonl' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear comment add' '$STUB_LOG' && cmp -s '$F' '$T/reviews-fail-before'"
claim released 1
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
cp "$F" "$T/threads-fail-before"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_THREADS_FAIL=1 run)
ok "a failed unresolved threads read skips the claim and changes nothing" "[ $rc = 0 ] && grep -q 'could not read the unresolved review threads' '$T/log/out' && grep -q 'could not read the unresolved review threads of PR 5, skipping' '$SFT/logs/factory.jsonl' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear comment add' '$STUB_LOG' && cmp -s '$F' '$T/threads-fail-before'"

# No thread and no review stays a clash round.
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "a conflict with no thread and no review stays clash-only" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==0 and .clashRounds==1' '$F' >/dev/null && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# Dry runs for each blocker kind report the same owner question and start nothing.
claim released 2
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run_dry)
ok "the dry run with a conflict and an unresolved thread at the attempts limit asks under limits.maxRemediationAttempts" "[ $rc = 0 ] && grep -q 'WOULD ask the owner for ENG-1: limits.maxRemediationAttempts (2 of 2 fix rounds used), blocker: 1 unresolved review thread(s);a conflict with the base branch' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
claim released 2
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run_dry)
ok "the dry run with a conflict and a changes-requested review at the attempts limit asks under limits.maxRemediationAttempts" "[ $rc = 0 ] && grep -q 'WOULD ask the owner for ENG-1: limits.maxRemediationAttempts (2 of 2 fix rounds used), blocker: a conflict with the base branch;changes requested by alice' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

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

f17_rounds() { # FINDINGS_JSON_ARRAY ROUNDS_JSON_ARRAY -> the reviewRounds object
  jq -nc --argjson f "$1" --argjson r "$2" '{pr:5,stop:false,ownerQuestionAt:null,findings:$f,rounds:$r}'
}
F17_FINDING_ANSWERED=$(jq -nc '{id:"F1",blocking:true,text:"f one",note:null,whyMissed:null,firstRound:1,lastRound:1,status:"open",answer:"not fixed - out of scope",rounds:[1]}')
F17_ROUND_1=$(jq -nc '{round:1,verdict:"CHANGES_REQUESTED",head:"def456",at:"2020-01-01T00:00:00Z",count:1,blocking:1,new:1,repeated:0,ids:["F1"]}')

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
F17_UNANSWERED=$(jq -nc '{id:"F1",blocking:true,text:"f one",note:null,whyMissed:null,firstRound:1,lastRound:1,status:"open",answer:null,rounds:[1]}')
jq --argjson rr "$(f17_rounds "[$F17_UNANSWERED]" "[$F17_ROUND_1]")" \
  '.dispatchId="disp-f17-dead" | .dispatchStage="fix" | .reviewApproved=false | .reviewPostedHead="def456" | .reviewRounds=$rr' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_WORKER_SHOW_STATE=failed run)
ok "F17: a fix dispatch that settled failed is a dead fix, restarts it" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1' '$F' >/dev/null && grep -q 'unaddressed factory review findings for the current head' '$T/log/out'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 PR 153 (F17): a stale answer left on a finding this round never touched does not make a dead fix look finished"
claim fix 0
F17_STALE=$(jq -nc '{id:"F1",blocking:false,text:"an older finding not restated this round",note:null,whyMissed:null,firstRound:1,lastRound:1,status:"open",answer:"not fixed - deferred",rounds:[1]}')
F17_FRESH_UNANSWERED=$(jq -nc '{id:"F2",blocking:true,text:"a new finding this round",note:null,whyMissed:null,firstRound:2,lastRound:2,status:"open",answer:null,rounds:[2]}')
F17_ROUND_2=$(jq -nc '{round:2,verdict:"CHANGES_REQUESTED",head:"def456",at:"2020-01-02T00:00:00Z",count:1,blocking:1,new:1,repeated:0,ids:["F2"]}')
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

echo "--- DEV-658 (F2 b and d): recover.sh followed by remediate.sh starts exactly one worker"
# recover.sh's own PR list and Linear reads need a shape remediate.sh's stub gh/orca do not return
# (headSha and a bare ticket state object), so recover.sh runs with a second, minimal stub directory
# just for this one call; remediate.sh runs right after with this file's normal stubs.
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
run_recover_then_remediate() { # expects CHECKS_JSON set by the caller
  claim fix 0
  NOW=$(date -u +%FT%TZ)
  jq --arg n "$NOW" '.stageStartedAt=$n | .updatedAt=$n | .startedAt=$n' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  rm -f "$STUB_LINEAR_LABELS_FILE"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
  reset_env
  # shellcheck disable=SC2034 # REC_OUT is read by the eval'd ok() assertions below
  REC_OUT=$(PATH="$T/recstub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" GH_TRY_FAST=1 "$SFT/bin/recover.sh" 2>&1)
  rc=$(STUB_CHECKS_JSON="$CHECKS_JSON" run)
}
CHECKS_JSON='[{"name":"build","state":"fail"}]'
run_recover_then_remediate
ok "F2b via recover+remediate: recover.sh hands stage fix to bin/remediate.sh and starts no worker" "printf '%s\n' \"\$REC_OUT\" | grep -q 'PR 5 is owned by bin/remediate.sh' && ! printf '%s\n' \"\$REC_OUT\" | grep -q '^orca orchestration worker-start '"
ok "F2b via recover+remediate: remediate.sh then starts exactly one worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

CHECKS_JSON='[{"name":"build","state":"pass"}]'
run_recover_then_remediate
ok "F2d via recover+remediate: recover.sh hands stage fix to bin/remediate.sh and starts no worker" "printf '%s\n' \"\$REC_OUT\" | grep -q 'PR 5 is owned by bin/remediate.sh' && ! printf '%s\n' \"\$REC_OUT\" | grep -q '^orca orchestration worker-start '"
ok "F2d via recover+remediate: remediate.sh then starts exactly one worker (the review worker)" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"review\"' '$F' >/dev/null"

echo "--- DEV-658 (review round 3): recover.sh's merge-stage branch clears a fix mark with no worker and reruns the merge queue; bin/remediate.sh still fixes the blocker afterwards"
claim ci-wait 0
NOW=$(date -u +%FT%TZ)
jq --arg n "$NOW" '.stageStartedAt=$n | .updatedAt=$n | .startedAt=$n' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
"$SFT/bin/claimctl.sh" set-json ENG-1 startInProgress "$(jq -nc --arg s fix --arg w "$HOME/orca/workspaces/test-app/eng-1-work" --arg at "$NOW" --arg by run-ENG-1-1 '{stage:$s,worktree:$w,at:$at,by:$by}')"
"$SFT/bin/claimctl.sh" set-json ENG-1 fixStartPending '{"attemptsDelta":1,"staleReviewPending":false}'
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
reset_env
# recover.sh backgrounds the real bin/merge.sh with nohup; against these minimal forge stubs it would
# otherwise retry real forge calls for a while, holding the claim and pr-5 locks. A trivial stub in
# its place keeps this test about what recover.sh itself does to the mark and the pending field.
cp "$SFT/bin/merge.sh" "$T/merge.sh.real"
printf '#!/bin/bash\nexit 0\n' > "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
# shellcheck disable=SC2034 # REC_OUT is read by the eval'd ok() assertions below
REC_OUT=$(PATH="$T/recstub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" STUB_WORKER_LIST='{"ok":true,"result":{"workers":[],"scope":{"source":"all"},"nextCursor":null}}' GH_TRY_FAST=1 "$SFT/bin/recover.sh" 2>&1)
for _i in $(seq 1 50); do "$SFT/bin/lock.sh" show pr-5 >/dev/null 2>&1 || break; sleep 0.02; done
cp "$T/merge.sh.real" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
ok "ci-wait none: recover.sh clears the mark and the pending field, then reruns the merge queue" "printf '%s\n' \"\$REC_OUT\" | grep -q 'restarted merge for ENG-1 PR 5' && jq -e '.stage==\"ci-wait\" and .attempts==1 and (has(\"startInProgress\")|not) and (has(\"fixStartPending\")|not)' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "ci-wait none: bin/remediate.sh still starts exactly one fix worker for the unresolved thread" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ]"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 (review round 3): a confirmed fix start whose bookkeeping was never applied is applied once remediate.sh next handles the claim, and only once"
claim fix 0
jq '.dispatchId="disp-confirmed-1" | .dispatchStage="fix"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/claimctl.sh" set-json ENG-1 fixStartPending '{"attemptsDelta":1,"staleReviewPending":false}'
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_WORKER_LIVE=1 run)
ok "sweep 1: applies the pending bookkeeping once, before the attempts and review fields are read, and starts no worker" "[ $rc = 0 ] && jq -e '.attempts==1 and .staleReviewPending==false and (has(\"fixStartPending\")|not) and .dispatchId==\"disp-confirmed-1\"' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
ok "sweep 1: the application is logged" "grep -q 'applied the pending fix start bookkeeping for PR 5' '$SFT/logs/factory.jsonl'"
rc=$(STUB_WORKER_LIVE=1 run)
ok "sweep 2: the field is already gone, so it is not applied a second time and attempts is unchanged" "[ $rc = 0 ] && jq -e '.attempts==1 and (has(\"fixStartPending\")|not)' '$F' >/dev/null && ! grep -q 'applied the pending fix start bookkeeping' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 (F7): the backfill applies only once the claim's dispatchId has moved on from fixStartPending.priorDispatchId"
claim fix 0
jq '.dispatchId="disp-new-1" | .dispatchStage="fix"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/claimctl.sh" set-json ENG-1 fixStartPending '{"attemptsDelta":1,"staleReviewPending":false,"priorDispatchId":"disp-old-1"}'
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_WORKER_LIVE=1 run)
ok "a moved-on dispatchId with dispatchStage fix applies the pending bookkeeping" "[ $rc = 0 ] && jq -e '.attempts==1 and .staleReviewPending==false and (has(\"fixStartPending\")|not) and .dispatchId==\"disp-new-1\"' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
ok "the application is logged" "grep -q 'applied the pending fix start bookkeeping for PR 5' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658 (F7): the same dispatchId as priorDispatchId means the start never happened, so the field is dropped and nothing is charged"
claim fix 0
jq '.dispatchId="disp-old-1" | .dispatchStage="fix"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/claimctl.sh" set-json ENG-1 fixStartPending '{"attemptsDelta":1,"staleReviewPending":false,"priorDispatchId":"disp-old-1"}'
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_WORKER_LIVE=1 run)
ok "an unmoved dispatchId drops the pending bookkeeping and charges no attempt" "[ $rc = 0 ] && jq -e '.attempts==0 and (has(\"fixStartPending\")|not) and .dispatchId==\"disp-old-1\"' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
ok "the drop is logged, not the apply" "grep -q 'dropped a pending fix start bookkeeping for PR 5 left behind by an attempt that never started a worker' '$SFT/logs/factory.jsonl' && ! grep -q 'applied the pending fix start bookkeeping' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-658: a killed fix start with a live worker is adopted on the next sweep"
WT="$HOME/orca/workspaces/test-app/eng-1-work"
rem_row() { # WORKSPACE LIVENESS DISPATCH
  jq -nc --arg w "$1" --arg l "$2" --arg d "$3" '{workspace:$w,liveness:$l,dispatchId:$d,terminalState:"active"}'
}
rem_list() { # ROWS_JSON [SCOPE] [NEXTCURSOR_JSON]
  jq -nc --argjson rows "$1" --arg scope "${2:-all}" --argjson next "${3:-null}" \
    '{ok:true,result:{workers:$rows,scope:{source:$scope},nextCursor:$next}}'
}
rem_sweep1_signal() { # SIGNAL [STAGE] [FACTORY_REASON]
  local sig=$1 stage=${2:-fix} reason=${3:-}
  claim "$stage" 0
  if [ -n "$reason" ]; then
    jq --arg r "$reason" '.factoryReleaseReason=$r' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  fi
  rm -f "$STUB_LINEAR_LABELS_FILE"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
  cp "$SFT/bin/run.sh" "$T/run.sh.real"
  cat > "$SFT/bin/run.sh" <<EOS
#!/bin/bash
. "\$(dirname "\$0")/lib.sh"
W=\$(worktree_of "\$1")
"\$SF/bin/claimctl.sh" set-json "\$1" startInProgress "\$(jq -nc --arg s "\$2" --arg w "\$W" --arg at "\$(date -u +%FT%TZ)" --arg by "run-\$1-\$\$" '{stage:\$s,worktree:\$w,at:\$at,by:\$by}')"
orca orchestration worker-start --worktree "path:\$W" --spec-file /dev/null --for exit --timeout-ms 1800000 --json >/dev/null
kill -$sig \$\$
EOS
  chmod +x "$SFT/bin/run.sh"
  STUB_UNRESOLVED_THREADS=1 run >/dev/null
  cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
}

rem_sweep1_signal TERM fix
ok "adopt setup: sweep 1 keeps the claim at stage fix with mark kept, no dispatch and pr-5 lock released" "jq -e '.stage==\"fix\" and .attempts==0 and .startInProgress.stage==\"fix\" and .startInProgress.worktree==\"$WT\" and (has(\"dispatchId\")|not) and (has(\"releasedAt\")|not)' '$F' >/dev/null && ! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
rc=$(STUB_UNRESOLVED_THREADS=1 ORCA_AGENT_SESSION_ID=bound-chat STUB_WORKER_LIST="$(rem_list "[$(rem_row "repo-id::${WT}" live disp-adopt-1)]")" run)
ok "adopt sweep 2: exits 0, no second worker-start, pr-5 lock not held" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && ! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
ok "adopt sweep 2: records the dispatch at fix, clears the mark, applies the pending bookkeeping as one attempt and logs no worker_start event" "jq -e '.stage==\"fix\" and .dispatchId==\"disp-adopt-1\" and .attempts==1 and .staleReviewPending==false and (has(\"startInProgress\")|not) and (has(\"fixStartPending\")|not)' '$F' >/dev/null && ! grep -q '\"event\":\"worker_start\"' '$SFT/logs/factory.jsonl'"
ok "adopt sweep 2: the adopt line is printed and logged once" "[ \$(grep -c '^skip ENG-1 PR 5: adopted dispatch disp-adopt-1 for stage fix start in progress; no second worker started' '$T/log/out') = 1 ] && [ \$(grep -c 'adopted dispatch disp-adopt-1 for stage fix start in progress at PR 5; no second worker started' '$SFT/logs/factory.jsonl') = 1 ]"
ok "adopt sweep 2: worker-list did not see ORCA_AGENT_SESSION_ID" "grep -qx 'worker-list-env unset' '$STUB_LOG' && ! grep -q 'worker-list-env bound-chat' '$STUB_LOG'"

rem_sweep1_signal TERM fix
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST="$(rem_list '[]')" run)
ok "none sweep 2: exits 0 and starts exactly one fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ]"
ok "none sweep 2: attempts is 1, dispatch is recorded, mark cleared and one worker_start event logged" "jq -e '.stage==\"fix\" and .attempts==1 and .dispatchId==\"disp-1\" and (has(\"startInProgress\")|not)' '$F' >/dev/null && [ \$(grep -c '\"event\":\"worker_start\"' '$SFT/logs/factory.jsonl') = 1 ]"
ok "none sweep 2: the real start holds the pr-5 lock" "[ \"\$('$SFT/bin/lock.sh' show pr-5)\" = fix-ENG-1 ]"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

rem_sweep1_signal KILL fix
cp "$F" "$T/rem-fix-unreadable.before"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST_RAW='not json' run)
ok "unreadable sweep 2: no worker-start, claim unchanged, mark kept, pr-5 lock released" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && cmp -s '$F' '$T/rem-fix-unreadable.before' && jq -e '.stage==\"fix\" and .attempts==0 and .startInProgress.worktree==\"$WT\" and (has(\"dispatchId\")|not)' '$F' >/dev/null && ! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
ok "unreadable sweep 2: no worker_start event and one skip line printed and logged" "! grep -q '\"event\":\"worker_start\"' '$SFT/logs/factory.jsonl' && [ \$(grep -c '^skip ENG-1 PR 5: start in progress and Orca could not be read; starting nothing$' '$T/log/out') = 1 ] && [ \$(grep -c 'start in progress for PR 5 and Orca could not be read; starting nothing' '$SFT/logs/factory.jsonl') = 1 ]"

echo "--- DEV-658 PR 153: the two-row gap through bin/remediate.sh itself"
rem_sweep1_signal TERM fix
jq '.dispatchId="disp-rem-known"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST="$(rem_list "[$(rem_row "repo-id::${WT}" live disp-rem-known), $(rem_row "repo-id::${WT}" live disp-rem-new)]")" run)
ok "remediate.sh: the recorded dispatchId is excluded from the mark's search even though it reads live, the other live row is adopted, no second worker started" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && grep -q 'adopted dispatch disp-rem-new for stage fix start in progress at PR 5; no second worker started' '$SFT/logs/factory.jsonl' && jq -e '.stage==\"fix\" and .dispatchId==\"disp-rem-new\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"

echo "--- DEV-658 (finding 2): a killed fix start with a changes-requested review ends with the same claim, adopted, as a normal start"
rem_sweep1_signal_cr() { # SIGNAL [STAGE]
  local sig=$1 stage=${2:-fix}
  claim "$stage" 0
  rm -f "$STUB_LINEAR_LABELS_FILE"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
  cp "$SFT/bin/run.sh" "$T/run.sh.real"
  cat > "$SFT/bin/run.sh" <<EOS
#!/bin/bash
. "\$(dirname "\$0")/lib.sh"
W=\$(worktree_of "\$1")
"\$SF/bin/claimctl.sh" set-json "\$1" startInProgress "\$(jq -nc --arg s "\$2" --arg w "\$W" --arg at "\$(date -u +%FT%TZ)" --arg by "run-\$1-\$\$" '{stage:\$s,worktree:\$w,at:\$at,by:\$by}')"
orca orchestration worker-start --worktree "path:\$W" --spec-file /dev/null --for exit --timeout-ms 1800000 --json >/dev/null
kill -$sig \$\$
EOS
  chmod +x "$SFT/bin/run.sh"
  STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run >/dev/null
  cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
}
CR_TOKEN=$(jq -cn '{login:"alice",state:"CHANGES_REQUESTED",at:"2026-01-01T00:00:00Z",id:""}' | shasum -a 256 | cut -c1-16)

# Baseline: a normal (not killed) fix start for the same review, to compare the adopted paths against.
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "baseline: a normal fix start charges one attempt and records the pending review and head" "[ $rc = 0 ] && jq -e --arg t \"$CR_TOKEN\" '.attempts==1 and .staleReviewPending==false and .pendingChangesRequested==\$t and .pendingChangesRequestedHead==\"aaa111\" and .pendingChangesRequestedPr==\"5\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# Adopted by bin/remediate.sh's own next sweep.
rem_sweep1_signal_cr TERM fix
ok "cr adopt setup: sweep 1 keeps the claim at fix with a fix mark, no dispatch, attempts unchanged" "jq -e '.stage==\"fix\" and .attempts==0 and .startInProgress.stage==\"fix\" and (has(\"dispatchId\")|not)' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=aaa111 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot STUB_WORKER_LIST="$(rem_list "[$(rem_row "repo-id::${WT}" live disp-cr-remediate)]")" run)
ok "cr adopted by bin/remediate.sh: ends with the same claim as the normal start, no second worker" "[ $rc = 0 ] && jq -e --arg t \"$CR_TOKEN\" '.stage==\"fix\" and .dispatchId==\"disp-cr-remediate\" and .attempts==1 and .staleReviewPending==false and .pendingChangesRequested==\$t and .pendingChangesRequestedHead==\"aaa111\" and .pendingChangesRequestedPr==\"5\" and (has(\"startInProgress\")|not) and (has(\"fixStartPending\")|not)' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=bbb222 STUB_CHECKS_JSON='[{"name":"build","state":"pending"}]' STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "once the pull request head moves the next sweep reconciles the review as handled and starts no second fix worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && jq -e --arg t \"$CR_TOKEN\" '(.handledChangesRequested // \"\") == \$t and (.pendingChangesRequested // null) == null and (.pendingChangesRequestedHead // null) == null and .stage==\"fix\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# The same killed start, this time adopted by the real bin/recover.sh (claim already at stage fix,
# so recover.sh's own merge-stage probe is the one that finds it, not bin/remediate.sh).
rem_sweep1_signal_cr TERM fix
NOW=$(date -u +%FT%TZ)
jq --arg n "$NOW" '.stageStartedAt=$n | .updatedAt=$n | .startedAt=$n' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
# shellcheck disable=SC2034 # REC_OUT is read by the eval'd ok() assertions below
REC_OUT=$(PATH="$T/recstub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" STUB_WORKER_LIST="$(rem_list "[$(rem_row "repo-id::${WT}" live disp-cr-recover)]")" GH_TRY_FAST=1 "$SFT/bin/recover.sh" 2>&1)
ok "cr adopted by bin/recover.sh: adopts under fix and starts no worker" "printf '%s\n' \"\$REC_OUT\" | grep -q 'adopted dispatch disp-cr-recover for stage fix' && ! printf '%s\n' \"\$REC_OUT\" | grep -q '^orca orchestration worker-start '"
ok "cr adopted by bin/recover.sh: ends with the same claim as the normal start" "jq -e --arg t \"$CR_TOKEN\" '.stage==\"fix\" and .dispatchId==\"disp-cr-recover\" and .attempts==1 and .staleReviewPending==false and .pendingChangesRequested==\$t and .pendingChangesRequestedHead==\"aaa111\" and .pendingChangesRequestedPr==\"5\" and (has(\"startInProgress\")|not) and (has(\"fixStartPending\")|not)' '$F' >/dev/null"

echo "--- DEV-658: a mark stage that differs from the claim stage is adopted under the mark's stage"
for mstage in review ci-wait; do
  rem_sweep1_signal TERM "$mstage"
  ok "$mstage mismatch setup: sweep 1 keeps the claim at $mstage with a fix mark, no dispatch" "jq -e --arg s \"$mstage\" '.stage==\$s and .attempts==0 and .startInProgress.stage==\"fix\" and .startInProgress.worktree==\"$WT\" and (has(\"dispatchId\")|not)' '$F' >/dev/null"
  rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST="$(rem_list "[$(rem_row "repo-id::${WT}" live "disp-mismatch-$mstage")]")" run)
  ok "$mstage mismatch live sweep 2: adopts under stage fix, not $mstage, applies the pending bookkeeping as one attempt and starts nothing" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and .dispatchId==\"disp-mismatch-$mstage\" and .attempts==1 and (has(\"startInProgress\")|not) and (has(\"fixStartPending\")|not)' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
  ok "$mstage mismatch live sweep 2: the adopt line names stage fix" "grep -q \"adopted dispatch disp-mismatch-$mstage for stage fix start in progress\" '$T/log/out'"
  "$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

  rem_sweep1_signal TERM "$mstage"
  rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST="$(rem_list '[]')" run)
  ok "$mstage mismatch none sweep 2: starts exactly one fix worker and clears the mark" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1 and .dispatchId==\"disp-1\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"
  "$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
done

echo "--- DEV-658 (F1): a claim at review with a fix mark is probed by the real recover.sh before bin/remediate.sh"
rem_sweep1_signal TERM review
NOW=$(date -u +%FT%TZ)
jq --arg n "$NOW" '.stageStartedAt=$n | .updatedAt=$n | .startedAt=$n' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
reset_env
# shellcheck disable=SC2034 # REC_OUT is read by the eval'd ok() assertions below
REC_OUT=$(PATH="$T/recstub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" STUB_WORKER_LIST="$(rem_list '[]')" GH_TRY_FAST=1 "$SFT/bin/recover.sh" 2>&1)
ok "F1 none: recover.sh starts no worker and hands the claim to bin/remediate.sh at stage fix" "printf '%s\n' \"\$REC_OUT\" | grep -q 'bin/remediate.sh decides the next step' && ! printf '%s\n' \"\$REC_OUT\" | grep -q '^orca orchestration worker-start '"
ok "F1 none: recover.sh moves the claim to stage fix, clears the mark, charges no attempt" "jq -e '.stage==\"fix\" and .attempts==0 and (has(\"startInProgress\")|not)' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST="$(rem_list '[]')" run)
ok "F1 none: bin/remediate.sh then starts exactly one fix worker with the blocker file" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && [ -f '$SFT/tmp/ENG-1-fix.md' ] && grep -q 'blocked by' '$SFT/tmp/ENG-1-fix.md'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

rem_sweep1_signal TERM review
NOW=$(date -u +%FT%TZ)
jq --arg n "$NOW" '.stageStartedAt=$n | .updatedAt=$n | .startedAt=$n' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
reset_env
# shellcheck disable=SC2034 # REC_OUT is read by the eval'd ok() assertions below
REC_OUT=$(PATH="$T/recstub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" STUB_WORKER_LIST="$(rem_list "[$(rem_row "repo-id::${WT}" live disp-f1-live)]")" GH_TRY_FAST=1 "$SFT/bin/recover.sh" 2>&1)
ok "F1 live: recover.sh adopts the dispatch under stage fix and starts no worker" "printf '%s\n' \"\$REC_OUT\" | grep -q 'adopted dispatch disp-f1-live for stage fix' && ! printf '%s\n' \"\$REC_OUT\" | grep -q '^orca orchestration worker-start '"
ok "F1 live: the claim ends at stage fix with the adopted dispatch" "jq -e '.stage==\"fix\" and .dispatchId==\"disp-f1-live\" and (has(\"startInProgress\")|not)' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIVE=1 run)
ok "F1 live: bin/remediate.sh then starts nothing (the worker is already live)" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"

echo "--- DEV-658: a previously released claim is not restored on the adopt and unreadable paths"
rem_sweep1_signal TERM released "stage review made no progress"
ok "released setup: sweep 1 keeps the claim at fix with its release reason and mark, no dispatch" "jq -e '.stage==\"fix\" and .attempts==0 and .factoryReleaseReason==\"stage review made no progress\" and .startInProgress.worktree==\"$WT\" and (has(\"dispatchId\")|not) and (has(\"releasedAt\")|not)' '$F' >/dev/null"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST="$(rem_list "[$(rem_row "repo-id::${WT}" live disp-adopt-rel)]")" run)
ok "released previous adopt: stays at fix with the adopted dispatch, mark cleared, applies the pending bookkeeping as one attempt, not restored to released, no worker_start" "jq -e '.stage==\"fix\" and .dispatchId==\"disp-adopt-rel\" and .attempts==1 and (has(\"releasedAt\")|not) and (has(\"startInProgress\")|not) and (has(\"fixStartPending\")|not) and (has(\"factoryReleaseReason\")|not)' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && ! grep -q '\"event\":\"worker_start\"' '$SFT/logs/factory.jsonl' && ! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"

rem_sweep1_signal KILL released "stage review made no progress"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST_RAW='not json' run)
ok "released previous unreadable: stays at fix with its release reason and mark, not restored, no worker_start" "jq -e '.stage==\"fix\" and .attempts==0 and .factoryReleaseReason==\"stage review made no progress\" and .startInProgress.worktree==\"$WT\" and (has(\"dispatchId\")|not) and (has(\"releasedAt\")|not)' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && ! grep -q '\"event\":\"worker_start\"' '$SFT/logs/factory.jsonl' && ! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"

echo "--- DEV-658: --dry prints WOULD for live, unreadable and none and writes nothing"
for outcome in live unreadable none; do
  rem_sweep1_signal TERM fix
  cp "$F" "$T/rem-dry-$outcome.before"
  case "$outcome" in
    live)
      STUB_WORKER_LIST="$(rem_list "[$(rem_row "repo-id::${WT}" live disp-rdry)]")"
      expected='WOULD adopt ENG-1 PR 5 at fix: live dispatch disp-rdry found for a start in progress';;
    unreadable)
      STUB_WORKER_LIST_RAW='not json'
      expected='WOULD keep ENG-1 PR 5: start in progress and Orca could not be read';;
    none)
      STUB_WORKER_LIST="$(rem_list '[]')"
      expected='WOULD start a fix worker for ENG-1: PR 5';;
  esac
  if [ "$outcome" = live ]; then
    rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST="$STUB_WORKER_LIST" run_dry)
  elif [ "$outcome" = unreadable ]; then
    rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST_RAW="$STUB_WORKER_LIST_RAW" run_dry)
  else
    rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST="$STUB_WORKER_LIST" run_dry)
  fi
  ok "$outcome --dry: prints the WOULD line, leaves the claim byte-for-byte unchanged and starts nothing" "[ $rc = 0 ] && grep -qF '$expected' '$T/log/out' && cmp -s '$F' '$T/rem-dry-$outcome.before' && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG' && ! grep -q '\"event\":\"worker_start\"' '$SFT/logs/factory.jsonl'"
done

echo "--- DEV-658 PR 153 (B1): bin/approvals.sh probes the mark before set-stage merge-queue; a live worker survives both sweeps with no second worker started"
claim awaiting-approval 0
jq '.prNumber=5 | .mergeSubject="fix: thing (#5)" | .repo="acme/test-app"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/claimctl.sh" set-json ENG-1 startInProgress "$(jq -nc --arg s fix --arg w "$WT" --arg at "2026-12-25T17:00:00Z" --arg by run-ENG-1-1 '{stage:$s,worktree:$w,at:$at,by:$by}')"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
jq '.merge.allowBotMerge=true' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
reset_env
STUB_PR_STATE=open STUB_WORKER_LIST="$(rem_list "[$(rem_row "repo-id::${WT}" live disp-b1-live)]")" GH_TRY_FAST=1 "$SFT/bin/approvals.sh" > "$T/log/approvals-out" 2>&1; ARC2=$?
ok "B1: approvals.sh probes the mark and leaves the claim untouched while it is live, no worker-start" "[ $ARC2 = 0 ] && grep -q 'start in progress for ENG-1 (live dispatch disp-b1-live for stage fix); not touching the claim' '$T/log/approvals-out' && jq -e '.stage==\"awaiting-approval\" and .startInProgress.stage==\"fix\" and (has(\"dispatchId\")|not)' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_WORKER_LIST="$(rem_list "[$(rem_row "repo-id::${WT}" live disp-b1-live)]")" run)
ok "B1: remediate.sh then adopts the same live worker under stage fix instead of starting a second one, no worker-start" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and .dispatchId==\"disp-b1-live\" and (has(\"startInProgress\")|not)' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
jq '.merge.allowBotMerge=false' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-741 F14: a clash fix that finished with attempts 3 and clashRounds 1 moves on to review or merge without the real-problem limit"
jq '.limits.maxRemediationAttempts=3 | .limits.maxClashRounds=10 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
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
run_recover_then_remediate_finished_clash() { # REVIEW_APPROVED [HEAD]
  finish_clash_claim "$1" "${2:-}"
  NOW=$(date -u +%FT%TZ)
  jq --arg n "$NOW" '.stageStartedAt=$n | .updatedAt=$n | .startedAt=$n' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
  reset_env
  # shellcheck disable=SC2034 # REC_OUT is read by the eval'd ok() assertions below
  REC_OUT=$(PATH="$T/recstub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" GH_TRY_FAST=1 "$SFT/bin/recover.sh" 2>&1)
  rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 run)
}

cp "$SFT/bin/merge.sh" "$T/merge.sh.real2"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
run_recover_then_remediate_finished_clash true def456
for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
cp "$T/merge.sh.real2" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
ok "F14 recover then remediate, review approved: recover hands the stage fix claim to remediate without releasing it or asking the owner" "printf '%s\n' \"\$REC_OUT\" | grep -q 'stage fix, PR 5 is owned by bin/remediate.sh' && ! printf '%s\n' \"\$REC_OUT\" | grep -q 'released ENG-1' && ! printf '%s\n' \"\$REC_OUT\" | grep -q 'WOULD release'"
ok "F14 recover then remediate, review approved: continues the merge queue with no needs-human and attempts still 3" "[ $rc = 0 ] && grep -q 'continued merge queue for ENG-1 PR 5' '$T/log/out' && ! grep -q 'linear comment add ENG-1' '$STUB_LOG' && ! grep -q 'linear label add ENG-1 --label needs-human' '$STUB_LOG' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==2 and .stage==\"fix\"' '$F' >/dev/null"

run_recover_then_remediate_finished_clash false
ok "F14 recover then remediate, no approval: recover hands the stage fix claim to remediate without releasing it or asking the owner" "printf '%s\n' \"\$REC_OUT\" | grep -q 'stage fix, PR 5 is owned by bin/remediate.sh' && ! printf '%s\n' \"\$REC_OUT\" | grep -q 'released ENG-1' && ! printf '%s\n' \"\$REC_OUT\" | grep -q 'WOULD release'"
ok "F14 recover then remediate, no approval: starts the review worker with no needs-human and attempts still 3" "[ $rc = 0 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && ! grep -q 'linear comment add ENG-1' '$STUB_LOG' && ! grep -q 'linear label add ENG-1 --label needs-human' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==1 and .stage==\"review\"' '$F' >/dev/null"

finish_clash_claim false
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
cp "$SFT/bin/run.sh" "$T/run.sh.real"
printf '#!/bin/bash\nexit 1\n' > "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 run)
cp "$T/run.sh.real" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "F14 a failed review start after a finished clash round raises clashRounds and leaves attempts at 3" "[ $rc = 0 ] && grep -q 'failed to start a review worker for ENG-1 PR 5 after a finished fix' '$T/log/out' && jq -e '.attempts==3 and .clashRounds==2 and .stage==\"fix\"' '$F' >/dev/null"

jq '.clashRounds=10' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 run)
ok "F14 at limits.maxClashRounds a finished clash round asks the owner once and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && jq -e '.ownerAskedAt != null and .attempts==3 and .clashRounds==10' '$F' >/dev/null"
ok "F14 the finished clash round owner question names limits.maxClashRounds and the used count" "grep -q 'limits.maxClashRounds (10 of 10 base branch repair rounds used)' '$STUB_LOG' && grep -q 'left with the owner: limits.maxClashRounds (10 of 10 base branch repair rounds used)' '$SFT/logs/factory.jsonl'"

claim fix 3
jq '.clashRounds=1 | .dispatchId="disp-real" | .dispatchStage="fix" | .lastFixRoundKind="real" | .lastFixRoundDispatch="disp-real"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 run)
ok "F14 the same finished state after a real round still asks the owner under limits.maxRemediationAttempts" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashRounds==1' '$F' >/dev/null"

claim fix 3
jq '.clashRounds=1 | .dispatchId="disp-manual" | .dispatchStage="fix" | .lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-old-clash"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 run)
ok "F14 a clash record from an earlier start followed by a fix without a record counts as real and asks the owner" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashRounds==1' '$F' >/dev/null"

claim fix 3
jq '.clashRounds=1 | .dispatchId="disp-manual-2" | .dispatchStage="fix"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 run)
ok "F14 an older claim without the round record counts as real" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashRounds==1' '$F' >/dev/null"

echo "--- DEV-741 F15: failing required checks alone at stage fix count as a clash round only with base_clash_proof and a clash-allowing review record"
failing_checks_claim() { # ATTEMPTS CLASH [PROOF_BASE]
  claim fix "$1"
  jq --argjson c "${2:-0}" --argjson p "${3:-0}" '
    .clashRounds=$c | .dispatchId="disp-old" | .dispatchStage="fix" |
    (if $p == 1 then .awaitingSince="2026-01-01T00:00:00Z" | .awaitingHead="greenhead" | .checksGreenHead="greenhead" | .checksGreenAt="2026-01-01T00:00:00Z" else . end)
  ' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  rm -f "$STUB_LINEAR_LABELS_FILE"
  printf 'merge-approved\n' > "$STUB_LABELS_FILE"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
}

failing_checks_claim 3 0 1
rc=$(STUB_COMPARE_OK=1 STUB_GREEN_HEAD=greenhead STUB_NEW_HEAD=def456 STUB_OLD_DIFF='diff --git a b' STUB_NEW_DIFF='diff --git a b' STUB_HEAD_SHA=def456 STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' STUB_UNRESOLVED_THREADS=0 run)
ok "F15 proven failing checks with attempts 3 start a fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && ! grep -q 'linear comment add ENG-1' '$STUB_LOG'"
ok "F15 proven failing checks raise clashRounds only and record the clash round kind" "jq -e '.attempts==3 and .clashRounds==1 and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-1\"' '$F' >/dev/null && grep -q 'round 1 of 10, clash round, limit limits.maxClashRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

failing_checks_claim 3 0 0
rc=$(STUB_COMPARE_OK=1 STUB_GREEN_HEAD=greenhead STUB_NEW_HEAD=def456 STUB_OLD_DIFF='diff --git a b' STUB_NEW_DIFF='diff --git a b' STUB_HEAD_SHA=def456 STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' STUB_UNRESOLVED_THREADS=0 run)
ok "F15 unproven failing checks with attempts 3 ask the owner under limits.maxRemediationAttempts and start no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and (.clashRounds // 0)==0' '$F' >/dev/null"

failing_checks_claim 2 0 1
rc=$(STUB_COMPARE_OK=1 STUB_GREEN_HEAD=greenhead STUB_NEW_HEAD=def456 STUB_OLD_DIFF='diff --git a b' STUB_NEW_DIFF='diff --git a b' STUB_HEAD_SHA=def456 STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' STUB_UNRESOLVED_THREADS=1 run)
ok "F15 proven failing checks plus an open review thread are a real-problem round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==3 and (.clashRounds // 0)==0 and .lastFixRoundKind==\"real\"' '$F' >/dev/null && grep -q 'unresolved review thread' '$SFT/tmp/ENG-1-fix.md'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-759: extra review rounds charge extraReviewRounds and not attempts, and keep their own limit"
dev759_claim_with_findings() { # STAGE ATTEMPTS [EXTRA_REVIEW]
  claim "$1" "$2"
  jq --argjson x "${3:-0}" '
    .extraReviewRounds=$x |
    .reviewApproved=false | .reviewPostedHead="def456" |
    .reviewRounds={
      pr:5, stop:false, stopReason:null, ownerQuestionAt:null, resumedAtRound:0,
      findings:[{id:"F1",blocking:true,text:"open finding",note:null,whyMissed:null,ownerChoice:null,firstRound:1,lastRound:4,status:"open",answer:null,rounds:[1,2,3,4]}],
      rounds:[
        {round:1,verdict:"CHANGES_REQUESTED",head:"h1",at:"2020-01-01T00:00:00Z",count:1,blocking:1,new:1,repeated:0,ids:["F1"]},
        {round:2,verdict:"CHANGES_REQUESTED",head:"h2",at:"2020-01-02T00:00:00Z",count:1,blocking:1,new:0,repeated:1,ids:["F1"]},
        {round:3,verdict:"CHANGES_REQUESTED",head:"h3",at:"2020-01-03T00:00:00Z",count:1,blocking:1,new:0,repeated:1,ids:["F1"]},
        {round:4,verdict:"CHANGES_REQUESTED",head:"h4",at:"2020-01-04T00:00:00Z",count:1,blocking:1,new:0,repeated:1,ids:["F1"]}
      ]}
  ' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  rm -f "$STUB_LINEAR_LABELS_FILE"
}
jq '.limits.maxRemediationAttempts=3 | .limits.maxClashRounds=10 | .limits.autoExtraReviewRounds=6 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
dev759_claim_with_findings review 3 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "DEV-759: at maxRemediationAttempts 3 an extra review round whose only blocker is unaddressed review findings starts a fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==3 and .extraReviewRounds==1 and .lastFixRoundKind==\"review\" and .lastFixRoundDispatch==\"disp-1\"' '$F' >/dev/null"
ok "DEV-759: the extra review round log names the extra review round kind and limits.autoExtraReviewRounds" "grep -q 'fix worker started for PR 5: blocker unaddressed factory review findings for the current head, round 1 of 6, extra review round, limit limits.autoExtraReviewRounds' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

jq 'del(.limits.autoExtraReviewRounds)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
dev759_claim_with_findings review 0 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "DEV-759: with the key absent the same claim keeps today's real-problem round and charges attempts" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1 and (.extraReviewRounds // 0)==0 and .lastFixRoundKind==\"real\"' '$F' >/dev/null && grep -q 'round 1 of 3, real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

jq '.limits.autoExtraReviewRounds=6' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
dev759_claim_with_findings fix 0 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' run)
ok "DEV-759: a failing required check next to the findings keeps the round real and charges attempts" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1 and (.extraReviewRounds // 0)==0 and .lastFixRoundKind==\"real\"' '$F' >/dev/null && grep -q 'real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

dev759_claim_with_findings review 0 0
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "DEV-759: a base conflict next to the findings keeps the round real and charges attempts" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1 and (.extraReviewRounds // 0)==0 and .lastFixRoundKind==\"real\"' '$F' >/dev/null && grep -q 'real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

dev759_claim_with_findings review 0 6
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "DEV-759: an exhausted extraReviewRounds asks the owner naming limits.autoExtraReviewRounds and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c 'linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && jq -e '.ownerAskedAt != null and .attempts==0 and .extraReviewRounds==6' '$F' >/dev/null && grep -q 'limits.autoExtraReviewRounds (6 of 6 extra review rounds used)' '$STUB_LOG' && grep -q 'left with the owner: limits.autoExtraReviewRounds (6 of 6 extra review rounds used)' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-759 F16: a person's change request next to open findings stays a real-problem round"
jq '.limits.maxRemediationAttempts=3 | .limits.maxClashRounds=10 | .limits.autoExtraReviewRounds=6 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
dev759_claim_with_findings review 3 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "DEV-759 F16: a person's change request next to open findings asks the owner under limits.maxRemediationAttempts at attempts 3 and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and (.extraReviewRounds // 0)==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

dev759_claim_with_findings review 0 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "DEV-759 F16: a person's change request next to open findings charges attempts and not extraReviewRounds" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1 and (.extraReviewRounds // 0)==0 and .lastFixRoundKind==\"real\"' '$F' >/dev/null && grep -q 'real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-759 F1: a failing or unreadable check at stage review is never an extra review round"
jq '.limits.maxRemediationAttempts=3 | .limits.autoExtraReviewRounds=6 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
dev759_claim_with_findings review 3 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' run)
ok "DEV-759 F1: a failing check at stage review with attempts 3 keeps the round real and asks the owner under limits.maxRemediationAttempts" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and (.extraReviewRounds // 0)==0' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
dev759_claim_with_findings review 0 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_FAIL=1 run)
ok "DEV-759 F1: an unreadable check read at stage review keeps the round real and charges attempts, not extraReviewRounds" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1 and (.extraReviewRounds // 0)==0 and .lastFixRoundKind==\"real\"' '$F' >/dev/null && grep -q 'round 1 of 3, real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-759 F2: a finished extra review round always goes on to its review, also the last one of the budget"
jq '.limits.maxRemediationAttempts=3 | .limits.autoExtraReviewRounds=6 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
claim fix 3
jq '.extraReviewRounds=6 | .dispatchId="disp-review-done" | .dispatchStage="fix" | .lastFixRoundKind="review" | .lastFixRoundDispatch="disp-review-done" | .reviewApproved=false | del(.reviewPostedHead, .reviewPostedAt)' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 run)
ok "DEV-759 F2: at extraReviewRounds 6 of 6 a finished extra round moves on to review with no owner ask" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && ! grep -q 'linear comment add ENG-1' '$STUB_LOG' && ! grep -q 'linear label add ENG-1 --label needs-human' '$STUB_LOG' && grep -q 'moved ENG-1 to stage review' '$T/log/out' && jq -e '.stage==\"review\" and .attempts==3 and .extraReviewRounds==6 and (.ownerAskedAt // null)==null' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

claim fix 3
jq '.extraReviewRounds=6 | .extraReviewRetries=3 | .dispatchId="disp-review-done" | .dispatchStage="fix" | .lastFixRoundKind="review" | .lastFixRoundDispatch="disp-review-done" | .reviewApproved=false | del(.reviewPostedHead, .reviewPostedAt)' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 run)
ok "DEV-759 F3: at extraReviewRetries 3 of 3 a finished extra round asks the owner naming retries and limits.maxRemediationAttempts, not used up review rounds" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 extra review round retries used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .extraReviewRounds==6 and .extraReviewRetries==3' '$F' >/dev/null && ! grep -q 'extra review rounds used' '$STUB_LOG'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-759 F2: a failed first owner ask keeps its round kind and text on retry"
claim fix 3
jq '.extraReviewRounds=6 | .extraReviewRetries=3 | .dispatchId="disp-review-done" | .dispatchStage="fix" | .lastFixRoundKind="review" | .lastFixRoundDispatch="disp-review-done" | .reviewApproved=false | del(.reviewPostedHead, .reviewPostedAt)' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_LINEAR_COMMENT_FAIL=1 run)
ok "DEV-759 F2: a failed first delivery records ownerAskKind review-retry with the comment still pending and no ownerAskedAt" "[ $rc = 0 ] && jq -e '.ownerAskKind==\"review-retry\" and .ownerAskCommentPending==true and .ownerAskLabelPending==false and (.ownerAskedAt // null)==null' '$F' >/dev/null"
# shellcheck disable=SC2034 # read by the ok eval string below
FIRST_RETRY_TEXT=$(grep '^orca linear comment add ENG-1' "$STUB_LOG" | head -1)
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 run)
ok "DEV-759 F2: the retry sends the same extra review round retries text as the first try, not 0 of 3 fix rounds" "[ $rc = 0 ] && jq -e '.ownerAskedAt != null and .ownerAskKind==\"review-retry\"' '$F' >/dev/null && [ -n \"\$FIRST_RETRY_TEXT\" ] && [ \"\$(grep '^orca linear comment add ENG-1' '$STUB_LOG' | head -1)\" = \"\$FIRST_RETRY_TEXT\" ] && grep -q 'limits.maxRemediationAttempts (3 of 3 extra review round retries used)' '$STUB_LOG' && ! grep -q '0 of 3 fix rounds used' '$STUB_LOG'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-759 F1/F3: an open thread is a non-review blocker and a proven failed review start charges nothing"
dev759_claim_with_findings review 0 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "DEV-759 F1: an unresolved review thread next to the findings keeps the round real and charges attempts" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1 and (.extraReviewRounds // 0)==0 and .lastFixRoundKind==\"real\"' '$F' >/dev/null && grep -q 'real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
dev759_claim_with_findings review 3 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_WORKER_START_RAW='{"ok":false,"error":{"message":"clear start failure"}}' STUB_WORKER_START_RC=1 run)
ok "DEV-759 F3: a proven failed review start clears pending and charges no counter" "[ $rc = 0 ] && jq -e '.attempts==3 and (.extraReviewRounds // 0)==0 and (has(\"fixStartPending\")|not) and (has(\"lastFixRoundKind\")|not)' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
dev759_claim_with_findings review 0 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_WORKER_START_RAW='{"ok":false,"result":{"dispatchId":"disp-review-unknown","state":"outcome_unknown","failedStage":"turn_start","lastError":"start outcome not observed"}}' STUB_WORKER_START_RC=1 run)
ok "DEV-759 F3: an unknown review start leaves the review fixStartPending with no charge yet" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and .dispatchId==\"disp-review-unknown\" and .fixStartPending.roundKind==\"review\" and (.extraReviewRounds // 0)==0 and .attempts==0' '$F' >/dev/null"
bash -c '. "$1/bin/lib.sh"; apply_fix_start_update ENG-1 fix disp-review-unknown; apply_fix_start_update ENG-1 fix disp-review-unknown' _ "$SFT" >/dev/null 2>&1
ok "DEV-759 F3: adoption of the unknown review start charges extraReviewRounds once and removes the pending record" "jq -e '.lastFixRoundKind==\"review\" and .lastFixRoundDispatch==\"disp-review-unknown\" and .extraReviewRounds==1 and .attempts==0 and (has(\"fixStartPending\")|not)' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-759 F6: a review round needs an open factory finding from the latest changes-requested review"
make_review_record_after_approved() {
  jq '
    .reviewApproved=false | .reviewPostedHead="def456" |
    .reviewRounds={
      pr:5, stop:false, stopReason:null, ownerQuestionAt:null, resumedAtRound:0,
      findings:[{id:"F1",blocking:true,text:"open finding",note:null,whyMissed:null,ownerChoice:null,firstRound:1,lastRound:3,status:"open",answer:null,rounds:[1,2,3]}],
      rounds:[
        {round:1,verdict:"CHANGES_REQUESTED",head:"h1",at:"2020-01-01T00:00:00Z",count:1,blocking:1,new:1,repeated:0,ids:["F1"]},
        {round:2,verdict:"CHANGES_REQUESTED",head:"h2",at:"2020-01-02T00:00:00Z",count:1,blocking:1,new:0,repeated:1,ids:["F1"]},
        {round:3,verdict:"CHANGES_REQUESTED",head:"h3",at:"2020-01-03T00:00:00Z",count:1,blocking:1,new:0,repeated:1,ids:["F1"]},
        {round:4,verdict:"APPROVED",head:"h4",at:"2020-01-04T00:00:00Z",count:0,blocking:0,new:0,repeated:0,ids:[]}
      ]}
  ' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  rm -f "$STUB_LINEAR_LABELS_FILE"
}
claim review 0
make_review_record_after_approved
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HEAD_SHA=def456 run)
ok "DEV-759 F6: a bot thread after an APPROVED review is a real round charging attempts, not extraReviewRounds" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1 and (.extraReviewRounds // 0)==0 and .lastFixRoundKind==\"real\"' '$F' >/dev/null && grep -q 'real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim review 0
make_review_record_after_approved
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=def456 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "DEV-759 F6: a person's change request after an APPROVED review is a real round charging attempts, not extraReviewRounds" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1 and (.extraReviewRounds // 0)==0 and .lastFixRoundKind==\"real\"' '$F' >/dev/null && grep -q 'real-problem round, limit limits.maxRemediationAttempts' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
claim review 0
jq '
  .reviewApproved=false | .reviewPostedHead="def456" |
  .reviewRounds={
    pr:5, stop:false, stopReason:null, ownerQuestionAt:null, resumedAtRound:0,
    findings:[{id:"F1",blocking:true,text:"closed finding",note:null,whyMissed:null,ownerChoice:null,firstRound:1,lastRound:3,status:"closed",answer:"fixed - done",rounds:[1,2,3]}],
    rounds:[
      {round:1,verdict:"CHANGES_REQUESTED",head:"h1",at:"2020-01-01T00:00:00Z",count:1,blocking:1,new:1,repeated:0,ids:["F1"]},
      {round:2,verdict:"CHANGES_REQUESTED",head:"h2",at:"2020-01-02T00:00:00Z",count:1,blocking:1,new:0,repeated:1,ids:["F1"]},
      {round:3,verdict:"CHANGES_REQUESTED",head:"h3",at:"2020-01-03T00:00:00Z",count:1,blocking:1,new:0,repeated:1,ids:["F1"]}
    ]}
' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HEAD_SHA=def456 run)
ok "DEV-759 F6: a latest changes-requested review with no open factory finding does not qualify as an extra review round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1 and (.extraReviewRounds // 0)==0 and .lastFixRoundKind==\"real\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-759 F3: one lost review worker does not spend the six extra review fix rounds"
jq '.limits.maxRemediationAttempts=3 | .limits.maxClashRounds=10 | .limits.autoExtraReviewRounds=6 | .limits.maxReviewRounds=3 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
dev759_claim_with_findings review 3 1
NOW_F3=$(date -u +%FT%TZ)
jq --arg n "$NOW_F3" '.lastFixRoundKind="review" | .lastFixRoundDispatch="disp-review-done" | .dispatchId="disp-dead-review" | .dispatchStage="review" | .stageStartedAt=$n | .updatedAt=$n' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
reset_env
rc=0; GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/recover-f3-six" 2>&1 || rc=$?
ok "DEV-759 F3: recover relaunches the lost review worker on extraReviewRetries and leaves extraReviewRounds at 1" "[ $rc = 0 ] && grep -q 'resumed ENG-1 at review' '$T/log/recover-f3-six' && jq -e '.stage==\"review\" and .extraReviewRounds==1 and .extraReviewRetries==1 and .attempts==3' '$F' >/dev/null"
f3_ok=1; f3_starts=0
for _i in 2 3 4 5 6; do
  jq '.stage="review" | del(.dispatchId, .dispatchStage, .lastFixRoundKind, .lastFixRoundDispatch, .ownerAskedAt, .ownerAskBlocker, .ownerAskLabelPending, .ownerAskCommentPending, .ownerAskLimitKey, .factoryReleaseReason) | .reviewApproved=false | .reviewPostedHead="def456"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  "$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
  rm -f "$STUB_LINEAR_LABELS_FILE"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
  rc=$(STUB_UNRESOLVED_THREADS=0 run)
  if [ "$rc" = 0 ] && [ "$(grep -c '^orca orchestration worker-start' "$STUB_LOG")" = 1 ] && jq -e '.stage=="fix" and .extraReviewRetries==0' "$F" >/dev/null; then
    f3_starts=$((f3_starts+1))
  else
    f3_ok=0
  fi
done
ok "DEV-759 F3: with the key at 6 and one lost review worker, all six extra review fix rounds start and none asks the owner" "[ $f3_ok = 1 ] && [ $f3_starts = 5 ] && jq -e '.extraReviewRounds==6 and .extraReviewRetries==0 and (.ownerAskedAt // null)==null' '$F' >/dev/null && ! grep -q 'linear comment add ENG-1' '$STUB_LOG'"

echo "--- DEV-759 F3: real scripts through a fourth review, extra fix, lost review and lost merge keep every counter right"
cp "$SFT/bin/merge.sh" "$T/merge.real759"
printf 'QA: PASS\n' > "$T/wf759-qa.md"
printf 'No findings.\n' > "$T/wf759-approved.md"
workflow_state_ok() { # LABEL ATTEMPTS EXTRA_REVIEW REREVIEW_RETRIES
  ok "DEV-759 workflow $1" "jq -e --argjson a '$2' --argjson x '$3' --argjson r '$4' '.attempts==\$a and (.extraReviewRounds // 0)==\$x and (.extraReviewRetries // 0)==\$r' '$F' >/dev/null"
}
jq '.limits.maxRemediationAttempts=3 | .limits.maxClashRounds=10 | .limits.autoExtraReviewRounds=6 | .limits.maxReviewRounds=3 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
for A in 3 1; do
  rm -rf "$SFT/state/claims/test-app/ENG-1"
  claim review "$A"
  "$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1 || true
  setup_ok=1
  for i in 1 2 3; do
    printf 'FINDING 1 [blocking]: Workflow finding %s\n' "$i" > "$T/wf759-$i.md"
    reset_env
    rc=0; "$SFT/bin/review-comment.sh" ENG-1 5 CHANGES_REQUESTED "$T/wf759-$i.md" "$T/wf759-qa.md" reviewer-model qa-model > "$T/log/wf$A-setup$i" 2>&1 || rc=$?
    [ "$rc" = 0 ] || setup_ok=0
  done
  ok "DEV-759 workflow attempts $A setup: three changes-requested reviews are recorded with no stop" "[ $setup_ok = 1 ] && jq -e '.reviewRounds.stop==false and ([.reviewRounds.rounds[] | select(.verdict==\"CHANGES_REQUESTED\")] | length)==3' '$F' >/dev/null"
  workflow_state_ok "attempts $A setup counts: attempts $A extraReviewRounds 0 extraReviewRetries 0" "$A" 0 0

  printf 'FINDING 1 [blocking]: Workflow finding 4\n' > "$T/wf759-4.md"
  reset_env
  rc=0; "$SFT/bin/review-comment.sh" ENG-1 5 CHANGES_REQUESTED "$T/wf759-4.md" "$T/wf759-qa.md" reviewer-model qa-model > "$T/log/wf$A-step1" 2>&1 || rc=$?
  ok "DEV-759 workflow attempts $A step 1: fourth changes-requested review starts an extra round without stopping" "[ $rc = 0 ] && grep -q 'changesRequested=4' '$T/log/wf$A-step1' && jq -e '.reviewRounds.stop==false and ([.reviewRounds.rounds[] | select(.verdict==\"CHANGES_REQUESTED\")] | length)==4' '$F' >/dev/null"
  workflow_state_ok "attempts $A step 1 counts: attempts $A extraReviewRounds 0 extraReviewRetries 0" "$A" 0 0

  prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
  rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' run)
  ok "DEV-759 workflow attempts $A step 2: remediate starts an extra fix worker charging extraReviewRounds only" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .lastFixRoundKind==\"review\" and .lastFixRoundDispatch==\"disp-1\"' '$F' >/dev/null && grep -q 'extra review round, limit limits.autoExtraReviewRounds' '$SFT/logs/factory.jsonl'"
  workflow_state_ok "attempts $A step 2 counts: attempts $A extraReviewRounds 1 extraReviewRetries 0" "$A" 1 0
  "$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1 || true

  reset_env
  rc=0; "$SFT/bin/run.sh" ENG-1 review stub/a > "$T/log/wf$A-step3" 2>&1 || rc=$?
  ok "DEV-759 workflow attempts $A step 3: a review worker starts at stage review with no prNumber on the claim" "[ $rc = 0 ] && jq -e '.stage==\"review\" and .dispatchId==\"disp-1\" and (has(\"prNumber\")|not) and .reviewApproved==false' '$F' >/dev/null && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
  workflow_state_ok "attempts $A step 3 counts: attempts $A extraReviewRounds 1 extraReviewRetries 0" "$A" 1 0

  reset_env
  prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
  rc=0; GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/wf$A-step4" 2>&1 || rc=$?
  ok "DEV-759 workflow attempts $A step 4: recover relaunches the lost review worker on extraReviewRetries" "[ $rc = 0 ] && grep -q 'resumed ENG-1 at review' '$T/log/wf$A-step4' && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"
  workflow_state_ok "attempts $A step 4 counts: attempts $A extraReviewRounds 1 extraReviewRetries 1" "$A" 1 1

  reset_env
  rc=0; "$SFT/bin/review-comment.sh" ENG-1 5 APPROVED "$T/wf759-approved.md" "$T/wf759-qa.md" reviewer-model qa-model > "$T/log/wf$A-step5" 2>&1 || rc=$?
  ok "DEV-759 workflow attempts $A step 5: the re-review approves the pull request" "[ $rc = 0 ] && jq -e '.reviewApproved==true and .reviewPostedHead==\"def456\" and .reviewRounds.rounds[-1].verdict==\"APPROVED\"' '$F' >/dev/null"
  workflow_state_ok "attempts $A step 5 counts: attempts $A extraReviewRounds 1 extraReviewRetries 1" "$A" 1 1

  cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
echo "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
  chmod +x "$SFT/bin/merge.sh"
  reset_env
  prlist '[{"number":5,"state":"open","title":"t","headSha":"def456","mergeable":"clean"}]'
  rc=0; GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/wf$A-step6" 2>&1 || rc=$?
  cp "$T/merge.real759" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
  ok "DEV-759 workflow attempts $A step 6: recover continues the approved extra round by restarting merge on extraReviewRetries" "[ $rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/wf$A-step6'"
  workflow_state_ok "attempts $A step 6 counts: attempts $A extraReviewRounds 1 extraReviewRetries 2" "$A" 1 2
done

# restore the policy expected by the DEV-757 suite (no extra review rounds configured)
cp "$SFT/intake-policy.json" "$T/pol.after-dev759"
jq 'del(.limits.autoExtraReviewRounds)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
echo "--- DEV-757: a stale review after a finished clash round starts a new review on the clash counter"
cp "$SFT/bin/clear-approval.sh" "$SFT/bin/clear-approval.sh.real"
cat > "$SFT/bin/clear-approval.sh" <<'EOS'
#!/bin/bash
if [ "$1" != "--dry" ]; then
  printf 'clear-approval lock %s args %s\n' "$("$HOME/.orca/software-factory/bin/lock.sh" show pr-5 2>/dev/null || true)" "$*" >> "$STUB_LOG"
fi
exec bash "$HOME/.orca/software-factory/bin/clear-approval.sh.real" "$@"
EOS
chmod +x "$SFT/bin/clear-approval.sh"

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

stale_clash_claim
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "a stale review after a finished clash round starts a review worker, asks no owner question and leaves attempts at 3" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && ! grep -q 'orca linear comment add' '$STUB_LOG' && ! grep -q 'orca linear label add ENG-1 --label needs-human' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==1 and .staleReviewPending==true' '$F' >/dev/null"
ok "the real clear-approval.sh ran once under the pr-5 lock and released it" "[ \$(grep -c '^clear-approval lock fix-ENG-1 args ENG-1 5$' '$STUB_LOG') = 1 ] && ! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1 && ! grep -qx merge-approved '$STUB_LABELS_FILE'"

stale_clash_claim '.lastFixRoundKind="real"'
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "the same stale review after a recorded real round still asks the owner under limits.maxRemediationAttempts" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashRounds==1' '$F' >/dev/null"

stale_clash_claim '.reviewRounds={pr:5,stop:false,ownerQuestionAt:null,findings:[{"id":"F1","blocking":true,"status":"open"}],rounds:[{"round":1,"verdict":"CHANGES_REQUESTED"}]}'
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "the same stale review with an open blocking finding is still a real-problem round and asks the owner" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashRounds==1' '$F' >/dev/null"

stale_clash_claim
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=1 run)
ok "a stale review together with an unresolved review thread is still a real-problem round and asks the owner" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashRounds==1' '$F' >/dev/null"

stale_clash_claim
cp "$F" "$T/stale-clash-dry-before"
cp "$STUB_LABELS_FILE" "$T/stale-clash-dry-labels-before"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run_dry)
ok "the dry run on a stale clash review prints the WOULD review line and changes nothing" "[ $rc = 0 ] && grep -q 'WOULD move ENG-1 to stage review' '$T/log/out' && ! grep -q '^clear-approval lock' '$STUB_LOG' && cmp -s '$F' '$T/stale-clash-dry-before' && cmp -s '$STUB_LABELS_FILE' '$T/stale-clash-dry-labels-before' && [ ! -s '$SFT/logs/factory.jsonl' ]"
cp "$SFT/bin/clear-approval.sh.real" "$SFT/bin/clear-approval.sh"; chmod +x "$SFT/bin/clear-approval.sh"; rm -f "$SFT/bin/clear-approval.sh.real"

echo "--- DEV-757: a hand-started fix after a proven clash is a clash round when it finishes"
hand_clash_claim() { # EXTRA_JQ
  claim fix 3
  jq '.clashRounds=1 | .dispatchId="disp-hand" | .dispatchStage="fix" |
      .reviewApproved=false | .clashCountedHead="oldhead"'"${1:+ | }${1:-}" "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  : > "$STUB_LABELS_FILE"
  rm -f "$STUB_LINEAR_LABELS_FILE"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
}

hand_clash_claim
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "a hand-started fix for a head recorded in clashCountedHead starts a review, asks nothing and keeps attempts at 3" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && ! grep -q 'orca linear comment add' '$STUB_LOG' && ! grep -q 'orca linear label add ENG-1 --label needs-human' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==1 and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-hand\" and (has(\"clashCountedHead\")|not)' '$F' >/dev/null"
ok "the hand-started clash round is logged for the audit trail" "grep -q 'hand-started clash round for PR 5' '$SFT/logs/factory.jsonl'"

hand_clash_claim
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=othersha STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "a hand-started fix with a mismatching merge base stays real and asks the owner under limits.maxRemediationAttempts" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashCountedHead==\"oldhead\"' '$F' >/dev/null"

hand_clash_claim
rc=$(STUB_COMPARE_OK=0 STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "a hand-started fix whose merge base read fails stays real and asks the owner" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashCountedHead==\"oldhead\"' '$F' >/dev/null"

hand_clash_claim '.lastFixRoundKind="real" | .lastFixRoundDispatch="disp-real" | .dispatchId="disp-real"'
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "a hand-started looking fix with a recorded real round stays real and asks the owner" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashRounds==1' '$F' >/dev/null"

hand_clash_claim '.dispatchId="disp-rc-hand" | .dispatchStage="root-cause" | .attempts=2 | .clashCountedHead="def456" | .fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}] | .rootCause={pr:5,tries:1,dispatch:"disp-rc-hand",startedAt:"2026-01-01T00:00:00Z"}'
rc=$(STUB_WORKER_SHOW_STATE=succeeded STUB_COMPARE_OK=1 STUB_MERGE_BASE=def456 STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "a finished root-cause hand-on with clashCountedHead set is not a hand-started clash round and writes no clash kind" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && ! grep -q 'hand-started clash round for PR 5' '$SFT/logs/factory.jsonl' && jq -e '.stage==\"review\" and .attempts==2 and .clashRounds==1 and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null"

hand_clash_claim '.reviewApproved=true | .reviewPostedHead="def456"'
cp "$SFT/bin/merge.sh" "$T/merge.sh.real4"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
cp "$T/merge.sh.real4" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
ok "an approved-for-the-current-head hand-started clash variant continues the merge queue and clears clashCountedHead with the clash round" "[ $rc = 0 ] && grep -q 'continued merge queue for ENG-1 PR 5' '$T/log/out' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==2 and (has(\"clashCountedHead\")|not)' '$F' >/dev/null"

echo "--- DEV-757 review fixes: round record spending, stale clash edge cases and proof clearing"
finish_clash_claim true def456
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
cp "$SFT/bin/merge.sh" "$T/merge.sh.real-f1"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
cp "$T/merge.sh.real-f1" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
ok "F1: a finished clash round counted on merge continuation spends lastFixRoundKind and lastFixRoundDispatch in the same write" "[ $rc = 0 ] && grep -q 'continued merge queue for ENG-1 PR 5' '$T/log/out' && jq -e '.attempts==3 and .clashRounds==2 and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null"

hand_clash_stale_claim() {
  hand_clash_claim
  jq '.awaitingDiffSha="oldsha0000000000" | .reviewApproved=false' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  printf 'merge-approved\n' > "$STUB_LABELS_FILE"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
}
hand_clash_stale_claim
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F3: a proven hand-started clash fix whose push left the owner approval stale starts a review on the clash counter and clears the stale label" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && ! grep -q 'orca linear comment add' '$STUB_LOG' && ! grep -qx merge-approved '$STUB_LABELS_FILE' && grep -qx awaiting-merge-approval '$STUB_LABELS_FILE' && jq -e '.attempts==3 and .clashRounds==1 and (has(\"clashCountedHead\")|not) and .staleReviewPending==true' '$F' >/dev/null"

stale_clash_claim
prlist "[$(entry 5 factory/ENG-1 '[]' conflict def456)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F4: a stale review next to a new conflict after a finished clash round stays a real-problem round and asks the owner under limits.maxRemediationAttempts" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashRounds==1' '$F' >/dev/null"

stale_clash_claim
rc=$(STUB_PR_LABEL_REMOVE_FAIL=1 STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F5: a stale clash approval clear that cannot be confirmed by re-reading the claim and label skips the review and logs one line" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'moved ENG-1 to stage review' '$T/log/out' && [ \$(grep -c 'could not confirm the stale review or approval state' '$SFT/logs/factory.jsonl') = 1 ] && grep -qx merge-approved '$STUB_LABELS_FILE' && jq -e '.attempts==3 and .clashRounds==1 and (.staleReviewPending // false)==false and (has(\"clashCountedHead\")|not)' '$F' >/dev/null"

stale_clash_claim '.clashRounds=10'
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F7: a stale clash approval at limits.maxClashRounds is cleared before the owner question on the finished-fix path" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxClashRounds (10 of 10 base branch repair rounds used)' '$STUB_LOG' && ! grep -qx merge-approved '$STUB_LABELS_FILE' && grep -qx awaiting-merge-approval '$STUB_LABELS_FILE' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashRounds==10 and .staleReviewPending==true' '$F' >/dev/null"

cp "$SFT/bin/run.sh" "$T/run.sh.real-f2"
cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
exit "${STUB_RUN_RC:-5}"
EOS
chmod +x "$SFT/bin/run.sh"
hand_clash_claim
rc=$(STUB_RUN_RC=5 STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F2: a busy stage review start (exit 5) keeps the clashCountedHead proof and the clash kind for the fix dispatch" "[ $rc = 0 ] && grep -q 'stage review busy' '$T/log/out' && ! grep -q 'orca linear comment add' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==1 and .clashCountedHead==\"oldhead\" and .stage==\"fix\" and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-hand\" and .dispatchId==\"disp-hand\" and .dispatchStage==\"fix\"' '$F' >/dev/null"
hand_clash_claim
rc=$(STUB_RUN_RC=143 STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F2: a signal-killed review start keeps the claim at stage fix with the clash kind and proof" "[ $rc = 0 ] && grep -q 'stage review start result unknown (killed by signal, exit 143' '$T/log/out' && jq -e '.attempts==3 and .clashRounds==1 and .clashCountedHead==\"oldhead\" and .stage==\"fix\" and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-hand\" and .dispatchId==\"disp-hand\" and .dispatchStage==\"fix\"' '$F' >/dev/null"
hand_clash_claim
rc=$(STUB_RUN_RC=1 STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F2: a failed stage review start charges clashRounds once and keeps the clashCountedHead proof and the clash kind for the fix dispatch" "[ $rc = 0 ] && grep -q 'failed to start a review worker' '$T/log/out' && jq -e '.attempts==3 and .clashRounds==2 and .clashCountedHead==\"oldhead\" and .stage==\"fix\" and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-hand\" and .dispatchId==\"disp-hand\" and .dispatchStage==\"fix\"' '$F' >/dev/null"
cp "$T/run.sh.real-f2" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"

cp "$SFT/bin/review-stage.sh" "$T/review-stage.sh.real-f2"
cat > "$SFT/bin/review-stage.sh" <<'EOS'
#!/bin/bash
exit "${STUB_REVIEW_RC:-5}"
EOS
chmod +x "$SFT/bin/review-stage.sh"
jq '.stageRouting.codeReviewer="bot"' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
for _bot_case in 5 1; do
  hand_clash_claim
  rc=$(STUB_REVIEW_RC="$_bot_case" STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
  case "$_bot_case" in
    5) ok "F2: a busy bot review request without starting a review keeps the claim at stage fix with the clash kind and proof" "[ $rc = 0 ] && grep -q 'bot review busy' '$T/log/out' && jq -e '.attempts==3 and .clashRounds==1 and .clashCountedHead==\"oldhead\" and .stage==\"fix\" and ((.onHold // false)==false) and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-hand\" and .dispatchId==\"disp-hand\" and .dispatchStage==\"fix\"' '$F' >/dev/null";;
    1) ok "F2: a failed bot review request charges clashRounds once and keeps the clashCountedHead proof and the clash kind for the fix dispatch" "[ $rc = 0 ] && grep -q 'failed to request a bot review' '$T/log/out' && jq -e '.attempts==3 and .clashRounds==2 and .clashCountedHead==\"oldhead\" and .stage==\"fix\" and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-hand\" and .dispatchId==\"disp-hand\" and .dispatchStage==\"fix\"' '$F' >/dev/null";;
  esac
done
cp "$T/review-stage.sh.real-f2" "$SFT/bin/review-stage.sh"; chmod +x "$SFT/bin/review-stage.sh"
jq 'del(.stageRouting.codeReviewer)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"

echo "--- DEV-757 review fix: a later hand-started fix does not inherit the clash kind left by an unconfirmed review start"
cp "$SFT/bin/run.sh" "$T/run.sh.real-after-clash"
printf '#!/bin/bash\nexit 1\n' > "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
hand_clash_claim
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "setup: the failed review start leaves the clash kind from the hand-started clash round" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-hand\" and .clashCountedHead==\"oldhead\"' '$F' >/dev/null"
cp "$T/run.sh.real-after-clash" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
prlist "[$(entry 5 factory/ENG-1 '[]' clean newhead)]"
rm -f "$STUB_LINEAR_LABELS_FILE"
STUB_HEAD_SHA=newhead STUB_DIFF_TEXT='diff --git a b' STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 "$SFT/bin/run.sh" ENG-1 fix stub/a > "$T/log/after-clash-hand-fix" 2>&1; rc=$?
ok "a later hand-started fix on another head clears the old clash kind and the mismatching clash proof" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and .dispatchStage==\"fix\" and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not) and (has(\"clashCountedHead\")|not)' '$F' >/dev/null"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=newhead STUB_UNRESOLVED_THREADS=0 run)
ok "the later hand-started fix finishes as a real-problem round and asks the owner under attempts, not the clash kind" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .attempts==3 and .clashRounds==2' '$F' >/dev/null"

echo "--- DEV-757 round 3 F1: a proven hand-started clash review keeps counting as a clash round after approval"
hand_clash_claim
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456 | jq -c '. + {state:"open"}')]"
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F1 hand: a proven hand start writes the clash round record with the fix dispatch in the write that spends clashCountedHead" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && ! grep -q 'orca linear comment add' '$STUB_LOG' && jq -e '.stage==\"review\" and .attempts==3 and .clashRounds==1 and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-hand\" and (has(\"clashCountedHead\")|not)' '$F' >/dev/null"
post_review_verdict worker
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1 || true
cp "$SFT/bin/merge.sh" "$T/merge.sh.real-f1-hand"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
reset_env
STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/recover-f1-hand" 2>&1; rrc=$?
for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
cp "$T/merge.sh.real-f1-hand" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
ok "F1 hand: recover before merge.sh counts clashRounds and runs merge.sh without releasing at attempts 3" "[ $rrc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-f1-hand' && ! grep -q 'released ENG-1' '$T/log/recover-f1-hand' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==2 and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null"

cp "$SFT/bin/review-stage.sh" "$T/review-stage.sh.real-f1-bot"
printf '#!/bin/bash\nexit 0\n' > "$SFT/bin/review-stage.sh"; chmod +x "$SFT/bin/review-stage.sh"
jq '.stageRouting.codeReviewer="bot"' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
hand_clash_claim
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F1 hand: a started bot review writes the same clash round record for the fix dispatch and spends the proof" "[ $rc = 0 ] && grep -q 'requested bot review for ENG-1 PR 5' '$T/log/out' && jq -e '.attempts==3 and .clashRounds==1 and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-hand\" and (has(\"clashCountedHead\")|not)' '$F' >/dev/null"
cp "$T/review-stage.sh.real-f1-bot" "$SFT/bin/review-stage.sh"; chmod +x "$SFT/bin/review-stage.sh"
jq 'del(.stageRouting.codeReviewer)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"

echo "--- DEV-757 review round 2 F11: a started clash review waits for its verdict on both routes"
f11_route_sweeps() { # ROUTE
  local route=$1 tag="$1" rc
  if [ "$route" = bot ]; then
    jq '.stageRouting.codeReviewer="bot"' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
  else
    jq 'del(.stageRouting.codeReviewer)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
  fi
  stale_clash_claim
  prlist "[$(entry 5 factory/ENG-1 '[]' clean def456 | jq -c '. + {state:"open"}')]"
  rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
  if [ "$route" = bot ]; then
    ok "$tag sweep 1: starts one bot review for the new head with no owner question" "[ $rc = 0 ] && grep -q 'requested bot review for ENG-1 PR 5' '$T/log/out' && grep -q '^orca orchestration send ' '$STUB_LOG' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'orca linear comment add\|orca linear label add' '$STUB_LOG'"
  else
    ok "$tag sweep 1: starts one review worker for the new head with no owner question" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && ! grep -q 'orca linear comment add\|orca linear label add' '$STUB_LOG'"
  fi
  ok "$tag sweep 1: leaves attempts and clashRounds alone and records the review-start head" "jq -e '.stage==\"review\" and .attempts==3 and .clashRounds==1 and .staleReviewPending==true and .staleReviewStartedHead==\"def456\"' '$F' >/dev/null"
  rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
  ok "$tag sweep 2: nothing is asked, started or counted" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q '^orca orchestration send ' '$STUB_LOG' && ! grep -q 'orca linear comment add' '$STUB_LOG' && ! grep -q 'orca linear label add' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==1 and .stage==\"review\"' '$F' >/dev/null"
  ok "$tag sweep 2: prints exactly one skip line" "[ \$(grep -c '^skip ENG-1 PR 5: ' '$T/log/out') = 1 ]"
  if [ "$route" = bot ]; then
    jq 'del(.stageRouting.codeReviewer)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
  fi
}
for route in worker bot; do f11_route_sweeps "$route"; done

echo "--- DEV-757 review round 2 F11: a new head after the started review and a stale approval with no running review stay real blockers"
stale_clash_claim
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456 | jq -c '. + {state:"open"}')]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
prlist "[$(entry 5 factory/ENG-1 '[]' clean ccc333 | jq -c '. + {state:"open"}')]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=ccc333 STUB_UNRESOLVED_THREADS=0 run)
ok "F11 new head after the review started: still a real blocker and the owner is asked at attempts 3" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==1 and .ownerAskedAt != null and .stage==\"review\"' '$F' >/dev/null"

claim review 3
jq '.prNumber=5 | .clashRounds=1 | .reviewApproved=false | .staleReviewPending=true |
    .awaitingDiffSha="oldsha0000000000" | .dispatchId="disp-old" | .dispatchStage="fix" |
    .lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-old"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456 | jq -c '. + {state:"open"}')]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F11 a stale approval with no running review stays a real blocker and asks the owner at attempts 3" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c 'orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && grep -q 'limits.maxRemediationAttempts (3 of 3 fix rounds used)' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==1 and .ownerAskedAt != null' '$F' >/dev/null"

echo "--- DEV-757 round 3 F10: a new owner approval after a busy start is accepted"
cp "$SFT/bin/run.sh" "$T/run.sh.real-f10"
printf '#!/bin/bash\nexit 5\n' > "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
stale_clash_claim
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F10 recorded clash busy sweep clears the old approval and leaves the clash counts at 3 and 1" "[ $rc = 0 ] && grep -q 'stage review busy' '$T/log/out' && ! grep -q 'could not confirm the stale review or approval state' '$SFT/logs/factory.jsonl' && jq -e '.attempts==3 and .clashRounds==1 and .staleReviewPending==true and .stage==\"fix\"' '$F' >/dev/null && ! grep -qx merge-approved '$STUB_LABELS_FILE'"
cp "$T/run.sh.real-f10" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "F10 recorded clash: a real new owner approval while waiting is accepted and starts the review without a counter move" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && ! grep -q 'orca linear comment add' '$STUB_LOG' && ! grep -q 'could not confirm the stale review or approval state' '$SFT/logs/factory.jsonl' && grep -qx merge-approved '$STUB_LABELS_FILE' && jq -e '.attempts==3 and .clashRounds==1 and .stage==\"review\"' '$F' >/dev/null"

echo "--- DEV-757 review fixes A2: a busy claim lock after a good review start journals the clash record and recovery folds it"
hand_clash_claim
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456 | jq -c '. + {state:"open"}')]"
cp "$SFT/bin/run.sh" "$T/run.sh.real-a2"
cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
"$HOME/.orca/software-factory/bin/run.sh.real-a2" "$@" || exit $?
"$HOME/.orca/software-factory/bin/claimctl.sh" lock ENG-1
exit 0
EOS
mv "$T/run.sh.real-a2" "$SFT/bin/run.sh.real-a2"
chmod +x "$SFT/bin/run.sh"
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
"$SFT/bin/lock.sh" release "claim-test-app-ENG-1" >/dev/null 2>&1 || true
mv "$SFT/bin/run.sh.real-a2" "$T/run.sh.real-a2"; cp "$T/run.sh.real-a2" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "A2 busy lock after a good review start journals the clash record, proof spend and review-start head" "[ $rc = 0 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && [ \$(grep -rl '\"lastFixRoundKind\":\"clash\"' '$SFT/state/claims/test-app/ENG-1/pending-updates' 2>/dev/null | wc -l | tr -d ' ') -ge 1 ] && jq -e '.stage==\"review\" and .attempts==3 and .clashRounds==1 and .clashCountedHead==\"oldhead\"' '$F' >/dev/null"
post_review_verdict worker
ok "A2 the real verdict approves the head while the journal still waits" "jq -e '.reviewApproved==true and .reviewPostedHead==\"def456\"' '$F' >/dev/null"
cp "$SFT/bin/merge.sh" "$T/merge.sh.real-a2"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
reset_env
STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/recover-a2" 2>&1; rrc=$?
for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
cp "$T/merge.sh.real-a2" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
ok "A2 recovery folds the journal and counts the rerun as a clash round instead of releasing at attempts 3" "[ $rrc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-a2' && ! grep -q 'released ENG-1' '$T/log/recover-a2' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==2 and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not) and (has(\"clashCountedHead\")|not)' '$F' >/dev/null"
ok "A2 the folded journal is cleared" "! find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' 2>/dev/null | grep -q ."

echo "--- DEV-757 review fix F14: a direct merge run folds a journaled clash record before spending it"
hand_clash_claim
jq '.attempts=2' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456 | jq -c '. + {state:"open"}')]"
cp "$SFT/bin/run.sh" "$T/run.sh.real-f14"
cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
"$HOME/.orca/software-factory/bin/run.sh.real-f14" "$@" || exit $?
"$HOME/.orca/software-factory/bin/claimctl.sh" lock ENG-1
exit 0
EOS
mv "$T/run.sh.real-f14" "$SFT/bin/run.sh.real-f14"
chmod +x "$SFT/bin/run.sh"
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
"$SFT/bin/lock.sh" release "claim-test-app-ENG-1" >/dev/null 2>&1 || true
mv "$SFT/bin/run.sh.real-f14" "$T/run.sh.real-f14"; cp "$T/run.sh.real-f14" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "F14 setup: busy claim lock after the clash review start journals the clash record" "[ $rc = 0 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && [ \$(grep -rl '\"lastFixRoundKind\":\"clash\"' '$SFT/state/claims/test-app/ENG-1/pending-updates' 2>/dev/null | wc -l | tr -d ' ') -ge 1 ] && jq -e '.stage==\"review\" and .attempts==2 and .clashRounds==1' '$F' >/dev/null"
post_review_verdict worker
ok "F14 setup: the real verdict approves the head while the journal still waits" "jq -e '.reviewApproved==true and .reviewPostedHead==\"def456\"' '$F' >/dev/null"
reset_env
STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 DRY_MERGE=1 "$SFT/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/log/direct-merge-f14" 2>&1 || true
ok "F14 direct merge folds the journal, spends the clash record without charging another clash round" "jq -e '.attempts==2 and .clashRounds==1 and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null && ! find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' 2>/dev/null | grep -q ."
cp "$SFT/bin/merge.sh" "$T/merge.sh.real-f14"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
reset_env
STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/recover-f14" 2>&1; rrc=$?
for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
cp "$T/merge.sh.real-f14" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
ok "F14 after the direct merge the next rerun counts in attempts and does not count clashRounds twice" "[ $rrc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-f14' && ! grep -q 'released ENG-1' '$T/log/recover-f14' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==1 and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null"

echo "--- DEV-805: a direct merge killed after spending a journaled clash record does not count the round twice"
mkdir -p "$T/killstub"
cat > "$T/killstub/gh" <<EOS
#!/bin/bash
case "\$*" in
  *"--json statusCheckRollup"*)
    if [ -f "\$KILL_PID_FILE" ]; then
      _pid=\$(cat "\$KILL_PID_FILE" 2>/dev/null)
      rm -f "\$KILL_PID_FILE"
      if [ -n "\$_pid" ]; then kill -9 "\$_pid" 2>/dev/null; fi
      exit 1
    fi;;
esac
exec "$T/stub/gh" "\$@"
EOS
chmod +x "$T/killstub/gh"
for dev805_stage in review merging; do
  rm -rf "$SFT/state/claims/test-app/ENG-1/pending-updates"
  hand_clash_claim
  jq '.attempts=1' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean def456 | jq -c '. + {state:"open"}')]"
  cp "$SFT/bin/run.sh" "$T/run.sh.real-dev805"
  cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
"$HOME/.orca/software-factory/bin/run.sh.real-dev805" "$@" || exit $?
"$HOME/.orca/software-factory/bin/claimctl.sh" lock ENG-1
exit 0
EOS
  mv "$T/run.sh.real-dev805" "$SFT/bin/run.sh.real-dev805"
  chmod +x "$SFT/bin/run.sh"
  rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
  "$SFT/bin/lock.sh" release "claim-test-app-ENG-1" >/dev/null 2>&1 || true
  mv "$SFT/bin/run.sh.real-dev805" "$T/run.sh.real-dev805"; cp "$T/run.sh.real-dev805" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
  ok "DEV-805 $dev805_stage setup: busy claim lock after the clash review start journals the clash record" "[ $rc = 0 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && [ \$(grep -rl '\"lastFixRoundKind\":\"clash\"' '$SFT/state/claims/test-app/ENG-1/pending-updates' 2>/dev/null | wc -l | tr -d ' ') -ge 1 ] && jq -e '.stage==\"review\" and .attempts==1 and .clashRounds==1' '$F' >/dev/null"
  post_review_verdict worker
  if [ "$dev805_stage" = merging ]; then
    "$SFT/bin/claimctl.sh" set-stage ENG-1 merging
  fi
  ok "DEV-805 $dev805_stage setup: the clash record is in state.json and a journal file, attempts 1 and clashRounds 1" "jq -e '.lastFixRoundKind==\"clash\" and .attempts==1 and .clashRounds==1' '$F' >/dev/null && [ \$(grep -rl '\"lastFixRoundKind\":\"clash\"' '$SFT/state/claims/test-app/ENG-1/pending-updates' 2>/dev/null | wc -l | tr -d ' ') -ge 1 ]"
  if [ "$dev805_stage" = merging ]; then expected_clash_after_kill=2; else expected_clash_after_kill=1; fi
  reset_env
  rm -f "$T/merge-kill.pid"
  rc=$(KILL_PID_FILE="$T/merge-kill.pid" PATH="$T/killstub:$PATH" DRY_MERGE=1 STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 bash -c 'echo $$ > "$KILL_PID_FILE"; exec "$@"' _ "$SFT/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/log/merge-kill-dev805-$dev805_stage" 2>&1; echo $?)
  ok "DEV-805 $dev805_stage direct merge is killed at the first check read after spending the journaled record" "[ $rc = 137 ]"
  ok "DEV-805 $dev805_stage killed merge leaves the claim and PR locks held" "'$SFT/bin/lock.sh' show claim-test-app-ENG-1 >/dev/null 2>&1 && '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
  ok "DEV-805 $dev805_stage after the kill the record and journal are gone and only clashRounds moved as expected" "jq -e '.attempts==1 and .clashRounds==$expected_clash_after_kill and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null && ! find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' 2>/dev/null | grep -q ."
  for _ld in "$SFT/state/locks/claim-test-app-ENG-1" "$SFT/state/locks/pr-test-app-5"; do
    jq '.since="2020-01-01T00:00:00Z"' "$_ld/owner.json" > "$T/lock-owner.$$" && mv "$T/lock-owner.$$" "$_ld/owner.json"
  done
  cp "$SFT/bin/merge.sh" "$T/merge.sh.real-dev805"
  cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
  chmod +x "$SFT/bin/merge.sh"
  reset_env
  STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/recover-dev805-$dev805_stage" 2>&1; rrc=$?
  for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
  cp "$T/merge.sh.real-dev805" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
  ok "DEV-805 $dev805_stage recover exits 0, restarts the merge and does not release the claim" "[ $rrc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-dev805-$dev805_stage' && ! grep -q 'released ENG-1' '$T/log/recover-dev805-$dev805_stage' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG'"
  ok "DEV-805 $dev805_stage recover leaves the record and journal gone, counts the rerun in attempts and keeps clashRounds at $expected_clash_after_kill" "jq -e '.attempts==2 and .clashRounds==$expected_clash_after_kill and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null && ! find '$SFT/state/claims/test-app/ENG-1/pending-updates' -name '*.json' 2>/dev/null | grep -q ."
  "$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1 || true
  "$SFT/bin/lock.sh" release claim-test-app-ENG-1 >/dev/null 2>&1 || true
done

echo "--- DEV-757 review fix: hand-started clash start dry run and failed kind write"
hand_clash_claim
cp "$F" "$T/hand-clash-dry-before"
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run_dry)
ok "the dry run on a finished hand-started clash fix prints the WOULD review line, writes no record and keeps the proof" "[ $rc = 0 ] && grep -q 'WOULD move ENG-1 to stage review' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && cmp -s '$F' '$T/hand-clash-dry-before' && jq -e '.stage==\"fix\" and .attempts==3 and .clashRounds==1 and .clashCountedHead==\"oldhead\" and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null"

JQ_REAL=$(command -v jq)
cat > "$T/stub/jq" <<EOS
#!/bin/bash
if [ "\${STUB_JQ_FAIL_HAND_CLASH_RECORD:-0}" = 1 ]; then
  for _a in "\$@"; do
    case "\$_a" in
      *'.lastFixRoundKind="clash"'*)
        case "\$_a" in *'del(.clashCountedHead)'*) ;; *) exit 1;; esac;;
    esac
  done
fi
exec "$JQ_REAL" "\$@"
EOS
chmod +x "$T/stub/jq"
hand_clash_claim
cp "$F" "$T/hand-writefail-before"
rc=$(STUB_JQ_FAIL_HAND_CLASH_RECORD=1 STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "a failed kind write before the worker review start starts no review, leaves the claim unchanged and retries next sweep" "[ $rc = 0 ] && grep -q 'could not record the hand-started clash round before starting a review worker' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && cmp -s '$F' '$T/hand-writefail-before' && jq -e '.stage==\"fix\" and .clashCountedHead==\"oldhead\" and (has(\"lastFixRoundKind\")|not)' '$F' >/dev/null"
rc=$(STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "the next sweep retries the review start and spends the proof once the start succeeds" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && jq -e '.stage==\"review\" and .attempts==3 and .clashRounds==1 and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-hand\" and (has(\"clashCountedHead\")|not)' '$F' >/dev/null"
jq '.stageRouting.codeReviewer="bot"' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
hand_clash_claim
cp "$F" "$T/hand-writefail-bot-before"
rc=$(STUB_JQ_FAIL_HAND_CLASH_RECORD=1 STUB_COMPARE_OK=1 STUB_MERGE_BASE=oldhead STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "a failed kind write before the bot review request starts no review, leaves the claim unchanged and retries next sweep" "[ $rc = 0 ] && grep -q 'could not record the hand-started clash round before requesting a bot review' '$T/log/out' && ! grep -q '^orca orchestration send ' '$STUB_LOG' && cmp -s '$F' '$T/hand-writefail-bot-before' && jq -e '.stage==\"fix\" and .clashCountedHead==\"oldhead\" and (has(\"lastFixRoundKind\")|not)' '$F' >/dev/null"
jq 'del(.stageRouting.codeReviewer)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
rm -f "$T/stub/jq"

claim fix 0
jq '.clashCountedHead="oldhead"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LABELS_FILE"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 run)
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
ok "F6: a real-problem fix round starting removes clashCountedHead" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and .lastFixRoundKind==\"real\" and (has(\"clashCountedHead\")|not)' '$F' >/dev/null"

echo "--- DEV-757 round 3: counter table over the recorded clash round and follow-up"
# The recorded clash round begins with attempts 1 and clashRounds 1 so each follow-up shows
# which counter moves and by how much; every counted sweep must move exactly one counter by one.
matrix_reset_claim() {
  "$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1 || true
  : > "$STUB_LABELS_FILE"
  rm -f "$STUB_LINEAR_LABELS_FILE"
  claim fix 1
  jq '.clashRounds=1 | .dispatchId="disp-clash-done" | .dispatchStage="fix" |
      .lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-clash-done" |
      .reviewApproved=false' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
  prlist "[$(entry 5 factory/ENG-1 '[]' clean def456 | jq -c '. + {state:"open"}')]"
}
matrix_wait_merge() {
  for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
}

cp "$SFT/bin/merge.sh" "$T/merge.sh.real-matrix"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
cp "$SFT/bin/run.sh" "$T/run.sh.real-matrix"
cp "$SFT/bin/review-stage.sh" "$T/review-stage.sh.real-matrix"

jq 'del(.stageRouting.codeReviewer)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
tag="worker/remediate-clash"
matrix_reset_claim
cp "$F" "$T/matrix-busy-before"
printf '#!/bin/bash\nexit 5\n' > "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
rc=$(run)
cp "$T/run.sh.real-matrix" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
ok "$tag / review start busy: no counter moves (total 0), no record, proof or proof spend changes" "[ $rc = 0 ] && grep -q 'stage review busy' '$T/log/out' && ! grep -q 'orca linear comment add\|orca linear label add' '$STUB_LOG' && cmp -s '$F' '$T/matrix-busy-before'"

rc=$(run)
ok "$tag / review started: no counter moves (total 0), one review worker, no owner question" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && ! grep -q 'orca linear comment add' '$STUB_LOG' && jq -e '.stage==\"review\" and .attempts==1 and .clashRounds==1' '$F' >/dev/null"
ok "$tag / review started: keeps the recorded clash round and spends clashCountedHead" "jq -e '.lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-clash-done\" and (has(\"clashCountedHead\")|not)' '$F' >/dev/null"
post_review_verdict worker
ok "$tag / approved: no counter moves (total 0) before the merge rerun" "jq -e '.reviewApproved==true and .reviewPostedHead==\"def456\" and .attempts==1 and .clashRounds==1' '$F' >/dev/null"
reset_env
STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/matrix-recover" 2>&1
ok "$tag / recover runs before merge.sh: clashRounds +1 (total 1), attempts unchanged, record spent" "grep -q 'restarted merge for ENG-1 PR 5' '$T/log/matrix-recover' && ! grep -q 'released ENG-1' '$T/log/matrix-recover' && jq -e '.attempts==1 and .clashRounds==2 and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null"
matrix_wait_merge
ok "$tag / recover runs before merge.sh: merge.sh started" "grep -q 'merge-stub ENG-1 5' '$STUB_LOG'"
reset_env
STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/matrix-recover-2" 2>&1
rc2=$?
matrix_wait_merge
ok "$tag / merge.sh killed and rerun: attempts +1 (total 1), clashRounds unchanged" "[ $rc2 = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/matrix-recover-2' && ! grep -q 'released ENG-1' '$T/log/matrix-recover-2' && jq -e '.attempts==2 and .clashRounds==2' '$F' >/dev/null && grep -q 'merge-stub ENG-1 5' '$STUB_LOG'"
jq 'del(.stageRouting.codeReviewer)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
cp "$T/merge.sh.real-matrix" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
cp "$T/review-stage.sh.real-matrix" "$SFT/bin/review-stage.sh"; chmod +x "$SFT/bin/review-stage.sh"

echo "--- DEV-757 review fixes A1: a direct merge run spends the clash record so the later rerun counts in attempts"
claim fix 0
jq '.clashRounds=1 | .prNumber=5 | .dispatchId="disp-clash-done" | .dispatchStage="fix" |
    .lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-clash-done" |
    .reviewApproved=false | .clashCountedHead="oldhead" |
    .awaitingDiffSha="oldsha0000000000"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
printf 'merge-approved\n' > "$STUB_LABELS_FILE"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456 | jq -c '. + {state:"open"}')]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 run)
ok "A1 setup: the clash repair starts a review and keeps the clash record" "[ $rc = 0 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && jq -e '.stage==\"review\" and .attempts==0 and .clashRounds==1 and .lastFixRoundKind==\"clash\"' '$F' >/dev/null"
post_review_verdict worker
reset_env
STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 DRY_MERGE=1 "$SFT/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/log/direct-merge-a1" 2>&1 || true
ok "A1 a direct first merge run after review approval spends the clash record without charging another clash round" "jq -e '.attempts==0 and .clashRounds==1 and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null"
cp "$SFT/bin/merge.sh" "$T/merge.sh.real-a1"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
reset_env
STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 "$SFT/bin/recover.sh" > "$T/log/recover-a1" 2>&1; rrc=$?
for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
cp "$T/merge.sh.real-a1" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
ok "A1 the later rerun after the direct merge counts in attempts and does not count clashRounds twice" "[ $rrc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/recover-a1' && ! grep -q 'released ENG-1' '$T/log/recover-a1' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==1 and .clashRounds==1' '$F' >/dev/null"

echo "--- DEV-757 F17: a direct merge rerun at a merge stage still charges one clash round and spends the record"
claim merging 0
jq '.clashRounds=1 | .prNumber=5 | .reviewApproved=true | .reviewPostedHead="def456" | .dispatchId="disp-clash-done" | .dispatchStage="fix" | .lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-clash-done"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LABELS_FILE"
reset_env
STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HEAD_SHA=def456 STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 DRY_MERGE=1 "$SFT/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/log/direct-merge-rerun" 2>&1 || true
ok "F17 a direct merge rerun at stage merging charges one clash round and spends the clash record" "jq -e '.attempts==0 and .clashRounds==2 and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not)' '$F' >/dev/null"

echo "--- DEV-757: real scripts on one claim in auto mode, never parked, count only clashRounds once per round"
jq '.enabled=true | .merge.mode="auto" | .merge.allowBotMerge=false |
    .models |= with_entries(.value=["stub/a","stub/b"]) |
    .limits.maxRemediationAttempts=3 | .limits.maxClashRounds=10 |
    .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' \
  "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
it_reset() { : > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"; rm -f "$STUB_WORKER_STARTED_FILE"; }
it_wait_merge() {
  local i=0
  while [ "$i" -lt 200 ]; do
    if grep -q 'NEEDS HUMAN: CI not green' "$SFT/logs/factory.jsonl" 2>/dev/null && ! "$SFT/bin/lock.sh" show pr-5 >/dev/null 2>&1; then break; fi
    /bin/sleep 0.05; i=$((i+1))
  done
  /bin/sleep 0.05
}
claim review 3
jq '.awaitingSince="2020-01-01T00:00:00Z" | .awaitingHead="greenhead" | .checksGreenHead="greenhead"' "$F" > "$F.tmp.$$" && mv "$F.tmp.$$" "$F"
: > "$STUB_LABELS_FILE"; printf 'merge-approved\n' > "$STUB_LABELS_FILE"
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean def456 | jq -c '. + {state:"open"}')]"
printf 'No findings.\n' > "$T/it-review.md"
printf 'QA: PASS\nAC1: verified\n' > "$T/it-qa.md"
it_reset
STUB_HEAD_SHA=def456 STUB_DIFF_TEXT='diff --git a b' "$SFT/bin/review-comment.sh" ENG-1 5 APPROVED "$T/it-review.md" "$T/it-qa.md" stub/a qa-model > "$T/log/it-approve1" 2>&1
ok "real scripts setup: the real review comment approves the pull request at the current head" "jq -e '.attempts==3 and .reviewApproved==true and .reviewPostedHead==\"def456\" and (.reviewRounds.pr==5)' '$F' >/dev/null"
it_reset
IT_ENV=(STUB_COMPARE_OK=1 STUB_GREEN_HEAD=greenhead STUB_NEW_HEAD=def456
  STUB_OLD_DIFF='diff --git a b' STUB_NEW_DIFF='diff --git a b' STUB_MERGE_BASE=def456
  STUB_HEAD_SHA=def456 STUB_DIFF_TEXT='diff --git a b' STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1
  'STUB_CHECKS_JSON=[{"name":"build","state":"fail"}]')
it_rc=0
env "${IT_ENV[@]}" "$SFT/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/log/it-merge1" 2>&1 || it_rc=$?
ok "real scripts: merge.sh stops on a red required check without parking or writing prNumber" "[ $it_rc = 2 ] && grep -q 'CI failed' '$T/log/it-merge1' && jq -e '(.stage!=\"awaiting-approval\") and (has(\"prNumber\")|not) and (.onHold // false)==false' '$F' >/dev/null"
it_reset
env "${IT_ENV[@]}" "$SFT/bin/recover.sh" > "$T/log/it-recover1" 2>&1; it_rc=$?
it_wait_merge
ok "real scripts: recover proves the base-only failure, records the head and counts one clash round with no owner question" "[ $it_rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/it-recover1' && ! grep -q 'released ENG-1\|linear comment add\|linear label add ENG-1 --label needs-human' '$T/log/it-recover1' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==1 and .clashCountedHead==\"def456\" and (has(\"lastFixRoundKind\")|not) and (.ownerAskedAt // null)==null and (has(\"prNumber\")|not)' '$F' >/dev/null"
it_reset
STUB_HEAD_SHA=def456 STUB_DIFF_TEXT='diff --git a b' STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1 "$SFT/bin/run.sh" ENG-1 fix stub/a > "$T/log/it-handfix" 2>&1; it_rc=$?
ok "real scripts: the hand-started fix keeps the recorded clash proof without a prNumber field" "[ $it_rc = 0 ] && jq -e '.stage==\"fix\" and .dispatchId==\"disp-1\" and .dispatchStage==\"fix\" and .clashCountedHead==\"def456\" and (has(\"prNumber\")|not)' '$F' >/dev/null"
prlist "[$(entry 5 factory/ENG-1 '[]' clean fix456 | jq -c '. + {state:"open"}')]"
IT_ENV2=(STUB_COMPARE_OK=1 STUB_GREEN_HEAD=greenhead STUB_NEW_HEAD=fix456
  STUB_OLD_DIFF='diff --git a b' STUB_NEW_DIFF='diff --git a c' STUB_MERGE_BASE=def456
  STUB_HEAD_SHA=fix456 STUB_DIFF_TEXT='diff --git a c' STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1
  STUB_WORKER_SHOW_STATE=succeeded
  'STUB_CHECKS_JSON=[{"name":"build","state":"pass"}]')
it_reset
env "${IT_ENV2[@]}" "$SFT/bin/remediate.sh" > "$T/log/it-sweep" 2>&1; it_rc=$?
ok "real scripts: the finished hand fix leaves a stale review and the sweep starts a new review on the clash counter with no owner question" "[ $it_rc = 0 ] && grep -q 'moved ENG-1 to stage review' '$T/log/it-sweep' && ! grep -q 'linear comment add\|linear label add ENG-1 --label needs-human' '$STUB_LOG' && jq -e '.stage==\"review\" and .attempts==3 and .clashRounds==1 and .lastFixRoundKind==\"clash\" and .lastFixRoundDispatch==\"disp-1\" and (has(\"clashCountedHead\")|not) and (.ownerAskedAt // null)==null' '$F' >/dev/null && grep -q 'review void' '$SFT/logs/factory.jsonl'"
it_reset
STUB_HEAD_SHA=fix456 STUB_DIFF_TEXT='diff --git a c' "$SFT/bin/review-comment.sh" ENG-1 5 APPROVED "$T/it-review.md" "$T/it-qa.md" stub/a qa-model > "$T/log/it-approve2" 2>&1
ok "real scripts: the fresh review comment approves the new head" "jq -e '.reviewApproved==true and .reviewPostedHead==\"fix456\" and .attempts==3 and .clashRounds==1 and (.staleReviewPending // false)==false' '$F' >/dev/null"
IT_ENV3=(STUB_COMPARE_OK=1 STUB_GREEN_HEAD=greenhead STUB_NEW_HEAD=fix456
  STUB_OLD_DIFF='diff --git a b' STUB_NEW_DIFF='diff --git a b' STUB_MERGE_BASE=def456
  STUB_HEAD_SHA=fix456 STUB_DIFF_TEXT='diff --git a c' STUB_UNRESOLVED_THREADS=0 GH_TRY_FAST=1
  'STUB_CHECKS_JSON=[{"name":"build","state":"fail"}]')
it_reset
env "${IT_ENV3[@]}" "$SFT/bin/recover.sh" > "$T/log/it-recover2" 2>&1; it_rc=$?
it_wait_merge
ok "real scripts: the final recover counts one more clash round, asks nothing and leaves attempts at 3" "[ $it_rc = 0 ] && grep -q 'restarted merge for ENG-1 PR 5' '$T/log/it-recover2' && ! grep -q 'released ENG-1\|linear comment add\|linear label add ENG-1 --label needs-human' '$T/log/it-recover2' '$STUB_LOG' && jq -e '.attempts==3 and .clashRounds==2 and .clashCountedHead==\"fix456\" and (has(\"lastFixRoundKind\")|not) and (has(\"lastFixRoundDispatch\")|not) and (.ownerAskedAt // null)==null' '$F' >/dev/null"

cp "$T/pol.after-dev759" "$SFT/intake-policy.json"

echo "--- DEV-756: follow handedOnTo before starting a fix worker"
ho_rem_claim() { # DISPATCH
  claim released 0
  jq --arg d "$1" '.dispatchId=$d | .dispatchStage="fix" | .attempts=2 |
    .stageStartedAt="2026-01-02T03:04:05Z" | .updatedAt="2026-01-02T03:04:06Z" |
    .staleDispatchIds=["disp-old-stale"]' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
}
rem_claim_snapshot() { jq -c '{stage,dispatchStage,attempts,stageStartedAt,updatedAt,staleDispatchIds}' "$F"; }

ho_rem_claim disp-1
jq --arg w "$HOME/orca/workspaces/test-app/eng-1-work" '.startInProgress={stage:"fix",worktree:$w,at:"2026-01-02T03:04:05Z",by:"run-ENG-1-1"}' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rem_claim_snapshot > "$T/rem-ho-live.before"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
: > "$SFT/logs/factory.jsonl"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_LIVE="disp-2" run)
rem_claim_snapshot > "$T/rem-ho-live.after"
ok "remediate live handover: no fix start, no start_mark_probe call, claim records disp-2" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'orca orchestration worker-list' '$STUB_LOG' && grep -q 'report ENG-1 PR 5: worker disp-1 is live or its status could not be confirmed' '$T/log/out' && grep -q 'followed handover from disp-1 to disp-2' '$SFT/logs/factory.jsonl' && [ \"\$(jq -r .dispatchId '$F')\" = disp-2 ] && cmp -s '$T/rem-ho-live.before' '$T/rem-ho-live.after' && jq -e '(.startInProgress.stage // \"\") == \"fix\"' '$F' >/dev/null"

ho_rem_claim disp-1
cp "$F" "$T/rem-ho-dry.before"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_LIVE="disp-2" run_dry)
ok "remediate live handover --dry prints a WOULD line and writes nothing" "[ $rc = 0 ] && grep -q 'WOULD record dispatch disp-2 on ENG-1' '$T/log/out' && cmp -s '$F' '$T/rem-ho-dry.before' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

ho_rem_claim disp-1
jq '.attempts=0' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HANDOVER_MAP="disp-1=disp-2" run)
ok "remediate settled last worker: starts one fix worker as today" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1' '$F' >/dev/null && ! grep -q 'chain could not be read\|followed handover' '$T/log/out' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

ho_rem_claim disp-1
cp "$F" "$T/rem-ho-unread.before"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HANDOVER_MAP="disp-1=disp-2" STUB_WORKER_SHOW_FAIL_IDS="disp-2" run)
ok "remediate unreadable chain: keeps the skip, claim unchanged, starts nothing" "[ $rc = 0 ] && cmp -s '$F' '$T/rem-ho-unread.before' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'report ENG-1 PR 5: worker disp-1 is live or its status could not be confirmed (chain could not be read)' '$T/log/out'"
ok "remediate unreadable chain: one logged line says so" "grep -q 'worker disp-1 chain could not be read' '$SFT/logs/factory.jsonl'"

ho_rem_claim disp-1
cp "$F" "$T/rem-ho-two.before"
rem_claim_snapshot > "$T/rem-ho-two.snap.before"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HANDOVER_MAP="disp-1=disp-2 disp-2=disp-3" STUB_HANDOVER_LIVE="disp-3" run)
rem_claim_snapshot > "$T/rem-ho-two.snap.after"
ok "F6 remediate two handovers in a row: no fix start, claim records disp-3, snapshot fields unchanged" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'report ENG-1 PR 5: worker disp-1 is live or its status could not be confirmed' '$T/log/out' && grep -q 'followed handover from disp-1 to disp-3' '$SFT/logs/factory.jsonl' && [ \"\$(jq -r .dispatchId '$F')\" = disp-3 ] && cmp -s '$T/rem-ho-two.snap.before' '$T/rem-ho-two.snap.after'"

ho_rem_claim disp-1
cp "$F" "$T/rem-ho-loop.before"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HANDOVER_MAP="disp-1=disp-2 disp-2=disp-1" run)
ok "F6 remediate handover loop: starts nothing, leaves the claim byte for byte unchanged" "[ $rc = 0 ] && cmp -s '$F' '$T/rem-ho-loop.before' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'report ENG-1 PR 5: worker disp-1 is live or its status could not be confirmed (chain could not be read)' '$T/log/out'"
ok "F6 remediate handover loop: one logged line says the chain could not be read" "grep -q 'worker disp-1 chain could not be read' '$SFT/logs/factory.jsonl'"

ho_rem_claim disp-gone
cp "$F" "$T/rem-ho-gone.before"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_GONE_IDS="disp-gone" run)
ok "F3 dispatch_not_found with no handover: remediate keeps the old skip, starts nothing and changes nothing" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'report ENG-1 PR 5: worker disp-gone is live or its status could not be confirmed' '$T/log/out' && cmp -s '$F' '$T/rem-ho-gone.before'"

ho_rem_claim disp-1
jq '.lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-1"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rem_claim_snapshot > "$T/rem-f2.snap.before"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_LIVE="disp-2" run)
rem_claim_snapshot > "$T/rem-f2.snap.after"
ok "F2 handover moves lastFixRoundDispatch from disp-1 to disp-2 in the same write" "[ $rc = 0 ] && [ \"\$(jq -r .dispatchId '$F')\" = disp-2 ] && [ \"\$(jq -r .lastFixRoundDispatch '$F')\" = disp-2 ] && [ \"\$(jq -r .lastFixRoundKind '$F')\" = clash ] && cmp -s '$T/rem-f2.snap.before' '$T/rem-f2.snap.after'"

ho_rem_claim disp-1
jq '.lastFixRoundKind="clash" | .lastFixRoundDispatch="disp-other"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_LIVE="disp-2" run)
ok "F2 handover leaves lastFixRoundDispatch alone when it names a different dispatch" "[ $rc = 0 ] && [ \"\$(jq -r .dispatchId '$F')\" = disp-2 ] && [ \"\$(jq -r .lastFixRoundDispatch '$F')\" = disp-other ]"

ho_rem_claim disp-1
jq '.stage="fix" | .attempts=0 | .fixStartPending={roundKind:"real",attemptsDelta:1,priorDispatchId:"disp-1"}' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
GH_TRY_FAST=1 STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_LIVE="disp-2" "$SFT/bin/recover.sh" > "$T/log/rem-f2-recover" 2>&1; rc=$?
ok "F2 recover follows the handover and moves fixStartPending.priorDispatchId in the same write" "[ $rc = 0 ] && [ \"\$(jq -r .dispatchId '$F')\" = disp-2 ] && [ \"\$(jq -r .fixStartPending.priorDispatchId '$F')\" = disp-2 ] && [ \"\$(jq -r .attempts '$F')\" = 0 ]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_HANDOVER_LIVE="disp-2" run)
ok "F2 the next remediate drops the pending fix start without charging an attempt" "[ $rc = 0 ] && jq -e '.dispatchId==\"disp-2\" and .attempts==0 and .stage==\"fix\" and (has(\"fixStartPending\")|not)' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"

ho_rem_claim disp-1
jq '.stage="fix" | .fixStartPending={roundKind:"real",attemptsDelta:1,priorDispatchId:"disp-other"}' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
GH_TRY_FAST=1 STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_LIVE="disp-2" "$SFT/bin/recover.sh" > "$T/log/rem-f2-recover-other" 2>&1; rc=$?
ok "F2 handover leaves fixStartPending.priorDispatchId alone when it names a different dispatch" "[ $rc = 0 ] && [ \"\$(jq -r .dispatchId '$F')\" = disp-2 ] && [ \"\$(jq -r .fixStartPending.priorDispatchId '$F')\" = disp-other ]"

ho_rem_claim disp-1
jq '.stage="fix"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
mkdir -p "$(dirname "$F")/pending-updates"
printf '{"attemptsDelta":1,"set":{"lastFixRoundDispatch":"disp-1","staleReviewPending":false}}\n' > "$(dirname "$F")/pending-updates/update-f2.json"
: > "$STUB_LOG"; : > "$SFT/logs/factory.jsonl"
GH_TRY_FAST=1 STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_LIVE="disp-2" "$SFT/bin/recover.sh" > "$T/log/rem-f2-recover-journal" 2>&1; rc=$?
ok "F2 handover moves a journaled lastFixRoundDispatch from disp-1 to disp-2" "[ $rc = 0 ] && [ \"\$(jq -r .dispatchId '$F')\" = disp-2 ] && [ \"\$(jq -r '.set.lastFixRoundDispatch' '$(dirname "$F")/pending-updates/update-f2.json')\" = disp-2 ]"
rm -rf "$(dirname "$F")/pending-updates"

ho_rem_claim disp-1
jq '.attempts=0' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "F4 remediate no handover: four worker-show calls, the same count as before the change" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-show ' '$STUB_LOG') = 4 ] && [ \$(grep -c '^orca orchestration worker-show --dispatch disp-1 ' '$STUB_LOG') = 4 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ]"

claim fix 0
jq --argjson rr "$(f17_rounds "[$F17_UNANSWERED]" "[$F17_ROUND_1]")" \
  '.dispatchId="disp-1" | .dispatchStage="fix" | .reviewApproved=false | .reviewPostedHead="def456" | .reviewPostedAt="2020-02-01T00:00:00Z" | .reviewRounds=$rr' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_COMPLETED="disp-1=2020-01-15T00:00:00Z" STUB_WORKER_SHOW_STATE=succeeded STUB_WORKER_SHOW_COMPLETED="2020-02-02T00:00:00Z" run)
ok "F5 handed-on fix: reads latest dispatch disp-2 finish time after the review, moves to review not another fix" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"review\" and .attempts==0' '$F' >/dev/null && ! grep -q 'unaddressed factory review findings' '$T/log/out'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

claim fix 0
jq --argjson rr "$(f17_rounds "[$F17_UNANSWERED]" "[$F17_ROUND_1]")" \
  '.dispatchId="disp-1" | .dispatchStage="fix" | .reviewApproved=false | .reviewPostedHead="def456" | .reviewPostedAt="2020-02-01T00:00:00Z" | .reviewRounds=$rr' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_HANDOVER_MAP="disp-1=disp-2" STUB_HANDOVER_COMPLETED="disp-1=2020-02-02T00:00:00Z" STUB_WORKER_SHOW_STATE=succeeded STUB_WORKER_SHOW_COMPLETED="2020-01-15T00:00:00Z" run)
ok "F5 handed-on fix: latest dispatch disp-2 finished before the review, so it restarts the fix" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.stage==\"fix\" and .attempts==1' '$F' >/dev/null && grep -q 'unaddressed factory review findings' '$T/log/out'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-816: a script-started worker waiting for a session handoff gets no fix round"
claim fix 1
jq '.dispatchId="disp-lead" | .leadPending="disp-lead"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
cp "$F" "$T/lead.before"
prlist "[$(entry 5 factory/ENG-1 '[]' conflict)]"
rc=$(STUB_UNRESOLVED_THREADS=0 run)
ok "handoff waiting: remediate exits 0, prints the skip and starts no fix worker" "[ $rc = 0 ] && grep -q 'skip ENG-1 PR 5: script-started worker disp-lead is waiting for a session handoff' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
ok "handoff waiting: no round is charged, no label or comment is written and the claim is unchanged" "cmp -s '$F' '$T/lead.before' && grep -q 'no round charged' '$SFT/logs/factory.jsonl' && ! grep -q 'linear comment add\|linear label add\|pr comment\|add-label' '$STUB_LOG'"
ok "handoff waiting: the claim lock is released" "[ ! -d '$SFT/state/locks/claim-test-app-ENG-1' ]"
rc=$(STUB_UNRESOLVED_THREADS=0 run_dry)
ok "handoff waiting: a dry run prints the same skip and writes nothing" "[ $rc = 0 ] && grep -q 'skip ENG-1 PR 5: script-started worker disp-lead is waiting for a session handoff' '$T/log/out' && cmp -s '$F' '$T/lead.before'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-816: a held pr-<N> lock still blocks the fix worker when bin/sweep.sh runs the health sweep"
# The real precheck-health.sh gate and the real health scripts run under bin/sweep.sh against the stubs above.
SWR="$SFT/state/sweeps/health/report.json"
SWEEP_HEALTH_RC=0
sweep_health() { reset_env; rm -rf "$SFT/state/sweeps"; env GH_TRY_FAST=1 "$@" "$SFT/bin/sweep.sh" health > "$T/log/sweep.out" 2> "$T/log/sweep.err" </dev/null; SWEEP_HEALTH_RC=$?; }
claim released 0
cp "$F" "$T/sweep-lock.before"
"$SFT/bin/lock.sh" acquire pr-5 "fix-OTHER" 90
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
sweep_health STUB_UNRESOLVED_THREADS=1
ok "sweep with pr-5 held: remediate.sh ran and reported the held lock" "jq -e '[.outputs[]|select(.script==\"remediate.sh\")|.lines[]|select(test(\"report ENG-1 PR 5: the pr-5 lock is held\"))]|length==1' '$SWR' >/dev/null"
ok "sweep with pr-5 held: no worker is started, no label is written and the claim is unchanged" "! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'linear label add\|--add-label' '$STUB_LOG' && cmp -s '$F' '$T/sweep-lock.before' && [ \"\$('$SFT/bin/lock.sh' show pr-5)\" = fix-OTHER ]"
"$SFT/bin/lock.sh" release pr-5
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
sweep_health STUB_UNRESOLVED_THREADS=1
ok "sweep with pr-5 free: the same blocker gets its one fix worker by script, as before" "[ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -e '.attempts==1 and .stage==\"fix\"' '$F' >/dev/null"
ok "sweep with pr-5 free: the script-started fix worker waits for one session handoff" "jq -e '.leadPending==\"disp-1\" and .dispatchId==\"disp-1\"' '$F' >/dev/null && grep -q -- '--from term_r' '$STUB_LOG'"
ok "sweep with pr-5 free: no session starts after remediate.sh starts the worker" "[ $SWEEP_HEALTH_RC = 1 ] && [ ! -s '$T/log/sweep.out' ] && jq -e '.outcome==\"quiet\" and (.decisions|length)==0 and (.failures|length)==0' '$SWR' >/dev/null && ! jq -e '.decisions|tostring|test(\"pr-threads\")' '$SWR' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
rm -rf "$SFT/state/sweeps"
echo "--- DEV-818: root-cause step, exit 8 and exit 9 behaviour"
jq '.limits.maxRemediationAttempts=2 | .limits.maxClashRounds=10 | .limits.autoExtraReviewRounds=0 | .limits.maxReviewRounds=3 | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
rm -f "$STUB_LINEAR_LABELS_FILE" "$SFT/state/claims/test-app/ENG-1/root-cause.md" "$SFT/tmp/ENG-1-root-cause.md"
claim released 0
jq '.attempts=1 | .clashRounds=2 | .extraReviewRounds=1 | .factoryReleaseReason="stage fix made no progress" | .fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"review_finding",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}]' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rm -f "$SFT/tmp/ENG-1-root-cause.md" "$SFT/state/claims/test-app/ENG-1/root-cause.md"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_SHOW_STATE=succeeded run)
ok "DEV-818 exit 8: remediate exits 0, starts the root-cause step on models.escalation and no fix worker" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -se 'map(select(.event==\"worker_start\" and .stage==\"root-cause\" and .model==\"stub/a\")) | length==1' '$SFT/logs/factory.jsonl' >/dev/null && ! jq -se 'any(.[]; .event==\"worker_start\" and .stage==\"fix\")' '$SFT/logs/factory.jsonl' >/dev/null"
ok "DEV-818 exit 8: attempts, clashRounds and extraReviewRounds are unchanged and no fix round is recorded" "jq -e '.attempts==1 and .clashRounds==2 and .extraReviewRounds==1 and (.fixRounds|length)==2 and .rootCause.pr==5 and .rootCause.tries==1 and .rootCause.dispatch==\"disp-1\" and .stage==\"fix\" and .dispatchStage==\"root-cause\"' '$F' >/dev/null"
ok "DEV-818 exit 8: the pr-5 lock is freed and the claim is ready for the next sweep" "! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"
ok "DEV-818 exit 8: a released claim keeps its factory release marker and its Linear status returns to claim state" "jq -e '.factoryReleaseReason==\"stage fix made no progress\"' '$F' >/dev/null && grep -q '^orca linear status set ENG-1 --to In Progress' '$STUB_LOG'"

rm -f "$STUB_LINEAR_LABELS_FILE"
printf '## Root cause\n\nThe thread stayed open because the retry flag was wrong.\n\n## Changed approach\n\nFix the retry flag first.\n' > "$SFT/tmp/ENG-1-root-cause.md"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_SHOW_STATE=succeeded STUB_WORKER_DISPATCH_ID=disp-fix-2 run)
ok "DEV-818 next sweep: with a valid note it starts one fix worker and charges one round" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && jq -se 'map(select(.event==\"worker_start\" and .stage==\"fix\")) | length==1' '$SFT/logs/factory.jsonl' >/dev/null && jq -e '.stage==\"fix\" and .dispatchStage==\"fix\" and .dispatchId==\"disp-fix-2\" and .attempts==2 and .clashRounds==2 and .extraReviewRounds==1 and (.fixRounds|length)==3 and .fixRounds[2].dispatch==\"disp-fix-2\" and (has(\"fixStartPending\")|not)' '$F' >/dev/null"
ok "DEV-818 next sweep: the accepted note is copied to the claim and the fix spec carries it" "[ -f '$SFT/state/claims/test-app/ENG-1/root-cause.md' ] && grep -q 'Fix the retry flag first.' '$SFT/tmp/ENG-1-fix.md' && grep -q 'Follow the changed approach in this note or say why not.' '$SFT/tmp/ENG-1-fix.md' && grep -q 'fix worker started for PR 5: blocker 1 unresolved review thread(s), round 2 of 2' '$SFT/logs/factory.jsonl'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-818 F1: a finished root-cause worker with no blocker left moves on to review without charging a round"
claim fix 2
jq '.dispatchId="disp-rc-done" | .dispatchStage="root-cause" | .fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}] | .rootCause={pr:5,tries:1,dispatch:"disp-rc-done",startedAt:"2026-01-01T00:00:00Z"} | .reviewApproved=false | del(.reviewPostedHead)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_WORKER_SHOW_STATE=succeeded STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' run)
ok "a finished root-cause worker with no fixable blocker starts a review worker and charges no round at the attempts cap" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start ' '$STUB_LOG') = 1 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && jq -e '.stage==\"review\" and .attempts==2 and (.fixRounds|length)==2 and (.ownerAskedAt // null)==null' '$F' >/dev/null && ! grep -q 'linear comment add ENG-1' '$STUB_LOG'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-818 F1: a finished root-cause worker with nothing left and a current approval continues the merge queue without charging a round"
claim fix 2
jq '.dispatchId="disp-rc-done" | .dispatchStage="root-cause" | .fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}] | .rootCause={pr:5,tries:1,dispatch:"disp-rc-done",startedAt:"2026-01-01T00:00:00Z"} | .reviewApproved=true | .reviewPostedHead="def456"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
cp "$SFT/bin/merge.sh" "$T/merge.real818"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_WORKER_SHOW_STATE=succeeded STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' run)
for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
cp "$T/merge.real818" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
ok "a finished root-cause worker with nothing left and a current approval continues the merge queue with no round charge" "[ $rc = 0 ] && grep -q 'continued merge queue for ENG-1 PR 5' '$T/log/out' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==2 and (.clashRounds // 0)==0 and (.extraReviewRounds // 0)==0 and (.extraReviewRetries // 0)==0 and (.fixRounds|length)==2' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start' '$STUB_LOG'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-818: an exhausted limit asks the owner without a root-cause step"
rm -f "$STUB_LINEAR_LABELS_FILE" "$SFT/state/claims/test-app/ENG-1/root-cause.md" "$SFT/tmp/ENG-1-root-cause.md"
claim fix 2
jq '.fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}]' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 run)
ok "DEV-818 limit: a used-up real-round limit asks the owner and starts no root-cause step" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q 'root-cause step' '$SFT/logs/factory.jsonl' && jq -e '.ownerAskedAt != null and .attempts==2 and (has(\"rootCause\")|not) and (.fixRounds|length)==2' '$F' >/dev/null && grep -q 'limits.maxRemediationAttempts (2 of 2 fix rounds used)' '$STUB_LOG'"

echo "--- DEV-818: state failed asks the owner once without starting a worker"
rm -f "$STUB_LINEAR_LABELS_FILE" "$SFT/state/claims/test-app/ENG-1/root-cause.md"
claim fix 0
jq '.fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}] | .rootCause={pr:5,tries:2,dispatch:"disp-rc-failed",startedAt:"2026-01-01T00:00:00Z"}' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rm -f "$STUB_LINEAR_LABELS_FILE" "$SFT/tmp/ENG-1-root-cause.md"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_SHOW_STATE=succeeded run)
ok "DEV-818 state failed: asks the owner with the root-cause blocker and existing real-round limit values, once" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && [ \$(grep -c '^orca linear comment add ENG-1' '$STUB_LOG') = 1 ] && [ \$(grep -c '^orca linear label add ENG-1 --label needs-human' '$STUB_LOG') = 1 ] && grep -q 'the root-cause step ended twice without a written note' '$STUB_LOG' && grep -q 'limits.maxRemediationAttempts (0 of 2 fix rounds used)' '$STUB_LOG' && jq -e '.ownerAskedAt != null and .ownerAskBlocker==\"the root-cause step ended twice without a written note\" and .ownerAskLimitKey==\"limits.maxRemediationAttempts\" and .rootCause.tries==2 and (.fixRounds|length)==2' '$F' >/dev/null"
printf '[{"name":"needs-human"}]\n' > "$STUB_LINEAR_LABELS_FILE"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_SHOW_STATE=succeeded run)
ok "DEV-818 state failed: a later sweep asks no second time and starts no worker" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q '^orca linear comment add ENG-1' '$STUB_LOG' && ! grep -q '^orca linear label add ENG-1' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"

echo "--- DEV-818: --dry with state due writes nothing"
rm -f "$STUB_LINEAR_LABELS_FILE" "$SFT/state/claims/test-app/ENG-1/root-cause.md" "$SFT/tmp/ENG-1-root-cause.md"
claim fix 0
jq '.fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}]' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$F" "$T/dry818.before"
rc=$(STUB_UNRESOLVED_THREADS=1 run_dry)
ok "DEV-818 dry due: prints WOULD start the root-cause step for the key, starts nothing and writes nothing" "[ $rc = 0 ] && grep -qx 'WOULD start the root-cause step for ENG-1' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && cmp -s '$F' '$T/dry818.before' && ! '$SFT/bin/lock.sh' show pr-5 >/dev/null 2>&1"

echo "--- DEV-818 F2: a read that fails only on the second call leaves the unhandled change request and its tokens intact"
rm -f "$STUB_LINEAR_LABELS_FILE" "$SFT/state/claims/test-app/ENG-1/root-cause.md" "$SFT/tmp/ENG-1-root-cause.md"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_THREADS_FAIL_NTH=2 STUB_HEAD_SHA=aaa111 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "DEV-818 F2: the fix starts and records the unhandled change request tokens despite the snapshot read failure" "[ $rc = 0 ] && [ \$(grep -c '^orca orchestration worker-start' '$STUB_LOG') = 1 ] && grep -q '^gh api graphql' '$STUB_LOG' && jq -e --arg t \"$CR_TOKEN\" '.attempts==1 and .pendingChangesRequested==\$t and .pendingChangesRequestedHead==\"aaa111\" and .pendingChangesRequestedPr==\"5\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
jq '.stage="released" | .dispatchId=null' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_HEAD_SHA=bbb222 STUB_LATEST_REVIEWS_JSON='[{"login":"alice","state":"CHANGES_REQUESTED"}]' STUB_WHOAMI=factory-bot run)
ok "DEV-818 F2: after the head moves the same change request is handled with no second worker and no second round" "[ $rc = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && jq -e --arg t \"$CR_TOKEN\" '.attempts==1 and (.handledChangesRequested // \"\") == \$t and (.pendingChangesRequested // null)==null' '$F' >/dev/null"

echo "--- DEV-818 F6: a released claim handed on to review after root-cause removes its factory needs-human labels"
jq '.limits.maxRemediationAttempts=2 | .limits.maxClashRounds=10 | .limits.autoExtraReviewRounds=0 | .limits.maxReviewRounds=3 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
rm -f "$SFT/state/claims/test-app/ENG-1/root-cause.md" "$SFT/tmp/ENG-1-root-cause.md"
printf 'needs-human\n' > "$STUB_LABELS_FILE"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
claim released 0
jq '.attempts=1 | .factoryReleaseReason="stage fix made no progress" | .fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"review_finding",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}]' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_SHOW_STATE=succeeded STUB_WORKER_DISPATCH_ID=disp-rc-f6 run)
ok "DEV-818 F6 exit 8: root-cause starts and the factory labels stay for the later fix start" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and .dispatchStage==\"root-cause\" and .factoryReleaseReason==\"stage fix made no progress\"' '$F' >/dev/null && grep -qx needs-human '$STUB_LABELS_FILE' && ! grep -q 'linear label remove ENG-1' '$STUB_LOG'"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded STUB_WORKER_DISPATCH_ID=disp-review-f6 run)
ok "DEV-818 F6 hand-on: the root-cause hand-on to review removes both factory labels before set-stage" "[ $rc = 0 ] && grep -q 'moved ENG-1 to stage review' '$T/log/out' && grep -q '^orca linear label remove ENG-1 --label needs-human' '$STUB_LOG' && grep -q '^gh pr edit 5 -R acme/test-app --remove-label needs-human' '$STUB_LOG' && ! grep -qx needs-human '$STUB_LABELS_FILE' && jq -e '.stage==\"review\" and (.factoryReleaseReason // \"\") == \"\" and (.factoryLabelRemovalTicketPending // false) == false and (.factoryLabelRemovalPrPending // false) == false' '$F' >/dev/null"
rm -f "$STUB_LINEAR_LABELS_FILE"
printf 'clean\n' > "$STUB_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=0 STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
ok "DEV-818 F6 next sweep: no owner-only hold remains for the removed ticket label" "[ $rc = 0 ] && ! grep -q 'owner-only hold' '$T/log/out'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-818 F6: a root-cause hand-on to the merge queue removes factory labels before launching merge"
rm -f "$SFT/state/claims/test-app/ENG-1/root-cause.md" "$SFT/tmp/ENG-1-root-cause.md"
printf 'needs-human\n' > "$STUB_LABELS_FILE"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
claim fix 2
jq '.dispatchId="disp-rc-merge" | .dispatchStage="root-cause" | .factoryReleaseReason="stage fix made no progress" | .fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}] | .rootCause={pr:5,tries:1,dispatch:"disp-rc-merge",startedAt:"2026-01-01T00:00:00Z"} | .reviewApproved=true | .reviewPostedHead="def456"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
cp "$SFT/bin/merge.sh" "$T/merge.real-f6"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
cp "$T/merge.real-f6" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
ok "DEV-818 F6 merge hand-on: both factory labels are removed before merge.sh starts" "[ $rc = 0 ] && grep -q 'continued merge queue for ENG-1 PR 5' '$T/log/out' && grep -q '^orca linear label remove ENG-1 --label needs-human' '$STUB_LOG' && grep -q '^gh pr edit 5 -R acme/test-app --remove-label needs-human' '$STUB_LOG' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && ! grep -qx needs-human '$STUB_LABELS_FILE'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-818 F10: the root-cause hand-on to the merge queue records the first try free and bounds a second sweep"
jq '.limits.maxRemediationAttempts=1 | .limits.maxClashRounds=10 | .limits.autoExtraReviewRounds=0 | .limits.maxReviewRounds=3 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
rm -f "$STUB_LINEAR_LABELS_FILE" "$SFT/state/claims/test-app/ENG-1/root-cause.md" "$SFT/tmp/ENG-1-root-cause.md"
printf 'clean\n' > "$STUB_LABELS_FILE"
claim fix 0
jq '.dispatchId="disp-rc-handoff" | .dispatchStage="root-cause" | .fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}] | .rootCause={pr:5,tries:1,dispatch:"disp-rc-handoff",startedAt:"2026-01-01T00:00:00Z"} | .reviewApproved=true | .reviewPostedHead="def456"' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/merge.sh" "$T/merge.real-f10"
cat > "$SFT/bin/merge.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "merge-stub $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/merge.sh"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
ok "DEV-818 F10 first hand-on: launches merge without charging a round and records the hand-on" "[ $rc = 0 ] && grep -q 'continued merge queue for ENG-1 PR 5' '$T/log/out' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==0 and .rootCause.handoffRetry==true and (.ownerAskedAt // null)==null' '$F' >/dev/null"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
for _i in $(seq 1 50); do grep -q 'merge-stub ENG-1 5' "$STUB_LOG" 2>/dev/null && break; sleep 0.02; done
ok "DEV-818 F10 second sweep: charges one attempt and retries the merge queue within budget" "[ $rc = 0 ] && grep -q 'continued merge queue for ENG-1 PR 5' '$T/log/out' && grep -q 'merge-stub ENG-1 5' '$STUB_LOG' && jq -e '.attempts==1 and .rootCause.handoffRetry==true and (.ownerAskedAt // null)==null' '$F' >/dev/null"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
ok "DEV-818 F10 third sweep: the budget is used up, asks the owner and launches no merge" "[ $rc = 0 ] && ! grep -q 'merge-stub' '$STUB_LOG' && jq -e '.attempts==1 and .ownerAskedAt != null and .ownerAskBlocker==\"a finished fix that could not be moved on to review or merge\"' '$F' >/dev/null && grep -q 'limits.maxRemediationAttempts (1 of 1 fix rounds used)' '$STUB_LOG'"
cp "$T/merge.real-f10" "$SFT/bin/merge.sh"; chmod +x "$SFT/bin/merge.sh"
rm -f "$STUB_LINEAR_LABELS_FILE"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-818 F11: adopting a live root-cause start keeps the factory release marker"
WT="$HOME/orca/workspaces/test-app/eng-1-work"
printf 'needs-human\n' > "$STUB_LABELS_FILE"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
claim released 0
jq '.factoryReleaseReason="stage fix made no progress" | .fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}]' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
"$SFT/bin/claimctl.sh" set-json ENG-1 startInProgress "$(jq -nc --arg w "$WT" '{stage:"root-cause",worktree:$w,at:"2026-12-25T17:00:00Z",by:"run-ENG-1-1",pr:5,cause:"failed_check",head:"def456"}')"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_WORKER_LIST="$(rem_list "[$(rem_row "repo-id::${WT}" live disp-rc-adopt-f11)]")" run)
ok "DEV-818 F11 adoption: records the root-cause dispatch and keeps factoryReleaseReason for the needs-human labels" "[ $rc = 0 ] && jq -e '.stage==\"fix\" and .dispatchStage==\"root-cause\" and .dispatchId==\"disp-rc-adopt-f11\" and .factoryReleaseReason==\"stage fix made no progress\" and (has(\"startInProgress\")|not)' '$F' >/dev/null && ! grep -q '^orca orchestration worker-start ' '$STUB_LOG'"
rm -f "$STUB_LINEAR_LABELS_FILE"
printf 'clean\n' > "$STUB_LABELS_FILE"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-818 F6: a root-cause hand-on to bot review removes factory labels before requesting it"
printf 'needs-human\n' > "$STUB_LABELS_FILE"
echo '[{"name":"needs-human"}]' > "$STUB_LINEAR_LABELS_FILE"
jq '.stageRouting.codeReviewer="bot"' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
claim fix 2
jq '.dispatchId="disp-rc-bot" | .dispatchStage="root-cause" | .factoryReleaseReason="stage fix made no progress" | .fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}] | .rootCause={pr:5,tries:1,dispatch:"disp-rc-bot",startedAt:"2026-01-01T00:00:00Z"} | .reviewApproved=false | del(.reviewPostedHead)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '["needs-human"]' clean)]"
cp "$SFT/bin/review-stage.sh" "$T/review-stage.real-f6"
cat > "$SFT/bin/review-stage.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "review-stage.sh args: $*" >> "$STUB_LOG"
exit 0
EOS
chmod +x "$SFT/bin/review-stage.sh"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
cp "$T/review-stage.real-f6" "$SFT/bin/review-stage.sh"; chmod +x "$SFT/bin/review-stage.sh"
jq 'del(.stageRouting.codeReviewer)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
ok "DEV-818 F6 bot hand-on: both factory labels are removed before the bot review request" "[ $rc = 0 ] && grep -qF 'review-stage.sh args: start ENG-1 5' '$STUB_LOG' && grep -q '^orca linear label remove ENG-1 --label needs-human' '$STUB_LOG' && grep -q '^gh pr edit 5 -R acme/test-app --remove-label needs-human' '$STUB_LOG' && ! grep -qx needs-human '$STUB_LABELS_FILE'"
rm -f "$STUB_LINEAR_LABELS_FILE"
printf 'clean\n' > "$STUB_LABELS_FILE"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-818 thread: failed review starts after the root-cause hand-on are counted and capped"
jq '.limits.maxRemediationAttempts=2 | .limits.maxClashRounds=10 | .limits.autoExtraReviewRounds=0 | .limits.maxReviewRounds=3 | .stageRouting.codeReviewer="worker" | .repositories["Test App"].requiredCheckCount=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
claim fix 0
jq '.dispatchId="disp-rc-retry" | .dispatchStage="root-cause" | .fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}] | .rootCause={pr:5,tries:1,dispatch:"disp-rc-retry",startedAt:"2026-01-01T00:00:00Z"} | .reviewApproved=false | del(.reviewPostedHead)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/run.sh" "$T/run.real-retry"
cat > "$SFT/bin/run.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "run.sh-stub $*" >> "$STUB_LOG"
exit 1
EOS
chmod +x "$SFT/bin/run.sh"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
ok "first failed review start after root-cause: the initial hand-on ran once and the failure charges one attempt and marks the retry" "[ $rc = 0 ] && grep -q 'run.sh-stub ENG-1 review' '$STUB_LOG' && jq -e '.attempts==1 and .rootCause.handoffRetry==true and (.ownerAskedAt // null)==null' '$F' >/dev/null"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
ok "second failed review start after root-cause: still within the limit, it retries and charges the second attempt" "[ $rc = 0 ] && grep -q 'run.sh-stub ENG-1 review' '$STUB_LOG' && jq -e '.attempts==2 and .rootCause.handoffRetry==true and (.ownerAskedAt // null)==null' '$F' >/dev/null"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
ok "third sweep after the failed hand-offs: the budget is used up, the owner is asked and no review start is retried" "[ $rc = 0 ] && ! grep -q 'run.sh-stub' '$STUB_LOG' && jq -e '.attempts==2 and .ownerAskedAt != null and .ownerAskBlocker==\"a finished fix that could not be moved on to review or merge\"' '$F' >/dev/null && grep -q 'limits.maxRemediationAttempts (2 of 2 fix rounds used)' '$STUB_LOG'"
cp "$T/run.real-retry" "$SFT/bin/run.sh"; chmod +x "$SFT/bin/run.sh"
rm -f "$STUB_LINEAR_LABELS_FILE"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- DEV-818 thread: a failed bot review request after the root-cause hand-on is counted and capped"
jq '.stageRouting.codeReviewer="bot" | .limits.maxRemediationAttempts=1' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
claim fix 0
jq '.dispatchId="disp-rc-bot-retry" | .dispatchStage="root-cause" | .fixRounds=[{pr:5,cause:"failed_check",head:"def456",dispatch:"d1",at:"2026-01-01T00:00:00Z"},{pr:5,cause:"failed_check",head:"def456",dispatch:"d2",at:"2026-01-02T00:00:00Z"}] | .rootCause={pr:5,tries:1,dispatch:"disp-rc-bot-retry",startedAt:"2026-01-01T00:00:00Z"} | .reviewApproved=false | del(.reviewPostedHead)' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
cp "$SFT/bin/review-stage.sh" "$T/review-stage.real-retry"
cat > "$SFT/bin/review-stage.sh" <<'EOS'
#!/bin/bash
printf '%s\n' "review-stage.sh args: $*" >> "$STUB_LOG"
exit 1
EOS
chmod +x "$SFT/bin/review-stage.sh"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
ok "first failed bot review request after root-cause: the failure charges one attempt and marks the retry" "[ $rc = 0 ] && grep -qF 'review-stage.sh args: start ENG-1 5' '$STUB_LOG' && jq -e '.attempts==1 and .rootCause.handoffRetry==true and (.ownerAskedAt // null)==null' '$F' >/dev/null"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"}]' STUB_WORKER_SHOW_STATE=succeeded run)
ok "second sweep after the failed bot review requests: the budget is used up and the owner is asked before another request" "[ $rc = 0 ] && ! grep -q 'review-stage.sh args' '$STUB_LOG' && jq -e '.attempts==1 and .ownerAskedAt != null and .ownerAskBlocker==\"a finished fix that could not be moved on to review or merge\"' '$F' >/dev/null && grep -q 'limits.maxRemediationAttempts (1 of 1 fix rounds used)' '$STUB_LOG'"
cp "$T/review-stage.real-retry" "$SFT/bin/review-stage.sh"; chmod +x "$SFT/bin/review-stage.sh"
jq '.limits.maxRemediationAttempts=2 | del(.stageRouting.codeReviewer)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
rm -f "$STUB_LINEAR_LABELS_FILE"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo "--- draft during QA is skipped by remediate only when draftDuringQa is on"
jq '.repositories["Test App"].draftDuringQa=false' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_IS_DRAFT=true STUB_UNRESOLVED_THREADS=1 run)
ok "draft off: a draft PR still gets the normal fix worker as before" "[ $rc = 0 ] && [ \"\$(grep -c '^orca orchestration worker-start' '$STUB_LOG')\" = 1 ] && jq -e '.attempts==1 and .stage==\"fix\"' '$F' >/dev/null"
jq '.repositories["Test App"].draftDuringQa=true' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
claim qa 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_IS_DRAFT=true STUB_UNRESOLVED_THREADS=1 run)
ok "draft on: a claim at stage qa with a draft PR is skipped with no worker, attempt or blocker scan" "[ $rc = 0 ] && grep -q 'skip ENG-1 PR 5: draft pull request is still in QA' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q '^gh api graphql' '$STUB_LOG' && jq -e '.attempts==0 and .stage==\"qa\"' '$F' >/dev/null"
claim released 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_IS_DRAFT=true STUB_UNRESOLVED_THREADS=1 run)
ok "draft on: any draft pull request is skipped entirely without a repair or an attempt count" "[ $rc = 0 ] && grep -q 'skip ENG-1 PR 5: draft pull request is still in QA' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q '^gh api graphql' '$STUB_LOG' && jq -e '.attempts==0 and .stage==\"released\"' '$F' >/dev/null"
claim qa 0
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_IS_DRAFT_FAIL=1 STUB_UNRESOLVED_THREADS=1 run)
ok "unreadable draft status: remediate skips the claim with no worker, attempt or blocker scan" "[ $rc = 0 ] && grep -q 'skip ENG-1 PR 5: could not read whether the pull request is a draft' '$T/log/out' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && ! grep -q '^gh api graphql' '$STUB_LOG' && jq -e '.attempts==0 and .stage==\"qa\"' '$F' >/dev/null"
jq 'del(.repositories["Test App"].draftDuringQa)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"

echo "--- DEV-857: one automatic test rerun before a repair round in bin/remediate.sh"
actions_reset() { rm -rf "$STUB_ACTIONS_DIR"; mkdir -p "$STUB_ACTIONS_DIR"; : > "$STUB_RERUN_LOG"; }
jq '.limits.maxRemediationAttempts=2 | .repositories["Test App"].requiredCheckCount=1 | .repositories["Test App"].checksRe="^(build|test)" | del(.repositories["Test App"].draftDuringQa)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
actions_set_runs def456 "$(actions_run_obj 900 1 completed failure)"
actions_detail 900 1 completed failure 1
actions_detail 900 2 in_progress none 2
actions_detail 900 2 completed failure 3
actions_jobs 900 "$(actions_job_obj 901 test completed failure)"
actions_log 901 $'2026-01-02T00:00:01.0000000Z FAILED: tests/remediate-suite.sh (exit 1)\n2026-01-02T00:00:02.0000000Z FAIL  remediate flake'
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]' run)
ok "a failing test check requests the rerun before any round, skips with no worker and charges no attempt" "[ $rc = 0 ] && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 1 ] && grep -qx 900 '$STUB_RERUN_LOG' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'skip ENG-1 PR 5: test rerun in progress for test' '$T/log/out' && jq -e '.attempts==0 and .testReruns.def456.test.phase==\"requested\" and .testReruns.def456.test.result==null' '$F' >/dev/null"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]' run)
ok "a later sweep while the rerun is in flight skips again with no new POST and no worker" "[ $rc = 0 ] && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 1 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'skip ENG-1 PR 5: test rerun in progress for test' '$T/log/out' && jq -e '.attempts==0' '$F' >/dev/null"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]' run)
ok "a second failure starts today's fix round, charges one attempt and sends no second POST" "[ $rc = 0 ] && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 1 ] && [ \"\$(grep -c '^orca orchestration worker-start' '$STUB_LOG')\" = 1 ] && jq -e '.attempts==1 and .testReruns.def456.test.result==\"fail\"' '$F' >/dev/null && grep -q 'failing required checks: test' '$SFT/tmp/ENG-1-fix.md'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# A later green sweep logs the pass and continues as today.
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
jq '.testReruns={def456:{test:{runId:910,attempt:1,phase:"requested",at:"'"$(date -u +%FT%TZ)"'",jobs:[{name:"test",suites:["tests/remediate-suite.sh"],tests:["remediate flake"],readable:true}],result:null}}}' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
actions_detail 910 2 completed success 1
actions_detail 910 2 completed success
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]' run)
ok "a later green sweep logs the rerun pass once and saves result pass" "[ $rc = 0 ] && [ \"\$(grep -c 'test_rerun_pass' '$SFT/logs/factory.jsonl')\" = 1 ] && grep -q 'test rerun passed: test on def456: test: suites tests/remediate-suite.sh; tests remediate flake' '$SFT/logs/factory.jsonl' && jq -e '.testReruns.def456.test.result==\"pass\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# Another blocker present means no rerun.
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_UNRESOLVED_THREADS=1 STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]' run)
ok "another blocker beside the failing test check means no rerun, today's fix round starts" "[ $rc = 0 ] && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 0 ] && [ \"\$(grep -c '^orca orchestration worker-start' '$STUB_LOG')\" = 1 ] && jq -e '.attempts==1 and (.testReruns == null)' '$F' >/dev/null && grep -q 'unresolved review thread' '$SFT/tmp/ENG-1-fix.md'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# --dry prints WOULD only when the read-only offer check says the rerun would be requested, and writes nothing.
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
actions_set_runs def456 "$(actions_run_obj 930 1 completed failure)"
actions_detail 930 1 completed failure
actions_jobs 930 "$(actions_job_obj 931 test completed failure)"
actions_log 931 $'2026-01-02T00:00:01.0000000Z FAIL  dry rerun flake'
cp "$F" "$T/dry-rerun.before"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]' run_dry)
ok "--dry prints WOULD rerun failed tests and writes nothing" "[ $rc = 0 ] && grep -q 'WOULD rerun failed tests for ENG-1 PR 5: test' '$T/log/out' && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 0 ] && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && cmp -s '$F' '$T/dry-rerun.before'"
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"fail"}]' run_dry)
ok "--dry does not rerun a non-test check name either" "[ $rc = 0 ] && ! grep -q 'WOULD rerun failed tests' '$T/log/out' && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 0 ]"
# An unreadable run or a job cancelled by someone else means the real sweep starts a fix round, so --dry prints no WOULD.
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
actions_set_runs def456 "$(actions_run_obj 932 1 completed failure)"
actions_jobs 932 "$(actions_job_obj 935 test completed failure)"
touch "$STUB_ACTIONS_DIR/run-detail-932.fail"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]' run_dry)
ok "--dry prints no WOULD when the run is unreadable" "[ $rc = 0 ] && ! grep -q 'WOULD rerun failed tests' '$T/log/out' && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 0 ]"
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
actions_set_runs def456 "$(actions_run_obj 933 1 completed failure)"
actions_detail 933 1 completed failure
actions_jobs 933 "$(actions_job_obj 934 test completed cancelled)"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]' run_dry)
ok "--dry prints no WOULD when a job was cancelled by someone else" "[ $rc = 0 ] && ! grep -q 'WOULD rerun failed tests' '$T/log/out' && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 0 ]"

# F2: a saved pass does not hide a later failure on the same commit, which starts today's fix round with no POST.
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
jq '.testReruns={def456:{test:{runId:911,attempt:1,phase:"requested",at:"'"$(date -u +%FT%TZ)"'",jobs:[],result:"pass"}}}' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]' run)
ok "a saved pass followed by a later failure starts today's fix round with no new POST" "[ $rc = 0 ] && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 0 ] && [ \"\$(grep -c '^orca orchestration worker-start' '$STUB_LOG')\" = 1 ] && jq -e '.attempts==1 and .testReruns.def456.test.result==\"pass\"' '$F' >/dev/null && ! grep -q 'test rerun in progress' '$T/log/out'"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

# The configured preMergeStatus context as the sole failing required check is rerun through the pm path.
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
jq '.repositories["Test App"].checksRe="^(build|tests macOS)$" | .repositories["Test App"].requiredCheckCount=2 | .repositories["Test App"].preMergeStatus="tests macOS"' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
actions_set_runs def456 "$(actions_run_obj 950 1 completed failure)"
actions_detail 950 1 completed failure 1
actions_detail 950 2 completed success 2
actions_detail 950 2 completed success
actions_jobs 950 "$(actions_job_obj 951 "macOS suites 1" completed failure)"
actions_log 951 $'2026-01-02T00:00:01.0000000Z FAILED: tests/mac-suite.sh (exit 1)\n2026-01-02T00:00:02.0000000Z FAIL  mac remediate flake'
rc=$(STUB_COMMIT_STATUS_JSON='{"statuses":[{"context":"tests macOS","state":"failure","target_url":"https://github.com/acme/test-app/actions/runs/950"}]}' STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"tests macOS","state":"fail"}]' run)
ok "a failing macOS preMergeStatus context is rerun through the pm path before any round" "[ $rc = 0 ] && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 1 ] && grep -qx 950 '$STUB_RERUN_LOG' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'skip ENG-1 PR 5: test rerun in progress for tests macOS' '$T/log/out' && jq -e '.attempts==0 and .testReruns.def456[\"tests macOS\"].phase==\"requested\" and (.testReruns.def456.tests == null)' '$F' >/dev/null"
rc=$(STUB_COMMIT_STATUS_JSON='{"statuses":[{"context":"tests macOS","state":"success","target_url":"https://github.com/acme/test-app/actions/runs/950"}]}' STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"tests macOS","state":"pass"}]' run)
ok "a later green macOS sweep logs the rerun pass once" "[ $rc = 0 ] && [ \"\$(grep -c 'test_rerun_pass' '$SFT/logs/factory.jsonl')\" = 1 ] && grep -q 'test rerun passed: tests macOS on def456: macOS suites 1' '$SFT/logs/factory.jsonl' && jq -e '.testReruns.def456[\"tests macOS\"].result==\"pass\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
jq '.repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=1 | del(.repositories["Test App"].preMergeStatus)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"

# F6: checksRe includes the preMergeStatus context and a Linux test check fails beside it: both sides are offered.
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
jq '.repositories["Test App"].checksRe="^(test|tests macOS)$" | .repositories["Test App"].requiredCheckCount=2 | .repositories["Test App"].preMergeStatus="tests macOS"' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
actions_set_runs def456 "$(actions_run_obj 970 1 completed failure)" "$(actions_run_obj 960 1 completed failure)"
actions_detail 960 1 completed failure
actions_detail 970 1 completed failure
actions_jobs 960 "$(actions_job_obj 961 test completed failure)"
actions_jobs 970 "$(actions_job_obj 971 "macOS suites 1" completed failure)"
actions_log 961 $'2026-01-02T00:00:01.0000000Z FAIL  linux remediate flake'
actions_log 971 $'2026-01-02T00:00:01.0000000Z FAIL  mac remediate flake'
rc=$(STUB_COMMIT_STATUS_JSON='{"statuses":[{"context":"tests macOS","state":"failure","target_url":"https://github.com/acme/test-app/actions/runs/970"}]}' STUB_CHECKS_JSON='[{"name":"test","state":"fail"},{"name":"tests macOS","state":"fail"}]' run)
ok "F6: the context and a Linux test check failing together request both reruns before any round" "[ $rc = 0 ] && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 2 ] && grep -qx 960 '$STUB_RERUN_LOG' && grep -qx 970 '$STUB_RERUN_LOG' && ! grep -q '^orca orchestration worker-start' '$STUB_LOG' && grep -q 'skip ENG-1 PR 5: test rerun in progress for test,tests macOS' '$T/log/out' && jq -e '.attempts==0 and .testReruns.def456.test.phase==\"requested\" and .testReruns.def456[\"tests macOS\"].phase==\"requested\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1
jq '.repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=1 | del(.repositories["Test App"].preMergeStatus)' "$SFT/intake-policy.json" > "$T/pol" && mv "$T/pol" "$SFT/intake-policy.json"

# A stale in-flight entry follows today's path and still sends no POST.
actions_reset
claim fix 0
rm -f "$STUB_LINEAR_LABELS_FILE"
prlist "[$(entry 5 factory/ENG-1 '[]' clean)]"
jq '.testReruns={def456:{test:{runId:920,attempt:1,phase:"requested",at:"2020-01-01T00:00:00Z",jobs:[],result:null}}}' "$F" > "$F.tmp" && mv "$F.tmp" "$F"
rc=$(STUB_CHECKS_JSON='[{"name":"build","state":"pass"},{"name":"test","state":"fail"}]' run)
ok "a stale in-flight entry follows today's path, starts the fix round and never sends a POST" "[ $rc = 0 ] && [ \"\$(grep -c . '$STUB_RERUN_LOG')\" = 0 ] && [ \"\$(grep -c '^orca orchestration worker-start' '$STUB_LOG')\" = 1 ] && jq -e '.attempts==1 and .testReruns.def456.test.phase==\"requested\"' '$F' >/dev/null"
"$SFT/bin/lock.sh" release pr-5 >/dev/null 2>&1

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
