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
if [ -n "${STUB_GH_HOOK:-}" ] && [ -x "$STUB_GH_HOOK" ]; then "$STUB_GH_HOOK" "$*" || true; fi
if [ -n "${STUB_GH_FAIL_FILE:-}" ] && [ -e "$STUB_GH_FAIL_FILE" ]; then exit 1; fi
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
    if [ ! -f "$HOME/.orca/software-factory/state/locks/merge-queue-test-app/owner.json" ]; then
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
    if [ -n "${STUB_MACOS_LOCK_SEEN:-}" ] && [ -f "$HOME/.orca/software-factory/state/locks/merge-queue-test-app/owner.json" ]; then
      jq -r .owner "$HOME/.orca/software-factory/state/locks/merge-queue-test-app/owner.json" > "$STUB_MACOS_LOCK_SEEN"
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
if [ -n "${STUB_SLEEP_HOOK:-}" ] && [ -x "$STUB_SLEEP_HOOK" ]; then "$STUB_SLEEP_HOOK" || true; fi
exit 0
EOS
mkdir -p "$T/fakebin"
cat > "$T/fakebin/date" <<'EOS'
#!/bin/bash
if [ -n "${FAKE_CLOCK_FILE:-}" ] && [ -f "$FAKE_CLOCK_FILE" ]; then
  if [ "$1" = "-u" ] && [ "$2" = "+%s" ]; then
    cat "$FAKE_CLOCK_FILE"; exit 0
  fi
  if [ "$1" = "-u" ] && [ "$2" = "+%FT%TZ" ]; then
    n=$(cat "$FAKE_CLOCK_FILE")
    /bin/date -u -r "$n" +%FT%TZ 2>/dev/null || /bin/date -u -d "@$n" +%FT%TZ
    exit 0
  fi
fi
exec /bin/date "$@"
EOS
chmod +x "$T/stub/"* "$T/fakebin/"*; export STUB_LOG="$T/calls" STUB_HEAD_FILE="$T/head" STUB_LABEL_REMOVED="$T/labels-removed" STUB_LABEL_ADDED="$T/labels-added" STUB_HEAD_COUNTER="$T/head-count" STUB_CHECKS_COUNTER="$T/checks-count"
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
wake_iso() { date -u -r "$1" +%FT%TZ 2>/dev/null || date -u -d "@$1" +%FT%TZ; }
entry() { # id pr ready testState mergeState seqAtWait [status] [updatedAt]
  local id=$1 pr=$2 ready=$3 test=$4 merge=$5 seqat=$6 status=${7:-waiting} updated=${8:-$(nowiso)}
  mkdir -p "$QDIR"
  jq -nc --arg id "$id" --argjson pr "$pr" --arg ready "$ready" --arg test "$test" --arg merge "$merge" \
    --argjson seqat "$seqat" --arg status "$status" --arg updated "$updated" '
    {id:$id, status:$status, pr:$pr, readySince:$ready, testState:$test, mergeState:$merge,
     seqAtWait:$seqat, updatedAt:$updated}' > "$QDIR/$id.json"
}
entry_repo() { # id pr ready testState mergeState seqAtWait repo [status] [updatedAt]
  local id=$1 pr=$2 ready=$3 test=$4 merge=$5 seqat=$6 repo=$7 status=${8:-waiting} updated=${9:-$(nowiso)}
  mkdir -p "$QDIR"
  jq -nc --arg id "$id" --argjson pr "$pr" --arg ready "$ready" --arg test "$test" --arg merge "$merge" \
    --argjson seqat "$seqat" --arg repo "$repo" --arg status "$status" --arg updated "$updated" '
    {id:$id, status:$status, repo:$repo, pr:$pr, readySince:$ready, testState:$test, mergeState:$merge,
     seqAtWait:$seqat, updatedAt:$updated}' > "$QDIR/$id.json"
}
turn() { # seq id pr readySince [repo]
  local seq=$1 id=$2 pr=$3 ready=$4 repo=${5-${REPO_GH:-}}
  mkdir -p "$QDIR"
  jq -nc --argjson seq "$seq" --arg id "$id" --argjson pr "$pr" --arg ready "$ready" --arg repo "$repo" \
    '{seq:$seq,id:$id,pr:$pr,readySince:$ready,repo:$repo}' >> "$QDIR/turns"
}
qreset() { rm -rf "$QDIR"; mkdir -p "$QDIR"; local v; for v in $(compgen -v _MQ_MEM_ 2>/dev/null); do unset "$v"; done; unset _MQ_MAX_PASS_OVERS_LOGGED MQ_MAX_PASS_OVERS _MQ_GRACE_UNTIL FACTORY_MERGE_QUEUE_WAKE_GRACE_SECONDS FACTORY_MERGE_QUEUE_MAX_WAKE_WINDOWS; }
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
entry_repo test-app-2 2 "2026-01-01T00:00:05Z" pass behind 0 acme/test-app
entry_repo other-1 1 "2026-01-01T00:00:00Z" pass clean 0 acme/other
ok "unit: mq_next under repository A returns A's entry" "[ \"\$(REPO_GH=acme/test-app mq_next)\" = test-app-2 ]"
ok "unit: mq_live_others for repository A ignores B's entry" "[ \"\$(REPO_GH=acme/test-app mq_live_others ENG-9 9)\" = test-app-2 ]"
ok "unit: mq_next under repository B returns B's entry" "[ \"\$(REPO_GH=acme/other mq_next)\" = other-1 ]"
ok "unit: mq_live_others for repository B ignores A's entry" "[ \"\$(REPO_GH=acme/other mq_live_others OPS-9 9)\" = other-1 ]"

qreset
entry_repo test-app-2 2 "2026-01-01T00:00:05Z" pass clean 0 acme/test-app
entry norepo-3 3 "2026-01-01T00:00:01Z" pass clean 0
ok "unit: an entry with no repo is a peer of repository A" "REPO_GH=acme/test-app mq_live_others ENG-9 9 | grep -qx norepo-3"
ok "unit: an entry with no repo is a peer of repository B" "REPO_GH=acme/other mq_live_others ENG-9 9 | grep -qx norepo-3"

qreset
entry_repo test-app-7 7 "2026-01-01T00:00:00Z" fail clean 0 acme/test-app
jq -nc '{seq:1,id:"other-8",pr:8,readySince:"2026-01-01T00:00:01Z",repo:"acme/other"}' >> "$QDIR/turns"
jq -nc '{seq:2,id:"test-app-9",pr:9,readySince:"2026-01-01T00:00:02Z",repo:"acme/test-app"}' >> "$QDIR/turns"
jq -nc '{seq:3,id:"old-10",pr:10,readySince:"2026-01-01T00:00:03Z"}' >> "$QDIR/turns"
ok "unit: mq_pass_overs ignores another repository's turn and a turn with no repo, and counts its own" "[ \"\$(REPO_GH=acme/test-app mq_pass_overs test-app-7)\" = 1 ]"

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
entry test-app-5 5 "2026-01-01T00:00:00Z" pass clean 0 waiting
_mq_mem_set test-app-5 LASTROUND $(( $(date -u +%s) - 200 ))
rc=0; mq_wake_check test-app-5 5 || rc=$?
ok "unit: a gap past the threshold since the last waiting round records a wake and arms the grace window" "[ $rc = 0 ] && [ -s '$QDIR/wake' ] && mq_in_grace"

qreset
entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean 0 waiting "2020-01-01T00:00:00Z"
entry test-app-5 5 "2026-01-01T00:00:00Z" pass clean 0 waiting
_mq_mem_set test-app-5 LASTROUND $(( $(date -u +%s) - 200 ))
mq_wake_check test-app-5 5
mq_prune
ok "unit: gap detection reads process memory, so a fresh entry still wakes and keeps a stale peer during grace" "[ -s '$QDIR/wake' ] && mq_in_grace && [ -e '$QDIR/test-app-4.json' ]"

qreset
entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean 0 waiting "2020-01-01T00:00:00Z"
entry test-app-5 5 "2026-01-01T00:00:00Z" pass clean 0 waiting
_mq_mem_set test-app-5 LASTROUND "$(date -u +%s)"
rc=0; mq_wake_check test-app-5 5 || rc=$?
mq_prune
ok "unit: a recent last waiting round makes mq_wake_check return 1, writes no marker and prunes a stale peer as before" "[ $rc = 1 ] && [ ! -e '$QDIR/wake' ] && [ ! -e '$QDIR/test-app-4.json' ]"

qreset
entry test-app-5 5 "2026-01-01T00:00:00Z" pass clean 0 waiting
now=$(date -u +%s)
_mq_mem_set test-app-5 LASTROUND $(( now - 20 ))
rc=0; mq_wake_check test-app-5 5 || rc=$?
last=$(_mq_mem_get test-app-5 LASTROUND)
ok "unit: a check with no gap stores the new last-seen time" "[ $rc = 1 ] && [ -n '$last' ] && [ '$last' -ge '$now' ]"

qreset
entry test-app-5 5 "2026-01-01T00:00:00Z" pass clean 0 waiting "2020-01-01T00:00:00Z"
_mq_mem_set test-app-5 LASTROUND "$(date -u +%s)"
rc=0; mq_wake_check test-app-5 5 || rc=$?
ok "unit: an old own entry never counts as a gap by itself when process memory has no gap" "[ $rc = 1 ] && [ ! -e '$QDIR/wake' ] && ! mq_in_grace"

qreset
entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean 0 waiting "2020-01-01T00:00:00Z"
_mq_mem_set test-app-5 LASTROUND "$(date -u +%s)"
rc=0; mq_wake_check test-app-5 5 || rc=$?
mq_prune
ok "unit: a missing own entry with a recent last round is not a gap and the normal path still prunes stale peers" "[ $rc = 1 ] && [ ! -e '$QDIR/wake' ] && ! mq_in_grace && [ ! -e '$QDIR/test-app-4.json' ]"

qreset
entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean 0 waiting "2020-01-01T00:00:00Z"
entry test-app-5 5 "2026-01-01T00:00:00Z" pass clean 0 waiting
now=$(date -u +%s)
_mq_mem_set test-app-5 LASTROUND $(( now - 140 ))
rc=0; mq_wake_check test-app-5 5 || rc=$?
mq_prune
ok "unit: a gap just below the threshold (140 of 150 seconds) is not a wake and keeps the normal prune" "[ $rc = 1 ] && [ ! -e '$QDIR/wake' ] && [ ! -e '$QDIR/test-app-4.json' ]"

qreset
entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean 0 waiting "2020-01-01T00:00:00Z"
entry test-app-5 5 "2026-01-01T00:00:00Z" pass clean 0 waiting
now=$(date -u +%s)
_mq_mem_set test-app-5 LASTROUND $(( now - 160 ))
rc=0; mq_wake_check test-app-5 5 || rc=$?
mq_prune
ok "unit: a gap just above the threshold (160 of 150 seconds) records a wake and holds the prune" "[ $rc = 0 ] && [ -s '$QDIR/wake' ] && mq_in_grace && [ -e '$QDIR/test-app-4.json' ]"

ok "unit: the default gap threshold is half of the 5 minute stale limit" "[ \"\$(_mq_gap_seconds)\" = 150 ]"
FACTORY_MERGE_QUEUE_ENTRY_STALE_MINUTES=4
ok "unit: the gap threshold follows the configured stale limit" "[ \"\$(_mq_gap_seconds)\" = 120 ]"
unset FACTORY_MERGE_QUEUE_ENTRY_STALE_MINUTES

qreset
now=$(date -u +%s)
entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean 0 waiting "$(wake_iso $(( now - 305 )))"
entry test-app-5 5 "2026-01-01T00:00:00Z" pass clean 0 waiting "$(wake_iso $(( now - 100 )))"
_mq_mem_set test-app-5 LASTROUND $(( now - 160 ))
rc=0; mq_wake_check test-app-5 5 || rc=$?
mq_prune
ok "unit: a peer just past the stale limit is kept when the first waiter wakes past the gap threshold" "[ $rc = 0 ] && mq_in_grace && [ -e '$QDIR/test-app-4.json' ]"

qreset
entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean 0 waiting "2020-01-01T00:00:00Z"
entry test-app-5 5 "2026-01-01T00:00:00Z" pass clean 0 waiting
now=$(date -u +%s)
_mq_mem_set test-app-5 LASTROUND $(( now - 200 ))
mq_wake_check test-app-5 5
marker=$(cat "$QDIR/wake")
rc=0; mq_wake_check test-app-5 5 || rc=$?
ok "unit: a gap arms the grace once; the next round within the window returns 1 and keeps the marker" "[ $rc = 1 ] && [ \"\$(cat '$QDIR/wake')\" = '$marker' ]"
printf '%s\n' "$(wake_iso $(( now - 120 )))" > "$QDIR/wake"
_MQ_GRACE_UNTIL=$(( now - 1 ))
rc=0; mq_wake_check test-app-5 5 || rc=$?
mq_prune
ok "unit: after the grace window ends with no new gap, a failed or missing entry does not re-arm it and stale peers are pruned" "[ $rc = 1 ] && ! mq_in_grace && [ ! -e '$QDIR/test-app-4.json' ]"

