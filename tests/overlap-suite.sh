#!/bin/bash
# tests/overlap-suite.sh [REPO_DIR]
# Stub suite for bin/overlap.sh: a plan touching files changed by an open pull request is
# held with one Linear comment naming it, the hold lifts when that pull request is merged
# or closed, non-overlapping work and the ticket's own pull request are ignored, and an
# unreadable plan or pull request list exits 2 without holding or proceeding.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"; T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-overlap.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co"
export HOME="$T/home" PATH="$T/stub:/usr/bin:/bin:/opt/homebrew/bin:/usr/sbin:/sbin" STUB_LOG="$T/calls"
pass=0; fail=0
ok() { if eval "$2"; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

cat > "$T/stub/gh" <<'EOS'
#!/bin/bash
echo "gh $*" >> "$STUB_LOG"
JQEXPR=""; prev=""
for a in "$@"; do [ "$prev" = "--jq" ] && JQEXPR="$a"; prev="$a"; done
if [ "$1 $2" = "auth status" ]; then exit 0; fi
if [ "$1" = "api" ]; then
  if [[ "$2" =~ ^repos/acme/test-app/pulls/([0-9]+)/files\?per_page=100$ ]]; then
    n="${BASH_REMATCH[1]}"
    if [ "${STUB_FILES_FAIL:-0}" = 1 ]; then echo "gh: simulated pull request files failure" >&2; exit 1; fi
    raw=$(printf '%s\n' "${STUB_PRS:-[]}" | jq -c --argjson n "$n" '[.[] | select(.number == $n) | .files[]? | {filename: .path, previous_filename: (.previousPath // null), additions: (.additions // 0), deletions: (.deletions // 0)}]')
    if [ -n "$JQEXPR" ]; then printf '%s' "$raw" | jq -c "$JQEXPR"; else printf '%s\n' "$raw"; fi
    exit 0
  fi
  echo "unexpected gh $*" >&2; exit 99
fi
if [ "$1 $2" = "pr list" ]; then
  if [ "${STUB_LIST_FAIL:-0}" = 1 ]; then echo "gh: simulated pull request list failure" >&2; exit 1; fi
  printf '%s\n' "${STUB_PRS:-[]}"; exit 0
fi
echo "unexpected gh $*" >&2; exit 99
EOS
cat > "$T/stub/orca" <<'EOS'
#!/bin/bash
echo "orca $*" >> "$STUB_LOG"
case "$1 $2" in
  "linear issue")
    if [[ " $* " == *" --comments "* ]]; then
      jq --arg k "$3" '{result:{issue:{identifier:$k},comments:.,meta:{partial:false,includeErrors:[],sections:{comments:{hasMore:false,capReached:false}}}}}' "$T/comments.json"
      exit 0
    fi
    if [ "${STUB_LINEAR_FAIL:-0}" = 1 ]; then echo "orca: simulated Linear read failure" >&2; exit 1; fi
    st=$(printf '%s\n' "${STUB_LINEAR_STATES:-}" | jq -r --arg k "$3" '.[$k] // empty' 2>/dev/null)
    [ -n "$st" ] || st="${STUB_LINEAR_STATE:-In Progress}"
    printf '{"result":{"issue":{"identifier":"%s","state":{"name":"%s"}}}}\n' "$3" "$st"
    exit 0;;
  "linear comment")
    if [ "$3" = add ] && [ "$5" = --body ]; then
      jq --arg b "$6" '. + [{body:$b}]' "$T/comments.json" > "$T/comments.tmp" && mv "$T/comments.tmp" "$T/comments.json"
      printf '%s\n' "$6" >> "$T/comment_bodies"
      if [ "${STUB_COMMENT_LOSE_ONCE:-0}" = 1 ] && [ ! -f "$T/comment_lost" ]; then
        : > "$T/comment_lost"; exit 1
      fi
      exit 0
    fi
    exit 99;;
esac
exit 99
EOS
chmod +x "$T/stub/"*
export T

git init -q -b main "$T/co"
env PROJECT_NAME="Test App" GITHUB_REPO=acme/test-app TEAM=ENG LINEAR_WORKSPACE=ws CHECKOUT_PATH="$T/co" CHECKS_RE='^(build|test)' "$D/setup/init.sh" </dev/null > "$T/init.log" 2>&1 || { cat "$T/init.log"; exit 1; }
SF="$HOME/.orca/software-factory"; P="$SF/intake-policy.json"
jq '.enabled=true' "$P" > "$T/p" && mv "$T/p" "$P"

