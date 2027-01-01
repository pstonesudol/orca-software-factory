#!/bin/bash
# shellcheck disable=SC2034
# tests/forge-suite.sh [REPO_DIR]
# Tests for bin/forge.sh and bin/forge-github.sh on their own: the normalised shapes, the default forge, an unknown or
# unsupported ("gitlab") forge value, the FORGE_READONLY write guard, and that no script outside the allowed files runs gh.
# Stub gh in a temp folder; never touches your real gh, orca or network.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-forge-suite.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/stub"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
# Find the value right after a literal --jq, so "pr view" and the comments call can run it for real against a realistic
# raw GitHub payload below, instead of a hand-written final value: that is the only way a test can catch a broken jq
# expression (an object field that disappears instead of being null, a bucket that swallows a state it should keep).
JQEXPR=""; prev=""
for a in "$@"; do [ "$prev" = "--jq" ] && JQEXPR="$a"; prev="$a"; done
case "$*" in
  "pr view 5 -R acme/repo "*)
    MC="$STUB_MERGECOMMIT"; if [ -n "$MC" ]; then MCOBJ='{"oid":"'"$MC"'"}'; else MCOBJ=null; fi
    MSS="$STUB_MERGESTATE"; [ -n "$MSS" ] || MSS=CLEAN
    MRG="$STUB_MERGEABLE"; [ -n "$MRG" ] || MRG=MERGEABLE
    CHK="$STUB_CHECKS_JSON"; [ -n "$CHK" ] || CHK="[]"
    PRST="$STUB_PRSTATE"; [ -n "$PRST" ] || PRST=OPEN
    EXTRA=""
    [ -n "$STUB_IS_CROSS" ] && EXTRA="$EXTRA,\"isCrossRepository\":$STUB_IS_CROSS"
    [ -n "$STUB_MAINTAINER_CAN_MODIFY" ] && EXTRA="$EXTRA,\"maintainerCanModify\":$STUB_MAINTAINER_CAN_MODIFY"
    [ -n "$STUB_IS_DRAFT" ] && EXTRA="$EXTRA,\"isDraft\":$STUB_IS_DRAFT"
    [ -n "$STUB_ADDITIONS" ] && EXTRA="$EXTRA,\"additions\":$STUB_ADDITIONS"
    [ -n "$STUB_DELETIONS" ] && EXTRA="$EXTRA,\"deletions\":$STUB_DELETIONS"
    RAW='{"number":5,"state":"'"$PRST"'","title":"t","body":"b","headRefName":"factory/ENG-1","headRefOid":"abc123","baseRefName":"main","labels":[{"name":"needs-human"}],"mergeStateStatus":"'"$MSS"'","mergeable":"'"$MRG"'","mergedAt":null,"createdAt":"2026-01-01T00:00:00Z","mergeCommit":'"$MCOBJ"',"files":[],"statusCheckRollup":'"$CHK"'}'
    if [ -n "$EXTRA" ]; then RAW="${RAW%\}}$EXTRA}"; fi
    if [ -n "$JQEXPR" ]; then echo "$RAW" | jq -c "$JQEXPR"; else echo "$RAW"; fi
    exit 0;;
  "pr list --repo acme/repo "*)
    if [ -n "$STUB_LIST_RAW" ]; then
      PLJ="$STUB_LIST_RAW"
    else
      PLJ='[{"number":5,"state":"open","createdAt":"2026-01-01T00:00:00Z"}]'
    fi
    if [ -n "$JQEXPR" ]; then echo "$PLJ" | jq -c "$JQEXPR"; else echo "$PLJ"; fi
    exit 0;;
  "api repos/acme/repo/pulls/5/commits --paginate --jq "*)
    [ "$STUB_PR_COMMITS_FAIL" = 1 ] && { echo "stub pull commits failure" >&2; exit 1; }
    PCJ="$STUB_PR_COMMITS_JSON"
    [ -n "$PCJ" ] || PCJ='[{"sha":"c1","parents":[{"sha":"p0"}],"commit":{"message":"one","committer":{"date":"2026-01-02T00:00:00Z"}}},{"sha":"c2","parents":[{"sha":"p0"},{"sha":"p1"}],"commit":{"message":"merge main","committer":{"date":"2026-01-03T00:00:00Z"}}}]'
    printf '%s' "$PCJ" | jq -c "$JQEXPR"
    exit 0;;
  "api repos/acme/repo/actions/runs?branch=factory%2FENG-1&per_page=100 --paginate --jq "*)
    [ "$STUB_CI_RUNS_FAIL" = 1 ] && { echo "stub ci runs failure" >&2; exit 1; }
    CRJ="$STUB_CI_RUNS_JSON"
    [ -n "$CRJ" ] || CRJ='{"total_count":1,"workflow_runs":[{"id":11,"name":"CI","created_at":"2026-01-02T00:00:00Z","run_started_at":"2026-01-02T00:00:00Z","updated_at":"2026-01-02T00:20:00Z","head_sha":"abc123","conclusion":"success"}]}'
    printf '%s' "$CRJ" | jq -c "$JQEXPR"
    exit 0;;
  "api repos/acme/repo/actions/runs?head_sha=abc123&per_page=100 --paginate --jq "*)
    if [ "${STUB_COMMIT_RUNS_FAIL:-0}" = 1 ]; then echo "stub commit runs failure" >&2; exit 1; fi
    if [ -n "${STUB_COMMIT_RUNS_RAW:-}" ]; then printf '%s\n' "$STUB_COMMIT_RUNS_RAW"; exit 0; fi
    if [ -n "${STUB_COMMIT_RUNS_JSON:-}" ]; then
      printf '%s' "$STUB_COMMIT_RUNS_JSON" | jq -c '.[] | {id,name,attempt,status,conclusion,headSha:(.headSha//.head_sha),createdAt:(.createdAt//.created_at)}'
      exit 0
    fi
    [ "$STUB_CI_RUNS_FAIL" = 1 ] && { echo "stub ci runs failure" >&2; exit 1; }
    CRJ="$STUB_CI_RUNS_SHA_JSON"
    [ -n "$CRJ" ] || CRJ='{"total_count":1,"workflow_runs":[{"id":11,"name":"CI","created_at":"2026-01-02T00:00:00Z","run_started_at":"2026-01-02T00:00:00Z","updated_at":"2026-01-02T00:20:00Z","head_sha":"abc123","conclusion":"success"}]}'
    printf '%s' "$CRJ" | jq -c "$JQEXPR"
    exit 0;;
  "api repos/acme/repo/actions/runs/"*"/jobs?per_page=100 --paginate --jq "*)
    _rid=${2#repos/acme/repo/actions/runs/}; _rid=${_rid%%/*}
    if [ "$_rid" = 4242 ] && [ "${STUB_RUN_JOBS_FAIL:-0}" = 1 ]; then echo "stub run jobs failure" >&2; exit 1; fi
    if [ "$_rid" = 4242 ] && [ -n "${STUB_RUN_JOBS_RAW:-}" ]; then printf '%s\n' "$STUB_RUN_JOBS_RAW"; exit 0; fi
    if [ "$_rid" = 4242 ] && [ -n "${STUB_RUN_JOBS_JSON:-}" ]; then
      printf '%s' "$STUB_RUN_JOBS_JSON" | jq -c '.[] | {id,name,status,conclusion}'
      exit 0
    fi
    [ "$STUB_CI_JOBS_FAIL" = 1 ] && { echo "stub ci jobs failure" >&2; exit 1; }
    JBJ="$STUB_CI_JOBS_JSON"
    [ -n "$JBJ" ] || JBJ='{"total_count":1,"jobs":[{"id":101,"name":"test","created_at":"2026-01-02T00:00:00Z","started_at":"2026-01-02T00:00:05Z","completed_at":"2026-01-02T00:20:00Z","conclusion":"success"}]}'
    printf '%s' "$JBJ" | jq -c "$JQEXPR"
    exit 0;;
  "api repos/acme/repo/issues/5/events --paginate --jq "*)
    [ "$STUB_LABEL_EVENTS_FAIL" = 1 ] && { echo "stub label events failure" >&2; exit 1; }
    LEJ="$STUB_LABEL_EVENTS_JSON"
    [ -n "$LEJ" ] || LEJ='[{"event":"labeled","label":{"name":"merge-approved"},"created_at":"2026-01-02T00:00:00Z"},{"event":"labeled","label":{"name":"other"},"created_at":"2026-01-02T00:01:00Z"}]'
    printf '%s' "$LEJ" | jq -c "$JQEXPR"
    exit 0;;
  "api repos/acme/repo/pulls/"*"/files?per_page=100 "*)
    [ "$STUB_PULL_FILES_FAIL" = 1 ] && { echo "stub pull files failure" >&2; exit 1; }
    PFJ="$STUB_PULL_FILES_JSON"
    [ -n "$PFJ" ] || PFJ='[{"filename":"a.txt","previous_filename":null,"additions":1,"deletions":1}]'
    if [ -n "$JQEXPR" ]; then echo "$PFJ" | jq -c "$JQEXPR"; else echo "$PFJ"; fi
    exit 0;;
  "pr diff 5 -R acme/repo") echo "diff --git a b"; exit 0;;
  "api -H Accept: application/vnd.github.v3.diff repos/acme/repo/compare/main...abc123")
    [ "$STUB_COMPARE_FAIL" = 1 ] && { echo "stub compare failure" >&2; exit 1; }
    echo "${STUB_COMPARE_DIFF:-diff --git a b}"; exit 0;;
  "api repos/acme/repo/compare/main...abc123 --jq .merge_base_commit.sha")
    [ "$STUB_MERGE_BASE_FAIL" = 1 ] && { echo "stub merge-base failure" >&2; exit 1; }
    echo "${STUB_MERGE_BASE_SHA:-mbsha000}"; exit 0;;
  "api repos/acme/repo/branches/main --jq .commit.sha")
    [ "$STUB_BRANCH_TIP_FAIL" = 1 ] && { echo "stub branch tip failure" >&2; exit 1; }
    echo "${STUB_BRANCH_TIP_SHA:-basetip000}"; exit 0;;
  "api repos/acme/repo/rules/branches/main")
    [ "${STUB_RULES_FAIL:-0}" = 1 ] && { echo "${STUB_RULES_FAIL_TEXT:-stub rules failure}" >&2; exit 1; }
    if [ -n "${STUB_RULES_JSON:-}" ]; then printf '%s\n' "$STUB_RULES_JSON"; else echo "[]"; fi
    exit 0;;
  "api repos/acme/repo/branches/main/protection")
    [ "${STUB_PROTECTION_FAIL:-0}" = 1 ] && { echo "${STUB_PROTECTION_FAIL_TEXT:-stub protection failure}" >&2; exit 1; }
    if [ -n "${STUB_PROTECTION_JSON:-}" ]; then printf '%s\n' "$STUB_PROTECTION_JSON"; else echo '{"required_status_checks":{"strict":false}}'; fi
    exit 0;;
  "api -X POST repos/acme/repo/git/refs "*)
    echo "WRITE-CALLED" >> "$STUB_LOG.write"
    echo '{"ref":"refs/heads/factory/batch/test-app-1","object":{"sha":"basetip000"}}'; exit 0;;
  "api -X DELETE repos/acme/repo/git/refs/heads/"*)
    echo "WRITE-CALLED" >> "$STUB_LOG.write"
    [ "${STUB_DELETE_BRANCH_MISSING:-0}" = 1 ] && { echo "gh: Reference does not exist (HTTP 422)" >&2; exit 1; }
    [ "${STUB_DELETE_BRANCH_FAIL:-0}" = 1 ] && { echo "gh: HTTP 500" >&2; exit 1; }
    exit 0;;
  "api -X POST repos/acme/repo/merges "*)
    echo "WRITE-CALLED" >> "$STUB_LOG.write"
    case "${STUB_MERGE_INTO_MODE:-merged}" in
      conflict) echo 'gh: Merge conflict (HTTP 409)' >&2; exit 1;;
      error) echo 'gh: server error (HTTP 500)' >&2; exit 1;;
      uptodate) exit 0;;
      *) echo '{"sha":"mergedsha"}'; exit 0;;
    esac;;
  "api repos/acme/repo/commits/abc123/check-runs?per_page=100 --paginate --jq "*)
    [ "${STUB_COMMIT_CHECKS_FAIL:-0}" = 1 ] && { echo "stub commit check-runs failure" >&2; exit 1; }
    CRJ="$STUB_COMMIT_CHECKS_RAW"
    [ -n "$CRJ" ] || CRJ='{"total_count":2,"check_runs":[{"name":"build","status":"completed","conclusion":"SUCCESS","started_at":"2026-01-01T00:00:00Z"},{"name":"test","status":"queued","conclusion":null,"started_at":null,"created_at":"2026-01-01T00:00:05Z"}]}' 
    printf '%s' "$CRJ" | jq -c "$JQEXPR"; exit 0;;
  "api repos/acme/repo/commits/abc123/statuses?per_page=100 --paginate --jq "*)
    [ "${STUB_COMMIT_STATUSES_FAIL:-0}" = 1 ] && { echo "stub commit statuses failure" >&2; exit 1; }
    SRJ="$STUB_COMMIT_STATUSES_RAW"
    [ -n "$SRJ" ] || SRJ='[]'
    printf '%s' "$SRJ" | jq -c "$JQEXPR"; exit 0;;
  "api repos/acme/repo/commits/abc123 --jq .commit.tree.sha")
    [ "${STUB_COMMIT_TREE_FAIL:-0}" = 1 ] && { echo "stub commit tree failure" >&2; exit 1; }
    echo "${STUB_COMMIT_TREE_SHA:-tree123}"; exit 0;;
  "api repos/acme/repo/compare/main...abc123 --jq .files[].filename")
    [ "$STUB_COMPARE_FILES_FAIL" = 1 ] && { echo "stub compare files failure" >&2; exit 1; }
    for f in ${STUB_COMPARE_FILES:-a.txt b.txt}; do echo "$f"; done; exit 0;;
  "api repos/acme/repo/issues/5/comments "*)
    [ "$STUB_COMMENTS_FAIL" = 1 ] && { echo "stub comments failure" >&2; exit 1; }
    CJ="$STUB_COMMENTS_JSON"
    [ -n "$CJ" ] || CJ='[{"id":1,"body":"routine update. Authored by AI","created_at":"2026-01-01T00:00:00Z","user":{"login":"factory-bot","type":"Bot"}},{"id":2,"body":"looks fine to me. Authored by AI","created_at":"2026-01-02T00:00:00Z","user":{"login":"owner","type":"User"}}]'
    if [ -n "$JQEXPR" ]; then echo "$CJ" | jq -c "$JQEXPR"; else echo "$CJ"; fi
    exit 0;;
  "api repos/acme/repo/pulls/5/reviews "*)
    [ "$STUB_REVIEWS_FAIL" = 1 ] && { echo "stub reviews failure" >&2; exit 1; }
    if [ -n "$STUB_REVIEWS_PAGES_JSON" ]; then
      # Model gh --paginate --jq: the filter runs once per page and the outputs are concatenated.
      if [ -n "$JQEXPR" ]; then
        printf '%s' "$STUB_REVIEWS_PAGES_JSON" | jq -c '.[]' | while IFS= read -r page; do printf '%s' "$page" | jq -c "$JQEXPR"; done
      else
        printf '%s' "$STUB_REVIEWS_PAGES_JSON" | jq -c '.[]'
      fi
      exit 0
    fi
    RJ="${STUB_REVIEWS_RAW:-$STUB_REVIEWS_JSON}"
    [ -n "$RJ" ] || RJ='[{"user":{"login":"alice"},"state":"CHANGES_REQUESTED","submitted_at":"2026-01-01T00:00:00Z"},{"user":{"login":"alice"},"state":"APPROVED","submitted_at":"2026-01-02T00:00:00Z"}]'
    if [ -n "$JQEXPR" ]; then echo "$RJ" | jq -c "$JQEXPR"; else echo "$RJ"; fi
    exit 0;;
  "api repos/acme/repo/activity"*)
    [ "$STUB_HEAD_PUSHED_FAIL" = 1 ] && { echo "stub activity failure" >&2; exit 1; }
    AJ="$STUB_ACTIVITY_JSON"
    [ -n "$AJ" ] || AJ='[{"activity_type":"push","after":"abc123","timestamp":"2026-01-02T00:00:00Z"}]'
    if [ -n "$JQEXPR" ]; then echo "$AJ" | jq -r "$JQEXPR"; else echo "$AJ"; fi
    exit 0;;
  "api repos/acme/repo/commits/abc123/status")
    [ "$STUB_COMMIT_STATUS_FAIL" = 1 ] && { echo "stub commit status failure" >&2; exit 1; }
    if [ -n "${STUB_COMMIT_STATUS_STATUSES_RAW:-}" ]; then
      printf '{"state":"pending","statuses":%s}\n' "$STUB_COMMIT_STATUS_STATUSES_RAW"
      exit 0
    fi
    S="$STUB_COMMIT_STATUS_STATE"
    if [ -n "$S" ]; then
      echo '{"state":"'"$S"'","statuses":[{"context":"tests macOS","state":"'"$S"'","target_url":"'"${STUB_COMMIT_STATUS_TARGET_URL:-}"'"},{"context":"other","state":"success"}]}'
    else
      echo '{"state":"pending","statuses":[{"context":"other","state":"success"}]}'
    fi
    exit 0;;
  "api repos/acme/repo/commits/abc123 "*)
    echo "1999-01-01T00:00:00Z"; exit 0;;
  "api graphql "*) echo 2; exit 0;;
  "label list -R acme/repo "*) echo "bug"; exit 0;;
  "repo view acme/repo "*) echo '{"defaultBranch":"main","permission":"write"}'; exit 0;;
  "auth status") exit 0;;
  "api user "*) echo "octocat"; exit 0;;
  "pr update-branch 5 -R acme/repo")
    echo "WRITE-CALLED" >> "$STUB_LOG.write"
    if [ -n "${STUB_UPDATE_OUT:-}" ]; then echo "$STUB_UPDATE_OUT"; else echo "Updated branch"; fi
    if [ -n "${STUB_UPDATE_ERR:-}" ]; then printf '%s\n' "$STUB_UPDATE_ERR" >&2; fi
    exit "${STUB_UPDATE_RC:-0}";;
  "pr comment"*|"pr create"*|"label create"*|"pr edit"*|"pr ready"*) echo "WRITE-CALLED" >> "$STUB_LOG.write"; exit 0;;
  "pr merge"*)
    echo "WRITE-CALLED" >> "$STUB_LOG.write"
    if [ -n "${STUB_MERGE_OUT:-}" ]; then printf '%s\n' "$STUB_MERGE_OUT" >&2; fi
    exit "${STUB_MERGE_RC:-0}";;
  "api repos/acme/repo/actions/runs?head_sha="*)
    [ "${STUB_COMMIT_RUNS_FAIL:-0}" = 1 ] && { echo "stub commit runs failure" >&2; exit 1; }
    if [ -n "${STUB_COMMIT_RUNS_RAW:-}" ]; then printf '%s\n' "$STUB_COMMIT_RUNS_RAW"; exit 0; fi
    printf '%s' "${STUB_COMMIT_RUNS_JSON:-[{\"id\":4242,\"name\":\"CI\",\"attempt\":1,\"status\":\"completed\",\"conclusion\":\"failure\",\"head_sha\":\"abc123\",\"created_at\":\"2026-01-01T00:00:00Z\"}]}" | jq -c '.[] | {id,name,attempt,status,conclusion,headSha:(.headSha//.head_sha),createdAt:(.createdAt//.created_at)}'
    exit 0;;
  "api repos/acme/repo/actions/runs/4242/jobs?per_page=100 --paginate --jq "*)
    [ "${STUB_RUN_JOBS_FAIL:-0}" = 1 ] && { echo "stub run jobs failure" >&2; exit 1; }
    if [ -n "${STUB_RUN_JOBS_RAW:-}" ]; then printf '%s\n' "$STUB_RUN_JOBS_RAW"; exit 0; fi
    printf '%s' "${STUB_RUN_JOBS_JSON:-[{\"id\":9001,\"name\":\"tests\",\"status\":\"completed\",\"conclusion\":\"failure\"}]}" | jq -c '.[] | {id,name,status,conclusion}'
    exit 0;;
  "api --allow-escape-sequences repos/acme/repo/actions/jobs/"*"/logs")
    [ "${STUB_JOB_LOG_FAIL:-0}" = 1 ] && { echo "stub job log failure" >&2; exit 1; }
    [ "${STUB_JOB_LOG_FLAG_UNKNOWN:-0}" = 1 ] && { echo "unknown flag: --allow-escape-sequences" >&2; exit 1; }
    printf '%s' "${STUB_JOB_LOG_TEXT:-log line}"
    exit 0;;
  "api repos/acme/repo/actions/jobs/"*"/logs")
    [ "${STUB_JOB_LOG_FAIL:-0}" = 1 ] && { echo "stub job log failure" >&2; exit 1; }
    printf '%s' "${STUB_JOB_LOG_TEXT:-log line}"
    exit 0;;
  "api -X POST repos/acme/repo/actions/runs/"*"/rerun-failed-jobs")
    echo "WRITE-CALLED" >> "$STUB_LOG.write"
    [ "${STUB_RERUN_FAIL:-0}" = 1 ] && { echo "stub rerun failure" >&2; exit 1; }
    echo '{}'; exit 0;;
  "api repos/acme/repo/actions/runs/4242")
    [ "${STUB_RUN_STATE_FAIL:-0}" = 1 ] && { echo "stub run state failure" >&2; exit 1; }
    if [ -n "${STUB_RUN_DETAIL_JSON:-}" ]; then printf '%s\n' "$STUB_RUN_DETAIL_JSON"; exit 0; fi
    printf '{"id":4242,"name":"CI","attempt":1,"status":"%s","conclusion":%s,"head_sha":"abc123","created_at":"2026-01-01T00:00:00Z"}\n' "${STUB_RUN_STATE_STATUS:-in_progress}" "${STUB_RUN_CONCLUSION:-null}"
    exit 0;;
  "api -X POST repos/acme/repo/actions/runs/"*"/cancel")
    echo "WRITE-CALLED" >> "$STUB_LOG.write"
    [ "${STUB_CANCEL_RUN_FAIL:-0}" = 1 ] && { echo "stub cancel failure" >&2; exit 1; }
    echo '{}'; exit 0;;