qreset
mq_register ENG-5 5 "2026-01-01T00:00:00Z"
ok "unit: mq_register remembers the last waiting round time in process memory" "[[ \"\$(_mq_mem_get test-app-5 LASTROUND)\" =~ ^[0-9]+\$ ]]"
ok "unit: mq_register seeds the wake window count to 0" "[ \"\$(_mq_mem_get test-app-5 WINDOWS)\" = 0 ]"
rc=0; mq_wake_check ENG-5 5 || rc=$?
ok "unit: the first round after registration has no gap" "[ $rc = 1 ] && [ ! -e '$QDIR/wake' ] && ! mq_in_grace"

qreset
printf '%s\n' "$(wake_iso $(( $(date -u +%s) - 120 )))" > "$QDIR/wake"
entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean 0 waiting "2020-01-01T00:00:00Z"
entry test-app-5 5 "2026-01-01T00:00:00Z" pass clean 0 waiting "2020-01-01T00:00:00Z"
ok "unit: a wake marker older than the grace window ends the grace" "! mq_in_grace"
mq_prune
ok "unit: once the wake grace window ends mq_prune removes stale entries again" "[ ! -e '$QDIR/test-app-4.json' ] && [ ! -e '$QDIR/test-app-5.json' ]"

qreset
ok "unit: a missing wake marker counts as no grace" "! mq_in_grace"
printf 'not a timestamp\n' > "$QDIR/wake"
ok "unit: a damaged wake marker counts as no grace" "! mq_in_grace"
: > "$QDIR/wake"
ok "unit: an empty wake marker counts as no grace" "! mq_in_grace"
printf '%s\n' "$(wake_iso $(( $(date -u +%s) + 600 )))" > "$QDIR/wake"
ok "unit: a future-dated wake marker counts as no grace" "! mq_in_grace"

qreset
FACTORY_MERGE_QUEUE_WAKE_GRACE_SECONDS=3
ok "unit: FACTORY_MERGE_QUEUE_WAKE_GRACE_SECONDS is honoured when set to a small value" "[ \"\$(_mq_wake_grace_seconds)\" = 3 ]"
printf '%s\n' "$(nowiso)" > "$QDIR/wake"
ok "unit: a marker inside a small wake grace window is honoured" "mq_in_grace"
printf '%s\n' "$(wake_iso $(( $(date -u +%s) - 10 )))" > "$QDIR/wake"
ok "unit: a marker older than a small wake grace window has expired" "! mq_in_grace"
FACTORY_MERGE_QUEUE_WAKE_GRACE_SECONDS=bad
ok "unit: a non-numeric wake grace value falls back to 60" "[ \"\$(_mq_wake_grace_seconds)\" = 60 ]"
FACTORY_MERGE_QUEUE_WAKE_GRACE_SECONDS=0
ok "unit: a zero wake grace value falls back to 60" "[ \"\$(_mq_wake_grace_seconds)\" = 60 ]"
# shellcheck disable=SC2034
FACTORY_MERGE_QUEUE_WAKE_GRACE_SECONDS=-5
ok "unit: a negative wake grace value falls back to 60" "[ \"\$(_mq_wake_grace_seconds)\" = 60 ]"
unset FACTORY_MERGE_QUEUE_WAKE_GRACE_SECONDS

ok "unit: mq_gap_seconds prints the same value as _mq_gap_seconds" "[ \"\$(mq_gap_seconds)\" = \"\$(_mq_gap_seconds)\" ] && [ \"\$(mq_gap_seconds)\" = 150 ]"
FACTORY_MERGE_QUEUE_ENTRY_STALE_MINUTES=4
ok "unit: mq_gap_seconds follows a custom stale limit and matches _mq_gap_seconds" "[ \"\$(mq_gap_seconds)\" = \"\$(_mq_gap_seconds)\" ] && [ \"\$(mq_gap_seconds)\" = 120 ]"
unset FACTORY_MERGE_QUEUE_ENTRY_STALE_MINUTES

# shellcheck disable=SC2034
FACTORY_MERGE_QUEUE_MAX_WAKE_WINDOWS=1
ok "unit: FACTORY_MERGE_QUEUE_MAX_WAKE_WINDOWS is honoured when set to a small value" "[ \"\$(mq_max_wake_windows)\" = 1 ]"
FACTORY_MERGE_QUEUE_MAX_WAKE_WINDOWS=0
ok "unit: a zero max wake windows value falls back to 3" "[ \"\$(mq_max_wake_windows)\" = 3 ]"
FACTORY_MERGE_QUEUE_MAX_WAKE_WINDOWS=-2
ok "unit: a negative max wake windows value falls back to 3" "[ \"\$(mq_max_wake_windows)\" = 3 ]"
FACTORY_MERGE_QUEUE_MAX_WAKE_WINDOWS=bad
ok "unit: a non-numeric max wake windows value falls back to 3" "[ \"\$(mq_max_wake_windows)\" = 3 ]"
unset FACTORY_MERGE_QUEUE_MAX_WAKE_WINDOWS

qreset
entry test-app-5 5 "2026-01-01T00:00:00Z" pass clean 0 waiting
now=$(date -u +%s)
# Three gaps in a row each arm a window while the count is below the default maximum of 3.
_mq_mem_set test-app-5 LASTROUND $(( now - 200 )); r1=0; mq_wake_check test-app-5 5 || r1=$?
_mq_mem_set test-app-5 LASTROUND $(( now - 200 )); r2=0; mq_wake_check test-app-5 5 || r2=$?
_mq_mem_set test-app-5 LASTROUND $(( now - 200 )); r3=0; mq_wake_check test-app-5 5 || r3=$?
ok "unit: three gaps in a row each arm a wake window" "[ $r1 = 0 ] && [ $r2 = 0 ] && [ $r3 = 0 ] && [ \"\$(_mq_mem_get test-app-5 WINDOWS)\" = 3 ]"
_mq_mem_set test-app-5 LASTROUND $(( now - 20 )); r_quiet=0; mq_wake_check test-app-5 5 || r_quiet=$?
ok "unit: a gap free check inside the active grace window keeps the window count" "[ $r_quiet = 1 ] && [ \"\$(_mq_mem_get test-app-5 WINDOWS)\" = 3 ]"
printf '%s\n' "$(wake_iso $(( now - 120 )))" > "$QDIR/wake"
_MQ_GRACE_UNTIL=$(( now - 1 ))
marker=$(cat "$QDIR/wake")
_mq_mem_set test-app-5 LASTROUND $(( now - 200 )); r4=0; mq_wake_check test-app-5 5 || r4=$?
ok "unit: a fourth consecutive gap arms nothing, writes no new marker and leaves mq_in_grace false" "[ $r4 = 1 ] && [ \"\$(cat '$QDIR/wake')\" = '$marker' ] && ! mq_in_grace"

qreset
# shellcheck disable=SC2034
FACTORY_MERGE_QUEUE_MAX_WAKE_WINDOWS=1
entry test-app-5 5 "2026-01-01T00:00:00Z" pass clean 0 waiting
now=$(date -u +%s)
_mq_mem_set test-app-5 LASTROUND $(( now - 200 )); r1=0; mq_wake_check test-app-5 5 || r1=$?
_MQ_GRACE_UNTIL=$(( now - 1 ))
printf '%s\n' "$(wake_iso $(( now - 120 )))" > "$QDIR/wake"
_mq_mem_set test-app-5 LASTROUND $(( now - 200 )); r2=0; mq_wake_check test-app-5 5 || r2=$?
ok "unit: with a maximum of 1 wake window a second consecutive gap arms nothing" "[ $r1 = 0 ] && [ $r2 = 1 ] && [ \"\$(_mq_mem_get test-app-5 WINDOWS)\" = 1 ] && ! mq_in_grace"
unset FACTORY_MERGE_QUEUE_MAX_WAKE_WINDOWS

qreset
entry test-app-5 5 "2026-01-01T00:00:00Z" pass clean 0 waiting
now=$(date -u +%s)
_mq_mem_set test-app-5 LASTROUND $(( now - 200 )); r1=0; mq_wake_check test-app-5 5 || r1=$?
_mq_mem_set test-app-5 LASTROUND $(( now - 200 )); r2=0; mq_wake_check test-app-5 5 || r2=$?
_mq_mem_set test-app-5 LASTROUND $(( now - 200 )); r3=0; mq_wake_check test-app-5 5 || r3=$?
# Once the last grace window has ended, a gap free round resets the count so a later real gap gets its window again.
_MQ_GRACE_UNTIL=$(( now - 1 ))
printf '%s\n' "$(wake_iso $(( now - 120 )))" > "$QDIR/wake"
_mq_mem_set test-app-5 LASTROUND $(( now - 20 )); r4=0; mq_wake_check test-app-5 5 || r4=$?
ok "unit: a gap free round after the window ended resets the wake window count to 0" "[ $r4 = 1 ] && [ \"\$(_mq_mem_get test-app-5 WINDOWS)\" = 0 ]"
now2=$(date -u +%s)
_mq_mem_set test-app-5 LASTROUND $(( now2 - 200 )); r5=0; mq_wake_check test-app-5 5 || r5=$?
ok "unit: a real gap after a gap free round arms a window again" "[ $r5 = 0 ] && [ \"\$(_mq_mem_get test-app-5 WINDOWS)\" = 1 ] && [ -s '$QDIR/wake' ] && mq_in_grace"

qreset
# shellcheck disable=SC2034
FACTORY_MERGE_QUEUE_MAX_WAKE_WINDOWS=1
entry test-app-5 5 "2026-01-01T00:00:00Z" pass clean 0 waiting
now=$(date -u +%s)
_mq_mem_set test-app-5 WINDOWS 1
_mq_mem_set test-app-5 LASTROUND $(( now - 200 )); r1=0; mq_wake_check test-app-5 5 0 || r1=$?
r2=0; mq_wake_check test-app-5 5 1 || r2=$?
ok "unit: a capped gap consumed by a RESET 0 check is not cleared by the same round's final RESET 1 check" "[ $r1 = 1 ] && [ $r2 = 1 ] && [ \"\$(_mq_mem_get test-app-5 WINDOWS)\" = 1 ] && ! mq_in_grace"
r3=0; mq_wake_check test-app-5 5 1 || r3=$?
ok "unit: a later genuinely gap free RESET 1 check clears the reached cap" "[ $r3 = 1 ] && [ \"\$(_mq_mem_get test-app-5 WINDOWS)\" = 0 ]"
_mq_mem_set test-app-5 LASTROUND $(( now - 200 )); r4=0; mq_wake_check test-app-5 5 0 || r4=$?
ok "unit: after that quiet round a real gap arms a new window" "[ $r4 = 0 ] && [ \"\$(_mq_mem_get test-app-5 WINDOWS)\" = 1 ] && mq_in_grace"
unset FACTORY_MERGE_QUEUE_MAX_WAKE_WINDOWS

qreset
( trap - EXIT; exec /bin/sleep 30 ) &
live_pid=$!
entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean 0 waiting "2020-01-01T00:00:00Z"
jq --argjson pid "$live_pid" '.pid=$pid' "$QDIR/test-app-4.json" > "$T/e" && mv "$T/e" "$QDIR/test-app-4.json"
mq_register ENG-5 5 "2026-01-01T00:00:00Z"
ok "unit: mq_register writes the wake marker and starts in grace when a stale entry belongs to a live process" "[ -s '$QDIR/wake' ] && mq_in_grace && [ -e '$QDIR/test-app-4.json' ] && [ -e '$QDIR/test-app-5.json' ]"
kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null || true

qreset
( trap - EXIT; exec /bin/sleep 30 ) &
dead_pid=$!
kill "$dead_pid" 2>/dev/null; wait "$dead_pid" 2>/dev/null || true
entry test-app-9 9 "2026-01-01T00:00:00Z" pass clean 0 waiting "2020-01-01T00:00:00Z"
jq --argjson pid "$dead_pid" '.pid=$pid' "$QDIR/test-app-9.json" > "$T/e" && mv "$T/e" "$QDIR/test-app-9.json"
mq_register ENG-5 5 "2026-01-01T00:00:00Z"
ok "unit: mq_register prunes a stale entry whose process is gone and starts no wake" "[ ! -e '$QDIR/test-app-9.json' ] && [ ! -e '$QDIR/wake' ] && ! mq_in_grace && [ -e '$QDIR/test-app-5.json' ]"

