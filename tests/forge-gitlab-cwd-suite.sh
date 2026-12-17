#!/bin/bash
# shellcheck disable=SC2034
# tests/forge-gitlab-cwd-suite.sh [REPO_DIR]
# Runs every cr_* function against a stub glab from three different kinds of current directory: no git repository at
# all, a git repository whose only remote points at github.com, and one whose only remote points at gitlab.com. glab
# 1.134.0's own "mr create" was confirmed live to inspect the current directory's git remotes even when -R is given,
# and refuse with "none of the git remotes configured for this repository point to a known GitLab host" when none of
# them do -- exactly the first folder the Software Factory actually runs its scripts from, a GitHub checkout. Every
# write in bin/forge-gitlab.sh now goes through "glab api ... --hostname" instead (never a "glab mr"/"glab label"
# subcommand), which this proves behaves identically in all three folders, not only by argument.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-forge-gitlab-cwd.XXXXXX") || exit 2
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/stub"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/glab" <<'EOF'
#!/bin/bash
echo "glab $*" >> "$STUB_LOG"
case " $* " in *" --jq "*) echo "unknown flag: --jq." >&2; exit 1;; esac
case " $* " in *" --paginate "*)
  case " $* " in *" --output ndjson "*) ;; *) echo "stub glab: --paginate without --output ndjson is unsafe" >&2; exit 1;; esac ;;
esac
METHOD=""; INPUTFILE=""; prevarg=""
for a in "$@"; do
  case "$prevarg" in -X) METHOD="$a";; --input) INPUTFILE="$a";; esac
  prevarg="$a"
done
if [ "$1" = api ] && [ -n "$METHOD" ]; then
  case "$2 $METHOD" in
    "projects/acme%2Fstorefront/merge_requests POST") echo '{"iid":5,"web_url":"https://gitlab.example.com/acme/storefront/-/merge_requests/5"}'; exit 0;;
    "projects/acme%2Fstorefront/merge_requests/5/notes POST") echo '{"id":1}'; exit 0;;
    "projects/acme%2Fstorefront/labels POST") echo '{"name":"bug"}'; exit 0;;
    "projects/acme%2Fstorefront/merge_requests/5 PUT") echo '{"iid":5}'; exit 0;;
    "projects/acme%2Fstorefront/merge_requests/5/rebase PUT") exit 0;;
    "projects/acme%2Fstorefront/merge_requests/5/merge PUT") echo '{"state":"merged","merge_commit_sha":"deadbeefmerged"}'; exit 0;;
  esac
fi
case "$*" in
  "api projects/acme%2Fstorefront/merge_requests/5?include_rebase_in_progress=true --hostname gitlab.example.com")
    echo '{"rebase_in_progress":false,"merge_error":null,"diff_refs":{"base_sha":"headsha1"},"target_branch":"main"}'; exit 0;;
  "api projects/acme%2Fstorefront/repository/branches/main --hostname gitlab.example.com")
    echo '{"name":"main","commit":{"id":"headsha1"}}'; exit 0;;
  "api projects/acme%2Fstorefront/merge_requests/5 --hostname gitlab.example.com")
    echo '{"iid":5,"state":"opened","title":"t","description":"b","source_branch":"factory/ENG-1","target_branch":"main","web_url":"https://gitlab.example.com/acme/storefront/-/merge_requests/5","labels":[],"detailed_merge_status":"mergeable","merged_at":null,"merge_commit_sha":null,"sha":"headsha1","head_pipeline":{"id":900,"sha":"headsha1"},"diff_refs":{"base_sha":"headsha1"}}'; exit 0;;
  "api projects/acme%2Fstorefront/merge_requests?per_page=100&state=opened --hostname gitlab.example.com --paginate --output ndjson")
    echo '{"iid":5,"state":"opened","title":"t"}'; exit 0;;
  "api projects/acme%2Fstorefront/pipelines/900/jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    echo '{"name":"build","status":"success","allow_failure":false}'; exit 0;;
  "api projects/acme%2Fstorefront/pipelines/900/trigger_jobs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    exit 0;;
  "api projects/acme%2Fstorefront/merge_requests/5/notes?per_page=100&sort=asc&order_by=created_at --hostname gitlab.example.com --paginate --output ndjson")
    echo '{"id":1,"body":"hi. Authored by AI","created_at":"2026-01-01T00:00:00Z","system":false,"author":{"username":"factory-bot"}}'; exit 0;;
  "api projects/acme%2Fstorefront/merge_requests/5/diffs?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    echo '{"old_path":"a","new_path":"b","diff":"x","new_file":false,"deleted_file":false,"collapsed":false,"too_large":false}'; exit 0;;
  "api projects/acme%2Fstorefront/merge_requests/5/raw_diffs --hostname gitlab.example.com")
    printf 'diff --git a/a b/b\nindex aaa..bbb 100644\n--- a/a\n+++ b/b\nx\n'; exit 0;;
  "api projects/acme%2Fstorefront/merge_requests/5/discussions?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    exit 0;;
  "api projects/acme%2Fstorefront/labels?per_page=100 --hostname gitlab.example.com --paginate --output ndjson")
    echo '{"name":"bug"}'; exit 0;;
  "api projects/acme%2Fstorefront/pipelines?per_page=1&order_by=id&sort=desc --hostname gitlab.example.com")
    echo '[]'; exit 0;;
  "api projects/acme%2Fstorefront --hostname gitlab.example.com")
    echo '{"default_branch":"main","permissions":{"project_access":{"access_level":40},"group_access":null},"builds_access_level":"disabled"}'; exit 0;;
  "auth status --hostname gitlab.example.com") exit 0;;
  "api user --hostname gitlab.example.com") echo '{"username":"factory-bot"}'; exit 0;;