esac
echo "UNEXPECTED gh $*" >> "$STUB_LOG.bad"; exit 99
EOF
chmod +x "$T/stub/gh"
export PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" STUB_LOG="$T/calls"

echo "--- default forge and dispatch validation"
OUT=$(bash -c ". '$D/bin/forge.sh'; echo \$FORGE"); rc=$?
ok "no forge set: defaults to github" "[ $rc = 0 ] && [ \"\$OUT\" = github ]"
OUT=$(FORGE=github bash -c ". '$D/bin/forge.sh'; echo \$FORGE") 2>/dev/null
ok "forge explicitly github: unchanged" "[ \"\$OUT\" = github ]"
OUT=$(FORGE=gitlab bash -c ". '$D/bin/forge.sh'; echo \$FORGE") 2>/dev/null
ok "forge gitlab: loads and is the dispatch target" "[ \"\$OUT\" = gitlab ]"
ERR=$(FORGE=bitbucket bash -c ". '$D/bin/forge.sh'" 2>&1); rc=$?
ok "unknown forge: stops at load with exit 2 and a clear message" "[ $rc = 2 ] && echo \"\$ERR\" | grep -q 'unknown forge: bitbucket'"
ERR=$(bash -c ". '$D/bin/forge.sh'; FORGE=bitbucket cr_view acme/repo 5 state" 2>&1); rc=$?
ok "a forge changed after load is re-checked on every call" "[ $rc = 2 ] && echo \"\$ERR\" | grep -q 'unknown forge: bitbucket'"