qreset
( trap - EXIT; exec /bin/sleep 30 ) &
live_pid=$!
entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean 0 waiting
jq --argjson pid "$live_pid" '.pid=$pid' "$QDIR/test-app-4.json" > "$T/e" && mv "$T/e" "$QDIR/test-app-4.json"
mq_register ENG-5 5 "2026-01-01T00:00:00Z"
ok "unit: a fresh live peer does not start a wake at registration" "[ ! -e '$QDIR/wake' ] && ! mq_in_grace && [ -e '$QDIR/test-app-4.json' ]"
kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null || true

qreset
( trap - EXIT; exec /bin/sleep 30 ) &
live_pid=$!
entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean 0 merging "2020-01-01T00:00:00Z"
jq --argjson pid "$live_pid" '.pid=$pid' "$QDIR/test-app-4.json" > "$T/e" && mv "$T/e" "$QDIR/test-app-4.json"
mq_register ENG-5 5 "2026-01-01T00:00:00Z"
ok "unit: a stale merging entry beside a live pid writes no marker and starts no grace" "[ ! -e '$QDIR/wake' ] && ! mq_in_grace && [ -e '$QDIR/test-app-5.json' ] && [ ! -e '$QDIR/test-app-4.json' ]"
kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null || true

qreset
entry test-app-8 8 "2026-01-01T00:00:00Z" pass clean 0 merging
entry test-app-9 9 "2026-01-01T00:00:10Z" pass behind 0 waiting
ok "unit: a merging entry is not a waiting candidate" "[ \"\$(mq_next)\" = test-app-9 ]"

qreset
mq_record_turn test-app-5 5 "2026-01-01T00:00:00Z"
mq_record_turn test-app-6 6 "2026-01-01T00:00:01Z"
ok "unit: mq_record_turn appends turns with increasing seq" "[ \"\$(mq_seq)\" = 2 ] && [ \"\$(wc -l < '$QDIR/turns' | tr -d ' ')\" = 2 ]"
ok "unit: mq_record_turn writes seq, id, pr, readySince and repo" "tail -n 1 '$QDIR/turns' | jq -e '.seq==2 and .id==\"test-app-6\" and .pr==6 and .readySince==\"2026-01-01T00:00:01Z\" and .repo==\"acme/test-app\"' >/dev/null"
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
printf '{"owner":"cleanup-orphan-12345","since":"2026-01-01T00:00:00Z"}\n' > "$lockdir/owner.json"
out=$(mq_lock_holder); rc=$?
ok "unit: mq_lock_holder says nobody for the cleanup owner" "[ $rc = 1 ] && [ -z \"\$out\" ]"
rm -rf "$SF/state/locks/merge-queue-test-app"
mkdir -p "$SF/state/locks/merge-queue-test-app"
printf '{"owner":"cleanup-orphan-12345","since":"2026-01-01T00:00:00Z"}\n' > "$SF/state/locks/merge-queue-test-app/owner.json"
out=$(mq_lock_holder test-app); rc=$?
ok "unit: mq_lock_holder with a repository slug says nobody for the cleanup owner" "[ $rc = 1 ] && [ -z \"\$out\" ]"
rm -rf "$SF/state/locks/merge-queue-test-app"
lreset
mkdir -p "$lockdir"
printf '{"owner":"early-batch-12345","since":"2026-01-01T00:00:00Z"}\n' > "$lockdir/owner.json"
out=$(mq_lock_holder); rc=$?
ok "unit: mq_lock_holder says nobody for the early-batch owner" "[ $rc = 1 ] && [ -z \"\$out\" ]"
for badowner in cleanup-orphan- cleanup-orphan-abc early-batch- early-batch-abc; do
  lreset
  mkdir -p "$lockdir"
  printf '{"owner":"%s","since":"2026-01-01T00:00:00Z"}\n' "$badowner" > "$lockdir/owner.json"
  out=$(mq_lock_holder); rc=$?
  ok "unit: mq_lock_holder cannot tell for cleanup owner near miss $badowner" "[ $rc = 2 ] && [ -z \"\$out\" ]"
done
lreset
mkdir -p "$lockdir"
printf '{"owner":"merge-DEV-643-pr141-81855","since":"2026-01-01T00:00:00Z"}\n' > "$lockdir/owner.json"
out=$(mq_lock_holder); rc=$?
ok "unit: mq_lock_holder parses issue, pr and pid from the owner" "[ $rc = 0 ] && [ \"\$out\" = '{\"issue\":\"DEV-643\",\"pr\":141,\"pid\":81855}' ]"
lreset
rm -rf "$SF/state/locks/merge-queue-test-app"
mkdir -p "$SF/state/locks/merge-queue-test-app"
printf '{"owner":"merge-DEV-644-pr142-81856","since":"2026-01-01T00:00:00Z"}\n' > "$SF/state/locks/merge-queue-test-app/owner.json"
out=$(mq_lock_holder test-app); rc=$?
ok "unit: mq_lock_holder with a repository slug reads the per-repository lock" "[ $rc = 0 ] && [ \"\$out\" = '{\"issue\":\"DEV-644\",\"pr\":142,\"pid\":81856}' ]"
mkdir -p "$lockdir"
printf '{"owner":"merge-DEV-643-pr141-81855","since":"2026-01-01T00:00:00Z"}\n' > "$lockdir/owner.json"
out=$(mq_lock_holder test-app); rc=$?
ok "unit: mq_lock_holder with a repository slug prefers the per-repository lock over the legacy one" "[ $rc = 0 ] && [ \"\$out\" = '{\"issue\":\"DEV-644\",\"pr\":142,\"pid\":81856}' ]"
rm -rf "$SF/state/locks/merge-queue-test-app"
out=$(mq_lock_holder test-app); rc=$?
ok "unit: mq_lock_holder with a repository slug falls back to the legacy lock when the per-repository directory is absent" "[ $rc = 0 ] && [ \"\$out\" = '{\"issue\":\"DEV-643\",\"pr\":141,\"pid\":81855}' ]"
lreset
out=$(mq_lock_holder test-app); rc=$?
ok "unit: mq_lock_holder with a repository slug says nobody for a missing lock" "[ $rc = 1 ] && [ -z \"\$out\" ]"
rm -rf "$SF/state/locks/merge-queue-test-app"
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
alive_entry test-app-46 ENG-46 46 "$live_pid"
printf '%s\n' "$(jq -nc --arg p "$live_pid" '{($p): "/bin/bash /factory/bin/merge-batch.sh"}')" > "$STUB_PS_FILE"
alive_call test-app-46
rc=$?
ok "unit: mq_entry_alive is true for a live pid running merge-batch.sh under the entry's pid" "[ $rc = 0 ]"
printf '%s\n' "$(jq -nc --arg p "$live_pid" '{($p): "/bin/bash /factory/bin/merge-batch.sh.old"}')" > "$STUB_PS_FILE"
alive_call test-app-46
rc=$?
ok "unit: mq_entry_alive is false for a reused pid whose command line only contains a similar name" "[ $rc = 1 ]"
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
qreset
entry test-app-5 5 "2026-01-01T00:00:00Z" pass clean 0 waiting "2020-01-01T00:00:00Z"
before=$(date -u +%s)
( _mq_facts() { cp "$QDIR/test-app-5.json" "$T/mid-refresh.json"; _MQ_TEST_STATE=unknown; _MQ_MERGE_STATE=unknown; _MQ_HEAD=""; }; mq_refresh ENG-5 5 )
mid=$(jq -r '.updatedAt // empty' "$T/mid-refresh.json" 2>/dev/null)
mid_epoch=$(_mq_iso_epoch "$mid" 2>/dev/null || echo 0)
final=$(jq -r '.updatedAt // empty' "$QDIR/test-app-5.json" 2>/dev/null)
ok "unit: mq_refresh advances the entry's updatedAt before the forge reads" "[ -n '$mid' ] && [ \"$mid\" != 2020-01-01T00:00:00Z ] && [ \"$mid_epoch\" -ge '$before' ] && [ -n '$final' ]"
qreset
( _mq_facts() { if [ -e "$QDIR/test-app-6.json" ]; then printf 'present\n' > "$T/mid-missing"; else printf 'absent\n' > "$T/mid-missing"; fi; _MQ_TEST_STATE=unknown; _MQ_MERGE_STATE=unknown; _MQ_HEAD=""; }; mq_refresh ENG-6 6 )
ok "unit: mq_refresh does not create a missing entry before the forge reads" "[ \"\$(cat '$T/mid-missing' 2>/dev/null)\" = absent ] && [ -e '$QDIR/test-app-6.json' ]"

echo "--- unit: a sleep inside a refresh with the network still failing after waking keeps the entry fresh (F1)"
qreset
# shellcheck disable=SC2034
FACTORY_MERGE_QUEUE_ENTRY_STALE_MINUTES=1
entry test-app-5 5 "2026-01-01T00:00:00Z" pass clean 0 waiting "$(nowiso)"
f1_before=$(date -u +%s)
printf '%s\n' "$f1_before" > "$T/f1-clock"
rm -f "$T/f1-fail" "$T/f1-read2" "$T/f1-read3"
cat > "$T/f1-hook" <<EOS
#!/bin/bash
case "\$*" in
  *"mergeStateStatus,mergeable,baseRefName,headRefOid"*)
    if [ ! -e "$T/f1-fail" ]; then
      now=\$(cat "$T/f1-clock")
      printf '%s\n' "\$((now + 50))" > "$T/f1-clock"
      : > "$T/f1-fail"
    fi
    ;;
  *statusCheckRollup*)
    if [ ! -e "$T/f1-read2" ]; then
      cp "$QDIR/test-app-5.json" "$T/f1-read2"
      now=\$(cat "$T/f1-clock")
      printf '%s\n' "\$((now + 10))" > "$T/f1-clock"
    fi
    ;;
  *headRefOid*)
    if [ ! -e "$T/f1-read3" ]; then
      cp "$QDIR/test-app-5.json" "$T/f1-read3"
    fi
    ;;
esac
EOS
chmod +x "$T/f1-hook"
PATH="$T/fakebin:$PATH" FAKE_CLOCK_FILE="$T/f1-clock" STUB_GH_HOOK="$T/f1-hook" STUB_GH_FAIL_FILE="$T/f1-fail" GH_TRY_FAST=1 mq_refresh ENG-5 5
f1_after=$(cat "$T/f1-clock")
f1_read2=$(jq -r '.updatedAt // empty' "$T/f1-read2" 2>/dev/null)
f1_read3=$(jq -r '.updatedAt // empty' "$T/f1-read3" 2>/dev/null)
f1_exp2=$(wake_iso $(( f1_before + 50 )))
f1_exp3=$(wake_iso $(( f1_before + 60 )))
f1_final=$(jq -r '.updatedAt // empty' "$QDIR/test-app-5.json" 2>/dev/null)
f1_final_epoch=$(_mq_iso_epoch "$f1_final" 2>/dev/null || echo 0)
ok "unit: mq_touch heartbeats the entry after the first read before the second read starts" "[ -n '$f1_read2' ] && [ '$f1_read2' = '$f1_exp2' ]"
ok "unit: mq_touch heartbeats the entry again after the second read before the third read starts" "[ -n '$f1_read3' ] && [ '$f1_read3' = '$f1_exp3' ]"
ok "unit: a sleep inside the first read, with every remaining read then failing, still ends mq_refresh with a fresh final write, not the time from before the sleep" "[ \"$f1_final_epoch\" = \"$f1_after\" ] && [ \"$f1_final_epoch\" -ge \$(( f1_before + 50 )) ]"
printf '%s\n' "$(( f1_after + 15 ))" > "$T/f1-clock"
PATH="$T/fakebin:$PATH" FAKE_CLOCK_FILE="$T/f1-clock" mq_prune
ok "unit: the peer's entry is fresh again within the 60 second stale window and is not pruned by another waiter 15 seconds later" "[ -e '$QDIR/test-app-5.json' ]"
unset FACTORY_MERGE_QUEUE_ENTRY_STALE_MINUTES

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
ok "waiting conflict leaves no merge-queue lock, no pr lock and no own entry" "[ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ]"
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
ok "timed-out waiter releases its pr lock and entry but not another owner's merge-queue lock" "[ ! -d '$SF/state/locks/pr-test-app-5' ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ] && [ -d '$SF/state/locks/merge-queue-test-app' ] && grep -q other-owner '$SF/state/locks/merge-queue-test-app/owner.json'"
rm -rf "$SF/state/locks/merge-queue-test-app"

echo "--- integration: a held per-repository merge-queue-test-app lock times out a same-repository waiter"
reset_state
claim_at ENG-1 review
mkdir -p "$SF/state/locks/merge-queue-test-app"
printf '{"owner":"other-owner","since":"%s"}\n' "$(nowiso)" > "$SF/state/locks/merge-queue-test-app/owner.json"
: > "$STUB_LOG"
rc=$(GH_TRY_FAST=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=0 run_merge ENG-1 5 "Test (#5)")
ok "a held merge-queue-test-app lock ends in the existing wait timeout path" "[ $rc = 2 ] && grep -q 'merge queue wait timeout' '$T/out' && ! grep -q 'pr update-branch' '$STUB_LOG'"
rm -rf "$SF/state/locks/merge-queue-test-app"

