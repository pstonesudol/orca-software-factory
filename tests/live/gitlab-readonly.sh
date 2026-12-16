#!/bin/bash
# tests/live/gitlab-readonly.sh PROJECT_URL MR_NUMBER
# Not part of CI (not listed in .github/workflows/ci.yml) and never run automatically: it calls the real glab CLI
# against a real GitLab project with whatever credentials "glab auth status" already holds on this machine. Calls
# only the read functions (cr_view, cr_list, cr_diff, cr_checks, cr_list_comments, cr_unresolved_threads,
# cr_label_list, cr_repo_info, cr_auth_check, cr_whoami); FORGE_READONLY=1 is also set so a write call refuses
# instead of acting, as a second safety net on top of never calling one. Checks each result's shape (type, required
# keys, value vocabulary), not fixed values, since real data varies. Redacts every username before printing, so the
# output can be pasted into a report.
# Example: tests/live/gitlab-readonly.sh https://gitlab.com/group/project 1
set -u
D="$(cd "$(dirname "$0")/../.." && pwd)"
PROJECT_URL="${1:?usage: gitlab-readonly.sh PROJECT_URL MR_NUMBER}"
MR="${2:?usage: gitlab-readonly.sh PROJECT_URL MR_NUMBER}"
export FORGE=gitlab FORGE_READONLY=1
. "$D/bin/forge.sh" || exit 2
pass=0; fail=0
redact() { jq 'walk(if type=="object" then with_entries(if (.key|test("author|username|name";"i")) then .value="<redacted>" else . end) else . end)' 2>/dev/null; }
check() { # DESCRIPTION JQ_SHAPE_EXPRESSION  -- reads OUT from the caller
  if printf '%s' "$OUT" | jq -e "$2" >/dev/null 2>&1; then echo "PASS  $1"; pass=$((pass+1))
  else echo "FAIL  $1 (raw: $(printf '%s' "$OUT" | redact | head -c 300))"; fail=$((fail+1)); fi
}
show() { echo "  -> $(printf '%s' "$OUT" | redact | head -c 500)"; }

echo "=== cr_auth_check ==="
cr_auth_check "$PROJECT_URL" >/dev/null 2>&1; rc=$?
if [ $rc -eq 0 ]; then echo "PASS  cr_auth_check exits 0 (signed in)"; pass=$((pass+1)); else echo "FAIL  cr_auth_check exited $rc"; fail=$((fail+1)); fi

echo "=== cr_whoami ==="
OUT=$(cr_whoami "$PROJECT_URL" 2>&1); echo "  -> <redacted>"
[ -n "$OUT" ] && { echo "PASS  cr_whoami returned a non-empty username"; pass=$((pass+1)); } || { echo "FAIL  cr_whoami returned nothing"; fail=$((fail+1)); }

echo "=== cr_repo_info ==="
OUT=$(cr_repo_info "$PROJECT_URL" 2>&1); show
check "cr_repo_info has a defaultBranch string and a known permission value" \
  '(.defaultBranch|type=="string" and length>0) and (.permission|IN("admin","maintain","write","read","none"))'

echo "=== cr_view (full normalised shape) ==="
OUT=$(cr_view "$PROJECT_URL" "$MR" 'number,url,title,body,headSha,headBranch,baseBranch,labels,mergedAt,mergeCommitSha,state,mergeable,files' 2>&1); show
check "cr_view is an object with every requested field present" \
  'has("number") and has("url") and has("title") and has("body") and has("headSha") and has("headBranch") and has("baseBranch") and has("labels") and has("mergedAt") and has("mergeCommitSha") and has("state") and has("mergeable") and has("files")'
check "number is the MR iid, headSha looks like a commit sha, state is open/closed/merged/locked" \
  '(.number|type=="number") and (.headSha|type=="string" and test("^[0-9a-f]{7,40}$")) and (.state|IN("open","closed","merged","locked"))'
check "labels is a plain array (no name-wrapping, unlike GitHub)" '.labels|type=="array"'
check "files, when present, is an array of {path,additions,deletions}" \
  '.files==null or (.files|type=="array" and all(.[]; has("path") and (.additions|type=="number") and (.deletions|type=="number")))'
