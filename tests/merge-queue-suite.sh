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
    if [ ! -f "$HOME/.orca/software-factory/state/locks/merge-queue/owner.json" ]; then
      echo "queue-fact-read-before-lock" >> "$STUB_LOG"
      printf '{"mergeable":"%s","baseBranch":"main","headSha":"abc123"}\n' "${STUB_QUEUE_STATE:-${STUB_MERGEABLE:-clean}}"; exit 0
    fi
    printf '{"mergeable":"%s","baseBranch":"main","headSha":"abc123"}\n' "${STUB_MERGE_STATE_PR:-${STUB_MERGEABLE:-behind}}"; exit 0;;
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
  "api repos/"*"/commits/"*"/status")
    if [ -n "${STUB_MACOS_LOCK_SEEN:-}" ] && [ -f "$HOME/.orca/software-factory/state/locks/merge-queue/owner.json" ]; then
      jq -r .owner "$HOME/.orca/software-factory/state/locks/merge-queue/owner.json" > "$STUB_MACOS_LOCK_SEEN"
    fi
    st="${STUB_MACOS_STATUS:-success}"
    if [ "$st" = none ]; then
      printf '{"state":"pending","statuses":[]}\n'
    else
      printf '{"state":"pending","statuses":[{"context":"tests macOS","state":"%s"}]}\n' "$st"
    fi
    exit 0;;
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
# shellcheck disable=SC2034 # read by sourced bin/lib.sh and bin/merge-queue.sh
REPO_GH="acme/test-app"
# shellcheck disable=SC2034 # read by sourced bin/lib.sh and bin/merge-queue.sh
PROJECT_SLUG="test-app"
# shellcheck disable=SC2034 # read by sourced bin/lib.sh and bin/merge-queue.sh
FACTORY_PROJECT="Test App"
QDIR="$SF/state/merge-queue"
nowiso() { date -u +%FT%TZ; }
entry() { # id pr ready testState mergeState seqAtWait [status] [updatedAt]
  local id=$1 pr=$2 ready=$3 test=$4 merge=$5 seqat=$6 status=${7:-waiting} updated=${8:-$(nowiso)}
  mkdir -p "$QDIR"
  jq -nc --arg id "$id" --argjson pr "$pr" --arg ready "$ready" --arg test "$test" --arg merge "$merge" \
    --argjson seqat "$seqat" --arg status "$status" --arg updated "$updated" '
    {id:$id, status:$status, pr:$pr, readySince:$ready, testState:$test, mergeState:$merge,
     seqAtWait:$seqat, updatedAt:$updated}' > "$QDIR/$id.json"
}
turn() { # seq id pr readySince
  local seq=$1 id=$2 pr=$3 ready=$4
  mkdir -p "$QDIR"
  jq -nc --argjson seq "$seq" --arg id "$id" --argjson pr "$pr" --arg ready "$ready" \
    '{seq:$seq,id:$id,pr:$pr,readySince:$ready}' >> "$QDIR/turns"
}
qreset() { rm -rf "$QDIR"; mkdir -p "$QDIR"; unset _MQ_MAX_PASS_OVERS_LOGGED MQ_MAX_PASS_OVERS; }
qsetpass() { jq "$1" "$POLFILE" > "$T/p" && mv "$T/p" "$POLFILE"; }

qreset
entry test-app-1 1 "2026-01-01T00:00:01Z" pass behind 0
entry test-app-2 2 "2026-01-01T00:00:03Z" pass clean 0
entry test-app-3 3 "2026-01-01T00:00:00Z" fail clean 0
ok "unit: group 1 (tests pass and clean) is chosen over group 2 and group 3" "[ \"\$(mq_next)\" = test-app-2 ]"

qreset
entry test-app-1 1 "2026-01-01T00:00:01Z" pass behind 0
entry test-app-3 3 "2026-01-01T00:00:00Z" fail clean 0
ok "unit: group 2 (tests pass, behind) is chosen over group 3" "[ \"\$(mq_next)\" = test-app-1 ]"

qreset
entry test-app-4 4 "2026-01-01T00:00:05Z" pass clean 0
entry test-app-6 6 "2026-01-01T00:00:00Z" unknown clean 0
entry test-app-7 7 "2026-01-01T00:00:00Z" pass unknown 0
ok "unit: unknown test state or unknown merge state ranks in group 3 and never beats a ready entry" "[ \"\$(mq_next)\" = test-app-4 ]"

qreset
entry test-app-9 9 "2026-01-01T00:00:00Z" pass clean 0
entry test-app-10 10 "2026-01-01T00:00:02Z" pass clean 0
ok "unit: inside a group the oldest readySince wins" "[ \"\$(mq_next)\" = test-app-9 ]"

qreset
entry test-app-10 10 "2026-01-01T00:00:00Z" pass clean 0
entry test-app-2 2 "2026-01-01T00:00:00Z" pass clean 0
ok "unit: equal readySince falls back to the lowest pull request number" "[ \"\$(mq_next)\" = test-app-2 ]"

qreset
entry test-app-7 7 "2026-01-01T00:00:00Z" fail clean 0
entry test-app-8 8 "2026-01-01T00:00:01Z" pass clean 3
turn 1 test-app-8 8 "2026-01-01T00:00:01Z"
turn 2 test-app-9 9 "2026-01-01T00:00:02Z"
turn 3 test-app-10 10 "2026-01-01T00:00:03Z"
ok "unit: an entry at maxPassOvers (default 3) is forced before a readier waiting entry" "[ \"\$(mq_next)\" = test-app-7 ]"

