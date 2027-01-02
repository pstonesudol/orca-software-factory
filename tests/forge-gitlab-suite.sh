#!/bin/bash
# tests/forge-gitlab-suite.sh [REPO_DIR]
# Tests for bin/forge-gitlab.sh: every cr_* function against a stub glab. The stub itself rejects --jq (glab 1.134.0 has
# no such flag on "api"; confirmed live against gitlab.com) and any --paginate call missing --output ndjson (glab's
# default json output under --paginate concatenates one array literal per page with no separator, which is not valid as
# one document; confirmed live), so a future regression into either bug fails loudly here instead of only against the
# real service. Fixtures use fake names and ids throughout. Covers the normal case, an API failure, pagination, and the
# special cases: pipeline vs branch pipeline, retried jobs, allow_failure, manual, skipped, canceled, child pipelines
# (including a 404 fallback to the pre-19.2 bridges route, a non-404 failure that must propagate, and a child pipeline
# in another project), no pipeline, detailed_merge_status mapping, notes sorted oldest first, the rebase-based update
# (including its base-sha confirmation against the live target branch head), a mandatory validated --sha on merge, and
# quick-action neutralisation. Stub glab in a temp folder; never touches a real glab, gh or the network.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-forge-gitlab-suite.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/stub"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/glab" <<'EOF'
#!/bin/bash
echo "glab $*" >> "$STUB_LOG"
# Every call, successful or not, prints a notice to stderr the way real glab 1.134.0 can (an update-available check is
# on by default): item 3 requires this on every call in this suite, not only in one isolated test, since the bug it
# guards against is a corrupted stdout on an otherwise ordinary successful call, not a special case.
echo "A new release of glab is available: 1.135.0" >&2
# These two guards are not test fixtures: they are the real glab 1.134.0 rejecting a flag or usage this layer must
# never send it, live-verified against gitlab.com. A future regression into either bug fails every test that calls
# through the stub, not only a live run.
case " $* " in *" --jq "*) echo "unknown flag: --jq." >&2; exit 1;; esac
case " $* " in *" --paginate "*)
  case " $* " in *" --output ndjson "*) ;; *) echo "stub glab: --paginate without --output ndjson is unsafe (see bin/forge-gitlab.sh)" >&2; exit 1;; esac ;;
esac
case "$*" in
  "api projects/acme%2Fstorefront/merge_requests/5 --hostname gitlab.example.com")
    [ "$STUB_MR_FAIL" = 1 ] && { echo "stub mr fetch failure" >&2; exit 1; }
    MC="$STUB_MERGECOMMIT"; if [ -n "$MC" ]; then MCOBJ='"'"$MC"'"'; else MCOBJ=null; fi
    DMS="$STUB_DMS"; [ -n "$DMS" ] || DMS=mergeable
    PID="$STUB_PID"; PSHA="$STUB_PSHA"
    if [ -n "$PID" ]; then HP='{"id":'"$PID"',"sha":"'"$PSHA"'"'"$([ -n "$STUB_PSTATUS" ] && echo ',"status":"'"$STUB_PSTATUS"'"')"'}'; else HP=null; fi
    BASESHA="${STUB_BASE_SHA:-basesha000}"
    EXTRA=""
    [ -n "$STUB_SOURCE_PROJECT_ID" ] && EXTRA="$EXTRA,\"source_project_id\":$STUB_SOURCE_PROJECT_ID"
    [ -n "$STUB_TARGET_PROJECT_ID" ] && EXTRA="$EXTRA,\"target_project_id\":$STUB_TARGET_PROJECT_ID"
    [ -n "$STUB_ALLOW_COLLAB" ] && EXTRA="$EXTRA,\"allow_collaboration\":$STUB_ALLOW_COLLAB"
    [ -n "$STUB_ALLOW_MAINTAINER" ] && EXTRA="$EXTRA,\"allow_maintainer_to_push\":$STUB_ALLOW_MAINTAINER"
    [ -n "$STUB_DRAFT" ] && EXTRA="$EXTRA,\"draft\":$STUB_DRAFT"
    [ -n "$STUB_WIP" ] && EXTRA="$EXTRA,\"work_in_progress\":$STUB_WIP"
    [ -n "$STUB_CHANGES_COUNT" ] && EXTRA="$EXTRA,\"changes_count\":\"$STUB_CHANGES_COUNT\""
    echo '{"iid":5,"state":"'"${STUB_MRSTATE:-opened}"'","title":"t","description":"b","created_at":"2026-01-01T00:00:00Z","source_branch":"factory/ENG-1","target_branch":"main","web_url":"https://gitlab.example.com/acme/storefront/-/merge_requests/5","labels":'"${STUB_LABELS_JSON:-[]}"',"detailed_merge_status":"'"$DMS"'","merged_at":null,"merge_commit_sha":'"$MCOBJ"',"sha":"'"${STUB_HEADSHA:-abc123}"'","head_pipeline":'"$HP"',"diff_refs":{"base_sha":"'"$BASESHA"'"}'"$EXTRA"'}'
    exit 0;;
  "api projects/acme%2Fstorefront/merge_requests/5?include_rebase_in_progress=true --hostname gitlab.example.com")
    [ "$STUB_STATUS_READ_FAIL" = 1 ] && { echo "stub status read failure" >&2; exit 1; }
    RIP="$STUB_RIP"; [ -n "$RIP" ] || RIP=false
    MERR="$STUB_MERGE_ERROR"
    BASESHA="${STUB_BASE_SHA:-basesha000}"
    echo '{"rebase_in_progress":'"$RIP"',"merge_error":'"$([ -n "$MERR" ] && echo "\"$MERR\"" || echo null)"',"diff_refs":{"base_sha":"'"$BASESHA"'"},"target_branch":"main"}'
    exit 0;;
  "api projects/acme%2Fstorefront/repository/branches/main --hostname gitlab.example.com")
    [ "$STUB_BRANCH_FAIL" = 1 ] && { echo "stub branch read failure" >&2; exit 1; }
    echo '{"name":"main","commit":{"id":"'"${STUB_TARGET_HEAD:-${STUB_BASE_SHA:-basesha000}}"'"}}'
    exit 0;;
  "api projects/acme%2Fstorefront/merge_requests?per_page=100&state=opened --hostname gitlab.example.com --paginate --output ndjson")
    RAW="$STUB_LIST_JSON"; [ -n "$RAW" ] || RAW='[{"iid":5,"state":"opened","title":"t","created_at":"2026-01-01T00:00:00Z"}]'
    echo "$RAW" | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fstorefront/merge_requests?per_page=2&state=opened --hostname gitlab.example.com")
    echo "$STUB_LIST_JSON" | jq -c '.[0:2]'; exit 0;;
  "api projects/acme%2Fstorefront/merge_requests?per_page=100&page=1&state=opened --hostname gitlab.example.com")
    jq -nc '[range(0;100) | {iid: (.+1), state:"opened", title:"t"}]'; exit 0;;
  "api projects/acme%2Fstorefront/merge_requests?per_page=100&page=2&state=opened --hostname gitlab.example.com")
    jq -nc '[range(0;60) | {iid: (.+101), state:"opened", title:"t"}]'; exit 0;;
  "api projects/acme%2Fstorefront/merge_requests/5/resource_label_events?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    [ "$STUB_LABEL_EVENTS_FAIL" = 1 ] && { echo "stub label events failure" >&2; exit 1; }
    RAW="$STUB_LABEL_EVENTS_JSON"; [ -n "$RAW" ] || RAW='[{"action":"add","label":{"name":"merge-approved"},"created_at":"2026-01-02T00:00:00Z"},{"action":"remove","label":{"name":"merge-approved"},"created_at":"2026-01-03T00:00:00Z"},{"action":"add","label":{"name":"other"},"created_at":"2026-01-03T01:00:00Z"}]'
    echo "$RAW" | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fstorefront/merge_requests/5/pipelines?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    [ "$STUB_MR_PIPELINES_FAIL" = 1 ] && { echo '{"message":"403 Forbidden"}' >&2; exit 1; }
    RAW="$STUB_MR_PIPELINES_JSON"; [ -n "$RAW" ] || RAW='[{"id":900,"iid":12,"sha":"abc123","status":"success","source":"push","created_at":"2026-01-02T00:00:00Z","updated_at":"2026-01-02T00:20:00Z"}]'
    echo "$RAW" | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fstorefront/pipelines/900/jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    [ "$STUB_JOBS_FAIL" = 1 ] && { echo "stub jobs failure" >&2; exit 1; }
    echo "${STUB_JOBS_JSON:-[]}" | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fstorefront/pipelines/900/trigger_jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    [ "$STUB_TRIGGER_404" = 1 ] && { echo '{"error":"404 Not Found"}'; echo "glab: HTTP 404" >&2; exit 1; }
    [ "$STUB_TRIGGER_FORBIDDEN" = 1 ] && { echo '{"message":"403 Forbidden"}'; echo "glab: 403 Forbidden (HTTP 403)" >&2; exit 1; }
    [ "$STUB_TRIGGER_500_WITH_404_IN_ID" = 1 ] && { echo '{"message":"500 Internal Server Error on pipeline 24041"}'; echo "glab: 500 Internal Server Error (pipeline 24041)" >&2; exit 1; }
    echo "${STUB_BRIDGES_JSON:-[]}" | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fstorefront/pipelines/900/bridges?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    echo "${STUB_BRIDGES_JSON:-[]}" | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fstorefront/pipelines/901/jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    echo "${STUB_CHILD_JOBS_JSON:-[]}" | jq -c '.[]'; exit 0;;
  "api projects/777/pipelines/950/jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    echo "${STUB_OTHER_PROJECT_JOBS_JSON:-[]}" | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fstorefront/merge_requests/5/notes?per_page=100&sort=asc&order_by=created_at --hostname gitlab.example.com --paginate --output ndjson")
    [ "$STUB_NOTES_FAIL" = 1 ] && { echo "stub notes failure" >&2; exit 1; }
    RAW="$STUB_NOTES_JSON"; [ -n "$RAW" ] || RAW='[{"id":1,"body":"routine update. Authored by AI","created_at":"2026-01-01T00:00:00Z","system":false,"author":{"username":"factory-bot"}},{"id":2,"body":"added 1 commit","created_at":"2026-01-01T00:01:00Z","system":true,"author":{"username":"owner"}},{"id":3,"body":"looks fine. Authored by AI","created_at":"2026-01-02T00:00:00Z","system":false,"author":{"username":"owner"}}]'
    echo "$RAW" | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fstorefront/merge_requests/5/diffs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    [ "$STUB_DIFFS_FAIL" = 1 ] && { echo "stub diffs failure" >&2; exit 1; }
    echo "${STUB_DIFFS_JSON:-[]}" | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fstorefront/merge_requests/5/raw_diffs --hostname gitlab.example.com")
    [ "$STUB_RAWDIFF_404" = 1 ] && { echo "404 Not Found" >&2; exit 1; }
    [ "$STUB_RAWDIFF_FAIL" = 1 ] && { echo "stub raw_diffs failure" >&2; exit 1; }
    printf '%s' "${STUB_RAW_DIFF:-}"; exit 0;;
  "api projects/acme%2Fstorefront/pipelines?per_page=1&order_by=id&sort=desc --hostname gitlab.example.com")
    [ "$STUB_PIPELINES_403" = 1 ] && { echo '{"message":"403 Forbidden"}'; echo "glab: 403 Forbidden (HTTP 403)" >&2; exit 1; }
    echo "${STUB_LATEST_PIPELINE_JSON:-[]}"; exit 0;;
  "api projects/acme%2Fstorefront/merge_requests/5/discussions?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    [ "$STUB_DISC_FAIL" = 1 ] && { echo "stub discussions failure" >&2; exit 1; }
    RAW="$STUB_DISC_JSON"; [ -n "$RAW" ] || RAW='[{"id":"d1","notes":[{"resolvable":true,"resolved":false}]},{"id":"d2","notes":[{"resolvable":true,"resolved":true}]},{"id":"d3","notes":[{"resolvable":false,"resolved":false}]}]'
    echo "$RAW" | jq -c '.[]'; exit 0;;
  "api users/201 --hostname gitlab.example.com")
    echo '{"id":201,"username":"factory-bot","bot":true}'; exit 0;;
  "api users/202 --hostname gitlab.example.com")
    echo '{"id":202,"username":"alice-bot","bot":false}'; exit 0;;
  "api projects/acme%2Fstorefront/labels?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    [ "$STUB_LABELS_LIST_FAIL" = 1 ] && { echo "stub labels fetch failure" >&2; exit 1; }
    RAW="$STUB_LABELS_LIST_JSON"; [ -n "$RAW" ] || RAW='[{"name":"bug"}]'
    echo "$RAW" | jq -c '.[]'; exit 0;;
  "api projects/acme%2Fstorefront --hostname gitlab.example.com")
    echo '{"default_branch":"main","permissions":{"project_access":{"access_level":'"${STUB_ACCESS_LEVEL:-40}"'},"group_access":null},"builds_access_level":"'"${STUB_PROJECT_BUILDS_ACCESS:-disabled}"'"}'; exit 0;;
  "api projects/acme%2Fstorefront/repository/compare?from=main&to=abc123 --hostname gitlab.example.com")
    [ "$STUB_COMPARE_FAIL" = 1 ] && { echo "stub compare failure" >&2; exit 1; }
    echo '{"diffs":'"${STUB_COMPARE_DIFFS_JSON:-[]}"',"compare_timeout":'"${STUB_COMPARE_TIMEOUT:-false}"'}'; exit 0;;
  "api projects/acme%2Fstorefront/repository/merge_base?refs[]=main&refs[]=abc123 --hostname gitlab.example.com")
    [ "$STUB_MERGE_BASE_FAIL" = 1 ] && { echo "stub merge-base failure" >&2; exit 1; }
    if [ "$STUB_MERGE_BASE_EMPTY" = 1 ]; then echo '{}'; else echo '{"id":"'"${STUB_MERGE_BASE_SHA:-mbsha000}"'"}'; fi; exit 0;;
  "auth status --hostname gitlab.example.com")
    [ "$STUB_NOAUTH" = 1 ] && exit 1; exit 0;;
  "api user --hostname gitlab.example.com")
    echo '{"username":"factory-bot"}'; exit 0;;