esac
echo "UNEXPECTED glab $*" >> "$STUB_LOG.bad"; exit 99
EOF
chmod +x "$T/stub/glab"
cat > "$T/stub/gh" <<'EOF'
#!/bin/bash
echo "UNEXPECTED gh $*" >> "$STUB_LOG.bad"; exit 99
EOF
chmod +x "$T/stub/gh"
export PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" STUB_LOG="$T/calls" FORGE_GITLAB_POLL_FAST=1
export REPO="https://gitlab.example.com/acme/storefront" T

# RUN_EVERY_CR runs every cr_* function once, read and write both, and reports (on stdout) exactly which ones failed,
# so a caller can diff that same output across all three folders and confirm it is identical regardless of cwd.
RUN_EVERY_CR() {
  local f
  f=$(mktemp "${TMPDIR:-/tmp}/glwrite-cwdbody.XXXXXX"); printf 'body\n' > "$f"
  {
    run_one() { local fn="$1"; "$@" >/dev/null 2>/dev/null; [ $? -eq 0 ] && echo "OK $fn" || echo "FAIL $fn"; }
    run_one cr_view "$REPO" 5 state
    run_one cr_list "$REPO" number,state --state open
    run_one cr_checks "$REPO" 5
    run_one cr_diff "$REPO" 5
    run_one cr_list_comments "$REPO" 5
    run_one cr_list_reviews "$REPO" 5
    run_one cr_head_pushed "$REPO" 5
    run_one cr_unresolved_threads "$REPO" 5
    run_one cr_label_list "$REPO"
    run_one cr_repo_info "$REPO"
    run_one cr_auth_check "$REPO"
    run_one cr_whoami "$REPO"
    run_one cr_create "$REPO" main "factory/ENG-1" "t" "$f"
    run_one cr_comment "$REPO" 5 --body hi
    run_one cr_label_create "$REPO" bug FBCA04 "d"
    run_one cr_label_add "$REPO" 5 bug
    run_one cr_label_remove "$REPO" 5 bug
    run_one cr_update_from_base "$REPO" 5
    run_one cr_squash_merge "$REPO" 5 subj body deadbeefdeadbeefdeadbeefdeadbeefdeadbeef
  }
  rm -f "$f"
}

echo "--- folder 1: no git repository at all"
: > "$STUB_LOG"
# shellcheck disable=SC2034 # referenced by the ok/eval assertions below
RESULT_NOGIT=$(cd "$T" && FORGE=gitlab bash -c ". '$D/bin/forge.sh'; $(declare -f RUN_EVERY_CR); RUN_EVERY_CR")
ok "every cr_* call succeeds from a folder with no git repository at all" "! echo \"\$RESULT_NOGIT\" | grep -q '^FAIL'"
ok "nothing fell through to a real gh (none of these calls depend on this folder having any git remote)" "[ ! -e '$STUB_LOG.bad' ]"

echo "--- folder 2: a git repository whose only remote points at github.com (the bug glab's own mr create hit live)"
GH_DIR="$T/gh-repo"; mkdir -p "$GH_DIR"; git -C "$GH_DIR" init -q -b main
git -C "$GH_DIR" remote add origin https://github.com/acme/unrelated.git
: > "$STUB_LOG"; rm -f "$STUB_LOG.bad"
# shellcheck disable=SC2034 # referenced by the ok/eval assertions below
RESULT_GH=$(cd "$GH_DIR" && FORGE=gitlab bash -c ". '$D/bin/forge.sh'; $(declare -f RUN_EVERY_CR); RUN_EVERY_CR")
ok "every cr_* call succeeds from a GitHub git repository (this is the folder the live bug actually happened in)" "! echo \"\$RESULT_GH\" | grep -q '^FAIL'"
ok "the result from a GitHub-remote folder is identical to a folder with no git repository at all" "[ \"\$RESULT_GH\" = \"\$RESULT_NOGIT\" ]"
ok "nothing fell through to a real gh" "[ ! -e '$STUB_LOG.bad' ]"

echo "--- folder 3: a git repository whose only remote points at gitlab.com (a different project than the one under test)"
GL_DIR="$T/gl-repo"; mkdir -p "$GL_DIR"; git -C "$GL_DIR" init -q -b main
git -C "$GL_DIR" remote add origin https://gitlab.com/someone-else/unrelated.git
: > "$STUB_LOG"; rm -f "$STUB_LOG.bad"
# shellcheck disable=SC2034 # referenced by the ok/eval assertions below
RESULT_GL=$(cd "$GL_DIR" && FORGE=gitlab bash -c ". '$D/bin/forge.sh'; $(declare -f RUN_EVERY_CR); RUN_EVERY_CR")
ok "every cr_* call succeeds from an unrelated GitLab git repository too" "! echo \"\$RESULT_GL\" | grep -q '^FAIL'"
ok "the result from a GitLab-remote folder is identical to the other two" "[ \"\$RESULT_GL\" = \"\$RESULT_NOGIT\" ]"
ok "nothing fell through to a real gh" "[ ! -e '$STUB_LOG.bad' ]"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