qreset
entry test-app-7 7 "2026-01-01T00:00:00Z" fail clean 0
entry test-app-8 8 "2026-01-01T00:00:01Z" pass clean 2
turn 1 test-app-8 8 "2026-01-01T00:00:01Z"
turn 2 test-app-9 9 "2026-01-01T00:00:02Z"
ok "unit: below maxPassOvers the readier entry still goes first" "[ \"\$(mq_next)\" = test-app-8 ]"

qreset; qsetpass '.merge.queue={maxPassOvers:1}'
entry test-app-7 7 "2026-01-01T00:00:00Z" fail clean 0
entry test-app-8 8 "2026-01-01T00:00:01Z" pass clean 1
turn 1 test-app-8 8 "2026-01-01T00:00:01Z"
ok "unit: merge.queue.maxPassOvers from policy is honoured (set to 1)" "[ \"\$(mq_next)\" = test-app-7 ]"

qreset; qsetpass '.merge.queue={maxPassOvers:"bad"}'
: > "$SF/logs/factory.jsonl"
entry test-app-7 7 "2026-01-01T00:00:00Z" fail clean 0
entry test-app-8 8 "2026-01-01T00:00:01Z" pass clean 1
turn 1 test-app-8 8 "2026-01-01T00:00:01Z"
mq_next > "$T/next1"
mq_next > "$T/next2"
ok "unit: a non-numeric maxPassOvers falls back to 3" "[ \"\$(cat '$T/next1')\" = test-app-8 ] && [ \"\$(cat '$T/next2')\" = test-app-8 ]"
ok "unit: a bad maxPassOvers logs one fallback line per process" "[ \$(grep -c 'ignored merge.queue.maxPassOvers' '$SF/logs/factory.jsonl') = 1 ]"
qsetpass '.merge.queue={maxPassOvers:0}'
ok "unit: a non-positive maxPassOvers also falls back to 3" "[ \"\$(mq_next)\" = test-app-8 ]"
cp "$T/policy.base" "$POLFILE"
qsetpass 'del(.merge.queue)'

qreset
entry test-app-7 7 "2026-01-01T00:00:00Z" unknown unknown 0
entry test-app-8 8 "2026-01-01T00:00:01Z" pass clean 3
turn 1 test-app-8 8 "2026-01-01T00:00:01Z"
turn 2 test-app-9 9 "2026-01-01T00:00:02Z"
turn 3 test-app-10 10 "2026-01-01T00:00:03Z"
ok "unit: a forced group 3 entry with no test run is chosen over a group 1 entry" "[ \"\$(mq_next)\" = test-app-7 ]"

qreset
entry test-app-7 7 "2026-01-01T00:00:00Z" fail clean 0
jq '.testsStarted=false' "$QDIR/test-app-7.json" > "$T/e" && mv "$T/e" "$QDIR/test-app-7.json"
entry test-app-8 8 "2026-01-01T00:00:01Z" pass clean 3
turn 1 test-app-8 8 "2026-01-01T00:00:01Z"
turn 2 test-app-9 9 "2026-01-01T00:00:02Z"
turn 3 test-app-10 10 "2026-01-01T00:00:03Z"
ok "unit: a forced group 3 entry is never jumped even when testsStarted is false" "[ \"\$(mq_next)\" = test-app-7 ]"

qreset
entry test-app-1 1 "2026-01-01T00:00:00Z" unknown unknown 0
entry test-app-2 2 "2026-01-01T00:00:05Z" pass clean 0
ok "unit: with no forced entry a group 1 entry is chosen over an older group 3 entry with no test run" "[ \"\$(mq_next)\" = test-app-2 ]"

qreset
entry test-app-1 1 "2026-01-01T00:00:00Z" fail clean 0
entry test-app-2 2 "2026-01-01T00:00:05Z" pass clean 0
ok "unit: with no forced entry a group 1 entry is chosen over an older group 3 entry with a test run" "[ \"\$(mq_next)\" = test-app-2 ]"

qreset
entry test-app-7 7 "2026-01-01T00:00:00Z" fail clean 0
turn 1 test-app-1 1 "2025-12-31T00:00:00Z"
turn 2 test-app-2 2 "2025-12-31T00:00:01Z"
turn 3 test-app-3 3 "2025-12-31T00:00:02Z"
entry test-app-8 8 "2026-01-01T00:00:01Z" pass clean 3
ok "unit: three turns by older pull requests give count 0 and do not force" "[ \"\$(mq_pass_overs test-app-7)\" = 0 ] && [ \"\$(mq_next)\" = test-app-8 ]"

qreset
entry test-app-7 7 "2026-01-01T00:00:00Z" fail clean 0
turn 1 test-app-8 8 "2026-01-01T00:00:01Z"
turn 2 test-app-9 9 "2026-01-01T00:00:02Z"
turn 3 test-app-10 10 "2026-01-01T00:00:03Z"
entry test-app-8 8 "2026-01-01T00:00:01Z" pass clean 3
ok "unit: three turns by later-ready pull requests give count 3, force, and win over group 1" "[ \"\$(mq_pass_overs test-app-7)\" = 3 ] && [ \"\$(mq_next)\" = test-app-7 ]"