echo "--- normalised shapes (bin/forge-github.sh)"
run() { : > "$STUB_LOG"; : > "$STUB_LOG.write" 2>/dev/null || true; bash -c ". '$D/bin/forge.sh'; $1" 2>"$T/err"; }
OUT=$(run 'cr_view acme/repo 5 "number,state,headSha,headBranch,baseBranch,labels,mergeable"')
ok "cr_view returns only the requested, normalised fields" "echo \"\$OUT\" | jq -e '.number==5 and .state==\"open\" and .headSha==\"abc123\" and .headBranch==\"factory/ENG-1\" and .baseBranch==\"main\" and .labels==[\"needs-human\"] and .mergeable==\"clean\"' >/dev/null"
OUT=$(run 'cr_list acme/repo number,state --state open')
ok "cr_list returns an array shaped like cr_view" "echo \"\$OUT\" | jq -e '.[0].number==5 and .[0].state==\"open\"' >/dev/null"
OUT=$(STUB_IS_CROSS=true STUB_MAINTAINER_CAN_MODIFY=true STUB_IS_DRAFT=true run 'cr_view acme/repo 5 "isFork,canPush,isDraft"')
ok "cr_view returns isFork, canPush and isDraft from isCrossRepository, maintainerCanModify and isDraft" "echo \"\$OUT\" | jq -e '.isFork==true and .canPush==true and .isDraft==true' >/dev/null"
ok "cr_view asks gh for isCrossRepository, maintainerCanModify and isDraft" "grep -q 'isCrossRepository' '$STUB_LOG' && grep -q 'maintainerCanModify' '$STUB_LOG' && grep -q 'isDraft' '$STUB_LOG'"
OUT=$(run 'cr_view acme/repo 5 "isFork,canPush,isDraft"')
ok "isFork, canPush and isDraft are false when the forge fields are missing" "echo \"\$OUT\" | jq -e '.isFork==false and .canPush==false and .isDraft==false' >/dev/null"
OUT=$(STUB_IS_CROSS=false STUB_MAINTAINER_CAN_MODIFY=false STUB_IS_DRAFT=false run 'cr_view acme/repo 5 "isFork,canPush,isDraft"')
ok "isFork, canPush and isDraft pass through false values" "echo \"\$OUT\" | jq -e '.isFork==false and .canPush==false and .isDraft==false' >/dev/null"
OUT=$(STUB_LIST_RAW='[{"number":5,"state":"open","headRefName":"feature/x","baseRefName":"main","headRefOid":"abc123","labels":[{"name":"factory-watch"}],"mergeStateStatus":"DIRTY","mergeable":"CONFLICT","isCrossRepository":true,"maintainerCanModify":true,"isDraft":true}]' run 'cr_list acme/repo "number,state,isFork,canPush,isDraft" --state open')
ok "cr_list maps isFork, canPush and isDraft the same way as cr_view" "echo \"\$OUT\" | jq -e '.[0].number==5 and .[0].isFork==true and .[0].canPush==true and .[0].isDraft==true' >/dev/null"
OUT=$(STUB_LIST_RAW='[{"number":5,"state":"open","isCrossRepository":false}]' run 'cr_list acme/repo "number,isFork,canPush,isDraft" --state open')
ok "cr_list canPush is false when maintainerCanModify is absent from a row" "echo \"\$OUT\" | jq -e '.[0].isFork==false and .[0].canPush==false and .[0].isDraft==false' >/dev/null"
OUT=$(STUB_PULL_FILES_JSON='[{"filename":"bin/renamed.sh","previous_filename":"bin/merge.sh","additions":2,"deletions":1}]' run 'cr_view acme/repo 5 files')
ok "cr_view files come from the REST pull files endpoint and keep previousPath for renames" "echo \"\$OUT\" | jq -e '.files[0].path==\"bin/renamed.sh\" and .files[0].previousPath==\"bin/merge.sh\" and .files[0].additions==2 and .files[0].deletions==1' >/dev/null && grep -q 'pulls/5/files' '$STUB_LOG'"
OUT=$(STUB_PULL_FILES_JSON='[{"filename":"a.txt","previous_filename":"a.txt","additions":1,"deletions":1}]' run 'cr_view acme/repo 5 files')
ok "cr_view previousPath is null when the path did not change" "echo \"\$OUT\" | jq -e '.files[0].path==\"a.txt\" and .files[0].previousPath==null' >/dev/null"
rc=0; STUB_PULL_FILES_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_view acme/repo 5 files" >/dev/null 2>"$T/err" || rc=$?
ok "a failed REST file list fetch propagates failure, not an empty success" "[ $rc -ne 0 ]"
OUT=$(STUB_ADDITIONS=12 STUB_DELETIONS=3 run 'cr_view acme/repo 5 additions,deletions')
ok "cr_view returns the pull request's own additions and deletions totals" "echo \"\$OUT\" | jq -e '.additions==12 and .deletions==3' >/dev/null && grep -q -- '--json additions,deletions' '$STUB_LOG'"
ok "cr_view line counts do not call the pull files REST endpoint" "! grep -q 'api repos/acme/repo/pulls/5/files' '$STUB_LOG'"
OUT=$(STUB_ADDITIONS=0 STUB_DELETIONS=0 run 'cr_view acme/repo 5 additions,deletions')
ok "cr_view keeps a real 0 line count as 0" "echo \"\$OUT\" | jq -e '.additions==0 and .deletions==0' >/dev/null"
OUT=$(run 'cr_view acme/repo 5 additions,deletions')
ok "cr_view reports missing line counts as null" "echo \"\$OUT\" | jq -e '.additions==null and .deletions==null' >/dev/null"
OUT=$(STUB_PULL_FILES_JSON='[{"filename":"bin/renamed.sh","previous_filename":"bin/merge.sh","additions":2,"deletions":1}]' run 'cr_list acme/repo number,state,files --state open')
ok "cr_list populates files from the REST endpoint for each pull request with previousPath" "echo \"\$OUT\" | jq -e '.[0].number==5 and .[0].state==\"open\" and .[0].files[0].path==\"bin/renamed.sh\" and .[0].files[0].previousPath==\"bin/merge.sh\"' >/dev/null"
OUT=$(STUB_PULL_FILES_JSON='[{"filename":"a.txt","previous_filename":null,"additions":1,"deletions":1}]' run 'cr_list acme/repo state,files --state open')
ok "cr_list does not leak number into the result when the caller did not request it" "echo \"\$OUT\" | jq -e '.[0].state==\"open\" and .[0].files[0].path==\"a.txt\" and (.[0] | has(\"number\") | not)' >/dev/null"
STUB_CHECKS_JSON='[{"name":"build","conclusion":"SUCCESS"},{"name":"test","conclusion":"FAILURE"}]'
OUT=$(STUB_CHECKS_JSON="$STUB_CHECKS_JSON" run 'cr_checks acme/repo 5')
ok "cr_checks returns [{name,state}] with state pass or fail" "echo \"\$OUT\" | jq -e '.[0].name==\"build\" and .[0].state==\"pass\" and .[1].name==\"test\" and .[1].state==\"fail\"' >/dev/null"
ok "cr_checks uses statusCheckRollup, not gh pr checks" "grep -q 'statusCheckRollup' '$STUB_LOG' && ! grep -q '^gh pr checks' '$STUB_LOG'"
OUT=$(STUB_CHECKS_JSON='[{"context":"tests macOS","state":"SUCCESS"},{"context":"lint","state":"FAILURE"},{"context":"old","state":"ERROR"},{"context":"queued","state":"PENDING"}]' run 'cr_checks acme/repo 5')
ok "cr_checks reads a commit status entry from .state (pass, fail, fail for ERROR, pending)" "echo \"\$OUT\" | jq -e '.[0].name==\"tests macOS\" and .[0].state==\"pass\" and .[1].name==\"lint\" and .[1].state==\"fail\" and .[2].name==\"old\" and .[2].state==\"fail\" and .[3].name==\"queued\" and .[3].state==\"pending\"' >/dev/null"
OUT=$(STUB_CHECKS_JSON='[{"name":"build","conclusion":"","status":"IN_PROGRESS"}]' run 'cr_checks acme/repo 5')
ok "an in progress check run with an empty conclusion is pending, not other" "echo \"\$OUT\" | jq -e '.[0].name==\"build\" and .[0].state==\"pending\"' >/dev/null"
OUT=$(STUB_CHECKS_JSON='[{"name":"build","conclusion":"SUCCESS","status":"COMPLETED"}]' run 'cr_checks acme/repo 5')
ok "a completed successful check run still reads pass from conclusion" "echo \"\$OUT\" | jq -e '.[0].state==\"pass\"' >/dev/null"
OUT=$(STUB_COMMIT_STATUS_STATE=success run 'cr_commit_status acme/repo abc123 "tests macOS"')
ok "cr_commit_status maps a success status for the context to pass" "[ \"\$OUT\" = pass ] && grep -q '^gh api repos/acme/repo/commits/abc123/status' '$STUB_LOG'"
OUT=$(STUB_COMMIT_STATUS_STATE=failure run 'cr_commit_status acme/repo abc123 "tests macOS"')
ok "cr_commit_status maps failure to fail" "[ \"\$OUT\" = fail ]"
OUT=$(STUB_COMMIT_STATUS_STATE=error run 'cr_commit_status acme/repo abc123 "tests macOS"')
ok "cr_commit_status maps error (cancelled or GitHub error) to fail" "[ \"\$OUT\" = fail ]"
OUT=$(STUB_COMMIT_STATUS_STATE=pending run 'cr_commit_status acme/repo abc123 "tests macOS"')
ok "cr_commit_status maps pending to pending" "[ \"\$OUT\" = pending ]"
OUT=$(run 'cr_commit_status acme/repo abc123 "tests macOS"')
ok "cr_commit_status returns none when the context has no status on the commit" "[ \"\$OUT\" = none ]"
rc=0; STUB_COMMIT_STATUS_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_commit_status acme/repo abc123 x" >/dev/null 2>"$T/err" || rc=$?
ok "cr_commit_status propagates a failed gh call" "[ $rc -ne 0 ]"
OUT=$(STUB_COMMIT_STATUS_STATUSES_RAW='[{"context":"tests macOS","state":"pending","target_url":"https://github.com/acme/repo/actions/runs/111"},{"context":"tests macOS","state":"success","target_url":"https://github.com/acme/repo/actions/runs/222"},{"context":"other","state":"success","target_url":"https://github.com/acme/repo/actions/runs/333"}]' run 'cr_commit_status_url acme/repo abc123 "tests macOS"')
ok "cr_commit_status_url returns the newest status target url for the context" "[ \"\$OUT\" = 'https://github.com/acme/repo/actions/runs/222' ] && grep -q '^gh api repos/acme/repo/commits/abc123/status' '$STUB_LOG'"
OUT=$(run 'cr_commit_status_url acme/repo abc123 "missing"')
ok "cr_commit_status_url returns empty when the context has no status" "[ -z \"\$OUT\" ]"
OUT=$(STUB_COMMIT_STATUS_STATUSES_RAW='[{"context":"tests macOS","state":"success","target_url":null}]' run 'cr_commit_status_url acme/repo abc123 "tests macOS"')
ok "cr_commit_status_url returns empty when the newest status has no target url" "[ -z \"\$OUT\" ]"
rc=0; STUB_COMMIT_STATUS_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_commit_status_url acme/repo abc123 x" >/dev/null 2>"$T/err" || rc=$?
ok "cr_commit_status_url propagates a failed gh call" "[ $rc -ne 0 ]"
OUT=$(STUB_COMMIT_STATUS_STATUSES_RAW='[{"context":"tests macOS","state":"pending","target_url":"https://github.com/acme/repo/actions/runs/111"},{"context":"tests macOS","state":"pending","target_url":"https://github.com/acme/repo/actions/runs/222"},{"context":"other","state":"success","target_url":"https://github.com/acme/repo/actions/runs/333"}]' run 'cr_commit_status_detail acme/repo abc123 "tests macOS"')
ok "cr_commit_status_detail returns the newest state and target url from one status read" "[ \"\$(printf '%s\n' \"\$OUT\" | sed -n '1p')\" = pending ] && [ \"\$(printf '%s\n' \"\$OUT\" | sed -n '2p')\" = 'https://github.com/acme/repo/actions/runs/222' ] && [ \"\$(grep -c '^gh api repos/acme/repo/commits/abc123/status' '$STUB_LOG')\" = 1 ]"
OUT=$(run 'cr_commit_status_detail acme/repo abc123 "missing"')
ok "cr_commit_status_detail returns none and an empty url when the context has no status" "[ \"\$(printf '%s\n' \"\$OUT\" | sed -n '1p')\" = none ] && [ -z \"\$(printf '%s\n' \"\$OUT\" | sed -n '2p')\" ]"
rc=0; STUB_COMMIT_STATUS_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_commit_status_detail acme/repo abc123 x" >/dev/null 2>"$T/err" || rc=$?
ok "cr_commit_status_detail propagates a failed gh call" "[ $rc -ne 0 ]"
OUT=$(STUB_RUN_STATE_STATUS=in_progress run 'cr_run_state acme/repo 4242')
ok "cr_run_state reports a workflow run that has not completed as live" "[ \"\$OUT\" = live ] && grep -q '^gh api repos/acme/repo/actions/runs/4242' '$STUB_LOG'"
OUT=$(STUB_RUN_STATE_STATUS=completed STUB_RUN_CONCLUSION='"cancelled"' run 'cr_run_state acme/repo 4242')
ok "cr_run_state reports a completed run concluded cancelled as cancelled" "[ \"\$OUT\" = cancelled ]"
OUT=$(STUB_RUN_STATE_STATUS=completed STUB_RUN_CONCLUSION='"success"' run 'cr_run_state acme/repo 4242')
ok "cr_run_state reports another completed run as completed" "[ \"\$OUT\" = completed ]"
rc=0; STUB_RUN_STATE_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_run_state acme/repo 4242" >/dev/null 2>"$T/err" || rc=$?
ok "cr_run_state propagates a failed gh call" "[ $rc -ne 0 ]"
rm -f "$STUB_LOG.write"
OUT=$(run 'cr_cancel_run acme/repo 4242')
ok "cr_cancel_run posts to the cancel endpoint" "[ -e '$STUB_LOG.write' ] && grep -q '^gh api -X POST repos/acme/repo/actions/runs/4242/cancel' '$STUB_LOG'"
rc=0; STUB_CANCEL_RUN_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_cancel_run acme/repo 4242" >/dev/null 2>"$T/err" || rc=$?
ok "cr_cancel_run propagates a failed gh call" "[ $rc -ne 0 ]"
rc=0; FORGE_READONLY=1 bash -c ". '$D/bin/forge.sh'; cr_cancel_run acme/repo 4242" >/dev/null 2>"$T/err" || rc=$?
ok "cr_cancel_run is refused when read only" "[ $rc -eq 99 ] && grep -q 'blocked write' '$T/err'"
STUB_CHECKS_JSON='[{"name":"build","conclusion":"SUCCESS","completedAt":"2026-12-22T10:05:00Z","startedAt":"2026-12-22T10:00:00Z"},{"name":"test","conclusion":"FAILURE","completedAt":"2026-12-22T10:02:00Z","startedAt":"2026-12-22T10:01:00Z"},{"name":"unfinished","status":"IN_PROGRESS","completedAt":"0001-01-01T00:00:00Z","startedAt":"2026-12-22T10:03:00Z"},{"name":"queued","status":"QUEUED","createdAt":"2026-12-22T10:04:00Z"},{"name":"unknown","status":"QUEUED"}]'
OUT=$(STUB_CHECKS_JSON="$STUB_CHECKS_JSON" run 'cr_checks acme/repo 5')
ok "cr_checks carries at from when the run started (startedAt, then createdAt), not completedAt, ignores the zero timestamp, and is null when none is present" "echo \"\$OUT\" | jq -e '.[0].at==\"2026-12-22T10:00:00Z\" and .[1].at==\"2026-12-22T10:01:00Z\" and .[2].name==\"unfinished\" and .[2].at==\"2026-12-22T10:03:00Z\" and .[3].at==\"2026-12-22T10:04:00Z\" and .[4].name==\"unknown\" and .[4].at==null' >/dev/null"
STUB_CHECKS_JSON='[{"name":"q","status":"QUEUED","conclusion":""},{"name":"r","status":"REQUESTED","conclusion":""},{"name":"ip","status":"IN_PROGRESS","conclusion":""},{"name":"w","status":"WAITING"},{"name":"ok","conclusion":"SUCCESS"},{"name":"nil"}]'
OUT=$(STUB_CHECKS_JSON="$STUB_CHECKS_JSON" run 'cr_checks acme/repo 5')
ok "cr_checks marks only QUEUED and REQUESTED as queued and keeps state unchanged for every entry" "echo \"\$OUT\" | jq -e '[.[]|select(.name==\"q\")][0].state==\"pending\" and [.[]|select(.name==\"q\")][0].queued==true and [.[]|select(.name==\"r\")][0].state==\"pending\" and [.[]|select(.name==\"r\")][0].queued==true and [.[]|select(.name==\"ip\")][0].state==\"pending\" and [.[]|select(.name==\"ip\")][0].queued==false and [.[]|select(.name==\"w\")][0].state==\"pending\" and [.[]|select(.name==\"w\")][0].queued==false and [.[]|select(.name==\"ok\")][0].state==\"pass\" and [.[]|select(.name==\"ok\")][0].queued==false and [.[]|select(.name==\"nil\")][0].state==\"pending\" and [.[]|select(.name==\"nil\")][0].queued==false' >/dev/null"
OUT=$(run 'cr_diff acme/repo 5')
ok "cr_diff returns the raw diff" "[ \"\$OUT\" = 'diff --git a b' ]"
OUT=$(run 'cr_compare_diff acme/repo main abc123')
ok "cr_compare_diff returns the raw three-dot compare diff" "[ \"\$OUT\" = 'diff --git a b' ]"
ok "cr_compare_diff asks GitHub's own compare endpoint with the diff media type" "grep -q 'compare/main...abc123' '$STUB_LOG' && grep -q 'vnd.github.v3.diff' '$STUB_LOG'"
rc=0; STUB_COMPARE_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_compare_diff acme/repo main abc123" >/dev/null 2>"$T/err" || rc=$?
ok "a failed compare_diff call propagates failure, not an empty success" "[ $rc -ne 0 ]"
OUT=$(run 'cr_merge_base acme/repo main abc123')
ok "cr_merge_base returns the merge-base commit sha" "[ \"\$OUT\" = mbsha000 ]"
rc=0; STUB_MERGE_BASE_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_merge_base acme/repo main abc123" >/dev/null 2>"$T/err" || rc=$?
ok "a failed merge_base call propagates failure" "[ $rc -ne 0 ]"
OUT=$(run 'cr_branch_tip acme/repo main')
ok "cr_branch_tip returns the branch head commit sha" "[ \"\$OUT\" = basetip000 ] && grep -q 'repos/acme/repo/branches/main --jq .commit.sha' '$STUB_LOG'"
rc=0; STUB_BRANCH_TIP_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_branch_tip acme/repo main" >/dev/null 2>"$T/err" || rc=$?
ok "a failed branch tip call propagates failure" "[ $rc -ne 0 ]"
OUT=$(STUB_COMPARE_FILES='a.txt c.txt' run 'cr_compare_files acme/repo main abc123')
ok "cr_compare_files returns the newline-separated changed file paths" "[ \"\$OUT\" = \$'a.txt\nc.txt' ]"
rc=0; STUB_COMPARE_FILES_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_compare_files acme/repo main abc123" >/dev/null 2>"$T/err" || rc=$?
ok "a failed compare_files call propagates failure" "[ $rc -ne 0 ]"
OUT=$(run 'cr_list_comments acme/repo 5')
ok "cr_list_comments returns [{id,author,authorIsBot,body,createdAt}]" "echo \"\$OUT\" | jq -e '.[0].id==1 and .[0].author==\"factory-bot\" and .[0].authorIsBot==true and .[1].author==\"owner\" and .[1].authorIsBot==false and .[1].createdAt==\"2026-01-02T00:00:00Z\"' >/dev/null"
OUT=$(STUB_REVIEWS_RAW='[{"user":{"login":"chatgpt-codex-connector[bot]","type":"Bot"},"state":"COMMENTED","commit_id":"abc123","submitted_at":"2026-01-01T00:00:00Z"}]' run 'cr_list_reviews acme/repo 5')
ok "cr_list_reviews returns [{author,authorIsBot,state,commitId,submittedAt}]" "echo \"\$OUT\" | jq -e '.[0].author==\"chatgpt-codex-connector[bot]\" and .[0].authorIsBot==true and .[0].state==\"COMMENTED\" and .[0].commitId==\"abc123\" and .[0].submittedAt==\"2026-01-01T00:00:00Z\"' >/dev/null"
rc=0; STUB_REVIEWS_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_list_reviews acme/repo 5" >/dev/null 2>"$T/err" || rc=$?
ok "cr_list_reviews propagates a failed gh call instead of returning []" "[ $rc -ne 0 ]"
OUT=$(run 'cr_head_pushed acme/repo 5')
ok "cr_head_pushed returns the repository activity push time, not the old commit date" "[ \"\$OUT\" = '2026-01-02T00:00:00Z' ] && grep -q '/activity' '$STUB_LOG' && ! grep -q '/commits/' '$STUB_LOG'"
OUT=$(STUB_ACTIVITY_JSON='[{"activity_type":"branch_creation","after":"abc123","timestamp":"2026-01-03T00:00:00Z"}]' run 'cr_head_pushed acme/repo 5')
ok "cr_head_pushed accepts branch creation activity for the first push of a branch" "[ \"\$OUT\" = '2026-01-03T00:00:00Z' ]"
rc=0; STUB_ACTIVITY_JSON='[{"activity_type":"push","after":"def999","timestamp":"2026-01-02T00:00:00Z"}]' bash -c ". '$D/bin/forge.sh'; cr_head_pushed acme/repo 5" >/dev/null 2>"$T/err" || rc=$?
ok "cr_head_pushed fails when no push activity matches the head, so callers fall back to first observation" "[ $rc -ne 0 ] && grep -q 'no push activity' '$T/err'"
rc=0; STUB_HEAD_PUSHED_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_head_pushed acme/repo 5" >/dev/null 2>"$T/err" || rc=$?
ok "cr_head_pushed propagates a failed gh call" "[ $rc -ne 0 ]"
OUT=$(run 'cr_unresolved_threads acme/repo 5')
ok "cr_unresolved_threads returns a plain integer" "[ \"\$OUT\" = 2 ]"
OUT=$(run 'cr_latest_reviews acme/repo 5')
ok "cr_latest_reviews returns the latest review per reviewer" "echo \"\$OUT\" | jq -e 'length==1 and .[0].login==\"alice\" and .[0].state==\"APPROVED\"' >/dev/null"
OUT=$(STUB_REVIEWS_PAGES_JSON='[[{"user":{"login":"alice"},"state":"CHANGES_REQUESTED","submitted_at":"2026-01-01T00:00:00Z"}],[{"user":{"login":"alice"},"state":"APPROVED","submitted_at":"2026-01-02T00:00:00Z"}]]' run 'cr_latest_reviews acme/repo 5')
ok "cr_latest_reviews aggregates the latest review per reviewer across paginated pages" "echo \"\$OUT\" | jq -sc -e 'length==1 and (.[0]|length==1) and .[0][0].login==\"alice\" and .[0][0].state==\"APPROVED\"' >/dev/null"
OUT=$(STUB_REVIEWS_JSON='[{"user":{"login":"alice"},"state":"CHANGES_REQUESTED","submitted_at":"2026-01-01T00:00:00Z"},{"user":{"login":"alice"},"state":"COMMENTED","submitted_at":"2026-01-02T00:00:00Z"},{"user":{"login":"bob"},"state":"COMMENTED","submitted_at":"2026-01-02T00:00:00Z"}]' run 'cr_latest_reviews acme/repo 5')
ok "cr_latest_reviews ignores COMMENTED reviews when picking each reviewer's latest decision" "echo \"\$OUT\" | jq -e 'length==1 and .[0].login==\"alice\" and .[0].state==\"CHANGES_REQUESTED\"' >/dev/null"
rc=0; STUB_REVIEWS_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_latest_reviews acme/repo 5" >/dev/null 2>"$T/err" || rc=$?
ok "a failed reviews call propagates failure, not an empty success" "[ $rc -ne 0 ]"
OUT=$(FORGE=gitlab bash -c ". '$D/bin/forge.sh'; cr_latest_reviews acme/repo 5" 2>"$T/err"); rc=$?
ok "FORGE=gitlab cr_latest_reviews prints nothing and exits 0" "[ $rc = 0 ] && [ -z \"\$OUT\" ]"
OUT=$(run 'cr_repo_info acme/repo')
ok "cr_repo_info returns {defaultBranch,permission}" "echo \"\$OUT\" | jq -e '.defaultBranch==\"main\" and .permission==\"write\"' >/dev/null"
ok "cr_auth_check exits 0 when signed in" "run 'cr_auth_check' >/dev/null; [ \$? = 0 ]"
OUT=$(run 'cr_whoami')
ok "cr_whoami returns the signed-in login" "[ \"\$OUT\" = octocat ]"
OUT=$(run 'cr_label_list acme/repo')
ok "cr_label_list returns the label names" "[ \"\$OUT\" = bug ]"