echo "--- integration: a waiter mq_next does not pick leaves a free merge-queue lock alone"
reset_state
claim_at ENG-1 review
jq '.awaitingSince="2026-01-01T00:00:05Z"' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/c" && mv "$T/c" "$SF/state/claims/test-app/ENG-1/state.json"
live_other_entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean waiting
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(GH_TRY_FAST=1 DRY_MERGE=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=0 run_merge ENG-1 5 "Test (#5)")
ok "a waiter mq_next does not pick times out without taking the free lock" "[ $rc = 2 ] && grep -q 'merge queue wait timeout' '$T/out'"
ok "the unpicked waiter made no update-branch or merge call" "! grep -q 'pr update-branch' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ]"
ok "the free merge-queue lock is still free and the other entry is untouched" "[ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ -e '$SF/state/merge-queue/test-app-4.json' ]"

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
ok "the other owner still holds the merge-queue lock" "jq -e '.owner==\"other-owner\"' '$SF/state/locks/merge-queue-test-app/owner.json' >/dev/null"
rm -rf "$SF/state/locks/merge-queue-test-app"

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
ok "the lone waiter released both locks" "[ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ]"

echo "--- integration: wake after a long gap holds the order for a stale readier waiter"
reset_state
claim_at ENG-1 review
mkdir -p "$SF/state/merge-queue"
printf '%s\n' "$(nowiso)" > "$SF/state/merge-queue/wake"
jq -nc --arg old "2020-01-01T00:00:00Z" '{id:"test-app-4",status:"waiting",pr:4,readySince:$old,testState:"pass",mergeState:"clean",seqAtWait:0,updatedAt:$old,repo:"acme/test-app",project:"Test App",key:"ENG-4"}' > "$SF/state/merge-queue/test-app-4.json"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(GH_TRY_FAST=1 DRY_MERGE=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=0 run_merge ENG-1 5 "Test (#5)")
ok "wake after a gap times out with exit 2 instead of jumping a stale readier waiter" "[ $rc = 2 ] && grep -q 'merge queue wait timeout' '$T/out'"
ok "wake after a gap makes no merge or update-branch call and leaves the free lock alone" "! grep -q 'pr update-branch' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ] && [ ! -d '$SF/state/locks/merge-queue-test-app' ]"
ok "wake after a gap keeps the stale peer entry on disk" "[ -e '$SF/state/merge-queue/test-app-4.json' ]"
ok "wake after a gap leaves no own entry behind" "[ ! -e '$SF/state/merge-queue/test-app-5.json' ]"

echo "--- integration: wake with only dead entries prunes them after the grace window"
reset_state
claim_at ENG-1 review
mkdir -p "$SF/state/merge-queue"
printf '%s\n' "$(wake_iso $(( $(date -u +%s) - 120 )))" > "$SF/state/merge-queue/wake"
jq -nc --arg old "2020-01-01T00:00:00Z" '{id:"test-app-9",status:"waiting",pr:9,readySince:$old,testState:"pass",mergeState:"clean",seqAtWait:0,updatedAt:$old}' > "$SF/state/merge-queue/test-app-9.json"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(GH_TRY_FAST=1 DRY_MERGE=1 run_merge ENG-1 5 "Test (#5)")
ok "an expired wake grace window lets the lone waiter prune the dead entry and reach DRY_MERGE" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out'"
ok "the stale dead entry and the waiter's own entry are both gone after the run" "[ ! -e '$SF/state/merge-queue/test-app-9.json' ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ]"

echo "--- integration: a conflict found during the wake grace window still exits 4"
reset_state
claim_at ENG-1 review
mkdir -p "$SF/state/merge-queue"
printf '%s\n' "$(nowiso)" > "$SF/state/merge-queue/wake"
jq -nc --arg old "2020-01-01T00:00:00Z" '{id:"test-app-4",status:"waiting",pr:4,readySince:$old,testState:"pass",mergeState:"clean",seqAtWait:0,updatedAt:$old}' > "$SF/state/merge-queue/test-app-4.json"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(GH_TRY_FAST=1 STUB_MERGEABLE=conflict run_merge ENG-1 5 "Test (#5)")
ok "a conflict found during the wake grace window exits 4 with the conflict message" "[ $rc = 4 ] && grep -q 'merge conflicts with main' '$T/out'"
ok "a conflict during the wake grace window leaves no lock or own entry and keeps the peer entry" "[ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ] && [ -e '$SF/state/merge-queue/test-app-4.json' ]"

echo "--- integration: a running waiter detects its own gap in mid wait and holds the order"
reset_state
claim_at ENG-1 review
jq '.awaitingSince="2026-01-01T00:00:05Z"' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/c" && mv "$T/c" "$SF/state/claims/test-app/ENG-1/state.json"
live_other_entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean waiting
T0=$(date -u +%s)
printf '%s\n' "$T0" > "$T/fake-clock"
rm -f "$T/hook-f2.count"
cat > "$T/hook-f2" <<EOS
#!/bin/bash
n=\$(cat "$T/hook-f2.count" 2>/dev/null || echo 0)
n=\$((n+1))
printf '%s\n' "\$n" > "$T/hook-f2.count"
if [ "\$n" = 1 ]; then
  printf '%s\n' "$(( T0 + 200 ))" > "$T/fake-clock"
  jq -nc --arg old "2020-01-01T00:00:00Z" '{id:"test-app-4",status:"waiting",pr:4,readySince:"2026-01-01T00:00:00Z",testState:"pass",mergeState:"clean",seqAtWait:0,updatedAt:\$old,repo:"acme/test-app",project:"Test App",key:"ENG-4"}' > "$SF/state/merge-queue/test-app-4.json"
else
  now=\$(cat "$T/fake-clock")
  printf '%s\n' "\$((now + 25))" > "$T/fake-clock"
fi
EOS
chmod +x "$T/hook-f2"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(PATH="$T/fakebin:$PATH" FAKE_CLOCK_FILE="$T/fake-clock" STUB_SLEEP_HOOK="$T/hook-f2" \
  GH_TRY_FAST=1 DRY_MERGE=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=4 \
  "$SF/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/out" 2>&1 </dev/null; echo $?)
ok "a running waiter that detects its own gap mid wait holds the order through the grace window, then reaches DRY_MERGE once the now-dead peer is pruned" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out'"
ok "the mid-wait gap wakes once, logs it, and the peer is pruned only after the window instead of being jumped" "[ \"\$(cat '$T/hook-f2.count' 2>/dev/null || echo 0)\" -ge 4 ] && [ \"\$(grep -c 'merge queue wake after a gap' '$SF/logs/factory.jsonl')\" = 1 ] && [ ! -e '$SF/state/merge-queue/test-app-4.json' ] && [ ! -d '$SF/state/locks/merge-queue-test-app' ]"

echo "--- integration: a 600 second clock jump during the refresh cannot take the free lock ahead of a stale live peer"
reset_state
claim_at ENG-1 review
jq '.awaitingSince="2026-01-01T00:00:05Z"' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/c" && mv "$T/c" "$SF/state/claims/test-app/ENG-1/state.json"
( trap - EXIT; exec /bin/sleep 30 ) &
live_pid=$!
T0=$(date -u +%s)
printf '%s\n' "$T0" > "$T/fake-clock"
live_other_entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean waiting
jq --argjson pid "$live_pid" --arg upd "$(wake_iso $(( T0 - 400 )))" '.pid=$pid | .updatedAt=$upd' \
  "$SF/state/merge-queue/test-app-4.json" > "$T/e" && mv "$T/e" "$SF/state/merge-queue/test-app-4.json"
rm -f "$T/jump-done-1" "$T/tick-count-1"
cat > "$T/hook-jump-1" <<EOS
#!/bin/bash
if [ -e "$T/jump-done-1" ]; then exit 0; fi
: > "$T/jump-done-1"
printf '%s\n' "$(( T0 + 600 ))" > "$T/fake-clock"
EOS
chmod +x "$T/hook-jump-1"
cat > "$T/hook-tick-1" <<EOS
#!/bin/bash
n=\$(cat "$T/tick-count-1" 2>/dev/null || echo 0)
n=\$((n+1))
printf '%s\n' "\$n" > "$T/tick-count-1"
now=\$(cat "$T/fake-clock")
printf '%s\n' "\$((now + 25))" > "$T/fake-clock"
EOS
chmod +x "$T/hook-tick-1"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(PATH="$T/fakebin:$PATH" FAKE_CLOCK_FILE="$T/fake-clock" STUB_GH_HOOK="$T/hook-jump-1" STUB_SLEEP_HOOK="$T/hook-tick-1" \
  GH_TRY_FAST=1 DRY_MERGE=1 FACTORY_MERGE_QUEUE_ENTRY_STALE_MINUTES=15 FACTORY_MERGE_QUEUE_WAIT_MINUTES=10 \
  "$SF/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/out" 2>&1 </dev/null; echo $?)
kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null || true
ok "refresh jump with a stale live peer: it waits several rounds past the gap instead of resolving at once" "[ \"\$(cat '$T/tick-count-1' 2>/dev/null || echo 0)\" -ge 4 ]"
ok "refresh jump with a stale live peer: it holds the order through the window, then reaches DRY_MERGE once the peer is pruned by elapsed time" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out'"
ok "refresh jump with a stale live peer: the wake is logged once and both locks are released after the merge" "[ \"\$(grep -c 'merge queue wake after a gap' '$SF/logs/factory.jsonl')\" = 1 ] && [ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ ! -e '$SF/state/merge-queue/test-app-4.json' ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ]"

echo "--- integration: a 600 second clock jump during the refresh with no peers waits one window then merges"
reset_state
claim_at ENG-1 review
jq '.awaitingSince="2026-01-01T00:00:05Z"' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/c" && mv "$T/c" "$SF/state/claims/test-app/ENG-1/state.json"
"$SF/bin/lock.sh" acquire merge-queue other-owner 90 || exit 2
T0=$(date -u +%s)
printf '%s\n' "$T0" > "$T/fake-clock"
rm -f "$T/jump-done-2" "$T/sleep-count-2"
cat > "$T/hook-jump-2" <<EOS
#!/bin/bash
if [ -e "$T/jump-done-2" ]; then exit 0; fi
: > "$T/jump-done-2"
printf '%s\n' "$(( T0 + 600 ))" > "$T/fake-clock"
rm -rf "$SF/state/locks/merge-queue-test-app"
EOS
cat > "$T/hook-sleep-2" <<EOS
#!/bin/bash
n=\$(cat "$T/sleep-count-2" 2>/dev/null || echo 0)
n=\$((n+1))
printf '%s\n' "\$n" > "$T/sleep-count-2"
now=\$(cat "$T/fake-clock")
printf '%s\n' "\$((now + 25))" > "$T/fake-clock"
EOS
chmod +x "$T/hook-jump-2" "$T/hook-sleep-2"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(PATH="$T/fakebin:$PATH" FAKE_CLOCK_FILE="$T/fake-clock" STUB_GH_HOOK="$T/hook-jump-2" STUB_SLEEP_HOOK="$T/hook-sleep-2" \
  GH_TRY_FAST=1 DRY_MERGE=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=30 \
  "$SF/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/out" 2>&1 </dev/null; echo $?)
sleeps=$(cat "$T/sleep-count-2" 2>/dev/null || echo 0)
ok "refresh jump with no peers: the waiter reaches DRY_MERGE after the grace window" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out'"
ok "refresh jump with no peers: the wake is logged once and the waiter waited more than one round" "[ \"\$(grep -c 'merge queue wake after a gap' '$SF/logs/factory.jsonl')\" = 1 ] && [ \"$sleeps\" -ge 4 ]"
ok "refresh jump with no peers: both locks and the queue entry are gone after the merge" "[ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ]"

echo "--- integration: a 600 second clock jump during the 20 second sleep is still detected"
reset_state
claim_at ENG-1 review
jq '.awaitingSince="2026-01-01T00:00:05Z"' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/c" && mv "$T/c" "$SF/state/claims/test-app/ENG-1/state.json"
live_other_entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean waiting
T0=$(date -u +%s)
printf '%s\n' "$T0" > "$T/fake-clock"
rm -f "$T/sleep-jump-done-3" "$T/sleep-count-3"
cat > "$T/hook-sleep-3" <<EOS
#!/bin/bash
n=\$(cat "$T/sleep-count-3" 2>/dev/null || echo 0)
n=\$((n+1))
printf '%s\n' "\$n" > "$T/sleep-count-3"
if [ ! -e "$T/sleep-jump-done-3" ]; then
  : > "$T/sleep-jump-done-3"
  printf '%s\n' "$(( T0 + 600 ))" > "$T/fake-clock"
  jq -nc --arg old "2020-01-01T00:00:00Z" '{id:"test-app-4",status:"waiting",pr:4,readySince:"2026-01-01T00:00:00Z",testState:"pass",mergeState:"clean",seqAtWait:0,updatedAt:\$old,repo:"acme/test-app",project:"Test App",key:"ENG-4"}' > "$SF/state/merge-queue/test-app-4.json"