qreset
entry test-app-7 7 "2026-01-01T00:00:00Z" fail clean 0
turn 1 test-app-1 1 "2025-12-31T00:00:00Z"
turn 2 test-app-2 2 "2025-12-31T00:00:01Z"
turn 3 test-app-8 8 "2026-01-01T00:00:01Z"
turn 4 test-app-9 9 "2026-01-01T00:00:02Z"
entry test-app-8 8 "2026-01-01T00:00:01Z" pass clean 4
ok "unit: two later and two older turns give count 2 and no force" "[ \"\$(mq_pass_overs test-app-7)\" = 2 ] && [ \"\$(mq_next)\" = test-app-8 ]"

qreset
entry test-app-7 7 "2026-01-01T00:00:00Z" fail clean 2
turn 1 test-app-8 8 "2026-01-01T00:00:01Z"
turn 2 test-app-9 9 "2026-01-01T00:00:02Z"
turn 3 test-app-7 7 "2026-01-01T00:00:00Z"
turn 4 test-app-10 10 "2026-01-01T00:00:03Z"
ok "unit: a turn before the entry registered and a turn by the entry itself are not counted" "[ \"\$(mq_pass_overs test-app-7)\" = 1 ]"

qreset
entry test-app-7 7 "2026-01-01T00:00:00Z" fail clean 0
turn 1 test-app-6 6 "2026-01-01T00:00:00Z"
ok "unit: a turn with the same readySince and a lower PR number does not count" "[ \"\$(mq_pass_overs test-app-7)\" = 0 ]"
turn 2 test-app-8 8 "2026-01-01T00:00:00Z"
ok "unit: a turn with the same readySince and a higher PR number counts" "[ \"\$(mq_pass_overs test-app-7)\" = 1 ]"

qreset
entry test-app-5 5 "2026-01-01T00:00:00Z" fail clean 3
entry test-app-9 9 "2026-01-01T00:00:10Z" fail clean 0
turn 1 test-app-10 10 "2026-01-01T00:00:11Z"
turn 2 test-app-11 11 "2026-01-01T00:00:12Z"
turn 3 test-app-12 12 "2026-01-01T00:00:13Z"
turn 4 test-app-13 13 "2026-01-01T00:00:14Z"
turn 5 test-app-14 14 "2026-01-01T00:00:15Z"
turn 6 test-app-15 15 "2026-01-01T00:00:16Z"
ok "unit: two forced entries put the older readySince first even when the newer has more pass-overs" "[ \"\$(mq_pass_overs test-app-5)\" = 3 ] && [ \"\$(mq_pass_overs test-app-9)\" = 6 ] && [ \"\$(mq_next)\" = test-app-5 ]"

qreset
entry test-app-7 7 "2026-01-01T00:00:00Z" fail clean 0
ok "unit: a missing turns file gives pass-over count 0" "[ \"\$(mq_pass_overs test-app-7)\" = 0 ]"
printf 'not json\n' > "$QDIR/turns"
ok "unit: a damaged turns file gives pass-over count 0" "[ \"\$(mq_pass_overs test-app-7)\" = 0 ]"
ok "unit: mq_seq reads 0 from a damaged turns file" "[ \"\$(mq_seq)\" = 0 ]"
entry test-app-8 8 "2026-01-01T00:00:01Z" pass clean 0
ok "unit: a damaged turns file does not stop the order" "[ \"\$(mq_next)\" = test-app-8 ]"

qreset
entry test-app-9 9 "2026-01-01T00:00:00Z" pass clean 0 waiting "2020-01-01T00:00:00Z"
entry test-app-5 5 "2026-01-01T00:00:10Z" pass behind 0
ok "unit: a stale entry is ignored by the order" "[ \"\$(mq_next)\" = test-app-5 ]"
mq_prune
ok "unit: mq_prune removes the stale entry and keeps the fresh one" "[ ! -e '$QDIR/test-app-9.json' ] && [ -e '$QDIR/test-app-5.json' ]"

qreset
entry test-app-8 8 "2026-01-01T00:00:00Z" pass clean 0 merging
entry test-app-9 9 "2026-01-01T00:00:10Z" pass behind 0 waiting
ok "unit: a merging entry is not a waiting candidate" "[ \"\$(mq_next)\" = test-app-9 ]"

qreset
mq_record_turn test-app-5 5 "2026-01-01T00:00:00Z"
mq_record_turn test-app-6 6 "2026-01-01T00:00:01Z"
ok "unit: mq_record_turn appends turns with increasing seq" "[ \"\$(mq_seq)\" = 2 ] && [ \"\$(wc -l < '$QDIR/turns' | tr -d ' ')\" = 2 ]"
ok "unit: mq_record_turn writes seq, id, pr and readySince" "tail -n 1 '$QDIR/turns' | jq -e '.seq==2 and .id==\"test-app-6\" and .pr==6 and .readySince==\"2026-01-01T00:00:01Z\"' >/dev/null"
qreset
jq -nc 'range(1;501) | {seq:.,id:("test-app-"+tostring),pr:.,readySince:"2026-01-01T00:00:00Z"}' > "$QDIR/turns"
mq_record_turn test-app-501 501 "2026-01-01T00:00:01Z"
ok "unit: mq_record_turn keeps the newest 500 turns" "[ \$(wc -l < '$QDIR/turns' | tr -d ' ') = 500 ] && [ \"\$(mq_seq)\" = 501 ] && [ \"\$(head -n 1 '$QDIR/turns' | jq -r .seq)\" = 2 ]"