state_file() { printf '%s\n' "$SF/state/claims/test-app/DEV-254/state.json"; }
new_claim() {
  rm -rf "$SF/state/claims/test-app"; mkdir -p "$SF/state/claims/test-app/DEV-254"
  printf '%s\n' '{"issue":"DEV-254","repo":"acme/test-app","stage":"spec","startedAt":"2026-01-01T00:00:00Z","stageStartedAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z"}' > "$(state_file)"
}
reset_comments() { printf '[]\n' > "$T/comments.json"; : > "$T/comment_bodies"; rm -f "$T/comment_lost"; }
PLAN_FILE="$HOME/orca/workspaces/test-app/dev-254-test/FACTORY_PLAN.md"
write_plan() {
  mkdir -p "$HOME/orca/workspaces/test-app/dev-254-test"
  printf '# Plan\n\n## Files to change\n\n```text\n%s\n```\n' "$1" > "$PLAN_FILE"
}
write_plan_raw() {
  mkdir -p "$HOME/orca/workspaces/test-app/dev-254-test"
  printf '%s' "$1" > "$PLAN_FILE"
}
defaults() { unset STUB_LIST_FAIL; export STUB_PRS='[]'; }
run() {
  rc=0; : > "$STUB_LOG"
  env GH_TRY_FAST=1 "$@" "$SF/bin/overlap.sh" DEV-254 > "$T/out" 2> "$T/err" || rc=$?
}
PR19='[{"number":19,"state":"open","headBranch":"outside/big-change","files":[{"path":"bin/merge.sh","additions":4,"deletions":2}]}]'
PR20='[{"number":20,"state":"open","headBranch":"outside/other","files":[{"path":"bin/merge.sh"}]}]'

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'
run STUB_PRS="$PR19"
ok "overlapping open PR 19 holds the claim and exits 1" "[ $rc = 1 ] && jq -e '.onHold==true and .overlapPr==19 and .overlapFiles==\"bin/merge.sh\"' '$(state_file)' >/dev/null"
ok "the Linear comment names PR 19 and its URL" "[ \$(jq 'length' '$T/comments.json') = 1 ] && grep -q 'PR 19' '$T/comment_bodies' && grep -q 'https://github.com/acme/test-app/pull/19' '$T/comment_bodies'"
ok "open pull requests are listed through the forge layer with files and state open" "grep -q 'pr list --repo acme/test-app --json number,state,headRefName,files' '$STUB_LOG' && grep -q -- '--state open --limit 100' '$STUB_LOG'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'
run STUB_PRS='[{"number":19,"state":"open","headBranch":"outside/renamed","files":[{"path":"bin/renamed-merge.sh","previousPath":"bin/merge.sh"}]}]'
ok "a GitHub rename holds when the plan names the old source path" "[ $rc = 1 ] && jq -e '.onHold==true and .overlapPr==19 and .overlapFiles==\"bin/merge.sh\"' '$(state_file)' >/dev/null && grep -q 'PR 19' '$T/comment_bodies'"