echo "--- createdAt and the merge metrics reads"
OUT=$(run 'cr_view acme/repo 5 createdAt')
ok "cr_view maps createdAt" "echo \"\$OUT\" | jq -e '.createdAt==\"2026-01-01T00:00:00Z\"' >/dev/null && grep -q 'pr view 5 -R acme/repo --json createdAt' '$STUB_LOG'"
OUT=$(run 'cr_list acme/repo number,createdAt --state open')
ok "cr_list maps createdAt" "echo \"\$OUT\" | jq -e '.[0].number==5 and .[0].createdAt==\"2026-01-01T00:00:00Z\"' >/dev/null"
OUT=$(run 'cr_pr_commits acme/repo 5')
ok "cr_pr_commits returns [{sha,parents,message,committedAt}] with parent shas" "echo \"\$OUT\" | jq -e 'length==2 and .[0].sha==\"c1\" and .[0].parents==[\"p0\"] and .[0].message==\"one\" and .[0].committedAt==\"2026-01-02T00:00:00Z\" and (.[1].parents|length)==2' >/dev/null"
ok "cr_pr_commits asks the pull commits endpoint with --paginate" "grep -q 'api repos/acme/repo/pulls/5/commits --paginate' '$STUB_LOG'"
rc=0; STUB_PR_COMMITS_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_pr_commits acme/repo 5" >/dev/null 2>"$T/err" || rc=$?
ok "a failed cr_pr_commits call propagates failure, not an empty array" "[ $rc -ne 0 ]"
OUT=$(run 'cr_ci_runs acme/repo 5')
ok "cr_ci_runs returns runs with job-level start times" "echo \"\$OUT\" | jq -e 'length==1 and .[0].id==11 and .[0].name==\"CI\" and .[0].createdAt==\"2026-01-02T00:00:00Z\" and .[0].startedAt==\"2026-01-02T00:00:00Z\" and .[0].completedAt==\"2026-01-02T00:20:00Z\" and .[0].headSha==\"abc123\" and .[0].conclusion==\"success\" and .[0].jobs[0].id==101 and .[0].jobs[0].createdAt==\"2026-01-02T00:00:00Z\" and .[0].jobs[0].startedAt==\"2026-01-02T00:00:05Z\" and .[0].jobs[0].conclusion==\"success\"' >/dev/null"
ok "cr_ci_runs asks actions/runs for the URL-encoded head branch and each run's jobs with --paginate" "grep -q 'actions/runs?branch=factory%2FENG-1&per_page=100 --paginate' '$STUB_LOG' && grep -q 'actions/runs/11/jobs?per_page=100 --paginate' '$STUB_LOG'"
rc=0; STUB_CI_RUNS_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_ci_runs acme/repo 5" >/dev/null 2>"$T/err" || rc=$?
ok "a failed cr_ci_runs call propagates failure, not an empty array" "[ $rc -ne 0 ]"
rc=0; STUB_CI_JOBS_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_ci_runs acme/repo 5" >/dev/null 2>"$T/err" || rc=$?
ok "a failed workflow jobs read propagates failure, not an empty jobs array" "[ $rc -ne 0 ]"
OUT=$(STUB_IS_CROSS=true STUB_CI_RUNS_SHA_JSON='{"total_count":2,"workflow_runs":[{"id":11,"name":"CI","created_at":"2026-01-02T00:00:00Z","run_started_at":"2026-01-02T00:00:00Z","updated_at":"2026-01-02T00:20:00Z","head_sha":"abc123","conclusion":"success"},{"id":12,"name":"CI","created_at":"2026-01-02T00:00:00Z","run_started_at":"2026-01-02T00:00:00Z","updated_at":"2026-01-02T00:20:00Z","head_sha":"other999","conclusion":"success"}]}' run 'cr_ci_runs acme/repo 5')
ok "a fork PR queries runs by head sha, not by a branch name that could match base repo runs" "echo \"\$OUT\" | jq -e 'length==1 and .[0].id==11 and .[0].jobs[0].id==101' >/dev/null && grep -q 'actions/runs?head_sha=abc123&per_page=100 --paginate' '$STUB_LOG' && ! grep -q 'actions/runs?branch=' '$STUB_LOG' && ! grep -q 'actions/runs/12/jobs' '$STUB_LOG'"
OUT=$(run 'cr_label_events acme/repo 5 merge-approved')
ok "cr_label_events keeps only labeled events for the requested label" "echo \"\$OUT\" | jq -e 'length==1 and .[0].label==\"merge-approved\" and .[0].action==\"labeled\" and .[0].at==\"2026-01-02T00:00:00Z\"' >/dev/null"
ok "cr_label_events asks the issue events endpoint with --paginate" "grep -q 'api repos/acme/repo/issues/5/events --paginate' '$STUB_LOG'"
rc=0; STUB_LABEL_EVENTS_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_label_events acme/repo 5 merge-approved" >/dev/null 2>"$T/err" || rc=$?
ok "a failed cr_label_events call propagates failure, not an empty array" "[ $rc -ne 0 ]"