qreset
mq_record_turn test-app-1 1 "2026-01-01T00:00:00Z"
mq_record_turn test-app-2 2 "2026-01-01T00:00:01Z"
mq_register ENG-1 5 "2026-01-01T00:00:00Z"
ok "unit: mq_register publishes a waiting entry with its readiness timestamp and seqAtWait" "jq -e '.status==\"waiting\" and .readySince==\"2026-01-01T00:00:00Z\" and .seqAtWait==2 and .pr==5 and .testState==\"unknown\" and .mergeState==\"unknown\"' '$QDIR/test-app-5.json' >/dev/null"
ok "unit: mq_live_others excludes this waiter" "[ -z \"\$(mq_live_others ENG-1 5)\" ]"
mq_touch ENG-1 5
ok "unit: mq_touch keeps the entry and leaves its facts alone" "jq -e '.testState==\"unknown\" and .readySince==\"2026-01-01T00:00:00Z\"' '$QDIR/test-app-5.json' >/dev/null"
mq_status_merging ENG-1 5
ok "unit: mq_status_merging flips status to merging" "jq -e '.status==\"merging\"' '$QDIR/test-app-5.json' >/dev/null"
mq_remove ENG-1 5
ok "unit: mq_remove deletes this waiter's entry" "[ ! -e '$QDIR/test-app-5.json' ]"

qreset
mq_register ENG-2 6 ""
ok "unit: mq_register uses the registration time when the claim gives no usable readySince" "jq -e '.readySince|test(\"^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$\")' '$QDIR/test-app-6.json' >/dev/null"
qreset
mq_register ENG-3 7 "2026-01-01 00:00:00"
ok "unit: mq_register normalises readySince to one UTC format" "jq -e '.readySince==\"2026-01-01T00:00:00Z\"' '$QDIR/test-app-7.json' >/dev/null"

qreset
mq_record_turn test-app-1 1 "2026-01-01T00:00:00Z"
mq_register ENG-5 5 "2026-01-01T00:00:00Z"
mq_record_turn test-app-8 8 "2026-01-01T00:00:05Z"
mq_record_turn test-app-9 9 "2026-01-01T00:00:06Z"
mq_record_turn test-app-10 10 "2026-01-01T00:00:07Z"
rm -f "$QDIR/test-app-5.json"
mq_refresh ENG-5 5
ok "unit: a recreated entry keeps its readySince and seqAtWait" "jq -e '.readySince==\"2026-01-01T00:00:00Z\" and .seqAtWait==1' '$QDIR/test-app-5.json' >/dev/null"
ok "unit: a recreated entry keeps its pass-over count" "[ \"\$(mq_pass_overs test-app-5)\" = 3 ]"

# ---- unit tests for mq_order, mq_lock_holder and mq_entry_alive ----
qreset
entry test-app-1 1 "2026-01-01T00:00:01Z" pass behind 0
entry test-app-2 2 "2026-01-01T00:00:03Z" pass clean 0
entry test-app-3 3 "2026-01-01T00:00:00Z" fail clean 0
ordered=$(mq_order test-app-1 test-app-2 test-app-3 | tr '\n' ' ')
ok "unit: mq_order orders a plain queue by group, readySince and pr" "[ \"\$ordered\" = 'test-app-2 test-app-1 test-app-3 ' ]"
first_line=$(mq_order test-app-1 test-app-2 test-app-3 | head -n 1)
ok "unit: mq_next equals the first line of mq_order for a plain queue" "[ \"\$(mq_next)\" = \"\$first_line\" ]"

qreset
entry test-app-10 10 "2026-01-01T00:00:00Z" pass clean 0
entry test-app-2 2 "2026-01-01T00:00:00Z" pass clean 0
entry test-app-4 4 "2025-12-31T23:59:59Z" pass behind 0
entry test-app-6 6 "2025-12-31T23:59:59Z" unknown clean 0
ordered=$(mq_order test-app-10 test-app-2 test-app-4 test-app-6 | tr '\n' ' ')
ok "unit: mq_order orders a mixed-group queue and breaks ties by pr" "[ \"\$ordered\" = 'test-app-2 test-app-10 test-app-4 test-app-6 ' ]"
first_line=$(mq_order test-app-10 test-app-2 test-app-4 test-app-6 | head -n 1)
ok "unit: mq_next equals the first line of mq_order for a mixed-group queue" "[ \"\$(mq_next)\" = \"\$first_line\" ]"

qreset
entry test-app-7 7 "2026-01-01T00:00:00Z" fail clean 0
entry test-app-10 10 "2026-01-01T00:00:05Z" fail clean 0
entry test-app-8 8 "2026-01-01T00:00:01Z" pass clean 6
for i in 1 2 3 4 5 6; do
  turn "$i" "test-app-$((10 + i))" "$((10 + i))" "2026-01-01T00:00:0$((5 + i))Z"
