#!/bin/bash
# shellcheck disable=SC2034
# tests/merge-lib.sh [not a suite; sourced by tests/merge-*-suite.sh]
# Shared stubs, fixture, assertions and helpers for the merge suite files. Each suite sets D to the repository root
# and sources this file, so every tests/merge-*-suite.sh file can run on its own.
T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-merge-suite.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
. "$(dirname "$0")/portable.sh" || exit 2
mkdir -p "$T/home" "$T/stub" "$T/co"; export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin"
SF="$HOME/.orca/software-factory"; pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
JQEXPR=""; _prev=""
for _a in "$@"; do [ "$_prev" = "--jq" ] && JQEXPR="$_a"; _prev="$_a"; done
gh_head() {
  local n
  if [ -n "${STUB_HEAD_MOVE_AFTER:-}" ] || [ -n "${STUB_HEAD_FAIL_N:-}" ]; then
    n=$(cat "$STUB_HEAD_COUNTER" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$STUB_HEAD_COUNTER"
    if [ -n "${STUB_HEAD_MOVE_AFTER:-}" ] && [ "$n" -gt "$STUB_HEAD_MOVE_AFTER" ] && [ "${STUB_HEAD_MOVED_TO+x}" = x ]; then printf '%s\n' "$STUB_HEAD_MOVED_TO"; return 0; fi
    if [ -n "${STUB_HEAD_FAIL_N:-}" ] && [ "$n" = "$STUB_HEAD_FAIL_N" ]; then echo "stub head read failure" >&2; return 1; fi
  fi
  if [ -f "$STUB_HEAD_FILE" ]; then cat "$STUB_HEAD_FILE"; else echo abc123; fi
}
gh_diff() { if [ "${1:-same}" = changed ]; then printf 'diff --git a c\n'; else printf 'diff --git a b\n'; fi; }
gh_stderr_noise() { [ "${STUB_GH_STDERR_NOISE:-0}" = 1 ] && echo "hint: gh 2.108 detected an AI agent" >&2; return 0; }
gh_collide() { printf 'diff --git a/f.py b/f.py\n--- a/f.py\n+++ b/f.py\n@@ -%s,7 +%s,7 @@ %s\n context1\n context2\n context3\n-enabled = False\n+enabled = True\n context4\n context5\n context6\n' "$1" "$1" "$2"; }
gh_shift() { gh_collide "$1" 'def one():'; }
gh_old_ref() { echo "${STUB_OLD_HEAD:-abc123}"; }
gh_base_insert_before() { printf 'diff --git a/f.py b/f.py\n--- a/f.py\n+++ b/f.py\n@@ -0,0 +1,49 @@\n'; i=1; while [ "$i" -le 49 ]; do echo "+# added line $i"; i=$((i+1)); done; }
gh_base_append_end() { printf 'diff --git a/f.py b/f.py\n--- a/f.py\n+++ b/f.py\n@@ -100,0 +101,1 @@\n+# unrelated comment\n'; }
gh_repeat_edit() { printf 'diff --git a/f.py b/f.py\n--- a/f.py\n+++ b/f.py\n@@ -5,7 +5,7 @@ def one():\n context1\n-enabled = False\n+enabled = True\n context2\n context3\n context4\n context5\n context6\n'; }
gh_base_insert_repeat_before() { printf 'diff --git a/f.py b/f.py\n--- a/f.py\n+++ b/f.py\n@@ -4,0 +5,16 @@\n+context1\n+enabled = False\n+context2\n+context3\n+context4\n+context5\n+context6\n'; i=1; while [ "$i" -le 9 ]; do echo "+# repeated block line $i"; i=$((i+1)); done; }
gh_pr74_old() { printf 'diff --git a/README.md b/README.md\n--- a/README.md\n+++ b/README.md\n@@ -27,7 +27,7 @@ See [docs/INIT.md](docs/INIT.md) for the step-by-step install and [docs/GUIDE.md\n line one\n line two\n line three\n-old label line\n+new label line\n line four\n line five\n line six\n'; }
gh_pr74_new() { printf 'diff --git a/README.md b/README.md\n--- a/README.md\n+++ b/README.md\n@@ -27,7 +27,7 @@ See [setup/INSTALL.md](setup/INSTALL.md) for the step-by-step install and [docs/\n line one\n line two\n line three\n-old label line\n+new label line\n line four\n line five\n line six\n'; }
gh_ctx_shift() { printf 'diff --git a/f.py b/f.py\n--- a/f.py\n+++ b/f.py\n@@ -%s,4 +%s,4 @@\n ctx13\n-enabled = False\n+enabled = True\n ctx14\n ctx15\n' "$1" "$1"; }
gh_base_trailing_context_insert() { printf 'diff --git a/f.py b/f.py\n--- a/f.py\n+++ b/f.py\n@@ -11,5 +11,6 @@\n-old11\n+new11a\n+new11b\n ctx12\n ctx13\n ctx14\n ctx15\n'; }
case "$*" in
  "pr merge"*)
    if [ -n "${STUB_MERGE_OUT:-}" ]; then printf '%s\n' "$STUB_MERGE_OUT" >&2; fi
    if [ "${STUB_MERGE_RC:-0}" != 0 ]; then exit "${STUB_MERGE_RC}"; fi
    echo MERGE-CALLED >> "$STUB_LOG.merge"; exit 0;;
  "pr update-branch"*)
    if [ -n "${STUB_UPDATE_OUT:-}" ]; then echo "$STUB_UPDATE_OUT"; else echo "Updated branch"; fi
    if [ -n "$STUB_UPDATE_HEAD" ]; then echo "$STUB_UPDATE_HEAD" > "$STUB_HEAD_FILE"; fi
    if [ -n "${STUB_ON_UPDATE_BRANCH:-}" ]; then "$STUB_ON_UPDATE_BRANCH"; fi
    exit "${STUB_UPDATE_RC:-0}";;
  "pr list "*) if [ -e "$STUB_LOG.merge" ]; then echo '[{"number":5,"state":"merged","title":"Test (#5)"}]'; else echo '[{"number":5,"state":"open","title":"Test (#5)"}]'; fi; exit 0;;
  *"--json isDraft"*)
    [ "${STUB_IS_DRAFT_FAIL:-0}" = 1 ] && { echo "gh: simulated draft status read failure" >&2; exit 1; }
    printf '{"isDraft":%s}\n' "${STUB_IS_DRAFT:-false}"; exit 0;;
  *"--json labels "*)
    LBL_JSON='[]'
    [ "${STUB_APPROVED:-0}" = 1 ] && LBL_JSON='["merge-approved"]'
    if [ -n "${STUB_LABELS_PRE:-}" ]; then
      LBL_JSON=$(printf '%s' "$LBL_JSON" | jq -c --argjson extra "$STUB_LABELS_PRE" '. + $extra')
    fi
    if [ -f "$STUB_LABEL_REMOVED" ]; then
      LBL_JSON=$(printf '%s' "$LBL_JSON" | jq -c --rawfile rm "$STUB_LABEL_REMOVED" 'map(select(. as $l | ($rm | split("\n") | index($l)) | not))')
    fi
    if [ -f "$STUB_LABEL_ADDED" ]; then
      LBL_JSON=$(printf '%s' "$LBL_JSON" | jq -c --rawfile add "$STUB_LABEL_ADDED" '. as $a | . + (($add | split("\n") | map(select(length>0)) | map(select(. as $x | ($a | index($x)) | not))))')
    fi
    printf '{"labels":%s}\n' "$LBL_JSON"; exit 0;;
  *"--json state "*) if [ -e "$STUB_LOG.merge" ]; then echo '{"state":"merged"}'; else echo '{"state":"open"}'; fi; exit 0;;
  *"--json state,mergeCommit"*) if [ -e "$STUB_LOG.merge" ]; then echo '{"state":"merged","mergeCommitSha":"deadbeef"}'; else echo '{"state":"open","mergeCommitSha":null}'; fi; exit 0;;
  *"--json number,title,"*) echo '{"headBranch":"factory/ENG-1","headSha":"abc123","files":[]}'; exit 0;;
  *"--json statusCheckRollup"*)
    if [ -n "${STUB_CHECKS_SEQ_DIR:-}" ] && [ -d "$STUB_CHECKS_SEQ_DIR" ]; then
      SC=$(cat "$STUB_CHECKS_SEQ_DIR/count" 2>/dev/null || echo 0); SC=$((SC+1)); echo "$SC" > "$STUB_CHECKS_SEQ_DIR/count"
      if [ -f "$STUB_CHECKS_SEQ_DIR/checks-$SC.json" ]; then cat "$STUB_CHECKS_SEQ_DIR/checks-$SC.json"; exit 0; fi
      if [ -f "$STUB_CHECKS_SEQ_DIR/checks-last.json" ]; then cat "$STUB_CHECKS_SEQ_DIR/checks-last.json"; exit 0; fi
    fi
    CC=$(cat "$STUB_CHECKS_COUNTER" 2>/dev/null || echo 0); CC=$((CC+1)); echo "$CC" > "$STUB_CHECKS_COUNTER"
    if [ -n "${STUB_CHECKS_UPDATE_MARKER:-}" ] && [ -f "$STUB_CHECKS_UPDATE_MARKER" ]; then
      UC=$(cat "${STUB_CHECKS_UPDATE_MARKER}.count" 2>/dev/null || echo 0); UC=$((UC+1)); echo "$UC" > "${STUB_CHECKS_UPDATE_MARKER}.count"
      if [ -n "${STUB_HEAD_MOVE_ON_UPDATE_CHECKS:-}" ] && [ "$UC" = "$STUB_HEAD_MOVE_ON_UPDATE_CHECKS" ] && [ "${STUB_HEAD_MOVED_TO+x}" = x ]; then printf '%s\n' "$STUB_HEAD_MOVED_TO" > "$STUB_HEAD_FILE"; fi
      if [ -n "${STUB_CHECKS_AFTER_UPDATE_PENDING:-}" ] && [ "$UC" -le "$STUB_CHECKS_AFTER_UPDATE_PENDING" ]; then
        echo '[{"name":"build","state":"pending"},{"name":"test","state":"pending"}]'; exit 0
      fi
      if [ -n "${STUB_CHECKS_AFTER_UPDATE_FAIL_FROM:-}" ] && [ "$UC" -ge "$STUB_CHECKS_AFTER_UPDATE_FAIL_FROM" ]; then
        echo '[{"name":"build","state":"fail"},{"name":"test","state":"pass"}]'; exit 0
      fi
    fi
    if [ -n "${STUB_CHECKS_QUEUED_POLLS:-}" ] && [ "$CC" -le "$STUB_CHECKS_QUEUED_POLLS" ]; then
      echo '[{"name":"build","state":"pending","queued":true},{"name":"test","state":"pending","queued":true}]'; exit 0
    fi
    if [ -n "${STUB_CHECKS_AFTER_QUEUED_JSON:-}" ] && [ -n "${STUB_CHECKS_QUEUED_POLLS:-}" ] && [ "$CC" -gt "$STUB_CHECKS_QUEUED_POLLS" ]; then
      echo "$STUB_CHECKS_AFTER_QUEUED_JSON"; exit 0
    fi
    if [ -n "${STUB_CHECKS_RED_AFTER:-}" ] && [ "$CC" -gt "$STUB_CHECKS_RED_AFTER" ]; then
      echo '[{"name":"build","state":"fail"},{"name":"test","state":"pass"}]'; exit 0
    fi
    # item 1 (round 9): STUB_CI_FAIL_N simulates a transient outage that clears on its own: the call fails outright
    # (no JSON at all, a real gh network/API error) for the first N calls (counted in a file, since each call is its
    # own process), then succeeds from call N+1 onward. 0 or unset is the original, always-succeeds behaviour.
    if [ -n "${STUB_CHECKS_FAIL_AFTER:-}" ] && [ "$CC" -gt "$STUB_CHECKS_FAIL_AFTER" ]; then
      echo "stub checks api failure" >&2; exit 1
    fi
    if [ -n "$STUB_CI_FAIL_N" ]; then
      CNT=$(cat "$STUB_CI_FAIL_COUNTER" 2>/dev/null || echo 0); CNT=$((CNT+1)); echo "$CNT" > "$STUB_CI_FAIL_COUNTER"
      if [ "$CNT" -le "$STUB_CI_FAIL_N" ]; then echo "gh: transient API error (simulated outage, call $CNT)" >&2; exit 1; fi
    fi
    gh_stderr_noise
    CJSON="$STUB_CHECKS_JSON"; [ -n "$CJSON" ] || CJSON='[{"name":"build","state":"pass"},{"name":"test","state":"pass"}]'; echo "$CJSON"; exit 0;;
  *"--json mergeStateStatus,mergeable,baseRefName,headRefOid"*)
    if [ -f "$STUB_HEAD_FILE" ]; then HN=$(cat "$STUB_HEAD_FILE"); else HN=abc123; fi
    echo '{"mergeable":"'"${STUB_MERGE_STATE_PR:-behind}"'","baseBranch":"main","headSha":"'"$HN"'"}'; exit 0;;
  "api repos/acme/test-app/branches/"*" --jq .commit.sha") echo "${STUB_BRANCH_TIP:-${STUB_NEW_MB:-newmb}}"; exit 0;;
  *"--json mergeStateStatus,mergeable"*)
    if [ -n "${STUB_MERGEABLE_COUNTER:-}" ]; then
      MCNT=$(cat "$STUB_MERGEABLE_COUNTER" 2>/dev/null || echo 0); MCNT=$((MCNT+1)); echo "$MCNT" > "$STUB_MERGEABLE_COUNTER"
      MFROM=${STUB_MERGEABLE_UNSTABLE_FROM:-1}
      if [ -n "${STUB_MERGEABLE_UNSTABLE_READS:-}" ] && [ "$MCNT" -ge "$MFROM" ] && [ "$MCNT" -lt $((MFROM + STUB_MERGEABLE_UNSTABLE_READS)) ]; then echo '{"mergeable":"unstable"}'; exit 0; fi
    fi
    echo "{\"mergeable\":\"${STUB_MERGEABLE:-clean}\"}"; exit 0;;
  *"--json baseRefName"*) echo '{"baseBranch":"main"}'; exit 0;;
  *"--json headRefOid"*)
    HSHA=$(gh_head); hrc=$?
    [ $hrc -eq 0 ] || exit 1
    echo "{\"headSha\":\"$HSHA\"}"; exit 0;;
  "api -H"*"compare/"*)
    if [[ "$*" == *"compare/${STUB_OLD_MB:-oldmb}...${STUB_NEW_MB:-newmb}"* ]]; then
      [ "${STUB_BASE_DIFF_FAIL:-0}" = 1 ] && exit 1
      [ "${STUB_BASE_DIFF_REFUSED:-0}" = 1 ] && exit 2 # bin/forge-gitlab.sh's FG_COMPARE_DIFF_REFUSED
      case "${STUB_BASE_DIFF:-}" in
        insert-before) gh_base_insert_before; exit 0;;
        insert-repeat-before) gh_base_insert_repeat_before; exit 0;;
        trailing-context-insert) gh_base_trailing_context_insert; exit 0;;
        append-end) gh_base_append_end; exit 0;;
        malformed) printf 'diff --git a/f.py b/f.py\n@@ broken header\n'; exit 0;;
        *) exit 0;;
      esac
    fi
    c="${STUB_COMPARE:-same}"
    if [ -n "$STUB_COMPARE_OLD" ] && [[ "$*" == *"...$(gh_old_ref)"* ]]; then c="$STUB_COMPARE_OLD"; fi
    if [ -n "$STUB_UPDATE_HEAD" ] && [[ "$*" == *"...$STUB_UPDATE_HEAD"* ]]; then c="${STUB_COMPARE_NEW:-$c}"; fi
    case "$c" in fail) exit 1;; empty) exit 0;; changed) gh_diff changed; exit 0;; collide-a) gh_collide 1 'def one():'; exit 0;; collide-b) gh_collide 30 'def two():'; exit 0;; shift-a) gh_shift 1; exit 0;; shift-b) gh_shift 50; exit 0;; repeat-edit) gh_repeat_edit; exit 0;; pr74-old) gh_pr74_old; exit 0;; pr74-new) gh_pr74_new; exit 0;; ctx-shift-a) gh_ctx_shift 13; exit 0;; ctx-shift-b) gh_ctx_shift 14; exit 0;; *) gh_diff same; exit 0;; esac;;
  "api repos/"*"/compare/"*"--jq .merge_base_commit.sha"*)
    [ "${STUB_MB_FAIL:-0}" = 1 ] && exit 1
    if [[ "$*" == *"...$(gh_old_ref)"* ]]; then echo "${STUB_OLD_MB:-oldmb}"; else echo "${STUB_NEW_MB:-newmb}"; fi; exit 0;;
  "api repos/"*"/compare/"*"--jq .files"*)
    [ "${STUB_BASE_FILES_FAIL:-0}" = 1 ] && exit 1
    for f in ${STUB_BASE_FILES:-}; do echo "$f"; done; exit 0;;
  "pr diff"*) gh_diff "${STUB_DIFF:-same}"; exit 0;;
  "api graphql"*)
    if [[ "$*" == *"pageInfo{hasNextPage endCursor}"* ]]; then
      n=$(cat "$STUB_THREADS_COUNTER" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$STUB_THREADS_COUNTER"
      if [ -n "${STUB_THREADS_MOVE_HEAD_ON:-}" ] && [ "$n" = "$STUB_THREADS_MOVE_HEAD_ON" ] && [ -n "${STUB_THREADS_MOVED_TO:-}" ]; then printf '%s\n' "$STUB_THREADS_MOVED_TO" > "$STUB_HEAD_FILE"; fi
      [ "${STUB_THREADS_FAIL_ALWAYS:-0}" = 1 ] && { echo "stub review thread read failure" >&2; exit 1; }
      case " ${STUB_THREADS_FAIL_ON:-} " in *" $n "*) echo "stub review thread read failure" >&2; exit 1;; esac
      case " ${STUB_THREADS_MALFORMED_ON:-} " in *" $n "*) echo 'not json'; exit 0;; esac
      turl="${STUB_THREAD_URL-https://github.com/acme/test-app/pull/5#discussion_r1}"
      if [ "${STUB_THREADS_OPEN:-0}" = 1 ] || { [ -n "${STUB_THREADS_OPEN_AFTER:-}" ] && [ "$n" -gt "$STUB_THREADS_OPEN_AFTER" ]; }; then
        jq -cn --arg id "${STUB_THREAD_ID:-PRRT_1}" --arg author "${STUB_THREAD_AUTHOR:-alice}" \
          --arg path "${STUB_THREAD_PATH:-src/app.sh}" --argjson line "${STUB_THREAD_LINE:-42}" \
          --arg url "$turl" --arg body "${STUB_THREAD_BODY:-stub thread body}" \
          '{pageInfo:{hasNextPage:false,endCursor:null},nodes:[{id:$id,isResolved:false,path:$path,line:$line,comments:{pageInfo:{hasNextPage:false},nodes:[{url:(if $url=="" then null else $url end),body:$body,author:{login:$author,__typename:"User"}}]}}]}'
      else
        printf '{"pageInfo":{"hasNextPage":false,"endCursor":null},"nodes":[]}\n'
      fi
      exit 0
    fi
    if [ -n "${STUB_UNRESOLVED_COUNTER:-}" ]; then
      uc=$(cat "$STUB_UNRESOLVED_COUNTER" 2>/dev/null || echo 0); uc=$((uc+1)); echo "$uc" > "$STUB_UNRESOLVED_COUNTER"
    else
      uc=999
    fi
    if [ -n "${STUB_UNRESOLVED_AFTER_COUNT:-}" ] && [ "$uc" -le "$STUB_UNRESOLVED_AFTER_COUNT" ]; then
      echo 0
    else
      echo "${STUB_UNRESOLVED_THREADS:-0}"
    fi
    exit 0;;
  "api repos/"*"/pulls/"*"/reviews"*"authorIsBot"*)
    # forge_github_list_reviews's own --jq filter is the only one of the two reviews readers that asks for authorIsBot.
    [ "$STUB_REVIEWS_FAIL" = 1 ] && { echo "stub reviews api failure" >&2; exit 1; }
    gh_stderr_noise
    if [ -n "$STUB_REVIEWS_JSON" ]; then printf '%s' "$STUB_REVIEWS_JSON" | jq -c '.[]'; else echo '{"author":"chatgpt-codex-connector[bot]","authorIsBot":true,"state":"COMMENTED","commitId":"abc123","submittedAt":"2026-01-01T00:00:00Z"}'; fi
    exit 0;;
  "api repos/"*"/activity"*)
    [ "$STUB_HEAD_PUSHED_FAIL" = 1 ] && { echo "stub activity api failure" >&2; exit 1; }
    gh_stderr_noise
    [ "${STUB_HEAD_PUSHED_EMPTY:-0}" = 1 ] && exit 0
    echo "${STUB_HEAD_PUSHED:-$(date -u +%FT%TZ)}"; exit 0;;
  "api repos/"*"/comments"*)
    CMCNT=$(cat "$STUB_COMMENTS_COUNTER" 2>/dev/null || echo 0); CMCNT=$((CMCNT+1)); echo "$CMCNT" > "$STUB_COMMENTS_COUNTER"
    [ "$STUB_COMMENTS_FAIL" = 1 ] && { echo "stub comments api failure" >&2; exit 1; }
    if [ -n "${STUB_COMMENTS_FAIL_ON:-}" ] && [ "$CMCNT" -ge "$STUB_COMMENTS_FAIL_ON" ]; then echo "stub comments api failure" >&2; exit 1; fi
    [ "$STUB_NOREVIEW" = 1 ] && exit 0
    echo "{\"id\":1,\"author\":\"owner\",\"authorIsBot\":false,\"body\":\"<!-- factory-review:v1 head=${STUB_REVIEW_HEAD:-abc123} diff=$(gh_diff "${STUB_REVIEW_DIFF:-same}" | shasum -a 256 | cut -c1-16) verdict=${STUB_VERDICT:-APPROVED} -->\",\"createdAt\":\"2026-01-01T00:00:00Z\"}"
    printf '%s' "${STUB_PR_COMMENTS_JSON:-[]}" | jq -c '.[]'
    exit 0;;
  "api repos/"*"/commits/"*"/status")
    reqsha="${2#*/commits/}"; reqsha="${reqsha%/status}"
    st="$STUB_MACOS_STATUS"; cnt=""
    if [ -n "${STUB_MACOS_COUNTER:-}" ]; then
      cnt=$(cat "$STUB_MACOS_COUNTER" 2>/dev/null || echo 0); cnt=$((cnt+1)); echo "$cnt" > "$STUB_MACOS_COUNTER"
      if [ -n "${STUB_MACOS_PENDING_READS:-}" ] && [ "$cnt" -le "$STUB_MACOS_PENDING_READS" ]; then st=pending; fi
      if [ -n "${STUB_MACOS_NONE_READS:-}" ] && [ "$cnt" -le "$STUB_MACOS_NONE_READS" ]; then st=""; fi
      if [ -n "${STUB_MACOS_FAIL_AFTER_READS:-}" ] && [ "$cnt" -gt "$STUB_MACOS_FAIL_AFTER_READS" ]; then st=failure; fi
      if [ -n "${STUB_MACOS_SUCCESS_AFTER_READS:-}" ] && [ "$cnt" -ge "$STUB_MACOS_SUCCESS_AFTER_READS" ]; then st=success; fi
      if [ -n "${STUB_MACOS_FAIL_FROM_READS:-}" ] && [ "$cnt" -ge "$STUB_MACOS_FAIL_FROM_READS" ]; then st=failure; fi
    fi
    lf="$HOME/.orca/software-factory/state/locks/merge-queue-test-app/owner.json"
    if [ -n "${STUB_MACOS_AGE_LOCK_AT:-}" ] && [ "$cnt" = "$STUB_MACOS_AGE_LOCK_AT" ] && [ -f "$lf" ]; then
      jq '.since="2020-01-01T00:00:00Z"' "$lf" > "$lf.tmp" && mv "$lf.tmp" "$lf"
    fi
    if [ -n "${STUB_MACOS_LOCK_SEEN:-}" ] && [ "$cnt" = "${STUB_MACOS_LOCK_SEEN_AT:-0}" ] && [ -f "$lf" ]; then
      jq -r .since "$lf" > "$STUB_MACOS_LOCK_SEEN"
    fi
    clf="$HOME/.orca/software-factory/state/locks/claim-test-app-ENG-1/owner.json"
    if [ -n "${STUB_MACOS_AGE_CLAIM_LOCK_AT:-}" ] && [ "$cnt" = "$STUB_MACOS_AGE_CLAIM_LOCK_AT" ] && [ -f "$clf" ]; then
      jq '.since="2020-01-01T00:00:00Z"' "$clf" > "$clf.tmp" && mv "$clf.tmp" "$clf"
    fi
    if [ -n "${STUB_MACOS_CLAIM_LOCK_SEEN:-}" ] && [ "$cnt" = "${STUB_MACOS_CLAIM_LOCK_SEEN_AT:-0}" ] && [ -f "$clf" ]; then
      jq -r .since "$clf" > "$STUB_MACOS_CLAIM_LOCK_SEEN"
    fi
    if [ -n "${STUB_MACOS_MOVE_HEAD:-}" ] && [ "$cnt" = "${STUB_MACOS_MOVE_AFTER:-1}" ]; then echo "$STUB_MACOS_MOVE_HEAD" > "$STUB_HEAD_FILE"; fi
    url="${STUB_MACOS_TARGET_URL:-}"
    if [ -n "${STUB_MACOS_URL_SWITCH_AFTER:-}" ] && [ -n "$cnt" ] && [ "$cnt" -gt "$STUB_MACOS_URL_SWITCH_AFTER" ]; then url="${STUB_MACOS_REPLACEMENT_URL:-$url}"; fi
    if [ -n "$url" ] && [ -n "${STUB_MACOS_URL_AFTER_READS:-}" ] && [ -n "$cnt" ] && [ "$cnt" -le "$STUB_MACOS_URL_AFTER_READS" ]; then url=""; fi
    ctxs='[]'
    if [ -n "$st" ] && [ "$reqsha" = "${STUB_MACOS_STATUS_SHA:-abc123}" ]; then
      ctxs=$(jq -cn --arg c "${STUB_MACOS_CONTEXT:-tests macOS}" --arg s "$st" --arg u "$url" '[{context:$c,state:$s,target_url:(if $u=="" then null else $u end)}]')
    fi
    printf '{"state":"pending","statuses":%s}\n' "$ctxs"; exit 0;;
  "api repos/acme/test-app/actions/runs?head_sha="*" --paginate --jq "*)
    sha=${2#*head_sha=}; sha=${sha%%&*}
    if [ -n "${STUB_ACTIONS_DIR:-}" ]; then
      [ -f "$STUB_ACTIONS_DIR/runs-$sha.fail" ] && { echo "stub commit runs failure" >&2; exit 1; }
      if [ -f "$STUB_ACTIONS_DIR/runs-$sha.raw" ]; then
        if [ -n "$JQEXPR" ]; then jq -c "$JQEXPR" < "$STUB_ACTIONS_DIR/runs-$sha.raw"; else cat "$STUB_ACTIONS_DIR/runs-$sha.raw"; fi
        exit $?
      fi
    fi
    exit 0;;
  "api repos/acme/test-app/actions/runs/"*"/jobs?per_page=100 --paginate --jq "*)
    rest=${2#repos/acme/test-app/actions/runs/}; rid=${rest%%/jobs*}
    if [ -n "${STUB_ACTIONS_DIR:-}" ]; then
      [ -f "$STUB_ACTIONS_DIR/run-jobs-$rid.fail" ] && { echo "stub run jobs failure" >&2; exit 1; }
      if [ -n "${STUB_RUN_JOBS_SEQ:-}" ]; then
        n=$(cat "$STUB_ACTIONS_DIR/run-jobs-$rid.count" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$STUB_ACTIONS_DIR/run-jobs-$rid.count"
        f="$STUB_ACTIONS_DIR/run-jobs-$rid-$n.raw"; [ -f "$f" ] || f="$STUB_ACTIONS_DIR/run-jobs-$rid.raw"
        if [ -f "$f" ]; then
          if [ -n "$JQEXPR" ]; then jq -c "$JQEXPR" < "$f"; else cat "$f"; fi
          exit $?
        fi
      elif [ -f "$STUB_ACTIONS_DIR/run-jobs-$rid.raw" ]; then
        if [ -n "$JQEXPR" ]; then jq -c "$JQEXPR" < "$STUB_ACTIONS_DIR/run-jobs-$rid.raw"; else cat "$STUB_ACTIONS_DIR/run-jobs-$rid.raw"; fi
        exit $?
      fi
    fi
    exit 0;;
  "api --allow-escape-sequences repos/acme/test-app/actions/jobs/"*"/logs")
    ep=""; for _arg in "$@"; do case "$_arg" in repos/acme/test-app/actions/jobs/*/logs) ep=$_arg;; esac; done
    rest=${ep#repos/acme/test-app/actions/jobs/}; jid=${rest%/logs}
    if [ -n "${STUB_ACTIONS_DIR:-}" ]; then
      [ -f "$STUB_ACTIONS_DIR/job-log-$jid.fail" ] && { echo "stub job log failure" >&2; exit 1; }
      if [ -f "$STUB_ACTIONS_DIR/job-log-$jid.txt" ]; then cat "$STUB_ACTIONS_DIR/job-log-$jid.txt"; exit 0; fi
    fi
    [ "${STUB_JOB_LOG_UNREADABLE:-0}" = 1 ] && { echo "stub job log failure" >&2; exit 1; }
    exit 0;;
  "api repos/acme/test-app/actions/jobs/"*"/logs")
    ep=""; for _arg in "$@"; do case "$_arg" in repos/acme/test-app/actions/jobs/*/logs) ep=$_arg;; esac; done
    rest=${ep#repos/acme/test-app/actions/jobs/}; jid=${rest%/logs}
    if [ -n "${STUB_ACTIONS_DIR:-}" ] && [ -f "$STUB_ACTIONS_DIR/job-log-$jid.txt" ]; then cat "$STUB_ACTIONS_DIR/job-log-$jid.txt"; exit 0; fi
    exit 0;;
  "api -X POST repos/acme/test-app/actions/runs/"*"/rerun-failed-jobs")
    rest=${4#repos/acme/test-app/actions/runs/}; rid=${rest%/rerun-failed-jobs}
    echo "$rid" >> "$STUB_LOG.rerun"
    [ "${STUB_RERUN_FAIL:-0}" = 1 ] && { echo "stub rerun failure" >&2; exit 1; }
    echo '{}'; exit 0;;
  "api repos/acme/test-app/actions/runs/"*)
    rid=${2#repos/acme/test-app/actions/runs/}; rid=${rid%%/*}
    if [ -n "${STUB_ACTIONS_DIR:-}" ] && [ -n "$rid" ]; then
      if [ -f "$STUB_ACTIONS_DIR/run-detail-$rid.fail" ]; then echo "stub run detail failure" >&2; exit 1; fi
      if compgen -G "$STUB_ACTIONS_DIR/run-detail-$rid*.json" >/dev/null 2>&1; then
        n=$(cat "$STUB_ACTIONS_DIR/run-detail-$rid.count" 2>/dev/null || echo 0); n=$((n+1)); echo "$n" > "$STUB_ACTIONS_DIR/run-detail-$rid.count"
        f="$STUB_ACTIONS_DIR/run-detail-$rid-$n.json"; [ -f "$f" ] || f="$STUB_ACTIONS_DIR/run-detail-$rid.json"
        if [ -f "$f" ]; then cat "$f"; exit 0; fi
      fi
    fi
    if [ "${STUB_RUN_STATE_FAIL:-0}" = 1 ]; then echo "stub run state failure" >&2; exit 1; fi
    case "${STUB_RUN_STATE:-live}" in
      cancelled) echo '{"id":424242,"name":"CI","run_attempt":1,"status":"completed","conclusion":"cancelled","head_sha":"abc123"}';;
      completed) echo '{"id":424242,"name":"CI","run_attempt":1,"status":"completed","conclusion":"success","head_sha":"abc123"}';;
      *) echo '{"id":424242,"name":"CI","run_attempt":1,"status":"in_progress","conclusion":null,"head_sha":"abc123"}';;
    esac
    exit 0;;
  "api -X POST repos/acme/test-app/actions/runs/"*"/cancel")
    rid="${4#repos/acme/test-app/actions/runs/}"; rid="${rid%/cancel}"
    echo "$rid" >> "$STUB_LOG.cancel"
    [ "${STUB_CANCEL_FAIL:-0}" = 1 ] && { echo "stub cancel failure" >&2; exit 1; }
    echo '{}'; exit 0;;
  "api user "*) echo "${STUB_WHOAMI:-factory-bot}"; exit 0;;
  "api repos/"*"/pulls/"*"/reviews"*)
    [ "$STUB_REVIEWS_FAIL" = 1 ] && { echo "stub reviews failure" >&2; exit 1; }
    gh_stderr_noise
    RJ="$STUB_REVIEWS_JSON"; [ -n "$RJ" ] || RJ='[]'
    # Model gh --paginate --jq: the forge's per-review filter emits one object per submitted review, and forge.sh
    # aggregates the combined stream itself.
    printf '%s' "$RJ" | jq -c '.[] | {login: (.login // .user.login), state, at: (.submitted_at // "")}'
    exit 0;;
  "pr edit"*)
    case "$*" in
      *"--add-label"*"--remove-label"*|*"--remove-label"*"--add-label"*)
        case "${STUB_LABEL_SWAP_FAIL:-0}" in
          1) exit 1;;
          silent) exit 0;;
        esac;;
    esac
    args="$*"
    rm_name=""; add_name=""
    case "$args" in *"--remove-label "*) rm_name=$(expr "$args" : '.*--remove-label \([^ ]*\)' || true);; esac
    case "$args" in *"--add-label "*) add_name=$(expr "$args" : '.*--add-label \([^ ]*\)' || true);; esac
    [ -n "$rm_name" ] && printf '%s\n' "$rm_name" >> "$STUB_LABEL_REMOVED"
    [ -n "$add_name" ] && printf '%s\n' "$add_name" >> "$STUB_LABEL_ADDED"
    exit 0;;
  "pr comment"*|"label create"*|"api"*) exit 0;;