echo "--- batch merge forge functions (DEV-585)"
: > "$STUB_LOG"
OUT=$(run 'cr_create_branch acme/repo factory/batch/test-app-1 basetip000'); rc=$?
ok "cr_create_branch posts the ref and sha and prints nothing" "[ $rc = 0 ] && [ -z \"\$OUT\" ] && grep -q 'api -X POST repos/acme/repo/git/refs -f ref=refs/heads/factory/batch/test-app-1 -f sha=basetip000' '$STUB_LOG'"
: > "$STUB_LOG"
rc=0; bash -c ". '$D/bin/forge.sh'; cr_create_branch acme/repo '' basetip000" >/dev/null 2>"$T/err" || rc=$?
ok "cr_create_branch refuses an empty branch name without calling gh" "[ $rc = 2 ] && [ ! -s '$STUB_LOG' ] && grep -q 'empty branch name' '$T/err'"
OUT=$(run 'cr_delete_branch acme/repo factory/batch/test-app-1'); rc=$?
ok "cr_delete_branch deletes the branch ref" "[ $rc = 0 ] && grep -q 'api -X DELETE repos/acme/repo/git/refs/heads/factory/batch/test-app-1' '$STUB_LOG'"
OUT=$(STUB_DELETE_BRANCH_MISSING=1 run 'cr_delete_branch acme/repo factory/batch/test-app-gone'); rc=$?
ok "cr_delete_branch treats a missing ref as already deleted" "[ $rc = 0 ]"
OUT=$(STUB_DELETE_BRANCH_FAIL=1 run 'cr_delete_branch acme/repo factory/batch/test-app-1'); rc=$?
ok "cr_delete_branch still fails on another error" "[ $rc -ne 0 ] && grep -q 'could not delete branch factory/batch/test-app-1' '$T/err'"
OUT=$(run 'cr_merge_into acme/repo main head1 msg'); rc=$?
ok "cr_merge_into prints merged on a created merge" "[ $rc = 0 ] && [ \"\$OUT\" = merged ] && grep -q 'api -X POST repos/acme/repo/merges -f base=main -f head=head1 -f commit_message=msg' '$STUB_LOG'"
OUT=$(STUB_MERGE_INTO_MODE=uptodate run 'cr_merge_into acme/repo main head1 msg'); rc=$?
ok "cr_merge_into prints uptodate when GitHub answers 204 with no body" "[ $rc = 0 ] && [ \"\$OUT\" = uptodate ]"
OUT=$(STUB_MERGE_INTO_MODE=conflict run 'cr_merge_into acme/repo main head1 msg'); rc=$?
ok "cr_merge_into maps HTTP 409 to conflict with exit 0" "[ $rc = 0 ] && [ \"\$OUT\" = conflict ]"
OUT=$(STUB_MERGE_INTO_MODE=error run 'cr_merge_into acme/repo main head1 msg' 2>"$T/err"); rc=$?
ok "cr_merge_into returns nonzero on any other API failure" "[ $rc -ne 0 ] && grep -q 'forge-github: could not merge head1 into main' '$T/err'"
OUT=$(run 'cr_commit_checks acme/repo abc123'); rc=$?
ok "cr_commit_checks normalises check runs into name, state, queued and at" "[ $rc = 0 ] && echo \"\$OUT\" | jq -e 'length==2 and .[0].name==\"build\" and .[0].state==\"pass\" and .[0].queued==false and .[0].at==\"2026-01-01T00:00:00Z\" and .[1].name==\"test\" and .[1].state==\"pending\" and .[1].queued==true and .[1].at==\"2026-01-01T00:00:05Z\"' >/dev/null"
OUT=$(STUB_COMMIT_CHECKS_RAW='{"total_count":4,"check_runs":[{"name":"bad","status":"completed","conclusion":"FAILURE"},{"name":"cancelled","status":"completed","conclusion":"CANCELLED"},{"name":"odd","status":"completed","conclusion":"ACTION_REQUIRED"},{"name":"running","status":"in_progress","conclusion":null}]}' STUB_COMMIT_STATUSES_RAW='[]' run 'cr_commit_checks acme/repo abc123')
ok "cr_commit_checks buckets failure, cancelled, other and running like cr_checks" "echo \"\$OUT\" | jq -e '.[0].state==\"fail\" and .[1].state==\"fail\" and .[2].state==\"other\" and .[3].state==\"pending\" and .[3].queued==false' >/dev/null"
OUT=$(STUB_COMMIT_CHECKS_RAW='{"total_count":1,"check_runs":[{"name":"build","status":"completed","conclusion":"SUCCESS","started_at":"2026-01-01T00:00:00Z"}]}' STUB_COMMIT_STATUSES_RAW='[{"context":"ci/ext","state":"failure","created_at":"2026-01-01T00:02:00Z"},{"context":"ci/ext","state":"success","created_at":"2026-01-01T00:01:00Z"},{"context":"other","state":"pending","created_at":"2026-01-01T00:03:00Z"}]' run 'cr_commit_checks acme/repo abc123'); rc=$?
ok "cr_commit_checks includes commit statuses, newest per context, normalised like cr_checks, and reads every page" "[ $rc = 0 ] && echo \"\$OUT\" | jq -e 'length==3 and ([.[]|select(.name==\"ci/ext\")][0].state==\"fail\") and ([.[]|select(.name==\"ci/ext\")][0].queued==false) and ([.[]|select(.name==\"ci/ext\")][0].at==\"2026-01-01T00:02:00Z\") and ([.[]|select(.name==\"other\")][0].state==\"pending\")' >/dev/null && grep -q 'commits/abc123/statuses?per_page=100 --paginate' '$STUB_LOG'"
rc=0; STUB_COMMIT_CHECKS_RAW='{"total_count":0,"check_runs":[]}' STUB_COMMIT_STATUSES_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_commit_checks acme/repo abc123" >/dev/null 2>"$T/err" || rc=$?
ok "cr_commit_checks propagates a failed commit status read instead of returning the check runs alone" "[ $rc -ne 0 ]"
rc=0; STUB_COMMIT_CHECKS_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_commit_checks acme/repo abc123" >/dev/null 2>"$T/err" || rc=$?
ok "cr_commit_checks propagates a failed check-runs read" "[ $rc -ne 0 ]"
OUT=$(run 'cr_commit_tree acme/repo abc123')
ok "cr_commit_tree prints the commit tree sha" "[ \"\$OUT\" = tree123 ]"
OUT=$(STUB_RULES_JSON='[{"type":"required_status_checks","parameters":{"strict_required_status_checks_policy":true}}]' STUB_PROTECTION_FAIL=1 run 'cr_base_strict acme/repo main')
ok "cr_base_strict reads strict from the rules endpoint even when protection answers 404" "[ \"\$OUT\" = strict ]"
OUT=$(STUB_RULES_JSON='[]' STUB_PROTECTION_JSON='{"required_status_checks":{"strict":true}}' run 'cr_base_strict acme/repo main')
ok "cr_base_strict reads strict from classic branch protection too" "[ \"\$OUT\" = strict ]"
OUT=$(STUB_RULES_JSON='[]' STUB_PROTECTION_JSON='{"required_status_checks":{"strict":false}}' run 'cr_base_strict acme/repo main')
ok "cr_base_strict reports loose when both endpoints are readable and not strict" "[ \"\$OUT\" = loose ]"
OUT=$(STUB_RULES_FAIL=1 STUB_PROTECTION_JSON='{"required_status_checks":{"strict":false}}' run 'cr_base_strict acme/repo main')
ok "cr_base_strict reports unknown when a rule answer is unreadable" "[ \"\$OUT\" = unknown ]"
OUT=$(STUB_RULES_JSON='[]' STUB_PROTECTION_FAIL=1 STUB_PROTECTION_FAIL_TEXT='gh: Not Found (HTTP 404)' run 'cr_base_strict acme/repo main')
ok "cr_base_strict treats a plain 404 Not Found on protection with empty rules as unknown" "[ \"\$OUT\" = unknown ]"
OUT=$(STUB_RULES_JSON='[]' STUB_PROTECTION_FAIL=1 STUB_PROTECTION_FAIL_TEXT='gh: Branch not protected (HTTP 404)' run 'cr_base_strict acme/repo main')
ok "cr_base_strict treats a Branch not protected 404 on protection with readable rules as loose" "[ \"\$OUT\" = loose ]"
OUT=$(STUB_RULES_FAIL=1 STUB_RULES_FAIL_TEXT='gh: Not Found (HTTP 404)' STUB_PROTECTION_JSON='{"required_status_checks":{"strict":false}}' run 'cr_base_strict acme/repo main')
ok "cr_base_strict treats a 404 on the rules endpoint as unknown" "[ \"\$OUT\" = unknown ]"
for op in cr_create_branch cr_delete_branch cr_merge_into cr_commit_checks cr_commit_tree cr_base_strict; do
  case "$op" in
    cr_commit_checks|cr_commit_tree|cr_base_strict) args="acme/repo abc123" ;;
    cr_merge_into) args="acme/repo main head1 msg" ;;
    *) args="acme/repo branch sha" ;;
  esac
  OUT=$(FORGE=gitlab bash -c ". '$D/bin/forge.sh'; $op $args" 2>"$T/err"); rc=$?
  ok "FORGE=gitlab $op exits unsupported (5) with a clear message" "[ $rc = 5 ] && [ -z \"\$OUT\" ] && grep -q 'not supported on GitLab' '$T/err'"
