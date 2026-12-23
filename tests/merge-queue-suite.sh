#!/bin/bash
# tests/merge-queue-suite.sh [REPO_DIR]
# Unit tests for bin/merge-queue.sh ordering and integration tests for bin/merge.sh queue waits,
# conflict exit 4, stale entries, cleanup and mutual exclusion. Uses a fake HOME with temp dir deleted at exit.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-merge-queue-suite.XXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co"; export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SF="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
git init -q -b main "$T/co"

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
gh_diff() { printf 'diff --git a b\n'; }
case "$*" in
  "pr merge"*)
    echo MERGE-CALLED >> "$STUB_LOG.merge"
    exit 0;;
  "pr update-branch"*)
    if [ "${STUB_SLOW_UPDATE:-0}" = 1 ]; then
      : > "$STUB_UPDATE_MARKER"
      i=0
      while [ ! -e "$STUB_UPDATE_RELEASE" ] && [ "$i" -lt 200 ]; do /bin/sleep 0.05; i=$((i+1)); done
    fi
    echo "Updated branch"; exit 0;;
  *"--json mergeStateStatus,mergeable,baseRefName,headRefOid"*)
    printf '{"mergeable":"%s","baseBranch":"main","headSha":"abc123"}\n' "${STUB_MERGEABLE:-clean}"; exit 0;;
  *"--json mergeStateStatus,mergeable"*)
    printf '{"mergeable":"%s"}\n' "${STUB_MERGEABLE:-clean}"; exit 0;;
  *"--json statusCheckRollup"*)
    CJSON="$STUB_CHECKS_JSON"
    [ -n "$CJSON" ] || CJSON='[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'
    echo "$CJSON"; exit 0;;
  *"--json baseRefName"*) echo '{"baseBranch":"main"}'; exit 0;;
  *"--json headRefOid"*) echo '{"headSha":"abc123"}'; exit 0;;
  *"--json labels"*) echo '[]'; exit 0;;
  "api graphql"*) echo "${STUB_UNRESOLVED_THREADS:-0}"; exit 0;;
  "api repos/"*"/pulls/"*"/reviews"*) printf ''; exit 0;;
  "api repos/"*"/comments"*)
    echo "{\"id\":1,\"author\":\"owner\",\"authorIsBot\":false,\"body\":\"<!-- factory-review:v1 head=abc123 diff=$(gh_diff | shasum -a 256 | cut -c1-16) verdict=APPROVED -->\",\"createdAt\":\"2026-01-01T00:00:00Z\"}"; exit 0;;
  "api repos/"*"/branches/"*) echo "basetip"; exit 0;;
  "api repos/"*"/compare/"*"--jq .merge_base_commit.sha"*) echo "${STUB_MERGE_BASE:-basetip}"; exit 0;;
  "pr diff"*) gh_diff; exit 0;;
  "pr edit"*|"pr comment"*|"label create"*|"api"*) exit 0;;
esac
exit 0
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear issue") echo "{\"result\":{\"issue\":{\"identifier\":\"${3:-ENG-1}\",\"title\":\"Test\",\"state\":{\"name\":\"Done\"},\"labels\":[],\"description\":\"Test ticket\"},\"comments\":[]}}";;
  "linear comment") exit 0;;
esac
exit 0
EOS
cat > "$T/stub/sleep" <<'EOS'
#!/bin/bash
exit 0
EOS
chmod +x "$T/stub/"*; export STUB_LOG="$T/calls" STUB_HEAD_FILE="$T/head" STUB_LABEL_REMOVED="$T/labels-removed" STUB_LABEL_ADDED="$T/labels-added" STUB_HEAD_COUNTER="$T/head-count" STUB_CHECKS_COUNTER="$T/checks-count"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=w CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null >/dev/null 2>&1
POLFILE="$SF/intake-policy.json"
jq '.enabled=true | .merge.allowBotMerge=true | .merge.mode="auto" | .repositories["Test App"].checksRe="^(build|test)" | .repositories["Test App"].requiredCheckCount=2' "$POLFILE" > "$T/p" && mv "$T/p" "$POLFILE"
cp "$POLFILE" "$T/policy.base"