done
ordered=$(mq_order test-app-7 test-app-10 test-app-8 | tr '\n' ' ')
ok "unit: mq_order puts forced entries first by readySince and pr, then the rest by group" "[ \"\$ordered\" = 'test-app-7 test-app-10 test-app-8 ' ]"
# shellcheck disable=SC2034 # used inside the eval'd ok() assertion below
first_line=$(mq_order test-app-7 test-app-10 test-app-8 | head -n 1)
ok "unit: mq_next equals the first line of mq_order for a forced queue" "[ \"\$(mq_next)\" = \"\$first_line\" ]"

qreset
entry test-app-5 5 "2026-01-01T00:00:05Z" fail clean 0
entry test-app-3 3 "2026-01-01T00:00:05Z" fail clean 0
for i in 1 2 3; do
  turn "$i" "test-app-$((20 + i))" "$((20 + i))" "2026-01-01T00:00:0$((5 + i))Z"
done
# shellcheck disable=SC2034 # used inside the eval'd ok() assertion below
ordered=$(mq_order test-app-5 test-app-3 | tr '\n' ' ')
ok "unit: mq_order breaks a forced tie by pr" "[ \"\$ordered\" = 'test-app-3 test-app-5 ' ]"
ok "unit: mq_order fails for a missing entry" "! mq_order test-app-999 >/dev/null 2>&1"
printf 'not json\n' > "$QDIR/test-app-99.json"
ok "unit: mq_order fails for an unparsable entry" "! mq_order test-app-99 >/dev/null 2>&1"

qreset
entry test-app-10 10 "2026-01-01T00:00:00Z" pass clean 0
printf 'not json\n' > "$QDIR/test-app-11.json"
ok "unit: mq_next skips a malformed waiting entry next to a good one" "[ \"\$(mq_next)\" = test-app-10 ]"
ok "unit: _mq_order_ready skips a malformed entry that passed the listing" "[ \"\$(_mq_order_ready test-app-10 test-app-11 | tr '\n' ' ')\" = 'test-app-10 ' ]"
ok "unit: _mq_order_ready skips an entry removed during the read" "[ \"\$(_mq_order_ready test-app-10 test-app-gone | tr '\n' ' ')\" = 'test-app-10 ' ]"

qreset
entry test-app-1 1 "2026-01-01T00:00:05Z" pass clean 3
entry test-app-2 2 "not-a-time" fail clean 0
turn 1 test-app-20 20 "2026-01-01T00:00:06Z"
turn 2 test-app-21 21 "2026-01-01T00:00:07Z"
turn 3 test-app-22 22 "2026-01-01T00:00:08Z"
ok "unit: an unusable readySince still counts later turns as pass-overs and is forced after the limit" "[ \"\$(mq_pass_overs test-app-2)\" = 3 ] && [ \"\$(mq_order test-app-1 test-app-2 | head -n 1)\" = test-app-2 ] && [ \"\$(mq_next)\" = test-app-2 ]"

qreset

lreset() { rm -rf "$SF/state/locks/merge-queue"; }
lockdir="$SF/state/locks/merge-queue"
lreset
out=$(mq_lock_holder); rc=$?
ok "unit: mq_lock_holder says nobody for a missing lock" "[ $rc = 1 ] && [ -z \"\$out\" ]"
lreset
mkdir -p "$lockdir"
touch -t 202001010000 "$lockdir"
out=$(mq_lock_holder); rc=$?
ok "unit: mq_lock_holder says nobody for an ownerless lock older than the grace window" "[ $rc = 1 ] && [ -z \"\$out\" ]"
lreset
mkdir -p "$lockdir"
# shellcheck disable=SC2034 # used inside the eval'd ok() assertion below
out=$(ACQUIRE_GRACE_SEC=60 mq_lock_holder); rc=$?
ok "unit: mq_lock_holder cannot tell for a fresh ownerless lock" "[ $rc = 2 ] && [ -z \"\$out\" ]"
lreset
mkdir -p "$lockdir"
printf '{"owner":"other-owner","since":"2026-01-01T00:00:00Z"}\n' > "$lockdir/owner.json"
out=$(mq_lock_holder); rc=$?
ok "unit: mq_lock_holder cannot tell for an owner that does not match the pattern" "[ $rc = 2 ] && [ -z \"\$out\" ]"
lreset
mkdir -p "$lockdir"
printf '{"owner":"merge-DEV-643-pr141-81855","since":"2026-01-01T00:00:00Z"}\n' > "$lockdir/owner.json"
out=$(mq_lock_holder); rc=$?
ok "unit: mq_lock_holder parses issue, pr and pid from the owner" "[ $rc = 0 ] && [ \"\$out\" = '{\"issue\":\"DEV-643\",\"pr\":141,\"pid\":81855}' ]"
lreset
mkdir -p "$lockdir"
chmod 000 "$lockdir"
out=$(mq_lock_holder); rc=$?
chmod 755 "$lockdir"
ok "unit: mq_lock_holder cannot tell for an unreadable lock directory" "[ $rc = 2 ] && [ -z \"\$out\" ]"
lreset

if [ "$(id -u)" = 0 ]; then
  echo "SKIP  unit: mq_lock_holder cannot tell when state/ cannot be searched (running as root)"
  echo "SKIP  unit: mq_lock_holder cannot tell when state/locks cannot be searched (running as root)"