defaults; new_claim; reset_comments; write_plan 'bin/renamed-merge.sh'
run STUB_PRS='[{"number":19,"state":"open","headBranch":"outside/renamed","files":[{"path":"bin/renamed-merge.sh","previousPath":"bin/merge.sh"}]}]'
ok "a GitHub rename holds when the plan names the new destination path" "[ $rc = 1 ] && jq -e '.onHold==true and .overlapPr==19 and .overlapFiles==\"bin/renamed-merge.sh\"' '$(state_file)' >/dev/null && grep -q 'PR 19' '$T/comment_bodies'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'
run STUB_PRS="$PR19" STUB_FILES_FAIL=1
ok "a failed GitHub pull request file fetch exits 2 instead of passing" "[ $rc = 2 ] && jq -e '(.onHold // false) != true and (.overlapPr // null) == null' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ]"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'
"$SF/bin/claimctl.sh" set-field DEV-254 onHold true
"$SF/bin/claimctl.sh" set-field DEV-254 overlapPr 19
"$SF/bin/claimctl.sh" set-field DEV-254 overlapFiles bin/merge.sh
run STUB_PRS='[{"number":19,"state":"merged","headBranch":"outside/big-change","files":[{"path":"bin/merge.sh"}]}]'
ok "merged blocking PR clears the hold and exits 0" "[ $rc = 0 ] && jq -e '.onHold==false and .overlapPr==null and .overlapFiles==null' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ]"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'
"$SF/bin/claimctl.sh" set-field DEV-254 onHold true
"$SF/bin/claimctl.sh" set-field DEV-254 overlapPr 19
"$SF/bin/claimctl.sh" set-field DEV-254 overlapFiles bin/merge.sh
run STUB_PRS='[{"number":19,"state":"closed","headBranch":"outside/big-change","files":[{"path":"bin/merge.sh"}]}]'
ok "closed blocking PR clears the hold and exits 0" "[ $rc = 0 ] && jq -e '.onHold==false and .overlapPr==null and .overlapFiles==null' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ]"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'
run STUB_PRS='[{"number":20,"state":"open","headBranch":"other/readme","files":[{"path":"README.md"}]}]'
ok "non-overlapping open work exits 0 with no hold and no comment" "[ $rc = 0 ] && jq -e '(.onHold // false) != true and (.overlapPr // null) == null' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ] && ! grep -q 'comment add' '$STUB_LOG'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'
run STUB_PRS='[{"number":21,"state":"open","headBranch":"factory/DEV-254","files":[{"path":"bin/merge.sh"}]}]'
ok "the ticket's own factory/DEV-254 pull request is ignored" "[ $rc = 0 ] && jq -e '(.onHold // false) != true and (.overlapPr // null) == null' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ]"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'
run STUB_LIST_FAIL=1
ok "pull request list failure exits 2, never 0, with no hold or comment" "[ $rc = 2 ] && jq -e '(.onHold // false) != true and (.overlapPr // null) == null' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ] && ! grep -q 'comment add' '$STUB_LOG' && grep -q 'overlap:' '$T/err'"

defaults; new_claim; reset_comments; rm -f "$HOME/orca/workspaces/test-app/dev-254-test/FACTORY_PLAN.md"
run STUB_PRS="$PR19"
ok "unreadable plan exits 2 with no hold or comment" "[ $rc = 2 ] && jq -e '(.onHold // false) != true and (.overlapPr // null) == null' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ] && ! grep -q 'comment add' '$STUB_LOG'"

defaults; new_claim; reset_comments; write_plan_raw $'# Plan\n\n## Files to change\n\n```text\n```\n'
run STUB_PRS="$PR19"
ok "an empty fenced file list exits 3 with no claim fields, no comment and names the plan" "[ $rc = 3 ] && jq -e '(.onHold // false) != true and (.overlapPr // null) == null and (.overlapFiles // null) == null' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ] && ! grep -q 'comment add' '$STUB_LOG' && grep -q 'overlap:' '$T/err' && grep -q 'FACTORY_PLAN.md' '$T/err'"

defaults; new_claim; reset_comments; write_plan_raw $'# Plan\n\n## Files to change\n\nNo block here.\n'
run STUB_PRS="$PR19"
ok "a Files to change heading with no fenced block exits 3" "[ $rc = 3 ] && jq -e '(.onHold // false) != true and (.overlapPr // null) == null' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ] && grep -q 'FACTORY_PLAN.md' '$T/err'"

defaults; new_claim; reset_comments; write_plan_raw $'# Plan\n\n## Approach\n\nDo the thing.\n'
run STUB_PRS="$PR19"
ok "a plan with no Files to change heading exits 3" "[ $rc = 3 ] && jq -e '(.onHold // false) != true and (.overlapPr // null) == null' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ] && grep -q 'FACTORY_PLAN.md' '$T/err'"

defaults; new_claim; reset_comments; write_plan_raw $'# Plan\n\n## Files to change\n\n```text\n\n```\n'
run STUB_PRS="$PR19"
ok "an exit 3 plan rejection makes no forge call" "[ $rc = 3 ] && ! grep -q '^gh ' '$STUB_LOG' && ! grep -q '^orca ' '$STUB_LOG'"