esac
# Every write below is a raw "glab api ENDPOINT -X METHOD -H ... --input FILE --hostname HOST" call (bin/forge-gitlab.sh
# never runs a "glab mr"/"glab label" subcommand for a write any more: glab 1.134.0's own "mr create" was confirmed
# live to inspect the current directory's git remotes even with -R given, and refuse when none of them are GitLab).
# --input's own file path is a fresh mktemp name on every call, so it cannot be matched as a literal string the way
# the read calls above are; METHOD and INPUTFILE are pulled out of the argument list instead, and the endpoint is
# still matched literally (case "$2 $METHOD" below), the same exactness as every other case in this stub.
METHOD=""; INPUTFILE=""; prevarg=""
for a in "$@"; do
  case "$prevarg" in -X) METHOD="$a";; --input) INPUTFILE="$a";; esac
  prevarg="$a"
done
if [ -n "$INPUTFILE" ] && [ -f "$INPUTFILE" ]; then cat "$INPUTFILE" >> "$STUB_LOG.body"; echo >> "$STUB_LOG.body"; fi
if [ "$1" = api ] && [ -n "$METHOD" ]; then
  case "$2 $METHOD" in
    "projects/acme%2Fstorefront/merge_requests POST")
      echo "WRITE-CALLED" >> "$STUB_LOG.write"
      echo '{"iid":5,"web_url":"https://gitlab.example.com/acme/storefront/-/merge_requests/5"}'; exit 0;;
    "projects/acme%2Fstorefront/merge_requests/5/notes POST")
      [ "$STUB_COMMENT_FAIL" = 1 ] && { echo "stub comment post failure" >&2; exit 1; }
      echo "WRITE-CALLED" >> "$STUB_LOG.write"
      echo '{"id":1}'; exit 0;;
    "projects/acme%2Fstorefront/labels POST")
      [ "$STUB_LABEL_CREATE_FAIL" = 1 ] && { echo "stub label create failure" >&2; exit 1; }
      echo "WRITE-CALLED" >> "$STUB_LOG.write"
      echo '{"name":"bug"}'; exit 0;;
    "projects/acme%2Fstorefront/merge_requests/5 PUT")
      [ "$STUB_LABEL_EDIT_FAIL" = 1 ] && { echo "stub label edit failure" >&2; exit 1; }
      echo "WRITE-CALLED" >> "$STUB_LOG.write"
      echo '{"iid":5}'; exit 0;;
    "projects/acme%2Fstorefront/merge_requests/5/rebase PUT")
      [ "$STUB_REBASE_FAIL" = 1 ] && { echo "stub rebase call failure" >&2; exit 1; }
      echo "WRITE-CALLED" >> "$STUB_LOG.write"; exit 0;;
    "projects/acme%2Fstorefront/merge_requests/5/merge PUT")
      echo "WRITE-CALLED" >> "$STUB_LOG.write"
      echo '{"state":"merged","merge_commit_sha":"deadbeefmerged"}'; exit 0;;
    "graphql POST")
      [ "$STUB_GRAPHQL_FAIL" = 1 ] && { echo "stub graphql failure" >&2; exit 1; }
      REASON="$STUB_FAILURE_REASON"
      if grep -q 'mergeRequest' "$INPUTFILE" 2>/dev/null; then
        echo '{"data":{"project":{"mergeRequest":{"headPipeline":{"failureReason":'"$([ -n "$REASON" ] && echo "\"$REASON\"" || echo null)"'}}}}}'
      else
        echo '{"data":{"project":{"pipeline":{"failureReason":'"$([ -n "$REASON" ] && echo "\"$REASON\"" || echo null)"'}}}}'
      fi
      exit 0;;
  esac