else
  lreset
  mkdir -p "$lockdir"
  printf '{"owner":"merge-DEV-643-pr141-81855","since":"2026-01-01T00:00:00Z"}\n' > "$lockdir/owner.json"
  chmod 000 "$SF/state"
  out=$(mq_lock_holder); rc=$?
  chmod 755 "$SF/state"
  ok "unit: mq_lock_holder cannot tell when state/ cannot be searched" "[ $rc = 2 ] && [ -z \"\$out\" ]"
  lreset
  mkdir -p "$lockdir"
  printf '{"owner":"merge-DEV-643-pr141-81855","since":"2026-01-01T00:00:00Z"}\n' > "$lockdir/owner.json"
  chmod 000 "$SF/state/locks"
  out=$(mq_lock_holder); rc=$?
  chmod 755 "$SF/state/locks"
  ok "unit: mq_lock_holder cannot tell when state/locks cannot be searched" "[ $rc = 2 ] && [ -z \"\$out\" ]"
  lreset
fi

mkdir -p "$T/psstub"
cat > "$T/psstub/ps" <<'EOS'
#!/bin/bash
pid=""; prev=""
for a in "$@"; do
  if [ "$prev" = "-p" ]; then pid="$a"; fi
  prev="$a"
done
if [ -n "${STUB_PS_LOG:-}" ]; then printf '%s\n' "$pid" >> "$STUB_PS_LOG"; fi
if [ -n "${STUB_PS_FILE:-}" ] && [ -f "$STUB_PS_FILE" ]; then
  jq -r --arg p "$pid" '.[$p] // empty' "$STUB_PS_FILE" 2>/dev/null
fi
exit 0
EOS
chmod +x "$T/psstub/ps"
export STUB_PS_FILE="$T/psmap.json"
alive_entry() { # id key pr pid
  local id=$1 key=$2 pr=$3 pid=$4
  mkdir -p "$QDIR"
  jq -nc --arg id "$id" --arg key "$key" --argjson pr "$pr" --argjson pid "$pid" --arg ready "2026-01-01T00:00:00Z" '
    {id:$id,status:"waiting",key:$key,pr:$pr,pid:$pid,readySince:$ready,
     testState:"pass",mergeState:"clean",seqAtWait:0,updatedAt:$ready}' > "$QDIR/$id.json"
}
alive_call() { # id
  local oldpath=$PATH rc
  PATH="$T/psstub:$PATH"
  mq_entry_alive "$1"; rc=$?
  PATH=$oldpath
  return $rc
}
qreset
/bin/sleep 30 &
live_pid=$!
/bin/sleep 0 &
dead_pid=$!
wait "$dead_pid" 2>/dev/null || true
alive_entry test-app-42 ENG-42 42 "$live_pid"
printf '%s\n' "$(jq -nc --arg p "$live_pid" '{($p): "/bin/bash /factory/bin/merge.sh ENG-42 42 Add widget"}')" > "$STUB_PS_FILE"
alive_call test-app-42
rc=$?
ok "unit: mq_entry_alive is true for a live pid with merge.sh KEY PR followed by a space" "[ $rc = 0 ]"
printf '%s\n' "$(jq -nc --arg p "$live_pid" '{($p): "/bin/bash /factory/bin/merge.sh ENG-42 42"}')" > "$STUB_PS_FILE"
alive_call test-app-42
rc=$?
ok "unit: mq_entry_alive is true for a live pid with merge.sh KEY PR at the end of the command line" "[ $rc = 0 ]"
printf '%s\n' "$(jq -nc --arg p "$live_pid" '{($p): "/bin/bash /factory/bin/merge.sh ENG-42 420 Add widget"}')" > "$STUB_PS_FILE"
alive_call test-app-42
rc=$?
ok "unit: mq_entry_alive requires a boundary after the pull request number" "[ $rc = 1 ]"
alive_entry test-app-43 ENG-43 43 "$dead_pid"
printf '%s\n' "$(jq -nc --arg p "$dead_pid" '{($p): "/bin/bash /factory/bin/merge.sh ENG-43 43 Add widget"}')" > "$STUB_PS_FILE"
alive_call test-app-43
rc=$?
ok "unit: mq_entry_alive is false for a dead pid" "[ $rc = 1 ]"
alive_entry test-app-44 ENG-44 44 "$live_pid"
printf '%s\n' "$(jq -nc --arg p "$live_pid" '{($p): "/bin/sleep 30"}')" > "$STUB_PS_FILE"
alive_call test-app-44
rc=$?
ok "unit: mq_entry_alive is false for a reused process number with another command line" "[ $rc = 1 ]"
alive_entry test-app-45 ENG-45 45 "$live_pid"
: > "$STUB_PS_FILE"
: > "$T/pscount"
STUB_PS_LOG="$T/pscount" alive_call test-app-45
rc=$?
ok "unit: mq_entry_alive cannot tell after ps prints nothing twice" "[ $rc = 2 ] && [ \"\$(wc -l < '$T/pscount' | tr -d ' ')\" = 2 ]"
kill "$live_pid" 2>/dev/null
wait "$live_pid" 2>/dev/null || true
unset STUB_PS_FILE
qreset

echo "--- unit: merge_state_pr decides unstable and blocked by ancestry on GitHub"
for st in unstable blocked; do
  ok "unit: GitHub merge_state_pr maps $st to clean when ancestry is up to date" "[ \"\$(GH_TRY_FAST=1 STUB_MERGEABLE=$st STUB_MERGE_BASE=basetip merge_state_pr acme/test-app 5)\" = clean ]"
  ok "unit: GitHub merge_state_pr maps $st to behind when ancestry is behind" "[ \"\$(GH_TRY_FAST=1 STUB_MERGEABLE=$st STUB_MERGE_BASE=oldbase merge_state_pr acme/test-app 5)\" = behind ]"