done
for op in cr_create_branch cr_delete_branch cr_merge_into; do
  rc=0; FORGE_READONLY=1 bash -c ". '$D/bin/forge.sh'; $op acme/repo x y z" >/dev/null 2>&1 || rc=$?
  ok "$op is refused when read only" "[ $rc = 99 ]"
done

echo "--- writes reach gh normally"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write"
bash -c ". '$D/bin/forge.sh'; cr_comment acme/repo 5 --body hi; cr_label_add acme/repo 5 bug; cr_label_swap acme/repo 5 waiting approved; cr_squash_merge acme/repo 5 subj body abc123def" >/dev/null 2>&1
ok "writes go through when FORGE_READONLY is unset" "[ -e '$STUB_LOG.write' ] && [ \"\$(wc -l < '$STUB_LOG.write' | tr -d ' ')\" = 4 ]"
ok "cr_label_swap sends one gh call carrying both flags" "grep -q -- 'pr edit 5 -R acme/repo --add-label waiting --remove-label approved' '$STUB_LOG'"
: > "$STUB_LOG"
printf 'new body\n' > "$T/body"
bash -c ". '$D/bin/forge.sh'; cr_set_title_body acme/repo 5 t '$T/body'" >/dev/null 2>&1
ok "cr_set_title_body calls gh pr edit with the title and body file" "grep -q -- '^gh pr edit 5 -R acme/repo --title t --body-file $T/body\$' '$STUB_LOG'"
: > "$STUB_LOG"
bash -c ". '$D/bin/forge.sh'; cr_squash_merge acme/repo 5 subj body deadbeef" >/dev/null 2>&1
ok "cr_squash_merge pins the GitHub merge with --match-head-commit when an expected head is given" "grep -q -- 'gh pr merge 5 -R acme/repo --squash --subject subj --body body --match-head-commit deadbeef' '$STUB_LOG'"
: > "$STUB_LOG"
rc=0; bash -c ". '$D/bin/forge.sh'; cr_squash_merge acme/repo 5 subj body" >/dev/null 2>&1 || rc=$?
ok "cr_squash_merge refuses a missing expected head without calling gh" "[ $rc = 2 ] && [ ! -s '$STUB_LOG' ]"

