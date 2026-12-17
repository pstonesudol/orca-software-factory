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
if [ "$1 $2" = "auth status" ]; then exit 0; fi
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
    exit 99;;
  "linear comment")
    if [ "$3" = add ] && [ "$5" = --body ]; then
      jq --arg b "$6" '. + [{body:$b}]' "$T/comments.json" > "$T/comments.tmp" && mv "$T/comments.tmp" "$T/comments.json"
      printf '%s\n' "$6" >> "$T/comment_bodies"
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
reset_comments() { printf '[]\n' > "$T/comments.json"; : > "$T/comment_bodies"; }
write_plan() {
  mkdir -p "$HOME/orca/workspaces/test-app/dev-254-test"
  printf '# Plan\n\n## Files to change\n\n```text\n%s\n```\n' "$1" > "$HOME/orca/workspaces/test-app/dev-254-test/FACTORY_PLAN.md"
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

defaults; new_claim; reset_comments; write_plan 'bin/merge.sh'
run STUB_PRS="$PR19"; rc1=$rc
: > "$STUB_LOG"; rc=0
env GH_TRY_FAST=1 STUB_PRS="$PR19" "$SF/bin/overlap.sh" DEV-254 > "$T/out2" 2> "$T/err2" || rc=$?
ok "a second run against the same blocking PR does not re-post the comment" "[ $rc1 = 1 ] && [ $rc = 1 ] && [ \$(jq 'length' '$T/comments.json') = 1 ] && ! grep -q 'comment add' '$STUB_LOG'"
: > "$STUB_LOG"; rc=0
env GH_TRY_FAST=1 STUB_PRS="$PR20" "$SF/bin/overlap.sh" DEV-254 > "$T/out3" 2> "$T/err3" || rc=$?
ok "a different blocking PR updates the hold and posts a comment naming the new PR" "[ $rc = 1 ] && jq -e '.onHold==true and .overlapPr==20' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 2 ] && grep -q 'PR 20' '$T/comment_bodies'"

echo; echo "RESULT: $pass passed, $fail failed"; [ $fail = 0 ]
