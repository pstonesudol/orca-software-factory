#!/bin/bash
# tests/ticket-detail-remote-suite.sh [REPO_DIR]
# Tests bin/ticket-detail.sh --json --remote on invented fixture installs: GitHub and GitLab remote reads,
# thread, check and diff caps, failed and timed out reads reported as unknown, the readiness matrix,
# text redaction and limits, plain --json compatibility, read-only behaviour, scratch cleanup and the
# documented contract. Uses a fake HOME, stub gh, glab, orca and git on PATH. Never touches real ~/.orca,
# GitHub, GitLab or the network.
set -uo pipefail
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
. "$(dirname "$0")/portable.sh" || exit 2
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-ticket-detail-remote-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd)
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/log" "$T/scratchbase"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
export TMPDIR="$T/scratchbase"
TD="$D/bin/ticket-detail.sh"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }
okj() { if jq -e "$2" "$3" >/dev/null 2>&1; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'STUB'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
if [ -n "${STUB_GH_SLEEP:-}" ]; then
  sleep "$STUB_GH_SLEEP" &
  spid=$!
  [ -n "${STUB_SLEEP_PIDFILE:-}" ] && echo "$spid" >> "$STUB_SLEEP_PIDFILE"
  wait "$spid"
fi
JQEXPR=""; JSONFIELDS=""; prev=""
for a in "$@"; do
  [ "$prev" = "--jq" ] && JQEXPR="$a"
  [ "$prev" = "--json" ] && JSONFIELDS="$a"
  prev="$a"
done
if [ "$1" = "api" ]; then
  case "$2" in
    graphql)
      if [ "${STUB_GH_FAIL_THREADS:-0}" = "1" ] || [ "${STUB_GH_FAIL_ALL:-0}" = "1" ]; then echo "stub threads failure" >&2; exit 1; fi
      if [ "${STUB_GH_MALFORMED_THREADS:-0}" = "1" ]; then
        RAW='{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":"not-an-array"}}}}}'
      else
        RAW=$(jq -nc --argjson nodes "${STUB_GH_THREADS_JSON:-[]}" '{data:{repository:{pullRequest:{reviewThreads:{pageInfo:{hasNextPage:false,endCursor:null},nodes:$nodes}}}}}')
      fi
      if [ -n "$JQEXPR" ]; then printf '%s' "$RAW" | jq -c "$JQEXPR"; else printf '%s\n' "$RAW"; fi
      exit 0;;
    user)
      if [ "${STUB_GH_FAIL_WHOAMI:-0}" = "1" ]; then echo "stub whoami failure" >&2; exit 1; fi
      echo "${STUB_GH_WHOAMI:-factory-bot}"; exit 0;;
    repos/*/pulls/*/reviews*)
      if [ "${STUB_GH_FAIL_REVIEWS:-0}" = "1" ] || [ "${STUB_GH_FAIL_ALL:-0}" = "1" ]; then echo "stub reviews failure" >&2; exit 1; fi
      raw="${STUB_GH_REVIEWS_JSON:-[]}"
      if [ -n "$JQEXPR" ]; then printf '%s' "$raw" | jq -c "$JQEXPR"; else printf '%s\n' "$raw"; fi
      exit 0;;
    repos/*/pulls/*/files*)
      if [ "${STUB_GH_FAIL_FILES:-0}" = "1" ] || [ "${STUB_GH_FAIL_ALL:-0}" = "1" ]; then echo "stub files failure" >&2; exit 1; fi
      repo=${2#repos/}; repo=${repo%%/pulls/*}
      rest=${2#repos/*/pulls/}; num=${rest%%/*}
      key="$repo#$num"
      if [ -n "${STUB_GH_FILES_MAP:-}" ]; then
        files=$(printf '%s' "$STUB_GH_FILES_MAP" | jq -c --arg k "$key" '.[$k] // empty' 2>/dev/null)
      else
        files="${STUB_GH_FILES_JSON:-[]}"
      fi
      [ -n "$files" ] || files='[]'
      printf '%s' "$files" | jq -c '.[] | {path: (.path // .filename // "?"), previousPath: (.previousPath // null), additions: (.additions // 0), deletions: (.deletions // 0)}'
      exit 0;;
  esac
  echo "UNEXPECTED gh $*" >> "$STUB_LOG"; exit 99
fi
if [ "$1 $2" = "pr view" ]; then
  num=$3; repo=$5; key="$repo#$num"
  entry=$(printf '%s' "${STUB_GH_PR_MAP:-{}}" | jq -c --arg k "$key" '.[$k] // empty' 2>/dev/null)
  [ -n "$entry" ] || entry='{"state":"OPEN","isDraft":false,"headRefOid":"","labels":[],"statusCheckRollup":[],"url":null,"number":0,"mergeStateStatus":"CLEAN","mergeable":"MERGEABLE"}'
  case "$JSONFIELDS" in
    *statusCheckRollup*)
      if [ "${STUB_GH_FAIL_CHECKS:-0}" = "1" ] || [ "${STUB_GH_FAIL_ALL:-0}" = "1" ]; then echo "stub checks failure" >&2; exit 1; fi
      raw=$(printf '%s' "$entry" | jq -c '{statusCheckRollup: (.statusCheckRollup // [])}')
      ;;
    *)
      if [ "${STUB_GH_FAIL_VIEW:-0}" = "1" ] || [ "${STUB_GH_FAIL_ALL:-0}" = "1" ]; then echo "stub view failure" >&2; exit 1; fi
      if [ "${STUB_GH_MALFORMED_VIEW:-0}" = "1" ]; then printf 'not json\n'; exit 0; fi
      raw=$(printf '%s' "$entry" | jq -c '{number: (.number // 0), url: (.url // null), state: (.state // "OPEN"), isDraft: (.isDraft // false), headRefOid: (.headRefOid // ""), labels: (.labels // []), files: [], mergeStateStatus: (.mergeStateStatus // "CLEAN"), mergeable: (.mergeable // "MERGEABLE")}')
      ;;
  esac
  if [ -n "$JQEXPR" ]; then printf '%s' "$raw" | jq -c "$JQEXPR"; else printf '%s\n' "$raw"; fi
  exit 0
fi
echo "UNEXPECTED gh $*" >> "$STUB_LOG"; exit 99
STUB
cat > "$T/stub/glab" <<'STUB'
#!/bin/bash
echo "glab $*" >> "$STUB_LOG"
if [ -n "${STUB_GLAB_SLEEP:-}" ]; then sleep "$STUB_GLAB_SLEEP"; fi
case "$*" in
  "api projects/group%2Fproj/merge_requests/30 --hostname gitlab.example.com")
    if [ "${STUB_GLAB_FAIL_VIEW:-0}" = "1" ]; then echo "stub mr failure" >&2; exit 1; fi
    echo '{"iid":30,"web_url":"https://gitlab.example.com/group/proj/-/merge_requests/30","state":"opened","draft":false,"sha":"cafebabe1234567890cafebabe1234567890cafe","labels":[],"detailed_merge_status":"mergeable","head_pipeline":{"id":900,"sha":"cafebabe1234567890cafebabe1234567890cafe","status":"success"}}'
    exit 0;;
  "api user --hostname gitlab.example.com")
    if [ "${STUB_GLAB_FAIL_WHOAMI:-0}" = "1" ]; then echo "stub whoami failure" >&2; exit 1; fi
    echo '{"id":201,"username":"factory-bot"}'; exit 0;;
  "api projects/group%2Fproj/merge_requests/30/diffs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    printf '%s' "${STUB_GLAB_FILES_JSON:-[]}" | jq -c '.[]'; exit 0;;
  "api projects/group%2Fproj/pipelines/900/jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    printf '%s' "${STUB_GLAB_JOBS_JSON:-[]}" | jq -c '.[]'; exit 0;;
  "api projects/group%2Fproj/pipelines/900/trigger_jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    printf '%s' "${STUB_GLAB_TRIGGERS_JSON:-[]}" | jq -c '.[]'; exit 0;;
  "api projects/group%2Fproj/merge_requests/30/discussions?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    printf '%s' "${STUB_GLAB_DISCUSSIONS_JSON:-[]}" | jq -c '.[]'; exit 0;;
  "api users/201 --hostname gitlab.example.com")
    echo '{"id":201,"username":"factory-bot","bot":true}'; exit 0;;
  "api users/202 --hostname gitlab.example.com")
    echo '{"id":202,"username":"alice-bot","bot":false}'; exit 0;;