else
  now=\$(cat "$T/fake-clock")
  printf '%s\n' "\$((now + 25))" > "$T/fake-clock"
fi
EOS
chmod +x "$T/hook-sleep-3"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(PATH="$T/fakebin:$PATH" FAKE_CLOCK_FILE="$T/fake-clock" STUB_SLEEP_HOOK="$T/hook-sleep-3" \
  GH_TRY_FAST=1 DRY_MERGE=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=10 \
  "$SF/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/out" 2>&1 </dev/null; echo $?)
ok "a 600 second jump during the 20 second sleep holds the order instead of jumping the stale-looking peer at once" "[ \"\$(cat '$T/sleep-count-3' 2>/dev/null || echo 0)\" -ge 4 ]"
ok "a 600 second jump during the sleep reaches DRY_MERGE once the grace window ends and the dead-looking peer is pruned" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out'"
ok "a 600 second jump during the sleep logs one wake and leaves no lock or entry behind" "[ \"\$(grep -c 'merge queue wake after a gap' '$SF/logs/factory.jsonl')\" = 1 ] && [ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ ! -e '$SF/state/merge-queue/test-app-4.json' ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ]"

echo "--- integration: a sleep past the queue wait deadline with the lock held then released, no peers, still reaches DRY_MERGE"
reset_state
claim_at ENG-1 review
"$SF/bin/lock.sh" acquire merge-queue other-owner 90 || exit 2
T0=$(date -u +%s)
printf '%s\n' "$T0" > "$T/fake-clock"
rm -f "$T/sleep-count-n1"
cat > "$T/hook-sleep-n1" <<EOS
#!/bin/bash
n=\$(cat "$T/sleep-count-n1" 2>/dev/null || echo 0)
n=\$((n+1))
printf '%s\n' "\$n" > "$T/sleep-count-n1"
now=\$(cat "$T/fake-clock")
if [ "\$n" = 1 ]; then
  printf '%s\n' "\$((now + 600))" > "$T/fake-clock"
  rm -rf "$SF/state/locks/merge-queue-test-app"
else
  printf '%s\n' "\$((now + 25))" > "$T/fake-clock"
fi
EOS
chmod +x "$T/hook-sleep-n1"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(PATH="$T/fakebin:$PATH" FAKE_CLOCK_FILE="$T/fake-clock" STUB_SLEEP_HOOK="$T/hook-sleep-n1" \
  GH_TRY_FAST=1 DRY_MERGE=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=5 \
  "$SF/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/out" 2>&1 </dev/null; echo $?)
ok "a sleep past the deadline with the lock released and no peers reaches DRY_MERGE instead of timing out" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && ! grep -q 'merge queue wait timeout' '$T/out'"
ok "that run waited several rounds past the gap before the free lock was taken" "[ \"\$(cat '$T/sleep-count-n1' 2>/dev/null || echo 0)\" -ge 4 ] && [ \"\$(grep -c 'merge queue wake after a gap' '$SF/logs/factory.jsonl')\" = 1 ]"
ok "both locks and the queue entry are gone after the merge" "[ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ]"

echo "--- integration: the same sleep past the deadline with an older sleeping peer keeps the order"
reset_state
claim_at ENG-1 review
jq '.awaitingSince="2026-01-01T00:00:05Z"' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/c" && mv "$T/c" "$SF/state/claims/test-app/ENG-1/state.json"
"$SF/bin/lock.sh" acquire merge-queue other-owner 90 || exit 2
( trap - EXIT; exec /bin/sleep 30 ) &
live_pid=$!
live_other_entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean waiting
jq --argjson pid "$live_pid" '.pid=$pid' "$SF/state/merge-queue/test-app-4.json" > "$T/e" && mv "$T/e" "$SF/state/merge-queue/test-app-4.json"
T0=$(date -u +%s)
printf '%s\n' "$T0" > "$T/fake-clock"
rm -f "$T/sleep-count-n2" "$T/lock-at-sleep-n2" "$T/peer-at-sleep-n2"
cat > "$T/hook-sleep-n2" <<EOS
#!/bin/bash
n=\$(cat "$T/sleep-count-n2" 2>/dev/null || echo 0)
n=\$((n+1))
printf '%s\n' "\$n" > "$T/sleep-count-n2"
now=\$(cat "$T/fake-clock")
if [ "\$n" = 1 ]; then
  printf '%s\n' "\$((now + 600))" > "$T/fake-clock"
  rm -rf "$SF/state/locks/merge-queue-test-app"
elif [ "\$n" = 2 ]; then
  if [ -d "$SF/state/locks/merge-queue-test-app" ]; then printf 'present\n' > "$T/lock-at-sleep-n2"; else printf 'absent\n' > "$T/lock-at-sleep-n2"; fi
  if [ -e "$SF/state/merge-queue/test-app-4.json" ]; then printf 'present\n' > "$T/peer-at-sleep-n2"; else printf 'absent\n' > "$T/peer-at-sleep-n2"; fi
  printf '%s\n' "\$((now + 25))" > "$T/fake-clock"
else
  printf '%s\n' "\$((now + 25))" > "$T/fake-clock"
fi
EOS
chmod +x "$T/hook-sleep-n2"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(PATH="$T/fakebin:$PATH" FAKE_CLOCK_FILE="$T/fake-clock" STUB_SLEEP_HOOK="$T/hook-sleep-n2" \
  GH_TRY_FAST=1 DRY_MERGE=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=5 \
  "$SF/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/out" 2>&1 </dev/null; echo $?)
kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null || true
ok "with an older sleeping peer, the free lock is still untaken one round into the grace window" "[ \"\$(cat '$T/lock-at-sleep-n2' 2>/dev/null)\" = absent ] && [ \"\$(cat '$T/peer-at-sleep-n2' 2>/dev/null)\" = present ]"
ok "the order is kept and the run still reaches DRY_MERGE instead of timing out" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && ! grep -q 'merge queue wait timeout' '$T/out'"
ok "the wake is logged once and no lock or entry is left behind" "[ \"\$(grep -c 'merge queue wake after a gap' '$SF/logs/factory.jsonl')\" = 1 ] && [ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ]"

echo "--- integration: a sleep past the deadline while the lock stays held still times out after the extra window"
reset_state
claim_at ENG-1 review
"$SF/bin/lock.sh" acquire merge-queue other-owner 90 || exit 2
T0=$(date -u +%s)
printf '%s\n' "$T0" > "$T/fake-clock"
rm -f "$T/sleep-count-n3"
cat > "$T/hook-sleep-n3" <<EOS
#!/bin/bash
n=\$(cat "$T/sleep-count-n3" 2>/dev/null || echo 0)
n=\$((n+1))
printf '%s\n' "\$n" > "$T/sleep-count-n3"
now=\$(cat "$T/fake-clock")
if [ "\$n" = 1 ]; then
  printf '%s\n' "\$((now + 600))" > "$T/fake-clock"
else
  printf '%s\n' "\$((now + 25))" > "$T/fake-clock"
fi
EOS
chmod +x "$T/hook-sleep-n3"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(PATH="$T/fakebin:$PATH" FAKE_CLOCK_FILE="$T/fake-clock" STUB_SLEEP_HOOK="$T/hook-sleep-n3" \
  GH_TRY_FAST=1 DRY_MERGE=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=5 \
  "$SF/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/out" 2>&1 </dev/null; echo $?)
ok "a sleep past the deadline with the lock still held does not fail in the same round the grace window opens" "[ \"\$(cat '$T/sleep-count-n3' 2>/dev/null || echo 0)\" -ge 5 ]"
ok "the wait still ends with the timeout after the extra window rather than running forever" "[ $rc = 2 ] && grep -q 'merge queue wait timeout' '$T/out'"
ok "the wake is logged once and the other owner's held lock is untouched" "[ \"\$(grep -c 'merge queue wake after a gap' '$SF/logs/factory.jsonl')\" = 1 ] && grep -q other-owner '$SF/state/locks/merge-queue-test-app/owner.json' && ! grep -q 'pr update-branch' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ]"
rm -rf "$SF/state/locks/merge-queue-test-app"

echo "--- integration: with no sleep the queue wait timeout still fires at the same moment as before"
reset_state
claim_at ENG-1 review
"$SF/bin/lock.sh" acquire merge-queue other-owner 90 || exit 2
T0=$(date -u +%s)
printf '%s\n' "$T0" > "$T/fake-clock"
rm -f "$T/sleep-count-n4"
cat > "$T/hook-sleep-n4" <<EOS
#!/bin/bash
n=\$(cat "$T/sleep-count-n4" 2>/dev/null || echo 0)
n=\$((n+1))
printf '%s\n' "\$n" > "$T/sleep-count-n4"
now=\$(cat "$T/fake-clock")
printf '%s\n' "\$((now + 20))" > "$T/fake-clock"
EOS
chmod +x "$T/hook-sleep-n4"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(PATH="$T/fakebin:$PATH" FAKE_CLOCK_FILE="$T/fake-clock" STUB_SLEEP_HOOK="$T/hook-sleep-n4" \
  GH_TRY_FAST=1 DRY_MERGE=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=2 \
  "$SF/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/out" 2>&1 </dev/null; echo $?)
ok "with no gap ever detected the timeout fires at exactly FACTORY_MERGE_QUEUE_WAIT_MINUTES, unmoved" "[ $rc = 2 ] && grep -q 'merge queue wait timeout' '$T/out' && [ \"\$(cat '$T/sleep-count-n4' 2>/dev/null || echo 0)\" = 6 ]"
ok "no wake was logged on the gap-free path" "[ \"\$(grep -c 'merge queue wake after a gap' '$SF/logs/factory.jsonl')\" = 0 ]"
rm -rf "$SF/state/locks/merge-queue-test-app"

echo "--- integration: a marker written by another waiter during the refresh holds the lock until the window ends"
reset_state
claim_at ENG-1 review
jq '.awaitingSince="2026-01-01T00:00:05Z"' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/c" && mv "$T/c" "$SF/state/claims/test-app/ENG-1/state.json"
( trap - EXIT; exec /bin/sleep 30 ) &
live_pid=$!
T0=$(date -u +%s)
printf '%s\n' "$T0" > "$T/fake-clock"
live_other_entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean waiting
jq --argjson pid "$live_pid" --arg upd "$(wake_iso $(( T0 - 250 )))" '.pid=$pid | .updatedAt=$upd' \
  "$SF/state/merge-queue/test-app-4.json" > "$T/e" && mv "$T/e" "$SF/state/merge-queue/test-app-4.json"
marker1=$(wake_iso $(( T0 + 100 )))
rm -f "$T/marker-done-1" "$T/sleep-count-4" "$T/lock-at-sleep-4" "$T/peer-at-sleep-4" "$T/marker-at-sleep-4" "$T/update-at-sleep-4"
cat > "$T/hook-marker-1" <<EOS
#!/bin/bash
if [ -e "$T/marker-done-1" ]; then exit 0; fi
: > "$T/marker-done-1"
printf '%s\n' "$(( T0 + 100 ))" > "$T/fake-clock"
printf '%s\n' "$marker1" > "$SF/state/merge-queue/wake"
EOS
cat > "$T/hook-sleep-4" <<EOS
#!/bin/bash
n=\$(cat "$T/sleep-count-4" 2>/dev/null || echo 0)
n=\$((n+1))
printf '%s\n' "\$n" > "$T/sleep-count-4"
if [ "\$n" = 1 ]; then
  if [ -d "$SF/state/locks/merge-queue-test-app" ]; then printf 'present\n' > "$T/lock-at-sleep-4"; else printf 'absent\n' > "$T/lock-at-sleep-4"; fi
  if [ -e "$SF/state/merge-queue/test-app-4.json" ]; then printf 'present\n' > "$T/peer-at-sleep-4"; else printf 'absent\n' > "$T/peer-at-sleep-4"; fi
  cat "$SF/state/merge-queue/wake" > "$T/marker-at-sleep-4"
  if grep -q 'pr update-branch' '$STUB_LOG'; then printf 'present\n' > "$T/update-at-sleep-4"; else printf 'absent\n' > "$T/update-at-sleep-4"; fi
fi
now=\$(cat "$T/fake-clock")
printf '%s\n' "\$((now + 30))" > "$T/fake-clock"
EOS
chmod +x "$T/hook-marker-1" "$T/hook-sleep-4"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(PATH="$T/fakebin:$PATH" FAKE_CLOCK_FILE="$T/fake-clock" STUB_GH_HOOK="$T/hook-marker-1" STUB_SLEEP_HOOK="$T/hook-sleep-4" \
  GH_TRY_FAST=1 DRY_MERGE=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=10 \
  "$SF/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/out" 2>&1 </dev/null; echo $?)
kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null || true
marker_now1=$(head -n 1 "$SF/state/merge-queue/wake" 2>/dev/null)
ok "refresh marker: the waiter does not take the free lock in that round, keeps the stale live peer entry and makes no write" "[ -e '$T/marker-done-1' ] && [ \"\$(cat '$T/lock-at-sleep-4' 2>/dev/null)\" = absent ] && [ \"\$(cat '$T/peer-at-sleep-4' 2>/dev/null)\" = present ] && [ \"\$(cat '$T/update-at-sleep-4' 2>/dev/null)\" = absent ] && [ \"\$(cat '$T/marker-at-sleep-4' 2>/dev/null)\" = '$marker1' ]"
ok "refresh marker: after the shared window ends the waiter prunes the stale peer and merges" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && [ ! -e '$SF/state/merge-queue/test-app-4.json' ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ]"
ok "refresh marker: the shared marker is not rewritten, no wake is logged and both locks are released" "[ \"\$(grep -c 'merge queue wake after a gap' '$SF/logs/factory.jsonl')\" = 0 ] && [ \"$marker_now1\" = '$marker1' ] && [ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ]"

echo "--- integration: a marker written between taking the lock and the check after it releases the lock until the window ends"
reset_state
claim_at ENG-1 review
T0=$(date -u +%s)
printf '%s\n' "$T0" > "$T/fake-clock"
marker2=$(wake_iso "$T0")
mkdir -p "$T/datebin"
rm -f "$T/marker-locked" "$T/sleep-count-5" "$T/lock-at-sleep-5" "$T/marker-at-sleep-5" "$T/update-at-sleep-5"
cat > "$T/datebin/date" <<EOS
#!/bin/bash
if [ "\$1" = "-u" ] && [ "\$2" = "+%s" ] && [ ! -e "$T/marker-locked" ] && [ -f "$SF/state/locks/merge-queue-test-app/owner.json" ]; then
  owner=\$(jq -r .owner "$SF/state/locks/merge-queue-test-app/owner.json" 2>/dev/null)
  case "\$owner" in
    merge-ENG-1-pr5-*)
      now=\$(cat "$T/fake-clock")
      : > "$T/marker-locked"
      printf '%s\n' "\$(/bin/date -u -r "\$now" +%FT%TZ 2>/dev/null || /bin/date -u -d "@\$now" +%FT%TZ)" > "$SF/state/merge-queue/wake"
      ;;
  esac
fi
exec "$T/fakebin/date" "\$@"
EOS
cat > "$T/hook-sleep-5" <<EOS
#!/bin/bash
n=\$(cat "$T/sleep-count-5" 2>/dev/null || echo 0)
n=\$((n+1))
printf '%s\n' "\$n" > "$T/sleep-count-5"
if [ "\$n" = 1 ]; then
  if [ -d "$SF/state/locks/merge-queue-test-app" ]; then printf 'present\n' > "$T/lock-at-sleep-5"; else printf 'absent\n' > "$T/lock-at-sleep-5"; fi
  cat "$SF/state/merge-queue/wake" > "$T/marker-at-sleep-5"
  if grep -q 'pr update-branch' '$STUB_LOG'; then printf 'present\n' > "$T/update-at-sleep-5"; else printf 'absent\n' > "$T/update-at-sleep-5"; fi
fi
now=\$(cat "$T/fake-clock")
printf '%s\n' "\$((now + 30))" > "$T/fake-clock"
EOS
chmod +x "$T/datebin/date" "$T/hook-sleep-5"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(PATH="$T/datebin:$T/fakebin:$PATH" FAKE_CLOCK_FILE="$T/fake-clock" STUB_SLEEP_HOOK="$T/hook-sleep-5" \
  GH_TRY_FAST=1 DRY_MERGE=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=10 \
  "$SF/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/out" 2>&1 </dev/null; echo $?)
marker_now2=$(head -n 1 "$SF/state/merge-queue/wake" 2>/dev/null)
ok "post-lock marker: the waiter took and released the lock without writing and stayed in the shared window" "[ -e '$T/marker-locked' ] && [ \"\$(cat '$T/lock-at-sleep-5' 2>/dev/null)\" = absent ] && [ \"\$(cat '$T/update-at-sleep-5' 2>/dev/null)\" = absent ] && [ \"\$(cat '$T/marker-at-sleep-5' 2>/dev/null)\" = '$marker2' ]"
ok "post-lock marker: after the shared window ends the waiter takes the free lock again and merges" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && [ ! -e '$SF/state/merge-queue/test-app-5.json' ]"
ok "post-lock marker: the marker is not rewritten, no wake is logged and both locks are released" "[ \"\$(grep -c 'merge queue wake after a gap' '$SF/logs/factory.jsonl')\" = 0 ] && [ \"$marker_now2\" = '$marker2' ] && [ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ]"

echo "--- integration: always slow refreshes stop arming windows after the cap and take a free lock"
reset_state
claim_at ENG-1 review
mkdir -p "$SF/state/merge-queue"
T0=$(date -u +%s)
printf '%s\n' "$T0" > "$T/fake-clock"
printf '%s\n' "$(wake_iso "$T0")" > "$SF/state/merge-queue/wake"
rm -f "$T/slow-count-1"
cat > "$T/hook-slow-1" <<EOS
#!/bin/bash
case "\$*" in
  *statusCheckRollup*)
    n=\$(cat "$T/slow-count-1" 2>/dev/null || echo 0)
    n=\$((n+1))
    printf '%s\n' "\$n" > "$T/slow-count-1"
    printf '%s\n' "\$(( $T0 + 200 * n ))" > "$T/fake-clock"
    ;;
esac
EOS
chmod +x "$T/hook-slow-1"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(PATH="$T/fakebin:$PATH" FAKE_CLOCK_FILE="$T/fake-clock" STUB_GH_HOOK="$T/hook-slow-1" \
  GH_TRY_FAST=1 DRY_MERGE=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=10 \
  "$SF/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/out" 2>&1 </dev/null; echo $?)
wakes=$(grep -c 'merge queue wake after a gap' "$SF/logs/factory.jsonl" 2>/dev/null || true)
ok "always slow refreshes: the waiter reaches DRY_MERGE instead of timing out" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && ! grep -q 'merge queue wait timeout' '$T/out'"
ok "always slow refreshes: the wake is logged at most three times" "[ \"$wakes\" -ge 1 ] && [ \"$wakes\" -le 3 ]"
ok "always slow refreshes: both locks and the own entry are gone" "[ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ]"

for sec in 60 20; do
echo "--- integration: always slow refreshes with a live waiting peer still reach a real lock attempt after the cap (MQ_REFRESH_SEC=$sec) (F2)"
reset_state
claim_at ENG-1 review
jq '.awaitingSince="2026-01-01T00:00:00Z"' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/c" && mv "$T/c" "$SF/state/claims/test-app/ENG-1/state.json"
live_other_entry test-app-4 4 "2026-01-01T00:00:05Z" pass clean waiting
mkdir -p "$SF/state/merge-queue"
T0=$(date -u +%s)
printf '%s\n' "$T0" > "$T/fake-clock"
printf '%s\n' "$(wake_iso "$T0")" > "$SF/state/merge-queue/wake"
rm -f "$T/slow-count-f2-$sec"
cat > "$T/hook-slow-f2-$sec" <<EOS
#!/bin/bash
case "\$*" in
  *statusCheckRollup*)
    n=\$(cat "$T/slow-count-f2-$sec" 2>/dev/null || echo 0)
    n=\$((n+1))
    printf '%s\n' "\$n" > "$T/slow-count-f2-$sec"
    newclock=\$(( $T0 + 200 * n ))
    printf '%s\n' "\$newclock" > "$T/fake-clock"
    iso=\$(/bin/date -u -r "\$newclock" +%FT%TZ 2>/dev/null || /bin/date -u -d "@\$newclock" +%FT%TZ)
    jq --arg now "\$iso" '.updatedAt=\$now' "$SF/state/merge-queue/test-app-4.json" > "$T/f2-peer-$sec.tmp" 2>/dev/null && mv "$T/f2-peer-$sec.tmp" "$SF/state/merge-queue/test-app-4.json"
    ;;
esac
EOS
chmod +x "$T/hook-slow-f2-$sec"
cat > "$T/hook-sleep-f2-$sec" <<EOS
#!/bin/bash
now=\$(cat "$T/fake-clock")
printf '%s\n' "\$((now + 20))" > "$T/fake-clock"
EOS
chmod +x "$T/hook-sleep-f2-$sec"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(PATH="$T/fakebin:$PATH" FAKE_CLOCK_FILE="$T/fake-clock" STUB_GH_HOOK="$T/hook-slow-f2-$sec" STUB_SLEEP_HOOK="$T/hook-sleep-f2-$sec" \
  GH_TRY_FAST=1 DRY_MERGE=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=10 MQ_REFRESH_SEC=$sec \
  "$SF/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/out" 2>&1 </dev/null; echo $?)
ok "always slow refreshes with a live peer (MQ_REFRESH_SEC=$sec): the waiter reaches DRY_MERGE instead of timing out" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && ! grep -q 'merge queue wait timeout' '$T/out'"
ok "always slow refreshes with a live peer (MQ_REFRESH_SEC=$sec): both locks and the own entry are gone" "[ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ]"
done

echo "--- integration: always slow refreshes with a held lock keep the cap and arm no extra windows"
reset_state
claim_at ENG-1 review
jq '.awaitingSince="2026-01-01T00:00:00Z"' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/c" && mv "$T/c" "$SF/state/claims/test-app/ENG-1/state.json"
live_other_entry test-app-4 4 "2026-01-01T00:00:05Z" pass clean waiting
"$SF/bin/lock.sh" acquire merge-queue other-owner 90 || exit 2
mkdir -p "$SF/state/merge-queue"
T0=$(date -u +%s)
printf '%s\n' "$T0" > "$T/f3-clock"
printf '%s\n' "$(wake_iso "$T0")" > "$SF/state/merge-queue/wake"
rm -f "$T/f3-count"
cat > "$T/hook-f3" <<EOS
#!/bin/bash
case "\$*" in
  *statusCheckRollup*)
    n=\$(cat "$T/f3-count" 2>/dev/null || echo 0)
    n=\$((n+1))
    printf '%s\n' "\$n" > "$T/f3-count"
    newclock=\$(( $T0 + 200 * n ))
    printf '%s\n' "\$newclock" > "$T/f3-clock"
    iso=\$(/bin/date -u -r "\$newclock" +%FT%TZ 2>/dev/null || /bin/date -u -d "@\$newclock" +%FT%TZ)
    jq --arg now "\$iso" '.updatedAt=\$now' "$SF/state/merge-queue/test-app-4.json" > "$T/f3-peer.tmp" 2>/dev/null && mv "$T/f3-peer.tmp" "$SF/state/merge-queue/test-app-4.json"
    ;;
esac
EOS
cat > "$T/hook-sleep-f3" <<EOS
#!/bin/bash
now=\$(cat "$T/f3-clock")
printf '%s\n' "\$((now + 20))" > "$T/f3-clock"
EOS
chmod +x "$T/hook-f3" "$T/hook-sleep-f3"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(PATH="$T/fakebin:$PATH" FAKE_CLOCK_FILE="$T/f3-clock" STUB_GH_HOOK="$T/hook-f3" STUB_SLEEP_HOOK="$T/hook-sleep-f3" \
  GH_TRY_FAST=1 DRY_MERGE=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=20 MQ_REFRESH_SEC=20 \
  "$SF/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/out" 2>&1 </dev/null; echo $?)
wakes3=$(grep -c 'merge queue wake after a gap' "$SF/logs/factory.jsonl" 2>/dev/null || true)
ok "always slow refreshes with a held lock: the cap is not cleared so exactly three wakes are logged and no extra window extends the wait" "[ \"$wakes3\" = 3 ]"
ok "always slow refreshes with a held lock: the waiter still ends with the queue wait timeout while the other owner's lock stays held" "[ $rc = 2 ] && grep -q 'merge queue wait timeout' '$T/out' && grep -q other-owner '$SF/state/locks/merge-queue-test-app/owner.json' && ! grep -q 'pr update-branch' '$STUB_LOG' && [ ! -e '$STUB_LOG.merge' ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ]"
rm -rf "$SF/state/locks/merge-queue-test-app"

echo "--- integration: a 24000 second refresh jump with a fresh peer marker still reaches DRY_MERGE"
reset_state
claim_at ENG-1 review
mkdir -p "$SF/state/merge-queue"
T0=$(date -u +%s)
printf '%s\n' "$T0" > "$T/fake-clock"
printf '%s\n' "$(wake_iso "$T0")" > "$SF/state/merge-queue/wake"
rm -f "$T/jump-done-d4"
cat > "$T/hook-jump-d4" <<EOS
#!/bin/bash
case "\$*" in
  *statusCheckRollup*)
    if [ ! -e "$T/jump-done-d4" ]; then
      : > "$T/jump-done-d4"
      changed=\$(( $T0 + 24000 ))
      printf '%s\n' "\$changed" > "$T/fake-clock"
      printf '%s\n' "\$(/bin/date -u -r "\$changed" +%FT%TZ 2>/dev/null || /bin/date -u -d "@\$changed" +%FT%TZ)" > "$SF/state/merge-queue/wake"
    fi
    ;;