# ---- unit tests for bin/merge-queue.sh ----
. "$SF/bin/lib.sh"
. "$SF/bin/merge-queue.sh"
REPO_GH="acme/test-app"
PROJECT_SLUG="test-app"
FACTORY_PROJECT="Test App"
QDIR="$SF/state/merge-queue"
nowiso() { date -u +%FT%TZ; }
entry() { # id pr ready testState mergeState seqAtWait testsStarted [status] [updatedAt]
  local id=$1 pr=$2 ready=$3 test=$4 merge=$5 seqat=$6 started=$7 status=${8:-waiting} updated=${9:-$(nowiso)}
  mkdir -p "$QDIR"
  jq -nc --arg id "$id" --argjson pr "$pr" --arg ready "$ready" --arg test "$test" --arg merge "$merge" \
    --argjson seqat "$seqat" --arg status "$status" --arg updated "$updated" --arg st "$started" '
    ({id:$id, status:$status, pr:$pr, readySince:$ready, testState:$test, mergeState:$merge,
      seqAtWait:$seqat, updatedAt:$updated}
     + (if $st=="MISSING" then {} elif $st=="null" then {testsStarted:null} else {testsStarted:($st=="true")} end))' > "$QDIR/$id.json"
}
qreset() { rm -rf "$QDIR"; mkdir -p "$QDIR"; printf '0\n' > "$QDIR/seq"; }
qsetseq() { printf '%s\n' "$1" > "$QDIR/seq"; }
qsetpass() { jq "$1" "$POLFILE" > "$T/p" && mv "$T/p" "$POLFILE"; }

qreset
entry test-app-1 1 "2026-01-01T00:00:01Z" pass behind 0 false
entry test-app-2 2 "2026-01-01T00:00:03Z" pass clean 0 false
entry test-app-3 3 "2026-01-01T00:00:00Z" fail clean 0 false
ok "unit: group 1 (tests pass and clean) is chosen over group 2 and group 3" "[ \"\$(mq_next)\" = test-app-2 ]"

qreset
entry test-app-1 1 "2026-01-01T00:00:01Z" pass behind 0 false
entry test-app-3 3 "2026-01-01T00:00:00Z" fail clean 0 false
ok "unit: group 2 (tests pass, behind) is chosen over group 3" "[ \"\$(mq_next)\" = test-app-1 ]"

qreset
entry test-app-4 4 "2026-01-01T00:00:05Z" pass clean 0 false
entry test-app-6 6 "2026-01-01T00:00:00Z" unknown clean 0 false
entry test-app-7 7 "2026-01-01T00:00:00Z" pass unknown 0 false
ok "unit: unknown test state or unknown merge state ranks in group 3 and never beats a ready entry" "[ \"\$(mq_next)\" = test-app-4 ]"

qreset
entry test-app-9 9 "2026-01-01T00:00:00Z" pass clean 0 false
entry test-app-10 10 "2026-01-01T00:00:02Z" pass clean 0 false
ok "unit: inside a group the oldest readySince wins" "[ \"\$(mq_next)\" = test-app-9 ]"

qreset
entry test-app-10 10 "2026-01-01T00:00:00Z" pass clean 0 false
entry test-app-2 2 "2026-01-01T00:00:00Z" pass clean 0 false
ok "unit: equal readySince falls back to the lowest pull request number" "[ \"\$(mq_next)\" = test-app-2 ]"

qreset; qsetseq 3
entry test-app-7 7 "2026-01-01T00:00:00Z" fail clean 0 true
entry test-app-8 8 "2026-01-01T00:00:01Z" pass clean 3 false
ok "unit: an entry at maxPassOvers (default 3) is forced before a readier waiting entry" "[ \"\$(mq_next)\" = test-app-7 ]"