esac
echo "UNEXPECTED glab $*" >> "$STUB_LOG"; exit 99
STUB
cat > "$T/stub/orca" <<'STUB'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
if [ "$1 $2" = "orchestration worker-show" ]; then
  printf '%s\n' '{"ok":true,"result":{"stage":"running"}}'
fi
exit 0
STUB
cat > "$T/stub/git" <<'STUB'
#!/bin/bash
echo "git $*" >> "$STUB_LOG"
exit 1
STUB
chmod +x "$T/stub/"*
export STUB_LOG="$T/log/calls"
STUB_GH_PR_MAP='{}'
STUB_GH_FILES_MAP=''
STUB_GH_THREADS_JSON='[]'
STUB_GH_FAIL_VIEW=0
STUB_GH_FAIL_CHECKS=0
STUB_GH_FAIL_THREADS=0
STUB_GH_FAIL_FILES=0
STUB_GH_FAIL_ALL=0
STUB_GH_MALFORMED_VIEW=0
STUB_GH_MALFORMED_THREADS=0
STUB_GH_SLEEP=''
STUB_GH_REVIEWS_JSON='[]'
STUB_GH_WHOAMI='factory-bot'
STUB_GH_FAIL_REVIEWS=0
STUB_GH_FAIL_WHOAMI=0
STUB_GLAB_FILES_JSON='[]'
STUB_GLAB_JOBS_JSON='[]'
STUB_GLAB_TRIGGERS_JSON='[]'
STUB_GLAB_DISCUSSIONS_JSON='[]'
STUB_GLAB_FAIL_VIEW=0
STUB_GLAB_FAIL_WHOAMI=0
STUB_GLAB_SLEEP=''
export STUB_GH_PR_MAP STUB_GH_FILES_MAP STUB_GH_THREADS_JSON STUB_GH_FAIL_VIEW STUB_GH_FAIL_CHECKS
export STUB_GH_FAIL_THREADS STUB_GH_FAIL_FILES STUB_GH_FAIL_ALL STUB_GH_MALFORMED_VIEW STUB_GH_MALFORMED_THREADS STUB_GH_SLEEP
export STUB_GH_REVIEWS_JSON STUB_GH_WHOAMI STUB_GH_FAIL_REVIEWS STUB_GH_FAIL_WHOAMI
export STUB_GLAB_FILES_JSON STUB_GLAB_JOBS_JSON STUB_GLAB_TRIGGERS_JSON STUB_GLAB_DISCUSSIONS_JSON STUB_GLAB_FAIL_VIEW STUB_GLAB_FAIL_WHOAMI STUB_GLAB_SLEEP

HEAD="0123456789abcdef0123456789abcdef01234567"
HEAD2="fedcba9876543210fedcba9876543210fedcba98"

write_policy() { # DIR
  mkdir -p "$1"
  jq -n '{
    enabled: true,
    linear: {teams: ["ENG"], projects: ["Alpha App"], excludedProjects: []},
    repositories: {
      "Alpha App": {github: "acme/alpha", slug: "alpha", mergeMode: "onApproval", checksRe: "^(build|test)$", requiredCheckCount: 2},
      "GitLab App": {forge: "gitlab", host: "gitlab.example.com", project: "group/proj", slug: "gitlab-app", mergeMode: "onApproval", checksRe: "^(build|test)$", requiredCheckCount: 2}
    },
    limits: {maxConcurrentImplementations: 3, maxHeldClaims: 10, stageTimeoutMinutes: 45, ciWaitMaxMinutes: 60, maxRemediationAttempts: 3},
    models: {developer: ["acme/model-a"]},
    merge: {allowBotMerge: true, mode: "onApproval", approval: {approvedLabel: "merge-approved", command: "/merge"}}
  }' > "$1/intake-policy.json"
}
set_checks_config() { # RE (empty removes checksRe) COUNT (empty removes requiredCheckCount)
  local re=${1:-} n=${2:-}
  if [ -n "$re" ]; then re_json=$(printf '%s' "$re" | jq -Rs .); else re_json=null; fi
  if [ -n "$n" ]; then n_json=$n; else n_json=null; fi
  if [ "$re_json" = null ]; then
    jq --argjson n "$n_json" '.repositories["Alpha App"] |= (del(.checksRe) | if $n == null then del(.requiredCheckCount) else .requiredCheckCount=$n end)' "$FX/intake-policy.json" > "$FX/policy.tmp" && mv "$FX/policy.tmp" "$FX/intake-policy.json"
  elif [ "$n_json" = null ]; then
    jq --arg re "$re" '.repositories["Alpha App"] |= (.checksRe=$re | del(.requiredCheckCount))' "$FX/intake-policy.json" > "$FX/policy.tmp" && mv "$FX/policy.tmp" "$FX/intake-policy.json"
  else
    jq --arg re "$re" --argjson n "$n_json" '.repositories["Alpha App"] |= (.checksRe=$re | .requiredCheckCount=$n)' "$FX/intake-policy.json" > "$FX/policy.tmp" && mv "$FX/policy.tmp" "$FX/intake-policy.json"
  fi
}
normalized_checks() { # GitHub fixture -> cr_checks JSON through the real forge layer
  FORGE=github TMPDIR="$T/scratchbase" bash -c '. "$1/bin/forge.sh" || exit 2; cr_checks acme/alpha 11' _ "$D"
}
lib_checks_green() { # NORMALIZED_JSON -> "green" or "notgreen" from bin/lib.sh checks_by_name and checks_ok
  FACTORY_READONLY=1 FACTORY_SF="$FX" FACTORY_PROJECT="Alpha App" bash -c '
    . "$1/bin/lib.sh" || exit 2
    lines=$(checks_by_name) || exit 2
    if checks_ok "$lines"; then echo green; else echo notgreen; fi
  ' _ "$D" <<< "$1"
}
FXN=0
new_fx() {
  FXN=$((FXN + 1)); FX="$T/fx$FXN"; write_policy "$FX"
  STUB_GH_PR_MAP='{}'; STUB_GH_FILES_MAP=''; STUB_GH_THREADS_JSON='[]'
  STUB_GH_FAIL_VIEW=0; STUB_GH_FAIL_CHECKS=0; STUB_GH_FAIL_THREADS=0; STUB_GH_FAIL_FILES=0; STUB_GH_FAIL_ALL=0
  STUB_GH_MALFORMED_VIEW=0; STUB_GH_MALFORMED_THREADS=0; STUB_GH_SLEEP=''
  STUB_GH_REVIEWS_JSON='[]'; STUB_GH_WHOAMI='factory-bot'; STUB_GH_FAIL_REVIEWS=0; STUB_GH_FAIL_WHOAMI=0
  STUB_GLAB_FILES_JSON='[]'; STUB_GLAB_JOBS_JSON='[]'; STUB_GLAB_TRIGGERS_JSON='[]'; STUB_GLAB_DISCUSSIONS_JSON='[]'
  STUB_GLAB_FAIL_VIEW=0; STUB_GLAB_FAIL_WHOAMI=0; STUB_GLAB_SLEEP=''
  : > "$STUB_LOG"
}
mk_claim() { # SLUG KEY JSON
  mkdir -p "$FX/state/claims/$1/$2"
  printf '%s\n' "$3" > "$FX/state/claims/$1/$2/state.json"
}
snapshot() { tree_stat "$1" | shasum | cut -c1-16; }
run_remote() { # SF KEY [EXTRA...]
  local sf=$1 key=$2; shift 2
  "$TD" "$key" --json --remote --sf "$sf" "$@" > "$T/log/out" 2> "$T/log/err"
  RC=$?
}
run_plain() { # SF KEY [EXTRA...]
  local sf=$1 key=$2; shift 2
  "$TD" "$key" --json --sf "$sf" "$@" > "$T/log/out" 2> "$T/log/err"
  RC=$?
}