esac
exit 0
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear issue")
    if [ "${STUB_TICKET_FAIL:-0}" = 1 ]; then echo "simulated linear read failure" >&2; exit 1; fi
    if [ "${STUB_TICKET_RAW_SET:-0}" = 1 ]; then printf '%s' "${STUB_TICKET_RAW:-}"; exit 0; fi
    if [ -n "${STUB_TICKET_LABELS:-}" ]; then jq -cn --arg l "$STUB_TICKET_LABELS" '{result:{issue:{identifier:"ENG-1",title:"Test",state:{name:"Done"},labels:($l|split(",")|map({name:.})),description:"Test ticket"},comments:[]}}'; else echo '{"result":{"issue":{"identifier":"ENG-1","title":"Test","state":{"name":"Done"},"labels":[],"description":"Test ticket"},"comments":[]}}'; fi;;
  "worktree create")
    shift 2; _repo=""; _name=""; _branch=""
    while [ $# -gt 0 ]; do case "$1" in --repo) _repo=${2#name:};; --name) _name=$2;; --branch) _branch=$2;; esac; shift; done
    if [ "${STUB_WORKTREE_NO_PATH:-0}" = 1 ]; then exit 0; fi
    _p="$HOME/orca/workspaces/$_repo/$_name"; mkdir -p "$_p"
    if [ "${STUB_WORKTREE_SLOW:-0}" = 1 ]; then
      if [ -n "${STUB_REPO_DIR:-}" ] && [ -n "$_branch" ]; then
        git -C "$STUB_REPO_DIR" branch "$_branch" >/dev/null 2>&1 || true
      fi
      if [ -n "${STUB_SLOW_MARK:-}" ]; then
        printf '%s\n%s\n' "$_p" "$_branch" > "$STUB_SLOW_MARK"
      fi
      /bin/sleep 2
    fi
    if [ "${STUB_WORKTREE_PARTIAL_FAIL:-0}" = 1 ]; then
      if [ -n "${STUB_REPO_DIR:-}" ] && [ -n "$_branch" ]; then
        git -C "$STUB_REPO_DIR" branch "$_branch" >/dev/null 2>&1
        if [ -n "${STUB_PARTIAL_MARK:-}" ] && git -C "$STUB_REPO_DIR" show-ref --verify --quiet "refs/heads/$_branch"; then
          printf '%s\n%s\n' "$_p" "$_branch" > "$STUB_PARTIAL_MARK"
        fi
      fi
      exit 1
    fi
    printf '{"ok":true,"result":{"path":"%s"}}\n' "$_p";;
  "worktree set") :;;
  "worktree rm")
    shift 2; _p=""; _del=0
    while [ $# -gt 0 ]; do case "$1" in --worktree) _p=${2#path:};; --delete-branch) _del=1;; esac; shift; done
    rm -rf "$_p"
    if [ "$_del" = 1 ] && [ -n "$_p" ] && [ -n "${STUB_REPO_DIR:-}" ]; then
      git -C "$STUB_REPO_DIR" branch -D "$(basename "$_p")" >/dev/null 2>&1 || true
    fi;;
  "orchestration worker-start") echo '{"result":{"dispatchId":"stub-dispatch-1"}}';;
  "orchestration worker-list")
    if [ -n "${STUB_WORKER_LIST:-}" ]; then printf '%s\n' "$STUB_WORKER_LIST"; exit 0; fi
    printf '{"ok":true,"result":{"workers":[],"scope":{"source":"all"},"nextCursor":null}}\n';;
  "orchestration worker-read")
    if [ "${STUB_JUDGE_BLOCK:-0}" = 1 ]; then echo '{"result":{"transcript":{"messages":[]}}}'
    elif [ "${STUB_BAD_JUDGE:-0}" = 1 ]; then echo '{"result":{"transcript":{"messages":[{"role":"assistant","blocks":[{"type":"text","text":"No score line here."}]}]}}}'
    else echo '{"result":{"transcript":{"messages":[{"role":"assistant","blocks":[{"type":"text","text":"SCORE_JSON: {\"label\":\"good\",\"evidence\":\"diff --git a b shows a small change.\"}\nReasoning line."}]}]}}}'; fi;;
  "orchestration worker-show")
    if [ "${STUB_JUDGE_BLOCK:-0}" = 1 ]; then echo '{"result":{"state":"running"}}'; else echo '{"result":{"state":"succeeded"}}'; fi;;