fi
echo "UNEXPECTED glab $*" >> "$STUB_LOG.bad"; exit 99
EOF
chmod +x "$T/stub/glab"
cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "UNEXPECTED gh $*" >> "$STUB_LOG.bad"; exit 99
EOF
chmod +x "$T/stub/gh"
export PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" STUB_LOG="$T/calls" FORGE_GITLAB_POLL_FAST=1
REPO="https://gitlab.example.com/acme/storefront"
run() { : > "$STUB_LOG"; bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; $1" 2>"$T/err"; }

echo "--- cr_view: normal case, mergeCommitSha null on an open MR"
OUT=$(run "cr_view $REPO 5 'state,headSha,headBranch,baseBranch,labels,mergeCommitSha,url'")
ok "cr_view maps GitLab fields to the normalised shape" "echo \"\$OUT\" | jq -e '.state==\"open\" and .headSha==\"abc123\" and .headBranch==\"factory/ENG-1\" and .baseBranch==\"main\" and .url==\"https://gitlab.example.com/acme/storefront/-/merge_requests/5\"' >/dev/null"
ok "mergeCommitSha is present and null on an open MR" "echo \"\$OUT\" | jq -e 'has(\"mergeCommitSha\") and .mergeCommitSha==null' >/dev/null"
OUT=$(STUB_MERGECOMMIT=deadbeef run "cr_view $REPO 5 mergeCommitSha")
ok "mergeCommitSha carries the real sha once merged" "[ \"\$(echo \"\$OUT\" | jq -r .mergeCommitSha)\" = deadbeef ]"
OUT=$(STUB_LABELS_JSON='["needs-human"]' run "cr_view $REPO 5 labels")
ok "labels is a plain array of strings on GitLab (no name-wrapping needed)" "[ \"\$(echo \"\$OUT\" | jq -r '.labels[0]')\" = needs-human ]"
OUT=$(STUB_SOURCE_PROJECT_ID=10 STUB_TARGET_PROJECT_ID=20 STUB_ALLOW_COLLAB=true STUB_DRAFT=true run "cr_view $REPO 5 'isFork,canPush,isDraft'")
ok "cr_view maps isFork from source and target project ids, canPush from allow_collaboration and isDraft from draft" "echo \"\$OUT\" | jq -e '.isFork==true and .canPush==true and .isDraft==true' >/dev/null"
OUT=$(STUB_SOURCE_PROJECT_ID=10 STUB_TARGET_PROJECT_ID=10 STUB_ALLOW_COLLAB=false STUB_DRAFT=false run "cr_view $REPO 5 'isFork,canPush,isDraft'")
ok "cr_view isFork is false when source and target project ids are equal" "echo \"\$OUT\" | jq -e '.isFork==false and .canPush==false and .isDraft==false' >/dev/null"
OUT=$(STUB_TARGET_PROJECT_ID=20 run "cr_view $REPO 5 isFork")
ok "cr_view isFork is true when the source project id is missing and the target is present (an unpushable source project)" "[ \"\$(echo \"\$OUT\" | jq -r .isFork)\" = true ]"
OUT=$(STUB_SOURCE_PROJECT_ID=10 run "cr_view $REPO 5 isFork")
ok "cr_view isFork is false when the target project id is missing" "[ \"\$(echo \"\$OUT\" | jq -r .isFork)\" = false ]"
OUT=$(run "cr_view $REPO 5 canPush")
ok "cr_view canPush is false when both collaboration fields are missing" "[ \"\$(echo \"\$OUT\" | jq -r .canPush)\" = false ]"
OUT=$(STUB_ALLOW_MAINTAINER=true run "cr_view $REPO 5 canPush")
ok "cr_view canPush falls back to allow_maintainer_to_push when allow_collaboration is absent" "[ \"\$(echo \"\$OUT\" | jq -r .canPush)\" = true ]"
OUT=$(STUB_ALLOW_COLLAB=false STUB_ALLOW_MAINTAINER=true run "cr_view $REPO 5 canPush")
ok "cr_view canPush does not read the deprecated alias when allow_collaboration is present and false" "[ \"\$(echo \"\$OUT\" | jq -r .canPush)\" = false ]"
OUT=$(STUB_ALLOW_COLLAB=null STUB_ALLOW_MAINTAINER=true run "cr_view $REPO 5 canPush")
ok "cr_view canPush is false when allow_collaboration is present as null, not falling back to the alias" "[ \"\$(echo \"\$OUT\" | jq -r .canPush)\" = false ]"
OUT=$(STUB_ALLOW_COLLAB='"yes"' run "cr_view $REPO 5 canPush")
ok "cr_view canPush is false for a non-boolean allow_collaboration value" "[ \"\$(echo \"\$OUT\" | jq -r .canPush)\" = false ]"
OUT=$(STUB_ALLOW_COLLAB=1 run "cr_view $REPO 5 canPush")
ok "cr_view canPush is false for a numeric allow_collaboration value" "[ \"\$(echo \"\$OUT\" | jq -r .canPush)\" = false ]"
OUT=$(STUB_DRAFT=true run "cr_view $REPO 5 isDraft")
ok "cr_view isDraft is true when draft is true" "[ \"\$(echo \"\$OUT\" | jq -r .isDraft)\" = true ]"
OUT=$(STUB_DRAFT=false STUB_WIP=true run "cr_view $REPO 5 isDraft")
ok "cr_view isDraft does not read the deprecated work_in_progress alias" "[ \"\$(echo \"\$OUT\" | jq -r .isDraft)\" = false ]"
OUT=$(run "cr_view $REPO 5 isDraft")
ok "cr_view isDraft is false when draft is missing" "[ \"\$(echo \"\$OUT\" | jq -r .isDraft)\" = false ]"
OUT=$(STUB_LIST_JSON='[{"iid":5,"state":"opened","source_project_id":10,"target_project_id":20,"allow_collaboration":true,"draft":true}]' run "cr_list $REPO number,isFork,canPush,isDraft --state open")
ok "cr_list maps isFork, canPush and isDraft the same way as cr_view" "echo \"\$OUT\" | jq -e '.[0].number==5 and .[0].isFork==true and .[0].canPush==true and .[0].isDraft==true' >/dev/null"
OUT=$(STUB_LIST_JSON='[{"iid":5,"state":"opened"}]' run "cr_list $REPO number,isFork,canPush,isDraft --state open")
ok "cr_list returns false for isFork, canPush and isDraft when the fields are missing" "echo \"\$OUT\" | jq -e '.[0].isFork==false and .[0].canPush==false and .[0].isDraft==false' >/dev/null"

echo "--- cr_view: API failure propagates (--jq is never used, so this is a real glab exit code, not a hidden pipe failure)"
rc=0; STUB_MR_FAIL=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_view $REPO 5 state" >/dev/null 2>"$T/err" || rc=$?
ok "a failed merge request fetch returns failure, not an empty success" "[ $rc -ne 0 ]"
ok "item 4 (round 9): the reason is printed on stderr, never a silent nonzero exit" "[ -s '$T/err' ]"

echo "--- item 4: detailed_merge_status mapping"
for pair in "mergeable:clean" "conflict:conflict" "need_rebase:behind" "draft_status:draft" "checking:unknown" "unchecked:unknown" "preparing:unknown" "approvals_syncing:unknown"; do
  dms="${pair%%:*}"; want="${pair#*:}"
  OUT=$(STUB_DMS="$dms" run "cr_view $REPO 5 mergeable")
  ok "detailed_merge_status $dms maps to $want" "[ \"\$(echo \"\$OUT\" | jq -r .mergeable)\" = $want ]"
done
OUT=$(STUB_DMS=ci_must_pass run "cr_view $REPO 5 mergeable")
ok "an unmapped detailed_merge_status (ci_must_pass) passes through as its own value, never a generic unknown" "[ \"\$(echo \"\$OUT\" | jq -r .mergeable)\" = ci_must_pass ]"
OUT=$(STUB_BASE_SHA=oldbase run "cr_view $REPO 5 diffBaseSha")
ok "diffBaseSha returns the merge request diff_refs.base_sha" "[ \"\$(echo \"\$OUT\" | jq -r .diffBaseSha)\" = oldbase ]"

echo "--- cr_view with files: per-file added/deleted line counts from the diffs endpoint"
OUT=$(STUB_DIFFS_JSON='[{"new_path":"a.txt","old_path":"a.txt","diff":"@@ -1,2 +1,3 @@\n line one\n+added line\n-removed line\n line two\n"}]' run "cr_view $REPO 5 files")
ok "files is computed from the diffs endpoint, not the merge request object (which has no file list)" "echo \"\$OUT\" | jq -e '.files[0].path==\"a.txt\" and .files[0].additions==1 and .files[0].deletions==1' >/dev/null"
OUT=$(STUB_DIFFS_JSON='[{"new_path":"bin/renamed.sh","old_path":"bin/merge.sh","diff":"","new_file":false,"deleted_file":false,"collapsed":false,"too_large":false}]' run "cr_view $REPO 5 files")
ok "files preserves the previousPath of a renamed file as well as the new path" "echo \"\$OUT\" | jq -e '.files[0].path==\"bin/renamed.sh\" and .files[0].previousPath==\"bin/merge.sh\"' >/dev/null"
OUT=$(STUB_DIFFS_JSON='[{"new_path":"a.txt","old_path":"a.txt","diff":"@@ -1 +1 @@\n-x\n+y\n","new_file":false,"deleted_file":false,"collapsed":false,"too_large":false}]' run "cr_view $REPO 5 files")
ok "files previousPath is null when the path did not change" "echo \"\$OUT\" | jq -e '.files[0].previousPath==null' >/dev/null"

echo "--- cr_view with additions and deletions: totals summed across files"
OUT=$(STUB_CHANGES_COUNT=2 STUB_DIFFS_JSON='[{"new_path":"a.txt","old_path":"a.txt","diff":"@@ -1 +1,2 @@\n line\n+one\n+two\n"},{"new_path":"b.txt","old_path":"b.txt","diff":"@@ -1,2 +1 @@\n-x\n-y\n+z\n"}]' run "cr_view $REPO 5 additions,deletions")
ok "cr_view totals add up the per-file additions and deletions" "echo \"\$OUT\" | jq -e '.additions==3 and .deletions==2 and (has(\"files\")|not)' >/dev/null"
OUT=$(STUB_CHANGES_COUNT=1 STUB_DIFFS_JSON='[{"new_path":"schema.sql","old_path":"schema.sql","diff":"@@ -1,2 +1 @@\n--- old comment\n----\n+++counter;\n"}]' run "cr_view $REPO 5 additions,deletions")
ok "every + and - diff line is counted, including lines whose content starts with ++ or --" "echo \"\$OUT\" | jq -e '.additions==1 and .deletions==2' >/dev/null"
OUT=$(STUB_CHANGES_COUNT=2 STUB_DIFFS_JSON='[{"new_path":"a.txt","old_path":"a.txt","diff":"@@ -1 +1,2 @@\n+one\n+two\n"},{"new_path":"b.txt","old_path":"b.txt","diff":"","collapsed":true,"too_large":false}]' run "cr_view $REPO 5 additions,deletions")
ok "one collapsed file makes both totals null" "echo \"\$OUT\" | jq -e '.additions==null and .deletions==null' >/dev/null"
OUT=$(STUB_CHANGES_COUNT=2 STUB_DIFFS_JSON='[{"new_path":"a.txt","old_path":"a.txt","diff":"@@ -1 +1,2 @@\n+one\n+two\n"},{"new_path":"b.txt","old_path":"b.txt","diff":"","collapsed":false,"too_large":true}]' run "cr_view $REPO 5 additions,deletions")
ok "one too_large file makes both totals null" "echo \"\$OUT\" | jq -e '.additions==null and .deletions==null' >/dev/null"
OUT=$(STUB_CHANGES_COUNT=2 STUB_DIFFS_JSON='[{"new_path":"a.txt","old_path":"a.txt","diff":"@@ -1 +1,2 @@\n+one\n+two\n"},{"new_path":"b.txt","old_path":"b.txt","diff":""}]' run "cr_view $REPO 5 additions,deletions")
ok "an empty diff on an older GitLab with no collapsed or too_large fields makes both totals null" "echo \"\$OUT\" | jq -e '.additions==null and .deletions==null' >/dev/null"
OUT=$(STUB_CHANGES_COUNT=1 STUB_DIFFS_JSON='[{"new_path":"new.txt","old_path":"old.txt","diff":"","new_file":false,"deleted_file":false,"collapsed":false,"too_large":false}]' run "cr_view $REPO 5 additions,deletions")
ok "a pure rename with an empty diff still counts as zero additions and deletions" "echo \"\$OUT\" | jq -e '.additions==0 and .deletions==0' >/dev/null"
OUT=$(STUB_CHANGES_COUNT='1000+' STUB_DIFFS_JSON='[{"new_path":"a.txt","old_path":"a.txt","diff":"@@ -1 +1,2 @@\n+one\n+two\n"}]' run "cr_view $REPO 5 additions,deletions")
ok "a changes_count ending in + makes both totals null" "echo \"\$OUT\" | jq -e '.additions==null and .deletions==null' >/dev/null"
OUT=$(STUB_CHANGES_COUNT=0 STUB_DIFFS_JSON='[]' run "cr_view $REPO 5 additions,deletions")
ok "an empty readable diff list with a known changes_count gives zero additions and deletions" "echo \"\$OUT\" | jq -e '.additions==0 and .deletions==0' >/dev/null"
OUT=$(STUB_DIFFS_JSON='[]' run "cr_view $REPO 5 additions,deletions")
ok "a missing changes_count makes both totals null even with an empty diff list" "echo \"\$OUT\" | jq -e '.additions==null and .deletions==null' >/dev/null"
OUT=$(STUB_CHANGES_COUNT=1 STUB_DIFFS_JSON='[{"new_path":"a.txt","old_path":"a.txt","diff":"@@ -1 +1,2 @@\n+one\n+two\n"}]' run "cr_view $REPO 5 files,additions,deletions")
ok "requesting files and line counts together reads the diffs once" "echo \"\$OUT\" | jq -e '.files[0].path==\"a.txt\" and .additions==2 and .deletions==0' >/dev/null && [ \"\$(grep -c 'merge_requests/5/diffs' '$STUB_LOG')\" = 1 ]"
rc=0; STUB_DIFFS_FAIL=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_view $REPO 5 additions,deletions" >/dev/null 2>"$T/err" || rc=$?
ok "a failed diffs read fails the view when line counts are requested" "[ $rc -ne 0 ]"
OUT=$(STUB_LIST_JSON='[{"iid":5,"state":"opened","changes_count":"1000+","additions":10,"deletions":10}]' run "cr_list $REPO number,additions,deletions --state open --limit 2")
ok "cr_list returns null line counts on GitLab without a diffs call" "echo \"\$OUT\" | jq -e '.[0].additions==null and .[0].deletions==null' >/dev/null && ! grep -q 'merge_requests/5/diffs' '$STUB_LOG'"

echo "--- item 10: cr_list respects --limit (one sized page, not every page truncated afterwards)"
OUT=$(STUB_LIST_JSON='[{"iid":5,"state":"opened","title":"t"},{"iid":6,"state":"opened","title":"u"}]' run "cr_list $REPO number,state,title --state open --limit 2")
ok "cr_list with --limit returns at most that many results" "[ \"\$(echo \"\$OUT\" | jq length)\" = 2 ]"
ok "cr_list with --limit asks for exactly one page, never --paginate" "grep -q 'per_page=2&state=opened' '$STUB_LOG' && ! grep -q -- '--paginate' '$STUB_LOG'"
OUT=$(STUB_LIST_JSON='[{"iid":5,"state":"opened","title":"t"}]' run "cr_list $REPO number,state,title --state open")
ok "cr_list without --limit paginates and maps/lowercases state" "echo \"\$OUT\" | jq -e '.[0].number==5 and .[0].state==\"open\"' >/dev/null"
OUT=$(run "cr_list $REPO number --state open --limit 150")
ok "cr_list with --limit above 100 paginates in pages of 100 instead of silently truncating" "echo \"\$OUT\" | jq -e 'length==150 and .[149].number==150' >/dev/null && grep -q 'merge_requests?per_page=100&page=1&state=opened' '$STUB_LOG' && grep -q 'merge_requests?per_page=100&page=2&state=opened' '$STUB_LOG' && ! grep -q 'page=3' '$STUB_LOG'"
OUT=$(run "cr_list $REPO number --state open --limit 120")
ok "cr_list with --limit 120 trims the pages it fetched to exactly 120" "echo \"\$OUT\" | jq -e 'length==120 and .[119].number==120' >/dev/null"
OUT=$(run "cr_list $REPO number --state open --limit 200")
ok "cr_list stops at a short page and never asks for a further page" "echo \"\$OUT\" | jq -e 'length==160 and .[159].number==160' >/dev/null && ! grep -q 'page=3' '$STUB_LOG'"

echo "--- createdAt and the merge metrics reads"
OUT=$(run "cr_view $REPO 5 createdAt")
ok "cr_view maps createdAt from created_at" "echo \"\$OUT\" | jq -e '.createdAt==\"2026-01-01T00:00:00Z\"' >/dev/null"
OUT=$(STUB_LIST_JSON='[{"iid":5,"state":"opened","created_at":"2026-01-01T00:00:00Z"}]' run "cr_list $REPO number,createdAt --state open --limit 2")
ok "cr_list maps createdAt from created_at" "echo \"\$OUT\" | jq -e '.[0].createdAt==\"2026-01-01T00:00:00Z\"' >/dev/null"
OUT=$(run "cr_label_events $REPO 5 merge-approved")
ok "cr_label_events reads resource_label_events and filters the requested label" "echo \"\$OUT\" | jq -e 'length==2 and .[0].label==\"merge-approved\" and .[0].action==\"labeled\" and .[0].at==\"2026-01-02T00:00:00Z\" and .[1].action==\"unlabeled\"' >/dev/null && grep -q 'merge_requests/5/resource_label_events' '$STUB_LOG'"
rc=0; STUB_LABEL_EVENTS_FAIL=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_label_events $REPO 5 merge-approved" >/dev/null 2>"$T/err" || rc=$?
ok "a failed cr_label_events call propagates failure" "[ $rc -ne 0 ]"
OUT=$(run "cr_ci_runs $REPO 5")
ok "cr_ci_runs returns the merge request pipelines with startedAt null and jobs empty" "echo \"\$OUT\" | jq -e 'length==1 and .[0].id==900 and .[0].createdAt==\"2026-01-02T00:00:00Z\" and .[0].startedAt==null and .[0].jobs==[] and .[0].headSha==\"abc123\" and .[0].conclusion==\"success\"' >/dev/null && grep -q 'merge_requests/5/pipelines' '$STUB_LOG'"
rc=0; STUB_MR_PIPELINES_FAIL=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_ci_runs $REPO 5; rc=\$?; . '$D/bin/forge.sh'; echo \$rc \$FG_CI_REFUSED" >"$T/out" 2>"$T/err" || rc=$?
ok "a GitLab pipelines 403 returns the dedicated FG_CI_REFUSED exit code" "[ $rc = 0 ] && [ \"\$(cat '$T/out')\" = '6 6' ]"
# cr_pr_commits of merge requests has no equivalent on GitLab
OUT=$(FORGE=gitlab bash -c ". '$D/bin/forge.sh'; cr_pr_commits $REPO 5; rc=\$?; echo \$rc \$FG_UNSUPPORTED" 2>"$T/err")
ok "cr_pr_commits returns the unsupported exit code FG_UNSUPPORTED" "[ \"\$OUT\" = '5 5' ]"

echo "--- cr_diff (item 1, round 8): raw_diffs is the primary source (complete, with index lines; merge_requests/:iid/diffs"
echo "    leaves \"diff\" empty and has no index lines for a collapsed or too_large file, which this hashes for an earlier review's"
echo "    approval to still hold, so an undetected change there could land unreviewed); /diffs is read in parallel only to check"
echo "    for a collapsed/too_large file missing from the raw diff, and as a 404 fallback on an old GitLab with no such file"
RD=$'diff --git a/a.txt b/a.txt\nindex aaa..bbb 100644\n--- a/a.txt\n+++ b/a.txt\n@@ -1 +1 @@\n-x\n+y\n'
OUT=$(STUB_RAW_DIFF="$RD" STUB_DIFFS_JSON='[{"new_path":"a.txt","old_path":"a.txt","diff":"@@ -1 +1 @@\n-x\n+y\n","new_file":false,"deleted_file":false,"collapsed":false,"too_large":false}]' run "cr_diff $REPO 5")
WANT=$(printf '%s' "$RD")
ok "cr_diff returns the raw_diffs content verbatim, including its index line" "[ \"\$OUT\" = \"\$WANT\" ]"
ok "it never reconstructed a header of its own (no second diff --git line)" "[ \"\$(echo \"\$OUT\" | grep -c '^diff --git')\" = 1 ]"

echo "--- cr_diff: a too_large file whose path appears in the raw diff is fine (raw_diffs has no such limit; only /diffs does)"
RD=$'diff --git a/big.bin b/big.bin\nindex 111..222 100644\nBinary files a/big.bin and b/big.bin differ\n'
OUT=$(STUB_RAW_DIFF="$RD" STUB_DIFFS_JSON='[{"new_path":"big.bin","old_path":"big.bin","diff":"","new_file":false,"deleted_file":false,"collapsed":false,"too_large":true}]' run "cr_diff $REPO 5")
WANT=$(printf '%s' "$RD")
ok "a too_large file that does appear in the raw diff is accepted" "[ \"\$OUT\" = \"\$WANT\" ]"

echo "--- cr_diff: a collapsed file missing from the raw diff is a refusal, never a silent incomplete diff (the security bug this fixes)"
RD=$'diff --git a/other.txt b/other.txt\nindex 111..222 100644\n--- a/other.txt\n+++ b/other.txt\n@@ -1 +1 @@\n-x\n+y\n'
rc=0; STUB_RAW_DIFF="$RD" STUB_DIFFS_JSON='[{"new_path":"other.txt","old_path":"other.txt","diff":"@@ -1 +1 @@\n-x\n+y\n","new_file":false,"deleted_file":false,"collapsed":false,"too_large":false},{"new_path":"huge.bin","old_path":"huge.bin","diff":"","new_file":false,"deleted_file":false,"collapsed":true,"too_large":false}]' bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_diff $REPO 5" >/dev/null 2>"$T/err" || rc=$?
ok "a collapsed file absent from the raw diff refuses rather than hashing an incomplete diff" "[ $rc -ne 0 ]"
ok "the pre round-8 code would have missed this: it only ever read the empty-diff /diffs field for this file, never raw_diffs" "grep -qi 'collapsed or too-large' '$T/err'"

echo "--- cr_diff: a binary file change, a pure file-mode change and a rename, all present in the raw diff, are all accepted as is"
RD=$'diff --git a/pic.png b/pic.png\nindex aaa..bbb 100644\nGIT binary patch\nbinary diff here\n'
OUT=$(STUB_RAW_DIFF="$RD" STUB_DIFFS_JSON='[{"new_path":"pic.png","old_path":"pic.png","diff":"Binary files a/pic.png and b/pic.png differ","new_file":false,"deleted_file":false,"collapsed":false,"too_large":false}]' run "cr_diff $REPO 5")
WANT=$(printf '%s' "$RD")
ok "a binary file diff is passed through unchanged from raw_diffs" "[ \"\$OUT\" = \"\$WANT\" ]"
RD=$'diff --git a/run.sh b/run.sh\nold mode 100644\nnew mode 100755\n'
OUT=$(STUB_RAW_DIFF="$RD" STUB_DIFFS_JSON='[{"new_path":"run.sh","old_path":"run.sh","diff":"","new_file":false,"deleted_file":false,"a_mode":"100644","b_mode":"100755","collapsed":false,"too_large":false}]' run "cr_diff $REPO 5")
WANT=$(printf '%s' "$RD")
ok "a pure file-mode change (no content diff at all) is passed through unchanged from raw_diffs" "[ \"\$OUT\" = \"\$WANT\" ]"
RD=$'diff --git a/old.txt b/new.txt\nsimilarity index 100%\nrename from old.txt\nrename to new.txt\n'
OUT=$(STUB_RAW_DIFF="$RD" STUB_DIFFS_JSON='[{"new_path":"new.txt","old_path":"old.txt","diff":"","new_file":false,"deleted_file":false,"collapsed":false,"too_large":false}]' run "cr_diff $REPO 5")
WANT=$(printf '%s' "$RD")
ok "a pure rename is passed through unchanged from raw_diffs" "[ \"\$OUT\" = \"\$WANT\" ]"

echo "--- cr_diff: an empty diff for a merge request that has changed files is itself a refusal, not treated as no changes"
rc=0; STUB_RAW_DIFF="" STUB_DIFFS_JSON='[{"new_path":"a.txt","old_path":"a.txt","diff":"@@ -1 +1 @@\n-x\n+y\n","new_file":false,"deleted_file":false,"collapsed":false,"too_large":false}]' bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_diff $REPO 5" >/dev/null 2>"$T/err" || rc=$?
ok "an empty raw diff on a merge request with changed files refuses instead of returning an empty diff" "[ $rc -ne 0 ]"

echo "--- cr_diff: raw_diffs 404 (an older, self-hosted GitLab) falls back to reconstructing from /diffs, but only when safe"
OUT=$(STUB_RAWDIFF_404=1 STUB_DIFFS_JSON='[{"new_path":"a.txt","old_path":"a.txt","diff":"@@ -1 +1 @@\n-x\n+y\n","new_file":false,"deleted_file":false,"collapsed":false,"too_large":false}]' run "cr_diff $REPO 5")
ok "a 404 on raw_diffs with no collapsed/too_large/binary/mode-change file falls back to a reconstructed diff from /diffs" "echo \"\$OUT\" | grep -q '^diff --git a/a.txt b/a.txt$' && echo \"\$OUT\" | grep -qx -- '-x' && echo \"\$OUT\" | grep -qx -- '+y'"
OUT=$(STUB_RAWDIFF_404=1 STUB_DIFFS_JSON='[{"new_path":"new.txt","old_path":"new.txt","diff":"@@ -0,0 +1 @@\n+hi\n","new_file":true,"deleted_file":false,"collapsed":false,"too_large":false}]' run "cr_diff $REPO 5")
ok "a new file's --- header reads /dev/null, not a/<path>, in the fallback reconstruction" "echo \"\$OUT\" | grep -qx -- '--- /dev/null'"
OUT=$(STUB_RAWDIFF_404=1 STUB_DIFFS_JSON='[{"new_path":"old.txt","old_path":"old.txt","diff":"@@ -1 +0,0 @@\n-bye\n","new_file":false,"deleted_file":true,"collapsed":false,"too_large":false}]' run "cr_diff $REPO 5")
ok "a deleted file's +++ header reads /dev/null, not b/<path>, in the fallback reconstruction" "echo \"\$OUT\" | grep -qx -- '+++ /dev/null'"
rc=0; STUB_RAWDIFF_404=1 STUB_DIFFS_JSON='[{"new_path":"huge.bin","old_path":"huge.bin","diff":"","new_file":false,"deleted_file":false,"collapsed":false,"too_large":true}]' bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_diff $REPO 5" >/dev/null 2>"$T/err" || rc=$?
ok "a 404 on raw_diffs with a too_large file refuses instead of reconstructing an incomplete diff from /diffs" "[ $rc -ne 0 ]"
rc=0; STUB_RAWDIFF_FAIL=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_diff $REPO 5" >/dev/null 2>"$T/err" || rc=$?
ok "a non-404 failure on raw_diffs propagates as a real error, never a silent fallback" "[ $rc -ne 0 ]"
ok "item 4 (round 9): the reason is printed on stderr" "[ -s '$T/err' ]"

echo "--- cr_diff (item 5b, round 9): a new or deleted file's a_mode/b_mode reads \"0\" (not absent), which must never be mistaken for a mode change"
OUT=$(STUB_RAWDIFF_404=1 STUB_DIFFS_JSON='[{"new_path":"brand-new.txt","old_path":"brand-new.txt","diff":"@@ -0,0 +1 @@\n+hi\n","new_file":true,"deleted_file":false,"a_mode":"0","b_mode":"100644","collapsed":false,"too_large":false}]' run "cr_diff $REPO 5")
ok "adding a file (a_mode 0, b_mode 100644) is not refused as a mode change: it falls back and reconstructs fine" "echo \"\$OUT\" | grep -q '^diff --git a/brand-new.txt b/brand-new.txt$' && echo \"\$OUT\" | grep -qx -- '+hi'"
OUT=$(STUB_RAWDIFF_404=1 STUB_DIFFS_JSON='[{"new_path":"gone.txt","old_path":"gone.txt","diff":"@@ -1 +0,0 @@\n-bye\n","new_file":false,"deleted_file":true,"a_mode":"100644","b_mode":"0","collapsed":false,"too_large":false}]' run "cr_diff $REPO 5")
ok "deleting a file (a_mode 100644, b_mode 0) is not refused as a mode change either" "echo \"\$OUT\" | grep -q '^diff --git a/gone.txt b/gone.txt$' && echo \"\$OUT\" | grep -qx -- '-bye'"
rc=0; STUB_RAWDIFF_404=1 STUB_DIFFS_JSON='[{"new_path":"changed.txt","old_path":"changed.txt","diff":"@@ -1 +1 @@\n-x\n+y\n","new_file":false,"deleted_file":false,"a_mode":"100644","b_mode":"100755","collapsed":false,"too_large":false}]' bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_diff $REPO 5" >/dev/null 2>"$T/err" || rc=$?
ok "a real mode change on a file that is neither new nor deleted is still refused (the check still works for its real case)" "[ $rc -ne 0 ]"

echo "--- cr_diff (item 5a, round 9): collapsed/too_large exist only since GitLab 18.4; an empty diff with neither field present is the same security gap, refused unless it is a pure rename"
rc=0; STUB_RAWDIFF_404=1 STUB_DIFFS_JSON='[{"new_path":"quiet.txt","old_path":"quiet.txt","diff":""}]' bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_diff $REPO 5" >/dev/null 2>"$T/err" || rc=$?
ok "an empty diff on an old GitLab with no collapsed/too_large fields at all is refused, not silently treated as complete" "[ $rc -ne 0 ]"
OUT=$(STUB_RAWDIFF_404=1 STUB_DIFFS_JSON='[{"new_path":"new-name.txt","old_path":"old-name.txt","diff":""}]' run "cr_diff $REPO 5")
ok "a pure rename (old_path != new_path) with an empty diff is accepted: GitLab legitimately has no content diff for it" "echo \"\$OUT\" | grep -q '^diff --git a/old-name.txt b/new-name.txt$'"

echo "--- cr_diff (item 6, round 9): a flagged file is found by its own \"diff --git\" header line, never by its path appearing anywhere in the text"
RD=$'diff --git a/other.txt b/other.txt\nindex aaa..bbb 100644\n--- a/other.txt\n+++ b/other.txt\n@@ -1 +1 @@\n-mentions huge.bin in a comment\n+still does\n'
rc=0; STUB_RAW_DIFF="$RD" STUB_DIFFS_JSON='[{"new_path":"other.txt","old_path":"other.txt","diff":"x","new_file":false,"deleted_file":false,"collapsed":false,"too_large":false},{"new_path":"huge.bin","old_path":"huge.bin","diff":"","new_file":false,"deleted_file":false,"collapsed":true,"too_large":false}]' bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_diff $REPO 5" >/dev/null 2>"$T/err" || rc=$?
ok "huge.bin's own path appearing only inside another file's diff content (not its own header) is not mistaken for its entry: still refused" "[ $rc -ne 0 ]"
RD=$'diff --git a/other.txt b/other.txt\nindex aaa..bbb 100644\n--- a/other.txt\n+++ b/other.txt\n@@ -1 +1 @@\n-x\n+y\ndiff --git a/huge.bin b/huge.bin\nindex ccc..ddd 100644\nBinary files a/huge.bin and b/huge.bin differ\n'
OUT=$(STUB_RAW_DIFF="$RD" STUB_DIFFS_JSON='[{"new_path":"other.txt","old_path":"other.txt","diff":"x","new_file":false,"deleted_file":false,"collapsed":false,"too_large":false},{"new_path":"huge.bin","old_path":"huge.bin","diff":"","new_file":false,"deleted_file":false,"collapsed":true,"too_large":false}]' run "cr_diff $REPO 5")
# shellcheck disable=SC2034 # referenced by the ok/eval assertion below
WANT=$(printf '%s' "$RD")
ok "huge.bin's own \"diff --git\" header line present is accepted" "[ \"\$OUT\" = \"\$WANT\" ]"

echo "--- item 3 and 6: checks (head pipeline jobs, duplicates, allow_failure no longer masks a failure, manual, skipped, canceled)"
OUT=$(STUB_PID=900 STUB_PSHA=abc123 STUB_JOBS_JSON='[{"name":"build","status":"success","allow_failure":false},{"name":"build","status":"failed","allow_failure":false},{"name":"lint","status":"failed","allow_failure":true},{"name":"deploy","status":"manual","allow_failure":false},{"name":"extra","status":"skipped","allow_failure":false},{"name":"flaky","status":"canceled","allow_failure":false},{"name":"test","status":"running","allow_failure":false}]' run "cr_checks $REPO 5")
ok "duplicate job names are both kept (gh pr checks would dedupe; this does not)" "[ \"\$(echo \"\$OUT\" | jq '[.[]|select(.name==\"build\")]|length')\" = 2 ]"
ok "each duplicate keeps its own pass or fail" "echo \"\$OUT\" | jq -e '[.[]|select(.name==\"build\")][0].state==\"pass\" and [.[]|select(.name==\"build\")][1].state==\"fail\"' >/dev/null"
ok "a required job that failed is a fail even with allow_failure true (unclear must never count as passed)" "echo \"\$OUT\" | jq -e '[.[]|select(.name==\"lint\")][0].state==\"fail\"' >/dev/null"
ok "manual is other, not fail (the gate waits rather than guessing)" "echo \"\$OUT\" | jq -e '[.[]|select(.name==\"deploy\")][0].state==\"other\"' >/dev/null"
ok "skipped is other, not fail" "echo \"\$OUT\" | jq -e '[.[]|select(.name==\"extra\")][0].state==\"other\"' >/dev/null"
ok "canceled is fail" "echo \"\$OUT\" | jq -e '[.[]|select(.name==\"flaky\")][0].state==\"fail\"' >/dev/null"
ok "running is pending" "echo \"\$OUT\" | jq -e '[.[]|select(.name==\"test\")][0].state==\"pending\"' >/dev/null"
OUT=$(STUB_PID=900 STUB_PSHA=abc123 STUB_JOBS_JSON='[{"name":"build","status":"success","finished_at":"2026-12-22T10:05:00Z","started_at":"2026-12-22T10:00:00Z","created_at":"2026-12-22T09:55:00Z"},{"name":"test","status":"failed","finished_at":"2026-12-22T10:02:00Z","started_at":"2026-12-22T10:01:00Z","created_at":"2026-12-22T09:55:00Z"},{"name":"lint","status":"running","created_at":"2026-12-22T09:55:00Z"},{"name":"zero","status":"running","started_at":"0001-01-01T00:00:00Z","created_at":"2026-12-22T09:56:00Z"},{"name":"extra","status":"pending"}]' run "cr_checks $REPO 5")
ok "cr_checks carries at from when the job began (started_at, then created_at), not finished_at, ignores the zero timestamp, and is null when absent" "echo \"\$OUT\" | jq -e '[.[]|select(.name==\"build\")][0].at==\"2026-12-22T10:00:00Z\" and [.[]|select(.name==\"test\")][0].at==\"2026-12-22T10:01:00Z\" and [.[]|select(.name==\"lint\")][0].at==\"2026-12-22T09:55:00Z\" and [.[]|select(.name==\"zero\")][0].at==\"2026-12-22T09:56:00Z\" and [.[]|select(.name==\"extra\")][0].at==null' >/dev/null"
OUT=$(STUB_PID=900 STUB_PSHA=abc123 STUB_JOBS_JSON='[{"name":"created","status":"created"},{"name":"pending","status":"pending"},{"name":"waiting","status":"waiting_for_resource"},{"name":"running","status":"running"},{"name":"ok","status":"success"}]' run "cr_checks $REPO 5")
ok "cr_checks marks pending and waiting_for_resource as queued, keeps created, running and success unqueued, and state pending for the unfinished ones" "echo \"\$OUT\" | jq -e '[.[]|select(.name==\"created\")][0].state==\"pending\" and [.[]|select(.name==\"created\")][0].queued==false and [.[]|select(.name==\"pending\")][0].state==\"pending\" and [.[]|select(.name==\"pending\")][0].queued==true and [.[]|select(.name==\"waiting\")][0].state==\"pending\" and [.[]|select(.name==\"waiting\")][0].queued==true and [.[]|select(.name==\"running\")][0].state==\"pending\" and [.[]|select(.name==\"running\")][0].queued==false and [.[]|select(.name==\"ok\")][0].state==\"pass\" and [.[]|select(.name==\"ok\")][0].queued==false' >/dev/null"
OUT=$(STUB_PID=900 STUB_PSHA=abc123 STUB_JOBS_JSON='[{"name":"build","status":"success","allow_failure":false}]' STUB_BRIDGES_JSON='[{"downstream_pipeline":{"id":901}}]' STUB_CHILD_JOBS_JSON='[{"name":"child-test","status":"success","allow_failure":false}]' run "cr_checks $REPO 5")
ok "a child pipeline reached through a trigger job contributes its own jobs" "echo \"\$OUT\" | jq -e '[.[]|select(.name==\"child-test\")][0].state==\"pass\"' >/dev/null"

echo "--- item 4: the trigger job itself is its own check, by name and status, next to its child pipeline's jobs"
OUT=$(STUB_PID=900 STUB_PSHA=abc123 STUB_JOBS_JSON='[{"name":"build","status":"success","allow_failure":false}]' STUB_BRIDGES_JSON='[{"name":"deploy-trigger","status":"success","allow_failure":false,"downstream_pipeline":{"id":901}},{"name":"other-trigger","status":"failed","allow_failure":false}]' STUB_CHILD_JOBS_JSON='[{"name":"child-test","status":"success","allow_failure":false}]' run "cr_checks $REPO 5")
ok "a succeeded trigger job shows up by its own name, next to its child pipeline's jobs" "echo \"\$OUT\" | jq -e '[.[]|select(.name==\"deploy-trigger\")][0].state==\"pass\" and [.[]|select(.name==\"child-test\")][0].state==\"pass\"' >/dev/null"
ok "a trigger job that failed before it ever created a child pipeline is its own fail, not invisible" "echo \"\$OUT\" | jq -e '[.[]|select(.name==\"other-trigger\")][0].state==\"fail\"' >/dev/null"
OUT=$(STUB_PID=900 STUB_PSHA=abc123 STUB_JOBS_JSON='[{"name":"build","status":"success","allow_failure":false}]' STUB_BRIDGES_JSON='[{"downstream_pipeline":{"id":950,"project_id":777}}]' STUB_OTHER_PROJECT_JOBS_JSON='[{"name":"other-proj-test","status":"success","allow_failure":false}]' run "cr_checks $REPO 5")
ok "a child pipeline in another project is read from that project's own numeric id, not the parent's" "echo \"\$OUT\" | jq -e '[.[]|select(.name==\"other-proj-test\")][0].state==\"pass\"' >/dev/null"
ok "the other project's jobs were fetched via projects/777, not the parent's encoded path" "grep -q 'projects/777/pipelines/950/jobs' '$STUB_LOG'"
OUT=$(STUB_PID="" run "cr_checks $REPO 5")
ok "no head_pipeline at all: an empty check list, never a pass" "[ \"\$OUT\" = '[]' ]"
OUT=$(STUB_PID=900 STUB_PSHA=stale-sha run "cr_checks $REPO 5")
ok "a head_pipeline for a stale sha (not the current head): also an empty list" "[ \"\$OUT\" = '[]' ]"
rc=0; STUB_PID=900 STUB_PSHA=abc123 STUB_JOBS_FAIL=1 STUB_PROJECT_BUILDS_ACCESS=enabled bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_checks $REPO 5" >/dev/null 2>"$T/err" || rc=$?
ok "a failed jobs call (CI is on) propagates a generic failure, not CI-off" "[ $rc -ne 0 ] && [ $rc -ne 3 ]"
ok "item 4 (round 9): the reason is printed on stderr" "[ -s '$T/err' ]"
ok "item 2 (round 9): cr_checks's own wrapping message never re-echoes an already-printed-to-stderr value as if it were still captured text (confirmed live on merge request 2 of the real throwaway project, where it printed an empty trailing colon)" "grep -q 'reason above' '$T/err' && ! grep -qE 'for merge request 5: *$' '$T/err'"

echo "--- item (round 9, discovered live on merge request 2 of the real throwaway project): once CI is switched off, reading an existing pipeline's own jobs can 404, not only a brand-new pipeline failing with zero jobs; this is the same permanent CI-off result, confirmed independently, not guessed from the 404 alone"
rc=0; STUB_PID=900 STUB_PSHA=abc123 STUB_JOBS_FAIL=1 STUB_PROJECT_BUILDS_ACCESS=disabled bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_checks $REPO 5" >/dev/null 2>"$T/err" || rc=$?
ok "a failed jobs read while CI is off is the fatal CI-off result (FG_CHECKS_FATAL, exit 3), not a generic error" "[ $rc -eq 3 ]"
ok "the reason names CI being switched off, not a bare 404" "grep -qi 'CI is switched off' '$T/err'"

echo "--- item 3 (round 8): a head pipeline that has definitively ended with zero jobs is a real error, never an empty []"
echo "    (bin/merge.sh would otherwise wait out its whole ~40 minute CI budget for jobs that will never appear)"
rc=0; STUB_PID=900 STUB_PSHA=abc123 STUB_PSTATUS=failed STUB_JOBS_JSON='[]' STUB_FAILURE_REASON="The pipeline failed due to the user not being verified." bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_checks $REPO 5" >/dev/null 2>"$T/err" || rc=$?
ok "a failed pipeline with no jobs at all is an error, not []" "[ $rc -ne 0 ]"
ok "the not-verified GraphQL failureReason is surfaced as owner guidance" "grep -qi 'not verified' '$T/err'"
rc=0; STUB_PID=900 STUB_PSHA=abc123 STUB_PSTATUS=canceled STUB_JOBS_JSON='[]' bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_checks $REPO 5" >/dev/null 2>"$T/err" || rc=$?
ok "a canceled pipeline with no jobs is also an error" "[ $rc -ne 0 ]"
ok "item 4 (round 9): the reason is printed on stderr" "[ -s '$T/err' ]"
rc=0; STUB_PID=900 STUB_PSHA=abc123 STUB_PSTATUS=skipped STUB_JOBS_JSON='[]' bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_checks $REPO 5" >/dev/null 2>"$T/err" || rc=$?
ok "a skipped pipeline with no jobs is also an error" "[ $rc -ne 0 ]"
ok "item 4 (round 9): the reason is printed on stderr" "[ -s '$T/err' ]"
OUT=$(STUB_PID=900 STUB_PSHA=abc123 STUB_PSTATUS=failed STUB_JOBS_JSON='[{"name":"build","status":"failed","allow_failure":false}]' run "cr_checks $REPO 5")
ok "a failed pipeline that does have jobs is unaffected: its real jobs are returned, never an error" "echo \"\$OUT\" | jq -e '[.[]|select(.name==\"build\")][0].state==\"fail\"' >/dev/null"
OUT=$(STUB_PID=900 STUB_PSHA=abc123 STUB_PSTATUS=running STUB_JOBS_JSON='[]' run "cr_checks $REPO 5")
ok "a pipeline still running with no jobs yet is not fatal (it has not ended); an empty list, same as before" "[ \"\$OUT\" = '[]' ]"

echo "--- item 5: child pipeline route fallback and failure propagation"
OUT=$(STUB_PID=900 STUB_PSHA=abc123 STUB_JOBS_JSON='[{"name":"build","status":"success","allow_failure":false}]' STUB_TRIGGER_404=1 STUB_BRIDGES_JSON='[{"downstream_pipeline":{"id":901}}]' STUB_CHILD_JOBS_JSON='[{"name":"old-bridge-child","status":"success","allow_failure":false}]' run "cr_checks $REPO 5")
ok "a 404 on trigger_jobs (older GitLab, before 19.2) falls back to the bridges route" "echo \"\$OUT\" | jq -e '[.[]|select(.name==\"old-bridge-child\")][0].state==\"pass\"' >/dev/null"
rc=0; STUB_PID=900 STUB_PSHA=abc123 STUB_JOBS_JSON='[{"name":"build","status":"success","allow_failure":false}]' STUB_TRIGGER_FORBIDDEN=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_checks $REPO 5" >/dev/null 2>"$T/err" || rc=$?
ok "a non-404 failure on trigger_jobs (403, feature disabled) propagates as a real error, never an empty [] of child jobs" "[ $rc -ne 0 ]"
ok "item 4 (round 9): the reason is printed on stderr" "[ -s '$T/err' ]"
rc=0; STUB_PID=900 STUB_PSHA=abc123 STUB_JOBS_JSON='[{"name":"build","status":"success","allow_failure":false}]' STUB_TRIGGER_500_WITH_404_IN_ID=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_checks $REPO 5" >/dev/null 2>"$T/err" || rc=$?
ok "a pipeline id such as 24041 inside a real error never falsely matches the 404 fallback (exact HTTP phrase only)" "[ $rc -ne 0 ]"
ok "item 4 (round 9): the reason is printed on stderr" "[ -s '$T/err' ]"

echo "--- cr_list_comments: oldest first, system notes excluded, authorIsBot heuristic, pagination, API failure"
OUT=$(run "cr_list_comments $REPO 5")
ok "a system note (GitLab activity, not a comment) is excluded" "[ \"\$(echo \"\$OUT\" | jq 'length')\" = 2 ]"
ok "a bot-named account is authorIsBot true" "echo \"\$OUT\" | jq -e '.[0].author==\"factory-bot\" and .[0].authorIsBot==true' >/dev/null"
ok "the owner's comment is authorIsBot false even though it also ends with the AI signature" "echo \"\$OUT\" | jq -e '.[1].author==\"owner\" and .[1].authorIsBot==false' >/dev/null"
ok "item 3: notes are returned oldest first, matching GitHub's order (the newer owner comment is last)" "echo \"\$OUT\" | jq -e '.[0].id==1 and .[1].id==3' >/dev/null"
ok "the notes call asked GitLab for oldest first explicitly, not relying on its own default (newest first)" "grep -q 'sort=asc&order_by=created_at' '$STUB_LOG'"
rc=0; STUB_NOTES_FAIL=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_list_comments $REPO 5" >/dev/null 2>"$T/err" || rc=$?
ok "a failed notes call propagates failure, not an empty success" "[ $rc -ne 0 ]"
ok "item 4 (round 9): the reason is printed on stderr" "[ -s '$T/err' ]"
ok "the notes call paginates" "grep -q 'merge_requests/5/notes?per_page=100' '$STUB_LOG' && grep -q -- '--paginate' '$STUB_LOG'"

echo "--- item 4: cr_unresolved_threads counts unresolved discussions, not notes"
OUT=$(run "cr_unresolved_threads $REPO 5")
ok "only the discussion with a resolvable, unresolved note counts (one of three)" "[ \"\$OUT\" = 1 ]"
rc=0; STUB_DISC_FAIL=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_unresolved_threads $REPO 5" >/dev/null 2>"$T/err" || rc=$?
ok "a failed discussions call propagates failure" "[ $rc -ne 0 ]"
ok "item 4 (round 9): the reason is printed on stderr" "[ -s '$T/err' ]"

echo "--- cr_list_review_threads carries body, createdAt and the composed note link"
DISC_BODY='[{"id":"d1","notes":[{"id":101,"resolvable":true,"resolved":false,"author":{"id":201,"username":"factory-bot"},"position":{"new_path":"bin/a.sh","new_line":5},"body":"please fix this","created_at":"2026-01-01T00:00:00Z"}]}]'
OUT=$(STUB_DISC_JSON="$DISC_BODY" run "cr_list_review_threads $REPO 5")
ok "the thread body is read from the first note" "echo \"\$OUT\" | jq -e '.[0].body==\"please fix this\"' >/dev/null"
ok "the thread createdAt is read from the first note" "echo \"\$OUT\" | jq -e '.[0].createdAt==\"2026-01-01T00:00:00Z\"' >/dev/null"
ok "the thread url is the merge request note link built from REPO and the note id" "echo \"\$OUT\" | jq -e '.[0].url==\"https://gitlab.example.com/acme/storefront/-/merge_requests/5#note_101\"' >/dev/null"
ok "the thread author is still classified through the Users API bot field" "echo \"\$OUT\" | jq -e '.[0].author==\"factory-bot\" and .[0].authorIsBot==true' >/dev/null"

echo "--- cr_commit_status is unsupported on GitLab and says so"
rc=0; OUT=$(bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_commit_status $REPO abc123 'tests macOS'" 2>"$T/err") || rc=$?
ok "cr_commit_status exits nonzero with a clear stderr message on GitLab" "[ $rc -ne 0 ] && [ -z \"\$OUT\" ] && grep -q 'commit status contexts are not supported on GitLab' '$T/err'"

echo "--- DEV-765: cr_commit_status_url, cr_commit_status_detail, cr_run_state and cr_cancel_run are unsupported on GitLab and say so"
rc=0; OUT=$(bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_commit_status_url $REPO abc123 'tests macOS'" 2>"$T/err") || rc=$?
ok "cr_commit_status_url exits nonzero with a clear stderr message on GitLab and prints nothing" "[ $rc -ne 0 ] && [ -z \"\$OUT\" ] && grep -q 'commit status contexts are not supported on GitLab' '$T/err'"
rc=0; OUT=$(bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_commit_status_detail $REPO abc123 'tests macOS'" 2>"$T/err") || rc=$?
ok "cr_commit_status_detail exits nonzero with a clear stderr message on GitLab and prints nothing" "[ $rc -ne 0 ] && [ -z \"\$OUT\" ] && grep -q 'commit status contexts are not supported on GitLab' '$T/err'"
rc=0; OUT=$(bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_run_state $REPO 4242" 2>"$T/err") || rc=$?
ok "cr_run_state exits FG_UNSUPPORTED with a clear stderr message on GitLab and prints nothing" "[ $rc -eq 5 ] && [ -z \"\$OUT\" ] && grep -q 'not supported on GitLab' '$T/err'"
rc=0; OUT=$(bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_rate_left $REPO" 2>"$T/err") || rc=$?
ok "cr_rate_left exits FG_UNSUPPORTED on GitLab and prints nothing" "[ $rc -eq 5 ] && [ -z \"\$OUT\" ]"
rc=0; OUT=$(bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_cancel_run $REPO 4242" 2>"$T/err") || rc=$?
ok "cr_cancel_run exits FG_UNSUPPORTED with a clear stderr message on GitLab and prints nothing" "[ $rc -eq 5 ] && [ -z \"\$OUT\" ] && grep -q 'not supported on GitLab' '$T/err'"
rc=0; OUT=$(bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_commit_runs $REPO abc123" 2>"$T/err") || rc=$?
ok "cr_commit_runs exits FG_UNSUPPORTED with a clear stderr message on GitLab and prints nothing" "[ $rc -eq 5 ] && [ -z \"\$OUT\" ] && grep -q 'not supported on GitLab' '$T/err'"
rc=0; OUT=$(bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_active_runs $REPO" 2>"$T/err") || rc=$?
ok "cr_active_runs exits FG_UNSUPPORTED with a clear stderr message on GitLab and prints nothing" "[ $rc -eq 5 ] && [ -z \"\$OUT\" ] && grep -q 'not supported on GitLab' '$T/err'"

echo "--- cr_label_list, cr_repo_info (permission from access_level), cr_auth_check, cr_whoami (per host)"
OUT=$(run "cr_label_list $REPO")
ok "cr_label_list returns label names" "[ \"\$OUT\" = bug ]"
rc=0; STUB_LABELS_LIST_FAIL=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_label_list $REPO" >/dev/null 2>"$T/err" || rc=$?
ok "a failed label list call propagates failure, not an empty success" "[ $rc -ne 0 ]"
ok "item 4 (round 9): the reason is printed on stderr" "[ -s '$T/err' ]"
OUT=$(STUB_ACCESS_LEVEL=40 run "cr_repo_info $REPO")
ok "access_level 40 maps to maintain" "echo \"\$OUT\" | jq -e '.defaultBranch==\"main\" and .permission==\"maintain\"' >/dev/null"
OUT=$(STUB_ACCESS_LEVEL=20 run "cr_repo_info $REPO")
ok "access_level 20 maps to read" "[ \"\$(echo \"\$OUT\" | jq -r .permission)\" = read ]"

echo "--- item 4: cr_repo_info also reports ciEnabled and the newest pipeline's own status/failureReason for setup/doctor.sh"
OUT=$(run "cr_repo_info $REPO")
ok "builds_access_level missing (default GitLab response) reads as CI disabled" "[ \"\$(echo \"\$OUT\" | jq -r .ciEnabled)\" = false ]"
ok "no pipeline at all: latestPipelineStatus and latestPipelineFailureReason are both null" "echo \"\$OUT\" | jq -e '.latestPipelineStatus==null and .latestPipelineFailureReason==null' >/dev/null"
OUT=$(STUB_PROJECT_BUILDS_ACCESS=enabled run "cr_repo_info $REPO")
ok "builds_access_level enabled reads as CI enabled" "[ \"\$(echo \"\$OUT\" | jq -r .ciEnabled)\" = true ]"
OUT=$(STUB_PROJECT_BUILDS_ACCESS=enabled STUB_LATEST_PIPELINE_JSON='[{"iid":42,"status":"success"}]' run "cr_repo_info $REPO")
ok "a newest pipeline that succeeded reports its status with no failureReason lookup needed" "[ \"\$(echo \"\$OUT\" | jq -r .latestPipelineStatus)\" = success ] && [ \"\$(echo \"\$OUT\" | jq -r .latestPipelineFailureReason)\" = null ]"
OUT=$(STUB_PROJECT_BUILDS_ACCESS=enabled STUB_LATEST_PIPELINE_JSON='[{"iid":42,"status":"failed"}]' STUB_FAILURE_REASON="The pipeline failed due to the user not being verified." run "cr_repo_info $REPO")
ok "a newest pipeline that failed reads its failureReason via GraphQL" "[ \"\$(echo \"\$OUT\" | jq -r .latestPipelineStatus)\" = failed ] && echo \"\$OUT\" | jq -r .latestPipelineFailureReason | grep -qi 'not being verified'"
ok "the pipelines endpoint was asked for a single page (per_page=1, no --paginate): item 3's 'walked every pipeline' bug" "grep -qE 'pipelines\\?per_page=1[^ ]* --hostname [^ ]+\$' '$STUB_LOG'"
echo "--- item 3 (round 9): CI on, but the pipelines read itself 403s -- never breaks defaultBranch/permission, never guesses a CI-off or not-verified result"
OUT=$(STUB_PROJECT_BUILDS_ACCESS=enabled STUB_PIPELINES_403=1 run "cr_repo_info $REPO")
ok "defaultBranch and permission still come back when the pipelines read itself failed" "echo \"\$OUT\" | jq -e '.defaultBranch==\"main\" and .permission!=null' >/dev/null"
ok "ciEnabled is still reported true (builds_access_level alone decides it, not the pipelines read)" "[ \"\$(echo \"\$OUT\" | jq -r .ciEnabled)\" = true ]"
ok "the pipeline fields are left null, never guessed, when the pipelines read itself failed" "echo \"\$OUT\" | jq -e '.latestPipelineStatus==null and .latestPipelineFailureReason==null' >/dev/null"
ok "cr_auth_check exits 0 when signed in to that host" "run 'cr_auth_check $REPO' >/dev/null; [ \$? = 0 ]"
rc=0; STUB_NOAUTH=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_auth_check $REPO" >/dev/null 2>&1 || rc=$?
ok "cr_auth_check fails when not signed in" "[ $rc -ne 0 ]"
OUT=$(run "cr_whoami $REPO")
ok "cr_whoami returns the signed-in username on that host" "[ \"\$OUT\" = factory-bot ]"
ok "the host travels on every call (--hostname gitlab.example.com)" "grep -q -- '--hostname gitlab.example.com' '$STUB_LOG'"

echo "--- writes: all through glab api -X METHOD --input (never a glab mr/label subcommand), FORGE_READONLY, and item 7's quick-action neutralisation (now done inside bin/forge-gitlab.sh itself, since nodash.sh/shim/glab never sees these calls' text at all)"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write" "$STUB_LOG.body"
bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_comment $REPO 5 --body \$'hello\n/merge\nbye'; cr_label_add $REPO 5 bug; cr_squash_merge $REPO 5 subj body deadbeefdeadbeefdeadbeefdeadbeefdeadbeef" >/dev/null 2>&1
ok "writes go through when FORGE_READONLY is unset" "[ -e '$STUB_LOG.write' ] && [ \"\$(wc -l < '$STUB_LOG.write' | tr -d ' ')\" = 3 ]"
ok "every write used glab api with -X and --input, never a glab mr/label subcommand" "! grep -qE '^glab (mr|label) ' '$STUB_LOG'"
ok "the comment was posted to the notes endpoint (a plain note, never a discussion, which defaults to an unresolved thread)" "grep -q 'merge_requests/5/notes -X POST' '$STUB_LOG'"
ok "a line starting with / in a posted comment is neutralised with a leading space, not removed" "[ \"\$(sed -n 1p '$STUB_LOG.body' | jq -r .body | sed -n 2p)\" = ' /merge' ]"
ok "the neutralised line is not the bare quick action any more" "[ \"\$(sed -n 1p '$STUB_LOG.body' | jq -r .body | grep -cx '/merge')\" = 0 ]"
ok "label_add sends add_labels as a comma-separated string, not a JSON array (the GitLab API's own documented shape)" "[ \"\$(sed -n 2p '$STUB_LOG.body' | jq -r .add_labels)\" = bug ]"
ok "label_add used the merge request edit endpoint (PUT .../merge_requests/:iid), not glab mr update" "grep -q 'merge_requests/5 -X PUT' '$STUB_LOG'"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write" "$STUB_LOG.body"
bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_label_swap $REPO 5 waiting approved" >/dev/null 2>&1
ok "label_swap used the merge request edit endpoint (PUT .../merge_requests/:iid), not two separate calls" "[ \"\$(wc -l < '$STUB_LOG' | tr -d ' ')\" = 1 ] && grep -q 'merge_requests/5 -X PUT' '$STUB_LOG'"
ok "label_swap sent one PUT carrying both add_labels and remove_labels" "[ \"\$(sed -n 1p '$STUB_LOG.body' | jq -r .add_labels)\" = waiting ] && [ \"\$(sed -n 1p '$STUB_LOG.body' | jq -r .remove_labels)\" = approved ]"
rc=0; FORGE_READONLY=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_comment $REPO 5 --body hi" >/dev/null 2>&1 || rc=$?
ok "FORGE_READONLY refuses a GitLab write the same way as a GitHub one" "[ $rc = 99 ]"
rc=0; FORGE_READONLY=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_set_title_body $REPO 5 t '$T/body'" >/dev/null 2>&1 || rc=$?
ok "FORGE_READONLY refuses cr_set_title_body on GitLab with exit 99" "[ $rc = 99 ]"

echo "--- draft create flag is ignored and cr_mark_ready is unsupported"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write" "$STUB_LOG.body"
printf 'body\n' > "$T/body"
OUT=$(bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_create $REPO main factory/ENG-1 'feat: normal' '$T/body' --draft" 2>"$T/err"); rc=$?
ok "GitLab cr_create ignores --draft and creates a normal merge request" "[ $rc = 0 ] && echo \"\$OUT\" | grep -q 'merge_requests/5' && grep -q 'projects/acme%2Fstorefront/merge_requests -X POST' '$STUB_LOG' && ! grep -q '\"draft\"' '$STUB_LOG.body'"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write"
rc=0; OUT=$(bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_mark_ready $REPO 5" 2>"$T/err") || rc=$?
ok "GitLab cr_mark_ready exits FG_UNSUPPORTED with a clear message and calls no glab" "[ $rc = 5 ] && [ -z \"\$OUT\" ] && grep -q 'not supported on GitLab (cr_mark_ready)' '$T/err' && [ ! -s '$STUB_LOG' ]"
rc=0; FORGE_READONLY=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_mark_ready $REPO 5" >/dev/null 2>&1 || rc=$?
ok "FORGE_READONLY refuses cr_mark_ready on GitLab with exit 99" "[ $rc = 99 ]"

echo "--- cr_set_title_body: PUT .../merge_requests/:iid with title and description"
printf '/merge\nbody text\n' > "$T/body"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write" "$STUB_LOG.body"
bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_set_title_body $REPO 5 \$'one \xe2\x80\x94 two' '$T/body'" >/dev/null 2>&1
ok "cr_set_title_body sends exactly one PUT to the merge request endpoint" "[ \"\$(wc -l < '$STUB_LOG' | tr -d ' ')\" = 1 ] && grep -q 'merge_requests/5 -X PUT' '$STUB_LOG' && [ \"\$(wc -l < '$STUB_LOG.write' | tr -d ' ')\" = 1 ]"
ok "cr_set_title_body cleans the title dash and neutralises a leading slash in the description" "[ \"\$(sed -n 1p '$STUB_LOG.body' | jq -r .title)\" = 'one - two' ] && [ \"\$(sed -n 1p '$STUB_LOG.body' | jq -r .description | sed -n 1p)\" = ' /merge' ] && [ \"\$(sed -n 1p '$STUB_LOG.body' | jq -r .description | sed -n 2p)\" = 'body text' ]"
rc=0; STUB_LABEL_EDIT_FAIL=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_set_title_body $REPO 5 t '$T/body'" >/dev/null 2>"$T/err" || rc=$?
ok "a failed cr_set_title_body reports a clear error on stderr" "[ $rc -ne 0 ] && grep -q 'forge-gitlab: could not set the title and description of merge request 5' '$T/err'"

echo "--- item 4 (round 9): write failures also print their reason on stderr"
rc=0; STUB_COMMENT_FAIL=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_comment $REPO 5 --body hi" >/dev/null 2>"$T/err" || rc=$?
ok "a failed comment post propagates failure" "[ $rc -ne 0 ]"
ok "the reason is printed on stderr" "[ -s '$T/err' ]"
rc=0; STUB_LABEL_CREATE_FAIL=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_label_create $REPO bug FBCA04 d" >/dev/null 2>"$T/err" || rc=$?
ok "a failed label create propagates failure" "[ $rc -ne 0 ]"
ok "the reason is printed on stderr" "[ -s '$T/err' ]"
rc=0; STUB_LABEL_EDIT_FAIL=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_label_add $REPO 5 bug" >/dev/null 2>"$T/err" || rc=$?
ok "a failed label add propagates failure" "[ $rc -ne 0 ]"
ok "the reason is printed on stderr" "[ -s '$T/err' ]"
rc=0; STUB_LABEL_EDIT_FAIL=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_label_remove $REPO 5 bug" >/dev/null 2>"$T/err" || rc=$?
ok "a failed label remove propagates failure" "[ $rc -ne 0 ]"
ok "the reason is printed on stderr" "[ -s '$T/err' ]"
rc=0; STUB_LABEL_EDIT_FAIL=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_label_swap $REPO 5 waiting approved" >/dev/null 2>"$T/err" || rc=$?
ok "a failed label swap propagates failure" "[ $rc -ne 0 ]"
ok "the reason is printed on stderr" "[ -s '$T/err' ]"

echo "--- item 1 SECURITY: a carriage return before the / defeats a sed that only checks the start of the LF-delimited line"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write" "$STUB_LOG.body"
bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_comment $REPO 5 --body \$'hello\n\r/merge\nbye'" >/dev/null 2>&1
ok "a line that was literally CR then /merge is also neutralised: GitLab deletes carriage returns before checking for a quick action, so stripping them first (then adding the leading space) is required, not optional" "[ \"\$(sed -n 1p '$STUB_LOG.body' | jq -r .body | sed -n 2p)\" = ' /merge' ] && [ \"\$(sed -n 1p '$STUB_LOG.body' | jq -r .body | grep -cx '/merge')\" = 0 ]"
ok "no carriage return survives into the posted text at all (never relying on GitLab to delete it on its own)" "! od -c '$STUB_LOG.body' | tr -s ' ' '\\n' | grep -qx '\\\\r'"

echo "--- item 7 (dashes): em and en dashes in a posted comment are rewritten, the same cleaning nodash.sh used to do for glab mr/label subcommands"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write" "$STUB_LOG.body"
bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_comment $REPO 5 --body \$'one \xe2\x80\x94 two \xe2\x80\x93 three'" >/dev/null 2>&1
ok "an em dash and an en dash in a comment body are both rewritten to a plain hyphen" "[ \"\$(sed -n 1p '$STUB_LOG.body' | jq -r .body)\" = 'one - two - three' ]"

echo "--- item 6: squash merge squashes, requires a validated sha, and uses no merge_when_pipeline_succeeds field (no auto-merge)"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write" "$STUB_LOG.body"
bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_squash_merge $REPO 5 'Subject line' 'Body text' deadbeefdeadbeefdeadbeefdeadbeefdeadbeef" >/dev/null 2>&1
ok "squash merge used the merge endpoint (PUT .../merge_requests/:iid/merge), not glab mr merge" "grep -q 'merge_requests/5/merge -X PUT' '$STUB_LOG'"
ok "squash merge sets squash true" "[ \"\$(sed -n 1p '$STUB_LOG.body' | jq -r .squash)\" = true ]"
ok "squash merge pins the expected head with sha" "[ \"\$(sed -n 1p '$STUB_LOG.body' | jq -r .sha)\" = deadbeefdeadbeefdeadbeefdeadbeefdeadbeef ]"
ok "squash merge never sets merge_when_pipeline_succeeds (there is no auto-merge any more)" "[ \"\$(sed -n 1p '$STUB_LOG.body' | jq 'has(\"merge_when_pipeline_succeeds\")')\" = false ]"
ok "squash merge carries both the subject and the body in one squash_commit_message" "[ \"\$(sed -n 1p '$STUB_LOG.body' | jq -r .squash_commit_message)\" = \$'Subject line\n\nBody text' ]"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write" "$STUB_LOG.body"
rc=0; bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_squash_merge $REPO 5 subj body ''" >/dev/null 2>"$T/err" || rc=$?
ok "an empty expected head sha refuses the merge instead of calling glab at all" "[ $rc -ne 0 ] && [ ! -e '$STUB_LOG.write' ]"
rc=0; bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_squash_merge $REPO 5 subj body not-a-sha" >/dev/null 2>"$T/err" || rc=$?
ok "a malformed (non hex, wrong length) expected head sha also refuses the merge" "[ $rc -ne 0 ] && [ ! -e '$STUB_LOG.write' ]"

echo "--- item 7: update from base always rebases and polls rebase_in_progress with include_rebase_in_progress=true"
: > "$STUB_LOG"
OUT=$(STUB_RIP=false STUB_BASE_SHA=samehead STUB_TARGET_HEAD=samehead run "cr_update_from_base $REPO 5")
ok "update from base calls the rebase endpoint (PUT .../merge_requests/:iid/rebase; no merge-the-target-in endpoint exists on GitLab)" "grep -q 'merge_requests/5/rebase -X PUT' '$STUB_LOG'"
ok "it polls with include_rebase_in_progress=true (the plain field is unreliable: confirmed live it reads back null)" "grep -q 'include_rebase_in_progress=true' '$STUB_LOG'"
ok "it reports updated once rebase finished and the branch truly contains the target's head" "[ \"\$OUT\" = updated ]"
# shellcheck disable=SC2034 # referenced by the ok/eval assertion below
OUT=$(STUB_RIP=false STUB_MERGE_ERROR='Rebase failed: conflict' run "cr_update_from_base $REPO 5")
ok "it reports conflict when GitLab recorded a merge_error mentioning one" "[ \"\$OUT\" = conflict ]"
rc=0; STUB_REBASE_FAIL=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_update_from_base $REPO 5" >/dev/null 2>"$T/err" || rc=$?
ok "a failed rebase call is an error (api error, retry later), never printed as updated" "[ $rc -ne 0 ]"
ok "item 4 (round 9): the reason is printed on stderr" "[ -s '$T/err' ]"
rc=0; STUB_RIP=false STUB_STATUS_READ_FAIL=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_update_from_base $REPO 5" >/dev/null 2>"$T/err" || rc=$?
ok "a status that cannot be read back after the rebase call is also an error, never updated" "[ $rc -ne 0 ]"
ok "item 4 (round 9): the reason is printed on stderr" "[ -s '$T/err' ]"
rc=0; STUB_RIP=true bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_update_from_base $REPO 5" >/dev/null 2>"$T/err" || rc=$?
ok "rebase_in_progress staying true past the wait window is a timeout error, never updated" "[ $rc -ne 0 ]"
ok "item 4 (round 9): the reason is printed on stderr" "[ -s '$T/err' ]"
rc=0; STUB_RIP=false STUB_BASE_SHA=oldhead STUB_TARGET_HEAD=newerhead bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_update_from_base $REPO 5" >/dev/null 2>"$T/err" || rc=$?
ok "a diff base that still does not match the target branch's current head is an error, not updated (detailed_merge_status's need_rebase does not cover every merge method)" "[ $rc -ne 0 ]"
ok "item 4 (round 9): the reason is printed on stderr" "[ -s '$T/err' ]"

echo "--- cr_compare_diff, cr_merge_base, cr_compare_files (DEV-237: bin/merge.sh's patch-id and base-window approval check)"
OUT=$(STUB_COMPARE_DIFFS_JSON='[{"old_path":"a.txt","new_path":"a.txt","diff":"@@ -1 +1 @@\n-x\n+y\n","new_file":false,"deleted_file":false}]' run "cr_compare_diff $REPO main abc123")
ok "cr_compare_diff reconstructs a unified diff from the compare endpoint's diffs array" "echo \"\$OUT\" | grep -q '^diff --git a/a.txt b/a.txt$' && echo \"\$OUT\" | grep -qx -- '-x' && echo \"\$OUT\" | grep -qx -- '+y'"
ok "it asked GitLab's own repository/compare endpoint with from/to, never --jq" "grep -q 'repository/compare?from=main&to=abc123' '$STUB_LOG'"
OUT=$(STUB_COMPARE_DIFFS_JSON='[{"old_path":"n.txt","new_path":"n.txt","diff":"@@ -0,0 +1 @@\n+hi\n","new_file":true,"deleted_file":false}]' run "cr_compare_diff $REPO main abc123")
ok "a new file's --- header reads /dev/null in the reconstruction" "echo \"\$OUT\" | grep -qx -- '--- /dev/null'"
ok "a new file with no mode reported adds no new file mode line" "! echo \"\$OUT\" | grep -q 'mode '"
OUT=$(STUB_COMPARE_DIFFS_JSON='[{"old_path":"o.txt","new_path":"o.txt","diff":"@@ -1 +0,0 @@\n-bye\n","new_file":false,"deleted_file":true}]' run "cr_compare_diff $REPO main abc123")
ok "a deleted file's +++ header reads /dev/null in the reconstruction" "echo \"\$OUT\" | grep -qx -- '+++ /dev/null'"

echo "--- cr_compare_diff: a_mode/b_mode (PR 19 discussion r4940708073: a GitLab mode change must not be discarded from the comparison fingerprint)"
OUT=$(STUB_COMPARE_DIFFS_JSON='[{"old_path":"run.sh","new_path":"run.sh","diff":"@@ -1 +1 @@\n-x\n+y\n","new_file":false,"deleted_file":false,"a_mode":"100644","b_mode":"100755"}]' run "cr_compare_diff $REPO main abc123")
ok "a mode change on an otherwise-modified file is represented as its own old mode/new mode header lines, the way git itself writes a mode change" "echo \"\$OUT\" | grep -qx -- 'old mode 100644' && echo \"\$OUT\" | grep -qx -- 'new mode 100755'"
OUT=$(STUB_COMPARE_DIFFS_JSON='[{"old_path":"run.sh","new_path":"run.sh","diff":"@@ -1 +1 @@\n-x\n+y\n","new_file":false,"deleted_file":false,"a_mode":"100644","b_mode":"100644"}]' run "cr_compare_diff $REPO main abc123")
ok "an unchanged mode adds no old mode/new mode lines" "! echo \"\$OUT\" | grep -q 'mode 1'"
OUT=$(STUB_COMPARE_DIFFS_JSON='[{"old_path":"n.txt","new_path":"n.txt","diff":"@@ -0,0 +1 @@\n+hi\n","new_file":true,"deleted_file":false,"a_mode":"0","b_mode":"100644"}]' run "cr_compare_diff $REPO main abc123")
ok "a new file's a_mode of 0 is never mistaken for a mode change (only git's new file mode line, no old/new mode pair)" "! echo \"\$OUT\" | grep -q 'old mode' && ! echo \"\$OUT\" | grep -q '^new mode' && echo \"\$OUT\" | grep -qx -- 'new file mode 100644'"
# PR 19: a newly added file's mode was discarded from the comparison reconstruction, so the same still-new file later made
# executable produced byte-identical reconstructed text and patch id, carrying an approval over an unreviewed mode change.
OUT=$(STUB_COMPARE_DIFFS_JSON='[{"old_path":"n.sh","new_path":"n.sh","diff":"@@ -0,0 +1 @@\n+hi\n","new_file":true,"deleted_file":false,"a_mode":"0","b_mode":"100644"}]' run "cr_compare_diff $REPO main abc123")
ok "a newly added file with mode 100644 emits new file mode 100644" "echo \"\$OUT\" | grep -qx -- 'new file mode 100644'"
DIFF644="$OUT"
OUT=$(STUB_COMPARE_DIFFS_JSON='[{"old_path":"n.sh","new_path":"n.sh","diff":"@@ -0,0 +1 @@\n+hi\n","new_file":true,"deleted_file":false,"a_mode":"0","b_mode":"100755"}]' run "cr_compare_diff $REPO main abc123")
ok "the same newly added file with mode 100755 emits new file mode 100755" "echo \"\$OUT\" | grep -qx -- 'new file mode 100755'"
DIFF755="$OUT"
ok "a new file added with mode 100644 reconstructs a different comparison than the same file added with 100755" "[ \"\$DIFF644\" != \"\$DIFF755\" ]"
PID644=$(printf '%s\n' "$DIFF644" | git patch-id --verbatim | cut -d' ' -f1)
PID755=$(printf '%s\n' "$DIFF755" | git patch-id --verbatim | cut -d' ' -f1)
ok "git patch-id --verbatim differs between new file mode 100644 and 100755" "[ -n \"$PID644\" ] && [ -n \"$PID755\" ] && [ \"$PID644\" != \"$PID755\" ]"
. "$D/bin/diff-checks.sh"
printf '%s\n' "$DIFF644" > "$T/new644.diff"; diff_fingerprints "$T/new644.diff"; SHAPE644=$PATCH_SHAPE
printf '%s\n' "$DIFF755" > "$T/new755.diff"; diff_fingerprints "$T/new755.diff"; SHAPE755=$PATCH_SHAPE
ok "merge.sh's PATCH_SHAPE also differs for the new file mode line, so a mode change is never carried on a patch-id collision alone" "[ -n \"$SHAPE644\" ] && [ -n \"$SHAPE755\" ] && [ \"$SHAPE644\" != \"$SHAPE755\" ]"
OUT=$(STUB_COMPARE_DIFFS_JSON='[{"old_path":"o.txt","new_path":"o.txt","diff":"@@ -1 +0,0 @@\n-bye\n","new_file":false,"deleted_file":true,"a_mode":"100644","b_mode":"0"}]' run "cr_compare_diff $REPO main abc123")
ok "a deleted file's b_mode of 0 is never mistaken for a mode change" "! echo \"\$OUT\" | grep -q 'mode 1'"

echo "--- cr_compare_diff: collapsed/too_large/binary files (PR 19 discussion r4940999956: an incomplete comparison must never be fingerprinted as complete)"
rc=0; STUB_COMPARE_DIFFS_JSON='[{"old_path":"other.txt","new_path":"other.txt","diff":"@@ -1 +1 @@\n-x\n+y\n","new_file":false,"deleted_file":false},{"old_path":"huge.bin","new_path":"huge.bin","diff":"","new_file":false,"deleted_file":false,"collapsed":true,"too_large":false}]' bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_compare_diff $REPO main abc123" >/dev/null 2>"$T/err" || rc=$?
ok "a collapsed file in the compare endpoint's own diffs array refuses rather than fingerprinting a reconstructed, incomplete entry" "[ $rc -ne 0 ]"
ok "the reason names the collapsed/too-large/incomplete file" "grep -qi 'collapsed' '$T/err'"
rc=0; STUB_COMPARE_DIFFS_JSON='[{"old_path":"huge.bin","new_path":"huge.bin","diff":"","new_file":false,"deleted_file":false,"collapsed":false,"too_large":true}]' bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_compare_diff $REPO main abc123" >/dev/null 2>"$T/err" || rc=$?
ok "a too_large file in the compare endpoint's own diffs array also refuses" "[ $rc -ne 0 ]"
rc=0; STUB_COMPARE_DIFFS_JSON='[{"old_path":"pic.png","new_path":"pic.png","diff":"Binary files a/pic.png and b/pic.png differ","new_file":false,"deleted_file":false}]' bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_compare_diff $REPO main abc123" >/dev/null 2>"$T/err" || rc=$?
ok "a binary marker diff in the compare endpoint's own diffs array also refuses" "[ $rc -ne 0 ]"
rc=0; STUB_COMPARE_TIMEOUT=true STUB_COMPARE_DIFFS_JSON='[{"old_path":"a.txt","new_path":"a.txt","diff":"@@ -1 +1 @@\n-x\n+y\n","new_file":false,"deleted_file":false}]' bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_compare_diff $REPO main abc123" >/dev/null 2>"$T/err" || rc=$?
ok "compare_timeout true (GitLab's own size-limit/timeout signal) also refuses, even with no file individually flagged" "[ $rc -ne 0 ]"
ok "the reason mentions compare_timeout" "grep -qi 'compare_timeout' '$T/err'"
OUT=$(STUB_COMPARE_DIFFS_JSON='[{"old_path":"old-name.txt","new_path":"new-name.txt","diff":"","new_file":false,"deleted_file":false,"collapsed":false,"too_large":false}]' run "cr_compare_diff $REPO main abc123")
ok "a pure rename with an empty diff (old_path != new_path) is still fine, not refused" "echo \"\$OUT\" | grep -qx -- 'diff --git a/old-name.txt b/new-name.txt'"

rc=0; STUB_COMPARE_FAIL=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_compare_diff $REPO main abc123" >/dev/null 2>"$T/err" || rc=$?
ok "a failed compare call propagates failure, not an empty success" "[ $rc -ne 0 ]"
ok "the reason is printed on stderr" "[ -s '$T/err' ]"
OUT=$(STUB_MERGE_BASE_SHA=realmergebasesha run "cr_merge_base $REPO main abc123")
ok "cr_merge_base returns the merge-base commit id from GitLab's own merge_base endpoint" "[ \"\$OUT\" = realmergebasesha ]"
ok "it asked GitLab's own repository/merge_base endpoint with refs[], never --jq" "grep -q 'repository/merge_base?refs\[\]=main&refs\[\]=abc123' '$STUB_LOG'"
OUT=$(STUB_TARGET_HEAD=targethead run "cr_branch_tip $REPO main")
ok "cr_branch_tip returns the branch head commit id from the branch endpoint" "[ \"\$OUT\" = targethead ] && grep -q 'repository/branches/main' '$STUB_LOG'"
rc=0; STUB_BRANCH_FAIL=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_branch_tip $REPO main" >/dev/null 2>"$T/err" || rc=$?
ok "a failed branch tip read propagates failure with a reason on stderr" "[ $rc -ne 0 ] && [ -s '$T/err' ]"
rc=0; STUB_MERGE_BASE_FAIL=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_merge_base $REPO main abc123" >/dev/null 2>"$T/err" || rc=$?
ok "a failed merge_base call propagates failure" "[ $rc -ne 0 ]"
ok "the reason is printed on stderr" "[ -s '$T/err' ]"
rc=0; STUB_MERGE_BASE_EMPTY=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_merge_base $REPO main abc123" >/dev/null 2>"$T/err" || rc=$?
ok "no merge base in the response (refs never diverged from a common history) is a failure, never a blank success" "[ $rc -ne 0 ]"
OUT=$(STUB_COMPARE_DIFFS_JSON='[{"old_path":"a.txt","new_path":"a.txt","diff":"@@ -1 +1 @@\n-x\n+y\n","new_file":false,"deleted_file":false},{"old_path":"b.txt","new_path":"c.txt","diff":"","new_file":false,"deleted_file":false}]' run "cr_compare_files $REPO main abc123")
ok "cr_compare_files returns the changed file paths (new_path, falling back to old_path for a path-only rename)" "[ \"\$(echo \"\$OUT\" | sort)\" = \"\$(printf 'a.txt\nc.txt' | sort)\" ]"
rc=0; STUB_COMPARE_FAIL=1 bash -c "FORGE=gitlab; . '$D/bin/forge.sh'; cr_compare_files $REPO main abc123" >/dev/null 2>"$T/err" || rc=$?
ok "a failed compare call for cr_compare_files propagates failure" "[ $rc -ne 0 ]"

echo "--- no test can reach a real glab or gh"
ok "every glab call in this suite was caught by the stub (none fell through unexpectedly)" "[ ! -e '$STUB_LOG.bad' ]"
ok "the stub path is the only gh and glab on PATH for this suite" "[ \"\$(command -v glab)\" = '$T/stub/glab' ] && [ \"\$(command -v gh)\" = '$T/stub/gh' ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