gh_ready_fixture() {
  STUB_GH_PR_MAP=$(jq -nc --arg head "$HEAD" '{
    "acme/alpha#11": {
      number: 11,
      url: "https://github.com/acme/alpha/pull/11",
      state: "OPEN",
      isDraft: false,
      headRefOid: $head,
      labels: [],
      statusCheckRollup: [
        {name: "build", conclusion: "SUCCESS", status: "COMPLETED", startedAt: "2026-12-21T09:30:00Z", createdAt: "2026-12-21T09:20:00Z"},
        {name: "test", conclusion: "SUCCESS", status: "COMPLETED", startedAt: "2026-12-21T09:31:00Z", createdAt: "2026-12-21T09:20:00Z"}
      ]
    }
  }')
  STUB_GH_FILES_MAP=$(jq -nc '{
    "acme/alpha#11": [
      {path: "bin/a.sh", previousPath: null, additions: 3, deletions: 1},
      {path: "docs/a.md", previousPath: null, additions: 2, deletions: 1}
    ]
  }')
  STUB_GH_THREADS_JSON='[]'
}
gh_pr_patch() { # JQ_FILTER
  STUB_GH_PR_MAP=$(printf '%s' "$STUB_GH_PR_MAP" | jq -c "$1")
}
put_ready_claim() { # KEY EXTRA_OBJECT_JSON
  local key=$1 extra=${2:-'{}'}
  mk_claim alpha "$key" "$(jq -nc --arg key "$key" --arg head "$HEAD" --argjson extra "$extra" '
    {issue: $key, repo: "acme/alpha", stage: "awaiting-approval", prNumber: 11,
     reviewApproved: true, awaitingDiffSha: "diff-sha-1", awaitingHead: $head} + $extra
  ')"
}
gh_unresolved_thread() { # ID CREATED_AT BODY URL
  jq -nc --arg id "$1" --arg at "$2" --arg body "$3" --arg url "$4" '
    {id: $id, isResolved: false, path: "bin/a.sh", line: 12,
     comments: {pageInfo: {hasNextPage: false}, nodes: [
       {author: {login: "reviewer", __typename: "User"}, url: $url, body: $body, createdAt: $at}
     ]}}
  '
}

check_remote_shape() { # LABEL FILE
  local L=$1 F=$2
  okj "$L: remote has the documented keys" '.remote | type == "object" and keys == ["approval","checks","checksOmitted","checksSummary","diff","pullRequest","threads","threadsOmitted","unresolvedThreads"]' "$F"
  okj "$L: approval has the documented keys" '.remote.approval | type == "object" and keys == ["headMatches","ready","reason","stage"]' "$F"
  okj "$L: pullRequest is null or has the documented keys" '.remote.pullRequest == null or (.remote.pullRequest | type == "object" and keys == ["approvalLabel","headSha","headShaShort","number","state","url"])' "$F"
  okj "$L: diff is null or has the documented keys" '.remote.diff == null or (.remote.diff | type == "object" and keys == ["additions","deletions","files"])' "$F"
  okj "$L: checks rows have the documented keys" '.remote.checks == null or (.remote.checks | type == "array" and all(.[]; type == "object" and keys == ["at","name","state"]))' "$F"
  okj "$L: threads rows have the documented keys" '.remote.threads == null or (.remote.threads | type == "array" and all(.[]; type == "object" and keys == ["author","authorIsBot","body","bodyShortened","id","line","path","repliesOk","replyCount","url"]))' "$F"
  okj "$L: sources have four rows in fixed order" '.sources | type == "array" and map(.name) == ["factory-files","factory-log","orca","forge"] and all(.[]; keys == ["message","name","readAt","state"])' "$F"
  okj "$L: schemaVersion stays 1" '.schemaVersion == 1' "$F"
}

echo "--- 1. GitHub happy path"
new_fx
gh_ready_fixture
STUB_GH_PR_MAP=$(printf '%s' "$STUB_GH_PR_MAP" | jq -c '.["acme/alpha#11"].url = "https://github.com/acme/alpha/pull/11"')
STUB_GH_THREADS_JSON=$(jq -nc '[
  {id: "PRRT_1", isResolved: false, path: "bin/a.sh", line: 12,
   comments: {pageInfo: {hasNextPage: false}, nodes: [
     {author: {login: "reviewer", __typename: "User"}, url: "https://github.com/acme/alpha/pull/11#discussion_r1", body: "Please add a test", createdAt: "2026-12-21T09:40:00Z"},
     {author: {login: "factory-bot", __typename: "Bot"}, body: "Added one. Authored by AI", createdAt: "2026-12-21T09:45:00Z"}
   ]}}
]')
put_ready_claim ENG-1 '{}'
: > "$STUB_LOG"
run_remote "$FX" ENG-1
ok "happy path exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
check_remote_shape "happy path" "$T/log/out"
okj "pullRequest carries number, url, open state, lowercase head and short sha" '.remote.pullRequest | .number == 11 and .url == "https://github.com/acme/alpha/pull/11" and .state == "open" and .headSha == "0123456789abcdef0123456789abcdef01234567" and .headShaShort == "0123456789ab" and .approvalLabel == false' "$T/log/out"
okj "diff sums files, additions and deletions from cr_view files" '.remote.diff == {files: 2, additions: 5, deletions: 2}' "$T/log/out"
okj "checks are listed newest first and checksSummary is passing" '(.remote.checks | length == 2) and .remote.checks[0].name == "test" and .remote.checks[0].state == "pass" and .remote.checks[0].at == "2026-12-21T09:31:00Z" and .remote.checks[1].name == "build" and .remote.checksOmitted == 0 and .remote.checksSummary == "passing"' "$T/log/out"
okj "the unresolved thread carries author, path, line, body, replyCount, repliesOk and url" '.remote.threads | length == 1' "$T/log/out"
okj "thread fields match the fixture" '.remote.threads[0] | .id == "PRRT_1" and .author == "reviewer" and .authorIsBot == false and .path == "bin/a.sh" and .line == 12 and .body == "Please add a test" and .bodyShortened == false and .replyCount == 1 and .repliesOk == true and .url == "https://github.com/acme/alpha/pull/11#discussion_r1"' "$T/log/out"
okj "unresolvedThreads is 1 and threadsOmitted is 0" '.remote.unresolvedThreads == 1 and .remote.threadsOmitted == 0' "$T/log/out"
okj "approval is false because review threads are unresolved, with the head comparison true" '.remote.approval == {ready: false, reason: "review threads are unresolved", stage: "awaiting-approval", headMatches: true}' "$T/log/out"
okj "the forge source is ok with readAt equal to generatedAt" '.generatedAt as $g | .sources | map(select(.name == "forge"))[0] | .state == "ok" and .readAt == $g and .message == null' "$T/log/out"

echo "--- 2. many threads and resolved threads"
new_fx
gh_ready_fixture
MANY=$(jq -nc '[range(0;60) | {id: ("PRRT_U" + (. | tostring)), isResolved: false, path: "bin/a.sh", line: (. + 1),
     comments: {pageInfo: {hasNextPage: false}, nodes: [{author: {login: "reviewer", __typename: "User"}, url: ("https://github.com/acme/alpha/pull/11#discussion_r" + (. | tostring)), body: "note", createdAt: ("2026-12-21T00:" + (if . < 10 then "0" else "" end) + (. | tostring) + ":00Z")}]}}]
  + [{id: "PRRT_RESOLVED", isResolved: true, path: "bin/b.sh", line: 1,
      comments: {pageInfo: {hasNextPage: false}, nodes: [{author: {login: "reviewer", __typename: "User"}, url: "https://github.com/acme/alpha/pull/11#discussion_rr", body: "done", createdAt: "2026-12-21T08:00:00Z"}]}}]')
STUB_GH_THREADS_JSON="$MANY"
put_ready_claim ENG-2 '{"stage":"dev"}'
run_remote "$FX" ENG-2
ok "many threads exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
check_remote_shape "many threads" "$T/log/out"
okj "60 unresolved threads give 50 rows, threadsOmitted 10 and unresolvedThreads 60" '(.remote.threads | length) == 50 and .remote.threadsOmitted == 10 and .remote.unresolvedThreads == 60' "$T/log/out"
okj "resolved threads are never listed" '([.remote.threads[].id] | index("PRRT_RESOLVED") == null) and (.remote.threads | all(.[]; .id != "PRRT_RESOLVED"))' "$T/log/out"
okj "threads keep the oldest 50, oldest first" '.remote.threads[0].id == "PRRT_U0" and .remote.threads[49].id == "PRRT_U49"' "$T/log/out"

