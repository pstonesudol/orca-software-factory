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
    RAW='{"number":5,"state":"'"$PRST"'","title":"t","body":"b","headRefName":"factory/ENG-1","headRefOid":"abc123","baseRefName":"main","labels":[{"name":"needs-human"}],"mergeStateStatus":"'"$MSS"'","mergeable":"'"$MRG"'","mergedAt":null,"mergeCommit":'"$MCOBJ"',"files":[],"statusCheckRollup":'"$CHK"'}'
    if [ -n "$EXTRA" ]; then RAW="${RAW%\}}$EXTRA}"; fi
    if [ -n "$JQEXPR" ]; then echo "$RAW" | jq -c "$JQEXPR"; else echo "$RAW"; fi
    exit 0;;
  "pr list --repo acme/repo "*)
    if [ -n "$STUB_LIST_RAW" ]; then
      if [ -n "$JQEXPR" ]; then echo "$STUB_LIST_RAW" | jq -c "$JQEXPR"; else echo "$STUB_LIST_RAW"; fi
    else
      echo '[{"number":5,"state":"open"}]'
    fi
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
    S="$STUB_COMMIT_STATUS_STATE"
    if [ -n "$S" ]; then
      echo '{"state":"'"$S"'","statuses":[{"context":"tests macOS","state":"'"$S"'"},{"context":"other","state":"success"}]}'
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
    exit "${STUB_UPDATE_RC:-0}";;
  "pr comment"*|"pr create"*|"label create"*|"pr edit"*) echo "WRITE-CALLED" >> "$STUB_LOG.write"; exit 0;;
  "pr merge"*)
    echo "WRITE-CALLED" >> "$STUB_LOG.write"
    if [ -n "${STUB_MERGE_OUT:-}" ]; then printf '%s\n' "$STUB_MERGE_OUT" >&2; fi
    exit "${STUB_MERGE_RC:-0}";;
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
run() { : > "$STUB_LOG"; bash -c ". '$D/bin/forge.sh'; $1" 2>"$T/err"; }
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
STUB_CHECKS_JSON='[{"name":"build","conclusion":"SUCCESS","completedAt":"2026-12-22T10:05:00Z","startedAt":"2026-12-22T10:00:00Z"},{"name":"test","conclusion":"FAILURE","completedAt":"2026-12-22T10:02:00Z","startedAt":"2026-12-22T10:01:00Z"},{"name":"unfinished","status":"IN_PROGRESS","completedAt":"0001-01-01T00:00:00Z","startedAt":"2026-12-22T10:03:00Z"},{"name":"queued","status":"QUEUED","createdAt":"2026-12-22T10:04:00Z"},{"name":"unknown","status":"QUEUED"}]'
OUT=$(STUB_CHECKS_JSON="$STUB_CHECKS_JSON" run 'cr_checks acme/repo 5')
ok "cr_checks carries at from when the run started (startedAt, then createdAt), not completedAt, ignores the zero timestamp, and is null when none is present" "echo \"\$OUT\" | jq -e '.[0].at==\"2026-12-22T10:00:00Z\" and .[1].at==\"2026-12-22T10:01:00Z\" and .[2].name==\"unfinished\" and .[2].at==\"2026-12-22T10:03:00Z\" and .[3].at==\"2026-12-22T10:04:00Z\" and .[4].name==\"unknown\" and .[4].at==null' >/dev/null"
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

echo "--- writes reach gh normally"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write"
bash -c ". '$D/bin/forge.sh'; cr_comment acme/repo 5 --body hi; cr_label_add acme/repo 5 bug; cr_label_swap acme/repo 5 waiting approved; cr_squash_merge acme/repo 5 subj body abc123def" >/dev/null 2>&1
ok "writes go through when FORGE_READONLY is unset" "[ -e '$STUB_LOG.write' ] && [ \"\$(wc -l < '$STUB_LOG.write' | tr -d ' ')\" = 4 ]"
ok "cr_label_swap sends one gh call carrying both flags" "grep -q -- 'pr edit 5 -R acme/repo --add-label waiting --remove-label approved' '$STUB_LOG'"
: > "$STUB_LOG"
bash -c ". '$D/bin/forge.sh'; cr_squash_merge acme/repo 5 subj body deadbeef" >/dev/null 2>&1
ok "cr_squash_merge pins the GitHub merge with --match-head-commit when an expected head is given" "grep -q -- 'gh pr merge 5 -R acme/repo --squash --subject subj --body body --match-head-commit deadbeef' '$STUB_LOG'"
: > "$STUB_LOG"
rc=0; bash -c ". '$D/bin/forge.sh'; cr_squash_merge acme/repo 5 subj body" >/dev/null 2>&1 || rc=$?
ok "cr_squash_merge refuses a missing expected head without calling gh" "[ $rc = 2 ] && [ ! -s '$STUB_LOG' ]"

echo "--- FORGE_READONLY guard"
: > "$STUB_LOG"; rm -f "$STUB_LOG.write"
# shellcheck disable=SC2034 # referenced by the ok/eval assertion below
ERR=$(FORGE_READONLY=1 bash -c ". '$D/bin/forge.sh'; cr_comment acme/repo 5 --body hi" 2>&1); rc=$?
ok "a write is refused: exit 99, a message, no gh call" "[ $rc = 99 ] && echo \"\$ERR\" | grep -q 'blocked write' && [ ! -e '$STUB_LOG.write' ] && [ ! -s '$STUB_LOG' ]"
for op in cr_create cr_label_create cr_label_add cr_label_remove cr_label_swap cr_update_from_base cr_squash_merge; do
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
OUT=$(STUB_UPDATE_RC=1 STUB_UPDATE_OUT='Rebase conflict, manual resolution needed' run 'cr_update_from_base acme/repo 5'); rc=$?
ok "a failure that names a conflict still prints conflict and exits 0" "[ $rc = 0 ] && [ \"\$OUT\" = conflict ]"
OUT=$(STUB_UPDATE_RC=1 STUB_UPDATE_OUT='HTTP 500' run 'cr_update_from_base acme/repo 5'); rc=$?
ok "any other update failure exits nonzero, prints nothing on stdout and reports the message on stderr" "[ $rc -ne 0 ] && [ -z \"\$OUT\" ] && grep -q 'forge-github: update of 5 from the base branch failed: HTTP 500' '$T/err'"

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