esac
EOS
cat > "$T/hook-sleep-d4" <<EOS
#!/bin/bash
now=\$(cat "$T/fake-clock")
printf '%s\n' "\$((now + 25))" > "$T/fake-clock"
EOS
chmod +x "$T/hook-jump-d4" "$T/hook-sleep-d4"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(PATH="$T/fakebin:$PATH" FAKE_CLOCK_FILE="$T/fake-clock" STUB_GH_HOOK="$T/hook-jump-d4" STUB_SLEEP_HOOK="$T/hook-sleep-d4" \
  GH_TRY_FAST=1 DRY_MERGE=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=10 \
  "$SF/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/out" 2>&1 </dev/null; echo $?)
ok "peer marker with a 24000 second jump inside the refresh does not hit the wait timeout and reaches DRY_MERGE" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && ! grep -q 'merge queue wait timeout' '$T/out'"
ok "peer marker with a 24000 second jump inside the refresh logs the own wake once and leaves no lock or entry" "[ \"\$(grep -c 'merge queue wake after a gap' '$SF/logs/factory.jsonl')\" = 1 ] && [ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ]"

echo "--- integration: an 80 second forced refresh right after waking still reaches DRY_MERGE"
reset_state
claim_at ENG-1 review
mkdir -p "$SF/state/merge-queue"
T0=$(date -u +%s)
printf '%s\n' "$T0" > "$T/fake-clock"
printf '%s\n' "$(wake_iso "$T0")" > "$SF/state/merge-queue/wake"
rm -f "$T/after-wake-5" "$T/slow80-done-5"
cat > "$T/hook-slow80-5" <<EOS
#!/bin/bash
case "\$*" in
  *statusCheckRollup*)
    if [ -e "$T/after-wake-5" ] && [ ! -e "$T/slow80-done-5" ]; then
      : > "$T/slow80-done-5"
      now=\$(cat "$T/fake-clock")
      printf '%s\n' "\$((now + 80))" > "$T/fake-clock"
    fi
    ;;
esac
EOS
cat > "$T/hook-sleep-5b" <<EOS
#!/bin/bash
now=\$(cat "$T/fake-clock")
if [ ! -e "$T/after-wake-5" ]; then
  : > "$T/after-wake-5"
  printf '%s\n' "\$((now + 200))" > "$T/fake-clock"
else
  printf '%s\n' "\$((now + 25))" > "$T/fake-clock"
fi
EOS
chmod +x "$T/hook-slow80-5" "$T/hook-sleep-5b"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(PATH="$T/fakebin:$PATH" FAKE_CLOCK_FILE="$T/fake-clock" STUB_GH_HOOK="$T/hook-slow80-5" STUB_SLEEP_HOOK="$T/hook-sleep-5b" \
  GH_TRY_FAST=1 DRY_MERGE=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=4 \
  "$SF/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/out" 2>&1 </dev/null; echo $?)
ok "an 80 second refresh in the round right after waking does not hit the wait timeout and reaches DRY_MERGE" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && ! grep -q 'merge queue wait timeout' '$T/out'"
ok "an 80 second refresh right after waking logs the wake once and leaves no lock or entry" "[ \"\$(grep -c 'merge queue wake after a gap' '$SF/logs/factory.jsonl')\" = 1 ] && [ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ]"

echo "--- integration: a stale merging peer entry with a live pid arms no window and does not hold the waiter"
reset_state
claim_at ENG-1 review
mkdir -p "$SF/state/merge-queue"
( trap - EXIT; exec /bin/sleep 30 ) &
live_pid=$!
jq -nc --arg old "2020-01-01T00:00:00Z" --argjson pid "$live_pid" \
  '{id:"test-app-4",status:"merging",pid:$pid,pr:4,readySince:"2026-01-01T00:00:00Z",testState:"pass",mergeState:"clean",seqAtWait:0,updatedAt:$old,repo:"acme/test-app",project:"Test App",key:"ENG-4"}' \
  > "$SF/state/merge-queue/test-app-4.json"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(GH_TRY_FAST=1 DRY_MERGE=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=0 run_merge ENG-1 5 "Test (#5)")
kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null || true
ok "a stale merging peer with a live pid logs no wake and reaches DRY_MERGE with a free lock" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && [ \"\$(grep -c 'merge queue wake after a gap' '$SF/logs/factory.jsonl')\" = 0 ]"
ok "a stale merging peer with a live pid leaves no lock or own entry and the stale entry is pruned" "[ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ] && [ ! -e '$SF/state/merge-queue/test-app-4.json' ]"

if [ "$(id -u)" = 0 ]; then
  echo "SKIP  integration: unwritable queue directory over several rounds (running as root can still write)"
else
  echo "--- integration: an unwritable queue directory over several rounds past the window does not hold the waiter off"
  reset_state
  claim_at ENG-1 review
  jq '.awaitingSince="2026-01-01T00:00:05Z"' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/c" && mv "$T/c" "$SF/state/claims/test-app/ENG-1/state.json"
  mkdir -p "$SF/state/merge-queue"
  live_other_entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean waiting
  chmod 555 "$SF/state/merge-queue"
  T0=$(date -u +%s)
  printf '%s\n' "$T0" > "$T/fake-clock"
  jump1=$(( T0 + 320 ))
  rm -f "$T/hook-f1.count"
  cat > "$T/hook-f1" <<EOS
#!/bin/bash
n=\$(cat "$T/hook-f1.count" 2>/dev/null || echo 0)
n=\$((n+1))
printf '%s\n' "\$n" > "$T/hook-f1.count"
if [ "\$n" = 1 ]; then
  printf '%s\n' "$jump1" > "$T/fake-clock"
else
  now=\$(cat "$T/fake-clock")
  printf '%s\n' "\$((now + 25))" > "$T/fake-clock"
fi
EOS
  chmod +x "$T/hook-f1"
  : > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
  rc=$(PATH="$T/fakebin:$PATH" FAKE_CLOCK_FILE="$T/fake-clock" STUB_SLEEP_HOOK="$T/hook-f1" \
    GH_TRY_FAST=1 DRY_MERGE=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=10 \
    "$SF/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/out" 2>&1 </dev/null; echo $?)
  chmod 755 "$SF/state/merge-queue"
  rounds=$(cat "$T/hook-f1.count" 2>/dev/null || echo 0)
  ok "unwritable queue dir: the waiter takes the free lock and reaches DRY_MERGE over several rounds past the grace window" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && [ \"$rounds\" -ge 4 ]"
  ok "unwritable queue dir: the wake is armed once, not re-armed on every round" "[ \"\$(grep -c 'merge queue wake after a gap' '$SF/logs/factory.jsonl')\" = 1 ]"
  ok "unwritable queue dir: the waiter ends with the merge-queue lock released and no merge call" "[ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ ! -e '$STUB_LOG.merge' ]"
fi

echo "--- integration: an own entry deleted once mid-wait is recreated and does not re-arm the wake"
reset_state
claim_at ENG-1 review
jq '.awaitingSince="2026-01-01T00:00:05Z"' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/c" && mv "$T/c" "$SF/state/claims/test-app/ENG-1/state.json"
mkdir -p "$SF/state/merge-queue"
live_other_entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean waiting
T0=$(date -u +%s)
printf '%s\n' "$T0" > "$T/fake-clock"
jump1=$(( T0 + 320 ))
rm -f "$T/hook-del1.count" "$T/recreated-once.json"
cat > "$T/hook-del1" <<EOS
#!/bin/bash
n=\$(cat "$T/hook-del1.count" 2>/dev/null || echo 0)
n=\$((n+1))
printf '%s\n' "\$n" > "$T/hook-del1.count"
if [ "\$n" = 2 ]; then
  rm -f "$SF/state/merge-queue/test-app-5.json"
elif [ "\$n" = 3 ]; then
  cp "$SF/state/merge-queue/test-app-5.json" "$T/recreated-once.json" 2>/dev/null
fi
if [ "\$n" = 1 ]; then
  printf '%s\n' "$jump1" > "$T/fake-clock"
else
  now=\$(cat "$T/fake-clock")
  printf '%s\n' "\$((now + 25))" > "$T/fake-clock"
fi
EOS
chmod +x "$T/hook-del1"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(PATH="$T/fakebin:$PATH" FAKE_CLOCK_FILE="$T/fake-clock" STUB_SLEEP_HOOK="$T/hook-del1" \
  GH_TRY_FAST=1 DRY_MERGE=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=10 MQ_REFRESH_SEC=10 \
  "$SF/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/out" 2>&1 </dev/null; echo $?)
rounds=$(cat "$T/hook-del1.count" 2>/dev/null || echo 0)
marker_epoch=$(_mq_iso_epoch "$(head -n 1 "$SF/state/merge-queue/wake" 2>/dev/null)" 2>/dev/null || echo 0)
ok "own entry deleted once: the waiter still takes the free lock and reaches DRY_MERGE over several rounds" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && [ \"$rounds\" -ge 4 ]"
ok "own entry deleted once: the wake is armed once by the real gap and not re-armed while the entry stays missing" "[ \"$marker_epoch\" = \"$jump1\" ] && [ \"\$(grep -c 'merge queue wake after a gap' '$SF/logs/factory.jsonl')\" = 1 ]"
ok "own entry deleted once: mq_touch left it missing and mq_refresh recreated it with its original readySince and seqAtWait" "jq -e '.readySince==\"2026-01-01T00:00:05Z\" and .seqAtWait==0' '$T/recreated-once.json' >/dev/null 2>&1"

echo "--- integration: an own entry deleted every round for four rounds does not re-arm the wake"
reset_state
claim_at ENG-1 review
jq '.awaitingSince="2026-01-01T00:00:05Z"' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/c" && mv "$T/c" "$SF/state/claims/test-app/ENG-1/state.json"
mkdir -p "$SF/state/merge-queue"
live_other_entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean waiting
T0=$(date -u +%s)
printf '%s\n' "$T0" > "$T/fake-clock"
jump1=$(( T0 + 320 ))
rm -f "$T/hook-del2.count"
cat > "$T/hook-del2" <<EOS
#!/bin/bash
n=\$(cat "$T/hook-del2.count" 2>/dev/null || echo 0)
n=\$((n+1))
printf '%s\n' "\$n" > "$T/hook-del2.count"
rm -f "$SF/state/merge-queue/test-app-5.json"
if [ "\$n" = 1 ]; then
  printf '%s\n' "$jump1" > "$T/fake-clock"
else
  now=\$(cat "$T/fake-clock")
  printf '%s\n' "\$((now + 25))" > "$T/fake-clock"
fi
EOS
chmod +x "$T/hook-del2"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(PATH="$T/fakebin:$PATH" FAKE_CLOCK_FILE="$T/fake-clock" STUB_SLEEP_HOOK="$T/hook-del2" \
  GH_TRY_FAST=1 DRY_MERGE=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=10 MQ_REFRESH_SEC=10 \
  "$SF/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/out" 2>&1 </dev/null; echo $?)
rounds=$(cat "$T/hook-del2.count" 2>/dev/null || echo 0)
marker_epoch=$(_mq_iso_epoch "$(head -n 1 "$SF/state/merge-queue/wake" 2>/dev/null)" 2>/dev/null || echo 0)
ok "own entry deleted every round: the waiter still takes the free lock and reaches DRY_MERGE after at least four rounds missing" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && [ \"$rounds\" -ge 4 ]"
ok "own entry deleted every round: the wake is armed once by the real gap and not re-armed on every round the entry is missing" "[ \"$marker_epoch\" = \"$jump1\" ] && [ \"\$(grep -c 'merge queue wake after a gap' '$SF/logs/factory.jsonl')\" = 1 ]"

echo "--- integration: only the entry write fails while the marker write works"
reset_state
claim_at ENG-1 review
jq '.awaitingSince="2026-01-01T00:00:05Z"' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/c" && mv "$T/c" "$SF/state/claims/test-app/ENG-1/state.json"
live_other_entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean waiting
mkdir -p "$T/mvbin"
cat > "$T/mvbin/mv" <<'EOS'
#!/bin/bash
last=""
for a in "$@"; do last=$a; done
case "$last" in */state/merge-queue/test-app-5.json) exit 1;; esac
exec /bin/mv "$@"
EOS
chmod +x "$T/mvbin/mv"
T0=$(date -u +%s)
printf '%s\n' "$T0" > "$T/fake-clock"
jump1=$(( T0 + 320 ))
rm -f "$T/hook-f1b.count"
cat > "$T/hook-f1b" <<EOS
#!/bin/bash
n=\$(cat "$T/hook-f1b.count" 2>/dev/null || echo 0)
n=\$((n+1))
printf '%s\n' "\$n" > "$T/hook-f1b.count"
if [ "\$n" = 1 ]; then
  printf '%s\n' "$jump1" > "$T/fake-clock"
else
  now=\$(cat "$T/fake-clock")
  printf '%s\n' "\$((now + 25))" > "$T/fake-clock"
fi
EOS
chmod +x "$T/hook-f1b"
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(PATH="$T/mvbin:$T/fakebin:$PATH" FAKE_CLOCK_FILE="$T/fake-clock" STUB_SLEEP_HOOK="$T/hook-f1b" \
  GH_TRY_FAST=1 DRY_MERGE=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=10 \
  "$SF/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/out" 2>&1 </dev/null; echo $?)
rounds=$(cat "$T/hook-f1b.count" 2>/dev/null || echo 0)
marker_epoch=$(_mq_iso_epoch "$(head -n 1 "$SF/state/merge-queue/wake" 2>/dev/null)" 2>/dev/null || echo 0)
( unset _MQ_GRACE_UNTIL; export PATH="$T/fakebin:$PATH" FAKE_CLOCK_FILE="$T/fake-clock"; mq_in_grace ) && other_in_grace=1 || other_in_grace=0
ok "entry write failure: the waiter takes the free lock and reaches DRY_MERGE over several rounds past the grace window" "[ $rc = 0 ] && grep -q 'DRY_MERGE' '$T/out' && [ \"$rounds\" -ge 4 ]"
ok "entry write failure: the marker is written once at the gap and not refreshed on later rounds" "[ \"$marker_epoch\" = \"$jump1\" ] && [ \"\$(grep -c 'merge queue wake after a gap' '$SF/logs/factory.jsonl')\" = 1 ]"
ok "entry write failure: another waiter is not held in grace again and again after the window ends" "[ \"$other_in_grace\" = 0 ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ]"

echo "--- integration: entry is gone after a needs-human run"
reset_state
claim_at ENG-1 review
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(GH_TRY_FAST=1 STUB_UNRESOLVED_THREADS=1 run_merge ENG-1 5 "Test (#5)")
ok "needs-human run exits 2 and does not merge" "[ $rc = 2 ] && grep -q 'unresolved review threads' '$T/out' && [ ! -e '$STUB_LOG.merge' ]"
ok "needs-human run leaves no queue entry and no locks" "[ ! -e '$SF/state/merge-queue/test-app-5.json' ] && [ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ]"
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
ok "exit 5 approval stop leaves no queue entry and no locks" "[ ! -e '$SF/state/merge-queue/test-app-5.json' ] && [ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ]"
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
ok "first merge acquired the queue lock before the slow update" "[ -e '$MARK' ] && [ -f '$SF/state/locks/merge-queue-test-app/owner.json' ] && jq -r .owner '$SF/state/locks/merge-queue-test-app/owner.json' | grep -Eq '^merge-ENG-1-pr5-[0-9]+\$'"
rc2=$(STUB_LOG="$T/calls2" GH_TRY_FAST=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=0 \
  "$SF/bin/merge.sh" ENG-2 6 "Test (#6)" > "$T/out2" 2>&1 </dev/null; echo $?)
ok "second merge cannot acquire the held lock and times out without merging" "[ $rc2 = 2 ] && grep -q 'merge queue wait timeout' '$T/out2' && [ ! -e '$T/calls2.merge' ] && ! grep -q 'pr update-branch' '$T/calls2'"
ok "the merge-queue lock still has exactly one owner while the first merge runs" "jq -r .owner '$SF/state/locks/merge-queue-test-app/owner.json' | grep -Eq '^merge-ENG-1-pr5-[0-9]+\$'"
ok "the second waiter left no entry or pr lock behind" "[ ! -e '$SF/state/merge-queue/test-app-6.json' ] && [ ! -d '$SF/state/locks/pr-test-app-6' ]"
: > "$REL"
rc1=0; wait "$p1" || rc1=$?
ok "first merge finishes after the second timed out" "[ $rc1 = 0 ] && grep -q 'DRY_MERGE' '$T/out1' && [ \"\$(grep -c 'pr update-branch' '$T/calls1')\" = 1 ]"
ok "both locks and the queue entry are gone after the first merge exits" "[ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ] && [ ! -e '$SF/state/merge-queue/test-app-5.json' ]"

echo "--- integration: ready-first selection still applies with preMergeStatus set, and the gate runs under the queue lock"
reset_state
claim_at ENG-1 review
jq '.awaitingSince="2026-01-01T00:00:05Z"' "$SF/state/claims/test-app/ENG-1/state.json" > "$T/c" && mv "$T/c" "$SF/state/claims/test-app/ENG-1/state.json"
qsetpass '.repositories["Test App"].preMergeStatus="tests macOS"'
live_other_entry test-app-4 4 "2026-01-01T00:00:00Z" pass clean waiting
: > "$STUB_LOG"; rm -f "$STUB_LOG.merge"
rc=$(GH_TRY_FAST=1 FACTORY_MERGE_QUEUE_WAIT_MINUTES=0 run_merge ENG-1 5 "Test (#5)")
ok "an older ready peer still wins the queue while preMergeStatus is set" "[ $rc = 2 ] && grep -q 'merge queue wait timeout' '$T/out' && ! grep -q '/commits/abc123/status' '$STUB_LOG' && ! grep -q -- '--add-label ci: macos' '$STUB_LOG'"
ok "the passed-over waiter never updates the branch or takes the queue lock" "! grep -q 'pr update-branch' '$STUB_LOG' && [ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ -e '$SF/state/merge-queue/test-app-4.json' ]"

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
ok "the gated run leaves its own entry and locks gone but keeps the waiting peer entry" "[ ! -e '$SF/state/merge-queue/test-app-5.json' ] && [ ! -d '$SF/state/locks/merge-queue-test-app' ] && [ ! -d '$SF/state/locks/pr-test-app-5' ] && [ -e '$SF/state/merge-queue/test-app-4.json' ]"
peer_upd=$(jq -r '.updatedAt // empty' "$SF/state/merge-queue/test-app-4.json" 2>/dev/null)
peer_epoch=$(_mq_iso_epoch "$peer_upd" 2>/dev/null || echo 0)
peer_age=$(( $(date +%s) - ${peer_epoch:-0} ))
ok "the gated run did not wait for the peer entry to go stale" "[ $elapsed -lt 60 ] && [ -n '$peer_upd' ] && [ $peer_age -ge 0 ] && [ $peer_age -lt 300 ]"
cp "$T/policy.base" "$POLFILE"

echo "--- merge lock legacy upgrade safety"
reset_state
LEG="$SF/state/locks/merge-queue"
PER="$SF/state/locks/merge-queue-test-app"
mkdir -p "$LEG"
printf '{"owner":"old-holder","since":"%s"}\n' "$(nowiso)" > "$LEG/owner.json"
owner=$(FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" show merge-queue 2>/dev/null) || owner=""
ok "show acts on the legacy directory when the per-repository directory is absent" "[ '$owner' = old-holder ]"
owner=$(env -u FACTORY_PROJECT "$SF/bin/lock.sh" show-dir merge-queue 2>/dev/null) || owner=""
ok "show-dir judges the legacy directory itself with no project selected" "[ '$owner' = old-holder ]"
mkdir -p "$PER"
printf '{"owner":"repo-holder","since":"%s"}\n' "$(nowiso)" > "$PER/owner.json"
owner=$(FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" show-dir merge-queue 2>/dev/null) || owner=""
ok "show-dir keeps naming the legacy owner when the per-repository directory also exists" "[ '$owner' = old-holder ]"
rm -rf "$PER"
rc=0; FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" acquire merge-queue new-holder 90 || rc=$?
ok "a held legacy merge-queue lock refuses acquire and creates no per-repository directory" "[ $rc = 1 ] && [ ! -d '$PER' ] && [ -d '$LEG' ]"
old='2020-01-01T00:00:00Z'
printf '{"owner":"old-holder","since":"%s"}\n' "$old" > "$LEG/owner.json"
rc=0; FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" refresh merge-queue old-holder || rc=$?
ok "refresh keeps the legacy since moving for its old holder" "[ $rc = 0 ] && [ -d '$LEG' ] && [ ! -d '$PER' ] && [ \"\$(jq -r .since '$LEG/owner.json')\" != '$old' ] && [ \"\$(jq -r .owner '$LEG/owner.json')\" = old-holder ]"
rc=0; FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" release merge-queue other-owner || rc=$?
ok "release by another owner leaves the legacy directory in place" "[ $rc = 1 ] && [ -d '$LEG' ]"
rc=0; FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" release merge-queue old-holder || rc=$?
ok "release by the legacy owner removes the legacy directory" "[ $rc = 0 ] && [ ! -d '$LEG' ] && [ ! -d '$PER' ]"
mkdir -p "$LEG"
printf '{"owner":"old-holder","since":"2020-01-01T00:00:00Z"}\n' > "$LEG/owner.json"
: > "$SF/logs/factory.jsonl"
rc=0; FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" acquire merge-queue new-holder 90 || rc=$?
ok "a legacy directory older than 90 minutes is removed and the acquire succeeds in the per-repository directory" "[ $rc = 0 ] && [ ! -d '$LEG' ] && [ -d '$PER' ] && jq -e '.owner==\"new-holder\"' '$PER/owner.json' >/dev/null"
ok "the legacy stale takeover logs the same stale lock line" "grep -q 'stale lock merge-queue (age' '$SF/logs/factory.jsonl'"
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" release merge-queue new-holder

echo "--- F1 (DEV-596 fix round 1): an owner.json whose since cannot be parsed counts as held, not a crash"
mkdir -p "$PER"
printf '{"owner":"garbled-holder","since":"garbage"}\n' > "$PER/owner.json"
out=$(FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" show merge-queue 2>"$T/f1.err"); rc=$?
ok "show reports an owner.json with an unparsable since as held by its owner, with no shell error" "[ $rc = 0 ] && [ '$out' = garbled-holder ] && [ ! -s '$T/f1.err' ]"
out=$(env -u FACTORY_PROJECT "$SF/bin/lock.sh" show-dir merge-queue-test-app 2>"$T/f1c.err"); rc=$?
ok "show-dir with no project selected agrees with show on the same unparsable-since lock" "[ $rc = 0 ] && [ '$out' = garbled-holder ] && [ ! -s '$T/f1c.err' ]"
rc=0; FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" acquire merge-queue new-owner 90 >/dev/null 2>"$T/f1b.err" || rc=$?
ok "acquire refuses a fresh lock with an unparsable since, with no shell error" "[ $rc = 1 ] && [ ! -s '$T/f1b.err' ] && [ \"\$(jq -r .owner '$PER/owner.json')\" = garbled-holder ]"
touch -t 202001010000 "$PER"
out=$(FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" show merge-queue 2>"$T/f1d.err"); rc=$?
ok "an unparsable since is judged by the lock directory's own mtime: stale past 90 minutes" "[ $rc = 1 ] && [ -z '$out' ] && [ ! -s '$T/f1d.err' ]"
out=$(env -u FACTORY_PROJECT "$SF/bin/lock.sh" show-dir merge-queue-test-app 2>"$T/f1h.err"); rc=$?
ok "show-dir with no project selected also reports the same aged unparsable-since lock as stale" "[ $rc = 1 ] && [ -z '$out' ] && [ ! -s '$T/f1h.err' ]"
: > "$SF/logs/factory.jsonl"
rc=0; FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" acquire merge-queue new-owner 90 >/dev/null 2>"$T/f1e.err" || rc=$?
ok "acquire takes over a stale unparsable-since lock once past the directory mtime limit, with no shell error" "[ $rc = 0 ] && [ ! -s '$T/f1e.err' ] && [ \"\$(jq -r .owner '$PER/owner.json')\" = new-owner ]"
ok "acquire logs the same stale lock takeover line for an unparsable since" "grep -q 'stale lock merge-queue (age' '$SF/logs/factory.jsonl'"
FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" release merge-queue new-owner

echo "--- F1: an owner.json that is not valid JSON is also held, not a crash"
mkdir -p "$PER"
printf 'not json at all' > "$PER/owner.json"
out=$(FACTORY_PROJECT="Test App" "$SF/bin/lock.sh" show merge-queue 2>"$T/f1f.err"); rc=$?
ok "show reports an invalid-JSON owner.json as held by unknown, with no shell error" "[ $rc = 0 ] && [ '$out' = unknown ] && [ ! -s '$T/f1f.err' ]"
out=$(env -u FACTORY_PROJECT "$SF/bin/lock.sh" show-dir merge-queue-test-app 2>"$T/f1g.err"); rc=$?
ok "show-dir with no project selected agrees on the same invalid-JSON lock" "[ $rc = 0 ] && [ '$out' = unknown ] && [ ! -s '$T/f1g.err' ]"
rm -rf "$PER"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