echo "--- 3. no threads"
new_fx
gh_ready_fixture
put_ready_claim ENG-3 '{"stage":"dev"}'
STUB_GH_THREADS_JSON='[]'
run_remote "$FX" ENG-3
ok "no threads exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "no threads gives empty array, count 0 and no reason mentioning threads" '.remote.threads == [] and .remote.unresolvedThreads == 0 and .remote.threadsOmitted == 0 and ((.remote.approval.reason // "") | contains("thread") | not)' "$T/log/out"

echo "--- 4. failed and malformed thread read is unknown, never no comments"
new_fx
gh_ready_fixture
put_ready_claim ENG-4 '{}'
STUB_GH_FAIL_THREADS=1
run_remote "$FX" ENG-4
ok "failed thread read still exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
check_remote_shape "failed thread read" "$T/log/out"
okj "failed thread read gives null threads, counts and approval ready, never an empty list" '.remote.threads == null and .remote.unresolvedThreads == null and .remote.threadsOmitted == null and .remote.approval.ready == null and .remote.approval.reason == "the forge read could not be completed"' "$T/log/out"
okj "failed thread read marks the forge source failed with forge read failed" '.generatedAt as $g | .sources | map(select(.name == "forge"))[0] | .state == "failed" and .readAt == $g and .message == "forge read failed"' "$T/log/out"
okj "failed thread read keeps pullRequest, diff and checks populated" '.remote.pullRequest.number == 11 and .remote.diff.files == 2 and .remote.checksSummary == "passing"' "$T/log/out"
ok "failed thread output never contains an empty threads array" "! grep -q '\"threads\":\[\]' '$T/log/out'"

new_fx
gh_ready_fixture
put_ready_claim ENG-4 '{}'
STUB_GH_MALFORMED_THREADS=1
run_remote "$FX" ENG-4
ok "malformed thread shape still exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "malformed thread shape is null and marks the forge source failed" '.remote.threads == null and .remote.unresolvedThreads == null and .remote.approval.ready == null and (.sources | map(select(.name == "forge"))[0] | .state == "failed" and .message == "forge read failed")' "$T/log/out"

echo "--- 5. independent failures"
new_fx
gh_ready_fixture
STUB_GH_THREADS_JSON=$(jq -nc '[{id:"PRRT_1",isResolved:false,path:"bin/a.sh",line:1,comments:{pageInfo:{hasNextPage:false},nodes:[{author:{login:"reviewer",__typename:"User"},url:"https://github.com/acme/alpha/pull/11#discussion_r1",body:"note",createdAt:"2026-12-21T09:40:00Z"}]}}]')
put_ready_claim ENG-5 '{}'
STUB_GH_FAIL_CHECKS=1
run_remote "$FX" ENG-5
ok "failed cr_checks exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "failed cr_checks nulls checks and checksSummary and fails the forge source" '.remote.checks == null and .remote.checksSummary == null and .remote.checksOmitted == null and .remote.approval.ready == null and (.sources | map(select(.name == "forge"))[0] | .state == "failed")' "$T/log/out"
okj "failed cr_checks leaves pullRequest, diff and threads populated" '.remote.pullRequest.number == 11 and .remote.diff.files == 2 and (.remote.threads | length == 1) and .remote.unresolvedThreads == 1' "$T/log/out"

new_fx
gh_ready_fixture
STUB_GH_THREADS_JSON=$(jq -nc '[{id:"PRRT_1",isResolved:false,path:"bin/a.sh",line:1,comments:{pageInfo:{hasNextPage:false},nodes:[{author:{login:"reviewer",__typename:"User"},url:"https://github.com/acme/alpha/pull/11#discussion_r1",body:"note",createdAt:"2026-12-21T09:40:00Z"}]}}]')
put_ready_claim ENG-5 '{}'
STUB_GH_FAIL_VIEW=1
run_remote "$FX" ENG-5
ok "failed cr_view exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "failed cr_view nulls pullRequest and diff and fails the forge source" '.remote.pullRequest == null and .remote.diff == null and .remote.approval.ready == null and .remote.approval.headMatches == null and (.sources | map(select(.name == "forge"))[0] | .state == "failed")' "$T/log/out"
okj "failed cr_view leaves checks and threads populated" '.remote.checksSummary == "passing" and (.remote.checks | length == 2) and (.remote.threads | length == 1) and .remote.unresolvedThreads == 1' "$T/log/out"

new_fx
gh_ready_fixture
put_ready_claim ENG-5 '{}'
STUB_GH_MALFORMED_VIEW=1
run_remote "$FX" ENG-5
ok "malformed cr_view response still exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "malformed cr_view response nulls pullRequest and diff and fails the forge source" '.remote.pullRequest == null and .remote.diff == null and .remote.checksSummary == "passing" and (.sources | map(select(.name == "forge"))[0] | .state == "failed")' "$T/log/out"

echo "--- 6. remote timeout is a failed source, not a hang"
new_fx
gh_ready_fixture
put_ready_claim ENG-6 '{}'
PIDFILE="$T/log/sleep-pids"; : > "$PIDFILE"
start_s=$(date +%s)
STUB_GH_SLEEP=5 STUB_SLEEP_PIDFILE="$PIDFILE" FACTORY_TICKET_DETAIL_REMOTE_TIMEOUT=1 run_remote "$FX" ENG-6
end_s=$(date +%s); elapsed=$((end_s - start_s))
ok "timed-out remote read exits 0 with empty stderr in under 4 seconds" "[ $RC = 0 ] && [ ! -s '$T/log/err' ] && [ $elapsed -lt 4 ]"
check_remote_shape "remote timeout" "$T/log/out"
okj "timed-out reads give null parts, failed forge source and null ready with the forge read reason" '.remote.pullRequest == null and .remote.diff == null and .remote.checks == null and .remote.checksSummary == null and .remote.threads == null and .remote.unresolvedThreads == null and .remote.approval.ready == null and .remote.approval.reason == "the forge read could not be completed" and (.sources | map(select(.name == "forge"))[0] | .state == "failed" and .message == "forge read failed")' "$T/log/out"
ok "the sleeping gh stub actually ran (a sleep child pid was recorded)" "[ -s '$PIDFILE' ]"
LEFTOVER=0
while IFS= read -r spid; do
  [ -n "$spid" ] || continue
  kill -0 "$spid" 2>/dev/null && LEFTOVER=1
done < "$PIDFILE"
ok "ending the timed-out read ends its whole process tree, leaving no gh or sleep child behind" "[ $LEFTOVER = 0 ]"

echo "--- 6b. a TERM to the command itself ends every forge job group it started"
new_fx
gh_ready_fixture
put_ready_claim ENG-61 '{}'
PIDFILE2="$T/log/sleep-pids-term"; : > "$PIDFILE2"
STUB_GH_SLEEP=20 STUB_SLEEP_PIDFILE="$PIDFILE2" "$TD" ENG-61 --json --remote --sf "$FX" > "$T/log/out-term" 2> "$T/log/err-term" &
TERM_PID=$!
i=0
while [ ! -s "$PIDFILE2" ] && [ "$i" -lt 100 ]; do sleep 0.05; i=$((i + 1)); done
ok "the sleeping gh stub actually started before the TERM was sent" "[ -s '$PIDFILE2' ]"
kill -TERM "$TERM_PID" 2>/dev/null
j=0
while kill -0 "$TERM_PID" 2>/dev/null && [ "$j" -lt 100 ]; do sleep 0.05; j=$((j + 1)); done
ok "the command itself exits soon after a TERM" "! kill -0 '$TERM_PID' 2>/dev/null"
wait "$TERM_PID" 2>/dev/null
TERM_RC=$?
ok "a TERM to the command exits nonzero" "[ $TERM_RC != 0 ]"
LEFTOVER2=0
while IFS= read -r spid; do
  [ -n "$spid" ] || continue
  kill -0 "$spid" 2>/dev/null && LEFTOVER2=1