qreset; qsetseq 2
entry test-app-7 7 "2026-01-01T00:00:00Z" fail clean 0 true
entry test-app-8 8 "2026-01-01T00:00:01Z" pass clean 2 false
ok "unit: below maxPassOvers the readier entry still goes first" "[ \"\$(mq_next)\" = test-app-8 ]"

qreset; qsetseq 1; qsetpass '.merge.queue={maxPassOvers:1}'
entry test-app-7 7 "2026-01-01T00:00:00Z" fail clean 0 true
entry test-app-8 8 "2026-01-01T00:00:01Z" pass clean 1 false
ok "unit: merge.queue.maxPassOvers from policy is honoured (set to 1)" "[ \"\$(mq_next)\" = test-app-7 ]"

qreset; qsetseq 1; qsetpass '.merge.queue={maxPassOvers:"bad"}'
: > "$SF/logs/factory.jsonl"
entry test-app-7 7 "2026-01-01T00:00:00Z" fail clean 0 true
entry test-app-8 8 "2026-01-01T00:00:01Z" pass clean 1 false
ok "unit: a non-numeric maxPassOvers falls back to 3" "[ \"\$(mq_next)\" = test-app-8 ]"
ok "unit: a bad maxPassOvers logs one fallback line" "grep -q 'ignored merge.queue.maxPassOvers' '$SF/logs/factory.jsonl'"
qsetpass '.merge.queue={maxPassOvers:0}'
ok "unit: a non-positive maxPassOvers also falls back to 3" "[ \"\$(mq_next)\" = test-app-8 ]"
cp "$T/policy.base" "$POLFILE"
qsetpass 'del(.merge.queue)'

qreset; qsetseq 3
entry test-app-1 1 "2026-01-01T00:00:00Z" fail clean 0 false
entry test-app-2 2 "2026-01-01T00:00:05Z" pass clean 3 false
ok "unit: rule 2 lets a ready-now entry go ahead of a forced group 3 front whose testsStarted is false" "[ \"\$(mq_next)\" = test-app-2 ]"

qreset; qsetseq 3
entry test-app-1 1 "2026-01-01T00:00:00Z" fail clean 0 true
entry test-app-2 2 "2026-01-01T00:00:05Z" pass clean 3 false
ok "unit: rule 2 does not jump when the front entry's testsStarted is true" "[ \"\$(mq_next)\" = test-app-1 ]"

qreset; qsetseq 3
entry test-app-1 1 "2026-01-01T00:00:00Z" fail clean 0 MISSING
entry test-app-2 2 "2026-01-01T00:00:05Z" pass clean 3 false
ok "unit: rule 2 does not jump when testsStarted is missing" "[ \"\$(mq_next)\" = test-app-1 ]"

qreset; qsetseq 3
entry test-app-1 1 "2026-01-01T00:00:00Z" fail clean 0 null
entry test-app-2 2 "2026-01-01T00:00:05Z" pass clean 3 false
ok "unit: rule 2 does not jump when testsStarted is unknown" "[ \"\$(mq_next)\" = test-app-1 ]"

qreset; qsetseq 3
entry test-app-7 7 "2026-01-01T00:00:00Z" fail clean 0 false
entry test-app-8 8 "2026-01-01T00:00:05Z" pass clean 3 false
ok "unit: rule 2 lets a ready-now entry go ahead of a forced front whose testsStarted is false" "[ \"\$(mq_next)\" = test-app-8 ]"

qreset; qsetseq 3
entry test-app-7 7 "2026-01-01T00:00:00Z" fail clean 0 true
entry test-app-8 8 "2026-01-01T00:00:05Z" pass clean 3 false
ok "unit: rule 2 does not jump ahead of a forced front whose testsStarted is true" "[ \"\$(mq_next)\" = test-app-7 ]"

qreset
entry test-app-9 9 "2026-01-01T00:00:00Z" pass clean 0 false waiting "2020-01-01T00:00:00Z"
entry test-app-5 5 "2026-01-01T00:00:10Z" pass behind 0 false
ok "unit: a stale entry is ignored by the order" "[ \"\$(mq_next)\" = test-app-5 ]"
mq_prune
ok "unit: mq_prune removes the stale entry and keeps the fresh one" "[ ! -e '$QDIR/test-app-9.json' ] && [ -e '$QDIR/test-app-5.json' ]"