echo "--- draft create and mark ready"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write"
printf 'body\n' > "$T/body"
bash -c ". '$D/bin/forge.sh'; cr_create acme/repo main factory/ENG-1 'feat: draft' '$T/body' --draft" >/dev/null 2>&1
ok "cr_create with --draft appends --draft to gh pr create" "grep -q -- '^gh pr create -R acme/repo --base main --head factory/ENG-1 --title feat: draft --body-file $T/body --draft\$' '$STUB_LOG'"
bash -c ". '$D/bin/forge.sh'; cr_mark_ready acme/repo 5" >/dev/null 2>&1
ok "cr_mark_ready runs gh pr ready with the pull request number and repository" "grep -q -- '^gh pr ready 5 -R acme/repo\$' '$STUB_LOG'"
ok "both draft write operations are recorded as writes" "[ \"\$(wc -l < '$STUB_LOG.write' | tr -d ' ')\" = 2 ]"

echo "--- FORGE_READONLY guard"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write"
# shellcheck disable=SC2034 # referenced by the ok/eval assertion below
ERR=$(FORGE_READONLY=1 bash -c ". '$D/bin/forge.sh'; cr_comment acme/repo 5 --body hi" 2>&1); rc=$?
ok "a write is refused: exit 99, a message, no gh call" "[ $rc = 99 ] && echo \"\$ERR\" | grep -q 'blocked write' && [ ! -e '$STUB_LOG.write' ] && [ ! -s '$STUB_LOG' ]"
for op in cr_create cr_set_title_body cr_mark_ready cr_label_create cr_label_add cr_label_remove cr_label_swap cr_update_from_base cr_squash_merge; do
  rc=0; FORGE_READONLY=1 bash -c ". '$D/bin/forge.sh'; $op acme/repo 5 x x x" >/dev/null 2>&1 || rc=$?
  ok "$op is refused when read only" "[ $rc = 99 ]"
done
ok "reads still work when FORGE_READONLY is set" "OUT=\$(FORGE_READONLY=1 bash -c \". '$D/bin/forge.sh'; cr_view acme/repo 5 state\"); echo \"\$OUT\" | jq -e '.state==\"open\"' >/dev/null"

echo "--- item 1: a failed comments call is not swallowed into an empty success"
rc=0; STUB_COMMENTS_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_list_comments acme/repo 5" >/dev/null 2>"$T/err" || rc=$?
ok "cr_list_comments propagates a failed gh call instead of returning [] with exit 0" "[ $rc -ne 0 ]"

echo "--- item 2: mergeCommitSha stays a present, null field on an open pull request"
OUT=$(run 'cr_view acme/repo 5 "state,mergeCommitSha"')
ok "an open PR: the object survives, mergeCommitSha is null, not missing" "echo \"\$OUT\" | jq -e '.state==\"open\" and has(\"mergeCommitSha\") and .mergeCommitSha==null' >/dev/null"
OUT=$(STUB_MERGECOMMIT=deadbeef run 'cr_view acme/repo 5 mergeCommitSha')
ok "a merged PR: mergeCommitSha carries the real sha" "[ \"\$(echo \"\$OUT\" | jq -r .mergeCommitSha)\" = deadbeef ]"

echo "--- item 3: authorIsBot, not the AI signature text, decides which comments score-pr.sh keeps"
OUT=$(run 'cr_list_comments acme/repo 5')
ok "a real bot account is authorIsBot true even though its text matches the signature" "echo \"\$OUT\" | jq -e '.[0].author==\"factory-bot\" and .[0].authorIsBot==true' >/dev/null"
ok "an owner comment is authorIsBot false even though it also ends with the AI signature" "echo \"\$OUT\" | jq -e '.[1].author==\"owner\" and .[1].authorIsBot==false' >/dev/null"

echo "--- item 4: mergeable keeps UNSTABLE, DRAFT and HAS_HOOKS apart from a genuine UNKNOWN"
OUT=$(STUB_MERGESTATE=UNSTABLE run 'cr_view acme/repo 5 mergeable')
ok "UNSTABLE is its own state, not unknown" "[ \"\$(echo \"\$OUT\" | jq -r .mergeable)\" = unstable ]"
OUT=$(STUB_MERGESTATE=DRAFT run 'cr_view acme/repo 5 mergeable')
ok "DRAFT is its own state, not unknown" "[ \"\$(echo \"\$OUT\" | jq -r .mergeable)\" = draft ]"
OUT=$(STUB_MERGESTATE=HAS_HOOKS run 'cr_view acme/repo 5 mergeable')
ok "HAS_HOOKS is its own state, not unknown" "[ \"\$(echo \"\$OUT\" | jq -r .mergeable)\" = has_hooks ]"
OUT=$(STUB_MERGESTATE=UNKNOWN STUB_MERGEABLE=UNKNOWN run 'cr_view acme/repo 5 mergeable')
ok "a genuine UNKNOWN is still reported as unknown (the only value merge.sh retries on)" "[ \"\$(echo \"\$OUT\" | jq -r .mergeable)\" = unknown ]"
OUT=$(STUB_MERGESTATE=DIRTY run 'cr_view acme/repo 5 mergeable')
ok "DIRTY is still reported as conflict" "[ \"\$(echo \"\$OUT\" | jq -r .mergeable)\" = conflict ]"

echo "--- item 5: checks keep duplicate names and do not fail ACTION_REQUIRED"
STUB_CHECKS_JSON='[{"name":"build","conclusion":"SUCCESS"},{"name":"build","conclusion":"FAILURE"},{"name":"test","conclusion":"ACTION_REQUIRED"}]'
# shellcheck disable=SC2034 # referenced by the ok/eval assertions below
OUT=$(STUB_CHECKS_JSON="$STUB_CHECKS_JSON" run 'cr_checks acme/repo 5')
ok "a duplicate check name is kept, not deduplicated" "[ \"\$(echo \"\$OUT\" | jq 'length')\" = 3 ]"
ok "each duplicate keeps its own pass or fail" "echo \"\$OUT\" | jq -e '.[0].state==\"pass\" and .[1].state==\"fail\"' >/dev/null"
ok "ACTION_REQUIRED is \"other\", never \"fail\"" "echo \"\$OUT\" | jq -e '.[2].name==\"test\" and .[2].state==\"other\"' >/dev/null"

echo "--- item 6: setup/doctor.sh and precheck-health.sh refuse to write"
ok "setup/doctor.sh sets FORGE_READONLY=1 (as code, not only in a comment)" "grep -qE '^FORGE_READONLY=1' '$D/setup/doctor.sh'"
ok "prechecks/precheck-health.sh sets FORGE_READONLY=1 (as code, not only in a comment)" "grep -qE '^FORGE_READONLY=1' '$D/prechecks/precheck-health.sh'"
: > "$STUB_LOG"
bash -c "FORGE_READONLY=1; . '$D/bin/forge.sh'; cr_comment acme/repo 5 --body hi" >/dev/null 2>&1; rc=$?
ok "with that guard set the way doctor.sh and precheck-health.sh set it, a write is refused" "[ $rc = 99 ] && [ ! -s '$STUB_LOG' ]"

