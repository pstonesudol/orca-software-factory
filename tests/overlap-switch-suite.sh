#!/bin/bash
# tests/overlap-switch-suite.sh [REPO_DIR]
# Stub suite for the policy overlap.enabled switch and overlap.ignore globs in
# bin/overlap.sh, bin/projects.sh and setup/validate-policy.sh.
# Runs four isolated workers in parallel, each in its own temp install, so the
# suite adds little wall time to the CI job.
D="${1:-$(cd "$(dirname "$0")/.." && pwd)}"

if [ -z "${OSW_GROUP:-}" ]; then
  OUT=$(mktemp -d "${TMPDIR:-/tmp}/ofs-overlap-switch-parent.XXXXXX") || exit 2
  trap 'rm -rf "$OUT"' EXIT
  pids=""
  for g in 1 2 3 4; do
    OSW_GROUP="$g" bash "$0" "$D" > "$OUT/$g.out" 2>&1 &
    pids="$pids $!"
  done
  wrc=0
  for p in $pids; do wait "$p" || wrc=1; done
  for g in 1 2 3 4; do cat "$OUT/$g.out"; done
  pass=$(awk '/^PASS  /{n++} END{print n+0}' "$OUT"/*.out)
  fail=$(awk '/^FAIL  /{n++} END{print n+0}' "$OUT"/*.out)
  if [ $((pass + fail)) -ne 26 ]; then
    echo "FAIL  expected 26 test results, got $((pass + fail))"
    fail=$((fail + 1))
  fi
  echo; echo "RESULT: $pass passed, $fail failed"
  [ "$fail" = 0 ] && [ "$wrc" = 0 ]
  exit $?
fi

T=$(mktemp -d "${TMPDIR:-/tmp}/ofs-overlap-switch.XXXXXX") || exit 2
T=$(cd "$T" && pwd); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/stub" "$T/co" "$T/log"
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
    raw=$(printf '%s\n' "${STUB_PRS:-[]}" | jq -c --argjson n "$n" '[.[] | select(.number == $n) | .files[]? | {filename: .path, previous_filename: (.previousPath // null), additions: (.additions // 0), deletions: (.deletions // 0)}]')
    if [ -n "$JQEXPR" ]; then printf '%s' "$raw" | jq -c "$JQEXPR"; else printf '%s\n' "$raw"; fi
    exit 0
  fi
  echo "unexpected gh $*" >&2; exit 99
fi
if [ "$1 $2" = "pr list" ]; then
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
    printf '{"result":{"issue":{"identifier":"%s","state":{"name":"%s"}}}}\n' "$3" "${STUB_LINEAR_STATE:-In Progress}"
    exit 0;;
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

# Minimal install: this suite exercises bin/overlap.sh, bin/projects.sh and
# setup/validate-policy.sh, so copy the installed scripts and build the same
# initial policy without running setup/init.sh (which hashes every snapshot file).
SF="$HOME/.orca/software-factory"; P="$SF/intake-policy.json"
mkdir -p "$SF/bin" "$SF/shim" "$SF/state/claims" "$SF/state/locks" "$SF/logs" "$SF/tmp"
cp "$D"/bin/*.sh "$SF/bin/" && chmod +x "$SF/bin/"*.sh || exit 1
cp "$D"/shim/* "$SF/shim/" && chmod +x "$SF/shim/"* || exit 1
BLOCK=$(jq -nc --arg path "$T/co" --arg github "acme/test-app" --arg slug "test-app" --arg team "ENG" --arg checksRe '^(build|test)' \
  '{ $path, $github, $slug, $team, $checksRe, baseBranch:"main", requiredCheckCount:2 }') || exit 1
jq --arg p "Test App" --arg w "ws" --argjson b "$BLOCK" \
  '.linear.workspace=$w | .linear.projects=[$p] | .linear.teams=[$b.team] | .repositories={($p):$b}' \
  "$D/policy/intake-policy.example.json" > "$P" || exit 1
jq '.enabled=true' "$P" > "$T/base.json" && mv "$T/base.json" "$P"
cp "$P" "$T/base.json"
V="$D/setup/validate-policy.sh"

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
other_claim() { # KEY PATH
  local dir
  dir=$(printf '%s' "$1" | tr 'A-Z' 'a-z')
  mkdir -p "$HOME/orca/workspaces/test-app/${dir}-other" "$SF/state/claims/test-app/$1"
  printf '# Plan\n\n## Files to change\n\n```text\n%s\n```\n' "$2" > "$HOME/orca/workspaces/test-app/${dir}-other/FACTORY_PLAN.md"
  printf '{"issue":"%s","repo":"acme/test-app","stage":"dev"}\n' "$1" > "$SF/state/claims/test-app/$1/state.json"
}
base_policy() { jq "$1" "$T/base.json" > "$T/p" && mv "$T/p" "$P"; }
run() {
  rc=0; : > "$STUB_LOG"
  env GH_TRY_FAST=1 "$@" "$SF/bin/overlap.sh" DEV-254 > "$T/out" 2> "$T/err" || rc=$?
}
PR19='[{"number":19,"state":"open","headBranch":"outside/big-change","files":[{"path":"bin/merge.sh","additions":4,"deletions":2}]}]'
PR_PLAYBOOK='[{"number":19,"state":"open","headBranch":"outside/docs","files":[{"path":"docs/PLAYBOOK.md"}]}]'
PR_BOTH='[{"number":19,"state":"open","headBranch":"outside/mix","files":[{"path":"docs/PLAYBOOK.md"},{"path":"docs/GUIDE.md"},{"path":"bin/merge.sh"}]}]'

b1() {
# 1. overlap.enabled false holds nothing and reads no PR list.
base_policy '.overlap={enabled:false,ignore:[]}'
new_claim; reset_comments; write_plan 'bin/merge.sh'
run STUB_PRS="$PR19"
ok "overlap.enabled false does not hold and makes no pr list call" "[ $rc = 0 ] && jq -e '(.onHold // false) != true and (.overlapPr // null) == null' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ] && ! grep -q 'pr list' '$STUB_LOG'"
}


b2() {
# 2. false lifts an existing overlapPr hold.
base_policy '.overlap={enabled:false,ignore:[]}'
new_claim; reset_comments; write_plan 'bin/merge.sh'
"$SF/bin/claimctl.sh" set-field DEV-254 onHold true
"$SF/bin/claimctl.sh" set-field DEV-254 overlapPr 19
"$SF/bin/claimctl.sh" set-field DEV-254 overlapFiles bin/merge.sh
run STUB_PRS="$PR19"
ok "overlap.enabled false lifts an existing overlapPr hold with no comment" "[ $rc = 0 ] && jq -e '.onHold==false and .overlapPr==null and .overlapFiles==null' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ]"
}


b3() {
# 3. false lifts an existing overlapIssue hold.
base_policy '.overlap={enabled:false,ignore:[]}'
new_claim; reset_comments; write_plan 'bin/merge.sh'
"$SF/bin/claimctl.sh" set-field DEV-254 onHold true
"$SF/bin/claimctl.sh" set-field DEV-254 overlapIssue DEV-255
"$SF/bin/claimctl.sh" set-field DEV-254 overlapFiles bin/merge.sh
run STUB_PRS='[]'
ok "overlap.enabled false lifts an existing overlapIssue hold" "[ $rc = 0 ] && jq -e '.onHold==false and .overlapIssue==null and .overlapFiles==null' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ]"
}


b4() {
# 4. An owner-decision hold is never lifted, with the gate off or on.
base_policy '.overlap={enabled:false,ignore:[]}'
new_claim; reset_comments; write_plan 'bin/merge.sh'
"$SF/bin/claimctl.sh" set-field DEV-254 onHold true
run STUB_PRS="$PR19"
ok "overlap.enabled false leaves an owner-decision hold untouched" "[ $rc = 0 ] && jq -e '.onHold==true and (.overlapPr // null) == null and (.overlapFiles // null) == null and (.overlapIssue // null) == null' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ]"
}


b5() {
base_policy '.overlap={enabled:true,ignore:[]}'
new_claim; reset_comments; write_plan 'bin/merge.sh'
"$SF/bin/claimctl.sh" set-field DEV-254 onHold true
run STUB_PRS='[{"number":20,"state":"open","headBranch":"outside/other","files":[{"path":"README.md"}]}]'
ok "a no-overlap run leaves an owner-decision hold untouched" "[ $rc = 0 ] && jq -e '.onHold==true and (.overlapPr // null) == null and (.overlapFiles // null) == null' '$(state_file)' >/dev/null"
}


b6() {
# 5. overlap.enabled true explicitly still holds.
base_policy '.overlap={enabled:true,ignore:[]}'
new_claim; reset_comments; write_plan 'bin/merge.sh'
run STUB_PRS="$PR19"
ok "overlap.enabled true holds as today" "[ $rc = 1 ] && jq -e '.onHold==true and .overlapPr==19 and .overlapFiles==\"bin/merge.sh\"' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 1 ]"
}


b7() {
# 6. A missing overlap key keeps today's behaviour.
base_policy 'del(.overlap)'
new_claim; reset_comments; write_plan 'bin/merge.sh'
run STUB_PRS="$PR19"
ok "missing overlap key holds as today" "[ $rc = 1 ] && jq -e '.onHold==true and .overlapPr==19 and .overlapFiles==\"bin/merge.sh\"' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 1 ]"
}


b8() {
# 7. A string "false" fails validation and leaves the gate on.
base_policy '.overlap={enabled:"false",ignore:[]}'
new_claim; reset_comments; write_plan 'bin/merge.sh'
run STUB_PRS="$PR19"
ok "overlap.enabled as the string false leaves the gate on and holds" "[ $rc = 1 ] && jq -e '.onHold==true and .overlapPr==19' '$(state_file)' >/dev/null"
jq '.approvedByUser="2026-01-01" | .merge.approvedByUser="2026-01-01" | .linear.excludedProjects=[] | .linear.excludedTitlePrefixes=["[TEST]"] | .forbiddenProviders=["none"] | .models |= with_entries(.value=["stub/a"]) | .ideas.models |= with_entries(.value=["stub/a"]) | .overlap={enabled:"false",ignore:[]}' "$T/base.json" > "$T/invalid-bool.json"
"$V" "$T/invalid-bool.json" > "$T/log/valid-bad" 2>&1; vrc=$?
ok "validate-policy fails a string overlap.enabled" "[ $vrc = 1 ] && grep -q '^FAIL  optional overlap.enabled' '$T/log/valid-bad'"
}


b9() {
# 8. A per-repository value wins over the global one.
base_policy '.overlap={enabled:true,ignore:[]} | .repositories["Test App"].overlap={enabled:false}'
new_claim; reset_comments; write_plan 'bin/merge.sh'
run STUB_PRS="$PR19"
ok "repository false overrides global true and does not hold" "[ $rc = 0 ] && jq -e '(.onHold // false) != true' '$(state_file)' >/dev/null && ! grep -q 'pr list' '$STUB_LOG'"
}


b10() {
base_policy '.overlap={enabled:false,ignore:[]} | .repositories["Test App"].overlap={enabled:true}'
new_claim; reset_comments; write_plan 'bin/merge.sh'
run STUB_PRS="$PR19"
ok "repository true overrides global false and holds" "[ $rc = 1 ] && jq -e '.onHold==true and .overlapPr==19' '$(state_file)' >/dev/null"
}


b11() {
# 9. overlap.ignore containing docs/PLAYBOOK.md ignores that path.
base_policy '.overlap={enabled:true,ignore:["docs/PLAYBOOK.md"]}'
new_claim; reset_comments; write_plan 'docs/PLAYBOOK.md'
run STUB_PRS="$PR_PLAYBOOK"
ok "an ignored file alone causes no hold" "[ $rc = 0 ] && jq -e '(.onHold // false) != true' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ]"
}


b12() {
# 10. A mixed plan still holds and overlapFiles names only the non-ignored path.
base_policy '.overlap={enabled:true,ignore:["docs/PLAYBOOK.md"]}'
new_claim; reset_comments; write_plan 'docs/PLAYBOOK.md
bin/merge.sh'
run STUB_PRS="$PR_BOTH"
ok "another shared file still holds and overlapFiles names only it" "[ $rc = 1 ] && jq -e '.onHold==true and .overlapPr==19 and .overlapFiles==\"bin/merge.sh\"' '$(state_file)' >/dev/null && grep -q 'docs/PLAYBOOK.md' '$T/out'"
}


b13() {
# 11. A glob in overlap.ignore ignores a matching path.
base_policy '.overlap={enabled:true,ignore:["docs/*.md"]}'
new_claim; reset_comments; write_plan 'docs/PLAYBOOK.md'
run STUB_PRS="$PR_PLAYBOOK"
ok "a glob in overlap.ignore ignores a matching path" "[ $rc = 0 ] && jq -e '(.onHold // false) != true' '$(state_file)' >/dev/null"
}


b14() {
# 12. An ignored file is also ignored in the active-claim comparison.
base_policy '.overlap={enabled:true,ignore:["docs/GUIDE.md"]}'
new_claim; reset_comments; write_plan 'docs/GUIDE.md'
other_claim DEV-255 'docs/GUIDE.md'
run STUB_PRS='[]'
ok "an ignored file in another active claim's plan causes no hold" "[ $rc = 0 ] && jq -e '(.onHold // false) != true and (.overlapIssue // null) == null' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ]"
}


b15() {
# 13. An ignored-only plan lifts an existing overlap hold.
base_policy '.overlap={enabled:true,ignore:["docs/PLAYBOOK.md"]}'
new_claim; reset_comments; write_plan 'docs/PLAYBOOK.md'
"$SF/bin/claimctl.sh" set-field DEV-254 onHold true
"$SF/bin/claimctl.sh" set-field DEV-254 overlapPr 19
"$SF/bin/claimctl.sh" set-field DEV-254 overlapFiles docs/PLAYBOOK.md
run STUB_PRS="$PR_PLAYBOOK"
ok "an ignored-only plan lifts an existing overlap hold" "[ $rc = 0 ] && jq -e '.onHold==false and .overlapPr==null and .overlapFiles==null' '$(state_file)' >/dev/null && [ \$(jq 'length' '$T/comments.json') = 0 ]"
}


b16() {
# 14. validate-policy accepts valid overlap keys and fails malformed ones.
valid_base='.approvedByUser="2026-01-01" | .merge.approvedByUser="2026-01-01" | .linear.excludedProjects=[] | .linear.excludedTitlePrefixes=["[TEST]"] | .forbiddenProviders=["none"] | .models |= with_entries(.value=["stub/a"]) | .ideas.models |= with_entries(.value=["stub/a"]) | del(.overlap) | del(.repositories[].overlap)'
for spec in \
  '.overlap={enabled:true,ignore:[]}|accepts enabled true and an empty ignore list' \
  '.overlap={enabled:false,ignore:[]}|accepts enabled false' \
  '.overlap={ignore:["docs/PLAYBOOK.md","docs/*.md"]}|accepts a string ignore list' \
  '.repositories["Test App"].overlap={enabled:false}|accepts a per-repository enabled'; do
  expr="${spec%%|*}"; label="${spec#*|}"
  jq "$valid_base | $expr" "$T/base.json" > "$T/vp.json"
  "$V" "$T/vp.json" > "$T/log/vp" 2>&1; vrc=$?
  ok "validate-policy $label" "[ $vrc = 0 ] && ! grep -q '^FAIL' '$T/log/vp'"
done
}


b17() {
for spec in \
  '.overlap={enabled:"false",ignore:[]}|non-boolean global enabled|FAIL  optional overlap.enabled' \
  '.repositories["Test App"].overlap={enabled:"false"}|non-boolean per-repository enabled|FAIL  "Test App": optional overlap.enabled' \
  '.overlap={ignore:"docs/PLAYBOOK.md"}|non-list ignore|FAIL  optional overlap.ignore' \
  '.overlap={ignore:[""]}|empty-string ignore entry|FAIL  optional overlap.ignore' \
  '.overlap="off"|non-object overlap|FAIL  optional overlap,'; do
  expr="${spec%%|*}"; rest="${spec#*|}"; label="${rest%%|*}"; pat="${rest#*|}"
  jq "$valid_base | $expr" "$T/base.json" > "$T/vp.json"
  "$V" "$T/vp.json" > "$T/log/vp" 2>&1; vrc=$?
  ok "validate-policy fails $label" "[ $vrc = 1 ] && grep -q '$pat' '$T/log/vp'"
done
}


b18() {
jq "$valid_base | .repositories[\"Test App\"].overlap={ignore:[\"docs/GUIDE.md\"]}" "$T/base.json" > "$T/vp.json"
"$V" "$T/vp.json" > "$T/log/vp" 2>&1; vrc=$?
ok "validate-policy warns that a per-repository overlap.ignore is not read" "[ $vrc = 0 ] && grep -q '^WARN  overlap.ignore is global only' '$T/log/vp'"
}


case "$OSW_GROUP" in
  1) b1; b2; b3; b4; b5;;
  2) b6; b7; b8; b9; b10;;
  3) b11; b12; b13; b14; b15;;
  4) b16; b17; b18;;
  *) echo "unknown OSW_GROUP: $OSW_GROUP" >&2; exit 2;;
esac
[ "$fail" = 0 ]