qreset
entry test-app-8 8 "2026-01-01T00:00:00Z" pass clean 0 false merging
entry test-app-9 9 "2026-01-01T00:00:10Z" pass behind 0 false waiting
ok "unit: a merging entry is not a waiting candidate" "[ \"\$(mq_next)\" = test-app-9 ]"

qreset; qsetseq 5
entry test-app-6 6 "2026-01-01T00:00:00Z" pass clean 2 false
ok "unit: mq_pass_overs prints max(0, seq - seqAtWait)" "[ \"\$(mq_pass_overs test-app-6)\" = 3 ]"
qsetseq 1
ok "unit: mq_pass_overs clamps at zero when seq is behind seqAtWait" "[ \"\$(mq_pass_overs test-app-6)\" = 0 ]"
qreset
mq_seq_bump; mq_seq_bump
ok "unit: mq_seq_bump increments the shared counter" "[ \"\$(mq_seq)\" = 2 ]"
mq_register ENG-1 5 "2026-01-01T00:00:00Z"
ok "unit: mq_register publishes a waiting entry with its readiness timestamp and seqAtWait" "jq -e '.status==\"waiting\" and .readySince==\"2026-01-01T00:00:00Z\" and .seqAtWait==2 and .pr==5 and .testState==\"unknown\" and .mergeState==\"unknown\"' '$QDIR/test-app-5.json' >/dev/null"
ok "unit: mq_live_others excludes this waiter" "[ -z \"\$(mq_live_others ENG-1 5)\" ]"
mq_touch ENG-1 5
ok "unit: mq_touch keeps the entry and leaves its facts alone" "jq -e '.testState==\"unknown\" and .readySince==\"2026-01-01T00:00:00Z\"' '$QDIR/test-app-5.json' >/dev/null"
mq_status_merging ENG-1 5
ok "unit: mq_status_merging flips status to merging" "jq -e '.status==\"merging\"' '$QDIR/test-app-5.json' >/dev/null"
mq_remove ENG-1 5
ok "unit: mq_remove deletes this waiter's entry" "[ ! -e '$QDIR/test-app-5.json' ]"

# ---- integration tests through bin/merge.sh ----
claim_at() { # KEY STAGE
  local key=$1 stage=${2:-review}
  mkdir -p "$SF/state/claims/test-app/$key"
  jq -nc --arg i "$key" --arg s "$stage" '{issue:$i,stage:$s,reviewApproved:true}' > "$SF/state/claims/test-app/$key/state.json"
}
reset_state() {
  rm -rf "$SF/state/locks" "$SF/state/merge-queue" "$SF/state/claims"
  mkdir -p "$SF/state/locks" "$SF/state/claims/test-app" "$SF/logs"
  : > "$SF/logs/factory.jsonl"
  rm -f "$STUB_LOG" "$STUB_LOG.merge" "$T/out"
}
run_merge() { # KEY PR SUBJECT -> rc, writes $T/out
  local key=$1 pr=$2 subj=$3
  "$SF/bin/merge.sh" "$key" "$pr" "$subj" > "$T/out" 2>&1 </dev/null
  echo $?
}
live_other_entry() { # id pr ready test merge status
  local id=$1 pr=$2 ready=$3 test=$4 merge=$5 status=${6:-waiting}
  mkdir -p "$SF/state/merge-queue"
  jq -nc --arg id "$id" --argjson pr "$pr" --arg ready "$ready" --arg test "$test" --arg merge "$merge" \
    --arg status "$status" --arg now "$(nowiso)" \
    '{id:$id,status:$status,pr:$pr,readySince:$ready,testState:$test,mergeState:$merge,seqAtWait:0,seq:0,testsStarted:false,updatedAt:$now,repo:"acme/test-app",project:"Test App",key:"ENG-4"}' \
    > "$SF/state/merge-queue/$id.json"
}