defaults; new_claim; reset_comments; write_plan_raw $'# Plan\n\n## Files to change\n\n```text\n```\n'
"$SF/bin/claimctl.sh" set-field DEV-254 onHold true
"$SF/bin/claimctl.sh" set-field DEV-254 overlapPr 19
"$SF/bin/claimctl.sh" set-field DEV-254 overlapFiles bin/merge.sh
before=$(cat "$(state_file)")
run STUB_PRS='[{"number":19,"state":"merged","headBranch":"outside/big-change","files":[{"path":"bin/merge.sh"}]}]'
after=$(cat "$(state_file)")
ok "an exit 3 plan rejection leaves an existing hold untouched" "[ $rc = 3 ] && [ '$before' = '$after' ] && jq -e '.onHold==true and .overlapPr==19 and .overlapFiles==\"bin/merge.sh\"' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ]"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'
run STUB_PRS="$PR19"; rc1=$rc
: > "$STUB_LOG"; rc=0
env GH_TRY_FAST=1 STUB_PRS="$PR19" "$SF/bin/overlap.sh" DEV-254 > "$T/out2" 2> "$T/err2" || rc=$?
ok "a second run against the same blocking PR does not re-post the comment" "[ $rc1 = 1 ] && [ $rc = 1 ] && [ \$(jq 'length' '$T/comments.json') = 1 ] && ! grep -q 'comment add' '$STUB_LOG'"
: > "$STUB_LOG"; rc=0
env GH_TRY_FAST=1 STUB_PRS="$PR20" "$SF/bin/overlap.sh" DEV-254 > "$T/out3" 2> "$T/err3" || rc=$?
ok "a different blocking PR updates the hold and posts a comment naming the new PR" "[ $rc = 1 ] && jq -e '.onHold==true and .overlapPr==20' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 2 ] && grep -q 'PR 20' '$T/comment_bodies'"
ok "the gate releases its project lock after the run" "[ ! -d '$SF/state/locks/overlap-test-app' ]"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'
run STUB_PRS="$PR19"
ok "another run can take the gate lock after the first finishes" "[ $rc = 1 ]"
"$SF/bin/lock.sh" acquire overlap-test-app test-owner
run STUB_PRS="$PR19"
"$SF/bin/lock.sh" release overlap-test-app test-owner
ok "a held gate lock fails closed with exit 2 after the short wait" "[ $rc = 2 ] && grep -q 'overlap gate lock' '$T/err'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'
P100=$(jq -nc '[range(1;101) | {number:., state:"open", headBranch:("outside/pr-"+(tostring)), files:[{path:"other.txt"}]}]')
run STUB_PRS="$P100"
ok "an open PR list at the 100-item limit exits 2 instead of passing" "[ $rc = 2 ] && jq -e '(.onHold // false) != true and (.overlapPr // null) == null' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ] && grep -q 'overlap:' '$T/err'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'
P100F=$(jq -nc '[{number:19,state:"open",headBranch:"outside/capped",files:[range(0;100) | {path:("f"+(tostring)+".txt")}]}]')
run STUB_PRS="$P100F"
ok "a PR file list at the 100-file cap exits 2 instead of passing" "[ $rc = 2 ] && jq -e '(.onHold // false) != true and (.overlapPr // null) == null' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ] && grep -q 'overlap:' '$T/err'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'
run STUB_PRS="$PR19" STUB_COMMENT_LOSE_ONCE=1
ok "a lost comment response is retried without posting a duplicate" "[ $rc = 1 ] && [ \$(jq 'length' '$T/comments.json') = 1 ] && [ \$(grep -c 'comment add' '$STUB_LOG') = 1 ]"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'
mkdir -p "$HOME/orca/workspaces/test-app/dev-255-other" "$SF/state/claims/test-app/DEV-255"
printf '# Plan\n\n## Files to change\n\n```text\nbin/merge.sh\n```\n' > "$HOME/orca/workspaces/test-app/dev-255-other/FACTORY_PLAN.md"
printf '%s\n' '{"issue":"DEV-255","repo":"acme/test-app","stage":"dev","startedAt":"2026-01-01T00:00:00Z","stageStartedAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z"}' > "$SF/state/claims/test-app/DEV-255/state.json"
run STUB_PRS='[]'
ok "another active claim's overlapping plan holds the ticket and names the ticket" "[ $rc = 1 ] && jq -e '.onHold==true and .overlapIssue==\"DEV-255\" and .overlapFiles==\"bin/merge.sh\"' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 1 ] && grep -q 'DEV-255' '$T/comment_bodies'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'
"$SF/bin/claimctl.sh" set-field DEV-254 onHold true
"$SF/bin/claimctl.sh" set-field DEV-254 overlapIssue DEV-255
"$SF/bin/claimctl.sh" set-field DEV-254 overlapFiles bin/merge.sh
run STUB_PRS='[]'
ok "a hold against another active claim clears when no blocking claim remains" "[ $rc = 0 ] && jq -e '.onHold==false and (.overlapPr // null) == null and (.overlapIssue // null) == null and (.overlapFiles // null) == null' '$(state_file)' >/dev/null"