check "mergeable is one of the normalised values or an unmapped raw value, never null" '.mergeable|type=="string" and length>0'

echo "=== cr_list (open merge requests) ==="
OUT=$(cr_list "$PROJECT_URL" number,state,title --state open --limit 5 2>&1); show
check "cr_list returns an array of objects shaped like cr_view, capped at the given limit" \
  'type=="array" and length<=5 and all(.[]; has("number") and has("state") and has("title"))'

echo "=== cr_diff ==="
OUT=$(cr_diff "$PROJECT_URL" "$MR" 2>&1); echo "  -> $(printf '%s' "$OUT" | head -c 200 | tr '\n' ' ')"
[ -n "$OUT" ] && { echo "PASS  cr_diff returned a non-empty unified diff"; pass=$((pass+1)); } || { echo "FAIL  cr_diff returned nothing"; fail=$((fail+1)); }

echo "=== cr_checks ==="
# Round 9: a real, permanent error (a head pipeline that has definitively ended with no jobs at all, most commonly
# because CI is switched off or the account is not verified) is now a nonzero exit with a reason on stderr, never an
# empty array passed off as "no pipeline yet" (bin/forge-gitlab.sh's FG_CHECKS_FATAL). Both outcomes are correct here:
# an array (possibly empty, if there truly is no pipeline for the current head) when CI can run, or a nonzero exit
# whose own reason text actually explains why (never a silent, unexplained failure).
cr_checks "$PROJECT_URL" "$MR" >/tmp/gl-ro-checks.$$ 2>/tmp/gl-ro-checks-err.$$; checks_rc=$?
OUT=$(cat /tmp/gl-ro-checks.$$ 2>/dev/null); CHECKS_ERR=$(cat /tmp/gl-ro-checks-err.$$ 2>/dev/null); rm -f /tmp/gl-ro-checks.$$ /tmp/gl-ro-checks-err.$$
if [ $checks_rc -eq 0 ]; then
  show
  check "cr_checks is an array (possibly empty if there is no pipeline for the current head)" \
    'type=="array" and all(.[]; has("name") and (.state|IN("pass","fail","pending","other")))'
else
  # CHECKS_ERR is a plain diagnostic string, not JSON: piping it through redact() (a jq filter) would silently print
  # nothing at all on a jq parse failure, which is exactly the bug that made this branch unreadable the first time
  # this ran live; it carries no username either, so it is shown as is.
  echo "  -> $(printf '%s' "$CHECKS_ERR" | head -c 300)"
  case "$CHECKS_ERR" in
    *"CI"*|*"not verified"*|*"no jobs"*|*"switched off"*)
      echo "PASS  cr_checks is off (reason printed): $(printf '%s' "$CHECKS_ERR" | head -c 200)"; pass=$((pass+1));;
    *) echo "FAIL  cr_checks failed with an unexplained or unexpected reason"; fail=$((fail+1));;
  esac
fi

echo "=== cr_list_comments ==="
OUT=$(cr_list_comments "$PROJECT_URL" "$MR" 2>&1); show
check "cr_list_comments is an array of {id,author,authorIsBot,body,createdAt}, oldest first if more than one" \
  'type=="array" and all(.[]; has("id") and has("author") and (.authorIsBot|type=="boolean") and has("body") and has("createdAt")) and (([.[].createdAt]|sort)==[.[].createdAt])'

echo "=== cr_unresolved_threads ==="
OUT=$(cr_unresolved_threads "$PROJECT_URL" "$MR" 2>&1); show
check "cr_unresolved_threads is a non-negative integer" 'type=="number" and .>=0 and .==floor'

echo "=== cr_label_list ==="
OUT=$(cr_label_list "$PROJECT_URL" 2>&1 | jq -R -s -c 'split("\n")|map(select(length>0))'); show
check "cr_label_list is a list of label name strings" 'type=="array" and all(.[]; type=="string" and length>0)'

echo; echo "RESULT: $pass passed, $fail failed (live, read only, against $PROJECT_URL #$MR)"; [ $fail = 0 ]