# ---- validate-policy optional merge.queue check ----
VP="$D/setup/validate-policy.sh"
jq '.merge.queue={maxPassOvers:2}' "$T/policy.base" > "$T/vq-ok.json"
jq '.merge.queue={maxPassOvers:0}' "$T/policy.base" > "$T/vq-zero.json"
jq '.merge.queue={}' "$T/policy.base" > "$T/vq-empty.json"
rc=0; "$VP" "$T/vq-ok.json" > "$T/vq-out" 2>&1 || rc=$?
ok "validate-policy accepts optional merge.queue.maxPassOvers as a positive integer" "grep -q '^PASS  optional merge.queue, if present, has a positive integer maxPassOvers' '$T/vq-out'"
rc=0; "$VP" "$T/vq-zero.json" > "$T/vq-out" 2>&1 || rc=$?
ok "validate-policy rejects merge.queue.maxPassOvers 0" "[ $rc = 1 ] && grep -q '^FAIL  optional merge.queue, if present, has a positive integer maxPassOvers' '$T/vq-out'"
rc=0; "$VP" "$T/vq-empty.json" > "$T/vq-out" 2>&1 || rc=$?
ok "validate-policy rejects merge.queue without maxPassOvers" "[ $rc = 1 ] && grep -q '^FAIL  optional merge.queue' '$T/vq-out'"

echo "--- integration: waiting conflict exits 4 and leaves no lock or entry"
reset_state
claim_at ENG-1 review
live_other_entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean waiting
: > "$STUB_LOG"
rc=$(GH_TRY_FAST=1 STUB_MERGEABLE=conflict run_merge ENG-1 5 "Test (#5)")
ok "waiting PR with a new conflict exits 4 with the conflict message" "[ $rc = 4 ] && grep -q 'merge conflicts with main' '$T/out'"
ok "waiting conflict leaves no merge-queue lock, no pr lock and no own entry" "[ ! -d '$SF/state/locks/merge-queue' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ]"
ok "waiting conflict never calls update-branch or merge" "! grep -q 'pr update-branch' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ]"
ok "waiting conflict leaves the other waiter's entry alone" "[ -e '$SF/state/merge-queue/test-app-4.json' ]"

echo "--- integration: held fresh lock keeps the waiter waiting to timeout with no forge writes"
reset_state
claim_at ENG-1 review
"$SF/bin/lock.sh" acquire merge-queue other-owner 90 || exit 2
: > "$STUB_LOG"
rc=$(GH_TRY_FAST=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=0 run_merge ENG-1 5 "Test (#5)")
ok "held merge-queue lock ends in the existing wait timeout message" "[ $rc = 2 ] && grep -q 'merge queue wait timeout' '$T/out'"
ok "held lock causes no update-branch and no merge call" "! grep -q 'pr update-branch' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ]"
ok "timed-out waiter releases its pr lock and entry but not another owner's merge-queue lock" "[ ! -d '$SF/state/locks/pr-test-app-5' ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ] && [ -d '$SF/state/locks/merge-queue' ] && grep -q other-owner '$SF/state/locks/merge-queue/owner.json'"
rm -rf "$SF/state/locks/merge-queue"

echo "--- integration: stale entry from a dead waiter is pruned and a lone waiter merges on the fast path"
reset_state
claim_at ENG-1 review
mkdir -p "$SF/state/merge-queue"
jq -nc --arg now "2020-01-01T00:00:00Z" '{id:"test-app-9",status:"waiting",pr:9,readySince:$now,testState:"pass",mergeState:"clean",seqAtWait:0,seq:0,testsStarted:false,updatedAt:$now}' > "$SF/state/merge-queue/test-app-9.json"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(GH_TRY_FAST=1 DRY_MERGE=1 run_merge ENG-1 5 "Test (#5)")
ok "stale dead-waiter entry does not block or win: lone waiter reaches DRY_MERGE" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out'"
ok "the stale entry and the waiter's own entry are both gone after the run" "[ ! -e '$SF/state/merge-queue/test-app-9.json' ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ]"
ok "the lone waiter took no queue-refresh fact reads before taking the lock" "! grep -q 'mergeStateStatus,mergeable,baseRefName,headRefOid' '$STUB_LOG'"
ok "the lone waiter released both locks" "[ ! -d '$SF/state/locks/merge-queue' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ]"