for lstate in Done Canceled; do
defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'
mkdir -p "$HOME/orca/workspaces/test-app/dev-255-other" "$SF/state/claims/test-app/DEV-255"
printf '# Plan\n\n## Files to change\n\n```text\nbin/merge.sh\n```\n' > "$HOME/orca/workspaces/test-app/dev-255-other/FACTORY_PLAN.md"
printf '%s\n' '{"issue":"DEV-255","repo":"acme/test-app","stage":"dev","startedAt":"2026-01-01T00:00:00Z","stageStartedAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z"}' > "$SF/state/claims/test-app/DEV-255/state.json"
run STUB_PRS='[]' STUB_LINEAR_STATE="$lstate"
ok "an overlapping active claim whose ticket is $lstate no longer holds the gate" "[ $rc = 0 ] && jq -e '(.onHold // false) != true and (.overlapIssue // null) == null' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ]"
done

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'
mkdir -p "$HOME/orca/workspaces/test-app/dev-255-other" "$SF/state/claims/test-app/DEV-255"
printf '# Plan\n\n## Files to change\n\n```text\nbin/merge.sh\n```\n' > "$HOME/orca/workspaces/test-app/dev-255-other/FACTORY_PLAN.md"
printf '%s\n' '{"issue":"DEV-255","repo":"acme/test-app","stage":"dev","startedAt":"2026-01-01T00:00:00Z","stageStartedAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z"}' > "$SF/state/claims/test-app/DEV-255/state.json"
run STUB_PRS='[]' STUB_LINEAR_FAIL=1
ok "an unreadable Linear state for an overlap claim exits 2 with no hold" "[ $rc = 2 ] && jq -e '(.onHold // false) != true and (.overlapIssue // null) == null' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ] && grep -q 'cannot list active claim plans' '$T/err'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'
mkdir -p "$HOME/orca/workspaces/test-app/dev-255-other" "$SF/state/claims/test-app/DEV-255"
printf '# Plan\n\n## Files to change\n\n```text\nbin/merge.sh\n```\n' > "$HOME/orca/workspaces/test-app/dev-255-other/FACTORY_PLAN.md"
printf '%s\n' '{"issue":"DEV-255","repo":"acme/test-app","stage":"dev","startedAt":"2026-01-01T00:00:00Z","stageStartedAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z","onHold":true,"overlapPr":20,"overlapFiles":"bin/merge.sh"}' > "$SF/state/claims/test-app/DEV-255/state.json"
"$SF/bin/claimctl.sh" set-field DEV-254 onHold true
"$SF/bin/claimctl.sh" set-field DEV-254 overlapPr 19
"$SF/bin/claimctl.sh" set-field DEV-254 overlapFiles bin/merge.sh
run STUB_PRS='[{"number":19,"state":"merged","headBranch":"outside/one","files":[{"path":"bin/merge.sh"}]},{"number":20,"state":"open","headBranch":"outside/two","files":[{"path":"README.md"}]}]'
ok "two tickets held on different PRs that share a file: one hold lifting parks it on the other ticket" "[ $rc = 1 ] && jq -e '.onHold==true and (.overlapPr // null) == null and .overlapIssue==\"DEV-255\" and .overlapFiles==\"bin/merge.sh\"' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 1 ] && grep -q 'DEV-255' '$T/comment_bodies'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'
mkdir -p "$HOME/orca/workspaces/test-app/dev-255-other" "$SF/state/claims/test-app/DEV-255"
printf '# Plan\n\n## Files to change\n\n```text\nbin/merge.sh\n```\n' > "$HOME/orca/workspaces/test-app/dev-255-other/FACTORY_PLAN.md"
printf '%s\n' '{"issue":"DEV-255","repo":"acme/test-app","stage":"dev","startedAt":"2026-01-01T00:00:00Z","stageStartedAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z","onHold":true,"overlapIssue":"DEV-254","overlapFiles":"bin/merge.sh"}' > "$SF/state/claims/test-app/DEV-255/state.json"
run STUB_PRS='[]'
ok "a claim held on this ticket is skipped so the two cannot hold each other" "[ $rc = 0 ] && jq -e '(.onHold // false) != true and (.overlapIssue // null) == null' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ]"