done < "$PIDFILE2"
ok "a TERM to the command ends the forge job's whole process tree, leaving no gh or sleep child behind" "[ $LEFTOVER2 = 0 ]"
ok "a TERM to the command still removes its own scratch directory" "[ -z \"\$(find '$T/scratchbase' -mindepth 1 -maxdepth 1 2>/dev/null)\" ]"

echo "--- 7. readiness matrix"
new_fx
gh_ready_fixture
put_ready_claim ENG-7 '{}'
run_remote "$FX" ENG-7
ok "ready case exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
check_remote_shape "ready" "$T/log/out"
okj "ready is true with null reason, awaiting-approval stage and matching head" '.remote.approval == {ready: true, reason: null, stage: "awaiting-approval", headMatches: true}' "$T/log/out"

gh_ready_fixture; put_ready_claim ENG-7 '{"stage":"dev"}'; run_remote "$FX" ENG-7
okj "wrong stage gives the claim is not waiting for approval" '.remote.approval.ready == false and .remote.approval.reason == "the claim is not waiting for approval"' "$T/log/out"

gh_ready_fixture; put_ready_claim ENG-7 '{"reviewApproved":false}'; run_remote "$FX" ENG-7
okj "unapproved review gives the code review is not recorded as approved" '.remote.approval.ready == false and .remote.approval.reason == "the code review is not recorded as approved"' "$T/log/out"

gh_ready_fixture; put_ready_claim ENG-7 '{"awaitingDiffSha":null}'; run_remote "$FX" ENG-7
okj "missing awaitingDiffSha gives the approval baseline is missing" '.remote.approval.ready == false and .remote.approval.reason == "the approval baseline is missing"' "$T/log/out"

gh_ready_fixture; put_ready_claim ENG-7 "{\"awaitingHead\":\"$HEAD2\"}"; run_remote "$FX" ENG-7
okj "moved head gives the head moved reason and headMatches false" '.remote.approval.ready == false and .remote.approval.reason == "the head moved after the approval baseline" and .remote.approval.headMatches == false' "$T/log/out"

gh_ready_fixture; gh_pr_patch '.["acme/alpha#11"].isDraft = true'; put_ready_claim ENG-7 '{}'; run_remote "$FX" ENG-7
okj "draft gives state draft and the draft reason" '.remote.pullRequest.state == "draft" and .remote.approval.ready == false and .remote.approval.reason == "the pull request is a draft"' "$T/log/out"

gh_ready_fixture; gh_pr_patch '.["acme/alpha#11"].state = "CLOSED" | .["acme/alpha#11"].mergeable = "UNKNOWN"'; put_ready_claim ENG-7 '{}'; run_remote "$FX" ENG-7
okj "a closed pull request with mergeable UNKNOWN (what GitHub really returns) still gives the closed reason, never the unknown merge state" '.remote.pullRequest.state == "closed" and .remote.approval.ready == false and .remote.approval.reason == "the pull request is closed"' "$T/log/out"

gh_ready_fixture; gh_pr_patch '.["acme/alpha#11"].state = "MERGED" | .["acme/alpha#11"].mergeable = "UNKNOWN"'; put_ready_claim ENG-7 '{}'; run_remote "$FX" ENG-7
okj "a merged pull request with mergeable UNKNOWN (what GitHub really returns) still gives the merged reason, never the unknown merge state" '.remote.pullRequest.state == "merged" and .remote.approval.ready == false and .remote.approval.reason == "the pull request is merged"' "$T/log/out"

gh_ready_fixture; gh_pr_patch '.["acme/alpha#11"].state = "MERGED" | .["acme/alpha#11"].mergeable = "UNKNOWN"'; put_ready_claim ENG-7 '{"stage":"dev"}'; run_remote "$FX" ENG-7
okj "a claim in another stage with a merged, mergeable-UNKNOWN pull request still gets the stage reason, never null" '.remote.approval.ready == false and .remote.approval.reason == "the claim is not waiting for approval"' "$T/log/out"

gh_ready_fixture; gh_pr_patch '.["acme/alpha#11"].statusCheckRollup = [{"name":"build","conclusion":"FAILURE","status":"COMPLETED","startedAt":"2026-12-21T09:30:00Z"}]'; put_ready_claim ENG-7 '{}'; run_remote "$FX" ENG-7
okj "failing checks give checks are failing" '.remote.checksSummary == "failing" and .remote.approval.ready == false and .remote.approval.reason == "checks are failing"' "$T/log/out"

gh_ready_fixture; gh_pr_patch '.["acme/alpha#11"].statusCheckRollup = [{"name":"build","conclusion":null,"status":"IN_PROGRESS","startedAt":"2026-12-21T09:30:00Z"}]'; put_ready_claim ENG-7 '{}'; run_remote "$FX" ENG-7
okj "pending checks give checks have not finished" '.remote.checksSummary == "pending" and .remote.approval.ready == false and .remote.approval.reason == "checks have not finished"' "$T/log/out"

gh_ready_fixture; gh_pr_patch '.["acme/alpha#11"].statusCheckRollup = []'; put_ready_claim ENG-7 '{}'; run_remote "$FX" ENG-7
okj "no checks give checksSummary none and no checks have reported" '.remote.checks == [] and .remote.checksSummary == "none" and .remote.approval.ready == false and .remote.approval.reason == "no checks have reported"' "$T/log/out"

gh_ready_fixture; STUB_GH_THREADS_JSON=$(jq -nc '[{id:"PRRT_1",isResolved:false,path:"bin/a.sh",line:1,comments:{pageInfo:{hasNextPage:false},nodes:[{author:{login:"reviewer",__typename:"User"},url:"https://github.com/acme/alpha/pull/11#discussion_r1",body:"note",createdAt:"2026-12-21T09:40:00Z"}]}}]'); put_ready_claim ENG-7 '{}'; run_remote "$FX" ENG-7
okj "one unresolved thread gives review threads are unresolved" '.remote.unresolvedThreads == 1 and .remote.approval.ready == false and .remote.approval.reason == "review threads are unresolved"' "$T/log/out"

gh_ready_fixture; gh_pr_patch '.["acme/alpha#11"].labels = [{"name":"merge-approved"}]'; put_ready_claim ENG-7 '{}'; run_remote "$FX" ENG-7
okj "approval label already present gives approvalLabel true and already approved" '.remote.pullRequest.approvalLabel == true and .remote.approval.ready == false and .remote.approval.reason == "already approved"' "$T/log/out"

gh_ready_fixture; put_ready_claim ENG-7 '{}'; gh_pr_patch '.["acme/alpha#11"].isDraft = true | .["acme/alpha#11"].headRefOid = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"'; run_remote "$FX" ENG-7
okj "the readiness reasons follow the documented order (draft before head moved)" '.remote.approval.reason == "the pull request is a draft"' "$T/log/out"

new_fx
: > "$STUB_LOG"
mk_claim alpha ENG-8 '{"issue":"ENG-8","repo":"acme/alpha","stage":"awaiting-approval","reviewApproved":true,"awaitingDiffSha":"diff-sha-1"}'
run_remote "$FX" ENG-8
ok "missing prNumber exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
check_remote_shape "no pull request" "$T/log/out"
okj "missing prNumber gives no pull request reason, null remote parts and no-pull-request forge row" '.remote.pullRequest == null and .remote.diff == null and .remote.checks == null and .remote.checksSummary == null and .remote.threads == null and .remote.unresolvedThreads == null and .remote.approval == {ready: false, reason: "no pull request on the claim", stage: "awaiting-approval", headMatches: null} and (.sources | map(select(.name == "forge"))[0] | .state == "not-requested" and .readAt == null and .message == "no pull request")' "$T/log/out"
ok "missing prNumber makes no forge call" "! grep -Eq '^(gh|glab) ' '$STUB_LOG'"