done
ok "unit: GitHub merge_state_pr keeps an unreadable state unknown" "[ \"\$(GH_TRY_FAST=1 STUB_MERGEABLE=unknown merge_state_pr acme/test-app 5)\" = unknown ]"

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
    '{id:$id,status:$status,pr:$pr,readySince:$ready,testState:$test,mergeState:$merge,seqAtWait:0,updatedAt:$now,repo:"acme/test-app",project:"Test App",key:"ENG-4"}' \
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

echo "--- integration: a waiter mq_next does not pick leaves a free merge-queue lock alone"
reset_state
claim_at ENG-1 review
jq '.awaitingSince="2026-01-01T00:00:05Z"' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/c" && mv "$T/c" "$SF/state/claims/test-app/ENG-1/state.json"
live_other_entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean waiting
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(GH_TRY_FAST=1 DRY_MERGE=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=0 run_merge ENG-1 5 "Test (#5)")
ok "a waiter mq_next does not pick times out without taking the free lock" "[ $rc = 2 ] && grep -q 'merge queue wait timeout' '$T/out'"
ok "the unpicked waiter made no update-branch or merge call" "! grep -q 'pr update-branch' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ]"
ok "the free merge-queue lock is still free and the other entry is untouched" "[ ! -d '$SF/state/locks/merge-queue' ] && [ -e '$SF/state/merge-queue/test-app-4.json' ]"

echo "--- integration: a picked group 1 waiter waits while another process holds a fresh lock"
reset_state
claim_at ENG-1 review
jq '.awaitingSince="2026-01-01T00:00:00Z"' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/c" && mv "$T/c" "$SF/state/claims/test-app/ENG-1/state.json"
live_other_entry test-app-4 4 "2026-01-01T00:00:05Z" fail clean waiting
"$SF/bin/lock.sh" acquire merge-queue other-owner 90 || exit 2
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(GH_TRY_FAST=1 DRY_MERGE=1 STUB_MERGE_STATE_PR=clean FACTORY_MERGE_QUEUE_WAIT_MINUTES=0 run_merge ENG-1 5 "Test (#5)")
ok "a picked group 1 waiter times out while a fresh lock is held" "[ $rc = 2 ] && grep -q 'merge queue wait timeout' '$T/out'"
ok "a picked waiter under a held lock makes no update-branch or merge call" "! grep -q 'pr update-branch' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ]"
ok "the other owner still holds the merge-queue lock" "jq -e '.owner==\"other-owner\"' '$SF/state/locks/merge-queue/owner.json' >/dev/null"
rm -rf "$SF/state/locks/merge-queue"

echo "--- integration: stale entry from a dead waiter is pruned and a lone waiter merges on the fast path"
reset_state
claim_at ENG-1 review
mkdir -p "$SF/state/merge-queue"
jq -nc --arg now "2020-01-01T00:00:00Z" '{id:"test-app-9",status:"waiting",pr:9,readySince:$now,testState:"pass",mergeState:"clean",seqAtWait:0,updatedAt:$now}' > "$SF/state/merge-queue/test-app-9.json"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(GH_TRY_FAST=1 DRY_MERGE=1 run_merge ENG-1 5 "Test (#5)")
ok "stale dead-waiter entry does not block or win: lone waiter reaches DRY_MERGE" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out'"
ok "the stale entry and the waiter's own entry are both gone after the run" "[ ! -e '$SF/state/merge-queue/test-app-9.json' ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ]"
ok "the lone waiter took no queue-refresh fact reads before taking the lock" "! grep -q 'queue-fact-read-before-lock' '$STUB_LOG'"
ok "the lone waiter released both locks" "[ ! -d '$SF/state/locks/merge-queue' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ]"

echo "--- integration: entry is gone after a needs-human run"
reset_state
claim_at ENG-1 review
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(GH_TRY_FAST=1 STUB_UNRESOLVED_THREADS=1 run_merge ENG-1 5 "Test (#5)")
ok "needs-human run exits 2 and does not merge" "[ $rc = 2 ] && grep -q 'unresolved review threads' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
ok "needs-human run leaves no queue entry and no locks" "[ ! -e '$SF/state/merge-queue/test-app-5.json' ] && [ ! -d '$SF/state/locks/merge-queue' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ]"
ok "a turn is recorded when the lock is taken even though the run ends needs-human" "jq -e '.seq==1 and .id==\"test-app-5\" and .pr==5' '$SF/state/merge-queue/turns' >/dev/null"

echo "--- integration: a damaged turns file does not stop a merge"
reset_state
claim_at ENG-1 review
mkdir -p "$SF/state/merge-queue"
printf 'not json\n' > "$SF/state/merge-queue/turns"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(GH_TRY_FAST=1 DRY_MERGE=1 run_merge ENG-1 5 "Test (#5)")
ok "a damaged turns file still lets the lone waiter reach DRY_MERGE" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out'"
ok "a damaged turns file is replaced by a valid turn line" "jq -e '.seq==1 and .id==\"test-app-5\" and .pr==5' '$SF/state/merge-queue/turns' >/dev/null"