echo "--- integration: entry is gone after a needs-human run"
reset_state
claim_at ENG-1 review
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(GH_TRY_FAST=1 STUB_UNRESOLVED_THREADS=1 run_merge ENG-1 5 "Test (#5)")
ok "needs-human run exits 2 and does not merge" "[ $rc = 2 ] && grep -q 'unresolved review threads' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
ok "needs-human run leaves no queue entry and no locks" "[ ! -e '$SF/state/merge-queue/test-app-5.json' ] && [ ! -d '$SF/state/locks/merge-queue' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ]"

echo "--- integration: entry is gone after an exit 5 approval stop"
reset_state
claim_at ENG-1 review
qsetpass '.merge.mode="onApproval" | .merge.allowBotMerge=true'
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(GH_TRY_FAST=1 run_merge ENG-1 5 "Test (#5)")
ok "onApproval run without an approval signal exits 5 after parking" "[ $rc = 5 ] && grep -q 'awaiting approval' '$T/out'"
ok "exit 5 approval stop leaves no queue entry and no locks" "[ ! -e '$SF/state/merge-queue/test-app-5.json' ] && [ ! -d '$SF/state/locks/merge-queue' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ]"
cp "$T/policy.base" "$POLFILE"

echo "--- integration: two merges cannot overlap and the lock has one owner throughout"
reset_state
claim_at ENG-1 review
claim_at ENG-2 review
MARK="$T/upd-marker"; REL="$T/upd-release"
rm -f "$MARK" "$REL"
: > "$T/calls1"; : > "$T/calls2"; rm -f "$T/calls1.merge" "$T/calls2.merge"
STUB_LOG="$T/calls1" STUB_SLOW_UPDATE=1 STUB_UPDATE_MARKER="$MARK" STUB_UPDATE_RELEASE="$REL" GH_TRY_FAST=1 DRY_MERGE=1 \
  "$SF/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/out1" 2>&1 </dev/null &
p1=$!
i=0; while [ ! -e "$MARK" ] && [ "$i" -lt 200 ]; do /bin/sleep 0.05; i=$((i+1)); done
ok "first merge acquired the queue lock before the slow update" "[ -e '$MARK' ] && [ -f '$SF/state/locks/merge-queue/owner.json' ] && jq -e '.owner==\"merge-ENG-1-pr5\"' '$SF/state/locks/merge-queue/owner.json' >/dev/null"
rc2=$(STUB_LOG="$T/calls2" GH_TRY_FAST=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=0 \
  "$SF/bin/merge.sh" ENG-2 6 "Test (#6)" > "$T/out2" 2>&1 </dev/null; echo $?)
ok "second merge cannot acquire the held lock and times out without merging" "[ $rc2 = 2 ] && grep -q 'merge queue wait timeout' '$T/out2' && [ ! -e '$T/calls2.merge' ] && ! grep -q 'pr update-branch' '$T/calls2'"
ok "the merge-queue lock still has exactly one owner while the first merge runs" "jq -e '.owner==\"merge-ENG-1-pr5\"' '$SF/state/locks/merge-queue/owner.json' >/dev/null"
ok "the second waiter left no entry or pr lock behind" "[ ! -e '$SF/state/merge-queue/test-app-6.json' ] && [ ! -d '$SF/state/locks/pr-test-app-6' ]"
: > "$REL"
rc1=0; wait "$p1" || rc1=$?
ok "first merge finishes after the second timed out" "[ $rc1 = 0 ] && grep -q 'DRY_MERGE' '$T/out1' && [ \"\$(grep -c 'pr update-branch' '$T/calls1')\" = 1 ]"
ok "both locks and the queue entry are gone after the first merge exits" "[ ! -d '$SF/state/locks/merge-queue' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