echo "--- 7b. merge gate check rules, conflicts and standing changes-requested reviews"
new_fx
gh_ready_fixture
gh_pr_patch '.["acme/alpha#11"].statusCheckRollup += [
  {"name":"macOS report","conclusion":"SKIPPED","status":"COMPLETED","startedAt":"2026-12-21T09:32:00Z"},
  {"name":"neutral report","conclusion":"NEUTRAL","status":"COMPLETED","startedAt":"2026-12-21T09:33:00Z"}
]'
put_ready_claim ENG-12 '{}'
run_remote "$FX" ENG-12
ok "skipped and neutral non-required checks exit 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "skipped and neutral non-required checks leave ready true with checksSummary passing" '.remote.approval == {ready: true, reason: null, stage: "awaiting-approval", headMatches: true} and .remote.checksSummary == "passing"' "$T/log/out"
okj "the displayed checks still list the skipped and neutral runs as other" '([.remote.checks[] | select(.name == "macOS report" and .state == "other")] | length) == 1 and ([.remote.checks[] | select(.name == "neutral report" and .state == "other")] | length) == 1' "$T/log/out"
# shellcheck disable=SC2034 # referenced by the ok assertion below
SKIPPED_CHECKS=$(normalized_checks)
ok "lib.sh checks_ok agrees the skipped and neutral case is green" "[ \"\$(lib_checks_green \"\$SKIPPED_CHECKS\")\" = green ]"

new_fx
gh_ready_fixture
gh_pr_patch '.["acme/alpha#11"].statusCheckRollup = [
  {"name":"build","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-12-21T09:30:00Z"},
  {"name":"test","conclusion":"SKIPPED","status":"COMPLETED","startedAt":"2026-12-21T09:31:00Z"}
]'
put_ready_claim ENG-12 '{}'
run_remote "$FX" ENG-12
okj "a required skipped check is finished and not ready, never reported as pending" '.remote.checksSummary == "failing" and .remote.approval.ready == false and .remote.approval.reason == "checks are failing"' "$T/log/out"

new_fx
set_checks_config '^(build|test|PR title)$' 3
gh_ready_fixture
gh_pr_patch '.["acme/alpha#11"].statusCheckRollup = [
  {"name":"build","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-12-21T09:30:00Z"},
  {"name":"test","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-12-21T09:31:00Z"},
  {"name":"PR title","conclusion":"CANCELLED","status":"COMPLETED","startedAt":"2026-12-21T10:00:00Z"},
  {"name":"PR title","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-12-21T10:05:00Z"}
]'
put_ready_claim ENG-12 '{}'
run_remote "$FX" ENG-12
ok "superseded cancelled run exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "a cancelled run superseded by a newer success of the same name is ready and passing" '.remote.checksSummary == "passing" and .remote.approval.ready == true and .remote.approval.reason == null' "$T/log/out"
# shellcheck disable=SC2034 # referenced by the ok assertion below
SUPERSEDED_CHECKS=$(normalized_checks)
ok "lib.sh checks_ok agrees the superseded cancelled case is green" "[ \"\$(lib_checks_green \"\$SUPERSEDED_CHECKS\")\" = green ]"

new_fx
set_checks_config '^(build|test|PR title)$' 3
gh_ready_fixture
gh_pr_patch '.["acme/alpha#11"].statusCheckRollup = [
  {"name":"build","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-12-21T09:30:00Z"},
  {"name":"test","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-12-21T09:31:00Z"},
  {"name":"PR title","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-12-21T10:00:00Z"},
  {"name":"PR title","conclusion":"FAILURE","status":"COMPLETED","startedAt":"2026-12-21T10:05:00Z"}
]'
put_ready_claim ENG-12 '{}'
run_remote "$FX" ENG-12
okj "a newer failure after an older pass gives failing and not ready" '.remote.checksSummary == "failing" and .remote.approval.ready == false and .remote.approval.reason == "checks are failing"' "$T/log/out"
# shellcheck disable=SC2034 # referenced by the ok assertion below
NEWER_FAIL_CHECKS=$(normalized_checks)
ok "lib.sh checks_ok agrees the newer failure case is not green" "[ \"\$(lib_checks_green \"\$NEWER_FAIL_CHECKS\")\" = notgreen ]"

new_fx
gh_ready_fixture
gh_pr_patch '.["acme/alpha#11"].statusCheckRollup = [
  {"name":"build","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-12-21T09:30:00Z"}
]'
put_ready_claim ENG-12 '{}'
run_remote "$FX" ENG-12
okj "too few required checks reported gives pending and checks have not finished" '.remote.checksSummary == "pending" and .remote.approval.ready == false and .remote.approval.reason == "checks have not finished"' "$T/log/out"
# shellcheck disable=SC2034 # referenced by the ok assertion below
SHORT_CHECKS=$(normalized_checks)
ok "lib.sh checks_ok agrees the shortfall is not green" "[ \"\$(lib_checks_green \"\$SHORT_CHECKS\")\" = notgreen ]"

new_fx
gh_ready_fixture
gh_pr_patch '.["acme/alpha#11"].statusCheckRollup = [
  {"name":"macOS report","conclusion":"SUCCESS","status":"COMPLETED","startedAt":"2026-12-21T09:30:00Z"}
]'
put_ready_claim ENG-12 '{}'
run_remote "$FX" ENG-12
okj "checks that match no required name give summary none and no checks have reported" '.remote.checksSummary == "none" and .remote.approval.ready == false and .remote.approval.reason == "no checks have reported"' "$T/log/out"

new_fx
set_checks_config '' ''
gh_ready_fixture
put_ready_claim ENG-12 '{}'
run_remote "$FX" ENG-12
okj "no checksRe configuration is not ready, matching bin/merge.sh config refusal" '.remote.approval.ready == false and .remote.approval.reason == "the repository check configuration is missing or invalid" and .remote.checksSummary == null and (.remote.checks | length) == 2' "$T/log/out"

new_fx
set_checks_config '^(build' 2
gh_ready_fixture
put_ready_claim ENG-12 '{}'
run_remote "$FX" ENG-12
ok "an invalid checksRe still exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "a failed evaluation of an invalid checksRe never reads as no checks: checksSummary is null with the configuration reason, and checks still list what was read" '.remote.checksSummary == null and .remote.approval.ready == false and .remote.approval.reason == "the repository check configuration is missing or invalid" and (.remote.checks | length) == 2' "$T/log/out"

new_fx
gh_ready_fixture
put_ready_claim ENG-13 '{}'
BINCOPY="$T/bin-no-checks"
rm -rf "$BINCOPY"; cp -R "$D/bin" "$BINCOPY"; rm -f "$BINCOPY/checks.sh"
"$BINCOPY/ticket-detail.sh" ENG-13 --json --remote --sf "$FX" > "$T/log/out" 2> "$T/log/err"
RC=$?
ok "a missing bin/checks.sh still exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "a missing bin/checks.sh helper gives ready null, checksSummary null and a failed forge source, never no checks have reported" '.remote.approval.ready == null and .remote.approval.reason == "the forge read could not be completed" and .remote.checksSummary == null and (.remote.checks | length) == 2 and (.sources | map(select(.name == "forge"))[0] | .state == "failed" and .message == "forge read failed")' "$T/log/out"

new_fx
set_checks_config '^(build|test)$' ''
gh_ready_fixture
put_ready_claim ENG-12 '{}'
run_remote "$FX" ENG-12
okj "no requiredCheckCount uses the merge.sh default of two required names" '.remote.checksSummary == "passing" and .remote.approval.ready == true' "$T/log/out"

new_fx
gh_ready_fixture
gh_pr_patch '.["acme/alpha#11"].mergeStateStatus = "DIRTY"'
put_ready_claim ENG-12 '{}'
run_remote "$FX" ENG-12
okj "merge conflicts give ready false with its own fixed reason" '.remote.approval.ready == false and .remote.approval.reason == "the pull request has merge conflicts"' "$T/log/out"

new_fx
gh_ready_fixture
gh_pr_patch '.["acme/alpha#11"].mergeable = "UNKNOWN"'
put_ready_claim ENG-12 '{}'
run_remote "$FX" ENG-12
okj "an unknown merge state gives ready null, never ready" '.remote.approval.ready == null and .remote.approval.reason == "the pull request merge state is unknown"' "$T/log/out"

new_fx
gh_ready_fixture
STUB_GH_REVIEWS_JSON='[{"user":{"login":"reviewer"},"state":"CHANGES_REQUESTED","submitted_at":"2026-12-21T09:40:00Z"}]'
put_ready_claim ENG-12 '{}'
run_remote "$FX" ENG-12
okj "a standing changes-requested review gives ready false with its own fixed reason" '.remote.approval.ready == false and .remote.approval.reason == "changes were requested on the pull request"' "$T/log/out"