esac
exit 0
EOS
cat > "$T/stub/sleep" <<'EOS'
#!/bin/bash
echo "sleep $*" >> "$STUB_LOG"
if [ "${STUB_JUDGE_BLOCK:-0}" = 1 ]; then /bin/sleep 0.05; fi
exit 0
EOS
chmod +x "$T/stub/"*; export STUB_LOG="$T/calls" STUB_HEAD_FILE="$T/head" STUB_LABEL_REMOVED="$T/labels-removed" STUB_LABEL_ADDED="$T/labels-added" STUB_HEAD_COUNTER="$T/head-count" STUB_CHECKS_COUNTER="$T/checks-count" STUB_COMMENTS_COUNTER="$T/comments-count" STUB_THREADS_COUNTER="$T/threads-count" STUB_UNRESOLVED_COUNTER="$T/unresolved-count" STUB_ACTIONS_DIR="$T/actions" STUB_CHECKS_SEQ_DIR="$T/checks"
git_init_fast "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=w CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null >/dev/null 2>&1
jq '.enabled=true' "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"
# the stub diff hash must match what bin/lib.sh or merge.sh computes; the review comment line is rebuilt from the real hash below
mkdir -p "$SF/state/claims/test-app/ENG-1"; echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$SF/state/claims/test-app/ENG-1/state.json"
run() { : > "$STUB_LOG"; : > "$STUB_LABEL_REMOVED"; : > "$STUB_LABEL_ADDED"; rm -f "$STUB_LOG.merge" "$STUB_LOG.cancel" "$STUB_HEAD_COUNTER" "$STUB_CHECKS_COUNTER" "$STUB_COMMENTS_COUNTER" "$STUB_THREADS_COUNTER" "$STUB_UNRESOLVED_COUNTER"; "$SF/bin/merge.sh" ENG-1 5 "Test (#5)" > "$T/out" 2>&1 </dev/null; echo $?; }

set_repo_pol() { jq "$1" "$SF/intake-policy.json" > "$T/p" && mv "$T/p" "$SF/intake-policy.json"; }
fresh_claim() { echo '{"issue":"ENG-1","stage":"review","reviewApproved":true}' > "$SF/state/claims/test-app/ENG-1/state.json"; unset STUB_APPROVED STUB_TICKET_LABELS STUB_TICKET_FAIL STUB_TICKET_RAW_SET STUB_TICKET_RAW STUB_ON_UPDATE_BRANCH; rm -f "$STUB_HEAD_FILE"; : > "$SF/logs/factory.jsonl"; }
ST="$SF/state/claims/test-app/ENG-1/state.json"
CH="$SF/state/claims/test-app/ENG-1/state.json"
ST592="$SF/state/claims/test-app/ENG-1/state.json"