cat > "$T/stub/glab" <<'EOS'
#!/bin/bash
echo "glab $*" >> "$STUB_LOG"
ep=$2
case "$ep" in
  "projects/acme%2Ftest-app/merge_requests?per_page=100&state=opened")
    if [ "${STUB_GL_LIST_FAIL:-0}" = 1 ]; then echo "glab: simulated list failure" >&2; exit 1; fi
    printf '%s\n' "${STUB_GL_MRS:-[]}"; exit 0;;
  projects/acme%2Ftest-app/merge_requests/*/diffs?per_page=100)
    if [ "${STUB_GL_DIFFS_FAIL:-0}" = 1 ]; then echo "glab: simulated diffs failure" >&2; exit 1; fi
    DIFFS="${STUB_GL_DIFFS:-}"
    if [ -z "$DIFFS" ]; then DIFFS='[{"new_path":"bin/merge.sh","old_path":"bin/merge.sh","diff":"@@ -1 +1 @@\n-a\n+b\n","new_file":false,"deleted_file":false,"collapsed":false,"too_large":false}]'; fi
    printf '%s\n' "$DIFFS" | jq -c '.[]'; exit 0;;
  projects/acme%2Ftest-app/merge_requests/*)
    mr=${ep#projects/acme%2Ftest-app/merge_requests/}
    printf '{"iid":%s,"state":"opened","title":"t","description":"b","source_branch":"outside/gl","target_branch":"main","web_url":"https://gitlab.example.com/acme/test-app/-/merge_requests/%s","labels":[],"sha":"abc","head_pipeline":null,"diff_refs":{}}\n' "$mr" "$mr"; exit 0;;
esac
echo "unexpected glab $*" >&2; exit 99
EOS
chmod +x "$T/stub/glab"
jq '.repositories["Test App"] |= (. + {forge:"gitlab", host:"gitlab.example.com", project:"acme/test-app"} | del(.github))' "$P" > "$T/p" && mv "$T/p" "$P"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'
MR1='[{"iid":1,"state":"opened","source_branch":"outside/gl","title":"t"}]'
run STUB_GL_MRS="$MR1"
ok "GitLab merge request files are fetched through cr_view and an overlap holds" "[ $rc = 1 ] && jq -e '.onHold==true and .overlapPr==1 and .overlapFiles==\"bin/merge.sh\"' '$(state_file)' >/dev/null && grep -q 'merge_requests/1/diffs' '$STUB_LOG' && grep -q 'PR 1' '$T/comment_bodies'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'
run STUB_GL_MRS="$MR1" STUB_GL_DIFFS_FAIL=1
ok "an unavailable GitLab merge request file list exits 2 instead of passing" "[ $rc = 2 ] && jq -e '(.onHold // false) != true and (.overlapPr // null) == null' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ] && grep -q 'overlap:' '$T/err'"

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'
GL_RENAME='[{"new_path":"bin/renamed-merge.sh","old_path":"bin/merge.sh","diff":"","new_file":false,"deleted_file":false,"collapsed":false,"too_large":false}]'
run STUB_GL_MRS="$MR1" STUB_GL_DIFFS="$GL_RENAME"
ok "a GitLab rename holds when the plan names the old source path" "[ $rc = 1 ] && jq -e '.onHold==true and .overlapPr==1 and .overlapFiles==\"bin/merge.sh\"' '$(state_file)' >/dev/null && grep -q 'PR 1' '$T/comment_bodies'"

defaults; new_claim; reset_comments; write_plan 'bin/renamed-merge.sh'
run STUB_GL_MRS="$MR1" STUB_GL_DIFFS="$GL_RENAME"
ok "a GitLab rename holds when the plan names the new destination path" "[ $rc = 1 ] && jq -e '.onHold==true and .overlapPr==1 and .overlapFiles==\"bin/renamed-merge.sh\"' '$(state_file)' >/dev/null && grep -q 'PR 1' '$T/comment_bodies'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