new_fx
gh_ready_fixture
STUB_GH_REVIEWS_JSON='[{"user":{"login":"factory-bot"},"state":"CHANGES_REQUESTED","submitted_at":"2026-12-21T09:40:00Z"}]'
put_ready_claim ENG-12 '{}'
run_remote "$FX" ENG-12
okj "the factory account's own changes-requested review does not block ready" '.remote.approval.ready == true and .remote.approval.reason == null' "$T/log/out"

new_fx
gh_ready_fixture
STUB_GH_REVIEWS_JSON='[{"user":{"login":"reviewer"},"state":"CHANGES_REQUESTED","submitted_at":"2026-12-21T09:40:00Z"}]'
STUB_GH_FAIL_WHOAMI=1
put_ready_claim ENG-12 '{}'
run_remote "$FX" ENG-12
okj "an unreadable whoami with a changes-requested review gives ready null and failed forge source" '.remote.approval.ready == null and .remote.approval.reason == "the forge read could not be completed" and (.sources | map(select(.name == "forge"))[0] | .state == "failed")' "$T/log/out"

new_fx
gh_ready_fixture
STUB_GH_FAIL_REVIEWS=1
put_ready_claim ENG-12 '{}'
run_remote "$FX" ENG-12
okj "an unreadable review list gives ready null, never ready" '.remote.approval.ready == null and .remote.approval.reason == "the forge read could not be completed" and (.sources | map(select(.name == "forge"))[0] | .state == "failed")' "$T/log/out"

echo "--- 8. GitLab repository reads through glab"
new_fx
STUB_GLAB_FILES_JSON='[{"old_path":"bin/a.sh","new_path":"bin/a.sh","diff":"@@ -0,0 +1,2 @@\n+one\n+two\n"},{"old_path":"bin/b.sh","new_path":"bin/b.sh","diff":"@@ -1 +0,0 @@\n-gone\n"}]'
STUB_GLAB_JOBS_JSON='[{"name":"build","status":"success","started_at":"2026-01-02T00:05:00Z","created_at":"2026-01-02T00:00:00Z"},{"name":"test","status":"success","started_at":"2026-01-02T00:04:00Z","created_at":"2026-01-02T00:00:00Z"}]'
STUB_GLAB_DISCUSSIONS_JSON='[{"id":"d1","notes":[{"id":501,"resolvable":true,"resolved":false,"author":{"id":201,"username":"factory-bot"},"position":{"new_path":"bin/a.sh","new_line":5},"body":"Please fix /home/alice/secret in this line","created_at":"2026-01-02T00:00:00Z"}]},{"id":"d2","notes":[{"id":502,"resolvable":true,"resolved":true,"author":{"id":202,"username":"alice-bot"},"position":{"new_path":"bin/b.sh","new_line":9},"body":"resolved one","created_at":"2026-01-01T00:00:00Z"}]}]'
mk_claim gitlab-app ENG-30 '{"issue":"ENG-30","repo":"https://gitlab.example.com/group/proj","stage":"dev","prNumber":30}'
: > "$STUB_LOG"
run_remote "$FX" ENG-30
ok "GitLab remote run exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
check_remote_shape "gitlab" "$T/log/out"
okj "GitLab pullRequest carries the merge request url, state, head and approval label" '.remote.pullRequest | .number == 30 and .url == "https://gitlab.example.com/group/proj/-/merge_requests/30" and .state == "open" and .headSha == "cafebabe1234567890cafebabe1234567890cafe" and .headShaShort == "cafebabe1234" and .approvalLabel == false' "$T/log/out"
okj "GitLab diff counts come from the diffs endpoint" '.remote.diff == {files: 2, additions: 2, deletions: 1}' "$T/log/out"
okj "GitLab checks come from the head pipeline jobs" '.remote.checksSummary == "passing" and .remote.checks[0].name == "build" and .remote.checks[0].state == "pass" and .remote.checks[0].at == "2026-01-02T00:05:00Z"' "$T/log/out"
okj "GitLab thread carries the built note link, bot flag, cleaned body and only unresolved threads" '.remote.threads | length == 1' "$T/log/out"
okj "GitLab thread fields match the fixture" '.remote.threads[0] | .id == "d1" and .author == "factory-bot" and .authorIsBot == true and .path == "bin/a.sh" and .line == 5 and .body == "Please fix [path] in this line" and .bodyShortened == false and .replyCount == 0 and .repliesOk == true and .url == "https://gitlab.example.com/group/proj/-/merge_requests/30#note_501"' "$T/log/out"
okj "GitLab unresolvedThreads is 1 and the forge source is ok" '.remote.unresolvedThreads == 1 and (.sources | map(select(.name == "forge"))[0] | .state == "ok")' "$T/log/out"
ok "GitLab run calls glab and never gh" "grep -q '^glab api projects/group%2Fproj/merge_requests/30 ' '$STUB_LOG' && grep -q '^glab api projects/group%2Fproj/merge_requests/30/discussions' '$STUB_LOG' && ! grep -q '^gh ' '$STUB_LOG'"
ok "GitLab run makes no unexpected stub call" "! grep -q '^UNEXPECTED' '$STUB_LOG'"

new_fx
GITLAB_HEAD="cafebabe1234567890cafebabe1234567890cafe"
STUB_GLAB_JOBS_JSON='[{"name":"build","status":"success","started_at":"2026-01-02T00:05:00Z","created_at":"2026-01-02T00:00:00Z"},{"name":"test","status":"success","started_at":"2026-01-02T00:04:00Z","created_at":"2026-01-02T00:00:00Z"},{"name":"macOS report","status":"manual","started_at":"2026-01-02T00:03:00Z","created_at":"2026-01-02T00:00:00Z"},{"name":"docs job","status":"skipped","started_at":"2026-01-02T00:02:00Z","created_at":"2026-01-02T00:00:00Z"}]'
mk_claim gitlab-app ENG-31 '{"issue":"ENG-31","repo":"https://gitlab.example.com/group/proj","stage":"awaiting-approval","prNumber":30,"reviewApproved":true,"awaitingDiffSha":"diff-sha-1","awaitingHead":"'"$GITLAB_HEAD"'"}'
run_remote "$FX" ENG-31
ok "GitLab skipped and manual non-required jobs exit 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "GitLab manual and skipped non-required jobs leave ready true and checksSummary passing" '.remote.approval.ready == true and .remote.approval.reason == null and .remote.checksSummary == "passing" and ([.remote.checks[] | select(.name == "macOS report" and .state == "other")] | length) == 1 and ([.remote.checks[] | select(.name == "docs job" and .state == "other")] | length) == 1' "$T/log/out"
ok "GitLab run reads whoami and reviews through glab only" "grep -q '^glab api user --hostname gitlab.example.com' '$STUB_LOG' && ! grep -q '^gh ' '$STUB_LOG'"

new_fx
STUB_GLAB_JOBS_JSON='[{"name":"build","status":"success","started_at":"2026-01-02T00:05:00Z","created_at":"2026-01-02T00:00:00Z"},{"name":"test","status":"manual","started_at":"2026-01-02T00:04:00Z","created_at":"2026-01-02T00:00:00Z"}]'
mk_claim gitlab-app ENG-32 '{"issue":"ENG-32","repo":"https://gitlab.example.com/group/proj","stage":"awaiting-approval","prNumber":30,"reviewApproved":true,"awaitingDiffSha":"diff-sha-1","awaitingHead":"'"$GITLAB_HEAD"'"}'
run_remote "$FX" ENG-32
okj "a GitLab required manual job is finished, failing and never pending" '.remote.checksSummary == "failing" and .remote.approval.ready == false and .remote.approval.reason == "checks are failing"' "$T/log/out"

echo "--- 8b. GitLab, more than 50 jobs with fractional-second timestamps are capped and sorted by real time, not insertion order"
new_fx
PADDING=$(jq -nc '[range(0;53) | {name: ("job" + (. | tostring)), status: "success",
  started_at: ("2026-01-02T00:00:10." + ((999999 - .) | tostring | (("000000") as $z | $z[0:6 - length] + .)) + "Z"),
  created_at: "2026-01-02T00:00:00Z"}]')