echo "--- DEV-592: GitHub merge pins the verified head and update failures are errors"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write"
OUT=$(bash -c ". '$D/bin/forge.sh'; cr_squash_merge acme/repo 5 subj body abc123def" 2>"$T/err"); rc=$?
ok "cr_squash_merge passes the verified head as --match-head-commit" "[ $rc = 0 ] && grep -q '^gh pr merge 5 -R acme/repo --squash --subject subj --body body --match-head-commit abc123def\$' '$STUB_LOG'"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write"
OUT=$(STUB_MERGE_RC=1 STUB_MERGE_OUT='Head branch was modified. Review and try the merge again.' bash -c ". '$D/bin/forge.sh'; cr_squash_merge acme/repo 5 subj body abc123def" 2>"$T/err"); rc=$?
ok "cr_squash_merge preserves gh's exit code and error output when the head pin refuses the merge" "[ $rc = 1 ] && echo \"\$OUT\" | grep -q 'Head branch was modified' && grep -q 'match-head-commit abc123def' '$STUB_LOG'"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write"
rc=0; bash -c ". '$D/bin/forge.sh'; cr_squash_merge acme/repo 5 subj body ''" >"$T/out" 2>"$T/err" || rc=$?
ok "an empty expected sha is refused with exit 2 before any gh write" "[ $rc = 2 ] && [ ! -s '$T/out' ] && grep -q 'refusing to squash merge 5' '$T/err' && [ ! -s '$STUB_LOG' ] && [ ! -e '$STUB_LOG.write' ]"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write"
rc=0; bash -c ". '$D/bin/forge.sh'; cr_squash_merge acme/repo 5 subj body not-a-sha" >"$T/out" 2>"$T/err" || rc=$?
ok "a non-hex expected sha is refused with exit 2 before any gh write" "[ $rc = 2 ] && [ ! -s '$T/out' ] && grep -q 'refusing to squash merge 5' '$T/err' && [ ! -s '$STUB_LOG' ] && [ ! -e '$STUB_LOG.write' ]"
OUT=$(run 'cr_update_from_base acme/repo 5'); rc=$?
ok "cr_update_from_base prints updated and exits 0 when gh succeeds" "[ $rc = 0 ] && [ \"\$OUT\" = updated ]"
OUT=$(STUB_UPDATE_ERR='hint: conflict detection is disabled for this branch' run 'cr_update_from_base acme/repo 5'); rc=$?
ok "a successful update whose stderr mentions conflict still prints updated, not conflict" "[ $rc = 0 ] && [ \"\$OUT\" = updated ]"
OUT=$(STUB_UPDATE_RC=1 STUB_UPDATE_OUT='Rebase conflict, manual resolution needed' run 'cr_update_from_base acme/repo 5'); rc=$?
ok "a failure that names a conflict still prints conflict and exits 0" "[ $rc = 0 ] && [ \"\$OUT\" = conflict ]"
OUT=$(STUB_UPDATE_RC=1 STUB_UPDATE_ERR='GraphQL: merge conflict between base and head (HTTP 422)' run 'cr_update_from_base acme/repo 5'); rc=$?
ok "a real failure whose conflict message is on stderr only still prints conflict and exits 0" "[ $rc = 0 ] && [ \"\$OUT\" = conflict ]"
OUT=$(STUB_UPDATE_RC=1 STUB_UPDATE_OUT='HTTP 500' STUB_UPDATE_ERR='api rejected the update' run 'cr_update_from_base acme/repo 5'); rc=$?
ok "any other update failure exits nonzero, prints nothing on stdout and reports both streams on stderr" "[ $rc -ne 0 ] && [ -z \"\$OUT\" ] && grep -q 'forge-github: update of 5 from the base branch failed: HTTP 500; api rejected the update' '$T/err'"

echo "--- DEV-857: GitHub commit runs, run detail, run jobs, job log and failed jobs rerun"
OUT=$(STUB_COMMIT_RUNS_JSON='[{"id":4242,"name":"CI","attempt":1,"status":"completed","conclusion":"failure","head_sha":"abc123","created_at":"2026-01-01T00:00:00Z"}]' run 'cr_commit_runs acme/repo abc123')
ok "cr_commit_runs returns the normalised run array" "echo \"\$OUT\" | jq -e '.[0].id==4242 and .[0].name==\"CI\" and .[0].attempt==1 and .[0].headSha==\"abc123\" and .[0].createdAt==\"2026-01-01T00:00:00Z\"' >/dev/null && grep -q 'actions/runs?head_sha=abc123' '$STUB_LOG'"
rc=0; STUB_COMMIT_RUNS_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_commit_runs acme/repo abc123" >/dev/null 2>"$T/err" || rc=$?
ok "a failed commit runs call keeps its nonzero exit" "[ $rc -ne 0 ]"
rc=0; STUB_COMMIT_RUNS_RAW='not json' bash -c ". '$D/bin/forge.sh'; cr_commit_runs acme/repo abc123" >"$T/out" 2>"$T/err" || rc=$?
ok "an unparseable commit runs answer fails instead of returning an empty array" "[ $rc -ne 0 ]"
OUT=$(run 'cr_run_detail acme/repo 4242')
ok "cr_run_detail returns one normalised run object" "echo \"\$OUT\" | jq -e '.id==4242 and .attempt==1 and .headSha==\"abc123\"' >/dev/null"
rc=0; STUB_RUN_STATE_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_run_detail acme/repo 4242" >/dev/null 2>"$T/err" || rc=$?
ok "a failed run detail read keeps its nonzero exit" "[ $rc -ne 0 ]"
rc=0; STUB_RUN_DETAIL_JSON='{"message":"Not Found"}' bash -c ". '$D/bin/forge.sh'; cr_run_detail acme/repo 4242" >/dev/null 2>"$T/err" || rc=$?
ok "an unreadable run detail answer fails" "[ $rc -ne 0 ]"
OUT=$(STUB_RUN_JOBS_JSON='[{"id":9001,"name":"tests","status":"completed","conclusion":"failure"}]' run 'cr_run_jobs acme/repo 4242')
ok "cr_run_jobs returns the latest attempt jobs" "echo \"\$OUT\" | jq -e '.[0].id==9001 and .[0].name==\"tests\" and .[0].conclusion==\"failure\"' >/dev/null && grep -q 'actions/runs/4242/jobs?per_page=100' '$STUB_LOG'"
rc=0; STUB_RUN_JOBS_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_run_jobs acme/repo 4242" >/dev/null 2>"$T/err" || rc=$?
ok "a failed run jobs read keeps its nonzero exit" "[ $rc -ne 0 ]"
OUT=$(STUB_JOB_LOG_TEXT='raw log text' run 'cr_job_log acme/repo 9001')
ok "cr_job_log returns the raw log text and asks for escape sequences first" "[ \"\$OUT\" = 'raw log text' ] && grep -q -- '--allow-escape-sequences repos/acme/repo/actions/jobs/9001/logs' '$STUB_LOG'"
: > "$STUB_LOG"
OUT=$(STUB_JOB_LOG_FLAG_UNKNOWN=1 STUB_JOB_LOG_TEXT='fallback log' run 'cr_job_log acme/repo 9001')
ok "cr_job_log retries without the flag only when gh reports an unknown flag" "[ \"\$OUT\" = 'fallback log' ] && grep -q -- '--allow-escape-sequences' '$STUB_LOG' && grep -q -- '^gh api repos/acme/repo/actions/jobs/9001/logs' '$STUB_LOG'"
rc=0; STUB_JOB_LOG_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_job_log acme/repo 9001" >/dev/null 2>"$T/err" || rc=$?
ok "a failed job log read keeps its nonzero exit" "[ $rc -ne 0 ]"
: > "$STUB_LOG.write"
OUT=$(run 'cr_rerun_failed acme/repo 4242'); rc=$?
ok "cr_rerun_failed posts to rerun-failed-jobs" "[ $rc = 0 ] && grep -q 'api -X POST repos/acme/repo/actions/runs/4242/rerun-failed-jobs' '$STUB_LOG' && [ -s '$STUB_LOG.write' ]"
rc=0; STUB_RERUN_FAIL=1 bash -c ". '$D/bin/forge.sh'; cr_rerun_failed acme/repo 4242" >/dev/null 2>"$T/err" || rc=$?
ok "a failed rerun call keeps its nonzero exit" "[ $rc -ne 0 ]"
: > "$STUB_LOG.write"; : > "$STUB_LOG"
rc=0; FORGE_READONLY=1 bash -c ". '$D/bin/forge.sh'; cr_rerun_failed acme/repo 4242" >/dev/null 2>"$T/err" || rc=$?
ok "FORGE_READONLY refuses cr_rerun_failed with 99 and calls no gh" "[ $rc = 99 ] && [ ! -s '$STUB_LOG' ] && [ ! -s '$STUB_LOG.write' ]"

echo "--- no script outside the allowed files runs gh or glab"
# Strip heredoc bodies (review-stage.sh and others post example "gh ..." or "glab ..." text to a bot or a PR) and
# comments, then look for gh or glab only where one is actually the command of a line: first word, or right after a
# separator (;, &&, ||, |, backtick, $().
strip_code() {
  local f="$1" indoc=0 term="" line t
  while IFS= read -r line || [ -n "$line" ]; do
    if [ "$indoc" = 1 ]; then [ "$line" = "$term" ] && indoc=0; continue; fi
    case "$line" in *'<<'*)
      t=$(printf '%s' "$line" | sed -nE "s/.*<<-?['\"]?([A-Za-z_][A-Za-z0-9_]*)['\"]?.*/\\1/p")
      [ -n "$t" ] && { indoc=1; term="$t"; };;
    esac
    printf '%s\n' "$line" | sed -E 's/#.*$//'
  done < "$f"
}
BAD=""
for f in "$D"/bin/*.sh "$D"/prechecks/*.sh "$D"/setup/*.sh; do
  case "$(basename "$f")" in forge-github.sh|forge-gitlab.sh|nodash.sh) continue;; esac
  if strip_code "$f" | grep -nE '(^[[:space:]]*(gh|glab)[[:space:]])|([;&|(`]|\$\()[[:space:]]*(gh|glab)[[:space:]]' >/dev/null; then BAD="$BAD ${f#$D/}"; fi
done
ok "only forge-github.sh, forge-gitlab.sh and nodash.sh run gh or glab outside the shim" "[ -z '$BAD' ]"
[ -z "$BAD" ] || echo "      found gh or glab outside the allowed files:$BAD"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