echo "--- integration: a turn write failure is logged and does not stop the merge"
reset_state
claim_at ENG-1 review
mkdir -p "$SF/state/merge-queue/turns"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(GH_TRY_FAST=1 DRY_MERGE=1 run_merge ENG-1 5 "Test (#5)")
ok "a turn write failure still reaches DRY_MERGE" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out'"
ok "a turn write failure is logged" "grep -q 'could not record merge queue turn' '$SF/logs/factory.jsonl'"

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
ok "first merge acquired the queue lock before the slow update" "[ -e '$MARK' ] && [ -f '$SF/state/locks/merge-queue/owner.json' ] && jq -r .owner '$SF/state/locks/merge-queue/owner.json' | grep -Eq '^merge-ENG-1-pr5-[0-9]+\$'"
rc2=$(STUB_LOG="$T/calls2" GH_TRY_FAST=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=0 \
  "$SF/bin/merge.sh" ENG-2 6 "Test (#6)" > "$T/out2" 2>&1 </dev/null; echo $?)
ok "second merge cannot acquire the held lock and times out without merging" "[ $rc2 = 2 ] && grep -q 'merge queue wait timeout' '$T/out2' && [ ! -e '$T/calls2.merge' ] && ! grep -q 'pr update-branch' '$T/calls2'"
ok "the merge-queue lock still has exactly one owner while the first merge runs" "jq -r .owner '$SF/state/locks/merge-queue/owner.json' | grep -Eq '^merge-ENG-1-pr5-[0-9]+\$'"
ok "the second waiter left no entry or pr lock behind" "[ ! -e '$SF/state/merge-queue/test-app-6.json' ] && [ ! -d '$SF/state/locks/pr-test-app-6' ]"
: > "$REL"
rc1=0; wait "$p1" || rc1=$?
ok "first merge finishes after the second timed out" "[ $rc1 = 0 ] && grep -q 'DRY_MERGE' '$T/out1' && [ \"\$(grep -c 'pr update-branch' '$T/calls1')\" = 1 ]"
ok "both locks and the queue entry are gone after the first merge exits" "[ ! -d '$SF/state/locks/merge-queue' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ]"

echo "--- integration: ready-first selection still applies with preMergeStatus set, and the gate runs under the queue lock"
reset_state
claim_at ENG-1 review
jq '.awaitingSince="2026-01-01T00:00:05Z"' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/c" && mv "$T/c" "$SF/state/claims/test-app/ENG-1/state.json"
qsetpass '.repositories["Test App"].preMergeStatus="tests macOS"'
live_other_entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean waiting
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(GH_TRY_FAST=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=0 run_merge ENG-1 5 "Test (#5)")
ok "an older ready peer still wins the queue while preMergeStatus is set" "[ $rc = 2 ] && grep -q 'merge queue wait timeout' '$T/out' && ! grep -q '/commits/abc123/status' '$STUB_LOG' && ! grep -q -- '--add-label ci: macos' '$STUB_LOG'"
ok "the passed-over waiter never updates the branch or takes the queue lock" "! grep -q 'pr update-branch' '$STUB_LOG' && [ ! -d '$SF/state/locks/merge-queue' ] && [ -e '$SF/state/merge-queue/test-app-4.json' ]"

reset_state
claim_at ENG-1 review
jq '.awaitingSince="2026-01-01T00:00:05Z"' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/c" && mv "$T/c" "$SF/state/claims/test-app/ENG-1/state.json"
live_other_entry test-app-4 4 "2026-01-01T00:00:00Z" pass behind waiting
rm -f "$T/gate-lock-owner"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
t0=$(date +%s)
rc=$(GH_TRY_FAST=1 DRY_MERGE=1 STUB_MACOS_STATUS=success STUB_MACOS_LOCK_SEEN="$T/gate-lock-owner" run_merge ENG-1 5 "Test (#5)")
elapsed=$(( $(date +%s) - t0 ))
ok "a readier waiter is picked over an older behind peer and passes the gate to DRY_MERGE" "[ $rc = 0 ] && grep -q 'preMergeStatus tests macOS already passed on abc123' '$T/out' && grep -q 'DRY_MERGE' '$T/out' && ! grep -q -- '--add-label ci: macos' '$STUB_LOG'"
ok "the preMergeStatus gate reads the status while this process holds the merge-queue lock" "[ -s '$T/gate-lock-owner' ] && grep -Eq '^merge-ENG-1-pr5-[0-9]+\$' '$T/gate-lock-owner'"
ok "the gated run leaves its own entry and locks gone but keeps the waiting peer entry" "[ ! -e '$SF/state/merge-queue/test-app-5.json' ] && [ ! -d '$SF/state/locks/merge-queue' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ] && [ -e '$SF/state/merge-queue/test-app-4.json' ]"
peer_upd=$(jq -r '.updatedAt // empty' "$SF/state/merge-queue/test-app-4.json" 2>/dev/null)
peer_epoch=$(_mq_iso_epoch "$peer_upd" 2>/dev/null || echo 0)
peer_age=$(( $(date +%s) - ${peer_epoch:-0} ))
ok "the gated run did not wait for the peer entry to go stale" "[ $elapsed -lt 60 ] && [ -n '$peer_upd' ] && [ $peer_age -ge 0 ] && [ $peer_age -lt 300 ]"
cp "$T/policy.base" "$POLFILE"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