STUB_GLAB_JOBS_JSON=$(printf '%s' "$PADDING" | jq -c '. + [
  {name:"build", status:"success", started_at:"2026-01-02T00:00:20.500000Z", created_at:"2026-01-02T00:00:00Z"},
  {name:"test", status:"success", started_at:"2026-01-02T00:00:21.500000Z", created_at:"2026-01-02T00:00:00Z"}
]')
mk_claim gitlab-app ENG-33 '{"issue":"ENG-33","repo":"https://gitlab.example.com/group/proj","stage":"dev","prNumber":30}'
run_remote "$FX" ENG-33
ok "55 fractional-second jobs exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "exactly 50 checks are shown with 5 omitted" '(.remote.checks | length) == 50 and .remote.checksOmitted == 5' "$T/log/out"
okj "none of the shown check times keep a fractional part" '.remote.checks | all(.[]; (.at | contains(".") | not))' "$T/log/out"
okj "the 48 chronologically newest padding jobs plus build and test are kept, by real time, not insertion order" \
  '([.remote.checks[].name]) as $n | ($n | index("build")) != null and ($n | index("test")) != null and ($n | index("job0")) != null and ($n | index("job47")) != null and ($n | index("job48")) == null and ($n | index("job52")) == null' "$T/log/out"
okj "checksSummary stays passing with both required names finished" '.remote.checksSummary == "passing"' "$T/log/out"

echo "--- 9. privacy and limits"
new_fx
gh_ready_fixture
LONG_BODY=$(jq -rn '("first\nsecond\tline /Users/bob/secret/file.txt " + ("x" * 4000))')
LONG_AUTHOR=$(jq -rn '"a" * 100')
LONG_PATH=$(jq -rn '"/home/alice/secret " + ("p" * 400)')
STUB_GH_THREADS_JSON=$(jq -nc --arg body "$LONG_BODY" --arg author "$LONG_AUTHOR" --arg path "$LONG_PATH" '[
  {id: "PRRT_P", isResolved: false, path: $path, line: 3,
   comments: {pageInfo: {hasNextPage: false}, nodes: [
     {author: {login: $author, __typename: "User"}, url: "http://insecure.example/comment", body: $body, createdAt: "2026-12-21T09:40:00Z"}
   ]}}
]')
put_ready_claim ENG-9 '{"stage":"dev"}'
run_remote "$FX" ENG-9
ok "privacy fixture exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "the body is cleaned, redacted, cut to 1000 characters and bodyShortened is true" '.remote.threads[0] | (.body | length) == 1000 and .bodyShortened == true and (.body | startswith("first second line [path] ")) and (.body | contains("/Users/") | not) and (.body | test("[[:cntrl:]]") | not)' "$T/log/out"
okj "the author is cut to 64 characters" '.remote.threads[0].author | length == 64' "$T/log/out"
okj "the path is redacted and cut to 300 characters" '.remote.threads[0].path | (. | length) == 300 and startswith("[path] ") and (contains("/home/") | not)' "$T/log/out"
okj "a bogus non-https url becomes null" '.remote.threads[0].url == null' "$T/log/out"
ok "the output contains no absolute or home path" "! grep -Eq '/(Users|home|private|var|tmp)/|~/' '$T/log/out'"

echo "--- 10. read-only, scratch cleanup and no git"
new_fx
gh_ready_fixture
STUB_GH_THREADS_JSON=$(jq -nc '[{id:"PRRT_1",isResolved:false,path:"bin/a.sh",line:1,comments:{pageInfo:{hasNextPage:false},nodes:[{author:{login:"reviewer",__typename:"User"},url:"https://github.com/acme/alpha/pull/11#discussion_r1",body:"note",createdAt:"2026-12-21T09:40:00Z"}]}}]')
put_ready_claim ENG-10 '{}'
: > "$STUB_LOG"
before_fx=$(snapshot "$FX")
before_home=$(snapshot "$HOME")
run_remote "$FX" ENG-10
after_fx=$(snapshot "$FX")
after_home=$(snapshot "$HOME")
ok "read-only run exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
ok "fixture tree is byte-identical before and after" "[ '$before_fx' = '$after_fx' ]"
ok "HOME is byte-identical before and after" "[ '$before_home' = '$after_home' ]"
ok "scratch directories and temp files are removed on exit" "[ -z \"\$(find '$T/scratchbase' -mindepth 1 -maxdepth 1 2>/dev/null)\" ]"
ok "no git call is made" "! grep -q '^git ' '$STUB_LOG'"
ok "only read-only forge calls are made and no write command appears" "grep -q '^gh pr view 11 -R acme/alpha --json ' '$STUB_LOG' && grep -q '^gh api graphql ' '$STUB_LOG' && ! grep -Eq '^gh (pr (merge|comment|create|edit|update-branch|review)|label|issue)|^gh api .*mutation|^glab api .* -X ' '$STUB_LOG'"
ok "no unexpected stub call happened" "! grep -q '^UNEXPECTED' '$STUB_LOG'"

echo "--- 11. plain --json keeps the old output and adds remote null and forge not-requested"
new_fx
gh_ready_fixture
put_ready_claim ENG-11 '{"stage":"dev"}'
: > "$STUB_LOG"
run_plain "$FX" ENG-11
ok "plain --json exits 0 with empty stderr" "[ $RC = 0 ] && [ ! -s '$T/log/err' ]"
okj "plain --json has the full top-level key set and remote is null" 'keys == ["error","generatedAt","issue","kind","remote","repository","review","schemaVersion","sessionHistory","sessions","sessionsOmitted","sources","stage"] and .remote == null' "$T/log/out"
okj "plain --json keeps the local fields" '.issue == "ENG-11" and .repository == "alpha" and .stage == "dev" and .sessions == [] and .review == null and .error == null and .schemaVersion == 1' "$T/log/out"
okj "plain --json has four source rows with forge not-requested and message not requested" '.sources | map(.name) == ["factory-files","factory-log","orca","forge"] and (map(select(.name == "forge"))[0] | .state == "not-requested" and .readAt == null and .message == "not requested")' "$T/log/out"
ok "plain --json makes no gh, glab, orca or git call" "! grep -Eq '^(gh|glab|orca|git) ' '$STUB_LOG'"

echo "--- 12. contract document and status feature flag"
DOC="$D/docs/TICKET-DETAIL-JSON.md"
EM_DASH=$(printf '\342\200\224')
EN_DASH=$(printf '\342\200\223')
ok "contract document exists" "[ -f '$DOC' ]"
ok "contract document has no em dash" "! grep -Fq '$EM_DASH' '$DOC'"
ok "contract document has no en dash" "! grep -Fq '$EN_DASH' '$DOC'"
ok "contract document documents --remote and the new limits and reasons" "for s in '--remote' 'remote.pullRequest' 'remote.diff' 'remote.checks' 'remote.threads' 'remote.approval' 'the forge read could not be completed' 'the pull request merge state is unknown' 'no pull request on the claim' 'the claim is not waiting for approval' 'the code review is not recorded as approved' 'the approval baseline is missing' 'the pull request is merged' 'the pull request is closed' 'the pull request is a draft' 'the head moved after the approval baseline' 'the pull request has merge conflicts' 'changes were requested on the pull request' 'the repository check configuration is missing or invalid' 'checks are failing' 'checks have not finished' 'no checks have reported' 'review threads are unresolved' 'already approved' 'FACTORY_TICKET_DETAIL_REMOTE_TIMEOUT' 'forge read failed' 'no pull request' 'not requested' '1000' '50' 'ticket-detail-remote' 'base branch' 'needs-human' 'bin/merge.sh'; do grep -Fq -- \"\$s\" '$DOC' || exit 1; done"
ok "status contract documents the two feature flags" "grep -Fq 'ticket-detail-remote' '$D/docs/STATUS-JSON.md'"
ok "contract example JSON is valid and has remote" "sed -n '/^Remote mode example/,\$p' '$DOC' | sed -n '/^\`\`\`json\$/,/^\`\`\`\$/p' | sed '1d;\$d' | jq -e '.schemaVersion == 1 and .remote.approval.ready == false' >/dev/null"

echo
echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
